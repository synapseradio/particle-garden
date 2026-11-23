# The live input state the canvas handlers write and the renderer reads.
# canvas_input writes it and imports webgpu_render, so the renderer reads it
# here instead of from canvas_input.

import ../control/observable
import ../world/input_state

var currentInput* = newObservable(initInputState())
  ## The canonical physics input. Event handlers compute the next state through
  ## the pure mouse_handler and touch_handler functions and set it here.

var dragOverlayId* = ""
  ## Parameter id of the slider mid-drag, "" when none. web_api writes it from
  ## the panel's drag events; webgpu_render reads it to draw the spatial
  ## overlay.
