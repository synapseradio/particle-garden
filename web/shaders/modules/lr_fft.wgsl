// Butterfly stages of one line of the long-range mesh FFT, shared by the row
// and column transforms.

const PI: f32 = 3.141592653589793;

// 2N entries at the largest line the declared mesh sizes allow. WGSL array
// extents must be const-expressions (https://www.w3.org/TR/WGSL/#array-types);
// the live length comes from the uniform and the tail past it is untouched.
var<workgroup> line: array<vec2<f32>, {{LR_FFT_SHARED}}u>;

// Runs the stages over what the caller loaded into `line`; returns the base of
// the half holding the result.
fn lrRunStages(n: u32, tid: u32, dirSign: f32) -> u32 {
  let half = n / 2u;
  var ns: u32 = 1u;
  var stage: u32 = 0u;
  while (ns < n) {
    let readBase = select(0u, n, (stage & 1u) == 1u);
    let writeBase = n - readBase;
    for (var j: u32 = tid; j < half; j = j + {{WORKGROUP_SIZE}}u) {
      let k = j & (ns - 1u);
      let angle = dirSign * PI * f32(k) / f32(ns);
      let twiddle = vec2<f32>(cos(angle), sin(angle));
      let v0 = line[readBase + j];
      let v1 = line[readBase + j + half];
      let w = vec2<f32>(v1.x * twiddle.x - v1.y * twiddle.y,
                        v1.x * twiddle.y + v1.y * twiddle.x);
      let dst = (j - k) * 2u + k;
      line[writeBase + dst] = v0 + w;
      line[writeBase + dst + ns] = v0 - w;
    }
    workgroupBarrier();
    ns = ns * 2u;
    stage = stage + 1u;
  }
  return select(0u, n, (stage & 1u) == 1u);
}
