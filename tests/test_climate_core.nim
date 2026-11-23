# A parameterised tour walked by the frame loop, writing every toured parameter through the ordinary parameter path; the reaction-diffusion climate is one waypoint table on it.
# Both guarantees are structural: the path cannot leave the box its ranges bound, and it cannot jump.
# Two tables run through the shared templates: the reaction-diffusion regimes, and a probe table of different arity and scale that keeps the tour from being specialised to feed and kill.

import std/unittest
import ../src/world/climate_core
import ../src/world/config_ranges
import ../src/control/param_descriptor

const CLIMATE_CORE_TESTS_LOADED* = true

const
  SWEEP_STEPS = 2000
  FRAME_SECONDS = 1.0 / 60.0
  HANDOVER_NUDGE = 1e-7
  EASING_NUDGE = 1e-4
  HANDOVER_TOLERANCE = 1e-5
    ## Positional slack across a handover: smoothstep's zero end-derivative
    ## makes the real gap second-order in HANDOVER_NUDGE, around 1e-11 at the
    ## widest segment, so this leaves orders of room while still failing a
    ## genuine break.

const RD_CLIMATE_BOX: array[ClimateAxis, tuple[lo, hi: float]] = [
  caFeed: (lo: RD_FEED_MIN, hi: RD_FEED_MAX),
  caKill: (lo: RD_KILL_MIN, hi: RD_KILL_MAX),
]

type ProbeAxis = enum
  pxNarrow
  pxUnit
  pxWide

const PROBE_TOUR: array[4, array[ProbeAxis, float]] = [
  [pxNarrow: -2.0, pxUnit: 0.00, pxWide: 10.0],
  [pxNarrow: -1.0, pxUnit: 0.50, pxWide: 40.0],
  [pxNarrow:  0.0, pxUnit: 0.25, pxWide: 25.0],
  [pxNarrow: -1.5, pxUnit: 0.75, pxWide: 55.0],
]
  ## Shares no constant, arity or scale with the climate: four waypoints, one
  ## axis entirely negative, one spanning a factor of fifty, so a tour that
  ## assumes feed and kill fails here.

const PROBE_BOX: array[ProbeAxis, tuple[lo, hi: float]] = [
  pxNarrow: (lo: -2.0, hi: 0.0),
  pxUnit: (lo: 0.0, hi: 1.0),
  pxWide: (lo: 10.0, hi: 60.0),
]

const PROBE_MAX_STEPS: array[ProbeAxis, float] = [
  pxNarrow: 0.01,
  pxUnit: 0.005,
  pxWide: 0.2,
]
  ## Smoothstep peaks at 1.5x the average slope, so the fastest frame moves 1.5
  ## * segment * waypoints * speed / 3600 (about 0.15 for pxWide's 45 units).
  ## Stated per axis because pxWide spans fifty times what pxUnit spans.

const FORCE_WEATHER_BOX: array[ForceAxis, tuple[lo, hi: float]] = [
  fxStrength: (lo: FORCE_STRENGTH_MIN, hi: FORCE_STRENGTH_MAX),
  fxRadius: (lo: INTERACTION_RADIUS_MIN.float, hi: INTERACTION_RADIUS_MAX.float),
  fxFriction: (lo: FRICTION_MIN, hi: FRICTION_MAX),
]

template checkSamePoint(lhs, rhs, tolerance: untyped) =
  for axis in lhs.low .. lhs.high:
    check abs(lhs[axis] - rhs[axis]) <= tolerance

template checkStaysInsideBox(waypoints, box: untyped) =
  ## In range by convexity: every point is a convex combination of two
  ## waypoints, and a set of ranges is an axis-aligned box.
  for step in 0 .. SWEEP_STEPS:
    let point = tourAt(waypoints, step.float / SWEEP_STEPS.float)
    for axis in point.low .. point.high:
      check point[axis] >= box[axis].lo
      check point[axis] <= box[axis].hi

template checkNoStepExceeds(waypoints, maxSteps, speed: untyped) =
  ## The ceiling arrives per axis: one number over axes of different scales is
  ## cleared by the narrow ones whatever they do.
  for step in 0 ..< SWEEP_STEPS:
    let phase = step.float / SWEEP_STEPS.float
    let here = tourAt(waypoints, phase)
    let next = tourAt(waypoints, tourAdvance(phase, speed, FRAME_SECONDS))
    for axis in here.low .. here.high:
      check abs(next[axis] - here[axis]) <= maxSteps[axis]

template checkNoJumpAtHandover(waypoints: untyped) =
  for waypoint in 0 ..< waypoints.len:
    let boundary = waypoint.float / waypoints.len.float
    let before = tourAt(waypoints, boundary - HANDOVER_NUDGE)
    let after = tourAt(waypoints, boundary + HANDOVER_NUDGE)
    checkSamePoint(before, after, HANDOVER_TOLERANCE)

template checkEasesAtHandover(waypoints: untyped) =
  ## Smoothstep's derivative is zero at both ends of a segment; plain linear
  ## interpolation would be positionally continuous but corner visibly.
  for waypoint in 0 ..< waypoints.len:
    let boundary = waypoint.float / waypoints.len.float
    let midpoint = (waypoint.float + 0.5) / waypoints.len.float
    let atWaypoint = tourAt(waypoints, boundary + EASING_NUDGE)
    let justAfter = tourAt(waypoints, boundary + 2.0 * EASING_NUDGE)
    let atMid = tourAt(waypoints, midpoint)
    let justAfterMid = tourAt(waypoints, midpoint + EASING_NUDGE)
    var waypointSpeed = 0.0
    var midSpeed = 0.0
    for axis in atMid.low .. atMid.high:
      waypointSpeed += abs(justAfter[axis] - atWaypoint[axis])
      midSpeed += abs(justAfterMid[axis] - atMid[axis])
    check waypointSpeed < midSpeed

template checkLandsOnEveryWaypoint(waypoints: untyped) =
  for waypoint in 0 ..< waypoints.len:
    let point = tourAt(waypoints, waypoint.float / waypoints.len.float)
    checkSamePoint(point, waypoints[waypoint], 1e-12)


suite "One Tour Serves Any Table":
  test "the tour carries its guarantees onto a table of another arity":
    checkStaysInsideBox(PROBE_TOUR, PROBE_BOX)
    checkNoStepExceeds(PROBE_TOUR, PROBE_MAX_STEPS, CLIMATE_SPEED_MAX)
    checkNoJumpAtHandover(PROBE_TOUR)
    checkEasesAtHandover(PROBE_TOUR)

  test "the tour lands on every waypoint of any table it walks":
    checkLandsOnEveryWaypoint(PROBE_TOUR)
    checkLandsOnEveryWaypoint(RD_CLIMATE_TOUR)
    checkLandsOnEveryWaypoint(FORCE_WEATHER_TOUR)


suite "Climate Drift Stays Inside The Rectangle":
  test "climate drift stays inside the feed/kill rectangle for every phase":
    # The frame loop writes drift straight through setParam, so a clamp must not
    # do quiet work: a clamp masks a path that leaves the box.
    checkStaysInsideBox(RD_CLIMATE_TOUR, RD_CLIMATE_BOX)

  test "phase outside [0,1) names the same point as its wrapped equivalent":
    # The frame loop never resets a counter, so phase must behave as an angle
    # for a session left running overnight.
    for step in 0 .. 200:
      let phase = step.float / 200.0
      for turns in [-3.0, -1.0, 2.0, 17.0]:
        let shifted = tourAt(RD_CLIMATE_TOUR, phase + turns)
        let direct = tourAt(RD_CLIMATE_TOUR, phase)
        checkSamePoint(shifted, direct, 1e-12)

  test "wrapPhase always lands in [0,1)":
    for raw in [-1000.0, -1.5, -1e-18, 0.0, 0.5, 1.0, 1.0 - 1e-18, 7.25, 1e6]:
      let wrapped = wrapPhase(raw)
      check wrapped >= 0.0
      check wrapped < 1.0


suite "Climate Drift Is Continuous":
  test "climate drift is continuous — no step exceeds the configured maximum delta":
    checkNoStepExceeds(RD_CLIMATE_TOUR, CLIMATE_MAX_STEPS, CLIMATE_SPEED_MAX)

  test "the path has no positional jump at a waypoint handover":
    checkNoJumpAtHandover(RD_CLIMATE_TOUR)

  test "the path eases rather than corners at each waypoint":
    checkEasesAtHandover(RD_CLIMATE_TOUR)


suite "Climate Drift Tours The Named Regimes":
  test "the climate table carries one waypoint per named regime":
    # Most of the feed/kill rectangle produces nothing worth looking at, which
    # is why the named regimes exist, so a drift that wandered the box would
    # spend most of its time in dead parameter space; the table is a projection
    # of RD_REGIMES, not a second copy of those coordinates.
    check CLIMATE_WAYPOINTS == RD_REGIMES.len
    for waypoint in 0 ..< CLIMATE_WAYPOINTS:
      check abs(RD_CLIMATE_TOUR[waypoint][caFeed] -
        RD_REGIMES[waypoint].feed) < 1e-12
      check abs(RD_CLIMATE_TOUR[waypoint][caKill] -
        RD_REGIMES[waypoint].kill) < 1e-12

  test "the tour reads the drifting regimes' rows at the given scale":
    ## Coral's coordinates move under Pattern Scale (RD_REGIME_SCALE_ROWS); a
    ## tour built at that scale must follow, or the weather visits a point that
    ## no longer settles as Coral.
    for scale in RD_PATTERN_SCALE_STEPS:
      let scaled = rdClimateTour(scale)
      for waypoint, regime in RD_REGIMES:
        let row = regimeRow(regime.id, scale)
        checkpoint("regime " & regime.id & " at scale " & $scale)
        check abs(scaled[waypoint][caFeed] - row.feed) < 1e-12
        check abs(scaled[waypoint][caKill] - row.kill) < 1e-12

  test "one tour at a given speed takes the time that speed names":
    # `speed` is tours per minute: a lap takes sixty seconds at speed 1, thirty
    # at speed 2, independent of frame rate, so the step takes elapsed seconds.
    for speed in [CLIMATE_SPEED_MIN, CLIMATE_DEFAULT_SPEED, CLIMATE_SPEED_MAX]:
      let expectedSeconds = 60.0 / speed
      for frameSeconds in [1.0 / 30.0, 1.0 / 144.0]:
        let frames = int(expectedSeconds / frameSeconds)
        var accumulated = 0.0
        for _ in 0 ..< frames:
          accumulated += tourPhaseStep(speed, frameSeconds)
        check abs(accumulated - 1.0) < 1e-3

  test "the drift default is slower than the ceiling and inside the range":
    check CLIMATE_DEFAULT_SPEED >= CLIMATE_SPEED_MIN
    check CLIMATE_DEFAULT_SPEED <= CLIMATE_SPEED_MAX
    check CLIMATE_DEFAULT_SPEED < CLIMATE_SPEED_MAX

  test "a stopped clock leaves the climate exactly where it was":
    # dt of zero happens on a paused or throttled tab and must not nudge.
    for step in 0 .. 20:
      let phase = step.float / 20.0
      check tourAdvance(phase, CLIMATE_SPEED_MAX, 0.0) == wrapPhase(phase)

suite "The Climate Owns Its Output Surface":
  # The weather moves parameters from the frame loop and every consumer has to
  # know which; per-consumer lists let a third axis move the simulation while
  # the panel silently stops reporting part of it. CLIMATE_PARAM_IDS is the one
  # list.

  test "every parameter the climate writes has a descriptor":
    # An id naming no descriptor cannot be clamped, read back through getParam
    # or shown on a slider.
    var known: seq[string]
    for descriptor in buildParamDescriptors():
      known.add(descriptor.id)
    for axis in ClimateAxis:
      check CLIMATE_PARAM_IDS[axis] in known

  test "the descriptor sweep can fail":
    # The sweep above is a membership test over a list built at runtime; a list
    # that came back holding everything would pass it for the wrong reason.
    var known: seq[string]
    for descriptor in buildParamDescriptors():
      known.add(descriptor.id)
    check known.len > 0
    check "noSuchParameter" notin known

suite "The Force Weather Rides The Same Tour":
  # The force weather supplies a waypoint table and inherits every guarantee
  # from the one advance implementation, so these call the same templates the
  # climate calls.

  test "the force weather stays inside the box its ranges bound":
    # Convexity matters more here: the frame loop writes these straight through
    # with no clamp, and three of the four force parameters reach the physics on
    # the next frame.
    checkStaysInsideBox(FORCE_WEATHER_TOUR, FORCE_WEATHER_BOX)

  test "no force axis steps further than its own ceiling at the top speed":
    checkNoStepExceeds(FORCE_WEATHER_TOUR, FORCE_WEATHER_MAX_STEPS,
      FORCE_WEATHER_SPEED_MAX)

  test "the force path has no positional jump at a waypoint handover":
    checkNoJumpAtHandover(FORCE_WEATHER_TOUR)

  test "the force path eases rather than corners at each waypoint":
    checkEasesAtHandover(FORCE_WEATHER_TOUR)

  test "every parameter the force weather writes has a descriptor":
    var known: seq[string]
    for descriptor in buildParamDescriptors():
      known.add(descriptor.id)
    for axis in ForceAxis:
      check FORCE_WEATHER_PARAM_IDS[axis] in known

  test "the force weather writes the coordinates its tour travels in":
    check FORCE_WEATHER_PARAM_IDS.len == FORCE_WEATHER_TOUR[0].len
    for axis in ForceAxis:
      check FORCE_WEATHER_PARAM_IDS[axis].len > 0

  test "the two weathers tour different arities on one implementation":
    check FORCE_WEATHER_TOUR[0].len != RD_CLIMATE_TOUR[0].len

  test "the force default speed is inside the range and under the ceiling":
    check FORCE_WEATHER_DEFAULT_SPEED >= FORCE_WEATHER_SPEED_MIN
    check FORCE_WEATHER_DEFAULT_SPEED <= FORCE_WEATHER_SPEED_MAX
    check FORCE_WEATHER_DEFAULT_SPEED < FORCE_WEATHER_SPEED_MAX


suite "The Climate Owns Its Output Surface Continued":
  test "the climate writes the coordinates its tour travels in":
    # CLIMATE_PARAM_IDS and the tour table are two statements about the same
    # axes; the array types tie their arity at compile time.
    check CLIMATE_PARAM_IDS.len == RD_CLIMATE_TOUR[0].len
    for axis in ClimateAxis:
      check CLIMATE_PARAM_IDS[axis].len > 0
