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
    ## Dormancy predicates evaluate against the value the panel last saw.

  proc pushStats*(fps, particleCount: int;
      gridTimeMs, workerTimeMs, gpuGridMs, gpuPhysicsMs, gpuDrawMs,
      gpuPresentMs, gpuFieldMs, gpuLongRangeMs, gpuBodiesMs: float;
      fieldAliveCells: int) =
    ## Raw numbers; formatting belongs to the UI. `params` carries parameters
    ## written from outside the panel, sent on every push so the panel never tracks
    ## which feature writes which id; the id set derives from the mapping's rows.
    if statsCallbacks.len == 0:
      return
    let stats = newJsObject()
    let simulationWrites = newJsObject()
    for id in writtenParamIds(matrix):
      simulationWrites[cstring(id)] = toJs(getParamImpl(id))
    stats["params"] = toJs(simulationWrites)
    # The live ceiling of every derived bound by parameter id. It moves without the
    # panel writing anything (fluid radius, substeps, time scale).
    let ceilings = newJsObject()
    let inputs = ceilingInputs(currentSimulation)
    for descriptor in paramDescriptors:
      if descriptor.bound.kind == bDerived:
        ceilings[cstring(descriptor.id)] =
          toJs(evaluateCeiling(descriptor.bound.ceilingId, inputs))
    stats["ceilings"] = toJs(ceilings)
    # The signed travel offset of every parameter a live excursion moves, empty
    # when none. The offsets are the last flush's, so shading samples a frame-rate
    # motion at this cadence; informational only.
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
