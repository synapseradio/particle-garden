# Settle the shipped defaults

## Why

Five shipped values are still recorded as waiting on a calibration run that will not happen. Article 8
of `docs/engineering-principles.md` bounds a value at what the mechanism can do, derived from the code
and its arithmetic rather than from a calibration run. Each value below either derives from the code or
is a look choice, and the records beside them and in `docs/slider-interactions.md` § 7 should say which.

- `CROWDING_STRENGTH_MAX = 2.0` (`src/config_ranges.nim`) bounds texture only. Crowding shapes how
  attraction thins in a crowd and bounds no compression (`core-force-interface`, `bounded-crowding`), so
  no stability bound sets its ceiling. § 7 lists it as provisional, pending a calibration.
- `MATRIX_MAX_VALUE = 0.330` (`src/config_ranges.nim`) bounds the attraction-matrix band. § 7 lists it
  as provisional, pending a sweep against the crowding ceiling.
- `FORCE_WEATHER_WAYPOINTS` (`src/config_ranges.nim`) states of itself "Chosen by construction", and
  `FORCE_WEATHER_DEFAULT_SPEED = 0.5` (`src/climate_core.nim`) is one tour every two minutes, twice the
  climate's rate. The main `weather` spec marks the table provisional and **unenforced** until an
  in-app calibration watches it.
- `SPH_RADIUS_FRACTION_MIN = 0.1` (`src/config_ranges.nim`) sits inside the region where the fluid
  computes nothing. Both shaders floor every pair distance at 2 px (`clampedDistSq = max(distanceSq,
  MIN_DISTANCE_SQ)` in `web/shaders/src/forces-sph.wgsl`, `minDistanceSq: 4.0` in
  `src/shader_config.nim`), and both kernels return 0 for `r >= h`
  (`web/shaders/modules/sph_kernels.wgsl`). A smoothing radius at or below 2 px therefore sees no
  neighbour, and `0.1 × INTERACTION_RADIUS_MIN` (10) is 1 px. The floor's bottom position is inert at
  the narrowest interaction radius the slider offers.

## What Changes

- The crowding ceiling, the matrix band, the five force-weather waypoints and the force-weather default
  speed are look choices, picked by ear in play. Each keeps its value. Its comment and its § 7 row state
  it as a picked value, and no requirement asks for a measurement to set it.
- `SPH_RADIUS_FRACTION_MIN` derives from the code: the smallest value at the fraction control's
  precision (2 decimals) whose smoothing radius at `INTERACTION_RADIUS_MIN` exceeds the 2 px pair
  distance floor. That is `0.21`, since `2 px / INTERACTION_RADIUS_MIN` is `0.2` and a radius of exactly
  2 px is still inert. A static assertion in `src/shader_config.nim` ties the floor to
  `INTERACTION_RADIUS_MIN` and the shader's pair-distance floor, so a change to either fails the build
  until the floor moves with it.
- **BREAKING (saved worlds):** a preset carrying a fraction below `0.21` decodes clamped up to `0.21`,
  the way every schema field clamps (`src/preset.nim`). At interaction radii above 20 px a fraction in
  `[0.1, 0.21)` computed a fluid, so such a world's fluid scale changes. Schema-version-1 worlds are
  unaffected, because the v1 branch pins the fraction at `1.0`. `core-force-interface`'s "No saved
  world is rescaled by a change to the default" (`sph-scale`, "The fluid's shipped character is a set
  of look choices") concerns the default, not the floor, so this clamp does not contradict it.
- The two `src/preset.nim` comments that stated the shipped fraction default as below 1 are corrected
  (landed: both now state the default as the whole interaction radius).
- The crowding default stays `0.0`. `core-force-interface` owns that requirement and the crowding
  ceiling's requirement whole (`bounded-crowding`, "Crowding ships off, and its ceiling is a look
  choice"); this change carries no `bounded-crowding` or `sph-scale` delta.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `parameter-range-authority`: "The crowding and scale ranges" states the crowding ceiling and the
  matrix band as picked look values, the radius-fraction floor as derived from the pair-distance floor
  and `INTERACTION_RADIUS_MIN` under a static assertion, and the force-weather default speed as a picked
  value inside its aliased range. "The attraction matrix's coordinates are one recorded range decision"
  replaces its pending-calibration paragraph with the band as a look choice.
- `weather`: "Force weather is a waypoint table on the one tour" states the waypoints as look choices
  picked by ear and drops its **unenforced** calibration label.

## Impact

- `src/config_ranges.nim`: the comments on `CROWDING_STRENGTH_MAX`, `MATRIX_MAX_VALUE` and
  `FORCE_WEATHER_WAYPOINTS`; `SPH_RADIUS_FRACTION_MIN` to `0.21` with its derivation.
- `src/shader_config.nim`: the static assertion tying the floor to `minDistanceSq` and
  `INTERACTION_RADIUS_MIN` (this module imports `src/config_ranges.nim`, so the reverse would cycle).
- `src/climate_core.nim`: the comment on `FORCE_WEATHER_DEFAULT_SPEED`.
- `docs/slider-interactions.md` § 7: the five rows' status and justification.
- Tests: `tests/test_param_descriptor.nim`'s notch sweep reads the floor from the range authority and
  re-scopes itself; `tests/test_preset.nim`'s decode tests write and read back
  `SPH_RADIUS_FRACTION_MIN`.
