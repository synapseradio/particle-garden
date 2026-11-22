// The last pass of the mesh's FFT round trip: one row of the long-range mesh per workgroup.

//! import lr_params
//! import lr_grid
//! import lr_fft

//! bindings

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn transformRowsInverse(@builtin(workgroup_id) groupId: vec3<u32>,
                        @builtin(local_invocation_id) localId: vec3<u32>) {
  let row = groupId.x;
  let species = groupId.z;
  if (row >= params.gridH || species >= params.speciesCount) {
    return;
  }
  let n = params.gridW;
  let base = lrSpeciesBase(species, params) + row * n;
  let tid = localId.x;

  for (var i: u32 = tid; i < n; i = i + {{WORKGROUP_SIZE}}u) {
    line[i] = srcSpectrum[base + i];
  }
  workgroupBarrier();

  let finalBase = lrRunStages(n, tid, 1.0);
  // The potential lands real: the imaginary part is zero up to rounding,
  // because the density was real and every stage since preserved the
  // conjugate symmetry that makes it so.
  for (var i: u32 = tid; i < n; i = i + {{WORKGROUP_SIZE}}u) {
    dstPotential[base + i] = line[finalBase + i].x;
  }
}
