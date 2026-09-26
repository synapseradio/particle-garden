// Spreads the population onto the long-range mesh, one unit of charge per particle.
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#lr-depositwgsl

//! import particle
//! import grid_params
//! import lr_params
//! import lr_grid

@group(0) @binding(0) var<uniform> grid: GridParams;
@group(0) @binding(1) var<storage, read> particles: array<Particle>;
@group(0) @binding(2) var<storage, read_write> lrDensity: array<atomic<i32>>;
@group(0) @binding(3) var<uniform> params: LrParams;

const LR_DENSITY_SCALE: f32 = {{LR_DENSITY_SCALE}};

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn depositCharge(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let particleIdx = globalId.x;

  // grid.particleCount carries the active count; threads past it own no
  // particle.
  if (particleIdx >= grid.particleCount) {
    return;
  }

  let particle = particles[particleIdx];
  if (particle.species >= params.speciesCount) {
    return;
  }

  let assignment = lrAssign(particle.pos, params);
  let base = lrSpeciesBase(particle.species, params);

  // Four atomics, one per bracketing cell, the weights summing to one. The
  // mesh wraps, so a particle at the world's edge deposits across the seam
  // exactly as it would anywhere else — lrAssign already wrapped the cells.
  atomicAdd(&lrDensity[base + assignment.cells.x],
    i32(assignment.weights.x * LR_DENSITY_SCALE));
  atomicAdd(&lrDensity[base + assignment.cells.y],
    i32(assignment.weights.y * LR_DENSITY_SCALE));
  atomicAdd(&lrDensity[base + assignment.cells.z],
    i32(assignment.weights.z * LR_DENSITY_SCALE));
  atomicAdd(&lrDensity[base + assignment.cells.w],
    i32(assignment.weights.w * LR_DENSITY_SCALE));
}
