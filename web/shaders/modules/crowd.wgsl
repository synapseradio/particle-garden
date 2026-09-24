// The crowd delta buffer's per-particle stride, shared by forces.wgsl, which
// accumulates into it, and integrate.wgsl, which reads it back.

// Word map per particle: 0 crowd, 1 stiffnessFine, 2 stiffnessCoarse,
// 3 loop-slope fine, 4 loop-slope coarse.
const CROWD_DENSITY_DELTA_WORDS: u32 = {{CROWD_DENSITY_DELTA_WORDS}}u;
