# The control matrix's live mapping, the delivery entry points every source
# family calls, and the per-frame flush that applies its outcome through the
# parameter write paths. The row model, arbitration and document schema are
# control/control_matrix's.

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
    ## The one live mapping. Every descriptor a row targets resolves through
    ## paramsById, which already holds every served descriptor by id, so no
    ## second resolution of the same table exists to fall out of step.

  # The clock family and the two weather tours are the boundary's own
  # registration: a Tour row names clock:frame, and no value is ever delivered
  # on it. The audio family registers at audio_input's module init, and the
  # MIDI family when app.nim calls midi_input.wireMidiControl.
  matrix.registerSourceFamily("clock", SHIPPED_CLOCK_SOURCES)
  for shippedTour in SHIPPED_TOURS:
    matrix.registerTour(shippedTour)
  # The shipped mapping. A stored document arrives through applyMappingJson at
  # startup, because localStorage I/O is the panel's half.
  matrix.setRows(DEFAULT_MAPPING)

  proc registerSourceFamily*(familyId: string;
      declarations: openArray[SourceDeclaration]) =
    ## Replaces this family's declared set whole and leaves every other family's
    ## alone, which is how a family declares lazily and grows as its devices
    ## arrive.
    control_matrix.registerSourceFamily(matrix, familyId, declarations)

  proc setSourceValue*(sourceId: string; value: float) =
    ## A continuous source's latest value; clamped into [0, 1] and coalesced
    ## until the next flush.
    control_matrix.setSourceValue(matrix, sourceId, value)

  proc withdrawSourceFamily*(familyId: string) =
    ## Releases this family's sources so their Modulate rows fall back to
    ## base and their Write rows write nothing until it delivers again.
    control_matrix.withdrawSourceFamily(matrix, familyId)

  proc emitSourceEvent*(sourceId: string; magnitude: float; ordinal: int) =
    ## One event, queued in arrival order and drained at the next flush.
    control_matrix.emitSourceEvent(matrix, sourceId, magnitude, ordinal)

  proc jsonParse(text: cstring): JsObject {.importjs: "JSON.parse(#)".}
  proc jsonStringify(value: JsObject): cstring {.importjs: "JSON.stringify(#)".}
    ## A row travels between the panel and control_matrix's schema as document
    ## text, through these two: the document encoder and decoder already hold
    ## the row shape, so nothing here writes a second one to fall out of step
    ## with it.

  proc documentRows*(rows: seq[ControlRow]): JsObject =
    jsonParse(cstring(toDocumentText(rows)))["rows"]

  proc servedMappingRows*(): JsObject =
    ## The active mapping: each row's own document shape plus where it sits and
    ## whether its source is declared this session.
    result = documentRows(matrix.rows)
    for index in 0 ..< matrix.rows.len:
      let row = matrix.rows[index]
      let entry = result[index]
      entry["index"] = toJs(index)
      entry["resolved"] = toJs(rowResolved(matrix, row))
      if row.kind == rkTour:
        # Which parameters the tour writes. A row's own fields cannot show it,
        # and without it nothing on the editor's side can see a write row
        # landing on an axis a tour also moves. Served only: an edit sends the
        # row's own fields and the decode reads none of this.
        let axes = newJsArray()
        for axisId in tourAxisIds(matrix, row.tourId):
          axes.push(toJs(cstring(axisId)))
        entry["axisParamIds"] = toJs(axes)

  proc rowFromSpec*(spec: JsObject):
      tuple[ok: bool, row: ControlRow, error: string] =
    ## A row the panel sent, through the same row decoder a stored document
    ## runs. Shape only: the target relations are checked by the edit that
    ## follows, so a refused edit answers the relation it broke rather than a
    ## decode's silence.
    let decoded = rowFromJson(parseJson($jsonStringify(spec)))
    if not decoded.ok:
      return (false, ControlRow(),
        "the row is missing a field its kind needs")
    (true, decoded.row, "")

  proc editOutcome*(verdict: tuple[ok: bool, reason: string]): JsObject =
    ## The {ok, error} shape the preset apply answers in, so the panel reads one
    ## refusal shape across the boundary.
    result = newJsObject()
    result["ok"] = toJs(verdict.ok)
    if not verdict.ok:
      result["error"] = toJs(cstring(verdict.reason))

  var mappingCallbacks*: seq[tuple[id: int, callback: proc(rows: JsObject)]] = @[]
  var mappingSubscriberSeq* = 0

  proc mappingChanged*() =
    ## Every accepted edit, applied document and completed learn arrives here,
    ## so the editor never has to ask whether a binding landed.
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
      # Neither store is CONFIG-mirrored, so getParamImpl's arm already answers
      # the stored value, and no descriptor of theirs carries a derived bound.
      ParamContext(descriptor: descriptor, storedValue: getParamImpl(id),
        ceiling: NaN)

  proc flushContext(dtSeconds: float): FlushContext =
    ## Every parameter any row targets or names as a speed, plus the two gates
    ## the weathers ride. The gate ids are CONFIG field names because no
    ## boolean descriptor exists to name.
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
    ## What the last flush reported as live excursions, so the stats push can
    ## carry them on its own cadence rather than the frame's.

  proc applyMatrixWrites(writes: Table[string, float]) =
    ## The frame's settled writes, batched by store: one updateSimulation and
    ## one updateRender however many parameters moved, and the ordinary
    ## setParam arm for a palette or camera target, which is not a field
    ## assignment. Every value passes clampParamValue, the one clamp authority,
    ## exactly as a slider's does.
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
    ## An excursion moves the WORLD, never the stored value: the effective
    ## values are assigned into a COPY of each store and the copy is handed to
    ## the existing mirror, so currentSimulation and currentRender stay the
    ## player's own and the preset snapshot exports what the player chose. The
    ## effect-time clamp stays where applySimulationToConfig keeps it.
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
        # A modulate row reaches the two record stores alone, which validation
        # holds, so nothing else can arrive here.
        discard
    if simulationMoved:
      applySimulationToConfig(simulationCopy)
    if renderMoved:
      applyRenderToConfig(renderCopy)

  proc runMatrixAction(action: ResolvedAction) =
    ## Every action a Fire row can resolve, dispatched by kind. The case is
    ## exhaustive with no else arm, so an action kind added to the enum fails
    ## the build here rather than firing nothing. A toggle flips what the world
    ## holds, which is what a single button on a controller means.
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
    ## One frame of the mapping: drain what every family delivered, arbitrate,
    ## and apply the outcome. Called once per frame from the loop after every
    ## family's delivery and before physics, and the frame's only parameter
    ## writer.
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
