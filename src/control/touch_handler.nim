# Touch maps to mouse-like behavior: the first touch is the left mouse button.

import ../world/input_state

type
  TouchPoint* = object
    ## Single touch point data.
    clientX*: float
    clientY*: float

  TouchEventData* = object
    ## Extracted data from a DOM TouchEvent.
    touches*: seq[TouchPoint]

func handleTouchStart*(state: InputState; event: TouchEventData): InputState =
  if event.touches.len > 0:
    let touch = event.touches[0]
    result = state
      .withMousePosition(touch.clientX, touch.clientY)
      .withMouseDown(true)
  else:
    result = state

func handleTouchEnd*(state: InputState; event: TouchEventData): InputState =
  if event.touches.len == 0:
    result = state.withMouseDown(false)
  else:
    result = state

func handleTouchMove*(state: InputState; event: TouchEventData): InputState =
  if event.touches.len > 0:
    let touch = event.touches[0]
    result = state.withMousePosition(touch.clientX, touch.clientY)
  else:
    result = state

func handleTouchCancel*(state: InputState): InputState =
  state.withAllButtonsUp()

func handleTwoFingerTap*(state: InputState; event: TouchEventData): InputState =
  ## Two fingers down fire a blast at their midpoint, as a double-click does.
  ## The midpoint rather than either finger, because the browser reports
  ## touches in an undefined order. Also clears mouseDown: the first finger
  ## already registered as a press.
  if event.touches.len < 2:
    return state
  let midpointX = (event.touches[0].clientX + event.touches[1].clientX) * 0.5
  let midpointY = (event.touches[0].clientY + event.touches[1].clientY) * 0.5
  state.withBlast(midpointX, midpointY, 1.0).withMouseDown(false)

when defined(js):
  from std/dom import TouchEvent, TouchList

  proc extractTouchData*(event: TouchEvent): TouchEventData =
    result = TouchEventData(touches: @[])

    let touches = event.touches
    for idx in 0 ..< touches.len:
      let touch = touches[idx]
      result.touches.add(TouchPoint(
        clientX: touch.clientX.float,
        clientY: touch.clientY.float
      ))
