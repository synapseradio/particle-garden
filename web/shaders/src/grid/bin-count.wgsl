//! import particle
//! import grid_params
//! import cell_index

//! bindings

@compute @workgroup_size({{WORKGROUP_SIZE}})
fn main(@builtin(global_invocation_id) global_id: vec3<u32>) {
  let particleIdx = global_id.x;

  if (particleIdx >= params.particleCount) {
    return;
  }

  let p = particles[particleIdx];

  let cellIdx = computeCellIndex(p.pos, params);

  atomicAdd(&cellCounts[cellIdx], 1u);
}
