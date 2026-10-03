## MODIFIED Requirements

### Requirement: The crowding and scale ranges

`src/config_ranges.nim` SHALL define these tunables' bounds under the standard static non-emptiness
and default-in-range assertions:

- **Crowding strength.** The range SHALL include zero, and zero SHALL be an ordinary reachable
  slider position, because strength zero is exactly the uncrowded force law and keeping it reachable
  is what makes the term bisectable. Zero is a labelled notch, and a static assertion pins
  `CROWDING_STRENGTH_MIN` at zero. Crowding is a texture control on the species force and bounds no
  compression (`bounded-crowding`; the onset fade in `crowd-onset` thins attraction past the crowd
  onset at every crowding strength). `CROWDING_STRENGTH_MAX` (2.0) is therefore a look choice, picked
  by ear in play, and its comment and its `docs/slider-interactions.md` § 7 row state it as one. The
  ceiling sweep in `tests/test_physics.nim` reads the constant from here, so a new pick re-scopes the
  sweep without a second edit.
- **Attraction matrix band.** `MATRIX_MAX_VALUE` (0.330) is a look choice, picked by ear in play, and
  its comment and its § 7 row state it as one. `MATRIX_MIN_VALUE` SHALL stay the negative of
  `MATRIX_MAX_VALUE`, which a static assertion holds.
- **SPH radius fraction.** The maximum SHALL be exactly 1, so a fluid kernel equal to the force kernel
  stays representable — capped there because a smoothing radius past the neighbour sweep's reach would
  silently drop neighbours instead of gathering more. The minimum SHALL be derived from the code, as
  the smallest value at the fraction control's precision (2 decimals) whose smoothing radius at
  `INTERACTION_RADIUS_MIN` exceeds the pair distance floor. Both SPH shaders floor every pair distance
  at `sqrt(minDistanceSq)` (`clampedDistSq = max(distanceSq, MIN_DISTANCE_SQ)` in
  `web/shaders/src/forces-sph.wgsl`; `minDistanceSq: 4.0` in `src/shader_config.nim`, so 2 px), and
  both kernels return 0 for `r >= h` (`web/shaders/modules/sph_kernels.wgsl`), so a smoothing radius
  at or below the floor sees no neighbour. At `INTERACTION_RADIUS_MIN` of 10 that floor is the
  fraction 0.2, and the minimum is 0.21. The floor also keeps the fraction strictly positive, which
  the kernel normalizations need (`poly6Weight2d` and `spikyGradientMagnitude2d` in
  `src/sph_core.nim` divide by a power of the radius). A static assertion SHALL hold
  `SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN > sqrt(minDistanceSq)`, so a change to either
  input fails the build until the floor moves with it. It sits in `src/shader_config.nim`, the module
  that sees both the range and the tuning, because `src/shader_config.nim` imports
  `src/config_ranges.nim`. The floor decides the worst-case stiffness ceiling, so the derived-bound
  notch sweep re-scopes from it and confirms every labelled stiffness notch stays live.
- **Force weather speed.** Bounded like the climate speed, in the same tours-per-minute unit —
  `FORCE_WEATHER_SPEED_MIN` and `FORCE_WEATHER_SPEED_MAX` alias `CLIMATE_SPEED_MIN` and
  `CLIMATE_SPEED_MAX` rather than restating them. `FORCE_WEATHER_DEFAULT_SPEED` (0.5, one tour every
  two minutes) is a look choice, picked by ear in play, and SHALL stay inside the range; its comment
  and its § 7 row state it as one.

**agent-checkable** for the look choices' records: each of the four constants' comments and § 7 rows
names it a picked value, and no row cites a calibration task. The floor's derivation is held by the
static assertion.

#### Scenario: Crowding can be turned off

- **WHEN** the player drags the crowding strength to its minimum
- **THEN** the stored value is exactly zero and the force law is the uncrowded one

#### Scenario: A zero smoothing radius is unrepresentable

- **WHEN** input drives the radius fraction to its minimum
- **THEN** the stored value is strictly positive, and the reason lives beside the constant

#### Scenario: The smoothing radius clears the pair floor at the bottom of its slider

- **WHEN** the radius fraction and the interaction radius both sit at their minimums
- **THEN** the smoothing radius exceeds the 2 px pair distance floor, so a neighbour at the floor
  distance falls inside the kernel's support

#### Scenario: An input to the floor moves

- **WHEN** `INTERACTION_RADIUS_MIN` falls or `minDistanceSq` rises so that the floor's smoothing
  radius no longer clears the pair distance floor
- **THEN** the static assertion fails the build until `SPH_RADIUS_FRACTION_MIN` moves with it

### Requirement: The attraction matrix's coordinates are one recorded range decision

The matrix bounds SHALL be `[-0.330, 0.330]` with step `0.001` and three-decimal display precision,
held in `src/config_ranges.nim` as the single source consumed by matrix state, the preset schema, and
the boundary — no copy elsewhere, and no restatement in TypeScript. A static assertion pins the band
symmetric, because `cellColorFromValue` and `sampleRuleValue` both read magnitude against
`MATRIX_MAX_VALUE` alone.

The band is a look choice, picked by ear in play, and its comment and its
`docs/slider-interactions.md` § 7 row state it as one. No mechanism bounds it: any value inside the
band runs, so where the band ends is a choice about how the world looks.

The matrix random-fill distribution SHALL be scaled to the bounds: `RULE_WILDNESS_MIN` and
`RULE_WILDNESS_MAX` are sigma as a fraction of `MATRIX_MAX_VALUE`, and `sampleRuleValue` applies that
scale, so the wildness range keeps its meaning across any matrix re-range. `tests/test_matrix.nim`
holds the scaling, the rejection of out-of-range draws, and the inclusive boundaries.

#### Scenario: One authority, no copies
- **WHEN** the source tree is searched for the matrix bounds, step, or precision
- **THEN** exactly one definition exists, in `src/config_ranges.nim`, and every consumer — matrix
  state, preset schema, boundary, editor — reads it from there

#### Scenario: The fill distribution matches the bounds
- **WHEN** a random matrix is generated
- **THEN** its values land inside the served bounds with a spread scaled to them, not to bounds
  ten times wider
