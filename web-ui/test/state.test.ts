import { describe, expect, test } from "bun:test";
import { createPanelController } from "../src/state";
import type {
  GardenAPI,
  ParamDescriptor,
  StatsSample,
} from "../src/garden-api";

// Deliberately not rdFeed and rdKill: a controller holding its own copy of the
// shipped ids would pass tests against those while ignoring what Nim served.
const CLIMATE_IDS = ["windSpeed", "windAngle"];
// Invented for the same reason as the climate's.
const FORCE_WEATHER_IDS = ["tideDepth", "tidePull", "tideDrag"];
const OTHER_ID = "friction";

function descriptorFor(id: string): ParamDescriptor {
  return {
    id,
    label: id,
    group: "rd",
    arity: "scalar",
    kind: "float",
    min: 0,
    max: 1,
    step: 0.001,
    precision: 3,
    curve: "linear",
    curveExponent: 0,
    positionStep: 0.001,
    horizon: "instant",
    horizonReview: false,
    dormantWhen: "",
    dormantLine: "",
    defaultValue: 0,
    store: "sim",
    reinitOnCommit: false,
    hint: "",
    notches: [],
    bound: { kind: "constant" },
  };
}

function statsSample(
  params: Record<string, number>,
  ceilings: Record<string, number> = {},
): StatsSample {
  return {
    fps: 60,
    particleCount: 1000,
    gridTimeMs: 0,
    workerTimeMs: 0,
    gpuGridMs: 0,
    gpuPhysicsMs: 0,
    gpuDrawMs: 0,
    gpuPresentMs: 0,
    gpuFieldMs: 0,
    gpuLongRangeMs: 0,
    gpuBodiesMs: 0,
    fieldAliveCells: 0,
    params,
    ceilings,
    excursions: {},
  };
}

function fakeGarden() {
  const values: Record<string, number> = {
    windSpeed: 0.1,
    windAngle: 0.2,
    [OTHER_ID]: 0.5,
  };
  const listeners: ((sample: StatsSample) => void)[] = [];
  let regime = "coral";
  let regimeReads = 0;

  const api = {
    isReady: () => true,
    onReady: (callback: () => void) => callback(),
    descriptor: () =>
      [...CLIMATE_IDS, OTHER_ID].map(descriptorFor),
    getParam: (id: string) => values[id] ?? 0,
    setParam: (id: string, value: number) => {
      values[id] = value;
    },
    commitParam: () => {},
    dragOverlay: () => {},
    help: () => [],
    getTrails: () => false,
    setTrails: () => {},
    getCameraDrift: () => false,
    setCameraDrift: () => {},
    getForceModel: () => 0,
    setForceModel: () => {},
    paletteSchemes: () => [],
    getPaletteScheme: () => "spectrum",
    isPaletteCustom: () => false,
    setPaletteScheme: () => {},
    rdRegimes: () => [],
    getRdRegime: () => {
      regimeReads += 1;
      return regime;
    },
    applyRdRegime: () => {},
    getClimateDrift: () => true,
    setClimateDrift: () => {},
    climateParamIds: () => CLIMATE_IDS,
    getForceWeather: () => false,
    setForceWeather: () => {},
    forceWeatherParamIds: () => FORCE_WEATHER_IDS,
    matrix: () => new Float32Array(0),
    matrixCellColor: () => "#000",
    clampMatrixValue: (value: number) => value,
    matrixStride: () => 0,
    speciesColor: () => "#000",
    randomizeMatrix: () => {},
    chemistry: () => new Float32Array(0),
    chemistryStride: () => 0,
    chemistryFields: () => [],
    clampChemistry: (_id: string, value: number) => value,
    resetParticles: () => {},
    reseedField: () => {},
    onStats: (callback: (sample: StatsSample) => void) => {
      listeners.push(callback);
    },
    dormantParams: () => ({}),
    presetKeys: () => ({ prefix: "", indexKey: "", defaultName: "" }),
    normalizePresetName: (raw: string) => raw,
    exportPresetJson: () => "{}",
    exportPresetJsonPretty: () => "{}",
    applyPresetJson: () => ({ ok: true }),
    builtinPresets: () => [],
  } as unknown as GardenAPI;

  return {
    api,
    values,
    push: (
      params: Record<string, number>,
      ceilings: Record<string, number> = {},
    ) => {
      for (const listener of listeners) listener(statsSample(params, ceilings));
    },
    listenerCount: () => listeners.length,
    setRegime: (next: string) => {
      regime = next;
    },
    regimeReads: () => regimeReads,
  };
}

describe("the panel takes the climate's writes as a push", () => {
  test("it reads back exactly the ids gardenAPI says the climate writes", () => {
    // Naming the ids on the TypeScript side would let a third axis move the
    // simulation while the panel keeps showing two.
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    garden.push({ windSpeed: 0.42, windAngle: 0.77 });

    expect(ctrl.params["windSpeed"]).toBe(0.42);
    expect(ctrl.params["windAngle"]).toBe(0.77);
  });

  test("it subscribes to the stats channel rather than starting a timer", () => {
    // One subscription on the existing channel and no interval of the panel's
    // own; syncDriftingParams being undefined asserts no such timer exists.
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    expect(garden.listenerCount()).toBe(1);
    expect(
      (ctrl as unknown as Record<string, unknown>)["syncDriftingParams"],
    ).toBeUndefined();
  });

  test("a pushed move re-reads which regime is lit", () => {
    // Drifting off a regime has to unlight its button; the panel cannot tell
    // from the value alone, so it asks Nim.
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);
    garden.setRegime("mitosis");

    garden.push({ windSpeed: 0.42, windAngle: 0.77 });

    expect(ctrl.rdRegime()).toBe("mitosis");
  });

  test("a push that moves nothing leaves the regime alone", () => {
    const garden = fakeGarden();
    createPanelController(garden.api);
    const before = garden.regimeReads();

    garden.push({ windSpeed: 0.1, windAngle: 0.2 });

    expect(garden.regimeReads()).toBe(before);
  });

  test("the stats sample itself still reaches the panel", () => {
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    garden.push({ windSpeed: 0.42, windAngle: 0.77 });

    expect(ctrl.stats()?.fps).toBe(60);
  });
});

describe("a derived bound's ceiling rides the same push", () => {
  test("the panel holds no ceiling until one is pushed", () => {
    // A slider drawing before the first sample must show its whole track live.
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    expect(ctrl.ceilings["windSpeed"]).toBeUndefined();
  });

  test("a pushed ceiling reaches the panel by parameter id", () => {
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    garden.push({ windSpeed: 0.1, windAngle: 0.2 }, { windSpeed: 0.3 });

    expect(ctrl.ceilings["windSpeed"]).toBe(0.3);
  });

  test("a ceiling moves on its own, without the panel having written anything", () => {
    // The parameters a ceiling reads can move from anywhere (another slider, a
    // preset, the weather), so the panel is told.
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    garden.push({ windSpeed: 0.1, windAngle: 0.2 }, { windSpeed: 0.3 });
    garden.push({ windSpeed: 0.1, windAngle: 0.2 }, { windSpeed: 0.9 });

    expect(ctrl.ceilings["windSpeed"]).toBe(0.9);
  });

  test("a sample carrying no ceilings leaves the ones already held alone", () => {
    const garden = fakeGarden();
    const ctrl = createPanelController(garden.api);

    garden.push({ windSpeed: 0.1, windAngle: 0.2 }, { windSpeed: 0.3 });
    garden.push({ windSpeed: 0.1, windAngle: 0.2 });

    expect(ctrl.ceilings["windSpeed"]).toBe(0.3);
  });
});
