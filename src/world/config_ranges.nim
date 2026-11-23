# The range every user-facing tunable takes. control/param_descriptor.nim and
# preset.nim's clamp bounds both read these constants, so the slider and the
# preset schema cannot drift apart.

from std/math import ceil, sqrt
import ../core/memory_layout
import ../core/sph_core
import ../core/field_core
import ../core/bloom_core
import ../core/body_core
import ../core/long_range_core
from ../core/physics_core import FRAME_DT_REFERENCE, VELOCITY_FIXED_POINT_SCALE,
  MOUSE_FORCE_PEAK, BLAST_FORCE_PEAK

const
  PARTICLE_COUNT_MIN* = 100
  PARTICLE_COUNT_MAX* = memory_layout.MAX_PARTICLES
  SPECIES_COUNT_MIN* = 2
    ## Particle life needs at least two species for cross-species rules to exist.
  SPECIES_COUNT_MAX* = memory_layout.MAX_SPECIES
  INTERACTION_RADIUS_MIN* = 10
  INTERACTION_RADIUS_MAX* = 150
  FORCE_STRENGTH_MIN* = 0.0
    ## Zero is an ordinary coupling strength. `fMul` scales both force zones
    ## (`src/core/physics_core.nim`), so zero removes short-range repulsion too:
    ## a pair below the onset passes through and a packed crowd stays packed.
  FORCE_STRENGTH_MAX* = 5.0
  CROWDING_STRENGTH_MIN* = 0.0
    ## Zero is the force law without crowding, `1 / (1 + 0 * log(1 + density))`
    ## = 1, so it must stay reachable; it is also the shipped default.
  CROWDING_STRENGTH_MAX* = 2.0
    ## Picked by ear in play; bounds texture.
    ## https://github.com/synapseradio/particle-garden/blob/main/docs/research/slider-interactions.md#7-calibration-inventory
  FLUID_STRENGTH_MIN* = 0.0
  FLUID_STRENGTH_MAX* = 1.0
    ## One is the whole fluid: this multiplies the pass's entire velocity
    ## contribution, so more would amplify pressure past the stability analysis.
    ## Stiffness is the control for a stiffer fluid.
  LONG_RANGE_STRENGTH_MIN* = 0.0
    ## Zero is an ordinary coupling strength and the shipped default: the
    ## long-range mesh changes nothing until this slider moves.
  LONG_RANGE_STRENGTH_MAX* = 1.0
  LONG_RANGE_REACH_MIN* = 60.0
    ## The screening length lambda in world units, strictly positive: the
    ## uniform carries 1/lambda^2 (long_range_core.lrInverseReachSq), so zero has
    ## no finite representation, and a reach below the grid's cell size (7.5 by
    ## 8.4375 units at the shipped size) names a force the softening already
    ## removed. Below the neighbour sweep's maximum reach of 150 deliberately: a
    ## floor at 150 would make the coupling long-range-only.
  LONG_RANGE_REACH_MAX* = 4000.0
    ## Above the world's width of 3840, so the unscreened 2D limit is a slider
    ## position rather than an asymptote.
  LR_GRID_SIZES* = [
    (w: 256, h: 128),
    (w: 512, h: 256),
  ]
    ## A selector rather than a numeric range, so a size that is not a power of
    ## two or exceeds the allocation ceiling is unrepresentable. The assertions
    ## at the bottom of this file hold each size to the ceiling in memory_layout
    ## and to the line length the transform's workgroup array is compiled for.
    ## Both aspects are 2:1, which keeps the cell aspect, and so the kernel's
    ## anisotropy, 1.125 at every position.
  LONG_RANGE_GRID_INDEX_MIN* = 0
  LONG_RANGE_GRID_INDEX_MAX* = LR_GRID_SIZES.len - 1
    ## Derived from the table's length, so no second number can disagree.
  LONG_RANGE_GRID_INDEX_DEFAULT* = 1
    ## 512 x 256, the second declared position. docs/records/perf-report.md
    ## records the solve's GPU time at this size.
  FRICTION_MIN* = 0.0
  FRICTION_MAX* = 0.5
  MATRIX_MIN_VALUE* = -0.330
  MATRIX_MAX_VALUE* = 0.330
    ## Picked by ear in play. Same-species pile-up is shaped by this band and
    ## crowding attenuation.
    ## https://github.com/synapseradio/particle-garden/blob/main/docs/research/slider-interactions.md#7-calibration-inventory
  MATRIX_VALUE_STEP* = 0.001
  MATRIX_VALUE_PRECISION* = 3
  RULE_WILDNESS_MIN* = 0.1
  RULE_WILDNESS_MAX* = 0.6
    ## Sigma for the matrix rule sampler, as a fraction of MATRIX_MAX_VALUE
    ## (matrix_state.sampleRuleValue applies the scale), so it keeps its meaning
    ## across a matrix re-range.
  FORCE_WEATHER_WAYPOINTS* = [
    (strength: 0.8, radius: 45.0, friction: 0.04),
    (strength: 1.6, radius: 60.0, friction: 0.08),
    (strength: 2.4, radius: 35.0, friction: 0.16),
    (strength: 1.2, radius: 80.0, friction: 0.06),
    (strength: 0.5, radius: 55.0, friction: 0.02),
  ]
    ## A look choice, picked by ear in play.
    ## https://github.com/synapseradio/particle-garden/blob/main/docs/research/slider-interactions.md#7-calibration-inventory
    ## Five points, each moving at least two axes so no segment reads as one
    ## slider drifting; every coordinate sits well inside its range, so narrowing
    ## a range does not strand a waypoint. `ruleWildness` is excluded by
    ## measurement: it feeds `sampleRuleValue` alone (`src/api/web_api.nim`),
    ## which runs when the rules are re-sampled, so touring it moves a slider and
    ## changes nothing visible. `interactionRadius` is included despite its cost
    ## because `computeGridDimensions` already recomputes the grid every physics
    ## frame, so the tour walks the path a user dragging that slider walks.
    ## `radius` is a float here and `interactionRadius` an int: the tour
    ## interpolates in floats and the write path rounds, so the guarantees below
    ## are of the float path; the int lands within one unit of 140.
  TIME_SCALE_MIN* = 0.1
  TIME_SCALE_MAX* = 5.0
  SUBSTEPS_MAX* = 3
    ## Picked by ear. Each extra substep re-encodes every per-substep pass;
    ## docs/records/perf-report.md records the cost at 128 000 particles.
  PARTICLE_SIZE_MIN* = 1
  PARTICLE_SIZE_MAX* = 8
  PARTICLE_VISIBLE_RADIUS_FLOOR_PX* = 0.5
    ## Floor on the composed on-screen radius (camera_core.visibleRadiusPx),
    ## never on one factor: half a pixel of radius is one pixel of diameter, the
    ## smallest footprint the rasterizer reliably lights.
    ## tests/test_camera_core.nim holds the worst reachable corner above it.
  TRAIL_LENGTH_MIN* = 0.0
  TRAIL_LENGTH_MAX* = 200.0
  GLOW_INTENSITY_MIN* = 0.0
  GLOW_INTENSITY_MAX* = 3.0
  VELOCITY_GLOW_SCALE_MIN* = 0.0
  VELOCITY_GLOW_SCALE_MAX* = 5.0
  MAX_VELOCITY_MIN* = 0.0
  MAX_VELOCITY_MAX* = 100.0
  REPULSION_END_MIN* = 0.1
  REPULSION_END_MAX* = 0.9
  ATTRACTION_PEAK_MIN* = 0.5
  ATTRACTION_PEAK_MAX* = 0.95
  EXP_REPULSION_ALPHA_MIN* = 1.0
  EXP_REPULSION_ALPHA_MAX* = 15.0
  EXP_ATTRACTION_BETA_MIN* = 1.0
  EXP_ATTRACTION_BETA_MAX* = 10.0
  GLOW_RADIUS_SCALE_MIN* = 0.5
  GLOW_RADIUS_SCALE_MAX* = 8.0
  GLOW_FALLOFF_MIN* = 2.0
  GLOW_FALLOFF_MAX* = 12.0
  GLOW_WARMTH_MIN* = 0.0
  GLOW_WARMTH_MAX* = 1.0
  PALETTE_SATURATION_MIN* = 0.0
  PALETTE_SATURATION_MAX* = 1.0
  PALETTE_LIGHTNESS_MIN* = 0.0
  PALETTE_LIGHTNESS_MAX* = 1.0
  SPH_RADIUS_FRACTION_MIN* = 0.21
    ## Strictly positive: a zero smoothing radius divides by zero in both kernel
    ## normalizations, `4 / (PI * h^8)` and `30 / (PI * h^5)` (`src/core/sph_core.nim`).
    ## The stable stiffness ceiling falls linearly with this fraction
    ## (SPH_STABILITY_COEFFICIENT in src/core/sph_core.nim records why), so the
    ## floor decides the worst-case ceiling, 0.0025 * fraction * interactionRadius
    ## * substeps / dt; tests/test_param_descriptor.nim's sweep goes red on a
    ## stiffness notch above it. The pair distance is floored at 2 px
    ## (`minDistanceSq` in src/gpu/shader_config.nim) and both kernels return 0
    ## for `distance >= smoothingRadius` (web/shaders/modules/sph_kernels.wgsl),
    ## so a smoothing radius at or below 2 px sees no neighbour: at
    ## INTERACTION_RADIUS_MIN that edge is 0.2, and 0.21 is the first value that
    ## sees one. A static assertion in src/gpu/shader_config.nim holds the floor above it.
    ## https://github.com/synapseradio/particle-garden/blob/main/docs/research/slider-interactions.md#7-calibration-inventory
  SPH_RADIUS_FRACTION_MAX* = 1.0
    ## Exactly one, which the assertion below holds: one is the whole
    ## interaction radius, the kernel every earlier fluid world ran, so it must
    ## stay representable. Nothing above it: the neighbour sweep visits only the
    ## cell block around a particle, with cells sized to the interaction radius
    ## (`src/world/grid.nim`), so a larger smoothing radius would drop neighbours
    ## instead of gathering more.
  SPH_REST_DENSITY_MIN* = 0.2
  SPH_REST_DENSITY_MAX* = 4.0
  SPH_STIFFNESS_MIN* = 1.0
  SPH_STIFFNESS_MAX* = 40.0
  SPH_VISCOSITY_MIN* = 0.0
  SPH_VISCOSITY_MAX* = 1.0
  RD_FEED_MIN* = 0.010
  RD_FEED_MAX* = 0.085
    ## 0.085 clears Coral, whose feed coordinate is 0.082. A notch outside its own
    ## slider's range is a position the panel names and the player cannot reach;
    ## the static assertion below ties the ceiling to the regime table.
  RD_KILL_MIN* = 0.040
  RD_KILL_MAX* = 0.075
  RD_DEPOSIT_MIN* = 0.0
    ## Zero decouples the particles from the field, leaving the pattern to evolve on its own.
  RD_DEPOSIT_MAX* = 0.08
    ## Picked by ear. At the Pearson defaults (feed 0.030, kill 0.062) the field
    ## floods into a uniform bath from around 0.15 and diverges near 0.30; at the
    ## weakest corner (RD_FEED_MIN, RD_KILL_MIN) the (feed+kill)*B depletion
    ## opposing the deposit is about 1.8x weaker, so the ceiling sits well below
    ## that. 0.08 leaves roughly 2x margin there, which test_field_core's
    ## deposit-ceiling sweep checks.
  RD_FIELD_FORCE_MIN* = 0.0
    ## Zero leaves particles blind to the field, to watch the pattern evolve unstirred.
  RD_FIELD_FORCE_MAX* = RD_DEFAULT_FIELD_FORCE * 5.0
    ## Five times the default: violent, but bounded by the integrator's velocity
    ## clamp, and the setting test_field_core's chemotactic collapse suite
    ## measures at. Derived from the default, so it inherits the division by
    ## FIELD_PATTERN_SHRINK: the gradient is per cell and the impulse lands in
    ## world units. Non-negative deliberately: field-force.wgsl notes that a
    ## negative scale pulls particles up-gradient, concentrating deposits on
    ## inhibitor ridges in a positive-feedback loop nothing here has checked for
    ## stability.
  RD_REGIME_HIGH_FEED_DEPOSIT* = 0.040
    ## The deposit the high-feed regimes need, as a slider notch and as the floor
    ## the regime buttons apply; RD_REGIMES' `minDeposit` reads it for worms and
    ## coral, so the two cannot disagree. The minimum is also the gentlest:
    ## against each regime's unforced attractor (tests/test_field_core.nim, "The
    ## Regime Deposit Floor Preserves The Regime"), Coral at this floor sits 0.10
    ## from it and at RD_DEPOSIT_MAX 0.42, so a larger deposit distorts the regime
    ## it should reveal. Do not flatten the per-regime `minDeposit` into one value.
  # Named Gray-Scott regimes: representative (feed, kill) points from
  # docs/research/pearson-map.md's practitioner table. They are points, not
  # regions: Pearson publishes only a graphical phase map, so the sliders stay
  # continuous. They live here so the static assertions at the bottom of this
  # file fail the build on a label outside its own slider's range.
  RD_REGIMES* = [
    (id: "waves",     label: "Waves",     feed: 0.014, kill: 0.054, minDeposit: 0.0),
    (id: "mitosis",   label: "Mitosis",   feed: 0.028, kill: 0.062, minDeposit: 0.0),
    (id: "labyrinth", label: "Labyrinth", feed: 0.029, kill: 0.057, minDeposit: 0.0),
    (id: "spots",     label: "Spots",     feed: 0.035, kill: 0.065, minDeposit: 0.0),
    (id: "worms",     label: "Worms",     feed: 0.078, kill: 0.061,
     minDeposit: RD_REGIME_HIGH_FEED_DEPOSIT),
    (id: "coral",     label: "Coral",     feed: 0.082, kill: 0.059,
     minDeposit: RD_REGIME_HIGH_FEED_DEPOSIT),
  ]
    ## `minDeposit` is the floor for a regime to appear on the shipped path (no
    ## seed, colonies depositing through the splat kernel); zero means the default
    ## deposit ignites it. The floors are picked by ear. Worms and Coral do not
    ## ignite at RD_DEFAULT_DEPOSIT (0.02) at all, because their high feed rate
    ## depletes a nucleus faster than that deposit builds one; 0.040 ignites both
    ## on frame 4 (tests/test_field_core.nim), above the 0.030 boundary.
  CLIMATE_SPEED_MIN* = 0.05
    ## One tour every twenty minutes. Not zero: zero is the drift toggle's job,
    ## and a slider that could also stop the drift would give one state two controls.
  CLIMATE_SPEED_MAX* = 2.0
    ## Two tours a minute, bounded by CLIMATE_MAX_STEP: tests/test_climate_core.nim
    ## sweeps the loop at this speed and fails if a frame moves a slider past it.
  FORCE_WEATHER_SPEED_MIN* = CLIMATE_SPEED_MIN
  FORCE_WEATHER_SPEED_MAX* = CLIMATE_SPEED_MAX
    ## Tours per minute, the same band as the climate speed. Separate names
    ## because the two weathers run independently, so a reason to widen one lands
    ## in one edit.
  # Bounds camera_core.clampZoom is called with; they live here because this file
  # is the single source of every user-facing range.
  CAMERA_ZOOM_MIN* = 1.0
    ## The whole world framed to the window, the widest view: it never spans more
    ## than one world, so the render path draws each particle at a single nearest
    ## toroidal image.
  CAMERA_ZOOM_MAX* = 8.0
    ## Close enough that a particle and its immediate neighbours fill the view,
    ## where the matrix's behaviour reads as individual motion rather than bulk texture.
  # Labelled zoom positions, beside CAMERA_ZOOM_MIN/MAX so the same range assertions cover them.
  CAMERA_ZOOM_NOTCH_WORLD* = 1.0
    ## A literal rather than CAMERA_ZOOM_MIN: zoom 1 means this framing by
    ## definition, so the notch stays put if the floor moves.
  CAMERA_ZOOM_NOTCH_CREATURE* = CAMERA_ZOOM_MAX
  CAMERA_DRIFT_SPEED_MIN* = 0.05
    ## One view width every twenty minutes, about 70 px a minute in the 1400x900
    ## window main.nim opens: motion found by leaving and returning.
  CAMERA_DRIFT_SPEED_MAX* = 4.0
    ## One view width every fifteen seconds, about 93 px a second. Bounded by
    ## legibility: the fade pass reprojects the trail between consecutive cameras
    ## and breaks down only where frames stop overlapping, near 36 view widths a minute.
  CAMERA_DRIFT_SPEED_NOTCH_SCREEN* = 1.0
  # Per-species field chemistry: one value per species, edited in the chemistry
  # grid, clamped through the same range authority.
  SECRETION_MIN* = -1.0
    ## Full erosion. The magnitude matches the positive bound: the splat kernel's
    ## normalization conserves the deposit's total either way, and RD_DEPOSIT_MAX
    ## bounds the amplitude of both signs.
  SECRETION_MAX* = 1.0
    ## Full construction, and the default: a species deposits the Deposit
    ## slider's value. Every measurement behind RD_DEPOSIT_MAX and
    ## RD_DEPOSIT_SPLAT_RADIUS is taken here.
  TROPISM_MIN* = -1.0
    ## Full down-gradient authority. Negative chemosensitivity is stabilizing:
    ## particles pushed from their own deposits spread across the pattern, and no
    ## feedback loop closes.
  TROPISM_MAX* = 0.5
    ## Half authority up-gradient: climbing a self-deposited gradient closes a
    ## positive feedback loop, the Keller-Segel collapse mechanism (chi*M > 8*pi
    ## in 2D, docs/research/chemotaxis-stability.md), so the bound is asymmetric
    ## on purpose. Picked by ear: at pattern scale 1, fieldForceScale 37.5, 1.875
    ## world units per cell, no tropism up to 1024x this bound diverges the field
    ## at 5x RD_DEPOSIT_MAX and 2x this bound diverges it at 7.5x, so the deposit
    ## bracket is (5x, 7.5x]; tests/test_field_core.nim's "Chemotactic Collapse
    ## Bound" suite holds it. The collapse is chemotactic, not flooding: a frozen
    ## population laying the same 7.5x deposit saturates at maxB 0.876, because
    ## the (feed+kill)*B sink bounds amplitude but not concentration. Collapse
    ## lives in the product of tropism and deposit, so RD_DEPOSIT_MAX bounds the
    ## reachable range and this bound is a second line of defence; raising
    ## RD_DEPOSIT_MAX spends its margin. If the finite half of the bracket goes
    ## red, halve this constant and record the failing value here; never widen
    ## the test's ceiling.
  TROPISM_COLLAPSE_BRACKETS* = [
    (scale: 1.0, safe: 5.0, collapse: 7.5, witness: 2.0),
    (scale: 0.5, safe: 3.0, collapse: 5.0, witness: 2.0),
    (scale: 0.25, safe: 7.5, collapse: 10.0, witness: 2.0)]
    ## The collapse bracket at each pattern-scale step, deposits in multiples of
    ## RD_DEPOSIT_MAX and the witness in multiples of this bound. Picked by ear.
    ## A 64x64 harness (1.875 world units per cell, 120 frames, tropism 0 to
    ## 1024x, fieldForceScale 37.5 * sqrt(scale)) showed no sampled tropism
    ## diverging at `safe`, the witness diverging at `collapse`, and a frozen
    ## population not diverging.
  # Every bound below is body_core's, imported rather than restated, so the
  # overflow assertion and the stability sweep read the same bounds.
  BODIES_STRENGTH_MIN* = 0.0
    ## Zero is an ordinary coupling strength: the frame dispatches neither bodies pass.
  BODIES_STRENGTH_MAX* = body_core.BODY_STRENGTH_CEILING
  BODIES_DEFAULT_STRENGTH* = 1.0
    ## The coupling acts out of the box; nothing happens until a body exists, and
    ## the ignition rate below ships at zero.
  BODY_RADIUS_MIN* = body_core.BODY_RADIUS_FLOOR
  BODY_RADIUS_MAX* = body_core.BODY_RADIUS_CEILING
  BODY_DEFAULT_RADIUS* = 240.0
  BODY_BAND_MIN* = 25.0
    ## Strictly positive because the band divides the distance in the force law;
    ## every saved band was clamped against it. A particle stays inside a band
    ## this narrow because sim_registry.substepPlan counts the substeps its travel
    ## needs and clamps the effective Max Velocity past the ceiling.
  BODY_BAND_MAX* = body_core.BODY_BAND_CEILING
  BODY_DEFAULT_BAND* = 120.0
  BODY_PROXIMITY_MIN* = -body_core.BODY_FORCE_CEILING
  BODY_PROXIMITY_MAX* = body_core.BODY_FORCE_CEILING
    ## Signed and symmetric: positive pulls particles onto the surface, negative pushes them off.
  BODY_DEFAULT_PROXIMITY* = 6.0
  BODY_ENCLOSURE_MIN* = -body_core.BODY_FORCE_CEILING
  BODY_ENCLOSURE_MAX* = body_core.BODY_FORCE_CEILING
    ## Signed likewise: positive holds particles in, negative keeps them out.
  BODY_DEFAULT_ENCLOSURE* = 0.0
  BODY_LIFETIME_MIN* = body_core.BODY_LIFETIME_FLOOR
  BODY_LIFETIME_MAX* = body_core.BODY_LIFETIME_CEILING
  BODY_DEFAULT_LIFETIME* = 8.0
  BODY_IGNITION_RATE_MIN* = 0.0
    ## Zero means the world ignites none, the shipped default.
  BODY_IGNITION_RATE_MAX* = body_core.BODY_IGNITION_RATE_CEILING
  BODY_DEFAULT_IGNITION_RATE* = 0.0

  # These three back no descriptor or slider: they are a body's character, fixed
  # at ignition, so they travel on the ignition call and are clamped against
  # these bounds inside it, once, for every source.
  BODY_ANISOTROPY_MIN* = body_core.BODY_ANISOTROPY_FLOOR
  BODY_ANISOTROPY_MAX* = body_core.BODY_ANISOTROPY_CEILING
  BODY_ENVELOPE_SKEW_MIN* = -body_core.BODY_SKEW_EXTENT
  BODY_ENVELOPE_SKEW_MAX* = body_core.BODY_SKEW_EXTENT
  BODY_SUSTAIN_MIN* = body_core.BODY_SUSTAIN_FLOOR
  BODY_SUSTAIN_MAX* = body_core.BODY_SUSTAIN_CEILING
  # Temperature is signed (warm/cool), centred on 0.
  BLOOM_INTENSITY_MIN* = 0.0
  BLOOM_INTENSITY_MAX* = 3.0
  EXPOSURE_MIN* = 0.2
  EXPOSURE_MAX* = 3.0
  SATURATION_MIN* = 0.0
  SATURATION_MAX* = 2.0
  CONTRAST_MIN* = 0.5
  CONTRAST_MAX* = 2.0
  TEMPERATURE_MIN* = -1.0
  TEMPERATURE_MAX* = 1.0

# The scale-dependent field constants are picked by ear at scales 1.0, 0.5 and
# 0.25; the band suites in tests/test_field_core.nim check them.
const
  RD_PATTERN_SCALE_MAX* = 1.0
    ## The base diffusion rates; above 1 the activator crosses its Euler line.
  RD_PATTERN_SCALE_MIN* = 0.25
    ## The floor, picked by ear at 0.25: above the scale where the pattern falls
    ## to RD_MIN_RESOLVED_DIAMETER_CELLS (about 0.19), which the static assertion
    ## at the bottom of this file holds.
  RD_PATTERN_SCALE_DEFAULT* = RD_PATTERN_SCALE_MIN
  RD_PATTERN_SCALE_STEPS* = [RD_PATTERN_SCALE_MAX, 0.5, RD_PATTERN_SCALE_MIN]
  RD_REGIME_SCALE_ROWS* = [
    (id: "coral", scale: 0.5, feed: 0.080, kill: 0.059,
     minDeposit: RD_REGIME_HIGH_FEED_DEPOSIT),
    (id: "coral", scale: 0.25, feed: 0.0825, kill: 0.058,
     minDeposit: RD_REGIME_HIGH_FEED_DEPOSIT),
    (id: "worms", scale: 0.25, feed: 0.080, kill: 0.061,
     minDeposit: RD_REGIME_HIGH_FEED_DEPOSIT),
  ]
    ## Picked by ear; rows for the steps where a regime's scale-1 row drifts. A
    ## 64x64 harness over 150 frames, reading distance to the regime's own
    ## attractor over half the separation, gave Coral 0.082 / 0.245 at 0.5 and
    ## 0.202 / 0.348 at 0.25, and Worms 0.197 / 0.559 at 0.25, where its scale-1
    ## row ignites at the default deposit.
  RD_SCENT_STEPPED_IMPULSE* = [
    (scale: 1.0, ratio: 1.0), (scale: 0.5, ratio: 0.983),
    (scale: 0.25, ratio: 0.927)]
    ## The scent's strength-1 impulse under a gain of sqrt(scale) times its
    ## scale-1 gain, over its scale-1 value. Picked by ear. Peak axis gradient
    ## times sqrt(scale) on a 128x128 torus settled 6000 steps at the Pearson
    ## defaults (peak 0.0837 at scale 1) shows sqrt(scale) alone missing by up to 7.3%.

func rdScentGainFactor*(scale: float): float =
  ## g_scent(s) / g_scent(1). The per-cell gradient grows as 1/sqrt(s), so
  ## sqrt(s) alone would cancel it if the impulse tracked sqrt(s); it does not
  ## (RD_SCENT_STEPPED_IMPULSE), so it is corrected by the recorded ratio,
  ## interpolated linearly between steps.
  let steps = RD_SCENT_STEPPED_IMPULSE
  var ratio = steps[0].ratio
  if scale >= steps[0].scale:
    ratio = steps[0].ratio
  elif scale <= steps[^1].scale:
    ratio = steps[^1].ratio
  else:
    for index in 1 ..< steps.len:
      let hi = steps[index - 1]
      let lo = steps[index]
      if scale >= lo.scale and scale <= hi.scale:
        let t = (scale - lo.scale) / (hi.scale - lo.scale)
        ratio = lo.ratio + t * (hi.ratio - lo.ratio)
        break
  sqrt(scale) / ratio

func regimeRow*(id: string, scale: float): typeof(RD_REGIMES[0]) =
  var step = RD_PATTERN_SCALE_STEPS[0]
  for candidate in RD_PATTERN_SCALE_STEPS:
    if abs(candidate - scale) < abs(step - scale): step = candidate
  for regime in RD_REGIMES:
    if regime.id != id: continue
    result = regime
    for row in RD_REGIME_SCALE_ROWS:
      if row.id == id and row.scale == step:
        result.feed = row.feed
        result.kill = row.kill
        result.minDeposit = row.minDeposit
    return
  raise newException(KeyError, "no regime named " & id)

# The largest impulse per reference frame, on one axis, each velocity writer
# hands one particle at the range maxima. WGSL i32 atomics wrap
# (https://www.w3.org/TR/WGSL/#atomic-rmw), so the velocity words must hold
# the sum of these over a full crowd.
const
  SPECIES_PAIR_IMPULSE_MAX* = FORCE_STRENGTH_MAX *
    (1.0 + 2.0 * MATRIX_MAX_VALUE) * FRAME_DT_REFERENCE
    ## One pair at contact, forces.wgsl's exponential model.
  FLUID_PAIR_IMPULSE_MAX* = FLUID_STRENGTH_MAX *
    (SPH_MAX_PRESSURE_ACCEL * FRAME_DT_REFERENCE +
      (SPH_VISCOSITY_MAX + SPH_XSPH_EPSILON) * 2.0 * MAX_VELOCITY_MAX)
    ## One fluid pair: the pressure clamp plus the blend, whose normalized
    ## weight is at most 1 over a density floored at 1, across a velocity gap
    ## of at most twice the speed ceiling.
  POINTER_IMPULSE_MAX* = (MOUSE_FORCE_PEAK + BLAST_FORCE_PEAK) *
    FRAME_DT_REFERENCE
    ## The held pointer and a blast at strength 1, once per particle.
  BODIES_IMPULSE_MAX* = float(MAX_BODIES) * BODY_MAX_FORCE_PER_PARTICLE

# The two velocity words: the fluid's full crowd is 1 335 times the span of one
# i32 at 2^16, so the fluid splits each integer between a fine word and a coarse
# word counting 2^VELOCITY_COARSE_SHIFT fine quanta. Every other writer but the
# species force, which has its own word, adds to the fine word alone.
const
  VELOCITY_COARSE_SHIFT* = 12
    ## The fluid leaves a remainder below 2^shift per add in the fine word;
    ## at 12 the fine word keeps VELOCITY_FINE_ROOM for scent and long range.
  FLUID_COARSE_UNITS_PER_PAIR* = int(ceil(FLUID_PAIR_IMPULSE_MAX *
    VELOCITY_FIXED_POINT_SCALE / float(1 shl VELOCITY_COARSE_SHIFT)))

func fineWordCrowd(coarseShift: int): float =
  ## In fine quanta: the fluid's remainder below 2^coarseShift per add, plus the
  ## single-add writers.
  float(MAX_PARTICLES) * float((1 shl coarseShift) - 1) +
    (POINTER_IMPULSE_MAX + BODIES_IMPULSE_MAX) * VELOCITY_FIXED_POINT_SCALE

const
  VELOCITY_FINE_ROOM* = (float(high(int32)) -
    fineWordCrowd(VELOCITY_COARSE_SHIFT)) / VELOCITY_FIXED_POINT_SCALE
    ## The velocity per reference frame the fine word has left for scent and long range together.

# The crowd onset: past it a particle's attraction fades as onset / density,
# read in the world's own mean crowd density so it follows the live particle
# count and interaction radius.
const
  CROWD_ONSET_RATIO* = 6.3
    ## Picked by ear. x_on: where attraction starts fading, in multiples of the
    ## world's uniform crowd density.

  PRESSURE_STEP_BOUND* = 2.0
    ## theta: `B`'s value at rho 1, which the step limit holds `2 * ff * h * D`
    ## to at every retention. ff 1 meets it as `theta * r`, the landed limit. The
    ## symplectic map `v' = r(v - ff*s*lambda*x), x' = x + v'` is stable while
    ## `ff*lambda < 2(1+r)/r`, which is 4 at retention 1; half of that leaves a
    ## factor of 2 of margin.
  LONG_STEP_BOUND* = 1.2
    ## B∞: `B`'s value as rho -> 0.
  STIFFNESS_FIXED_POINT_SCALE* = 65536.0
    ## The stiffness word's quanta per unit of radial slope, 2^16: a constant
    ## distinct from the velocity words' because the quantities are not interchangeable.
  STIFFNESS_COARSE_SHIFT* = 12
    ## The largest shift a full crowd's summed stiffness fits under: at 13
    ## the fine word's full-crowd sum, `MAX_PARTICLES * (2^13 - 1)`,
    ## overflows `high(int32)`.

static:
  # Every range must be non-empty, or clamping inverts.
  doAssert PARTICLE_COUNT_MIN < PARTICLE_COUNT_MAX
  doAssert SPECIES_COUNT_MIN < SPECIES_COUNT_MAX
  doAssert PARTICLE_SIZE_MIN < PARTICLE_SIZE_MAX
  doAssert GLOW_RADIUS_SCALE_MIN < GLOW_RADIUS_SCALE_MAX
  doAssert GLOW_FALLOFF_MIN < GLOW_FALLOFF_MAX
  doAssert GLOW_WARMTH_MIN < GLOW_WARMTH_MAX
  doAssert SPH_REST_DENSITY_MIN < SPH_REST_DENSITY_MAX
  doAssert SPH_STIFFNESS_MIN < SPH_STIFFNESS_MAX
  doAssert FORCE_STRENGTH_MIN < FORCE_STRENGTH_MAX
  doAssert FLUID_STRENGTH_MIN < FLUID_STRENGTH_MAX
  doAssert CROWDING_STRENGTH_MIN < CROWDING_STRENGTH_MAX
  # Crowding shapes the force law rather than gating a pass, so it is absent
  # from the coupling loop below; zero reproduces the force law without it, and
  # a higher floor would make that world unreachable.
  doAssert CROWDING_STRENGTH_MIN == 0.0,
    "crowding strength zero is today's force law and must stay reachable"
  # Every coupling strength reaches zero; one loop, so a further coupling with a nonzero floor fails here.
  for strengthFloor in [FORCE_STRENGTH_MIN, FLUID_STRENGTH_MIN,
      RD_DEPOSIT_MIN, RD_FIELD_FORCE_MIN, BODIES_STRENGTH_MIN,
      LONG_RANGE_STRENGTH_MIN]:
    doAssert strengthFloor == 0.0,
      "a coupling strength's range excludes zero; every coupling can be " &
      "turned off through its own slider"
  # The bodies ranges are non-empty and each default sits inside its own.
  doAssert BODIES_STRENGTH_MIN < BODIES_STRENGTH_MAX
  doAssert BODY_RADIUS_MIN < BODY_RADIUS_MAX
  doAssert BODY_BAND_MIN < BODY_BAND_MAX
  doAssert BODY_BAND_MIN > 0.0,
    "the band divides the distance in the body force law; a zero band " &
    "divides by zero instead of naming a narrower one"
  doAssert BODY_PROXIMITY_MIN < BODY_PROXIMITY_MAX
  doAssert BODY_ENCLOSURE_MIN < BODY_ENCLOSURE_MAX
  doAssert BODY_PROXIMITY_MIN == -BODY_PROXIMITY_MAX and
    BODY_ENCLOSURE_MIN == -BODY_ENCLOSURE_MAX,
    "both body force signs are one quantity, so both ranges straddle zero " &
    "symmetrically"
  doAssert BODY_LIFETIME_MIN < BODY_LIFETIME_MAX
  doAssert BODY_IGNITION_RATE_MIN < BODY_IGNITION_RATE_MAX
  doAssert BODY_ANISOTROPY_MIN < BODY_ANISOTROPY_MAX
  doAssert BODY_ENVELOPE_SKEW_MIN < BODY_ENVELOPE_SKEW_MAX
  doAssert BODY_SUSTAIN_MIN < BODY_SUSTAIN_MAX
  doAssert BODIES_DEFAULT_STRENGTH >= BODIES_STRENGTH_MIN and
    BODIES_DEFAULT_STRENGTH <= BODIES_STRENGTH_MAX
  doAssert BODY_DEFAULT_RADIUS >= BODY_RADIUS_MIN and
    BODY_DEFAULT_RADIUS <= BODY_RADIUS_MAX
  doAssert BODY_DEFAULT_BAND >= BODY_BAND_MIN and
    BODY_DEFAULT_BAND <= BODY_BAND_MAX
  doAssert BODY_DEFAULT_PROXIMITY >= BODY_PROXIMITY_MIN and
    BODY_DEFAULT_PROXIMITY <= BODY_PROXIMITY_MAX
  doAssert BODY_DEFAULT_ENCLOSURE >= BODY_ENCLOSURE_MIN and
    BODY_DEFAULT_ENCLOSURE <= BODY_ENCLOSURE_MAX
  doAssert BODY_DEFAULT_LIFETIME >= BODY_LIFETIME_MIN and
    BODY_DEFAULT_LIFETIME <= BODY_LIFETIME_MAX
  doAssert BODY_DEFAULT_IGNITION_RATE >= BODY_IGNITION_RATE_MIN and
    BODY_DEFAULT_IGNITION_RATE <= BODY_IGNITION_RATE_MAX
  doAssert LONG_RANGE_STRENGTH_MIN < LONG_RANGE_STRENGTH_MAX
  doAssert LONG_RANGE_REACH_MIN < LONG_RANGE_REACH_MAX
  # The reach reaches the uniform as 1/lambda^2, which has no finite value at
  # zero, and the slider's travel is logarithmic, which has no zero either.
  doAssert LONG_RANGE_REACH_MIN > 0.0,
    "a reach of zero has no inverse squared screening length and no position " &
    "on a logarithmic track"
  # The declared sizes against the allocation ceiling they index inside and the
  # line the transform's workgroup array holds. A radix-2 transform has no
  # meaning on a line that is not a power of two.
  doAssert LR_GRID_SIZES.len > 0
  doAssert LONG_RANGE_GRID_INDEX_DEFAULT >= LONG_RANGE_GRID_INDEX_MIN and
    LONG_RANGE_GRID_INDEX_DEFAULT <= LONG_RANGE_GRID_INDEX_MAX
  for size in LR_GRID_SIZES:
    doAssert lrIsPowerOfTwo(size.w) and lrIsPowerOfTwo(size.h),
      "a declared long-range grid size is not a power of two"
    doAssert size.w <= LR_GRID_MAX_W and size.h <= LR_GRID_MAX_H,
      "a declared long-range grid size exceeds the allocation ceiling in " &
      "src/core/memory_layout.nim"
    let longestLine = max(size.w, size.h)
    doAssert longestLine <= LR_FFT_MAX_LINE,
      "a declared long-range grid has a line longer than the workgroup array " &
      "the transform is compiled with"
    doAssert (longestLine div 2) mod LR_FFT_WORKGROUP_SIZE == 0 or
      (longestLine div 2) < LR_FFT_WORKGROUP_SIZE,
      "a declared long-range grid's line leaves butterflies the transform's " &
      "workgroup covers neither one per thread nor by looping"
  doAssert SPH_VISCOSITY_MIN < SPH_VISCOSITY_MAX
  doAssert MATRIX_MIN_VALUE == -MATRIX_MAX_VALUE,
    "the matrix band is symmetric: the cell colour scale and the rule " &
    "sampler both read magnitude against MATRIX_MAX_VALUE alone"
  doAssert MATRIX_VALUE_STEP > 0.0
  doAssert SPH_RADIUS_FRACTION_MIN < SPH_RADIUS_FRACTION_MAX
  # The radius fraction shapes the fluid rather than gating a pass, so it is
  # absent from the coupling loop; its floor clears zero because zero divides by
  # zero in both kernel normalizations.
  doAssert SPH_RADIUS_FRACTION_MIN > 0.0,
    "a zero SPH smoothing radius divides by zero in both kernel " &
    "normalizations (src/core/sph_core.nim)"
  # At exactly 1 the smoothing radius cannot outrun the neighbour sweep, whose
  # cells are sized to the interaction radius; a higher ceiling would make
  # dropped neighbours expressible.
  doAssert SPH_RADIUS_FRACTION_MAX == 1.0,
    "the SPH smoothing radius must stay at or below the interaction radius " &
    "the neighbour sweep's cells are sized to"
  doAssert RD_FEED_MIN < RD_FEED_MAX
  doAssert RD_KILL_MIN < RD_KILL_MAX
  doAssert RD_DEPOSIT_MIN < RD_DEPOSIT_MAX
  doAssert RD_FIELD_FORCE_MIN < RD_FIELD_FORCE_MAX
  doAssert RD_DEFAULT_DEPOSIT >= RD_DEPOSIT_MIN and
    RD_DEFAULT_DEPOSIT <= RD_DEPOSIT_MAX
  doAssert RD_DEFAULT_FIELD_FORCE >= RD_FIELD_FORCE_MIN and
    RD_DEFAULT_FIELD_FORCE <= RD_FIELD_FORCE_MAX
  # field_core's Pearson defaults lie inside the slider range they default, so
  # a default change that escapes it fails the build.
  doAssert RD_DEFAULT_FEED >= RD_FEED_MIN and RD_DEFAULT_FEED <= RD_FEED_MAX
  doAssert RD_DEFAULT_KILL >= RD_KILL_MIN and RD_DEFAULT_KILL <= RD_KILL_MAX
  # Every named regime is reachable by both its sliders: a labelled notch the
  # slider cannot land on is an unreachable label. Narrowing RD_FEED_MAX below
  # 0.082 strands Coral.
  for regime in RD_REGIMES:
    doAssert regime.feed >= RD_FEED_MIN and regime.feed <= RD_FEED_MAX,
      "regime " & regime.id & " has a feed outside the feed slider's range"
    doAssert regime.kill >= RD_KILL_MIN and regime.kill <= RD_KILL_MAX,
      "regime " & regime.id & " has a kill outside the kill slider's range"
    doAssert regime.minDeposit >= RD_DEPOSIT_MIN and
      regime.minDeposit <= RD_DEPOSIT_MAX,
      "regime " & regime.id & " needs a deposit outside the deposit range"
  doAssert RD_REGIME_HIGH_FEED_DEPOSIT >= RD_DEPOSIT_MIN and
    RD_REGIME_HIGH_FEED_DEPOSIT <= RD_DEPOSIT_MAX
  for row in RD_REGIME_SCALE_ROWS:
    doAssert row.feed >= RD_FEED_MIN and row.feed <= RD_FEED_MAX,
      "regime " & row.id & "'s scale row has a feed outside the feed slider"
    doAssert row.kill >= RD_KILL_MIN and row.kill <= RD_KILL_MAX,
      "regime " & row.id & "'s scale row has a kill outside the kill slider"
    doAssert row.minDeposit >= RD_DEPOSIT_MIN and
      row.minDeposit <= RD_DEPOSIT_MAX,
      "regime " & row.id & "'s scale row needs a deposit outside the range"
    doAssert row.scale in RD_PATTERN_SCALE_STEPS,
      "regime " & row.id & "'s scale row sits off the band steps"
    var named = false
    for regime in RD_REGIMES:
      if regime.id == row.id: named = true
    doAssert named, "a scale row names no regime: " & row.id
  doAssert RD_PATTERN_SCALE_MAX == 1.0,
    "the ceiling is the base diffusion rates"
  doAssert RD_DIFFUSION_A * RD_PATTERN_SCALE_MAX * RD_DELTA_T <= 1.0,
    "the ceiling carries the activator past its explicit-Euler line"
  doAssert patternDiameterCells(RD_DIFFUSION_A * RD_PATTERN_SCALE_MIN) >=
    RD_MIN_RESOLVED_DIAMETER_CELLS,
    "the floor draws a pattern narrower than the grid resolves"
  doAssert RD_PATTERN_SCALE_DEFAULT >= RD_PATTERN_SCALE_MIN and
    RD_PATTERN_SCALE_DEFAULT <= RD_PATTERN_SCALE_MAX
  doAssert RD_PATTERN_SCALE_DEFAULT == RD_PATTERN_SCALE_MIN,
    "the default is the band's floor"
  doAssert RD_PATTERN_SCALE_STEPS[0] == RD_PATTERN_SCALE_MAX and
    RD_PATTERN_SCALE_STEPS[^1] == RD_PATTERN_SCALE_MIN,
    "the band steps run from the ceiling to the floor"
  for index in 1 ..< RD_PATTERN_SCALE_STEPS.len:
    doAssert RD_PATTERN_SCALE_STEPS[index] < RD_PATTERN_SCALE_STEPS[index - 1]
  doAssert RD_SCENT_STEPPED_IMPULSE.len == RD_PATTERN_SCALE_STEPS.len and
    TROPISM_COLLAPSE_BRACKETS.len == RD_PATTERN_SCALE_STEPS.len
  for index, step in RD_PATTERN_SCALE_STEPS:
    doAssert RD_SCENT_STEPPED_IMPULSE[index].scale == step,
      "the stepped scent impulse is recorded off the band steps"
    doAssert TROPISM_COLLAPSE_BRACKETS[index].scale == step,
      "a collapse bracket is recorded off the band steps"
    doAssert TROPISM_COLLAPSE_BRACKETS[index].safe > 1.0,
      "a collapse bracket's lower deposit edge falls within the deposit range"
  # The force weather's waypoints answer to the same rule, more sharply: the
  # tour interpolates between them, so a waypoint outside its range drags the
  # simulation somewhere its sliders cannot express, and convexity, which lets
  # the frame loop write the tour with no clamp, holds only while every waypoint
  # is inside the box. Narrowing FORCE_STRENGTH_MAX below 2.4,
  # INTERACTION_RADIUS_MAX below 80, or FRICTION_MAX below 0.16 fails here.
  for waypoint in FORCE_WEATHER_WAYPOINTS:
    doAssert waypoint.strength >= FORCE_STRENGTH_MIN and
      waypoint.strength <= FORCE_STRENGTH_MAX,
      "a force weather waypoint has a strength outside the strength slider"
    doAssert waypoint.radius >= INTERACTION_RADIUS_MIN.float and
      waypoint.radius <= INTERACTION_RADIUS_MAX.float,
      "a force weather waypoint has a radius outside the radius slider"
    doAssert waypoint.friction >= FRICTION_MIN and
      waypoint.friction <= FRICTION_MAX,
      "a force weather waypoint has a friction outside the friction slider"
  # The camera zoom notches are positions on the camera slider; the same rule covers them.
  for zoomNotch in [CAMERA_ZOOM_NOTCH_WORLD, CAMERA_ZOOM_NOTCH_CREATURE]:
    doAssert zoomNotch >= CAMERA_ZOOM_MIN and zoomNotch <= CAMERA_ZOOM_MAX
  doAssert CAMERA_DRIFT_SPEED_MIN < CAMERA_DRIFT_SPEED_MAX
  doAssert CAMERA_DRIFT_SPEED_MIN > 0.0,
    "the drift toggle stops the drift; a speed slider that could stop it too " &
    "would give one state two controls"
  doAssert CAMERA_DRIFT_SPEED_NOTCH_SCREEN >= CAMERA_DRIFT_SPEED_MIN and
    CAMERA_DRIFT_SPEED_NOTCH_SCREEN <= CAMERA_DRIFT_SPEED_MAX
  # Species chemistry: non-empty ranges, with field_core's defaults inside them.
  # The tropism range is asymmetric on purpose; the assertion below checks it,
  # so a "tidying" to [-1, +1] fails here rather than shipping unmeasured
  # up-gradient authority.
  doAssert SECRETION_MIN < SECRETION_MAX
  doAssert TROPISM_MIN < TROPISM_MAX
  doAssert TROPISM_MAX < -TROPISM_MIN,
    "tropism is bounded asymmetrically: up-gradient authority must stay " &
    "below down-gradient authority"
  doAssert RD_DEFAULT_SECRETION >= SECRETION_MIN and
    RD_DEFAULT_SECRETION <= SECRETION_MAX
  doAssert RD_DEFAULT_TROPISM >= TROPISM_MIN and
    RD_DEFAULT_TROPISM <= TROPISM_MAX
  # Camera zoom straddles 1.0, the view that frames the whole world, so the default view is reachable.
  doAssert CAMERA_ZOOM_MIN < CAMERA_ZOOM_MAX
  doAssert CAMERA_ZOOM_MIN <= 1.0 and CAMERA_ZOOM_MAX >= 1.0,
    "zoom range must contain 1.0, the whole world framed to the window"
  # Bloom/grade ranges are non-empty and their bloom_core defaults sit inside them.
  doAssert BLOOM_INTENSITY_MIN < BLOOM_INTENSITY_MAX
  doAssert EXPOSURE_MIN < EXPOSURE_MAX
  doAssert SATURATION_MIN < SATURATION_MAX
  doAssert CONTRAST_MIN < CONTRAST_MAX
  doAssert TEMPERATURE_MIN < TEMPERATURE_MAX
  doAssert BLOOM_DEFAULT_INTENSITY >= BLOOM_INTENSITY_MIN and
    BLOOM_DEFAULT_INTENSITY <= BLOOM_INTENSITY_MAX
  doAssert BLOOM_SWITCH_ON_INTENSITY > 0.0 and
    BLOOM_SWITCH_ON_INTENSITY <= BLOOM_INTENSITY_MAX,
    "toggleBloom must light bloom at a strength the slider can show"
  doAssert BLOOM_DEFAULT_EXPOSURE >= EXPOSURE_MIN and
    BLOOM_DEFAULT_EXPOSURE <= EXPOSURE_MAX
  doAssert BLOOM_DEFAULT_SATURATION >= SATURATION_MIN and
    BLOOM_DEFAULT_SATURATION <= SATURATION_MAX
  doAssert BLOOM_DEFAULT_CONTRAST >= CONTRAST_MIN and
    BLOOM_DEFAULT_CONTRAST <= CONTRAST_MAX
  doAssert BLOOM_DEFAULT_TEMPERATURE >= TEMPERATURE_MIN and
    BLOOM_DEFAULT_TEMPERATURE <= TEMPERATURE_MAX
  # The two velocity words each hold a full crowd at the range maxima.
  doAssert FLUID_STRENGTH_MAX <= 1.0,
    "the coarse word is budgeted at the fluid's gain ceiling of 1"
  doAssert VELOCITY_FINE_ROOM > 0.0,
    "a full crowd at the range maxima wraps the fine velocity word"
  doAssert MAX_PARTICLES * FLUID_COARSE_UNITS_PER_PAIR <= int(high(int32)),
    "a full crowd of fluid pairs wraps the coarse velocity word"
  doAssert float(MAX_PARTICLES) * SPECIES_PAIR_IMPULSE_MAX *
    VELOCITY_FIXED_POINT_SCALE <= float(high(int32)),
    "a full crowd of species pairs wraps the species velocity word"
  doAssert float(MAX_PARTICLES) * float((1 shl STIFFNESS_COARSE_SHIFT) - 1) <=
    float(high(int32)),
    "a full crowd's stiffness fine-word remainder wraps the fine word"
