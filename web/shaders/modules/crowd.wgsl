// The crowd delta buffer's per-particle stride and the onset fade read from its
// crowd density, shared by forces.wgsl and integrate.wgsl.

// Word map per particle: 0 crowd density, 1 stiffness D fine, 2 stiffness D
// coarse, 3 species velocity x, 4 species velocity y. The species words hold
// the species pair force alone, at the velocity scale, so integrate can apply
// the step limit to it and to nothing else.
const CROWD_DENSITY_DELTA_WORDS: u32 = {{CROWD_DENSITY_DELTA_WORDS}}u;

// The share of its attraction a particle keeps past the crowd onset:
// min(1, onset / density). Mirrored by physics_core.crowdOnsetFade.
fn crowdOnsetFade(density: f32, onset: f32) -> f32 {
  return select(1.0, onset / density, density > onset);
}
