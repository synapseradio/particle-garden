// The data shapes window.gardenAPI serves — the one boundary this UI talks
// through. The GardenAPI interface itself is generated into garden-api.gen.ts
// from src/api/garden_api_decl.nim. The object is created by
// src/api/web_api.nim at app.js module-eval time, before this bundle
// evaluates. Every number (range, default, step,
// notch, storage key) comes from the Nim side via these calls; this
// project never restates one.
//
// Mutations are synchronous: a setParam call has landed in the simulation's
// CONFIG by the time it returns (the synchronous mirror invariant, see
// src/api/api_state.nim). Never wrap these calls in deferred/microtask plumbing.

export type ParamKind = "int" | "float";
// "camera" writes the live view rather than CONFIG, and is excluded from
// preset serialization: a preset restores a world, not where the user stands
// to look at it.
// "chemistry" writes a cell of the live per-species array by reference, the
// same contract the attraction matrix uses, so setParam does not route it.
export type ParamStore =
  | "sim"
  | "render"
  | "palette"
  | "chemistry"
  | "camera";

// How many values one descriptor stands for. A scalar holds one for the whole
// world; a per-species descriptor holds one per species and carries the slot
// that locates it inside a species' stride.
export type ParamArity = "scalar" | "perSpecies";

// A labelled position on a slider worth stopping at. Nim decides which values
// earn one and what to call them; this file never invents a notch.
export interface ParamNotch {
  value: number;
  label: string;
}

// What bounds a value beyond the min/max envelope below.
//
// Constant for all but one tunable: the declared range is the whole story, and
// a slider's whole track is live. A derived bound means a pure function on the
// Nim side caps how much of the stored value takes effect, from other live
// parameters — so the track above the current ceiling is dormant, and that
// ceiling moves when those other parameters do. It arrives on the stats push,
// keyed by this descriptor's id; `reason` is Nim's own words for why.
export type ParamBound =
  | { kind: "constant" }
  | { kind: "derived"; ceilingId: string; reason: string };

interface ParamDescriptorBase {
  id: string;
  label: string;
  group: string;
  kind: ParamKind;
  min: number;
  max: number;
  step: number;
  precision: number;
  // The travel curve. The panel never applies it — conversion goes through
  // paramValueAt/paramPositionOf — but it rides here so the slider knows its
  // position granularity.
  curve: "linear" | "log" | "power";
  curveExponent: number;
  positionStep: number;
  /** When the world answers a move; the panel shows a settling indicator
   * until it elapses. */
  horizon: "instant" | "settling" | "structural";
  /** True where no stepping mirror executes the horizon claim, so the
   * declaration is review-enforced. */
  horizonReview: boolean;
  /** Id of the dormancy predicate naming when this control's consumer
   * cannot act; empty means never dormant. Evaluation stays in Nim —
   * dormantParams() — and the panel renders the result. */
  dormantWhen: string;
  /** The precondition line shown while dormant, e.g. "Bloom is off". */
  dormantLine: string;
  defaultValue: number;
  store: ParamStore;
  reinitOnCommit: boolean;
  // Guidance shown beside the label; empty for parameters that need none.
  hint: string;
  notches: ParamNotch[];
  bound: ParamBound;
}

// One value for the world, read and written by id through getParam/setParam.
export interface ScalarParam extends ParamDescriptorBase {
  arity: "scalar";
}

// One value per species, held in the live array chemistry() returns. Read a
// cell as species * chemistryStride() + slot; write it back through the same
// index after clampParam. The union below is what keeps `slot` unreachable
// until the arity has been checked.
export interface PerSpeciesParam extends ParamDescriptorBase {
  arity: "perSpecies";
  slot: number;
}

export type ParamDescriptor = ScalarParam | PerSpeciesParam;

// A named Gray-Scott regime: a POINT in the feed/kill plane, not a region.
// `minDeposit` is the measured deposit floor the regime needs to appear at all
// on the shipped path — 0 where the default already ignites it.
export interface RdRegime {
  id: string;
  label: string;
  feed: number;
  kill: number;
  minDeposit: number;
}

export interface PaletteSchemeEntry {
  id: string;
  label: string;
}

export interface StatsSample {
  fps: number;
  particleCount: number;
  gridTimeMs: number;
  workerTimeMs: number;
  gpuGridMs: number;
  gpuPhysicsMs: number;
  gpuDrawMs: number;
  gpuPresentMs: number;
  // The reaction-diffusion field pass. Zero while the field couplings sit at
  // zero strength and the frame leaves their passes out.
  gpuFieldMs: number;
  // The long-range mesh solve, and the bodies pass (first substep's span). Zero
  // until the pass first runs; after its strength returns to zero the figure
  // holds its last reading, because a skipped pass writes no timestamps.
  gpuLongRangeMs: number;
  gpuBodiesMs: number;
  /** How many field cells resolved above the aliveness threshold this
   * frame; zero means the field is dark. Feeds the dormancy predicates
   * over world state. */
  fieldAliveCells: number;
  // Parameters the simulation writes on its own, by id — the drifting climate
  // walks its axes from the frame loop. Present on every sample whether or not
  // anything is currently moving them, so the panel reports what the
  // simulation holds without tracking which feature wrote it.
  params: Record<string, number>;
  // The live ceiling of every derived bound, by parameter id. A ceiling moves
  // when the parameters it reads move, which the panel may not have caused, so
  // it arrives on this sample rather than being asked for — the same channel
  // and the same reason as `params` above.
  ceilings: Record<string, number>;
  // The signed travel offset of every parameter a live excursion moves, by
  // id; empty when none. The slider shades the span from the handle's base by
  // this offset, on the same channel and cadence as `ceilings`.
  excursions: Record<string, number>;
}

// The listen affordance's state, named by Nim (audio_core.ListenState); the
// panel renders the name and restates no threshold behind it.
export type ListenState =
  | "Disconnected"
  | "Requesting"
  | "Connected"
  | "Denied"
  | "Silent";

// One source a family declares: a continuous value in [0, 1] or an event.
// Labels come from Nim; the meters and the mapping editor restate none.
export interface SourceEntry {
  id: string;
  label: string;
  kind: "continuous" | "event";
}

// The audio family's declarations, the same shape.
export type AudioSourceEntry = SourceEntry;

// A mapping row as the boundary serves it: the mapping document's own row
// shape plus where it sits and whether its source is declared this session.
// Everything a player reads calls one of these a mapping.
export type MappingRowKind = "modulate" | "write" | "fire" | "touch" | "tour";

interface MappingRowBase {
  index: number;
  kind: MappingRowKind;
  source: string;
  resolved: boolean;
}

export interface ModulateRow extends MappingRowBase {
  kind: "modulate";
  modParamId: string;
  depth: number;
  attackMs: number;
  releaseMs: number;
}

export interface WriteRow extends MappingRowBase {
  kind: "write";
  writeParamId: string;
  jump: boolean;
  rank: number;
}

export interface FireRow extends MappingRowBase {
  kind: "fire";
  actionId: string;
  ordinal: number;
}

export interface TouchRow extends MappingRowBase {
  kind: "touch";
  gridCols: number;
  gridRows: number;
  baseNote: number;
}

export interface TourRow extends MappingRowBase {
  kind: "tour";
  tourId: string;
  runningParamId: string;
  tourSpeedParamId: string;
  tourRank: number;
  // The parameter ids the registered tour writes, served so the editor can
  // see a write row colliding with a tour on one axis. Empty when the tour
  // id is not registered this session.
  axisParamIds: string[];
}

export type MappingRow = ModulateRow | WriteRow | FireRow | TouchRow | TourRow;

type DistributiveOmit<T, K extends keyof never> = T extends unknown
  ? Omit<T, K>
  : never;

// What an edit or a learn arming sends up: a row without the served position,
// resolution and tour axes. For a learn slot the `source` (and a fire row's
// `ordinal`, a touch row's `baseNote`) is filled by the binding delivery.
export type MappingRowSpec = DistributiveOmit<
  MappingRow,
  "index" | "resolved" | "axisParamIds"
>;

export interface MappingEditResult {
  ok: boolean;
  error?: string;
}

export interface LearnState {
  armed: boolean;
  slot: MappingRowSpec | null;
}

export interface MatrixKeys {
  // The localStorage key the one user mapping persists under. Nim owns it.
  mapping: string;
}

// The connect affordance's state, named by Nim (midi_core.MidiState).
export type MidiState =
  | "Disconnected"
  | "Requesting"
  | "Connected"
  | "Unavailable";

export interface MidiPortEntry {
  id: string;
  name: string;
}

// Pushed once per frame while a capture chain is live and a subscriber is
// registered, and once on each state change otherwise. `onset` carries the
// event's energy in the frame it fires and is null in every other frame.
export interface AudioSample {
  state: ListenState;
  loudness: number;
  bass: number;
  mid: number;
  high: number;
  brightness: number;
  onset: number | null;
}

export interface PresetKeys {
  prefix: string;
  indexKey: string;
  defaultName: string;
}

// A preset shipped with the app: Nim holds the JSON, so a starter never
// reaches localStorage and can neither collide with nor be overwritten by a
// saved preset of the same name.
export interface BuiltinPreset {
  id: string;
  label: string;
  json: string;
}

export interface ApplyPresetResult {
  ok: boolean;
  error?: string;
}

export type { GardenAPI } from "./garden-api.gen";
