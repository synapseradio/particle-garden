// Adds the trail and the blurred bloom as emissive light, grades it with
// tonemap_grade, and alpha-blends over the flat background clear in the swap
// chain.

//! import tonemap_params
//! import tonemap_grade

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
  let trail = textureSample(trailTexture, texSampler, input.uv);
  let bloom = textureSample(bloomTexture, texSampler, input.uv).rgb;

  let light = trail.rgb + bloom * params.bloomIntensity;
  let color = tonemapGrade(light, params);

  // Bright, particle-covered pixels paint over the background; empty pixels
  // stay transparent.
  let coverage = clamp(max(trail.a, luminance(bloom)), 0.0, 1.0);
  return vec4f(color, coverage);
}
