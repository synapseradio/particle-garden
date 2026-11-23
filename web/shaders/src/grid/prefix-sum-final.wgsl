// Adds each block's offset to its local prefix sums, completing the global
// exclusive scan.

//! import scan_params

//! bindings

@compute @workgroup_size({{WORKGROUP_SIZE}})
fn main(
  @builtin(global_invocation_id) globalId: vec3<u32>,
  @builtin(workgroup_id) workgroupId: vec3<u32>
) {
  let gid = globalId.x;

  if (gid >= params.numCells) {
    return;
  }

  let blockIdx = workgroupId.x;
  offsets[gid] = offsets[gid] + blockOffsets[blockIdx];
}
