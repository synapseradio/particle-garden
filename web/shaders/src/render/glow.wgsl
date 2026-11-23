// Additive species-tinted halos with Gaussian falloff, drawn behind the trail
// blit. Shares render.wgsl's bind group; colors is read in the vertex stage
// only (binding 2 is vertex-only visibility).

//! import particle
//! import render_params
//! import camera_transform

const OFFSETS = array<vec2f, 6>(
  vec2f(-1.0, -1.0),
  vec2f( 1.0, -1.0),
  vec2f(-1.0,  1.0),
  vec2f(-1.0,  1.0),
  vec2f( 1.0, -1.0),
  vec2f( 1.0,  1.0),
);

//! bindings

struct VertexOutput {
  @builtin(position) position: vec4f,
  @location(0) offset: vec2f,
  @location(1) @interpolate(flat) densityFactor: f32,
  @location(2) @interpolate(flat) velocityFactor: f32,
  @location(3) @interpolate(flat) shadedTint: vec3f,
};

// Glow varies with density and motion: sparse and slow is dark, sparse and fast
// dim white, dense and slow warm, dense and fast bright white. The curve
// constants come from the TUNABLE_GLOW_ placeholders; the halo radius scale,
// falloff and warmth ceiling are runtime uniforms (user-facing sliders).

const VELOCITY_LOG_SCALE: f32 = {{TUNABLE_GLOW_VELOCITY_LOG_SCALE}};  // Lower = more room for slow velocities
const VELOCITY_BASE: f32 = {{TUNABLE_GLOW_VELOCITY_BASE}};            // Floor for stationary particles (< 1 = dimmer)

const DENSITY_SCALE: f32 = {{TUNABLE_GLOW_DENSITY_SCALE}};
const DENSITY_MIN: f32 = {{TUNABLE_GLOW_DENSITY_MIN}};
const DENSITY_MAX: f32 = {{TUNABLE_GLOW_DENSITY_MAX}};

const GLOW_DIVISOR: f32 = {{TUNABLE_GLOW_DIVISOR}};

// Dense warms, sparse stays neutral; params.glowWarmth is the ceiling.
const WARMTH_GREEN: f32 = {{TUNABLE_GLOW_WARMTH_GREEN}};
const WARMTH_BLUE: f32 = {{TUNABLE_GLOW_WARMTH_BLUE}};

@vertex
fn vs_main(@builtin(vertex_index) id: u32) -> VertexOutput {
  var output: VertexOutput;
  let particleId = id / 6u;
  let cornerId = id % 6u;

  let p = particles[particleId];
  let offset = OFFSETS[cornerId];

  let speed = length(p.vel);
  let velocityNorm = clamp(speed / max(params.maxVelocity, 0.0001), 0.0, 1.0);

  // At velocityGlowScale=1 and max velocity the radius is 50% larger.
  let scale = params.resolution / params.worldSize;
  let baseRadius = params.baseSize * params.glowRadiusScale;
  let velocityBoost = velocityNorm * params.velocityGlowScale * 0.5;
  let glowRadius = baseRadius * (1.0 + velocityBoost);
  // Reaches clip space by the same path as render.wgsl's offset, so glow radius
  // tracks particle size and trail length.
  let worldOffset = offset * glowRadius / scale;

  let speciesIndex = min(p.species, MAX_SPECIES - 1u);
  let tint = colors[speciesIndex].rgb;

  // The image is chosen from the centre, as in render.wgsl; if the two
  // disagreed, the glow would land on the far side of the world.
  let normalizedPos = cameraToClip(p.pos, cam, params.worldSize) +
    cameraOffsetToClip(worldOffset, cam, params.worldSize);

  // The position hash prevents z-fighting between similar particles.
  let posHash = fract(sin(dot(p.pos, vec2f(12.9898, 78.233))) * 43758.5453);
  let velZ = velocityNorm * 0.8;
  let densityZ = clamp(p.density * 0.1, 0.0, 0.19);
  let zDepth = clamp(velZ + densityZ + posHash * 0.001, 0.01, 0.99);
  output.position = vec4f(normalizedPos.x, -normalizedPos.y, zDepth, 1.0);
  output.offset = offset;

  // glowDensityFloor would lift the factor where density is unavailable;
  // forces.wgsl accumulates colony density every frame, so webgpu_render writes
  // the floor at 0 and the max is inert.
  let rawDensityFactor = clamp(p.density * DENSITY_SCALE, DENSITY_MIN, DENSITY_MAX);
  let densityFactor = max(rawDensityFactor, params.glowDensityFloor);
  output.densityFactor = densityFactor;

  // Velocity contribution grows as glow squared, so turning up glow makes
  // velocity differences more visible.
  let logVel = log(1.0 + velocityNorm * VELOCITY_LOG_SCALE) / log(1.0 + VELOCITY_LOG_SCALE);
  output.velocityFactor = VELOCITY_BASE + logVel * (1.0 - VELOCITY_BASE + params.velocityGlowScale * params.glowIntensity);

  // Fast particles bleach toward white; dense ones warm-shift (attenuating
  // green/blue) up to the params.glowWarmth ceiling.
  let whitened = mix(tint, vec3f(1.0, 1.0, 1.0), velocityNorm);
  let warmth = densityFactor * params.glowWarmth;
  let warmShift = vec3f(1.0, 1.0 - warmth * WARMTH_GREEN, 1.0 - warmth * WARMTH_BLUE);
  output.shadedTint = whitened * warmShift;

  return output;
}

@fragment
fn fs_main(input: VertexOutput) -> @location(0) vec4f {
  let l = length(input.offset);

  // fwidth runs before the discard to stay in uniform control flow; the discard
  // hides the square billboard.
  let edge = fwidth(l);
  let circleMask = 1.0 - smoothstep(1.0 - edge, 1.0, l);
  if (l > 1.0) {
    discard;
  }

  let gauss = exp(-params.glowFalloff * l * l);
  let alpha = gauss * circleMask * params.glowIntensity * input.densityFactor *
    input.velocityFactor / GLOW_DIVISOR;

  return vec4f(input.shadedTint * alpha, alpha);
}
