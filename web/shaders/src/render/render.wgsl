// Draws particles by vertex pulling: no vertex or index buffer; each of the
// 6*particleCount vertices reads its Particle from a storage buffer. After
// lisyarus:
// https://lisyarus.github.io/blog/posts/particle-life-simulation-in-browser-using-webgpu.html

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

// Half-neighbor iteration halves the density a full 9-cell count would give;
// 0.07 reproduces the intended falloff at that half density (exp(-5 * 0.07) ~
// 0.70).
const SIZE_DECAY_RATE: f32 = 0.07;
// Substituted from camera_core.DENSITY_SIZE_FLOOR, which the visibility math
// reads.
const MIN_SIZE_MULTIPLIER: f32 = {{DENSITY_SIZE_FLOOR}};
const MAX_SIZE_MULTIPLIER: f32 = 1.3;

// Density-based brightness: lonely particles are dimmer
const BRIGHTNESS_GROWTH_RATE: f32 = 0.07;  // Mirrors SIZE_DECAY_RATE
const MIN_BRIGHTNESS: f32 = 0.44;
const MAX_BRIGHTNESS: f32 = 1.0;

// colors is sized from memory_layout.MAX_SPECIES by the bundler: an
// out-of-range uniform read may return a value from elsewhere in bounds instead
// of trapping (https://www.w3.org/TR/webgpu/#security-shader), so a short array
// would silently render the species past its end in the last species' colour.
//! bindings

// Tail length in particle radii at which the taper reaches full depth.
// Substituted from trail_core.TRAIL_TAPER_FULL_ELONGATION, which
// tests/test_trail_core.nim measures.
const TAPER_FULL_ELONGATION: f32 = {{TRAIL_TAPER_FULL_ELONGATION}};

struct VertexOutput {
  @builtin(position) position: vec4f,
  @location(0) @interpolate(flat) color: vec3f,
  @location(1) offset: vec2f,      // From particle center
  @location(2) alongN: f32,        // Capsule spine coordinate, radius units
  @location(3) elongN: f32,        // Tail length, radius units
};

@vertex
fn vs_main(@builtin(vertex_index) id: u32) -> VertexOutput {
  var output: VertexOutput;

  let particleId = id / 6u;
  let cornerId = id % 6u;

  let p = particles[particleId];

  let cornerOffset = OFFSETS[cornerId];

  let sizeMod = MIN_SIZE_MULTIPLIER + (MAX_SIZE_MULTIPLIER - MIN_SIZE_MULTIPLIER) * exp(-p.density * SIZE_DECAY_RATE);
  let pointSize = params.baseSize * sizeMod;
  let halfSize = pointSize * 0.5;

  let scale = params.resolution / params.worldSize;

  let speed = length(p.vel);
  let hasMotion = speed > 0.001 && params.trailLengthScale > 0.0;

  let velDir = select(vec2f(1.0, 0.0), p.vel / speed, hasMotion);
  let velPerp = vec2f(-velDir.y, velDir.x);

  let elongation = select(0.0, speed * params.trailLengthScale, hasMotion);

  // Tail vertices extend backward by the elongation; head vertices stay put.
  // The fragment reads the taper off the spine coordinates, so nothing here
  // branches on motion.
  let alongVel = select(cornerOffset.x * halfSize,
                        cornerOffset.x * halfSize - elongation,
                        cornerOffset.x < 0.0);
  let acrossVel = cornerOffset.y * halfSize;

  // Size and trail length reach clip space through this one offset, so they
  // scale together. The corner is built in pixels, divided into world units
  // here and multiplied by zoom in cameraToClip, so on-screen size tracks zoom;
  // glow.wgsl's radius takes the same path.
  let worldOffset = (velDir * alongVel + velPerp * acrossVel) / scale;

  // The image is chosen from the particle centre and the corner offset added
  // afterwards: wrapping the offset corner would tear a quad near the
  // half-world line. glow.wgsl must pick the same image from the same centre,
  // or its glow lands on the far side of the world.
  let normalizedPos = cameraToClip(p.pos, cam, params.worldSize) +
    cameraOffsetToClip(worldOffset, cam, params.worldSize);

  // Each species has its own depth band (0.1-0.9 split into MAX_SPECIES bands),
  // divided by the ceiling rather than the live count so bands never move when
  // the count changes.
  let speciesBandSize = 0.8 / f32(MAX_SPECIES);
  let speciesBase = 0.1 + f32(p.species) * speciesBandSize;
  let particleHash = fract(f32(particleId) * 0.6180339887);  // Golden ratio hash
  let zDepth = speciesBase + particleHash * speciesBandSize * 0.9;
  output.position = vec4f(normalizedPos.x, -normalizedPos.y, zDepth, 1.0);

  output.offset = cornerOffset;

  // halfSize > 0 always.
  output.alongN = alongVel / halfSize;
  output.elongN = elongation / halfSize;

  let speciesIdx = min(p.species, MAX_SPECIES - 1u);
  let speciesColor = colors[speciesIdx].rgb;

  let brightnessMod = MIN_BRIGHTNESS + (MAX_BRIGHTNESS - MIN_BRIGHTNESS) * (1.0 - exp(-p.density * BRIGHTNESS_GROWTH_RATE));
  output.color = speciesColor * brightnessMod;

  return output;
}

@fragment
fn fs_main(input: VertexOutput) -> @location(0) vec4f {
  // The spine runs from the head cap center (alongN = 0) to the tail cap center
  // (alongN = -elongN); at elongN = 0 the shape is a plain disc.
  let alongCoord = input.alongN - clamp(input.alongN, -input.elongN, 0.0);
  let capsuleDist = length(vec2f(alongCoord, input.offset.y));

  // fwidth runs before any discard to stay in uniform control flow. The hard
  // discard kills the square quad corners of sub-pixel particles.
  let edge = fwidth(capsuleDist);
  let shapeAlpha = 1.0 - smoothstep(1.0 - edge, 1.0, capsuleDist);

  if (capsuleDist > 1.0) {
    discard;
  }

  // The tail fades head to tip, and its depth grows with the tail rather than
  // switching on with it: speeds in a settled lattice oscillate across zero, so
  // full-depth taper on any non-zero tail would flash each particle between a
  // flat disc and a half-faded one. Mirrors trail_core.trailTaperAlpha, measured
  // by tests/test_trail_core.nim; the pair is hand-maintained.
  let spineU = clamp((1.0 - input.alongN) / (2.0 + input.elongN), 0.0, 1.0);
  let taperDepth = min(input.elongN / TAPER_FULL_ELONGATION, 1.0);
  let tailFade = 1.0 - taperDepth * (1.0 - sqrt(1.0 - spineU));

  let alpha = shapeAlpha * tailFade;

  if (alpha <= 0.0) {
    discard;
  }

  return vec4f(input.color, alpha);
}
