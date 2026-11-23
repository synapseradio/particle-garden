// Fixed-point constants for atomic float accumulation on GPUs that lack float atomics.

const FIXED_POINT_SCALE: f32 = {{TUNABLE_FIXED_POINT_SCALE}};
const INV_FIXED_POINT_SCALE: f32 = {{TUNABLE_INV_FIXED_POINT_SCALE}};

const FRAME_DT_REFERENCE: f32 = {{FRAME_DT_REFERENCE}};

// The coarse velocity word counts 2^VELOCITY_COARSE_SHIFT fine quanta.
const VELOCITY_COARSE_SHIFT: u32 = {{VELOCITY_COARSE_SHIFT}}u;
const VELOCITY_FINE_MASK: i32 = (1i << VELOCITY_COARSE_SHIFT) - 1i;
const VELOCITY_COARSE_UNIT: f32 = f32(1i << VELOCITY_COARSE_SHIFT);

// SPH kernel density only; derived from MAX_PARTICLES.
const SPH_DENSITY_FIXED_POINT_SCALE: f32 = {{SPH_DENSITY_FIXED_POINT_SCALE}};
const SPH_DENSITY_INV_FIXED_POINT_SCALE: f32 = {{SPH_DENSITY_INV_FIXED_POINT_SCALE}};

// Crowd density only: forces.wgsl encodes, integrate.wgsl decodes. A wrapped
// negative density hands log(1 + d) a negative argument, and the NaN spreads
// through every force in the frame.
const CROWD_DENSITY_FIXED_POINT_SCALE: f32 = {{CROWD_DENSITY_FIXED_POINT_SCALE}};
const CROWD_DENSITY_INV_FIXED_POINT_SCALE: f32 = {{CROWD_DENSITY_INV_FIXED_POINT_SCALE}};

// Stiffness words: forces.wgsl encodes each pair's radial slope, split like
// the velocity words; integrate.wgsl decodes the sum and holds the step to
// PRESSURE_STEP_BOUND. The slope is not a velocity delta, so it has its own
// scale (src/world/config_ranges.nim).
const STIFFNESS_FIXED_POINT_SCALE: f32 = {{STIFFNESS_FIXED_POINT_SCALE}};
const STIFFNESS_INV_FIXED_POINT_SCALE: f32 = {{STIFFNESS_INV_FIXED_POINT_SCALE}};
const STIFFNESS_COARSE_SHIFT: u32 = {{STIFFNESS_COARSE_SHIFT}}u;
const STIFFNESS_FINE_MASK: i32 = (1i << STIFFNESS_COARSE_SHIFT) - 1i;
const STIFFNESS_COARSE_UNIT: f32 = f32(1i << STIFFNESS_COARSE_SHIFT);
