# Mouse input as pure state transitions: no DOM access, no side effects.

import ../world/input_state

type
  MouseButton* = enum
    mbLeft = 0
    mbMiddle = 1
    mbRight = 2

  MouseEventData* = object
    ## Extracted data from a DOM MouseEvent.
    clientX*: float
    clientY*: float
    button*: MouseButton
    shiftHeld*: bool
      ## Shift rather than Ctrl/Cmd or Alt: Ctrl-click is a right-click on
      ## macOS, Cmd and Ctrl already modify the wheel into a zoom, and Alt-drag
      ## is a window-manager gesture on several desktops.

  PressOutcome* = object
    ## What a primary press asks the world for: the input state it leaves, and
    ## the ignition it requests, at the point it was pressed.
    state*: InputState
    ignites*: bool
    atX*, atY*: float

func handleMouseDown*(state: InputState; event: MouseEventData): InputState =
  result = state.withMousePosition(event.clientX, event.clientY)
  case event.button
  of mbLeft:
    result = result.withMouseDown(true)
  of mbRight:
    result = result.withMouseRightDown(true)
  of mbMiddle:
    # The middle button pans the camera (canvas_input, pan_handler).
    discard

func handlePrimaryPress*(state: InputState; event: MouseEventData):
    PressOutcome =
  ## A press on the canvas. With shift held it lights a body at the point and
  ## leaves the cursor alone: a press that also attracted would ignite the body
  ## into a crowd the gesture itself gathered.
  if event.shiftHeld and event.button == mbLeft:
    PressOutcome(state: state, ignites: true,
      atX: event.clientX, atY: event.clientY)
  else:
    PressOutcome(state: handleMouseDown(state, event), ignites: false)

func handleMouseUp*(state: InputState; event: MouseEventData): InputState =
  case event.button
  of mbLeft:
    result = state.withMouseDown(false)
  of mbRight:
    result = state.withMouseRightDown(false)
  of mbMiddle:
    result = state

func handleMouseMove*(state: InputState; event: MouseEventData): InputState =
  state.withMousePosition(event.clientX, event.clientY)

func handleMouseLeave*(state: InputState): InputState =
  state.withAllButtonsUp()

func handleDoubleClick*(state: InputState; event: MouseEventData): InputState =
  ## Also clears mouseDown, so event timing cannot strand it set.
  state.withBlast(event.clientX, event.clientY, 1.0).withMouseDown(false)

const
  BLAST_DECAY_FACTOR* = 0.85

func updateFrame*(state: InputState): InputState =
  if state.hasActiveBlast():
    state.withBlastDecay(BLAST_DECAY_FACTOR)
  else:
    state

when defined(js):
  from std/dom import MouseEvent

  proc extractMouseData*(event: MouseEvent): MouseEventData =
    MouseEventData(
      clientX: event.clientX.float,
      clientY: event.clientY.float,
      button: MouseButton(event.button),
      shiftHeld: event.shiftKey
    )
