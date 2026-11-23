# The control matrix's live mapping, its delivery entry points and the
# per-frame flush that applies its outcome through the parameter write paths.

when defined(js):
  import std/tables
  from std/json import parseJson
  from std/jsffi import JsObject, toJs, `[]`, `[]=`

  from ../bindings/js_interop import newJsObject, newJsArray, push

  import ../world/config
  import ../runtime/canvas_input
  import ../control/param_descriptor
  import ../control/param_fields
  import ../control/control_matrix
  import ../control/shipped_mapping
  import ../control/sim_config
  import api_state
  import api_params

  var matrix* = initMatrixState()

  # A Tour row names clock:frame, on which no value is ever delivered. The audio
  # family registers at audio_input's module init, the MIDI family at
  # midi_input.wireMidiControl.
  matrix.registerSourceFamily("clock", SHIPPED_CLOCK_SOURCES)
  for shippedTour in SHIPPED_TOURS:
    matrix.registerTour(shippedTour)
  # A stored document arrives through applyMappingJson at startup; localStorage
  # I/O is the panel's half.
  matrix.setRows(DEFAULT_MAPPING)

  proc registerSourceFamily*(familyId: string;
      declarations: openArray[SourceDeclaration]) =
    ## Replaces this family's declared set whole and leaves every other family's
    ## alone, so a family declares lazily as devices arrive.
    control_matrix.registerSourceFamily(matrix, familyId, declarations)

  proc setSourceValue*(sourceId: string; value: float) =
    ## Clamped into [0, 1] and coalesced until the next flush.
    control_matrix.setSourceValue(matrix, sourceId, value)

  proc withdrawSourceFamily*(familyId: string) =
    ## Modulate rows fall back to base and Write rows write nothing until it
    ## delivers again.
    control_matrix.withdrawSourceFamily(matrix, familyId)

  proc emitSourceEvent*(sourceId: string; magnitude: float; ordinal: int) =
    ## Queued in arrival order, drained at the next flush.
    control_matrix.emitSourceEvent(matrix, sourceId, magnitude, ordinal)

  proc jsonParse(text: cstring): JsObject {.importjs: "JSON.parse(#)".}
  proc jsonStringify(value: JsObject): cstring {.importjs: "JSON.stringify(#)".}
    ## A row travels as document text so control_matrix's encoder and decoder hold
    ## the only row shape.

  proc documentRows*(rows: seq[ControlRow]): JsObject =
    jsonParse(cstring(toDocumentText(rows)))["rows"]

  proc servedMappingRows*(): JsObject =
    result = documentRows(matrix.rows)
    for index in 0 ..< matrix.rows.len:
      let row = matrix.rows[index]
      let entry = result[index]
      entry["index"] = toJs(index)
      entry["resolved"] = toJs(rowResolved(matrix, row))
      if row.kind == rkTour:
        # Which parameters the tour writes, so the editor can see a write row landing
        # on an axis a tour also moves. Served only; the decode reads none of it.
        let axes = newJsArray()
        for axisId in tourAxisIds(matrix, row.tourId):
          axes.push(toJs(cstring(axisId)))
        entry["axisParamIds"] = toJs(axes)

  proc rowFromSpec*(spec: JsObject):
      tuple[ok: bool, row: ControlRow, error: string] =
    ## Shape only: the edit that follows checks the target relations, so a refused
    ## edit answers the relation it broke.
    let decoded = rowFromJson(parseJson($jsonStringify(spec)))
    if not decoded.ok:
      return (false, ControlRow(),
        "the row is missing a field its kind needs")
    (true, decoded.row, "")

  proc editOutcome*(verdict: tuple[ok: bool, reason: string]): JsObject =
    ## The {ok, error} shape the preset apply answers in.
    result = newJsObject()
    result["ok"] = toJs(verdict.ok)
    if not verdict.ok:
      result["error"] = toJs(cstring(verdict.reason))

  var mappingCallbacks*: seq[tuple[id: int, callback: proc(rows: JsObject)]] = @[]
  var mappingSubscriberSeq* = 0

  proc mappingChanged*() =
    ## Every accepted edit, applied document and completed learn arrives here.
    if mappingCallbacks.len == 0:
      return
    let rows = servedMappingRows()
    for entry in mappingCallbacks:
      entry.callback(rows)

  proc paramContextOf(id: string): ParamContext =
    let descriptor = paramsById[id]
    case descriptor.store
    of psSimulation, psRender:
      storedContext(descriptor, currentSimulation, currentRender)
    of psPalette, psCamera, psSpeciesChemistry:
      # Neither store is CONFIG-mirrored, so getParamImpl answers the stored value;
      # none of their descriptors carries a derived bound.
      ParamContext(descriptor: descriptor, storedValue: getParamImpl(id),
        ceiling: NaN)

  proc flushContext(dtSeconds: float): FlushContext =
    ## The gate ids are CONFIG field names because no boolean descriptor exists to
    ## name.
    var params = initTable[string, ParamContext]()
    proc note(id: string) =
      if id.len > 0 and id notin params and id in paramsById:
        params[id] = paramContextOf(id)
    for row in matrix.rows:
      case row.kind
      of rkModulate: note(row.modParamId)
      of rkWrite: note(row.writeParamId)
      of rkTour:
        note(row.tourSpeedParamId)
        for axisId in tourAxisIds(matrix, row.tourId):
          note(axisId)
      of rkFire, rkTouch: discard
    var gates = initTable[string, bool]()
    gates[CLIMATE_GATE_ID] = CONFIG.climateDrift
    gates[FORCE_WEATHER_GATE_ID] = CONFIG.forceWeather
    FlushContext(dtSeconds: dtSeconds, params: params, gates: gates)

  var lastExcursions* = initTable[string, float]()
    ## So the stats push carries them on its own cadence rather than the frame's.

  proc applyMatrixWrites(writes: Table[string, float]) =
    ## Batched by store: one updateSimulation and one updateRender however many
    ## parameters moved. Palette and camera targets take the setParam arm. Every
    ## value passes clampParamValue.
    var simulationWrites: seq[tuple[id: string, value: float]]
    var renderWrites: seq[tuple[id: string, value: float]]
    var routedWrites: seq[tuple[id: string, value: float]]
    for id, raw in writes:
      if id notin paramsById:
        continue
      let descriptor = paramsById[id]
      let value = clampParamValue(descriptor, raw)
      case descriptor.store
      of psSimulation: simulationWrites.add (id, value)
      of psRender: renderWrites.add (id, value)
      of psPalette, psCamera, psSpeciesChemistry: routedWrites.add (id, value)
    if simulationWrites.len > 0:
      updateSimulation(proc(simState: var SimulationState) =
        for entry in simulationWrites:
          discard assignParamField(simState, entry.id, entry.value))
    if renderWrites.len > 0:
      updateRender(proc(renderState: var RenderState) =
        for entry in renderWrites:
          discard assignParamField(renderState, entry.id, entry.value))
    for entry in routedWrites:
      setParamImpl(entry.id, entry.value)

  proc mirrorModulated(effective: Table[string, float]) =
    ## An excursion moves the world, never the stored value: effective values go
    ## into a copy of each store, so currentSimulation and currentRender stay the
    ## player's and the preset snapshot exports what the player chose.
    var simulationCopy = currentSimulation
    var renderCopy = currentRender
    var simulationMoved = false
    var renderMoved = false
    for id, value in effective:
      if id notin paramsById:
        continue
      let descriptor = paramsById[id]
      let bounded = clampParamValue(descriptor, value)
      case descriptor.store
      of psSimulation:
        discard assignParamField(simulationCopy, id, bounded)
        simulationMoved = true
      of psRender:
        discard assignParamField(renderCopy, id, bounded)
        renderMoved = true
      of psPalette, psCamera, psSpeciesChemistry:
        # Validation confines modulate rows to the two record stores.
        discard
    if simulationMoved:
      applySimulationToConfig(simulationCopy)
    if renderMoved:
      applyRenderToConfig(renderCopy)

  proc runMatrixAction(action: ResolvedAction) =
    ## Exhaustive with no else arm, so a new action kind fails the build here. A
    ## toggle flips what the world holds.
    case action.kind
    of akRegime: applyRegimeImpl(action.payload)
    of akRandomizeMatrix: randomizeMatrix()
    of akResetParticles: triggerParticleReinit()
    of akReseedField: triggerFieldReseed()
    of akToggleTrails: setTrailsImpl(not CONFIG.trails)
    of akToggleBloom: toggleBloomImpl()
    of akToggleClimateDrift: setClimateDriftImpl(not CONFIG.climateDrift)
    of akToggleForceWeather: setForceWeatherImpl(not CONFIG.forceWeather)
    of akToggleCameraDrift: setCameraDriftImpl(not CONFIG.cameraDrift)

  proc flushMatrix*(dtSeconds: float) =
    ## Called once per frame after every family's delivery and before physics; the
    ## frame's only parameter writer.
    let outcome = control_matrix.flushMatrix(matrix, flushContext(dtSeconds))
    lastExcursions = outcome.excursions
    if outcome.writes.len > 0:
      applyMatrixWrites(outcome.writes)
    if outcome.remirror:
      mirrorModulated(outcome.effective)
    for action in outcome.actions:
      runMatrixAction(action)
    if outcome.learned:
      mappingChanged()
    if outcome.hasBlast:
      canvas_input.placeBlastAtViewFraction(
        outcome.blast.u, outcome.blast.v, outcome.blast.strength)
