# Tests for the shader configuration accessors and the placeholder map
# tools/wgsl_bundle.nim substitutes into the shaders.

import std/[math, strutils, tables, unittest]
import ../src/shader_config
import ../src/sph_core
import ../src/field_core
from ../src/physics_core import FRAME_DT_REFERENCE
from ../src/config_ranges import VELOCITY_COARSE_SHIFT,
  WORLD_PRESSURE_STIFFNESS, WORLD_PRESSURE_IMPULSE_MAX,
  STIFFNESS_COARSE_SHIFT, STIFFNESS_FIXED_POINT_SCALE
import ../src/bloom_core
from ../src/memory_layout import CROWD_DENSITY_DELTA_WORDS

const SHADER_CONFIG_TESTS_LOADED* = true

const knownShaders = [
  "bin-count", "bin-scatter", "forces", "integrate",
  "prefix-sum-local", "prefix-sum-blocks", "prefix-sum-final",
  # RD per-particle passes dispatch dsParticleWorkgroups, so their 1D workgroup
  # size follows the same warp-multiple contract as the particle passes.
  "field-deposit", "field-force",
  # body-integrate dispatches one workgroup over the whole body table, so its
  # width answers to the same warp-multiple contract.
  "body-force", "body-integrate",
]

suite "Workgroup Sizes Are Valid GPU Dispatch Sizes":
  test "getWorkgroupSize returns a positive multiple of 32 for every known shader":
    for name in knownShaders:
      let size = getWorkgroupSize(name)
      check size > 0
      check size mod 32 == 0

  test "getWorkgroupSize falls back to the safe default 128 for an unknown shader":
    check getWorkgroupSize("no-such-shader") == 128


suite "Tunable Constants Stay In Physical Range":
  test "getTunableFloat returns a positive fixed-point scale":
    check getTunableFloat("FIXED_POINT_SCALE") > 0.0

  test "getTunableFloat returns non-negative values for every known constant":
    for name in ["MIN_DISTANCE_SQ", "MOUSE_RANGE_SQ", "BLAST_RANGE_SQ",
                 "DENSITY_SMOOTH_FACTOR", "FIXED_POINT_SCALE"]:
      check getTunableFloat(name) >= 0.0

  test "the emitted fixed-point reciprocal inverts the emitted scale":
    # fixed_point.wgsl declares both FIXED_POINT_SCALE and its reciprocal, and
    # multiplies by the latter to decode accumulated forces. Deriving the
    # reciprocal from the scale here is what keeps the two from drifting
    # apart independently.
    let placeholders = getPlaceholderMap()
    let scale = parseFloat(placeholders["TUNABLE_FIXED_POINT_SCALE"])
    let inverse = parseFloat(placeholders["TUNABLE_INV_FIXED_POINT_SCALE"])
    check abs(scale * inverse - 1.0) < 1e-9

  test "the emitted blast radius is the root of the emitted square":
    # forces.wgsl reads both; deriving the radius here keeps the pair one number.
    let placeholders = getPlaceholderMap()
    let radius = parseFloat(placeholders["TUNABLE_BLAST_RANGE"])
    let square = parseFloat(placeholders["TUNABLE_BLAST_RANGE_SQ"])
    check abs(radius * radius - square) < 1e-6
    check "." in placeholders["TUNABLE_BLAST_RANGE"]
    check "." in placeholders["TUNABLE_BLAST_RANGE_SQ"]

  test "getTunableFloat returns 0.0 for an unknown constant name":
    check getTunableFloat("NOT_A_REAL_CONSTANT") == 0.0


const glowTunables = [
  ## The glow curve constants glow.wgsl consumes as {{TUNABLE_GLOW_*}}
  ## placeholders, with their shipped defaults.
  ("GLOW_VELOCITY_LOG_SCALE", 5.0),
  ("GLOW_VELOCITY_BASE", 0.5),
  ("GLOW_DENSITY_SCALE", 0.15),
  ("GLOW_DENSITY_MIN", 0.05),
  ("GLOW_DENSITY_MAX", 1.0),
  ("GLOW_DIVISOR", 24.0),
  ("GLOW_WARMTH_GREEN", 0.3),
  ("GLOW_WARMTH_BLUE", 0.6),
]

suite "Glow Tunables Feed The Bundler":
  test "getTunableFloat resolves every glow curve constant to its appearance-preserving default":
    for (name, expected) in glowTunables:
      check getTunableFloat(name) == expected

  test "getPlaceholderMap emits a WGSL float literal for every TUNABLE_GLOW_ placeholder":
    # A bare "24" substituted where WGSL expects an f32 is an abstract-int.
    # https://www.w3.org/TR/WGSL/#abstract-types
    let placeholders = getPlaceholderMap()
    for (name, expected) in glowTunables:
      let placeholderName = "TUNABLE_" & name
      check placeholderName in placeholders
      check "." in placeholders[placeholderName]


suite "SPH Tunables Mirror sph_core's Authoritative Constants":
  # sph_core holds the native-tested constants and shader_config the values the
  # bundler substitutes into forces-sph.wgsl.

  test "getTunableFloat resolves XSPH epsilon to sph_core's value":
    check getTunableFloat("SPH_XSPH_EPSILON") == SPH_XSPH_EPSILON

  test "getTunableFloat resolves the pressure gain and its clamp to sph_core":
    # stableStiffnessCeiling is fitted against the pressure gain, and the clamp
    # binds in runs driven past that ceiling.
    check getTunableFloat("SPH_FORCE_SCALE") == SPH_FORCE_SCALE
    check getTunableFloat("SPH_MAX_PRESSURE_ACCEL") == SPH_MAX_PRESSURE_ACCEL

  test "getPlaceholderMap emits a WGSL float literal for every SPH placeholder":
    let placeholders = getPlaceholderMap()
    for placeholderName in ["TUNABLE_SPH_XSPH_EPSILON",
                            "TUNABLE_SPH_MAX_DENSITY_RATIO",
                            "TUNABLE_SPH_FORCE_SCALE",
                            "TUNABLE_SPH_MAX_PRESSURE_ACCEL"]:
      check placeholderName in placeholders
      check "." in placeholders[placeholderName]

  test "the pressure-density ceiling stays above the rest-density floor":
    # forces-sph clamps the Tait input to [restDensity, restDensity * ratio];
    # at ratio 1 the pressure is identically zero.
    check getTunableFloat("SPH_MAX_DENSITY_RATIO") > 1.0

  test "the ceiling bounds the gamma-power term to a finite factor":
    let ratio = getTunableFloat("SPH_MAX_DENSITY_RATIO")
    check pow(ratio, SPH_DEFAULT_GAMMA) < 1000.0


suite "HDR-Bloom Blur Kernel Feeds The Bundler":
  # blur.wgsl declares `array<f32, {{BLOOM_WEIGHT_COUNT}}>({{BLOOM_WEIGHTS}})`.
  # The count must match the number of emitted literals, or the WGSL array
  # constructor is malformed and the shader fails to compile.

  test "getPlaceholderMap exposes the bloom weight count and weight list":
    let placeholders = getPlaceholderMap()
    check "BLOOM_WEIGHT_COUNT" in placeholders
    check "BLOOM_WEIGHTS" in placeholders
    check placeholders["BLOOM_WEIGHT_COUNT"] == $bloomWeightCount()

  test "the emitted weight list has exactly BLOOM_WEIGHT_COUNT f32 literals":
    let placeholders = getPlaceholderMap()
    let literals = placeholders["BLOOM_WEIGHTS"].split(", ")
    check literals.len == bloomWeightCount()
    for literal in literals:
      check "." in literal


suite "Reaction-Diffusion Field Dispatch Divides The Field Evenly":
  # The executor dispatches ceil(FIELD_W / fieldStepX) x ceil(FIELD_H /
  # fieldStepY) workgroups, each a fieldStepX x fieldStepY tile.

  test "the 2D field workgroup tile divides FIELD_W x FIELD_H exactly":
    let fieldStepX = getWorkgroupSize("field-step-x")
    let fieldStepY = getWorkgroupSize("field-step-y")
    check fieldStepX > 0
    check fieldStepY > 0
    check FIELD_W mod fieldStepX == 0
    check FIELD_H mod fieldStepY == 0
    # Total invocations per workgroup stays a warp multiple even though each
    # dimension (16) is not, so 2D occupancy matches the 1D passes.
    check (fieldStepX * fieldStepY) mod 32 == 0

  test "getPlaceholderMap exposes the field dimensions and workgroup placeholders":
    let placeholders = getPlaceholderMap()
    for placeholderName in ["FIELD_W", "FIELD_H",
                            "WORKGROUP_SIZE_FIELD_X", "WORKGROUP_SIZE_FIELD_Y",
                            "WORKGROUP_SIZE_FIELD_DEPOSIT", "WORKGROUP_SIZE_FIELD_FORCE"]:
      check placeholderName in placeholders
    check placeholders["FIELD_W"] == $FIELD_W
    check placeholders["FIELD_H"] == $FIELD_H

suite "The Reference Frame Reaches WGSL":
  # forces.wgsl and forces-sph.wgsl accumulate every impulse over the
  # reference frame the Nim mirrors are written against.

  test "the emitted reference frame equals FRAME_DT_REFERENCE":
    let emitted = parseFloat(getPlaceholderMap()["FRAME_DT_REFERENCE"])
    check abs(emitted / FRAME_DT_REFERENCE - 1.0) < 1e-9

  test "the emitted reference frame parses as a WGSL float literal":
    # An integer-looking literal is an abstract-int, not an f32.
    # https://www.w3.org/TR/WGSL/#abstract-types
    check "." in getPlaceholderMap()["FRAME_DT_REFERENCE"]

suite "The Coarse Velocity Shift Reaches WGSL":
  # forces-sph.wgsl splits each velocity integer at this shift and
  # integrate.wgsl rejoins the words at it; config_ranges asserts the word
  # budget at the same shift.

  test "the emitted coarse shift equals VELOCITY_COARSE_SHIFT":
    check parseInt(getPlaceholderMap()["VELOCITY_COARSE_SHIFT"]) ==
      VELOCITY_COARSE_SHIFT

suite "The World Pressure's Two Constants Reach WGSL":
  # No slider scales the world pressure, so its stiffness and its per-pair
  # ceiling cross into forces.wgsl as placeholders rather than uniforms. Both
  # come from config_ranges, where the calibration that settles them writes.

  test "the emitted stiffness equals WORLD_PRESSURE_STIFFNESS":
    let emitted = getPlaceholderMap()["WORLD_PRESSURE_STIFFNESS"]
    # An integer-looking literal is an abstract-int, not an f32.
    # https://www.w3.org/TR/WGSL/#abstract-types
    require "." in emitted
    check abs(parseFloat(emitted) / WORLD_PRESSURE_STIFFNESS - 1.0) < 1e-9

  test "the emitted impulse ceiling equals WORLD_PRESSURE_IMPULSE_MAX":
    let emitted = getPlaceholderMap()["WORLD_PRESSURE_IMPULSE_MAX"]
    require "." in emitted
    check abs(parseFloat(emitted) / WORLD_PRESSURE_IMPULSE_MAX - 1.0) < 1e-9

suite "The Step Limit's Constants Reach WGSL":
  # forces.wgsl encodes each pair's radial slope into the stiffness words at
  # this shift and scale, and integrate.wgsl decodes them. Both come from
  # config_ranges, where the calibration that settles them writes.

  test "the emitted stiffness coarse shift equals STIFFNESS_COARSE_SHIFT":
    check parseInt(getPlaceholderMap()["STIFFNESS_COARSE_SHIFT"]) ==
      STIFFNESS_COARSE_SHIFT

  test "the emitted crowd buffer stride equals CROWD_DENSITY_DELTA_WORDS":
    check parseInt(getPlaceholderMap()["CROWD_DENSITY_DELTA_WORDS"]) ==
      CROWD_DENSITY_DELTA_WORDS

  test "the emitted stiffness scale equals STIFFNESS_FIXED_POINT_SCALE":
    let emitted = getPlaceholderMap()["STIFFNESS_FIXED_POINT_SCALE"]
    require "." in emitted
    check abs(parseFloat(emitted) / STIFFNESS_FIXED_POINT_SCALE - 1.0) < 1e-9

  test "the emitted stiffness reciprocal inverts the emitted scale":
    let placeholders = getPlaceholderMap()
    let scale = parseFloat(placeholders["STIFFNESS_FIXED_POINT_SCALE"])
    let inverse = parseFloat(placeholders["STIFFNESS_INV_FIXED_POINT_SCALE"])
    check abs(scale * inverse - 1.0) < 1e-9
