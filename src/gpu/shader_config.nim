# The WGSL constants tools/wgsl_bundle.nim substitutes into the shaders'
# {{PLACEHOLDER}} tokens. Workgroup sizes live in gpu_passes' SHADERS rows.

from ../core/physics_core import VELOCITY_FIXED_POINT_SCALE
from gpu_passes import SHADERS, shBodyIntegrate

type
  ShaderProfile* = enum
    spProduction

  TuningConstants* = object
    ## These become {{TUNABLE_*}} placeholders in WGSL.

    minDistanceSq*: float
    mouseRangeSq*: float      ## Reaches the GPU as SimParams.mouseRange rather than a
                              ## placeholder: app.nim divides its root by the camera
                              ## zoom per frame.
    blastRangeSq*: float

    densitySmoothFactor*: float

    # config_ranges asserts the velocity word budget at physics_core's
    # VELOCITY_FIXED_POINT_SCALE; a value other than that one encodes at a
    # scale the budget never checked, and a crowd can wrap an i32.
    fixedPointScale*: float

    glowVelocityLogScale*: float
    glowVelocityBase*: float
    glowDensityScale*: float
    glowDensityMin*: float
    glowDensityMax*: float
    glowDivisor*: float
    glowWarmthGreen*: float
    glowWarmthBlue*: float

    # SPH fluid mode (forces-sph.wgsl). Gamma reaches the shader through
    # SimParams at runtime, written straight from sph_core by webgpu_compute.
    sphXsphEpsilon*: float
    sphMaxDensityRatio*: float   ## Pressure-density ceiling, in multiples of rest
    sphForceScale*: float        ## Pressure acceleration gain, px/frame^2
    sphMaxPressureAccel*: float

  ShaderConfig* = object
    profile*: ShaderProfile
    tuning*: TuningConstants

const
  PRODUCTION_TUNING* = TuningConstants(
    minDistanceSq: 4.0,           # 2px minimum separation
    mouseRangeSq: 90000.0,        # 300 world units
    blastRangeSq: 40000.0,        # 200px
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

# `const`, not `let` or `var`: the accessors below are read by the response
# probes, the reference oracles for GPU math the native suite cannot execute,
# and an oracle reading global state measures something no later run can
# reproduce. Nim counts a module-level `let` as global state, so `const` is what
# lets those accessors be `func`.
const activeConfig* = PRODUCTION_CONFIG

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

import std/[math, strformat, strutils, tables]
import ../core/field_core
import ../core/bloom_core
import ../core/sph_core
import ../core/overlay_core
from ../core/camera_core import DENSITY_SIZE_FLOOR
from ../core/trail_core import TRAIL_TAPER_FULL_ELONGATION
from ../core/glow_core import GlowTuning
from ../core/memory_layout import MAX_PARTICLES, MAX_SPECIES, MAX_BODIES,
  CROWD_DENSITY_DELTA_WORDS

static:
  # body-integrate dispatches ONE workgroup with one thread per slot, so a wider
  # table would leave its last bodies unstepped: frozen and invisible.
  assert MAX_BODIES <= SHADERS[shBodyIntegrate].workgroup[0],
    "MAX_BODIES exceeds the body-integrate workgroup width: widen the workgroup " &
    "or dispatch more than one"

from ../core/physics_core import FRAME_DT_REFERENCE, MOUSE_FORCE_PEAK, BLAST_FORCE_PEAK,
  BLAST_DISTANCE_FLOOR
import std/options
from ../world/config_ranges import VELOCITY_COARSE_SHIFT, STIFFNESS_COARSE_SHIFT,
  STIFFNESS_FIXED_POINT_SCALE, SPH_RADIUS_FRACTION_MIN, INTERACTION_RADIUS_MIN

static:
  doAssert SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN.float >
    sqrt(activeConfig.tuning.minDistanceSq),
    "the smallest smoothing radius does not exceed the 2 px pair-distance " &
    "floor (minDistanceSq 4.0), so both SPH kernels return 0 for every pair"
from ../core/long_range_core import LR_DENSITY_SCALE, LR_FFT_MAX_LINE

func glowTuning*(): GlowTuning =
  ## The glow curve constants in glow_core's shape, the values getPlaceholderMap
  ## emits as {{TUNABLE_GLOW_*}}. The bundler writes them at two decimal places,
  ## exact for every shipped value; a constant needing more precision would
  ## reach the shader rounded and the mirror unrounded.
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

  # render.wgsl and glow.wgsl declare their colour uniforms
  # `array<vec4f, {{MAX_SPECIES}}>`.
  result["MAX_SPECIES"] = $MAX_SPECIES

  result["FIELD_W"] = $FIELD_W
  result["FIELD_H"] = $FIELD_H

  # WGSL sizes a workgroup array at compile time, so this is the maximum: 2N
  # complex entries at the longest line the allocation ceiling allows.
  result["LR_FFT_SHARED"] = $(2 * LR_FFT_MAX_LINE)
  result["LR_DENSITY_SCALE"] = fmt"{LR_DENSITY_SCALE.float:.1f}"
  result["LR_INV_DENSITY_SCALE"] = fmt"{1.0 / LR_DENSITY_SCALE.float:.16f}"

  result["RD_SEED_BLOB_COUNT"] = $RD_SEED_BLOB_COUNT
  result["RD_SEED_BLOB_RADIUS"] = fmt"{RD_SEED_BLOB_RADIUS:.1f}"
  result["RD_SEED_CORE_ACTIVATOR"] = fmt"{RD_SEED_CORE_ACTIVATOR:.2f}"
  result["RD_SEED_CORE_INHIBITOR"] = fmt"{RD_SEED_CORE_INHIBITOR:.2f}"

  result["RD_DEPOSIT_CELL_MAX"] = fmt"{RD_DEPOSIT_CELL_MAX:.4f}"
  result["FIELD_ALIVE_THRESHOLD"] = fmt"{FIELD_ALIVE_THRESHOLD:.4f}"
  result["RD_DEPOSIT_FRAME_SCALE"] = fmt"{RD_DEPOSIT_FRAME_SCALE:.6f}"
  result["OVERLAY_HALF_THICKNESS_PX"] = fmt"{OVERLAY_THICKNESS_PX * 0.5'f32:.2f}"
  result["OVERLAY_AA_PX"] = fmt"{OVERLAY_AA_PX:.2f}"
  result["OVERLAY_ALPHA"] = fmt"{OVERLAY_ALPHA:.2f}"
  result["OVERLAY_KIND_RING"] = fmt"{ord(okRing).float:.1f}"
  result["OVERLAY_KIND_FRAME"] = fmt"{ord(okFrame).float:.1f}"

  result["MOUSE_FORCE_PEAK"] = fmt"{MOUSE_FORCE_PEAK:.1f}"
  result["BLAST_FORCE_PEAK"] = fmt"{BLAST_FORCE_PEAK:.1f}"
  result["BLAST_DISTANCE_FLOOR"] = fmt"{BLAST_DISTANCE_FLOOR:.1f}"

  result["DENSITY_SIZE_FLOOR"] = fmt"{DENSITY_SIZE_FLOOR:.2f}"
  result["TRAIL_TAPER_FULL_ELONGATION"] =
    fmt"{TRAIL_TAPER_FULL_ELONGATION:.2f}"

  result["RD_DEPOSIT_SPLAT_RADIUS"] = fmt"{RD_DEPOSIT_SPLAT_RADIUS:.1f}"
  result["RD_DEPOSIT_SPLAT_EXTENT"] = $int(RD_DEPOSIT_SPLAT_RADIUS)
  result["RD_DEPOSIT_SPLAT_SIGMA"] = fmt"{RD_DEPOSIT_SPLAT_SIGMA:.4f}"
  # The discrete sum of weights over the cell offsets the shader visits: a
  # continuous-Gaussian approximation would disagree with the oracle's
  # conservation.
  result["RD_DEPOSIT_SPLAT_NORMALIZATION"] =
    fmt"{depositSplatNormalization(RD_DEPOSIT_SPLAT_RADIUS):.6f}"

  result["TUNABLE_MIN_DISTANCE_SQ"] = fmt"{activeConfig.tuning.minDistanceSq:.1f}"
  result["TUNABLE_BLAST_RANGE_SQ"] = fmt"{activeConfig.tuning.blastRangeSq:.1f}"
  # forces.wgsl gates on the square and shapes the falloff by the radius; one
  # stored field emits both, so the radius cannot drift from the square's root.
  result["TUNABLE_BLAST_RANGE"] = fmt"{sqrt(activeConfig.tuning.blastRangeSq):.1f}"
  result["TUNABLE_FIXED_POINT_SCALE"] = fmt"{activeConfig.tuning.fixedPointScale:.1f}"
  # fixed_point.wgsl multiplies by the reciprocal; deriving it here keeps the
  # pair consistent. Sixteen places render the 2^-16 default exactly.
  result["TUNABLE_INV_FIXED_POINT_SCALE"] =
    fmt"{1.0 / activeConfig.tuning.fixedPointScale:.16f}"

  result["FRAME_DT_REFERENCE"] = fmt"{FRAME_DT_REFERENCE:.16f}"

  result["VELOCITY_COARSE_SHIFT"] = $VELOCITY_COARSE_SHIFT

  result["STIFFNESS_COARSE_SHIFT"] = $STIFFNESS_COARSE_SHIFT
  result["STIFFNESS_FIXED_POINT_SCALE"] = fmt"{STIFFNESS_FIXED_POINT_SCALE:.1f}"
  result["STIFFNESS_INV_FIXED_POINT_SCALE"] =
    fmt"{1.0 / STIFFNESS_FIXED_POINT_SCALE:.16f}"

  result["CROWD_DENSITY_DELTA_WORDS"] = $CROWD_DENSITY_DELTA_WORDS

  # Two decimal places keep 0.15/0.05 exact while remaining unambiguous WGSL f32
  # literals.
  result["TUNABLE_GLOW_VELOCITY_LOG_SCALE"] = fmt"{activeConfig.tuning.glowVelocityLogScale:.2f}"
  result["TUNABLE_GLOW_VELOCITY_BASE"] = fmt"{activeConfig.tuning.glowVelocityBase:.2f}"
  result["TUNABLE_GLOW_DENSITY_SCALE"] = fmt"{activeConfig.tuning.glowDensityScale:.2f}"
  result["TUNABLE_GLOW_DENSITY_MIN"] = fmt"{activeConfig.tuning.glowDensityMin:.2f}"
  result["TUNABLE_GLOW_DENSITY_MAX"] = fmt"{activeConfig.tuning.glowDensityMax:.2f}"
  result["TUNABLE_GLOW_DIVISOR"] = fmt"{activeConfig.tuning.glowDivisor:.2f}"
  result["TUNABLE_GLOW_WARMTH_GREEN"] = fmt"{activeConfig.tuning.glowWarmthGreen:.2f}"
  result["TUNABLE_GLOW_WARMTH_BLUE"] = fmt"{activeConfig.tuning.glowWarmthBlue:.2f}"

  result["TUNABLE_SPH_XSPH_EPSILON"] = fmt"{activeConfig.tuning.sphXsphEpsilon:.2f}"
  result["TUNABLE_SPH_MAX_DENSITY_RATIO"] = fmt"{activeConfig.tuning.sphMaxDensityRatio:.2f}"
  result["TUNABLE_SPH_FORCE_SCALE"] = fmt"{activeConfig.tuning.sphForceScale:.2f}"
  result["TUNABLE_SPH_MAX_PRESSURE_ACCEL"] =
    fmt"{activeConfig.tuning.sphMaxPressureAccel:.2f}"
  # Coarser than the shared scale so the full particle budget encodes instead of
  # clamping; derived from MAX_PARTICLES by sph_core, so raising the particle
  # ceiling carries the encoding with it.
  let sphDensityScale = sphDensityFixedPointScale(MAX_PARTICLES)
  result["SPH_DENSITY_FIXED_POINT_SCALE"] = fmt"{sphDensityScale:.1f}"
  result["SPH_DENSITY_INV_FIXED_POINT_SCALE"] = fmt"{1.0 / sphDensityScale:.16f}"

  # The crowd-density accumulator. Same derivation as the kernel-density scale:
  # both count neighbours at most 1.0 each, reach MAX_PARTICLES in the worst
  # case, and would wrap an i32 at the shared 2^16 scale. Its own name because
  # each scale owns one encoder and one decoder. A negative crowd density feeds
  # log(1 + d) a negative argument, and the NaN would spread through every force.
  result["CROWD_DENSITY_FIXED_POINT_SCALE"] = fmt"{sphDensityScale:.1f}"
  result["CROWD_DENSITY_INV_FIXED_POINT_SCALE"] = fmt"{1.0 / sphDensityScale:.16f}"

  result["BLOOM_WEIGHT_COUNT"] = $bloomWeightCount()
  result["BLOOM_WEIGHTS"] = bloomWeightsWgsl()

func firstUnreplaced*(text: string): Option[string] =
  ## The first `{{NAME}}` token left in text after substitution.
  let start = text.find("{{")
  if start < 0:
    return none(string)
  let finish = text.find("}}", start)
  if finish < 0:
    return none(string)
  some(text[start .. finish + 1])
