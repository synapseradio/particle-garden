# Installs `window.gardenAPI`, the one surface the TypeScript panel talks
# through, at module-eval time, before the Solid bundle evaluates. Every method
# is synchronous, so no frame runs between a write and its mirror into CONFIG.
#
# JS-only, with the api_* modules it installs: no native test imports them, and
# `just build-app` compiles the wiring.

when defined(js):
  import std/tables
  from std/json import pretty
  from std/jsffi import JsObject, toJs, `[]`, `[]=`
  from std/dom import getElementById

  from ../bindings/js_interop import newJsObject, newJsArray, push, setGlobal,
    consoleWarn, jsNull
  from ../bindings/typed_arrays import Float32Array, `[]`
  from ../bindings/dom_extensions import HTMLElement

  import ../world/config
  import ../world/config_ranges
  from ../runtime/buffers import nil
  import ../core/field_core
  import ../world/preset
  import ../runtime/canvas_input
  import ../control/dormancy
  import ../control/help_content
  import ../control/audio_core
  import ../control/control_matrix
  import ../control/shipped_mapping
  from ../control/midi_core import msUnavailable
  import ../control/param_descriptor
  import ../control/slider_curve
  import ../world/matrix_state
  import ../world/palette_state
  import ../world/preset_store_core
  import api_state
  import api_params
  import api_matrix
  import api_sources
  import api_stats
  import api_presets

  export updateSimulation, randomizeMatrix, setBloomStrength, flushMatrix,
    registerSourceFamily, setSourceValue, withdrawSourceFamily,
    emitSourceEvent, registerAudioControl, registerMidiControl, pushAudio,
    pushStats

  proc jsonParseable(text: cstring): bool {.importjs:
    "(() => { try { JSON.parse(#); return true; } catch { return false; } })()".}
    ## JSON.parse throws SyntaxError on invalid input
    ## (https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/JSON/parse#exceptions).
    ## Nim's imported-exception support only covers importcpp
    ## (https://nim-lang.org/docs/manual.html#exception-handling-imported-exceptions),
    ## so there is no `except` clause to catch that throw on the JS backend.
    ## Pre-checking here keeps applyPresetJson's {ok, error} contract instead
    ## of leaking it.

  proc showWebGpuRequiredOverlay*() =
    ## Show the "WebGPU required" overlay (the one panel-shaped DOM node the
    ## shell page keeps). Called when WebGPU init or pipeline setup fails.
    let overlay = cast[HTMLElement](getElementById(cstring("webgpu-required")))
    if not overlay.isNil:
      overlay.style.display = cstring"block"

  # buffers.matrix exists only after init() has run allocateBuffers, so the
  # TS side must defer matrix/COLORS reads (and stats interest) to onReady.

  var apiReady = false
  var readyCallbacks: seq[proc()] = @[]

  proc signalReady*() =
    ## Called by app.nim at the end of init(): flushes queued onReady
    ## callbacks and answers isReady() with true from now on.
    apiReady = true
    let queued = readyCallbacks
    readyCallbacks = @[]
    for callback in queued:
      callback()

  proc buildGardenApi(): JsObject =
    result = newJsObject()

    # Lifecycle
    result["isReady"] = toJs(proc(): bool = apiReady)
    result["onReady"] = toJs(proc(callback: proc()) =
      if apiReady: callback()
      else: readyCallbacks.add(callback))

    # Parameters
    result["descriptor"] = toJs(proc(): JsObject = descriptorArray)
    # Help, in file order; the coverage relations are native-tested.
    let helpArray = newJsArray()
    for entry in HelpEntries:
      let item = newJsObject()
      item["key"] = toJs(cstring(entry.key))
      item["body"] = toJs(cstring(entry.body))
      helpArray.push(item)
    result["help"] = toJs(proc(): JsObject = helpArray)
    result["getParam"] = toJs(proc(id: cstring): float = getParamImpl($id))
    result["setParam"] = toJs(proc(id: cstring; value: float) =
      setParamImpl($id, value))
    result["commitParam"] = toJs(proc(id: cstring) = commitParamImpl($id))
    # Bound a value against its descriptor without writing it, for the controls
    # that write their own storage: the per-species grid edits cells of the
    # live chemistry array directly, and this is how those edits meet the same
    # clamp a slider does.
    result["clampParam"] = toJs(proc(id: cstring; value: float): float =
      clampParamImpl($id, value))
    # The travel-curve pair: the slider hands over its handle
    # position and receives the lattice value, and the reverse when it needs
    # to place the handle. Both live in Nim so setParam's clamp and the
    # handle can never disagree; an unknown id answers with the track's
    # floor rather than throwing across the boundary.
    result["paramValueAt"] = toJs(proc(id: cstring; position: float): float =
      let key = $id
      if key notin paramsById: return 0.0
      valueAt(paramsById[key], position))
    result["paramPositionOf"] = toJs(proc(id: cstring; value: float): float =
      let key = $id
      if key notin paramsById: return 0.0
      positionOf(paramsById[key], value))

    # Toggles
    result["getTrails"] = toJs(proc(): bool = CONFIG.trails)
    result["setTrails"] = toJs(proc(enabled: bool) = setTrailsImpl(enabled))
    result["getCameraDrift"] = toJs(proc(): bool = CONFIG.cameraDrift)
    result["setCameraDrift"] = toJs(proc(enabled: bool) =
      setCameraDriftImpl(enabled))

    # There is no world-selection surface here, and none is needed: what a
    # world does is the strengths it runs, and the panel asks for each by name
    # through the ordinary descriptor path, the same way it asks for friction.

    # Force model
    result["getForceModel"] = toJs(proc(): int = CONFIG.forceModel)
    result["setForceModel"] = toJs(proc(model: int) = setForceModelImpl(model))

    # Palette (color math stays in Nim)
    result["paletteSchemes"] = toJs(proc(): JsObject = paletteSchemeArray)
    result["getPaletteScheme"] = toJs(proc(): cstring =
      cstring(schemeId(paletteEditorState.scheme)))
    result["isPaletteCustom"] = toJs(proc(): bool = paletteEditorState.isCustom)
    result["setPaletteScheme"] = toJs(proc(id: cstring) =
      try:
        setPaletteSchemeImpl(parsePaletteScheme($id))
      except ValueError:
        consoleWarn(toJs("[gardenAPI] unknown palette scheme id: " & $id)))
    # Named reaction-diffusion regimes (feed/kill points, with the
    # deposit floor each needs to appear at all)
    result["getClimateDrift"] = toJs(proc(): bool = CONFIG.climateDrift)
    result["setClimateDrift"] = toJs(proc(enabled: bool) =
      setClimateDriftImpl(enabled))
    result["climateParamIds"] = toJs(proc(): JsObject = climateParamIdArray)
    result["getForceWeather"] = toJs(proc(): bool = CONFIG.forceWeather)
    result["setForceWeather"] = toJs(proc(enabled: bool) =
      setForceWeatherImpl(enabled))
    result["forceWeatherParamIds"] = toJs(proc(): JsObject =
      forceWeatherParamIdArray)

    result["rdRegimes"] = toJs(proc(): JsObject = regimeArrayImpl())
    result["getRdRegime"] = toJs(proc(): cstring = cstring(activeRegimeImpl()))
    result["applyRdRegime"] = toJs(proc(id: cstring) = applyRegimeImpl($id))

    # Dormancy: id -> whether the control's consumer can act. The panel calls
    # this on its own writes and on each stats push — never per frame.
    proc simFieldValue(name: string): float =
      for fieldName, value in fieldPairs(currentSimulation):
        if fieldName == name:
          when typeof(value) is SomeNumber:
            return value.float
          elif typeof(value) is bool:
            return (if value: 1.0 else: 0.0)
      raiseAssert "dormancy predicate names unknown sim field " & name

    proc renderFieldValue(name: string): float =
      for fieldName, value in fieldPairs(currentRender):
        if fieldName == name:
          when typeof(value) is SomeNumber:
            return value.float
          elif typeof(value) is bool:
            return (if value: 1.0 else: 0.0)
      raiseAssert "dormancy predicate names unknown render field " & name

    proc worldSignalValue(name: string): float =
      case name
      of "fieldAliveCells": lastFieldAliveCells.float
      else:
        raiseAssert "dormancy predicate names unknown world signal " & name

    proc paletteFieldValue(name: string): float =
      case name
      of "scheme": ord(paletteEditorState.scheme).float
      of "saturation": paletteEditorState.saturation
      of "lightness": paletteEditorState.lightness
      of "isCustom": (if paletteEditorState.isCustom: 1.0 else: 0.0)
      else:
        raiseAssert "dormancy predicate names unknown palette field " & name

    result["dormantParams"] = toJs(proc(): JsObject =
      let states = newJsObject()
      let registry = dormancyRegistry()
      for descriptor in paramDescriptors:
        if descriptor.dormantWhen.len == 0:
          continue
        let predicate = registry[descriptor.dormantWhen]
        var values = initTable[string, float]()
        for fieldName in predicate.simFields:
          values[fieldName] = simFieldValue(fieldName)
        for fieldName in predicate.renderFields:
          values[fieldName] = renderFieldValue(fieldName)
        for fieldName in predicate.statsFields:
          values[fieldName] = worldSignalValue(fieldName)
        for fieldName in predicate.paletteFields:
          values[fieldName] = paletteFieldValue(fieldName)
        states[cstring(descriptor.id)] = toJs(predicate.eval(values))
      states)

    # The drag-active signal for the spatial overlay; overlay_core owns the
    # closed set, so a non-spatial id crosses and draws nothing.
    result["dragOverlay"] = toJs(proc(id: cstring, active: bool) =
      if active:
        canvas_input.dragOverlayId = $id
      elif canvas_input.dragOverlayId == $id:
        canvas_input.dragOverlayId = "")

    # Attraction matrix (live Float32Array references; valid after onReady)
    result["matrix"] = toJs(proc(): Float32Array = buffers.matrix)
    result["matrixCellColor"] = toJs(proc(value: float): cstring =
      cstring(toHslaString(cellColorFromValue(clampMatrixValue(value)))))
    result["clampMatrixValue"] = toJs(proc(value: float): float =
      clampMatrixValue(value))
    result["matrixSpec"] = toJs(proc(): JsObject =
      # The served band, step, and display precision, from the range
      # authority — the editor serves these and restates none of them.
      let spec = newJsObject()
      spec["min"] = toJs(MATRIX_MIN_VALUE)
      spec["max"] = toJs(MATRIX_MAX_VALUE)
      spec["step"] = toJs(MATRIX_VALUE_STEP)
      spec["precision"] = toJs(MATRIX_VALUE_PRECISION)
      spec)
    result["matrixStride"] = toJs(proc(): int = SPECIES_COUNT_MAX)
    result["speciesColor"] = toJs(proc(index: int): cstring =
      var channels = newSeq[float](config.MAX_SPECIES * 3)
      for channelIndex in 0 ..< channels.len:
        channels[channelIndex] = COLORS[channelIndex]
      cstring(toRgbaString(speciesColorFromIndex(index, channels))))
    result["randomizeMatrix"] = toJs(proc() = randomizeMatrix())

    # Species chemistry (live Float32Array, same contract as the matrix: the
    # frame loop copies it into the SpeciesChemistry uniform every frame, so an
    # edit written straight into the array lands on the next frame). Which
    # columns exist, and where each sits inside a species' stride, come from
    # the descriptor table's per-species entries — there is no second table.
    result["chemistry"] = toJs(proc(): Float32Array = config.SPECIES_CHEMISTRY)
    result["chemistryStride"] = toJs(proc(): int = SPECIES_CHEMISTRY_STRIDE)

    # Particles
    result["resetParticles"] = toJs(proc() = triggerParticleReinit())

    # Reaction-diffusion field. Fire-and-forget: the request is synchronous,
    # the seed lands on the next frame, and it is a no-op outside RD.
    result["reseedField"] = toJs(proc() = triggerFieldReseed())

    # Bodies. World coordinates in, and out comes whether a slot was free: the
    # table is bounded, so a refusal is a fact the caller is told rather than a
    # silence. The shape a body is born with is the world's to choose, not the
    # caller's.
    result["igniteBody"] = toJs(proc(x, y: float): bool =
      triggerIgnition(x, y))

    # Stats
    result["onStats"] = toJs(proc(callback: proc(stats: JsObject)) =
      statsCallbacks.add(callback))

    # Audio. Start and stop are synchronous, returning no promise, so the
    # panel never renders a listening claim the boundary has already ended.
    # The hooks are nil until audio_input's module init runs, which import
    # order in app.nim guarantees happens before any click.
    result["startListening"] = toJs(proc() =
      if not audioStartHook.isNil: audioStartHook())
    result["stopListening"] = toJs(proc() =
      if not audioStopHook.isNil: audioStopHook())
    result["onAudio"] = toJs(proc(callback: proc(sample: JsObject)): proc() =
      audioSubscriberSeq += 1
      let subscriberId = audioSubscriberSeq
      audioCallbacks.add((id: subscriberId, callback: callback))
      # A subscriber that opens while Disconnected sees the state at once.
      let openState =
        if audioCurrentStateHook.isNil: lsDisconnected else: audioCurrentStateHook()
      callback(buildAudioSample(openState, AudioFeatures(onset: Onset(fired: false))))
      proc() =
        var kept: seq[tuple[id: int, callback: proc(sample: JsObject)]] = @[]
        for entry in audioCallbacks:
          if entry.id != subscriberId:
            kept.add(entry)
        audioCallbacks = kept)
    result["audioSources"] = toJs(proc(): JsObject =
      if audioSourcesHook.isNil: newJsArray() else: audioSourcesHook())

    # MIDI. Connect and disconnect are synchronous, returning no promise, on
    # the same terms the listen pair states. The hooks are nil until
    # midi_input.wireMidiControl runs; with none registered the affordance
    # reports the state Nim names for a runtime that cannot offer MIDI, so the
    # panel renders a word it never composed.
    result["connectMidi"] = toJs(proc() =
      if not midiConnectHook.isNil: midiConnectHook())
    result["disconnectMidi"] = toJs(proc() =
      if not midiDisconnectHook.isNil: midiDisconnectHook())
    result["midiState"] = toJs(proc(): cstring =
      if midiStateHook.isNil: cstring($msUnavailable)
      else: cstring($midiStateHook()))
    result["midiPorts"] = toJs(proc(): JsObject =
      let jsArray = newJsArray()
      if not midiPortsHook.isNil:
        for port in midiPortsHook():
          let entry = newJsObject()
          entry["id"] = toJs(cstring(port.id))
          entry["name"] = toJs(cstring(port.name))
          jsArray.push(entry)
      jsArray)

    # Mappings (hybrid on the preset's terms: Nim owns the row model,
    # validation, the document schema and the shipped default; the panel owns
    # localStorage under the key matrixKeys serves)
    result["mappingRows"] = toJs(proc(): JsObject = servedMappingRows())
    result["mappingSources"] = toJs(proc(): JsObject =
      let jsArray = newJsArray()
      for declaration in declaredSources(matrix):
        let entry = newJsObject()
        entry["id"] = toJs(cstring(declaration.id))
        entry["label"] = toJs(cstring(declaration.label))
        entry["kind"] = toJs(
          if declaration.kind == skContinuous: cstring"continuous"
          else: cstring"event")
        jsArray.push(entry)
      jsArray)
    result["mappingActions"] = toJs(proc(): JsObject =
      let jsArray = newJsArray()
      for actionId in ACTION_IDS:
        jsArray.push(toJs(cstring(actionId)))
      jsArray)
    result["defaultMappingRows"] = toJs(proc(): JsObject =
      documentRows(DEFAULT_MAPPING))
    result["setMappingRow"] = toJs(proc(index: int; row: JsObject): JsObject =
      let decoded = rowFromSpec(row)
      if not decoded.ok:
        return editOutcome((false, decoded.error))
      let verdict = matrix.setRow(index, decoded.row, paramsById)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result["addMappingRow"] = toJs(proc(row: JsObject): JsObject =
      let decoded = rowFromSpec(row)
      if not decoded.ok:
        return editOutcome((false, decoded.error))
      let verdict = matrix.addRow(decoded.row, paramsById)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result["removeMappingRow"] = toJs(proc(index: int): JsObject =
      let verdict = matrix.removeRow(index)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result["setMappingRank"] = toJs(proc(index, rank: int): JsObject =
      let verdict = matrix.setRank(index, rank, paramsById)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result["armLearn"] = toJs(proc(slot: JsObject) =
      let decoded = rowFromSpec(slot)
      if not decoded.ok:
        # Nothing to render a refusal on: an arming is a gesture, not an edit.
        consoleWarn(toJs("[gardenAPI] learn slot refused: " & decoded.error))
        return
      # The slot's source is empty until learn fills it, and an undeclared
      # source passes the relation check, so only the target is judged here.
      let verdict = validateRow(matrix, paramsById, decoded.row)
      if not verdict.ok:
        consoleWarn(toJs("[gardenAPI] learn slot refused: " & verdict.reason))
        return
      matrix.armLearn(decoded.row))
    result["cancelLearn"] = toJs(proc() = matrix.cancelLearn())
    result["learnState"] = toJs(proc(): JsObject =
      let served = newJsObject()
      let arming = learnState(matrix)
      served["armed"] = toJs(arming.armed)
      served["slot"] =
        if arming.armed: documentRows(@[arming.slot])[0] else: jsNull
      served)
    result["onMapping"] = toJs(proc(callback: proc(rows: JsObject)): proc() =
      mappingSubscriberSeq += 1
      let subscriberId = mappingSubscriberSeq
      mappingCallbacks.add((id: subscriberId, callback: callback))
      # A subscriber sees the mapping as it stands at once, so the editor
      # renders from this one channel rather than asking on open.
      callback(servedMappingRows())
      proc() =
        var kept: seq[tuple[id: int, callback: proc(rows: JsObject)]] = @[]
        for entry in mappingCallbacks:
          if entry.id != subscriberId:
            kept.add(entry)
        mappingCallbacks = kept)
    result["matrixKeys"] = toJs(proc(): JsObject =
      let keys = newJsObject()
      keys["mapping"] = toJs(cstring(MAPPING_STORAGE_KEY))
      keys)
    result["exportMappingJson"] = toJs(proc(): cstring =
      cstring(toDocumentText(matrix.rows)))
    result["applyMappingJson"] = toJs(proc(jsonText: cstring): JsObject =
      # The same validate-first decode a load from storage runs. A refused
      # document leaves the mapping exactly as it was, which at startup is the
      # shipped default.
      if not jsonParseable(jsonText):
        return editOutcome((false, "malformed JSON"))
      let loaded = parseDocument($jsonText, paramsById, matrix)
      if not loaded.ok:
        return editOutcome((false, loaded.error))
      matrix.setRows(loaded.rows)
      mappingChanged()
      editOutcome((true, "")))

    # Presets (hybrid: Nim owns schema/validation/apply-order; the UI owns
    # localStorage I/O using these keys and strings)
    result["presetKeys"] = toJs(proc(): JsObject =
      let keys = newJsObject()
      keys["prefix"] = toJs(cstring(PRESET_KEY_PREFIX))
      keys["indexKey"] = toJs(cstring(PRESET_INDEX_KEY))
      keys["defaultName"] = toJs(cstring(DEFAULT_PRESET_NAME))
      keys)
    result["normalizePresetName"] = toJs(proc(raw: cstring): cstring =
      cstring(normalizePresetName($raw)))
    result["builtinPresets"] = toJs(proc(): JsObject = builtinPresetArray)
    result["exportPresetJson"] = toJs(proc(name: cstring): cstring =
      cstring(toJsonString(snapshotPreset($name))))
    result["exportPresetJsonPretty"] = toJs(proc(name: cstring): cstring =
      cstring(pretty(toJson(snapshotPreset($name)))))
    result["applyPresetJson"] = toJs(proc(jsonText: cstring): JsObject =
      let outcome = newJsObject()
      if not jsonParseable(jsonText):
        outcome["ok"] = toJs(false)
        outcome["error"] = toJs(cstring"malformed JSON")
        return outcome
      let loadResult = parsePreset($jsonText)
      if loadResult.isOk:
        applyPresetImpl(loadResult.preset)
        outcome["ok"] = toJs(true)
      else:
        outcome["ok"] = toJs(false)
        outcome["error"] = toJs(cstring(loadResult.errorMessage))
      outcome)

  setGlobal("gardenAPI", buildGardenApi())
