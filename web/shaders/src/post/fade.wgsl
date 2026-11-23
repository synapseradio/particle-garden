// Fades the previous trail frame toward the background, reprojected through
// the previous camera. fadeAmount 0.0 clears, 1.0 keeps the previous frame.

//! import fade_params
//! import camera_transform

//! bindings

const POSITIONS = array<vec2f, 3>(
  vec2f(-1.0, -1.0),
  vec2f( 3.0, -1.0),
  vec2f(-1.0,  3.0),
);

struct VertexOutput {
  @builtin(position) position: vec4f,
  @location(0) uv: vec2f,
};

@vertex
fn vs_main(@builtin(vertex_index) id: u32) -> VertexOutput {
  var output: VertexOutput;
  output.position = vec4f(POSITIONS[id], 0.0, 1.0);
  output.uv = (POSITIONS[id] + 1.0) * 0.5;
  output.uv.y = 1.0 - output.uv.y;
  return output;
}

@fragment
fn fs_main(input: VertexOutput) -> @location(0) vec4f {
  let worldSize = vec2f(cam.worldWidth, cam.worldHeight);

  // The trail texture is in screen space, so without reprojection trails stay
  // welded to the screen while the world pans. Both cameras are needed: a UV
  // offset is exact only at constant zoom. At a still camera the transforms
  // are inverses and this returns input.uv.
  let worldHere = cameraScreenUvToWorld(input.uv, cam, worldSize);
  let reprojectedUv = cameraWorldToScreenUv(worldHere, prevCam, worldSize);

  let prev = textureSample(prevFrame, prevSampler, reprojectedUv);

  let bgRgb = vec3f(0.04, 0.04, 0.06);
  let fadedRgb = mix(bgRgb, prev.rgb, params.fadeAmount);
  let fadedAlpha = prev.a * params.fadeAmount;
  return vec4f(fadedRgb, fadedAlpha);
}
