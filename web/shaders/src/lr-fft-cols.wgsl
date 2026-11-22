// The second axis of the mesh's 2D FFT: one column of the long-range mesh per workgroup.

//! import lr_params
//! import lr_grid
//! import lr_fft

//! bindings

// One column: `column` picks the x, and consecutive entries step by the live
// width.
fn lrTransformColumn(groupId: vec3<u32>, localId: vec3<u32>, dirSign: f32) {
  let column = groupId.x;
  let species = groupId.z;
  if (column >= params.gridW || species >= params.speciesCount) {
    return;
  }
  let n = params.gridH;
  let base = lrSpeciesBase(species, params) + column;
  let stride = params.gridW;
  let tid = localId.x;

  for (var i: u32 = tid; i < n; i = i + {{WORKGROUP_SIZE}}u) {
    line[i] = srcSpectrum[base + i * stride];
  }
  workgroupBarrier();

  let finalBase = lrRunStages(n, tid, dirSign);
  for (var i: u32 = tid; i < n; i = i + {{WORKGROUP_SIZE}}u) {
    dstSpectrum[base + i * stride] = line[finalBase + i];
  }
}

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn transformCols(@builtin(workgroup_id) groupId: vec3<u32>,
                 @builtin(local_invocation_id) localId: vec3<u32>) {
  lrTransformColumn(groupId, localId, -1.0);
}

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn transformColsInverse(@builtin(workgroup_id) groupId: vec3<u32>,
                        @builtin(local_invocation_id) localId: vec3<u32>) {
  lrTransformColumn(groupId, localId, 1.0);
}
