// The data shapes window.gardenAPI serves. The GardenAPI interface is generated
// into garden-api.gen.ts from src/api/garden_api_decl.nim.
//
// Mutations are synchronous: a setParam call has landed in the simulation's
// CONFIG by the time it returns (src/api/api_state.nim), so never wrap these
// calls in deferred or microtask plumbing.

export type ParamKind = "int" | "float";
// "camera" writes the live view rather than CONFIG and is excluded from preset
// serialization. "chemistry" writes a cell of the live per-species array by
// reference, as the attraction matrix does, so setParam does not route it.
export type ParamStore =
  | "sim"
  | "render"
  | "palette"
  | "chemistry"
  | "camera";

// A scalar holds one value for the world; a per-species descriptor holds one per
// species, at `slot` inside a species' stride.
export type ParamArity = "scalar" | "perSpecies";

export interface ParamNotch {
  value: number;
  label: string;
}

// Beyond min/max: a derived bound means a pure Nim function of other live
// parameters caps how much of the stored value takes effect, so the track above
// the current ceiling is dormant. The ceiling arrives on the stats push keyed
// by this descriptor's id; `reason` is Nim's words for why.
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
  // The panel never applies the curve (conversion goes through
  // paramValueAt/paramPositionOf); it rides here for position granularity.
  curve: "linear" | "log" | "power";
  curveExponent: number;
  positionStep: number;
  /** Until it elapses the panel shows a settling indicator. */
  horizon: "instant" | "settling" | "structural";
  /** True where no stepping mirror executes the horizon claim, so the
   * declaration is review-enforced. */
  horizonReview: boolean;
  /** Empty means never dormant. Evaluation stays in Nim (dormantParams()). */
  dormantWhen: string;
  dormantLine: string;
  defaultValue: number;
  store: ParamStore;
  reinitOnCommit: boolean;
  // Empty for parameters that need no guidance.
  hint: string;
  notches: ParamNotch[];
  bound: ParamBound;
}

export interface ScalarParam extends ParamDescriptorBase {
  arity: "scalar";
}

// Read a cell of the live array chemistry() returns as
// species * chemistryStride() + slot; write it back through the same index
// after clampParam. The union keeps `slot` unreachable until the arity is
// checked.
export interface PerSpeciesParam extends ParamDescriptorBase {
  arity: "perSpecies";
  slot: number;
}

export type ParamDescriptor = ScalarParam | PerSpeciesParam;

// A named Gray-Scott regime: a point in the feed/kill plane. `minDeposit` is
// the measured deposit floor it needs to appear on the shipped path; 0 where the
// default already ignites it.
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
  // Zero while the field couplings sit at zero strength and the frame leaves
  // their passes out.
  gpuFieldMs: number;
  // The bodies pass is the first substep's span. Both are zero until the pass
  // first runs; after its strength returns to zero the figure holds its last
  // reading, since a skipped pass writes no timestamps.
  gpuLongRangeMs: number;
  gpuBodiesMs: number;
  /** Zero means the field is dark. Feeds the dormancy predicates. */
  fieldAliveCells: number;
  // Parameters the simulation writes on its own, such as the drifting climate's
  // axes. Present on every sample, so the panel reports what the simulation
  // holds without tracking which feature wrote it.
  params: Record<string, number>;
  // A ceiling moves when the parameters it reads move, which the panel may not
  // have caused, so it arrives on this sample as `params` does.
  ceilings: Record<string, number>;
  // Signed travel offset by id; empty when none. The slider shades the span
  // from the handle's base by this offset.
  excursions: Record<string, number>;
}

// Named by Nim (audio_core.ListenState); the panel renders the name and
// restates no threshold.
export type ListenState =
  | "Disconnected"
  | "Requesting"
  | "Connected"
  | "Denied"
  | "Silent";

// A continuous source's value lies in [0, 1].
export interface SourceEntry {
  id: string;
  label: string;
  kind: "continuous" | "event";
}

export type AudioSourceEntry = SourceEntry;

// A mapping row as served: the mapping document's row shape plus its position
// and whether its source is declared this session.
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
  // Served so the editor can see a write row colliding with a tour on one axis;
  // empty when the tour id is not registered this session.
  axisParamIds: string[];
}

export type MappingRow = ModulateRow | WriteRow | FireRow | TouchRow | TourRow;

type DistributiveOmit<T, K extends keyof never> = T extends unknown
  ? Omit<T, K>
  : never;

// What an edit or a learn arming sends up, without the served position,
// resolution and tour axes. For a learn slot the binding delivery fills `source`
// (and a fire row's `ordinal`, a touch row's `baseNote`).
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
  // The localStorage key the user mapping persists under.
  mapping: string;
}

// Named by Nim (midi_core.MidiState).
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

// Nim holds the JSON, so a starter never reaches localStorage and can neither
// collide with nor be overwritten by a saved preset of the same name.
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
