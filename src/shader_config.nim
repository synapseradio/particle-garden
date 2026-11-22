# The WGSL constants tools/wgsl_bundle.nim substitutes into the shaders'
# {{PLACEHOLDER}} tokens. Workgroup sizes live in gpu_passes' SHADERS rows.

from physics_core import VELOCITY_FIXED_POINT_SCALE
from gpu_passes import SHADERS, Shader, shRdStep, shBodyIntegrate, skCompute

type
  ShaderProfile* = enum
    spProduction    ## Validated defaults

  TuningConstants* = object
    ## These become {{TUNABLE_*}} placeholders in WGSL.

    minDistanceSq*: float     ## Minimum distance squared to prevent div/zero (default 4.0)
    mouseRangeSq*: float      ## Mouse interaction radius squared (default
                              ## 90000.0 = 300 world units). Reaches the GPU as
                              ## SimParams.mouseRange rather than a placeholder:
                              ## app.nim divides its root by the camera zoom
                              ## per frame.
    blastRangeSq*: float      ## Blast effect radius squared (default 40000.0 = 200px)

    densitySmoothFactor*: float  ## Smoothing for density updates (default 0.7)

    # config_ranges asserts the velocity word budget at physics_core's
    # VELOCITY_FIXED_POINT_SCALE; a value other than that one encodes at a
    # scale the budget never checked, and a crowd can wrap an i32.
    fixedPointScale*: float      ## Scale for atomic float accumulation (default 65536.0 = 2^16)

    # Glow curve shaping (glow.wgsl).
    glowVelocityLogScale*: float ## Log-curve compression of velocity->glow (default 5.0)
    glowVelocityBase*: float     ## Glow floor for stationary particles (default 0.5)
    glowDensityScale*: float     ## Density->glow gain (default 0.15)
    glowDensityMin*: float       ## Sparse-particle glow floor (default 0.05)
    glowDensityMax*: float       ## Density factor ceiling (default 1.0)
    glowDivisor*: float          ## Overall halo intensity divisor (default 24.0)
    glowWarmthGreen*: float      ## Green attenuation per unit warmth (default 0.3)
    glowWarmthBlue*: float       ## Blue attenuation per unit warmth (default 0.6)

    # SPH fluid mode (forces-sph.wgsl). The default mirrors sph_core's
    # authoritative constant; test_shader_config relates them so there is one
    # source. Gamma reaches the shader through SimParams at runtime instead,
    # written straight from sph_core by webgpu_compute.
    sphXsphEpsilon*: float       ## XSPH velocity-smoothing weight (default 0.5)
    sphMaxDensityRatio*: float   ## Pressure-density ceiling, in multiples of rest (default 2.0)
    sphForceScale*: float        ## Pressure acceleration gain, px/frame^2 (default 3.0)
    sphMaxPressureAccel*: float  ## Per-pair pressure acceleration clamp (default 5000.0)

  ShaderConfig* = object
    profile*: ShaderProfile
    tuning*: TuningConstants

const
  # ==========================================================================
  # PRODUCTION CONFIGURATION
  # ==========================================================================

  PRODUCTION_TUNING* = TuningConstants(
    minDistanceSq: 4.0,           # 2px minimum separation
    mouseRangeSq: 90000.0,        # 300 world-unit mouse interaction radius
    blastRangeSq: 40000.0,        # 200px blast radius
    densitySmoothFactor: 0.7,
    fixedPointScale: VELOCITY_FIXED_POINT_SCALE,
    glowVelocityLogScale: 5.0,
    glowVelocityBase: 0.5,
    glowDensityScale: 0.15,
    glowDensityMin: 0.05,
    glowDensityMax: 1.0,
    glowDivisor: 24.0,
    glowWarmthGreen: 0.3,
    glowWarmthBlue: 0.6,
    sphXsphEpsilon: 0.5,          # Mirrors sph_core.SPH_XSPH_EPSILON.
    sphForceScale: 3.0,           # Mirrors sph_core.SPH_FORCE_SCALE, the gain
                                  # the stability ceiling is tied to.
    sphMaxPressureAccel: 5000.0,  # Mirrors sph_core.SPH_MAX_PRESSURE_ACCEL.
    sphMaxDensityRatio: 2.0,      # Tait is a 7th power: without a ceiling on its
                                  # input, a compressed cluster feeds its own
                                  # pressure spike. 2.0 sits far above settled
                                  # fluid (~1.0) and normal compression (~1.5).
  )

  PRODUCTION_CONFIG* = ShaderConfig(
    profile: spProduction,
    tuning: PRODUCTION_TUNING,
  )

# The active configuration. `const`, not `let` or `var`: the accessors below
# are read by the response probes, which are the reference oracles for GPU math
# the native suite cannot execute, and an oracle reading global state measures
# something no later run can reproduce. Nim counts a module-level `let` as
# global state too, so `const` is what lets those accessors be `func`.
const activeConfig* = PRODUCTION_CONFIG

# =============================================================================
# CONFIGURATION ACCESSORS
# =============================================================================

proc getWorkgroupSize*(name: string): int =
  ## The x width of the shader whose file stem is `name`; "field-step-x" and
  ## "field-step-y" are the field tile's two widths.
  case name
  of "field-step-x": return SHADERS[shRdStep].workgroup[0]
  of "field-step-y": return SHADERS[shRdStep].workgroup[1]
  else: discard
  for shader in Shader:
    if SHADERS[shader].file == name and SHADERS[shader].stage == skCompute:
      return SHADERS[shader].workgroup[0]
  raiseAssert "no compute shader is named " & name

func getTunableFloat*(name: string): float =
  case name
  of "MIN_DISTANCE_SQ": activeConfig.tuning.minDistanceSq
  of "MOUSE_RANGE_SQ": activeConfig.tuning.mouseRangeSq
  of "BLAST_RANGE_SQ": activeConfig.tuning.blastRangeSq
  of "DENSITY_SMOOTH_FACTOR": activeConfig.tuning.densitySmoothFactor
  of "FIXED_POINT_SCALE": activeConfig.tuning.fixedPointScale
  of "GLOW_VELOCITY_LOG_SCALE": activeConfig.tuning.glowVelocityLogScale
  of "GLOW_VELOCITY_BASE": activeConfig.tuning.glowVelocityBase
  of "GLOW_DENSITY_SCALE": activeConfig.tuning.glowDensityScale
  of "GLOW_DENSITY_MIN": activeConfig.tuning.glowDensityMin
  of "GLOW_DENSITY_MAX": activeConfig.tuning.glowDensityMax
  of "GLOW_DIVISOR": activeConfig.tuning.glowDivisor
  of "GLOW_WARMTH_GREEN": activeConfig.tuning.glowWarmthGreen
  of "GLOW_WARMTH_BLUE": activeConfig.tuning.glowWarmthBlue
  of "SPH_XSPH_EPSILON": activeConfig.tuning.sphXsphEpsilon
  of "SPH_MAX_DENSITY_RATIO": activeConfig.tuning.sphMaxDensityRatio
  of "SPH_FORCE_SCALE": activeConfig.tuning.sphForceScale
  of "SPH_MAX_PRESSURE_ACCEL": activeConfig.tuning.sphMaxPressureAccel
  else: 0.0

# =============================================================================
# PLACEHOLDER MAP FOR BUNDLER
# =============================================================================
# This generates the substitution map used by tools/wgsl_bundle.nim

import std/[math, strformat, strutils, tables]
# field_core is pure (no FFI); importing it keeps FIELD_W/FIELD_H sourced from
# the single reaction-diffusion authority rather than re-stated here.
import field_core
# bloom_core is pure; it computes the separable Gaussian blur weights so the
# HDR-bloom shader's kernel shape is native-tested, not hand-written in WGSL.
import bloom_core
# sph_core is pure; it derives the density accumulator's fixed-point scale from
# the particle budget, so the scale the shader encodes with and the
# native-tested one are one number.
import sph_core
# overlay_core is pure; it owns the drag overlay's line constants and mirrors
# overlay.wgsl's coverage math.
import overlay_core
# camera_core owns the density size multiplier's floor, which the visibility
# math and render.wgsl both read.
from camera_core import DENSITY_SIZE_FLOOR
# trail_core owns the motion-blur taper, which render.wgsl runs per fragment
# and tests/test_trail_core.nim measures.
from trail_core import TRAIL_TAPER_FULL_ELONGATION
# glow_core is pure; it mirrors glow.wgsl, and takes the same curve constants
# this module substitutes into that shader. Importing its type is what lets the
# mirror read them from here instead of carrying a second copy.
from glow_core import GlowTuning
# The particle budget that derivation is taken against, and the species ceiling
# the render-side colour arrays are sized from.
from memory_layout import MAX_PARTICLES, MAX_SPECIES, MAX_BODIES,
  CROWD_DENSITY_DELTA_WORDS

static:
  # body-integrate dispatches ONE workgroup and gives one thread to one slot, so
  # a table wider than the workgroup would leave its last bodies unstepped —
  # frozen mid-life, and invisible, so nothing on screen would say why.
  assert MAX_BODIES <= SHADERS[shBodyIntegrate].workgroup[0],
    "MAX_BODIES exceeds the body-integrate workgroup width: widen the workgroup " &
    "or dispatch more than one"

from physics_core import FRAME_DT_REFERENCE
from config_ranges import VELOCITY_COARSE_SHIFT, STIFFNESS_COARSE_SHIFT,
  STIFFNESS_FIXED_POINT_SCALE, SPH_RADIUS_FRACTION_MIN, INTERACTION_RADIUS_MIN

static:
  doAssert SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN.float >
    sqrt(activeConfig.tuning.minDistanceSq),
    "the smallest smoothing radius does not exceed the 2 px pair-distance " &
    "floor (minDistanceSq 4.0), so both SPH kernels return 0 for every pair"
# long_range_core is pure; it owns the mesh density accumulator's fixed point
# and the transform's line length, so the five mesh shaders encode at the scale
# the native oracle decodes and size their workgroup array from the same
# ceiling the storage assertion is written against.
from long_range_core import LR_DENSITY_SCALE, LR_FFT_MAX_LINE

func glowTuning*(): GlowTuning =
  ## The glow curve constants in the shape glow_core's mirror takes them. The
  ## values are the ones getPlaceholderMap emits as the {{TUNABLE_GLOW_*}}
  ## family below, so the mirror and the shader run the same curve.
  ##
  ## The bundler writes those placeholders at two decimal places, which is
  ## exact for every shipped value; a tuning constant needing more precision
  ## would reach the shader rounded and the mirror unrounded.
  GlowTuning(
    velocityLogScale: activeConfig.tuning.glowVelocityLogScale,
    velocityBase: activeConfig.tuning.glowVelocityBase,
    densityScale: activeConfig.tuning.glowDensityScale,
    densityMin: activeConfig.tuning.glowDensityMin,
    densityMax: activeConfig.tuning.glowDensityMax,
    divisor: activeConfig.tuning.glowDivisor,
    warmthGreen: activeConfig.tuning.glowWarmthGreen,
    warmthBlue: activeConfig.tuning.glowWarmthBlue)

proc getPlaceholderMap*(): Table[string, string] =
  result = initTable[string, string]()

  # The species ceiling as an array-size token. render.wgsl and glow.wgsl
  # declare their colour uniforms `array<vec4f, {{MAX_SPECIES}}>`; both also
  # import the generated particle module, whose `const MAX_SPECIES` the bundler
  # writes from this same constant, so the two agree by construction.
  result["MAX_SPECIES"] = $MAX_SPECIES

  # The field's size, from field_core.
  result["FIELD_W"] = $FIELD_W
  result["FIELD_H"] = $FIELD_H

  # The transform's ping-pong array: 2N complex entries at the longest line the
  # allocation ceiling allows. WGSL sizes a workgroup array at compile time, so
  # this is the maximum; the live length comes from the uniform.
  result["LR_FFT_SHARED"] = $(2 * LR_FFT_MAX_LINE)
  # The density accumulator's own fixed point, encoded by lr-deposit and undone
  # by the forward row transform, both from this one constant.
  result["LR_DENSITY_SCALE"] = fmt"{LR_DENSITY_SCALE.float:.1f}"
  result["LR_INV_DENSITY_SCALE"] = fmt"{1.0 / LR_DENSITY_SCALE.float:.16f}"

  # Field seed geometry (consumed by field-seed.wgsl, which mirrors
  # field_core.rdSeedCell). Sourced from field_core so the natively-tested
  # oracle and the shader cannot be given different blob counts or radii.
  result["RD_SEED_BLOB_COUNT"] = $RD_SEED_BLOB_COUNT
  result["RD_SEED_BLOB_RADIUS"] = fmt"{RD_SEED_BLOB_RADIUS:.1f}"
  result["RD_SEED_CORE_ACTIVATOR"] = fmt"{RD_SEED_CORE_ACTIVATOR:.2f}"
  result["RD_SEED_CORE_INHIBITOR"] = fmt"{RD_SEED_CORE_INHIBITOR:.2f}"

  # Deposit splat kernel (consumed by field-deposit.wgsl, which mirrors
  # field_core.depositSplatWeight). The radius is picked by ear, at the
  # ignition floor of a run, and the normalization is the discrete sum of weights over exactly the cell
  # offsets the shader visits — computing it here rather than in WGSL is what
  # keeps the shader's conservation identical to the tested oracle's, since a
  # continuous-Gaussian approximation would disagree with the discrete sum.
  result["RD_DEPOSIT_CELL_MAX"] = fmt"{RD_DEPOSIT_CELL_MAX:.4f}"
  # The aliveness threshold field-resolve's alive-cell counter reads —
  # field_core owns it so the counter, the pattern tests, and the stepped
  # probes agree about what "lit" means.
  result["FIELD_ALIVE_THRESHOLD"] = fmt"{FIELD_ALIVE_THRESHOLD:.4f}"
  result["RD_DEPOSIT_FRAME_SCALE"] = fmt"{RD_DEPOSIT_FRAME_SCALE:.6f}"
  # Drag overlay line constants, from the overlay mirror.
  result["OVERLAY_HALF_THICKNESS_PX"] = fmt"{OVERLAY_THICKNESS_PX * 0.5'f32:.2f}"
  result["OVERLAY_AA_PX"] = fmt"{OVERLAY_AA_PX:.2f}"
  result["OVERLAY_ALPHA"] = fmt"{OVERLAY_ALPHA:.2f}"

  result["DENSITY_SIZE_FLOOR"] = fmt"{DENSITY_SIZE_FLOOR:.2f}"
  result["TRAIL_TAPER_FULL_ELONGATION"] =
    fmt"{TRAIL_TAPER_FULL_ELONGATION:.2f}"

  result["RD_DEPOSIT_SPLAT_RADIUS"] = fmt"{RD_DEPOSIT_SPLAT_RADIUS:.1f}"
  result["RD_DEPOSIT_SPLAT_EXTENT"] = $int(RD_DEPOSIT_SPLAT_RADIUS)
  result["RD_DEPOSIT_SPLAT_SIGMA"] = fmt"{RD_DEPOSIT_SPLAT_SIGMA:.4f}"
  result["RD_DEPOSIT_SPLAT_NORMALIZATION"] =
    fmt"{depositSplatNormalization(RD_DEPOSIT_SPLAT_RADIUS):.6f}"

  # Tunable constants (formatted as WGSL float literals)
  result["TUNABLE_MIN_DISTANCE_SQ"] = fmt"{activeConfig.tuning.minDistanceSq:.1f}"
  result["TUNABLE_BLAST_RANGE_SQ"] = fmt"{activeConfig.tuning.blastRangeSq:.1f}"
  # forces.wgsl gates on the square and shapes the falloff by the radius, so
  # both are emitted from the one stored field: a hand-written radius can drift
  # from the square it is supposed to be the root of.
  result["TUNABLE_BLAST_RANGE"] = fmt"{sqrt(activeConfig.tuning.blastRangeSq):.1f}"
  result["TUNABLE_FIXED_POINT_SCALE"] = fmt"{activeConfig.tuning.fixedPointScale:.1f}"
  # fixed_point.wgsl multiplies by the reciprocal rather than dividing, so the
  # bundler emits it too. Deriving it here is what keeps the pair consistent:
  # a hand-written inverse can drift from the scale it is supposed to invert.
  # Sixteen places render the 2^-16 default exactly.
  result["TUNABLE_INV_FIXED_POINT_SCALE"] =
    fmt"{1.0 / activeConfig.tuning.fixedPointScale:.16f}"

  # The time every velocity writer accumulates its impulse over. Derived from
  # physics_core, since a shader-side literal would drift from the constant the
  # Nim mirrors measure against.
  result["FRAME_DT_REFERENCE"] = fmt"{FRAME_DT_REFERENCE:.16f}"

  # The shift the two velocity words split at, from the budget config_ranges
  # asserts it against.
  result["VELOCITY_COARSE_SHIFT"] = $VELOCITY_COARSE_SHIFT

  # The stiffness words' shift and scale (forces.wgsl encodes, integrate.wgsl
  # decodes), from config_ranges.
  result["STIFFNESS_COARSE_SHIFT"] = $STIFFNESS_COARSE_SHIFT
  result["STIFFNESS_FIXED_POINT_SCALE"] = fmt"{STIFFNESS_FIXED_POINT_SCALE:.1f}"
  result["STIFFNESS_INV_FIXED_POINT_SCALE"] =
    fmt"{1.0 / STIFFNESS_FIXED_POINT_SCALE:.16f}"

  # i32 words per particle in the crowd delta buffer, from memory_layout.
  result["CROWD_DENSITY_DELTA_WORDS"] = $CROWD_DENSITY_DELTA_WORDS

  # Glow curve constants (consumed by glow.wgsl). Two decimal places keep
  # 0.15/0.05 exact while remaining unambiguous WGSL f32 literals.
  result["TUNABLE_GLOW_VELOCITY_LOG_SCALE"] = fmt"{activeConfig.tuning.glowVelocityLogScale:.2f}"
  result["TUNABLE_GLOW_VELOCITY_BASE"] = fmt"{activeConfig.tuning.glowVelocityBase:.2f}"
  result["TUNABLE_GLOW_DENSITY_SCALE"] = fmt"{activeConfig.tuning.glowDensityScale:.2f}"
  result["TUNABLE_GLOW_DENSITY_MIN"] = fmt"{activeConfig.tuning.glowDensityMin:.2f}"
  result["TUNABLE_GLOW_DENSITY_MAX"] = fmt"{activeConfig.tuning.glowDensityMax:.2f}"
  result["TUNABLE_GLOW_DIVISOR"] = fmt"{activeConfig.tuning.glowDivisor:.2f}"
  result["TUNABLE_GLOW_WARMTH_GREEN"] = fmt"{activeConfig.tuning.glowWarmthGreen:.2f}"
  result["TUNABLE_GLOW_WARMTH_BLUE"] = fmt"{activeConfig.tuning.glowWarmthBlue:.2f}"

  # SPH fluid-mode constants (consumed by forces-sph.wgsl).
  result["TUNABLE_SPH_XSPH_EPSILON"] = fmt"{activeConfig.tuning.sphXsphEpsilon:.2f}"
  result["TUNABLE_SPH_MAX_DENSITY_RATIO"] = fmt"{activeConfig.tuning.sphMaxDensityRatio:.2f}"
  result["TUNABLE_SPH_FORCE_SCALE"] = fmt"{activeConfig.tuning.sphForceScale:.2f}"
  result["TUNABLE_SPH_MAX_PRESSURE_ACCEL"] =
    fmt"{activeConfig.tuning.sphMaxPressureAccel:.2f}"
  # The density accumulator's own fixed-point scale, coarser than the shared
  # one so the full particle budget encodes instead of clamping. Derived from
  # MAX_PARTICLES by sph_core, never written as a literal, so raising the
  # particle ceiling carries the encoding with it.
  let sphDensityScale = sphDensityFixedPointScale(MAX_PARTICLES)
  result["SPH_DENSITY_FIXED_POINT_SCALE"] = fmt"{sphDensityScale:.1f}"
  result["SPH_DENSITY_INV_FIXED_POINT_SCALE"] = fmt"{1.0 / sphDensityScale:.16f}"

  # The crowd-density accumulator (forces.wgsl encodes, integrate.wgsl decodes).
  # Same value as the kernel-density scale above and the same derivation reached
  # twice: both count neighbours where each contributes at most 1.0, so both
  # reach MAX_PARTICLES in the worst case and both would wrap an i32 at the
  # shared 2^16 scale. Its own name because each scale owns one encoder and one
  # decoder — sharing a name across four shaders is how a decode ends up at the
  # wrong scale. Crowding is the channel where wrapping matters most: a negative
  # density feeds log(1 + d) a negative argument, and the NaN that comes back
  # would spread through every force in the frame.
  result["CROWD_DENSITY_FIXED_POINT_SCALE"] = fmt"{sphDensityScale:.1f}"
  result["CROWD_DENSITY_INV_FIXED_POINT_SCALE"] = fmt"{1.0 / sphDensityScale:.16f}"

  # HDR-bloom separable-blur kernel (consumed by blur.wgsl). The half kernel
  # (centre + one side) and its element count come from bloom_core, the single
  # native-tested source of the Gaussian shape.
  result["BLOOM_WEIGHT_COUNT"] = $bloomWeightCount()
  result["BLOOM_WEIGHTS"] = bloomWeightsWgsl()
