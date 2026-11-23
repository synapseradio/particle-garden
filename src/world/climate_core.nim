# A weather is a closed tour of waypoints the frame loop walks through the
# ordinary setParam path, so the sliders visibly move. Pure; exercised natively.
#
# `tourAt` takes any table whose waypoints are indexed by that weather's own
# axis enum, so arity comes from the enum and one weather's point cannot be read
# as another's.
#
# By construction, not tuning: every point is a convex combination of two
# waypoints, and a set of ranges is a box, hence convex, so a table inside its
# box interpolates only inside it (config_ranges asserts that). No clamping is
# applied; it would hide a path that left the box. Segments join with smoothstep
# easing, whose zero derivative at both ends leaves no velocity corner at a
# waypoint.

import std/math
import config_ranges

func smoothstep(t: float): float =
  let clamped = clamp(t, 0.0, 1.0)
  clamped * clamped * (3.0 - 2.0 * clamped)

func wrapPhase*(phase: float): float =
  ## Every tour is closed, so phase is an angle: any real value names a point on
  ## it, and the frame loop never resets.
  result = phase - floor(phase)
  # floor() of a tiny negative can round to exactly 1.0 in floating point.
  if result >= 1.0:
    result = 0.0

func tourAt*[A](waypoints: openArray[array[A, float]],
                phase: float): array[A, float] =
  ## Phase 0 sits on the first waypoint; each 1/len advances one waypoint. The
  ## table is an argument so it can sit beside the ranges its coordinates must satisfy.
  let count = waypoints.len
  let scaled = wrapPhase(phase) * count.float
  let segment = min(int(scaled), count - 1)
  let eased = smoothstep(scaled - segment.float)
  let here = waypoints[segment]
  let next = waypoints[(segment + 1) mod count]
  for axis in result.low .. result.high:
    result[axis] = here[axis] + (next[axis] - here[axis]) * eased

func tourPhaseStep*(speed, deltaSeconds: float): float =
  ## `speed` is tours per minute, so a loop at 1.0 takes sixty seconds at any frame rate.
  speed * deltaSeconds / 60.0

func tourAdvance*(phase, speed, deltaSeconds: float): float =
  ## Wrapped, so a session left running for hours never reaches coarse float precision.
  wrapPhase(phase + tourPhaseStep(speed, deltaSeconds))


type ClimateAxis* = enum
  caFeed
  caKill

const CLIMATE_PARAM_IDS*: array[ClimateAxis, string] = [
  caFeed: "rdFeed",
  caKill: "rdKill",
]
  ## Named here and nowhere else: the parameter path resolves its descriptors
  ## through this array and gardenAPI serves it to the panel. Indexed by
  ## ClimateAxis, so an axis added without an id fails the build. These double as
  ## the regime coordinates, which is why the panel lights its regime buttons off
  ## the same list.

func rdClimateTour*(scale: float): array[RD_REGIMES.len, array[ClimateAxis, float]] =
  ## Each regime's row for the step nearest `scale` (regimeRow), so a drifting
  ## regime's waypoint follows the coordinates that still settle as it. Inherits
  ## config_ranges' in-range assertion over RD_REGIMES.
  for index, regime in RD_REGIMES:
    let row = regimeRow(regime.id, scale)
    result[index] = [caFeed: row.feed, caKill: row.kill]

const
  RD_CLIMATE_TOUR* = rdClimateTour(RD_PATTERN_SCALE_MAX)
  CLIMATE_WAYPOINTS* = RD_CLIMATE_TOUR.len
    ## One per named regime; the loop closes back to the first.
  CLIMATE_DEFAULT_SPEED* = 0.25
    ## One tour every four minutes: slow enough that the pattern settles into
    ## each regime (a morphology develops slower than it nucleates) and that a
    ## moving slider reads as weather.
  CLIMATE_MAX_STEP* = 0.002
    ## The largest a single advance may move feed or kill, in slider units, at
    ## CLIMATE_SPEED_MAX and a 1/60 s frame. A ceiling the path is built to
    ## respect; tests/test_climate_core.nim sweeps the loop and fails on a step
    ## above it.
  CLIMATE_MAX_STEPS*: array[ClimateAxis, float] = [
    caFeed: CLIMATE_MAX_STEP,
    caKill: CLIMATE_MAX_STEP,
  ]
    ## Feed and kill share a scale, so they share a number; an axis on another
    ## scale states its own ceiling.


type ForceAxis* = enum
  fxStrength
  fxRadius
  fxFriction

const FORCE_WEATHER_PARAM_IDS*: array[ForceAxis, string] = [
  fxStrength: "forceStrength",
  fxRadius: "interactionRadius",
  fxFriction: "friction",
]
  ## Named here and nowhere else, on the same terms as CLIMATE_PARAM_IDS.

func forceWeatherTour(): array[FORCE_WEATHER_WAYPOINTS.len,
                               array[ForceAxis, float]] =
  ## config_ranges holds the numbers and asserts them in range; this projects them.
  for index, waypoint in FORCE_WEATHER_WAYPOINTS:
    result[index] = [fxStrength: waypoint.strength,
                     fxRadius: waypoint.radius,
                     fxFriction: waypoint.friction]

const
  FORCE_WEATHER_TOUR* = forceWeatherTour()
  FORCE_WEATHER_DEFAULT_SPEED* = 0.5
    ## Picked by ear: one tour every two minutes, twice the climate's rate.
    ## https://github.com/synapseradio/particle-garden/blob/main/docs/research/slider-interactions.md#7-calibration-inventory
  FORCE_WEATHER_MAX_STEPS*: array[ForceAxis, float] = [
    fxStrength: 0.01,
    fxRadius: 0.30,
    fxFriction: 0.001,
  ]
    ## Per axis because the axes span three scales: a ceiling loose enough for
    ## the radius (0 to 150) would let friction (0 to 0.5) jump its range in a
    ## frame. Each is near a fiftieth of its range; tests/test_climate_core.nim
    ## sweeps the loop against them.
