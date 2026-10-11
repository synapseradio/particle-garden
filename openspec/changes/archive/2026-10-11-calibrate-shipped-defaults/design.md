# Design: settling the shipped defaults

Article 8 of `docs/engineering-principles.md` bounds a value at what the mechanism can do, derived
from the code and its arithmetic, never from a calibration run. Each of the five values this change
touches is one of two kinds: a bound the code's arithmetic derives, or a look choice that no
mechanism bounds. This document says which each is and how each is recorded.

## Decision 1: four values are look choices

`CROWDING_STRENGTH_MAX` (2.0), `MATRIX_MAX_VALUE` (0.330), `FORCE_WEATHER_WAYPOINTS` and
`FORCE_WEATHER_DEFAULT_SPEED` (0.5) are look choices, picked by ear in play. No mechanism bounds any
of them:

- Crowding is a texture control on the species force. It bounds no compression: past the crowd onset
  the onset fade thins attraction at every crowding strength (`core-force-interface`, `crowd-onset`),
  so no stability or collapse bound sets the ceiling.
- The matrix band sets how hard species pull on each other. Any value inside the band runs, so where
  the band ends is a choice about how the world looks.
- The waypoints are a constructed spread: five points, each moving at least two axes away from its
  neighbours, every coordinate inside its range with room to spare. The static in-range assertion
  holds what the code needs of them.
- The default speed is one tour every two minutes, twice the climate's rate, inside the range its
  aliases bound.

Each keeps its value. Its comment and its `docs/slider-interactions.md` § 7 row state it as a value
picked by ear, under the § 7 status "B", and cite no calibration task.

Rejected: **measuring them in-app.** Article 8 sets no measured bound from a calibration run, and no
run would tell a look choice anything a player's ear does not.

## Decision 2: the SPH radius fraction floor is derived from the pair distance floor

**The arithmetic.** Both SPH shaders floor every pair distance at `sqrt(minDistanceSq)`:
`clampedDistSq = max(distanceSq, MIN_DISTANCE_SQ)` in `web/shaders/src/forces-sph.wgsl`, with
`minDistanceSq: 4.0` in `src/shader_config.nim`, so 2 px. Both kernels return 0 for `r >= h`
(`web/shaders/modules/sph_kernels.wgsl`). A smoothing radius `h` at or below 2 px therefore sees no
neighbour at any separation, and the fluid computes nothing. The smoothing radius is
`interactionRadius × fraction`, smallest at `INTERACTION_RADIUS_MIN` (10), so the fraction must
exceed `2 / 10 = 0.2`. Exactly 0.2 is still inert, because a radius equal to the floor fails
`r < h`.

**The value.** The fraction control carries precision 2 (`src/ui/api/param_descriptor.nim`,
`sphRadiusFraction`), so the smallest offered value strictly above 0.2 is 0.21.
`SPH_RADIUS_FRACTION_MIN` becomes 0.21.

**The assertion.** A static assertion holds
`SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN.float > sqrt(activeConfig.tuning.minDistanceSq)`.
It sits in `src/shader_config.nim`, because that module imports `src/config_ranges.nim` and the
reverse import would form a cycle. A change that lowers `INTERACTION_RADIUS_MIN` or raises the pair
distance floor fails the build until the fraction floor moves with it.

Rejected: **deriving the floor in the constant's expression.** `ceil(100 × sqrt(minDistanceSq) /
INTERACTION_RADIUS_MIN + ε) / 100` would follow its inputs, but `src/config_ranges.nim` cannot read
the tuning without the cycle above, and the literal with an assertion states the value a reader looks
for.

**The stiffness ceiling.** That ceiling is linear in the smoothing radius (`stableStiffnessCeiling` in
`src/sph_core.nim`), so raising the floor raises the worst-case ceiling and strands no labelled
stiffness notch. The notch sweep in `tests/test_param_descriptor.nim` re-scopes itself from the
constant and confirms it.

**Saved worlds.** A current-schema preset carrying a fraction below 0.21 decodes clamped to 0.21,
as every schema field clamps (`src/preset.nim`). The v1 branch pins the fraction at 1.0, so v1
worlds are unaffected.

## Decision 3: the mirrored speed literal stays

`src/preset.nim` carries the force weather speed default as the literal `0.5` (`forceWeatherSpeed`),
and `tests/test_preset.nim` asserts it equals `FORCE_WEATHER_DEFAULT_SPEED`. This change keeps the
value, so neither moves; a later pick moves both, and the mirror assertion goes red on one alone.

## What holds each value

- The crowding floor, the matrix symmetry, the fraction's range, the waypoints' range and the speed's
  range: static assertions in `src/config_ranges.nim`.
- The fraction floor's derivation: the static assertion in `src/shader_config.nim` (Decision 2).
- The tour's in-range, no-jump and easing guarantees over the force table: `tests/test_climate_core.nim`,
  suite "The Force Weather Rides The Same Tour".
- The look choices' records: review, against the comment and the § 7 row. No gate reads prose.
