# Mouse, touch, wheel, key and window-resize input on the simulation canvas,
# plus the particle-reinit callbacks app.nim registers. This is the
# physics-input side; everything panel-shaped lives in the Solid UI behind
# window.gardenAPI (web_api.nim).
#
# The canonical input state is live_input.currentInput; event handlers compute
# new state through the pure mouse_handler / touch_handler functions and set it.
#
# JS-only wiring over natively-tested pure modules.

from std/dom import Event, MouseEvent, TouchEvent, KeyboardEvent, Node, Element,
  preventDefault

from std/jsffi import JsObject

from ../bindings/dom_extensions import
  HTMLCanvasElement, WheelEvent, domWindow, addEventListener,
  addNonPassiveEventListener

import ../control/observable
import ../world/input_state
import ../control/mouse_handler
import ../control/touch_handler
import ../control/wheel_handler
import ../control/pan_handler
import ../control/key_handler
import ../core/camera_core
import ../world/config
import ../world/config_ranges
import live_input
from webgpu_compute import igniteBody
import webgpu_render

var cameraTouched = false

proc setCameraFromUser*(next: Camera) =
  ## The camera write every user-facing path takes: a drag, a wheel, a key, the
  ## Zoom slider. It stamps the camera as touched so the drift yields; a writer
  ## that is not the user calls webgpu_render's setter and leaves the stamp
  ## alone.
  cameraTouched = true
  webgpu_render.setCamera(next)

proc takeCameraTouch*(): bool =
  ## Whether a user-facing camera write landed since the last read, clearing
  ## the stamp. One reader only, the frame loop.
  result = cameraTouched
  cameraTouched = false

var panSession = initPanSession()
  ## Whether a middle-button drag is moving the camera. Camera state rather
  ## than physics input, so it lives here instead of in currentInput, and
  ## left-drag interaction is untouched by it.

proc getMouseX*(): float = currentInput.get().mouseX
proc getMouseY*(): float = currentInput.get().mouseY
proc getMouseDown*(): bool = currentInput.get().mouseDown
proc getMouseRightDown*(): bool = currentInput.get().mouseRightDown
proc getBlastX*(): float = currentInput.get().blastX
proc getBlastY*(): float = currentInput.get().blastY
proc getBlastStrength*(): float = currentInput.get().blastStrength

var blastCanvas: HTMLCanvasElement = nil
  ## The canvas setupEvents received, kept here so a blast arriving from
  ## outside an event handler has the pixel dimensions to convert through.
  ## Nil until app.nim calls setupEvents.

proc worldAtViewPixel(pixelX, pixelY, viewWidth, viewHeight: float):
    tuple[x, y: float32] =
  ## The world point under a view pixel, through the live camera.
  screenPixelToWorld(float32(pixelX), float32(pixelY),
    float32(viewWidth), float32(viewHeight),
    webgpu_render.camera(), float32(config.WORLD_W), float32(config.WORLD_H))

proc placeBlastAtViewFraction*(u, v, strength: float) =
  ## A blast at a fraction of the visible view: u right from the left edge, v
  ## up from the bottom. Converted to world space HERE, at capture, exactly as
  ## a double-click is — a blast pins a moment to a world point, so a camera
  ## move during its decay must not drag it with the screen. The same zero-size
  ## guard the pointer paths use, and for the same reason.
  if blastCanvas.isNil:
    return
  let width = float(blastCanvas.width)
  let height = float(blastCanvas.height)
  if width <= 0.0 or height <= 0.0:
    return
  # The pixel row counts DOWN from the top while v counts up from the bottom.
  let world = worldAtViewPixel(u * width, (1.0 - v) * height, width, height)
  currentInput.set(currentInput.get().withBlast(
    float(world.x), float(world.y), strength))

const BLAST_DECAY_FACTOR = 0.85
proc updateInputState*() =
  let current = currentInput.get()
  if current.hasActiveBlast():
    currentInput.set(current.withBlastDecay(BLAST_DECAY_FACTOR))

# The callbacks below point at initParticles and resizeParticles, which live in
# app.nim above every layer, so app.nim registers them at startup.

# Set via setInitParticlesCallback - called when particle/species count
# changes require a re-initialization (web_api routes its resetParticles
# and count commits through this).
var onInitParticles*: proc() = nil

# Set via setResizeParticlesCallback - called when the particle COUNT changes
# and the living population must survive it. Distinct from onInitParticles
# because the two answer different questions: this one grows or thins a world,
# that one replaces it.
var onResizeParticles*: proc() = nil

proc setInitParticlesCallback*(callback: proc()) =
  onInitParticles = callback

proc setResizeParticlesCallback*(callback: proc()) =
  onResizeParticles = callback

proc setupEvents*(canvas: JsObject) =
  let canvasEl = cast[HTMLCanvasElement](canvas)
  blastCanvas = canvasEl

  proc pointerWorld(pixelX, pixelY: float): tuple[x, y: float32] =
    ## The world point under a pointer pixel, through the live camera.
    worldAtViewPixel(pixelX, pixelY,
      float(canvasEl.width), float(canvasEl.height))

  domWindow.addEventListener("resize", proc() =
    webgpu_render.resize()
  )

  canvasEl.addEventListener("mousedown", proc(event: MouseEvent) =
    let eventData = extractMouseData(event)
    if eventData.button == mbMiddle:
      # Autoscroll otherwise drops a scroll puck on the canvas and eats the
      # drag; the middle button pans the camera here instead.
      preventDefault(event)
    panSession = panPressed(panSession, eventData.button,
      eventData.clientX, eventData.clientY)
    let outcome = handlePrimaryPress(currentInput.get(), eventData)
    currentInput.set(outcome.state)
    if outcome.ignites:
      # The press converts to world space HERE, at capture, as the blast
      # gestures do: a body is pinned to a world point, so a camera move
      # afterwards must not drag it with the screen. The same zero-size guard
      # the wheel and dblclick handlers use — a canvas mid-resize has no pixels
      # to divide by.
      if float(canvasEl.width) <= 0.0 or float(canvasEl.height) <= 0.0:
        return
      let world = pointerWorld(outcome.atX, outcome.atY)
      # A full table refuses, and a refusal is nothing the gesture can do
      # anything about.
      discard igniteBody(float(world.x), float(world.y))
  )

  canvasEl.addEventListener("mouseup", proc(event: MouseEvent) =
    let eventData = extractMouseData(event)
    panSession = panReleased(panSession, eventData.button)
    currentInput.set(handleMouseUp(currentInput.get(), eventData))
  )

  canvasEl.addEventListener("mouseleave", proc(event: MouseEvent) =
    # A pointer that leaves mid-drag returns from anywhere, and resuming from
    # a stale position would jump the view by however far it travelled unseen.
    panSession = initPanSession()
    currentInput.set(handleMouseLeave(currentInput.get()))
  )

  canvasEl.addEventListener("contextmenu", proc(event: Event) =
    preventDefault(event)
  )

  # Double-click triggers blast effect (powerful repellent). The click
  # converts to world space HERE, at capture: a blast pins a moment to a world
  # point, so a camera move during its decay must not drag it with the screen.
  # The same zero-size guard the wheel handler uses, and for the same reason:
  # a canvas mid-resize has no pixels to divide by.
  canvasEl.addEventListener("dblclick", proc(event: MouseEvent) =
    if float(canvasEl.width) <= 0.0 or float(canvasEl.height) <= 0.0:
      return
    var eventData = extractMouseData(event)
    let world = pointerWorld(eventData.clientX, eventData.clientY)
    eventData.clientX = float(world.x)
    eventData.clientY = float(world.y)
    currentInput.set(handleDoubleClick(currentInput.get(), eventData))
  )

  canvasEl.addEventListener("mousemove", proc(event: MouseEvent) =
    let eventData = extractMouseData(event)
    currentInput.set(handleMouseMove(currentInput.get(), eventData))
    # Mousemove fires whether or not a button is down, so the session decides
    # that a move pans; with none in progress panMoved reports no travel.
    let moved = panMoved(panSession, eventData.clientX, eventData.clientY)
    panSession = moved.session
    if panSession.active:
      setCameraFromUser(grabPanned(webgpu_render.camera(), moved.dx, moved.dy,
        float32(config.WORLD_W), float32(config.WORLD_H),
        float32(canvasEl.width), float32(canvasEl.height)))
  )

  canvasEl.addEventListener("touchstart", proc(event: TouchEvent) =
    preventDefault(event)
    let eventData = extractTouchData(event)
    # Two fingers down is the touch equivalent of the double-click blast; one
    # finger is an ordinary press. The tap's touches convert to world space at
    # capture, exactly as the dblclick above does: the pixel-to-world transform
    # is affine, so the midpoint the handler takes lands on the converted
    # midpoint. The one-finger press stays in canvas pixels — it feeds the live
    # cursor, which app.nim converts per frame through the current camera.
    if eventData.touches.len >= 2:
      if float(canvasEl.width) <= 0.0 or float(canvasEl.height) <= 0.0:
        return
      var worldTap = eventData
      for touch in worldTap.touches.mitems:
        let world = pointerWorld(touch.clientX, touch.clientY)
        touch.clientX = float(world.x)
        touch.clientY = float(world.y)
      currentInput.set(handleTwoFingerTap(currentInput.get(), worldTap))
    else:
      currentInput.set(handleTouchStart(currentInput.get(), eventData))
  )

  # An interrupted touch (an incoming call, a system gesture) fires touchcancel
  # rather than touchend; without this listener the press stays down forever.
  canvasEl.addEventListener("touchcancel", proc(event: TouchEvent) =
    currentInput.set(handleTouchCancel(currentInput.get()))
  )

  canvasEl.addEventListener("touchend", proc(event: TouchEvent) =
    # TouchEvent.touches contains remaining touches after this one ends
    let eventData = extractTouchData(event)
    currentInput.set(handleTouchEnd(currentInput.get(), eventData))
  )

  canvasEl.addEventListener("touchmove", proc(event: TouchEvent) =
    preventDefault(event)
    let eventData = extractTouchData(event)
    currentInput.set(handleTouchMove(currentInput.get(), eventData))
  )

  # Wheel carries both camera gestures: a plain scroll pans, and a scroll with
  # ctrl or cmd held zooms at the cursor, which is the shape a trackpad pinch
  # arrives in. Both preventDefault, and both must: the pan replaces page
  # scroll, which in a desktop window reads as the whole app jumping, and the
  # zoom replaces the browser's page zoom, which would resize the app itself
  # under the gesture. Registered non-passive so those calls are honoured.
  canvasEl.addNonPassiveEventListener("wheel", proc(event: WheelEvent) =
    preventDefault(cast[Event](event))
    let width = float(canvasEl.width)
    let height = float(canvasEl.height)
    if width <= 0.0 or height <= 0.0:
      return
    let wheelData = WheelEventData(
      deltaX: float(event.deltaX),
      deltaY: float(event.deltaY),
      zoomModifier: event.ctrlKey or event.metaKey,
      # Cursor position in clip space: x right-positive, y UP-positive. The y
      # inversion here is what undoes the renderer's own flip, so the anchor
      # handed to the handler is in the same space camera_core.toClip returns.
      clipX: (float(event.offsetX) / width) * 2.0 - 1.0,
      clipY: 1.0 - (float(event.offsetY) / height) * 2.0)
    case wheelGesture(wheelData)
    of wgZoom:
      setCameraFromUser(handleWheel(webgpu_render.camera(), wheelData,
        float32(config.WORLD_W), float32(config.WORLD_H),
        float32(CAMERA_ZOOM_MIN), float32(CAMERA_ZOOM_MAX)))
    of wgPan:
      setCameraFromUser(handleWheelPan(webgpu_render.camera(), wheelData,
        float32(config.WORLD_W), float32(config.WORLD_H),
        float32(width), float32(height)))
  )

  # Keyboard navigation. Listens on the WINDOW rather than the canvas: a canvas
  # only receives key events when focused, and this one is never clicked into
  # deliberately, so canvas-scoped bindings would appear dead until the user
  # happened to click the world first.
  #
  # Listening that wide is why keyContextOf exists: every keystroke in the panel
  # arrives here too, including the ones a text field is entitled to.
  proc keyContextOf(event: KeyboardEvent): KeyContext =
    let target = cast[Event](event).target
    var typing = false
    if not target.isNil:
      typing = $target.nodeName in ["INPUT", "TEXTAREA", "SELECT"] or
        cast[Element](target).isContentEditable
    KeyContext(
      modified: event.ctrlKey or event.metaKey or event.altKey,
      intoTextEntry: typing)

  domWindow.addEventListener("keydown", proc(event: KeyboardEvent) =
    let action = cameraKeyFor($event.key, keyContextOf(event))
    if action == ckNone:
      return
    # Only swallow the event once it is known to be a camera binding, so
    # ordinary typing elsewhere in the panel is untouched.
    preventDefault(cast[Event](event))
    setCameraFromUser(handleCameraKey(webgpu_render.camera(), action,
      float32(config.WORLD_W), float32(config.WORLD_H),
      float32(CAMERA_ZOOM_MIN), float32(CAMERA_ZOOM_MAX)))
  )
