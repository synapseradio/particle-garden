# Pure functions turning a wheel event into a new Camera.
#
# A scroll with ctrl or cmd held zooms: a trackpad pinch arrives as a wheel
# event with ctrlKey set, so honouring the modifier is what makes pinch-to-zoom
# work. A plain scroll pans. Zoom anchors at the cursor through
# camera_core.zoomedAt; this file turns a wheel delta into the zoom to hand it
# and clamps the result.

import std/math
import ../core/camera_core
import pan_handler

type
  WheelEventData* = object
    ## Extracted data from a DOM WheelEvent.
    deltaX*: float
    ## Horizontal scroll amount. Positive scrolls right.
    deltaY*: float
    ## Vertical scroll amount. Positive scrolls down, and zooms OUT when the
    ## modifier is held.
    zoomModifier*: bool
    ## Set from ctrlKey OR metaKey, so a trackpad pinch, a ctrl-scroll and a
    ## cmd-scroll reach the same path.
    clipX*: float
    ## Cursor position in clip space, x in [-1, 1].
    clipY*: float
    ## Cursor position in clip space, y in [-1, 1], y-up, the space
    ## camera_core.toClip returns.

  WheelGesture* = enum
    ## What one wheel event asks for.
    wgPan
    wgZoom

func wheelGesture*(event: WheelEventData): WheelGesture =
  if event.zoomModifier: wgZoom else: wgPan

const
  WHEEL_ZOOM_RATE* = 0.0015
    ## Zoom factor per unit of wheel delta, applied exponentially so a notch
    ## feels the same at the zoom floor as at the ceiling.
  WHEEL_PAN_RATE* = 1.0
    ## Screen pixels panned per unit of wheel delta. One to one: a browser
    ## reports a trackpad swipe and a wheel notch in pixels, so any other rate
    ## would make the picture lead or lag the fingers.

func wheelZoomFactor*(deltaY: float): float =
  ## Exponential in the delta so factors compose: two half-sized scrolls equal
  ## one full scroll.
  exp(-deltaY * WHEEL_ZOOM_RATE)

func handleWheel*(camera: Camera; event: WheelEventData;
    worldWidth, worldHeight, minZoom, maxZoom: float32): Camera =
  ## The camera after one wheel event: zoomed about the cursor, clamped.
  ##
  ## Clamped BEFORE anchoring: zoomedAt moves the centre to hold the anchor at
  ## the zoom it is given, so clamping afterwards would move the centre for a
  ## zoom that never happened.
  let target = camera.zoom * wheelZoomFactor(event.deltaY).float32
  let clamped = clampZoom(target, minZoom, maxZoom)
  camera.zoomedAt(clamped, event.clipX.float32, event.clipY.float32,
    worldWidth, worldHeight)

func handleWheelPan*(camera: Camera; event: WheelEventData;
    worldWidth, worldHeight, viewWidthPx, viewHeightPx: float32): Camera =
  ## The camera after one wheel event pans it, by the screen distance the
  ## scroll asked for.
  viewPanned(camera,
    event.deltaX * WHEEL_PAN_RATE, event.deltaY * WHEEL_PAN_RATE,
    worldWidth, worldHeight, viewWidthPx, viewHeightPx)
