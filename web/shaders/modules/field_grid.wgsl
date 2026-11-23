// The reaction-diffusion field's grid contract: dimensions, toroidal wrap,
// world-to-cell mapping, cell index and inhibitor gradient.
//
// The ping-pong textures are rgba16float: WebGPU does not permit rg16float as a
// write-only storage texture (https://www.w3.org/TR/webgpu/#plain-color-formats),
// and rgba16float is the nearest storage+sampled+filterable half-float format.
// .r is activator, .g inhibitor, .ba reserved.

// Unsigned for compute bounds checks, signed for cell arithmetic.
const FIELD_DIMS: vec2<i32> = vec2<i32>({{FIELD_W}}, {{FIELD_H}});
const FIELD_DIMS_U: vec2<u32> = vec2<u32>({{FIELD_W}}u, {{FIELD_H}}u);

// Mirrors field_core.fieldWrap per axis. Floor-mod: WGSL's `%` truncates
// (https://www.w3.org/TR/WGSL/#arithmetic-expr), so `(cell + dims) % dims`
// survives only one span of negativity.
fn fieldWrap(cell: vec2<i32>) -> vec2<i32> {
  return ((cell % FIELD_DIMS) + FIELD_DIMS) % FIELD_DIMS;
}

// The field spans the world rect; the clamp absorbs a position exactly on the
// far edge.
fn fieldCellFor(pos: vec2<f32>, worldSize: vec2<f32>) -> vec2<i32> {
  let cellF = pos / worldSize * vec2<f32>(FIELD_DIMS);
  return clamp(vec2<i32>(cellF), vec2<i32>(0), FIELD_DIMS - vec2<i32>(1));
}

fn fieldCellIndex(cell: vec2<i32>) -> u32 {
  return u32(cell.y) * FIELD_DIMS_U.x + u32(cell.x);
}

// Wrapped, so a read across the seam is continuous.
fn fieldInhibitorAt(field: texture_2d<f32>, cell: vec2<i32>) -> f32 {
  return textureLoad(field, fieldWrap(cell), 0).y;
}

// +y is south, matching the texture's row order.
fn fieldInhibitorGradient(field: texture_2d<f32>, cell: vec2<i32>) -> vec2<f32> {
  let east = fieldInhibitorAt(field, cell + vec2<i32>(1, 0));
  let west = fieldInhibitorAt(field, cell - vec2<i32>(1, 0));
  let south = fieldInhibitorAt(field, cell + vec2<i32>(0, 1));
  let north = fieldInhibitorAt(field, cell - vec2<i32>(0, 1));
  return vec2<f32>((east - west) * 0.5, (south - north) * 0.5);
}
