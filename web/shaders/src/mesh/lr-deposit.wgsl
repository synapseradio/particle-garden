// Spreads the population onto the long-range mesh, one unit of charge per particle.

//! import particle
//! import grid_params
//! import lr_params
//! import lr_grid

//! bindings

const LR_DENSITY_SCALE: f32 = {{LR_DENSITY_SCALE}};

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn depositCharge(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let particleIdx = globalId.x;

  // Threads past the active count own no particle.
  if (particleIdx >= grid.particleCount) {
    return;
  }

  let particle = particles[particleIdx];
  if (particle.species >= params.speciesCount) {
    return;
  }

  let assignment = lrAssign(particle.pos, params);
  let base = lrSpeciesBase(particle.species, params);

  // Four bracketing cells, weights summing to one; lrAssign wraps the cells at
  // the seam.
  atomicAdd(&lrDensity[base + assignment.cells.x],
    i32(assignment.weights.x * LR_DENSITY_SCALE));
  atomicAdd(&lrDensity[base + assignment.cells.y],
    i32(assignment.weights.y * LR_DENSITY_SCALE));
  atomicAdd(&lrDensity[base + assignment.cells.z],
    i32(assignment.weights.z * LR_DENSITY_SCALE));
  atomicAdd(&lrDensity[base + assignment.cells.w],
    i32(assignment.weights.w * LR_DENSITY_SCALE));
}
