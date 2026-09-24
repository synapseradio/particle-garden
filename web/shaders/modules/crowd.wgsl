// The crowd delta buffer's per-particle stride and the world pressure law read
// from its crowd density, shared by forces.wgsl and integrate.wgsl.

// Word map per particle: 0 crowd density, 1 stiffness D fine, 2 stiffness D
// coarse, 3 loop source C fine, 4 loop source C coarse.
const CROWD_DENSITY_DELTA_WORDS: u32 = {{CROWD_DENSITY_DELTA_WORDS}}u;

// The pressure a particle at this smoothed crowd density carries. Mirrored by
// physics_core.crowdPressure, which the native suite checks.
fn crowdPressure(density: f32, onset: f32) -> f32 {
  let excess = max(density - onset, 0.0) / onset;
  return excess * excess;
}

// crowdPressure's slope in density, phi'(x) = 2*max(x - x_on, 0)/x_on^2.
// Mirrored by physics_core.crowdPressureSlope.
fn crowdPressureDerivative(density: f32, onset: f32) -> f32 {
  return 2.0 * max(density - onset, 0.0) / (onset * onset);
}
