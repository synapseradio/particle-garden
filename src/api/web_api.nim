# Installs `window.gardenAPI`, the one surface the TypeScript panel talks
# through, at module-eval time, before the Solid bundle evaluates. Every method
# is synchronous, so no frame runs between a write and its mirror into CONFIG.
#
# JS-only with the api_* modules: no native test imports them.

when defined(js):
  import std/[macros, tables]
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
  import ../runtime/live_input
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
  import garden_api_decl

  export updateSimulation, randomizeMatrix, setBloomStrength, flushMatrix,
    registerSourceFamily, setSourceValue, withdrawSourceFamily,
    emitSourceEvent, registerAudioControl, registerMidiControl, pushAudio,
    pushStats

  proc jsonParseable(text: cstring): bool {.importjs:
    "(() => { try { JSON.parse(#); return true; } catch { return false; } })()".}
    ## JSON.parse throws SyntaxError on invalid input
    ## (https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/JSON/parse#exceptions)
    ## and Nim's imported-exception support covers only importcpp
    ## (https://nim-lang.org/docs/manual.html#exception-handling-imported-exceptions),
    ## so the JS backend has no `except` for it. Pre-checking keeps applyPresetJson's
    ## {ok, error} contract.

  proc showWebGpuRequiredOverlay*() =
    ## Shown when WebGPU init or pipeline setup fails; the one panel-shaped DOM node
    ## the shell page keeps.
    let overlay = cast[HTMLElement](getElementById(cstring("webgpu-required")))
    if not overlay.isNil:
      overlay.style.display = cstring"block"

  # buffers.matrix exists only after init() runs allocateBuffers, so the TS side
  # defers matrix/COLORS reads to onReady.

  var apiReady = false
  var readyCallbacks: seq[proc()] = @[]

  proc signalReady*() =
    ## Called by app.nim at the end of init().
    apiReady = true
    let queued = readyCallbacks
    readyCallbacks = @[]
    for callback in queued:
      callback()

  var installedMembers {.compileTime.}: seq[string]

  proc crossesAs(nimType: NimNode): string =
    if nimType.kind == nnkProcTy: FunctionType
    elif nimType.kind == nnkEmpty: tsOfNim("")
    else: tsOfNim(nimType.repr)

  macro install(api: untyped; name: static string; impl: typed): untyped =
    ## Installs `impl` as member `name`; compilation fails unless a GARDEN_API row
    ## declares it with `impl`'s parameter count and types that admit `impl`'s.
    let row = memberIndex(name)
    if row < 0:
      error("`" & name & "` has no row in GARDEN_API", impl)
    if name in installedMembers:
      error("`" & name & "` is installed twice", impl)
    installedMembers.add name
    let declared = GARDEN_API[row]
    let formal = impl.getTypeInst[0]
    var paramTypes: seq[NimNode]
    for defsAt in 1 ..< formal.len:
      let defs = formal[defsAt]
      for _ in 0 ..< defs.len - 2:
        paramTypes.add defs[^2]
    if paramTypes.len != declared.params.len:
      error("`" & name & "` takes " & $paramTypes.len & " parameters and " &
        "its GARDEN_API row declares " & $declared.params.len, impl)
    for at, nimType in paramTypes:
      let param = declared.params[at]
      if not typeAgrees(param.ts, crossesAs(nimType)):
        error("`" & name & "` parameter `" & param.name & "` is " &
          nimType.repr & " and its GARDEN_API row declares " & param.ts, impl)
    if not typeAgrees(declared.returns, crossesAs(formal[0])):
      error("`" & name & "` returns " & formal[0].repr & " and its " &
        "GARDEN_API row declares " & declared.returns, impl)
    result = quote do:
      `api`[`name`] = toJs(`impl`)

  proc buildGardenApi(): JsObject =
    result = newJsObject()

    result.install("isReady", proc(): bool = apiReady)
    result.install("onReady", proc(callback: proc()) =
      if apiReady: callback()
      else: readyCallbacks.add(callback))

    result.install("descriptor", proc(): JsObject = descriptorArray)
    let helpArray = newJsArray()
    for entry in HelpEntries:
      let item = newJsObject()
      item["key"] = toJs(cstring(entry.key))
      item["body"] = toJs(cstring(entry.body))
      helpArray.push(item)
    result.install("help", proc(): JsObject = helpArray)
    result.install("getParam", proc(id: cstring): float = getParamImpl($id))
    result.install("setParam", proc(id: cstring; value: float) =
      setParamImpl($id, value))
    result.install("commitParam", proc(id: cstring) = commitParamImpl($id))
    result.install("clampParam", proc(id: cstring; value: float): float =
      clampParamImpl($id, value))
    # An unknown id answers with the track's floor rather than throwing across the
    # boundary.
    result.install("paramValueAt", proc(id: cstring; position: float): float =
      let key = $id
      if key notin paramsById: return 0.0
      valueAt(paramsById[key], position))
    result.install("paramPositionOf", proc(id: cstring; value: float): float =
      let key = $id
      if key notin paramsById: return 0.0
      positionOf(paramsById[key], value))

    result.install("getTrails", proc(): bool = CONFIG.trails)
    result.install("setTrails", proc(enabled: bool) = setTrailsImpl(enabled))
    result.install("getCameraDrift", proc(): bool = CONFIG.cameraDrift)
    result.install("setCameraDrift", proc(enabled: bool) =
      setCameraDriftImpl(enabled))

    result.install("getForceModel", proc(): int = CONFIG.forceModel)
    result.install("setForceModel", proc(model: int) = setForceModelImpl(model))

    result.install("paletteSchemes", proc(): JsObject = paletteSchemeArray)
    result.install("getPaletteScheme", proc(): cstring =
      cstring(schemeId(paletteEditorState.scheme)))
    result.install("isPaletteCustom", proc(): bool = paletteEditorState.isCustom)
    result.install("setPaletteScheme", proc(id: cstring) =
      try:
        setPaletteSchemeImpl(parsePaletteScheme($id))
      except ValueError:
        consoleWarn(toJs("[gardenAPI] unknown palette scheme id: " & $id)))
    result.install("getClimateDrift", proc(): bool = CONFIG.climateDrift)
    result.install("setClimateDrift", proc(enabled: bool) =
      setClimateDriftImpl(enabled))
    result.install("climateParamIds", proc(): JsObject = climateParamIdArray)
    result.install("getForceWeather", proc(): bool = CONFIG.forceWeather)
    result.install("setForceWeather", proc(enabled: bool) =
      setForceWeatherImpl(enabled))
    result.install("forceWeatherParamIds", proc(): JsObject =
      forceWeatherParamIdArray)

    result.install("rdRegimes", proc(): JsObject = regimeArrayImpl())
    result.install("getRdRegime", proc(): cstring = cstring(activeRegimeImpl()))
    result.install("applyRdRegime", proc(id: cstring) = applyRegimeImpl($id))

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

    result.install("dormantParams", proc(): JsObject =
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

    result.install("dragOverlay", proc(id: cstring, active: bool) =
      if active:
        live_input.dragOverlayId = $id
      elif live_input.dragOverlayId == $id:
        live_input.dragOverlayId = "")

    result.install("matrix", proc(): Float32Array = buffers.matrix)
    result.install("matrixCellColor", proc(value: float): cstring =
      cstring(toHslaString(cellColorFromValue(clampMatrixValue(value)))))
    result.install("clampMatrixValue", proc(value: float): float =
      clampMatrixValue(value))
    result.install("matrixSpec", proc(): JsObject =
      let spec = newJsObject()
      spec["min"] = toJs(MATRIX_MIN_VALUE)
      spec["max"] = toJs(MATRIX_MAX_VALUE)
      spec["step"] = toJs(MATRIX_VALUE_STEP)
      spec["precision"] = toJs(MATRIX_VALUE_PRECISION)
      spec)
    result.install("matrixStride", proc(): int = SPECIES_COUNT_MAX)
    result.install("speciesColor", proc(index: int): cstring =
      var channels = newSeq[float](config.MAX_SPECIES * 3)
      for channelIndex in 0 ..< channels.len:
        channels[channelIndex] = COLORS[channelIndex]
      cstring(toRgbaString(speciesColorFromIndex(index, channels))))
    result.install("randomizeMatrix", proc() = randomizeMatrix())

    result.install("chemistry", proc(): Float32Array = config.SPECIES_CHEMISTRY)
    result.install("chemistryStride", proc(): int = SPECIES_CHEMISTRY_STRIDE)

    result.install("resetParticles", proc() = triggerParticleReinit())

    # Fire-and-forget: the seed lands on the next frame, and is a no-op outside RD.
    result.install("reseedField", proc() = triggerFieldReseed())

    # The world chooses the shape a body is born with.
    result.install("igniteBody", proc(x, y: float): bool =
      triggerIgnition(x, y))

    result.install("onStats", proc(callback: proc(stats: JsObject)) =
      statsCallbacks.add(callback))

    # Synchronous, returning no promise, so the panel never renders a listening
    # claim the boundary has already ended. The hooks are nil until audio_input's
    # module init runs, which app.nim's import order puts before any click.
    result.install("startListening", proc() =
      if not audioStartHook.isNil: audioStartHook())
    result.install("stopListening", proc() =
      if not audioStopHook.isNil: audioStopHook())
    result.install("onAudio", proc(callback: proc(sample: JsObject)): proc() =
      audioSubscriberSeq += 1
      let subscriberId = audioSubscriberSeq
      audioCallbacks.add((id: subscriberId, callback: callback))
      # A new subscriber sees the state at once.
      let openState =
        if audioCurrentStateHook.isNil: lsDisconnected else: audioCurrentStateHook()
      callback(buildAudioSample(openState, AudioFeatures(onset: Onset(fired: false))))
      proc() =
        var kept: seq[tuple[id: int, callback: proc(sample: JsObject)]] = @[]
        for entry in audioCallbacks:
          if entry.id != subscriberId:
            kept.add(entry)
        audioCallbacks = kept)
    result.install("audioSources", proc(): JsObject =
      if audioSourcesHook.isNil: newJsArray() else: audioSourcesHook())

    # Synchronous like the listen pair. The hooks are nil until
    # midi_input.wireMidiControl runs; with none registered the affordance reports
    # the state Nim names for a runtime without MIDI, so the panel renders a word it
    # never composed.
    result.install("connectMidi", proc() =
      if not midiConnectHook.isNil: midiConnectHook())
    result.install("disconnectMidi", proc() =
      if not midiDisconnectHook.isNil: midiDisconnectHook())
    result.install("midiState", proc(): cstring =
      if midiStateHook.isNil: cstring($msUnavailable)
      else: cstring($midiStateHook()))
    result.install("midiPorts", proc(): JsObject =
      let jsArray = newJsArray()
      if not midiPortsHook.isNil:
        for port in midiPortsHook():
          let entry = newJsObject()
          entry["id"] = toJs(cstring(port.id))
          entry["name"] = toJs(cstring(port.name))
          jsArray.push(entry)
      jsArray)

    result.install("mappingRows", proc(): JsObject = servedMappingRows())
    result.install("mappingSources", proc(): JsObject =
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
    result.install("mappingActions", proc(): JsObject =
      let jsArray = newJsArray()
      for actionId in ACTION_IDS:
        jsArray.push(toJs(cstring(actionId)))
      jsArray)
    result.install("defaultMappingRows", proc(): JsObject =
      documentRows(DEFAULT_MAPPING))
    result.install("setMappingRow", proc(index: int; row: JsObject): JsObject =
      let decoded = rowFromSpec(row)
      if not decoded.ok:
        return editOutcome((false, decoded.error))
      let verdict = matrix.setRow(index, decoded.row, paramsById)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result.install("addMappingRow", proc(row: JsObject): JsObject =
      let decoded = rowFromSpec(row)
      if not decoded.ok:
        return editOutcome((false, decoded.error))
      let verdict = matrix.addRow(decoded.row, paramsById)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result.install("removeMappingRow", proc(index: int): JsObject =
      let verdict = matrix.removeRow(index)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result.install("setMappingRank", proc(index, rank: int): JsObject =
      let verdict = matrix.setRank(index, rank, paramsById)
      if verdict.ok: mappingChanged()
      editOutcome(verdict))
    result.install("armLearn", proc(slot: JsObject) =
      let decoded = rowFromSpec(slot)
      if not decoded.ok:
        # Nothing to render a refusal on: an arming is a gesture, not an edit.
        consoleWarn(toJs("[gardenAPI] learn slot refused: " & decoded.error))
        return
      # The slot's source is empty until learn fills it, and an undeclared source
      # passes the relation check, so only the target is judged here.
      let verdict = validateRow(matrix, paramsById, decoded.row)
      if not verdict.ok:
        consoleWarn(toJs("[gardenAPI] learn slot refused: " & verdict.reason))
        return
      matrix.armLearn(decoded.row))
    result.install("cancelLearn", proc() = matrix.cancelLearn())
    result.install("learnState", proc(): JsObject =
      let served = newJsObject()
      let arming = learnState(matrix)
      served["armed"] = toJs(arming.armed)
      served["slot"] =
        if arming.armed: documentRows(@[arming.slot])[0] else: jsNull
      served)
    result.install("onMapping", proc(callback: proc(rows: JsObject)): proc() =
      mappingSubscriberSeq += 1
      let subscriberId = mappingSubscriberSeq
      mappingCallbacks.add((id: subscriberId, callback: callback))
      # A subscriber sees the mapping at once, so the editor renders from this one
      # channel.
      callback(servedMappingRows())
      proc() =
        var kept: seq[tuple[id: int, callback: proc(rows: JsObject)]] = @[]
        for entry in mappingCallbacks:
          if entry.id != subscriberId:
            kept.add(entry)
        mappingCallbacks = kept)
    result.install("matrixKeys", proc(): JsObject =
      let keys = newJsObject()
      keys["mapping"] = toJs(cstring(MAPPING_STORAGE_KEY))
      keys)
    result.install("exportMappingJson", proc(): cstring =
      cstring(toDocumentText(matrix.rows)))
    result.install("applyMappingJson", proc(jsonText: cstring): JsObject =
      # The same validate-first decode a load from storage runs. A refused document
      # leaves the mapping as it was; at startup, the shipped default.
      if not jsonParseable(jsonText):
        return editOutcome((false, "malformed JSON"))
      let loaded = parseDocument($jsonText, paramsById, matrix)
      if not loaded.ok:
        return editOutcome((false, loaded.error))
      matrix.setRows(loaded.rows)
      mappingChanged()
      editOutcome((true, "")))

    result.install("presetKeys", proc(): JsObject =
      let keys = newJsObject()
      keys["prefix"] = toJs(cstring(PRESET_KEY_PREFIX))
      keys["indexKey"] = toJs(cstring(PRESET_INDEX_KEY))
      keys["defaultName"] = toJs(cstring(DEFAULT_PRESET_NAME))
      keys)
    result.install("normalizePresetName", proc(raw: cstring): cstring =
      cstring(normalizePresetName($raw)))
    result.install("builtinPresets", proc(): JsObject = builtinPresetArray)
    result.install("exportPresetJson", proc(name: cstring): cstring =
      cstring(toJsonString(snapshotPreset($name))))
    result.install("exportPresetJsonPretty", proc(name: cstring): cstring =
      cstring(pretty(toJson(snapshotPreset($name)))))
    result.install("applyPresetJson", proc(jsonText: cstring): JsObject =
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

  static:
    doAssert uninstalled(installedMembers).len == 0,
      "buildGardenApi installs every member GARDEN_API declares; missing: " &
      $uninstalled(installedMembers)

  setGlobal("gardenAPI", buildGardenApi())
