# The live input state the canvas handlers write and the renderer reads. It
# lives here because canvas_input imports webgpu_render.

import ../control/observable
import ../world/input_state

var currentInput* = newObservable(initInputState())

var dragOverlayId* = ""
  ## Parameter id of the slider mid-drag, "" when none. web_api writes it and
  ## webgpu_render reads it.
