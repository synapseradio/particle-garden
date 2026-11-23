// Writes the initial reaction-diffusion state into the field texture.

//! import field_params
//! import field_grid

//! bindings

const SEED_BLOB_COUNT: u32 = {{RD_SEED_BLOB_COUNT}}u;
const SEED_BLOB_RADIUS: f32 = {{RD_SEED_BLOB_RADIUS}};
const SEED_CORE_ACTIVATOR: f32 = {{RD_SEED_CORE_ACTIVATOR}};
const SEED_CORE_INHIBITOR: f32 = {{RD_SEED_CORE_INHIBITOR}};

// Initial values for the reserved channels .b/.a; Gray-Scott uses neither.
const RESERVED_CHANNEL_B_INITIAL: f32 = 0.0;
const RESERVED_CHANNEL_A_INITIAL: f32 = 1.0;

// Mirrors field_core.rdSeedHash (lowbias32).
fn seedHash(value: u32) -> u32 {
  var mixed = value;
  mixed = mixed ^ (mixed >> 16u);
  mixed = mixed * 0x7feb352du;
  mixed = mixed ^ (mixed >> 15u);
  mixed = mixed * 0x846ca68bu;
  mixed = mixed ^ (mixed >> 16u);
  return mixed;
}

// Mirrors field_core.rdSeedBlobCenter, on integer cell coordinates.
fn seedBlobCenter(blobIndex: u32, nonce: u32) -> vec2<u32> {
  let stream = seedHash(blobIndex * 2u + 1u) ^ seedHash(nonce);
  return vec2<u32>(
    seedHash(stream) % FIELD_DIMS_U.x,
    seedHash(stream ^ 0x9e3779b9u) % FIELD_DIMS_U.y);
}

@compute @workgroup_size({{WORKGROUP_SIZE_FIELD_X}}, {{WORKGROUP_SIZE_FIELD_Y}}, 1)
fn seedField(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let cellX = globalId.x;
  let cellY = globalId.y;
  if (cellX >= FIELD_DIMS_U.x || cellY >= FIELD_DIMS_U.y) {
    return;
  }

  let nonce = u32(params.seedNonce);
  let width = f32(FIELD_DIMS.x);
  let height = f32(FIELD_DIMS.y);

  // Max over blobs, never a sum: overlapping blobs saturate at the core values
  // instead of stacking into the flooded regime.
  var coverage = 0.0;
  for (var blobIndex = 0u; blobIndex < SEED_BLOB_COUNT; blobIndex = blobIndex + 1u) {
    let center = seedBlobCenter(blobIndex, nonce);
    var dx = abs(f32(cellX) - f32(center.x));
    if (dx > width * 0.5) { dx = width - dx; }
    var dy = abs(f32(cellY) - f32(center.y));
    if (dy > height * 0.5) { dy = height - dy; }
    let distance = sqrt(dx * dx + dy * dy);
    let falloff = clamp((SEED_BLOB_RADIUS - distance) / (SEED_BLOB_RADIUS * 0.5), 0.0, 1.0);
    coverage = max(coverage, falloff);
  }

  let activator = 1.0 + (SEED_CORE_ACTIVATOR - 1.0) * coverage;
  let inhibitor = SEED_CORE_INHIBITOR * coverage;
  // A full reset has no source field to carry .b/.a from, so it writes initial
  // values.
  textureStore(dstField, vec2<i32>(i32(cellX), i32(cellY)),
    vec4<f32>(activator, inhibitor,
      RESERVED_CHANNEL_B_INITIAL, RESERVED_CHANNEL_A_INITIAL));
}
