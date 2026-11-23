// The long-range mesh's grid contract: toroidal wrap, cell index, species stride, cloud-in-cell assignment.

//! import lr_params

// Mirrors long_range_core.lrWrapCell per axis. Floor-mod: WGSL's `%` truncates
// (https://www.w3.org/TR/WGSL/#arithmetic-expr), so `(cell + dims) % dims`
// survives only one span of negativity.
fn lrWrapCell(cell: vec2<i32>, dims: vec2<i32>) -> vec2<i32> {
  return ((cell % dims) + dims) % dims;
}

// Indexes one species' slice over the live width.
fn lrCellIndex(cell: vec2<i32>, gridW: u32) -> u32 {
  return u32(cell.y) * gridW + u32(cell.x);
}

// The stride is the live cell count, not the allocated one, which keeps the
// used region compact at every mesh size.
fn lrSpeciesBase(species: u32, params: LrParams) -> u32 {
  return species * params.gridW * params.gridH;
}

// Cloud-in-cell: the four cells whose centres bracket a position, already
// wrapped, with bilinear weights summing to one. Nearest-cell would step at
// every cell boundary, and the force is a gradient of this field, so particles
// would fall into lanes at the cell size. The force reads the same cells and
// weights, so momentum cancels exactly under a symmetric matrix.
struct LrAssignment {
  cells: vec4<u32>,    // (x0,y0), (x1,y0), (x0,y1), (x1,y1)
  weights: vec4<f32>,
};

fn lrAssign(pos: vec2<f32>, params: LrParams) -> LrAssignment {
  let dims = vec2<i32>(i32(params.gridW), i32(params.gridH));
  let cellSize = vec2<f32>(params.worldWidth / f32(params.gridW),
                           params.worldHeight / f32(params.gridH));
  // Cell centres sit at (i + 0.5) cells, so shift half a cell before the floor.
  let uv = pos / cellSize - vec2<f32>(0.5, 0.5);
  let base = vec2<i32>(floor(uv));
  let frac = uv - vec2<f32>(base);

  let low = lrWrapCell(base, dims);
  let high = lrWrapCell(base + vec2<i32>(1, 1), dims);

  var assignment: LrAssignment;
  assignment.cells = vec4<u32>(
    lrCellIndex(vec2<i32>(low.x, low.y), params.gridW),
    lrCellIndex(vec2<i32>(high.x, low.y), params.gridW),
    lrCellIndex(vec2<i32>(low.x, high.y), params.gridW),
    lrCellIndex(vec2<i32>(high.x, high.y), params.gridW));
  assignment.weights = vec4<f32>(
    (1.0 - frac.x) * (1.0 - frac.y),
    frac.x * (1.0 - frac.y),
    (1.0 - frac.x) * frac.y,
    frac.x * frac.y);
  return assignment;
}

// Folds a bin index into [-extent/2, extent/2): bins above the half point are
// negative frequencies.
fn lrFoldBin(index: u32, extent: u32) -> f32 {
  if (index >= extent / 2u) {
    return f32(i32(index) - i32(extent));
  }
  return f32(index);
}

// Radians per world unit. A power-of-two grid over a 16:9 world cannot have
// square cells, so a wavenumber taken from the bin index instead of the world
// extent stretches the force along one axis, with no other symptom.
fn lrWavenumber(bin: vec2<u32>, params: LrParams) -> vec2<f32> {
  let TWO_PI: f32 = 6.283185307179586;
  let m = lrFoldBin(bin.x, params.gridW);
  let n = lrFoldBin(bin.y, params.gridH);
  return vec2<f32>(TWO_PI * m / params.worldWidth,
                   TWO_PI * n / params.worldHeight);
}

// G(k) = exp(-|k|^2 sigma^2 / 2) / (|k|^2 + 1/lambda^2) / (W*H), G(0) = 0.
// G(0) = 0 at every reach keeps the force answering density contrast, not
// absolute density, so adding particles uniformly moves nothing. The inverse
// transform's 1/(W*H) rides here.
fn lrKernel(k: vec2<f32>, params: LrParams) -> f32 {
  let kSq = dot(k, k);
  if (kSq == 0.0) {
    return 0.0;
  }
  return exp(-kSq * params.softening * params.softening * 0.5) *
    params.invCells / (kSq + params.invReachSq);
}
