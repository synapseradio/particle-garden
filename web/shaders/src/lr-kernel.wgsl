// Solves the species mix in k-space: Phi_r(k) = G(k) * sum over s of A[r][s] * rho_s(k).
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#lr-kernelwgsl

//! import particle
//! import sim_params
//! import lr_params
//! import lr_grid

@group(0) @binding(0) var<storage, read> srcSpectrum: array<vec2<f32>>;
@group(0) @binding(1) var<storage, read_write> dstSpectrum: array<vec2<f32>>;
@group(0) @binding(2) var<uniform> params: LrParams;
@group(0) @binding(3) var<uniform> sim: SimParams;

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn mixSpectra(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let cells = params.gridW * params.gridH;
  let cell = globalId.x;
  if (cell >= cells) {
    return;
  }

  let bin = vec2<u32>(cell % params.gridW, cell / params.gridW);
  let kernel = lrKernel(lrWavenumber(bin, params), params);

  // Every source species at this bin, held while the receivers are written.
  var sources: array<vec2<f32>, {{MAX_SPECIES}}>;
  for (var s: u32 = 0u; s < params.speciesCount; s = s + 1u) {
    sources[s] = srcSpectrum[s * cells + cell];
  }

  for (var r: u32 = 0u; r < params.speciesCount; r = r + 1u) {
    var acc = vec2<f32>(0.0, 0.0);
    for (var s: u32 = 0u; s < params.speciesCount; s = s + 1u) {
      let matrixIdx = r * MAX_SPECIES + s;
      let entry = sim.attractionMatrix[matrixIdx / 4u][matrixIdx % 4u];
      acc = acc + entry * sources[s];
    }
    dstSpectrum[r * cells + cell] = acc * kernel;
  }
}
