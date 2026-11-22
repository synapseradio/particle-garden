# The frame loop's stats push to the panel's subscribers.

when defined(js):
  import std/tables
  from std/jsffi import JsObject, toJs, `[]=`

  from ../bindings/js_interop import newJsObject

  import ../control/param_descriptor
  import ../control/control_matrix
  import api_state
  import api_params
  import api_matrix

  var statsCallbacks*: seq[proc(stats: JsObject)] = @[]

  var lastFieldAliveCells* = 0
    ## Latest pushed alive-cell census; dormancy predicates evaluate against
    ## the same value the panel last saw.

  proc pushStats*(fps, particleCount: int;
      gridTimeMs, workerTimeMs, gpuGridMs, gpuPhysicsMs, gpuDrawMs,
      gpuPresentMs, gpuFieldMs, gpuLongRangeMs, gpuBodiesMs: float;
      fieldAliveCells: int) =
    ## Called from app.nim's frame loop, on the loop's own FPS-refresh
    ## cadence. Raw numbers — formatting belongs to the UI.
    ##
    ## `params` carries the parameters written from outside the panel, so the
    ## panel learns of a drifting weather or a hand on a knob by being told
    ## rather than by asking. It rides this channel rather than one of its own
    ## because the panel needs a single subscription for everything the frame
    ## loop reports, and the id set is derived from the mapping's own rows, so
    ## a row added or retargeted carries its parameter here with it.
    ##
    ## Sent on every push, not only while something is moving them: the panel
    ## then holds the truth about these parameters whatever moved them, and
    ## never has to track which feature writes which id.
    if statsCallbacks.len == 0:
      return
    let stats = newJsObject()
    let simulationWrites = newJsObject()
    for id in writtenParamIds(matrix):
      simulationWrites[cstring(id)] = toJs(getParamImpl(id))
    stats["params"] = toJs(simulationWrites)
    # The live ceiling of every derived bound, by parameter id. It rides this
    # push rather than a channel of its own for the same reason the drifting
    # parameters do: the panel keeps one subscription for everything the frame
    # loop reports, and it can move without the panel having written anything —
    # the fluid's radius, substeps or time scale each change this.
    let ceilings = newJsObject()
    let inputs = ceilingInputs(currentSimulation)
    for descriptor in paramDescriptors:
      if descriptor.bound.kind == bDerived:
        ceilings[cstring(descriptor.id)] =
          toJs(evaluateCeiling(descriptor.bound.ceilingId, inputs))
    stats["ceilings"] = toJs(ceilings)
    # The signed travel offset of every parameter a live excursion moves, empty
    # when none. It rides beside the ceilings for the same reason: the panel
    # keeps one subscription, and an excursion moves the world without the
    # panel having written anything. The offsets are the last flush's, so the
    # shading samples a frame-rate motion at this cadence — informational, and
    # never a bound on what the instrument sounds like.
    let excursions = newJsObject()
    for id, offset in lastExcursions:
      excursions[cstring(id)] = toJs(offset)
    stats["excursions"] = toJs(excursions)
    stats["fps"] = toJs(fps)
    stats["particleCount"] = toJs(particleCount)
    stats["gridTimeMs"] = toJs(gridTimeMs)
    stats["workerTimeMs"] = toJs(workerTimeMs)
    stats["gpuGridMs"] = toJs(gpuGridMs)
    stats["gpuPhysicsMs"] = toJs(gpuPhysicsMs)
    stats["gpuDrawMs"] = toJs(gpuDrawMs)
    stats["gpuPresentMs"] = toJs(gpuPresentMs)
    stats["gpuFieldMs"] = toJs(gpuFieldMs)
    stats["gpuLongRangeMs"] = toJs(gpuLongRangeMs)
    stats["gpuBodiesMs"] = toJs(gpuBodiesMs)
    lastFieldAliveCells = fieldAliveCells
    stats["fieldAliveCells"] = toJs(fieldAliveCells)
    for callback in statsCallbacks:
      callback(stats)
