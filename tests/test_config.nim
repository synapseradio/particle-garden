# Config.nim's ConfigObject uses jsffi and doesn't compile natively, so these
# tests check its constraints through memory_layout.nim's limits instead.

import std/unittest
import ../src/core/memory_layout
import ../src/core/field_core

# Export a constant so test_all.nim can reference it
const CONFIG_TESTS_LOADED* = true

# These mirror config.nim's createConfig() defaults, redefined here since
# config.nim is JS-only.

const
  DEFAULT_PARTICLE_COUNT = 32000
  DEFAULT_SPECIES_COUNT = 4
  DEFAULT_INTERACTION_RADIUS = 50
  DEFAULT_FORCE_STRENGTH = 1.0
  DEFAULT_FRICTION = 0.12
  DEFAULT_TIME_SCALE = 0.5
  DEFAULT_PARTICLE_SIZE = 3
  DEFAULT_TRAIL_ALPHA = 0.96
  DEFAULT_GLOW_INTENSITY = 0.8
  DEFAULT_MAX_VELOCITY = 50.0
  DEFAULT_GLOW_RADIUS_SCALE = 3.0
  DEFAULT_GLOW_FALLOFF = 6.0
  DEFAULT_GLOW_WARMTH = 0.4
  LEGACY_GLOW_BASE_RADIUS = 12.0
  DEFAULT_SPH_REST_DENSITY = 1.0
  DEFAULT_SPH_STIFFNESS = 8.0
  DEFAULT_SPH_VISCOSITY = 0.1
  # DEFAULT_RD_FEED/DEFAULT_RD_KILL reference field_core's own constants
  # directly, not literals, so the two can't drift apart.
  DEFAULT_RD_FEED = field_core.RD_DEFAULT_FEED
  DEFAULT_RD_KILL = field_core.RD_DEFAULT_KILL
  WORLD_W = 3840.0
  WORLD_H = 2160.0

suite "Configuration Defaults Contract":
  test "default particleCount within buffer limits":
    check DEFAULT_PARTICLE_COUNT > 0
    check DEFAULT_PARTICLE_COUNT <= MAX_PARTICLES

  test "default speciesCount within matrix limits":
    check DEFAULT_SPECIES_COUNT >= 1
    check DEFAULT_SPECIES_COUNT <= MAX_SPECIES

  test "default interactionRadius is reasonable":
    check DEFAULT_INTERACTION_RADIUS >= 16
    check DEFAULT_INTERACTION_RADIUS <= 500

suite "Configuration Invariants":
  test "friction coefficient in valid range":
    check DEFAULT_FRICTION >= 0.0
    check DEFAULT_FRICTION <= 1.0

  test "trailAlpha value in valid range":
    check DEFAULT_TRAIL_ALPHA >= 0.0
    check DEFAULT_TRAIL_ALPHA <= 1.0

  test "timeScale produces stable simulation":
    check DEFAULT_TIME_SCALE > 0.0
    check DEFAULT_TIME_SCALE <= 2.0

  test "forceStrength is positive":
    check DEFAULT_FORCE_STRENGTH > 0.0

  test "maxVelocity is positive":
    check DEFAULT_MAX_VELOCITY > 0.0

  test "glowIntensity is non-negative":
    check DEFAULT_GLOW_INTENSITY >= 0.0

  test "particleSize is positive":
    check DEFAULT_PARTICLE_SIZE > 0

  test "SPH defaults are physically sensible":
    ## Rest density and stiffness set the Tait EOS; viscosity is XSPH's blend fraction in [0,1].
    check DEFAULT_SPH_REST_DENSITY > 0.0
    check DEFAULT_SPH_STIFFNESS > 0.0
    check DEFAULT_SPH_VISCOSITY >= 0.0
    check DEFAULT_SPH_VISCOSITY <= 1.0

  test "reaction-diffusion defaults sit in the Gray-Scott self-replicating-spots regime":
    ## Kill must exceed feed so the depleting term (feed+kill)*inhibitor dominates at low
    ## activator, per field_core's direction-property tests.
    check DEFAULT_RD_FEED > 0.0
    check DEFAULT_RD_KILL > 0.0
    check DEFAULT_RD_KILL > DEFAULT_RD_FEED

  test "glow knob defaults reproduce the legacy hard-coded glow radius":
    ## baseRadius in glow.wgsl is params.baseSize * params.glowRadiusScale, where
    ## baseSize = particleSize + 1 (webgpu_render.nim); at the defaults this
    ## product equals 12.0.
    check (DEFAULT_PARTICLE_SIZE + 1).float * DEFAULT_GLOW_RADIUS_SCALE ==
      LEGACY_GLOW_BASE_RADIUS

  test "glow knob defaults are physically sensible":
    check DEFAULT_GLOW_RADIUS_SCALE > 0.0
    check DEFAULT_GLOW_FALLOFF > 0.0
    check DEFAULT_GLOW_WARMTH >= 0.0
    check DEFAULT_GLOW_WARMTH <= 1.0

suite "Configuration Relationships":
  test "speciesCount does not exceed MAX_SPECIES":
    check DEFAULT_SPECIES_COUNT <= MAX_SPECIES

  test "particleCount does not exceed MAX_PARTICLES":
    check DEFAULT_PARTICLE_COUNT <= MAX_PARTICLES

  test "interactionRadius enables meaningful spatial optimization":
    check DEFAULT_INTERACTION_RADIUS.float < WORLD_W / 4
    check DEFAULT_INTERACTION_RADIUS.float < WORLD_H / 4

  test "default timeScale is conservative":
    check DEFAULT_TIME_SCALE <= 1.0

  test "friction provides observable damping":
    check DEFAULT_FRICTION > 0.0
    check DEFAULT_FRICTION < 0.5

suite "Limit Constants Contract":
  test "MAX_SPECIES supports attraction matrix":
    check MAX_SPECIES * MAX_SPECIES == 144

  test "MAX_PARTICLES provides headroom above default":
    check MAX_PARTICLES >= DEFAULT_PARTICLE_COUNT * 2

  test "MAX_GRID supports fine-grained spatial hashing":
    check MAX_GRID >= 128

static:
  doAssert MAX_SPECIES >= 2, "Need at least 2 species for particle life"

  doAssert MAX_PARTICLES > 0, "MAX_PARTICLES must be positive"

  doAssert DEFAULT_PARTICLE_COUNT <= MAX_PARTICLES, "Default particle count exceeds limit"
  doAssert DEFAULT_SPECIES_COUNT <= MAX_SPECIES, "Default species count exceeds limit"
