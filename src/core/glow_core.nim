# Mirror of web/shaders/src/render/glow.wgsl: the same arithmetic in the same
# order, since the halo runs in a fragment shader no native test reaches. A
# change to either side without the other is the review flag.
#
# `haloAlphaIntegralClamped` is the observable the glow sliders are measured
# through: display-clamped alpha summed over the halo's footprint, in pixels
# squared. A screen answers alpha only up to DISPLAY_ALPHA_MAX, so the raw
# integral keeps climbing through slider travel that shows nothing, which is the
# deadness the metric must see. The footprint is an area: the clamp acts per
# pixel, so a plain radial integral would be a quantity no clamp applies to.
#
# `GlowUniforms` carries the RenderParams fields the sliders write
# (RenderParamsLayout in src/gpu/gpu_types.nim). `GlowTuning` carries the
# {{TUNABLE_GLOW_*}} constants whose home is shader_config.nim's
# TuningConstants; `shader_config.glowTuning()` builds it from there.
#
# One place the mirror cannot follow: the shader antialiases the disc boundary
# over one pixel with `fwidth`, which a pure function lacks, so `circleMask` is
# a hard disc.

import std/math

type
  GlowTuning* = object
    velocityLogScale*: float  ## {{TUNABLE_GLOW_VELOCITY_LOG_SCALE}}
    velocityBase*: float      ## {{TUNABLE_GLOW_VELOCITY_BASE}}
    densityScale*: float      ## {{TUNABLE_GLOW_DENSITY_SCALE}}
    densityMin*: float        ## {{TUNABLE_GLOW_DENSITY_MIN}}
    densityMax*: float        ## {{TUNABLE_GLOW_DENSITY_MAX}}
    divisor*: float           ## {{TUNABLE_GLOW_DIVISOR}}
    warmthGreen*: float       ## {{TUNABLE_GLOW_WARMTH_GREEN}}
    warmthBlue*: float        ## {{TUNABLE_GLOW_WARMTH_BLUE}}

  GlowUniforms* = object
    ## Every one but baseSize is a user-facing slider; baseSize is the drawn size
    ## in pixels, written as `particleSize + 1`.
    baseSize*: float
    glowIntensity*: float
    velocityGlowScale*: float
    glowRadiusScale*: float
    glowFalloff*: float
    glowWarmth*: float
    glowDensityFloor*: float
      ## Lifts the density factor where density is unavailable; every world
      ## measures density, so the renderer writes zero and this is inert.

const
  DISPLAY_ALPHA_MAX* = 1.0
    ## The alpha a screen answers; beyond it the halo brightens numerically and
    ## shows nothing, which the clamped integral refuses to count.
  HALO_INTEGRAL_SAMPLES* = 1024
    ## Midpoint-rule intervals across the halo radius; the integrand is smooth
    ## except where the clamp engages, so the rule's error stays orders below the
    ## suite's tolerances.
  MAX_VELOCITY_GUARD* = 0.0001
    ## glow.wgsl's `max(params.maxVelocity, 0.0001)`: a zero ceiling divides by
    ## this rather than by zero.
  VELOCITY_RADIUS_BOOST* = 0.5
    ## glow.wgsl's half: at full speed the halo grows by half the velocity
    ## coupling, so the coupling's maximum is a 2.5x halo rather than a 6x one.

func normalizedVelocity*(speed, maxVelocity: float): float =
  clamp(speed / max(maxVelocity, MAX_VELOCITY_GUARD), 0.0, 1.0)

func baseHaloRadius*(uniforms: GlowUniforms): float =
  ## It multiplies the particle's own size, so halo, particle and trail move together.
  uniforms.baseSize * uniforms.glowRadiusScale

func haloRadius*(uniforms: GlowUniforms; velocityNorm: float): float =
  baseHaloRadius(uniforms) *
    (1.0 + velocityNorm * uniforms.velocityGlowScale * VELOCITY_RADIUS_BOOST)

func haloDiscArea*(uniforms: GlowUniforms; velocityNorm: float): float =
  ## Also the ceiling on the clamped integral, since no pixel inside it displays
  ## more than DISPLAY_ALPHA_MAX.
  let radius = haloRadius(uniforms, velocityNorm)
  PI * radius * radius

func circleMask*(offsetLength: float): float =
  ## The shader's one-pixel antialiased edge needs screen derivatives; this is
  ## that edge in the limit, which is what the discard leaves for every pixel but
  ## the boundary's own.
  if offsetLength > 1.0: 0.0 else: 1.0

func densityFactor*(tuning: GlowTuning; uniforms: GlowUniforms;
    density: float): float =
  ## A dense neighbourhood glows; a sparse one keeps a floor so a lone particle stays visible.
  let measured = clamp(density * tuning.densityScale, tuning.densityMin,
    tuning.densityMax)
  max(measured, uniforms.glowDensityFloor)

func velocityFactor*(tuning: GlowTuning; uniforms: GlowUniforms;
    velocityNorm: float): float =
  ## The log curve gives slow particles room; glowIntensity inside the coupling
  ## term makes a moving particle's alpha grow as intensity squared.
  let logVelocity = ln(1.0 + velocityNorm * tuning.velocityLogScale) /
    ln(1.0 + tuning.velocityLogScale)
  tuning.velocityBase + logVelocity *
    (1.0 - tuning.velocityBase +
      uniforms.velocityGlowScale * uniforms.glowIntensity)

func haloAlpha*(tuning: GlowTuning; uniforms: GlowUniforms;
    offsetLength, velocityNorm, density: float): float =
  ## `offsetLength` is in units of the halo radius. Unbounded above: the
  ## additive blend takes whatever this returns, and the display stops answering.
  let gauss = exp(-uniforms.glowFalloff * offsetLength * offsetLength)
  gauss * circleMask(offsetLength) * uniforms.glowIntensity *
    densityFactor(tuning, uniforms, density) *
    velocityFactor(tuning, uniforms, velocityNorm) / tuning.divisor

func haloWarmth*(tuning: GlowTuning; uniforms: GlowUniforms;
    density: float): float =
  ## Density drives it and the glowWarmth slider ceilings it, since the density
  ## factor cannot exceed tuning.densityMax.
  densityFactor(tuning, uniforms, density) * uniforms.glowWarmth

func warmShift*(tuning: GlowTuning; warmth: float): tuple[r, g, b: float] =
  ## Warmth takes green and blue away and never adds; red passes untouched.
  (r: 1.0,
   g: 1.0 - warmth * tuning.warmthGreen,
   b: 1.0 - warmth * tuning.warmthBlue)

func haloAlphaIntegral(tuning: GlowTuning; uniforms: GlowUniforms;
    velocityNorm, density, alphaCeiling: float; samples: int): float =
  ## The substitution r = l * radius turns the disc integral into
  ## 2*pi*radius^2 * integral(alpha(l) * l, l = 0..1), evaluated by midpoint
  ## rule. `alphaCeiling` is what a pixel can display; infinity leaves the sum
  ## unbounded.
  let radius = haloRadius(uniforms, velocityNorm)
  let step = 1.0 / samples.float
  var total = 0.0
  for index in 0 ..< samples:
    let offsetLength = (index.float + 0.5) * step
    let alpha = haloAlpha(tuning, uniforms, offsetLength, velocityNorm,
      density)
    total += min(alpha, alphaCeiling) * offsetLength * step
  2.0 * PI * radius * radius * total

func haloAlphaIntegralRaw*(tuning: GlowTuning; uniforms: GlowUniforms;
    velocityNorm, density: float;
    samples: int = HALO_INTEGRAL_SAMPLES): float =
  ## Rises without bound, so a probe reading it would report travel the screen never showed.
  haloAlphaIntegral(tuning, uniforms, velocityNorm, density, Inf, samples)

func haloAlphaIntegralClamped*(tuning: GlowTuning; uniforms: GlowUniforms;
    velocityNorm, density: float;
    samples: int = HALO_INTEGRAL_SAMPLES): float =
  ## Bounded above by haloDiscArea, approached once every pixel of the halo sits at the clamp.
  haloAlphaIntegral(tuning, uniforms, velocityNorm, density,
    DISPLAY_ALPHA_MAX, samples)
