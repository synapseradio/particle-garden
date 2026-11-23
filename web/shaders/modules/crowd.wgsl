// Words per particle: 0 crowd density, 1 stiffness D fine, 2 stiffness D
// coarse, 3 species velocity x, 4 species velocity y. The species words hold
// the species pair force alone, at the velocity scale, so integrate can apply
// the step limit to it and to nothing else.
const CROWD_DENSITY_DELTA_WORDS: u32 = {{CROWD_DENSITY_DELTA_WORDS}}u;

// Mirrors physics_core.crowdOnsetFade.
fn crowdOnsetFade(density: f32, onset: f32) -> f32 {
  return select(1.0, onset / density, density > onset);
}
