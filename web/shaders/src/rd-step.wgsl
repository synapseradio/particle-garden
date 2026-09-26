// Advances the two-channel reaction-diffusion field one explicit-Euler Gray-Scott step.
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#rd-stepwgsl

//! import field_params
//! import reaction_params
//! import field_grid

@group(0) @binding(0) var srcField: texture_2d<f32>;
// rgba16float format rationale: field_grid.wgsl.
@group(0) @binding(1) var dstField: texture_storage_2d<rgba16float, write>;
@group(0) @binding(2) var<uniform> params: FieldParams;
@group(0) @binding(3) var<uniform> reaction: ReactionParams;

// The reaction constant set. Gray-Scott is the only member with an
// implementation; a second reaction becomes a second constant and a second
// branch in rdStep, without touching a binding, a layout, or the manifest.
const REACTION_GRAY_SCOTT: u32 = 0u;

fn loadCellFull(coord: vec2<i32>) -> vec4<f32> {
  // Toroidal wrap so the field is seamless, matching the wrapping world.
  return textureLoad(srcField, fieldWrap(coord), 0);
}

fn loadCell(coord: vec2<i32>) -> vec2<f32> {
  // Only the reacting channels. Neighbors contribute to the Laplacian and
  // nothing else, so their reserved channels are never read.
  return loadCellFull(coord).xy;
}

@compute @workgroup_size({{WORKGROUP_SIZE_FIELD_X}}, {{WORKGROUP_SIZE_FIELD_Y}}, 1)
fn rdStep(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let cellX = i32(globalId.x);
  let cellY = i32(globalId.y);
  if (cellX >= FIELD_DIMS.x || cellY >= FIELD_DIMS.y) {
    return;
  }

  let centerFull = loadCellFull(vec2<i32>(cellX, cellY));
  let center = centerFull.xy;
  let north = loadCell(vec2<i32>(cellX, cellY - 1));
  let south = loadCell(vec2<i32>(cellX, cellY + 1));
  let east = loadCell(vec2<i32>(cellX + 1, cellY));
  let west = loadCell(vec2<i32>(cellX - 1, cellY));
  let ne = loadCell(vec2<i32>(cellX + 1, cellY - 1));
  let nw = loadCell(vec2<i32>(cellX - 1, cellY - 1));
  let se = loadCell(vec2<i32>(cellX + 1, cellY + 1));
  let sw = loadCell(vec2<i32>(cellX - 1, cellY + 1));

  // Normalized 9-point Laplacian per channel (field_core.laplacian9), computed
  // for both activator (.x) and inhibitor (.y) at once.
  let laplacian = 0.2 * (north + south + east + west)
    + 0.05 * (ne + nw + se + sw) - center;

  let activator = center.x;
  let inhibitor = center.y;

  var nextA = activator;
  var nextB = inhibitor;

  if (u32(reaction.reactionKind) == REACTION_GRAY_SCOTT) {
    // Gray-Scott — mirrors field_core.grayScottStep.
    let reactionTerm = activator * inhibitor * inhibitor;
    nextA = activator + params.deltaT * (
      params.diffusionA * laplacian.x - reactionTerm + params.feed * (1.0 - activator));
    nextB = inhibitor + params.deltaT * (
      params.diffusionB * laplacian.y + reactionTerm - (params.feed + params.kill) * inhibitor);
  }

  // Reserved channels carried through, never overwritten with literals: a
  // multi-channel reaction needs them to survive every substep, and writing
  // constants here would erase them at every step.
  textureStore(dstField, vec2<i32>(cellX, cellY),
    vec4<f32>(nextA, nextB, centerFull.z, centerFull.w));
}
