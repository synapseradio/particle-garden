# src/world/camera_drift.nim: the pan flow, the zoom breath and the touch clock behind a camera that moves itself.
# Measurements read the camera the advance returns, never the formula that produced it. The last suite reads source: the touch stamp is a discipline no type carries, and only call sites say which path each writer took.

import std/[unittest, math, os, strutils]
import ../src/world/camera_drift
import ../src/core/camera_core
import ../src/world/config_ranges

const CAMERA_DRIFT_TESTS_LOADED* = true

const
  WORLD_W = 1920.0'f32
  WORLD_H = 1080.0'f32
  FRAME_60 = 1.0 / 60.0
  ZOOM_EPSILON = 1e-5

func cameraAt(zoom: float): Camera =
  result = initCamera(WORLD_W, WORLD_H)
  result.zoom = zoom.float32

func viewWidthsBetween(before, after: Camera): float =
  ## Through nearestImageDelta, so a step across the seam measures as the short
  ## way round, not a world-sized jump.
  let dx = nearestImageDelta(after.centerX, before.centerX, WORLD_W).float
  let dy = nearestImageDelta(after.centerY, before.centerY, WORLD_H).float
  let viewW = WORLD_W.float / before.zoom.float
  let viewH = WORLD_H.float / before.zoom.float
  sqrt((dx / viewW) * (dx / viewW) + (dy / viewH) * (dy / viewH))

func runningDrift(): DriftState =
  initDriftState()

func smallestClosureError(slope: float; maxDenominator: int): float =
  ## After the centre wraps q times across the world in x it has moved q * slope
  ## view heights in y, and the path closes where that lands on an integer.
  ## Velocity is in view widths and heights, so the slope alone decides closure,
  ## independent of world dimensions and zoom.
  result = 1.0
  for denominator in 1 .. maxDenominator:
    let offset = slope * denominator.float
    let distance = abs(offset - round(offset))
    if distance < result:
      result = distance


suite "The Named Speed Is The Speed Delivered":
  test "sixty seconds at a named speed travels that speed in view widths":
    # Sixty seconds at speed s delivers s view widths at any frame rate.
    for speed in [CAMERA_DRIFT_SPEED_MIN, CAMERA_DRIFT_DEFAULT_SPEED,
        CAMERA_DRIFT_SPEED_MAX]:
      for frameSeconds in [1.0 / 30.0, 1.0 / 144.0]:
        let frames = int(60.0 / frameSeconds)
        var travelled = 0.0
        for _ in 0 ..< frames:
          travelled += driftPanStep(speed, frameSeconds)
        check abs(travelled - speed) < 1e-9

  test "the camera itself moves the distance the speed names":
    let speed = CAMERA_DRIFT_SPEED_MAX
    var state = runningDrift()
    var camera = cameraAt(1.0)
    var travelled = 0.0
    for _ in 0 ..< 600:
      let previous = camera
      let next = driftAdvance(state, camera, speed, FRAME_60, false,
        WORLD_W, WORLD_H)
      state = next.state
      camera = next.camera
      travelled += viewWidthsBetween(previous, camera)
    check abs(travelled - speed * 600.0 * FRAME_60 / 60.0) < 1e-3

  test "two frame rates agree on the zoom after the same elapsed seconds":
    # The breath advances on distance travelled, linear in elapsed time, so the
    # zoom sixty seconds in cannot depend on the frame count.
    let speed = CAMERA_DRIFT_SPEED_MAX
    var zooms: seq[float] = @[]
    for frameSeconds in [1.0 / 30.0, 1.0 / 144.0]:
      var state = runningDrift()
      var camera = cameraAt(2.0)
      for _ in 0 ..< int(60.0 / frameSeconds):
        let next = driftAdvance(state, camera, speed, frameSeconds, false,
          WORLD_W, WORLD_H)
        state = next.state
        camera = next.camera
      zooms.add camera.zoom.float
    check abs(zooms[0] - zooms[1]) < ZOOM_EPSILON


suite "A Stopped Clock Leaves The Camera Exactly Where It Was":
  test "a zero-second advance changes no component of the camera":
    # A throttled or backgrounded tab delivers exactly this; a drift that nudged
    # the view on a frame consuming no time would accumulate motion from
    # nothing.
    for zoom in [CAMERA_ZOOM_MIN, 2.0, 4.0, CAMERA_ZOOM_MAX]:
      let camera = cameraAt(zoom)
      let next = driftAdvance(initDriftState(), camera,
        CAMERA_DRIFT_SPEED_MAX, 0.0, false, WORLD_W, WORLD_H)
      check next.camera.centerX == camera.centerX
      check next.camera.centerY == camera.centerY
      check next.camera.zoom == camera.zoom


suite "The Drift Path Does Not Close":
  test "the shipped heading admits no closure inside the tested bound":
    # The golden ratio conjugate's closure error over denominators up to N stays
    # near 1/(sqrt(5) * N), about 4.5e-4 at this bound; the threshold sits well
    # below that and above zero, so a heading edited to a ratio of small
    # integers goes red.
    const MaxDenominator = 1000
    const ClosureFloor = 1e-4
    let smallest = smallestClosureError(CAMERA_DRIFT_HEADING_SLOPE,
      MaxDenominator)
    checkpoint("smallest closure error over denominators up to " &
      $MaxDenominator & ": " & $smallest)
    check smallest > ClosureFloor

  test "a rational heading closes inside the same bound":
    for rational in [3.0 / 5.0, 1.0 / 2.0, 7.0 / 11.0]:
      check smallestClosureError(rational, 1000) < 1e-12

  test "the centre stays inside one world span across a seam crossing":
    var state = runningDrift()
    var camera = cameraAt(1.0)
    for _ in 0 ..< 20000:
      let next = driftAdvance(state, camera, CAMERA_DRIFT_SPEED_MAX,
        FRAME_60, false, WORLD_W, WORLD_H)
      state = next.state
      camera = next.camera
      check camera.centerX >= 0.0'f32 and camera.centerX < WORLD_W
      check camera.centerY >= 0.0'f32 and camera.centerY < WORLD_H


suite "The Zoom Breath Is Anchored On The Live Zoom":
  test "the band contains its anchor and lies inside the zoom range":
    for step in 0 .. 64:
      let anchor = CAMERA_ZOOM_MIN +
        (CAMERA_ZOOM_MAX - CAMERA_ZOOM_MIN) * step.float / 64.0
      let low = driftBandLow(anchor)
      let high = driftBandHigh(low)
      check low <= anchor
      check anchor <= high
      check low >= CAMERA_ZOOM_MIN
      check high <= CAMERA_ZOOM_MAX

  test "the breath at the phase recovered from an anchor returns that anchor":
    for step in 0 .. 64:
      let anchor = CAMERA_ZOOM_MIN +
        (CAMERA_ZOOM_MAX - CAMERA_ZOOM_MIN) * step.float / 64.0
      let low = driftBandLow(anchor)
      let recovered = driftZoomAt(low, driftBreathPhase(low, anchor))
      check abs(recovered - anchor) < 1e-9

  test "the breath has zero rate at both ends of its band":
    const Delta = 1e-6
    for low in [CAMERA_ZOOM_MIN, 2.0, CAMERA_ZOOM_MAX /
        CAMERA_DRIFT_ZOOM_FACTOR]:
      for turningPoint in [0.0, 0.5]:
        let rate = (driftZoomAt(low, turningPoint + Delta) -
          driftZoomAt(low, turningPoint - Delta)) / (2.0 * Delta)
        check abs(rate) < 1e-5


suite "A Single Advance Moves The View By A Bounded Amount":
  test "no advance at the speed ceiling exceeds either declared ceiling":
    # Both ceilings are constraints the path is held to, never limiters applied
    # to it.
    var worstPan = 0.0
    var worstZoom = 0.0
    for step in 0 .. 32:
      let anchor = CAMERA_ZOOM_MIN +
        (CAMERA_ZOOM_MAX - CAMERA_ZOOM_MIN) * step.float / 32.0
      var state = runningDrift()
      var camera = cameraAt(anchor)
      let frames = int(60.0 / (CAMERA_DRIFT_SPEED_MAX *
        CAMERA_DRIFT_BREATHS_PER_WIDTH) * 60.0) + 60
      for _ in 0 ..< frames:
        let previous = camera
        let next = driftAdvance(state, camera, CAMERA_DRIFT_SPEED_MAX,
          FRAME_60, false, WORLD_W, WORLD_H)
        state = next.state
        camera = next.camera
        worstPan = max(worstPan, viewWidthsBetween(previous, camera))
        worstZoom = max(worstZoom,
          abs(camera.zoom.float - previous.zoom.float))
    checkpoint("worst pan step " & $worstPan & " view widths against " &
      $CAMERA_DRIFT_MAX_PAN_STEP)
    checkpoint("worst zoom step " & $worstZoom & " against " &
      $CAMERA_DRIFT_MAX_ZOOM_STEP)
    check worstPan <= CAMERA_DRIFT_MAX_PAN_STEP
    check worstZoom <= CAMERA_DRIFT_MAX_ZOOM_STEP


suite "A Camera-Moving Input Yields The Drift":
  test "no advance lands until the quiet interval has elapsed":
    var state = driftAdvance(initDriftState(), cameraAt(2.0),
      CAMERA_DRIFT_SPEED_MAX, FRAME_60, true, WORLD_W, WORLD_H).state
    var camera = cameraAt(2.0)
    var elapsed = 0.0
    while elapsed < CAMERA_DRIFT_RESUME_SECONDS - FRAME_60:
      let next = driftAdvance(state, camera, CAMERA_DRIFT_SPEED_MAX,
        FRAME_60, false, WORLD_W, WORLD_H)
      state = next.state
      elapsed += FRAME_60
      check next.camera == camera
      camera = next.camera

  test "a pause inside a gesture is not interrupted":
    var state = initDriftState()
    var camera = cameraAt(2.0)
    var elapsed = 0.0
    state = driftAdvance(state, camera, CAMERA_DRIFT_SPEED_MAX, FRAME_60,
      true, WORLD_W, WORLD_H).state
    while elapsed < 4.0:
      let next = driftAdvance(state, camera, CAMERA_DRIFT_SPEED_MAX,
        FRAME_60, false, WORLD_W, WORLD_H)
      state = next.state
      check next.camera == camera
      elapsed += FRAME_60

  test "resuming continues from the camera the user left":
    var state = driftAdvance(initDriftState(), cameraAt(3.0),
      CAMERA_DRIFT_SPEED_MAX, FRAME_60, true, WORLD_W, WORLD_H).state
    var camera = cameraAt(3.0)
    var moved = false
    var elapsed = 0.0
    while not moved and elapsed < CAMERA_DRIFT_RESUME_SECONDS * 2.0:
      let next = driftAdvance(state, camera, CAMERA_DRIFT_SPEED_MAX,
        FRAME_60, false, WORLD_W, WORLD_H)
      state = next.state
      elapsed += FRAME_60
      if next.camera != camera:
        moved = true
        check viewWidthsBetween(camera, next.camera) <=
          CAMERA_DRIFT_MAX_PAN_STEP
        check abs(next.camera.zoom.float - camera.zoom.float) <=
          CAMERA_DRIFT_MAX_ZOOM_STEP
      camera = next.camera
    check moved
    checkpoint("motion resumed after " & $elapsed & " s")
    check elapsed >= CAMERA_DRIFT_RESUME_SECONDS


const
  INPUT_FILE = "src" / "runtime" / "canvas_input.nim"
  API_FILE = "src" / "api" / "api_params.nim"
  STAMPING_WRAPPER = "setCameraFromUser"
  PLAIN_SETTER = "setCamera"

func callSites(source, callee: string): int =
  ## Matched on the open parenthesis, so an exported declaration and a longer
  ## name sharing the prefix are not counted as writes.
  source.count(callee & "(")

suite "Every User-Facing Camera Write Is Stamped":
  test "the source files this suite reads are where it says they are":
    # A wrong working directory would pass the sweeps below vacuously.
    check fileExists(INPUT_FILE)
    check readFile(INPUT_FILE).len > 0
    check fileExists(API_FILE)
    check readFile(API_FILE).len > 0

  test "the input handlers reach the camera only through the wrapper":
    # A handler calling the plain setter moves the view without stamping it, so
    # the drift keeps advancing through the gesture.
    let source = readFile(INPUT_FILE)
    require source.len > 0
    checkpoint("direct " & PLAIN_SETTER & " calls in " & INPUT_FILE & ": " &
      $callSites(source, PLAIN_SETTER))
    check callSites(source, PLAIN_SETTER) == 1
    check callSites(source, STAMPING_WRAPPER) >= 4

  test "the Zoom slider reaches the camera only through the wrapper":
    # A slider write that skips the stamp leaves the handle moving under the
    # drag.
    let source = readFile(API_FILE)
    require source.len > 0
    checkpoint("direct " & PLAIN_SETTER & " calls in " & API_FILE & ": " &
      $callSites(source, PLAIN_SETTER))
    check callSites(source, PLAIN_SETTER) == 0
    check callSites(source, STAMPING_WRAPPER) >= 1

  test "the call counter can find a call and can miss an absent one":
    check callSites("  webgpu_render.setCamera(next)\n", PLAIN_SETTER) == 1
    check callSites("  proc setCamera*(next: Camera) =\n", PLAIN_SETTER) == 0
    # The wrapper's name starts with the plain setter's, so a wrapper call
    # counted as a plain one would fail the input sweep for the wrong reason.
    check callSites("  setCameraFromUser(next)\n", PLAIN_SETTER) == 0

suite "The Drift Speed Range Carries Its Default And Its Notch":
  test "the default is inside the range and below the ceiling":
    check CAMERA_DRIFT_DEFAULT_SPEED >= CAMERA_DRIFT_SPEED_MIN
    check CAMERA_DRIFT_DEFAULT_SPEED < CAMERA_DRIFT_SPEED_MAX

  test "the floor is above zero, because the toggle is what stops the drift":
    check CAMERA_DRIFT_SPEED_MIN > 0.0

  test "the notch is a position the slider can reach":
    check CAMERA_DRIFT_SPEED_NOTCH_SCREEN >= CAMERA_DRIFT_SPEED_MIN
    check CAMERA_DRIFT_SPEED_NOTCH_SCREEN <= CAMERA_DRIFT_SPEED_MAX
