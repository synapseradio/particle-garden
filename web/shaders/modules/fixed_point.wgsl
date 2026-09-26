// Fixed-point constants for atomic float accumulation on GPUs that lack float atomics.
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#fixed_pointwgsl

const FIXED_POINT_SCALE: f32 = {{TUNABLE_FIXED_POINT_SCALE}};         // 2^16
const INV_FIXED_POINT_SCALE: f32 = {{TUNABLE_INV_FIXED_POINT_SCALE}};

// The time a velocity writer accumulates its impulse over.
const FRAME_DT_REFERENCE: f32 = {{FRAME_DT_REFERENCE}};

// The coarse velocity word counts 2^VELOCITY_COARSE_SHIFT fine quanta.
const VELOCITY_COARSE_SHIFT: u32 = {{VELOCITY_COARSE_SHIFT}}u;
const VELOCITY_FINE_MASK: i32 = (1i << VELOCITY_COARSE_SHIFT) - 1i;
const VELOCITY_COARSE_UNIT: f32 = f32(1i << VELOCITY_COARSE_SHIFT);

// SPH kernel density only. Derived from MAX_PARTICLES, not chosen.
const SPH_DENSITY_FIXED_POINT_SCALE: f32 = {{SPH_DENSITY_FIXED_POINT_SCALE}};
const SPH_DENSITY_INV_FIXED_POINT_SCALE: f32 = {{SPH_DENSITY_INV_FIXED_POINT_SCALE}};

// Crowd density only: forces.wgsl encodes, integrate.wgsl decodes. Same value
// as the pair above and the same derivation from MAX_PARTICLES, because both
// count neighbours contributing at most 1.0 each. It carries its own name
// because a scale with two encoders is a scale nobody owns — and this is the
// channel where wrapping costs most, since a negative density hands log(1 + d)
// a negative argument and the NaN spreads through every force in the frame.
const CROWD_DENSITY_FIXED_POINT_SCALE: f32 = {{CROWD_DENSITY_FIXED_POINT_SCALE}};
const CROWD_DENSITY_INV_FIXED_POINT_SCALE: f32 = {{CROWD_DENSITY_INV_FIXED_POINT_SCALE}};

// The stiffness words: forces.wgsl encodes each pair's radial slope into
// them, split as the velocity words are; integrate.wgsl decodes the sum and
// holds the step to PRESSURE_STEP_BOUND. Own scale because the slope is not
// interchangeable with a velocity delta (src/config_ranges.nim).
const STIFFNESS_FIXED_POINT_SCALE: f32 = {{STIFFNESS_FIXED_POINT_SCALE}};
const STIFFNESS_INV_FIXED_POINT_SCALE: f32 = {{STIFFNESS_INV_FIXED_POINT_SCALE}};
const STIFFNESS_COARSE_SHIFT: u32 = {{STIFFNESS_COARSE_SHIFT}}u;
const STIFFNESS_FINE_MASK: i32 = (1i << STIFFNESS_COARSE_SHIFT) - 1i;
const STIFFNESS_COARSE_UNIT: f32 = f32(1i << STIFFNESS_COARSE_SHIFT);
