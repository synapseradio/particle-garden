// Copies whole particle structs into cell order so the forces pass reads
// neighbors sequentially.

//! import particle
//! import grid_params
//! import cell_index

//! bindings

@compute @workgroup_size({{WORKGROUP_SIZE}})
fn main(@builtin(global_invocation_id) global_id: vec3<u32>) {
  let originalIdx = global_id.x;

  if (originalIdx >= params.particleCount) {
    return;
  }

  let p = srcParticles[originalIdx];

  let cellIdx = computeCellIndex(p.pos, params);

  // Each atomicAdd claims a distinct slot in the cell's span.
  let dstIdx = atomicAdd(&fillOffsets[cellIdx], 1u);

  dstParticlesSorted[dstIdx] = p;

  sortedIndices[dstIdx] = originalIdx;
}
