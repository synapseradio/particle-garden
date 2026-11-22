// The first pass of the mesh's FFT round trip: one row of the long-range mesh per workgroup.

//! import lr_params
//! import lr_grid
//! import lr_fft

//! bindings

const INV_LR_DENSITY_SCALE: f32 = {{LR_INV_DENSITY_SCALE}};

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn transformRows(@builtin(workgroup_id) groupId: vec3<u32>,
                 @builtin(local_invocation_id) localId: vec3<u32>) {
  let row = groupId.x;
  let species = groupId.z;
  if (row >= params.gridH || species >= params.speciesCount) {
    return;
  }
  let n = params.gridW;
  let base = lrSpeciesBase(species, params) + row * n;
  let tid = localId.x;

  // The deposit's accumulator is the only real-valued input in the chain, and
  // the only place its fixed-point scale is undone.
  for (var i: u32 = tid; i < n; i = i + {{WORKGROUP_SIZE}}u) {
    line[i] = vec2<f32>(f32(srcDensity[base + i]) * INV_LR_DENSITY_SCALE, 0.0);
  }
  workgroupBarrier();

  let finalBase = lrRunStages(n, tid, -1.0);
  for (var i: u32 = tid; i < n; i = i + {{WORKGROUP_SIZE}}u) {
    dstSpectrum[base + i] = line[finalBase + i];
  }
}
