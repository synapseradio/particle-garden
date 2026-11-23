# Pure functions moving a Camera by a gesture measured in screen pixels, and the
# session that says whether a middle-button drag is under way. A scroll moves
# the VIEW the way it points; a drag moves the WORLD with the pointer. Each has
# its own function rather than a sign chosen at a call site.

import ../core/camera_core
import mouse_handler

func pixelPanDelta*(pixelDelta: float;
    worldSpan, viewSpanPx, zoom: float32): float32 =
  ## The world distance a gesture covers along one axis when it travels
  ## `pixelDelta` screen pixels. Dividing by zoom makes a gesture cover the same
  ## SCREEN distance at every camera. The view span is in the units the canvas
  ## reports its width in, the scale pointer coordinates use.
  ##
  ## Zero when the view has no pixels, which a canvas reports between a resize
  ## and the next layout: dividing by it yields an infinite offset that folds to
  ## NaN in the camera centre, and every later comparison against NaN is false,
  ## so the view stays lost until reload. Zoom needs no such guard, since
  ## config_ranges.CAMERA_ZOOM_MIN floors it at 1.0.
  if viewSpanPx <= 0.0'f32: 0.0'f32
  else: pixelDelta.float32 * worldSpan / (viewSpanPx * zoom)

func viewPanned*(camera: Camera; pixelDx, pixelDy: float;
    worldWidth, worldHeight, viewWidthPx, viewHeightPx: float32): Camera =
  ## The camera after the VIEW travels a screen-pixel offset.
  camera.panned(
    pixelPanDelta(pixelDx, worldWidth, viewWidthPx, camera.zoom),
    pixelPanDelta(pixelDy, worldHeight, viewHeightPx, camera.zoom),
    worldWidth, worldHeight)

func grabPanned*(camera: Camera; pixelDx, pixelDy: float;
    worldWidth, worldHeight, viewWidthPx, viewHeightPx: float32): Camera =
  ## The camera after the WORLD is dragged a screen-pixel offset: the exact
  ## inverse of viewPanned, which it delegates to.
  viewPanned(camera, -pixelDx, -pixelDy,
    worldWidth, worldHeight, viewWidthPx, viewHeightPx)

type
  PanSession* = object
    ## Whether a drag is under way, and where the pointer was last seen. Mousemove
    ## fires with no button down, so the session decides that a move pans.
    active*: bool
    lastX*: float
    lastY*: float

func initPanSession*(): PanSession =
  PanSession(active: false, lastX: 0.0, lastY: 0.0)

func panPressed*(session: PanSession; button: MouseButton;
    x, y: float): PanSession =
  ## Only the middle button pans: left and right drags are physics input.
  if button == mbMiddle: PanSession(active: true, lastX: x, lastY: y)
  else: session

func panReleased*(session: PanSession; button: MouseButton): PanSession =
  ## Only the button that started the drag ends it.
  if button == mbMiddle: initPanSession()
  else: session

func panMoved*(session: PanSession; x, y: float):
    tuple[session: PanSession, dx, dy: float] =
  ## The session advanced to a new pointer position, and how far the pointer
  ## travelled to reach it. The delta is measured against the PREVIOUS move:
  ## measuring from the press would re-apply the whole drag on every event. A
  ## move with no drag under way reports no travel.
  if not session.active:
    (session: session, dx: 0.0, dy: 0.0)
  else:
    (session: PanSession(active: true, lastX: x, lastY: y),
     dx: x - session.lastX,
     dy: y - session.lastY)
