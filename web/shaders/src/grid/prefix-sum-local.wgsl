// Blelloch exclusive scan within each workgroup block (Blelloch 1990:
// https://www.cs.cmu.edu/~scandal/papers/CMU-CS-90-190.html). Writes block-local
// prefix sums to offsets and each block's total to blockSums.

//! import scan_params

//! bindings

const BLOCK_SIZE: u32 = {{WORKGROUP_SIZE}}u;

var<workgroup> temp: array<u32, BLOCK_SIZE>;

@compute @workgroup_size({{WORKGROUP_SIZE}})
fn main(
  @builtin(global_invocation_id) globalId: vec3<u32>,
  @builtin(local_invocation_id) localId: vec3<u32>,
  @builtin(workgroup_id) workgroupId: vec3<u32>
) {
  let tid = localId.x;
  let gid = globalId.x;
  let blockIdx = workgroupId.x;

  if (gid < params.numCells) {
    temp[tid] = data[gid];
  } else {
    temp[tid] = 0u;
  }
  workgroupBarrier();

  var offset = 1u;
  for (var d = BLOCK_SIZE >> 1u; d > 0u; d >>= 1u) {
    workgroupBarrier();
    if (tid < d) {
      let ai = offset * (2u * tid + 1u) - 1u;
      let bi = offset * (2u * tid + 2u) - 1u;
      temp[bi] += temp[ai];
    }
    offset <<= 1u;
  }

  // The block sum is stored before the last element is cleared.
  if (tid == 0u) {
    blockSums[blockIdx] = temp[BLOCK_SIZE - 1u];
    temp[BLOCK_SIZE - 1u] = 0u;
  }
  workgroupBarrier();

  for (var d = 1u; d < BLOCK_SIZE; d <<= 1u) {
    offset >>= 1u;
    workgroupBarrier();
    if (tid < d) {
      let ai = offset * (2u * tid + 1u) - 1u;
      let bi = offset * (2u * tid + 2u) - 1u;
      let t = temp[ai];
      temp[ai] = temp[bi];
      temp[bi] += t;
    }
  }
  workgroupBarrier();

  if (gid < params.numCells) {
    offsets[gid] = temp[tid];
  }
}
