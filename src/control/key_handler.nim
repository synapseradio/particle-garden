# Pure functions turning a keypress into a new Camera.

import ../core/camera_core
import binding_table

export CameraKey

type
  KeyContext* = object
    ## What a keypress carries beyond which key it was.
    modified*: bool
      ## Ctrl, Cmd or Alt held.
    intoTextEntry*: bool
      ## Focus sits somewhere that takes typed characters.

func cameraKeyFor*(key: string; context: KeyContext): CameraKey =
  ## Map a DOM `KeyboardEvent.key` value to a camera action via the binding
  ## table. "+" is shift-"=" on most layouts, so both zoom in; "_" pairs with
  ## "-" the same way.
  ##
  ## A modifier means the browser's chord (Ctrl/Cmd with `-`, `+` or `0` is page
  ## zoom and reset), and text entry means the field gets the character (`-0.5`
  ## in a matrix cell, arrows on a focused slider). Both return ckNone, and the
  ## caller swallows the event only for what this returns.
  if context.modified or context.intoTextEntry:
    return ckNone
  for binding in InputBindings:
    if binding.action != ckNone and key in binding.keys:
      return binding.action
  ckNone
const
  KEY_ZOOM_STEP* = 1.2'f32
    ## Multiplier per zoom keypress. Coarser than a wheel notch because a key is
    ## a discrete act.
  KEY_PAN_FRACTION* = 0.1'f32
    ## Fraction of the VISIBLE span one arrow keypress moves: a fixed world
    ## distance would overshoot at the zoom ceiling and crawl at the floor.

func panStep*(camera: Camera, span: float32): float32 =
  span * KEY_PAN_FRACTION / camera.zoom

func handleCameraKey*(camera: Camera; key: CameraKey;
    worldWidth, worldHeight, minZoom, maxZoom: float32): Camera =
  ## Zoom keys anchor at the view centre, unlike the wheel: a keyboard has no
  ## cursor position to zoom toward.
  case key
  of ckNone: camera
  of ckReset: initCamera(worldWidth, worldHeight)
  of ckPanLeft:
    camera.panned(-panStep(camera, worldWidth), 0.0'f32, worldWidth, worldHeight)
  of ckPanRight:
    camera.panned(panStep(camera, worldWidth), 0.0'f32, worldWidth, worldHeight)
  of ckPanUp:
    camera.panned(0.0'f32, -panStep(camera, worldHeight), worldWidth, worldHeight)
  of ckPanDown:
    camera.panned(0.0'f32, panStep(camera, worldHeight), worldWidth, worldHeight)
  of ckZoomIn:
    camera.zoomedAt(clampZoom(camera.zoom * KEY_ZOOM_STEP, minZoom, maxZoom),
      0.0'f32, 0.0'f32, worldWidth, worldHeight)
  of ckZoomOut:
    camera.zoomedAt(clampZoom(camera.zoom / KEY_ZOOM_STEP, minZoom, maxZoom),
      0.0'f32, 0.0'f32, worldWidth, worldHeight)
