## MODIFIED Requirements

### Requirement: Force weather is a waypoint table on the one tour

The force weather SHALL be a waypoint table registered with the single parameterised tour, never a
second loop. One advance implementation serves both tables (`tourAt`, `tourPhaseStep`, `tourAdvance`
in `src/climate_core.nim`), parameterised over the table's arity: the climate has two axes and the
force weather has three (`ForceAxis`, `FORCE_WEATHER_PARAM_IDS`, `FORCE_WEATHER_TOUR` in
`src/climate_core.nim`). The frame clock drives it through the shipped Tour row naming
`FORCE_WEATHER_TOUR_ID` (`src/ui/input/shipped_mapping.nim`). The force table's waypoints live beside
the ranges they must satisfy (`FORCE_WEATHER_WAYPOINTS` in `src/config_ranges.nim`), under a static
in-range assertion in the same file, per the range authority's rule that notch tables live with their
ranges.

The waypoints are a look choice, picked by ear in play. Five points, each moving at least two axes
away from its neighbours so no segment reads as a single slider drifting, placed to keep the tour
inside every range with room to spare. The table's comment and its `docs/slider-interactions.md` § 7
row state them as picked values, and no requirement asks for a measurement to set them. The default
speed is the range authority's to state ("The crowding and scale ranges").

The single-tour implementation and the static in-range assertion are fully held
(`tests/test_climate_core.nim`, suites "One Tour Serves Any Table" and "The Force Weather Rides The
Same Tour").

#### Scenario: A second loop cannot appear

- **WHEN** the native tour sweeps run
- **THEN** the same advance and easing code executes for the RD table and the force table,
  parameterised over the table — there is no second implementation for a test to cover

#### Scenario: A range narrows past a waypoint

- **WHEN** a force parameter's range is narrowed past one of the table's coordinates
- **THEN** the static assertion fails the build instead of shipping an unreachable waypoint
