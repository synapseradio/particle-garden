# The parameters, toggles and regimes the panel reads and writes. Every write
# clamps against the descriptor table (control/param_descriptor.nim).

when defined(js):
  import std/tables
  # The parameter dispatch's build gate names the offending descriptor in its
  # `error` from std/macros takes the runtime-built string the build gates need to
  # name the offending descriptor; the `{.error.}` pragma takes a literal
  # (https://nim-lang.org/docs/macros.html#error%2Cstring%2CNimNode).
  from std/macros import error
  from std/jsffi import JsObject, toJs, `[]`, `[]=`

  from ../bindings/js_interop import newJsObject, newJsArray, push, consoleWarn,
    gaussian

  import ../world/config
  import ../world/config_ranges
  import ../runtime/buffers
  import ../runtime/canvas_input
  from ../runtime/webgpu_compute import igniteBody, requestFieldSeed
  from ../runtime/webgpu_render import camera, cameraSeeded
  import ../core/camera_core
  import ../world/climate_core
  import ../control/dormancy
  import ../control/param_descriptor
  import ../control/param_fields
  import ../control/slider_curve
  import ../world/matrix_state
  import ../world/palette_state
  import ../control/sim_config
  import api_state

  let paramDescriptors* = buildParamDescriptors()

  let paramsById*: Table[string, ParamDescriptor] = block:
    var lookup = initTable[string, ParamDescriptor]()
    for descriptor in paramDescriptors:
      lookup[descriptor.id] = descriptor
    lookup

  proc storeName(store: ParamStore): cstring =
    case store
    of psSimulation: cstring"sim"
    of psRender: cstring"render"
    of psPalette: cstring"palette"
    of psSpeciesChemistry: cstring"chemistry"
    of psCamera: cstring"camera"

  proc descriptorToJs(descriptor: ParamDescriptor): JsObject =
    result = newJsObject()
    result["id"] = toJs(cstring(descriptor.id))
    result["label"] = toJs(cstring(descriptor.label))
    result["group"] = toJs(cstring(descriptor.group))
    result["kind"] = toJs(
      if descriptor.kind == pkInt: cstring"int" else: cstring"float")
    result["min"] = toJs(descriptor.minValue)
    result["max"] = toJs(descriptor.maxValue)
    result["step"] = toJs(descriptor.step)
    result["precision"] = toJs(descriptor.precision)
    result["curve"] = toJs(
      case descriptor.curve
      of cLinear: cstring"linear"
      of cLog: cstring"log"
      of cPower: cstring"power")
    result["curveExponent"] = toJs(descriptor.curveExponent)
    result["positionStep"] = toJs(positionStep(descriptor))
    result["defaultValue"] = toJs(descriptor.defaultValue)
    result["store"] = toJs(storeName(descriptor.store))
    result["reinitOnCommit"] = toJs(descriptor.reinitOnCommit)
    result["hint"] = toJs(cstring(descriptor.hint))
    result["horizon"] = toJs(
      case descriptor.horizon
      of rhInstant: cstring"instant"
      of rhSettling: cstring"settling"
      of rhStructural: cstring"structural")
    result["horizonReview"] = toJs(descriptor.horizonReview)
    result["dormantWhen"] = toJs(cstring(descriptor.dormantWhen))
    result["dormantLine"] = toJs(cstring(
      if descriptor.dormantWhen.len > 0:
        dormancyRegistry()[descriptor.dormantWhen].line
      else:
        ""))
    let notchArray = newJsArray()
    for entry in descriptor.notches:
      let notchObj = newJsObject()
      notchObj["value"] = toJs(entry.value)
      notchObj["label"] = toJs(cstring(entry.label))
      notchArray.push(notchObj)
    result["notches"] = toJs(notchArray)
    # A derived bound carries the ceiling id and reason the panel prints.
    let boundObj = newJsObject()
    case descriptor.bound.kind
    of bConstant:
      boundObj["kind"] = toJs(cstring"constant")
    of bDerived:
      boundObj["kind"] = toJs(cstring"derived")
      boundObj["ceilingId"] =
        toJs(cstring(ceilingName(descriptor.bound.ceilingId)))
      boundObj["reason"] =
        toJs(cstring(ceilingReason(descriptor.bound.ceilingId)))
    result["bound"] = toJs(boundObj)
    case descriptor.arity
    of paScalar:
      result["arity"] = toJs(cstring"scalar")
    of paPerSpecies:
      result["arity"] = toJs(cstring"perSpecies")
      result["slot"] = toJs(descriptor.slot)

  let descriptorArray* = block:
    let jsArray = newJsArray()
    for descriptor in paramDescriptors:
      jsArray.push(descriptorToJs(descriptor))
    jsArray

  proc clampParamImpl*(id: string; value: float): float =
    ## Clamp without writing: the per-species grid writes live chemistry cells by
    ## reference. An unknown id returns the value untouched and warns.
    if id notin paramsById:
      consoleWarn(toJs("[gardenAPI] unknown param id: " & id))
      return value
    clampParamValue(paramsById[id], value)

  # Session-only UI state, outside SimConfig and the preset store. webgpu_render
  # repacks COLORS into the GPU uniform every frame.

  var paletteEditorState* = initPaletteEditorState()

  proc applyPaletteToColors() =
    ## Inert while the state is custom: regenerating would clobber preset-loaded
    ## colors.
    if paletteEditorState.isCustom:
      return
    let flatPalette = flatPaletteFor(paletteEditorState)
    for colorIndex in 0 ..< flatPalette.len:
      COLORS[colorIndex] = flatPalette[colorIndex]

  proc setPaletteSchemeImpl*(scheme: PaletteScheme) =
    ## An explicit scheme pick clears the custom flag, the intended overwrite of
    ## preset-loaded colors.
    paletteEditorState = paletteEditorState.withScheme(scheme)
    applyPaletteToColors()

  var lastSpeciesCount = CONFIG.speciesCount

  proc randomizeMatrix*() =
    let activeSpecies = CONFIG.speciesCount
    for row in 0 ..< activeSpecies:
      for col in 0 ..< activeSpecies:
        buffers.matrix[matrixIndex(row, col)] =
          sampleRuleValue(CONFIG.ruleWildness, gaussian)

  proc applySpeciesCountChange*(newCount: int; randomizeNew: bool) =
    ## A grow randomizes only the newly exposed band; hidden values persist through
    ## a shrink.
    let exposed = newlyExposedCells(lastSpeciesCount, newCount)
    lastSpeciesCount = newCount
    if randomizeNew:
      for cell in exposed:
        buffers.matrix[matrixIndex(cell.row, cell.col)] =
          sampleRuleValue(CONFIG.ruleWildness, gaussian)

  proc triggerParticleReinit*() =
    if not canvas_input.onInitParticles.isNil:
      canvas_input.onInitParticles()

  proc triggerParticleResize() =
    if not canvas_input.onResizeParticles.isNil:
      canvas_input.onResizeParticles()

  proc triggerFieldReseed*() =
    requestFieldSeed()

  proc triggerIgnition*(atX, atY: float): bool =
    ## A body at a world point; false when the body table is full.
    igniteBody(atX, atY)

  proc setTrailsImpl*(enabled: bool) =
    updateRender(proc(renderState: var RenderState) =
      renderState = renderState.withTrails(enabled))

  proc toggleBloomImpl*() =
    updateRender(proc(renderState: var RenderState) =
      renderState.bloomIntensity =
        bloomSwitch.toggled(renderState.bloomIntensity))

  proc setForceModelImpl*(model: int) =
    updateSimulation(proc(simState: var SimulationState) =
      simState.forceModel = clamp(model, 0, 1))

  proc setClimateDriftImpl*(enabled: bool) =
    updateSimulation(proc(simState: var SimulationState) =
      simState.climateDrift = enabled)

  proc setCameraDriftImpl*(enabled: bool) =
    updateRender(proc(renderState: var RenderState) =
      renderState.cameraDrift = enabled)

  proc setForceWeatherImpl*(enabled: bool) =
    updateSimulation(proc(simState: var SimulationState) =
      simState.forceWeather = enabled)

  proc setSpeciesCountImpl(count: int; randomizeNew: bool) =
    let clamped = clampParamValue(paramsById["speciesCount"], count.float).int
    updateSimulation(proc(simState: var SimulationState) =
      simState.speciesCount = clamped)
    applySpeciesCountChange(clamped, randomizeNew)
    triggerParticleReinit()

  const ReadElsewhere = ["paletteSaturation", "paletteLightness", "cameraZoom"]
    ## Ids answered outside the two state records; the read gate exempts exactly
    ## these.

  proc getParamImpl*(id: string): float =
    case id
    of "paletteSaturation": return paletteEditorState.saturation
    of "paletteLightness": return paletteEditorState.lightness
    of "cameraZoom":
      # Read from the live camera, not CONFIG. The panel reads every parameter at
      # mount, before the render pipeline seeds the camera.
      if not webgpu_render.cameraSeeded(): return CAMERA_DEFAULT_ZOOM.float
      return webgpu_render.camera().zoom.float
    else: discard

    if id in paramsById:
      # The stored value: CONFIG carries the effective one a ceiling or excursion
      # already moved.
      let stored = storedParamValue(currentSimulation, currentRender,
        paramsById[id])
      if stored.found:
        return stored.value
    consoleWarn(toJs("[gardenAPI] unknown param id: " & id))
    0.0

  static:
    # THE READ GATE, the counterpart of the write gate below. Every descriptor the
    # scalar path serves must be readable from its store or named in ReadElsewhere,
    # else getParam answers 0.0 forever. Per-species chemistry has no single number
    # to answer with.
    let simProbe = initSimulationState()
    let renderProbe = initRenderState()
    for descriptor in buildParamDescriptors():
      var probeValue = 0.0
      case descriptor.store
      of psSimulation:
        if not readParamField(simProbe, descriptor.id, probeValue):
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to psSimulation but names no readable field of " &
            "SimulationState, so getParam would answer 0.0 for it")
      of psRender:
        if not readParamField(renderProbe, descriptor.id, probeValue):
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to psRender but names no readable field of " &
            "RenderState, so getParam would answer 0.0 for it")
      of psPalette, psCamera:
        if descriptor.id notin ReadElsewhere:
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to " & $descriptor.store & ", whose values live " &
            "outside both records; give it a getParamImpl arm and name it in " &
            "ReadElsewhere")
      of psSpeciesChemistry:
        discard

    # An exemption whose descriptor left would let a reused id inherit it silently.
    for exempt in ReadElsewhere:
      var named = false
      for descriptor in buildParamDescriptors():
        if descriptor.id == exempt:
          named = true
      if not named:
        error("[gardenAPI] ReadElsewhere names \"" & exempt &
          "\", which no descriptor declares; drop it and its getParamImpl arm")

  static:
    # Writes each routed descriptor into a throwaway record through setParamImpl's
    # walk, so an id naming no assignable field fails the build instead of writing
    # nowhere. Search the id in control/param_descriptor.nim.
    var simProbe = initSimulationState()
    var renderProbe = initRenderState()
    for descriptor in buildParamDescriptors():
      case descriptor.store
      of psSimulation:
        if not assignParamField(simProbe, descriptor.id,
            descriptor.defaultValue):
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to psSimulation but names no assignable field of " &
            "SimulationState")
      of psRender:
        if not assignParamField(renderProbe, descriptor.id,
            descriptor.defaultValue):
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to psRender but names no assignable field of " &
            "RenderState")
      of psPalette:
        # These arms are written by id, not field assignment; a third palette knob
        # stops the build here.
        if descriptor.id notin ["paletteSaturation", "paletteLightness"]:
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to psPalette, which setParamImpl serves with one arm " &
            "per id; give it an arm")
      of psCamera:
        if descriptor.id != "cameraZoom":
          error("[gardenAPI] descriptor \"" & descriptor.id &
            "\" routes to psCamera, which setParamImpl serves with one arm " &
            "per id; give it an arm")
      of psSpeciesChemistry:
        # The panel writes these cells into the live chemistry array by reference.
        discard

  proc setParamImpl*(id: string; rawValue: float) =
    ## Clamp against the descriptor, then route by its store. The static block above
    ## proves every routed id lands, so the field walk discards its result.
    if id notin paramsById:
      consoleWarn(toJs("[gardenAPI] unknown param id: " & id))
      return
    let descriptor = paramsById[id]
    let value = clampParamValue(descriptor, rawValue)
    case descriptor.store
    of psSimulation:
      updateSimulation(proc(simState: var SimulationState) =
        discard assignParamField(simState, id, value))
    of psRender:
      updateRender(proc(renderState: var RenderState) =
        discard assignParamField(renderState, id, value))
    of psPalette:
      if id == "paletteSaturation":
        paletteEditorState.saturation = value
      else:
        paletteEditorState.lightness = value
      applyPaletteToColors()
    of psCamera:
      # Writes the live view, never CONFIG. A write before the render pipeline seeds
      # the camera is dropped, since the seed would overwrite it.
      if webgpu_render.cameraSeeded():
        let current = webgpu_render.camera()
        # Anchored at the view centre like the +/- keys; a slider has no cursor.
        canvas_input.setCameraFromUser(current.zoomedAt(
          clampZoom(value.float32, CAMERA_ZOOM_MIN.float32,
            CAMERA_ZOOM_MAX.float32),
          0.0'f32, 0.0'f32,
          float32(config.WORLD_W), float32(config.WORLD_H)))
    of psSpeciesChemistry:
      # Silence would read as a dead control, so name the path the caller wanted.
      consoleWarn(toJs("[gardenAPI] setParam does not route " & id &
        "; per-species values are written through chemistry()"))

  proc setBloomStrength*(strength: float) =
    setParamImpl("bloomIntensity", strength)

  # A regime is a point in the feed/kill plane, so both axes move together.
  proc regimeArrayImpl*(): JsObject =
    ## Built per call: regimeRow reads the live Pattern Scale, so regimes whose
    ## scale-1 coordinates drift (Coral, Worms) restore at the current scale.
    let jsArray = newJsArray()
    for regime in RD_REGIMES:
      let row = regimeRow(regime.id, CONFIG.rdPatternScale)
      let entry = newJsObject()
      entry["id"] = toJs(cstring(regime.id))
      entry["label"] = toJs(cstring(regime.label))
      entry["feed"] = toJs(row.feed)
      entry["kill"] = toJs(row.kill)
      entry["minDeposit"] = toJs(row.minDeposit)
      jsArray.push(entry)
    jsArray

  let climateParamIdArray* = block:
    let jsArray = newJsArray()
    for axis in ClimateAxis:
      jsArray.push(toJs(cstring(CLIMATE_PARAM_IDS[axis])))
    jsArray

  let forceWeatherParamIdArray* = block:
    let jsArray = newJsArray()
    for axis in ForceAxis:
      jsArray.push(toJs(cstring(FORCE_WEATHER_PARAM_IDS[axis])))
    jsArray

  proc applyRegimeImpl*(id: string) =
    ## Sets feed and kill through setParam so sliders read back what landed. Worms
    ## and Coral do not ignite at the default deposit (tests/test_field_core.nim), so
    ## their minDeposit applies as a floor, never a set.
    for regime in RD_REGIMES:
      if regime.id == id:
        # regimeRow restores the regime at the live Pattern Scale; the loop only
        # validates the id.
        let row = regimeRow(id, CONFIG.rdPatternScale)
        setParamImpl("rdFeed", row.feed)
        setParamImpl("rdKill", row.kill)
        if row.minDeposit > CONFIG.rdDeposit:
          setParamImpl("rdDeposit", row.minDeposit)
        return
    consoleWarn(toJs("[gardenAPI] unknown regime id: " & id))

  proc activeRegimeImpl*(): string =
    ## Compared at slider precision: setParam returns what the slider holds, and bit
    ## equality would leave every button unlit.
    const REGIME_EPSILON = 1e-6
    for regime in RD_REGIMES:
      if abs(CONFIG.rdFeed - regime.feed) < REGIME_EPSILON and
          abs(CONFIG.rdKill - regime.kill) < REGIME_EPSILON:
        return regime.id
    ""

  proc commitParamImpl*(id: string) =
    ## Slider-release side effect; only the two counts carry one. The particle count
    ## resizes so dragging does not destroy the world; the species count reinitializes
    ## because changing it changes what every particle's species index means.
    ## index means, so there is no population to preserve.
    case id
    of "particleCount": triggerParticleResize()
    of "speciesCount": setSpeciesCountImpl(CONFIG.speciesCount,
      randomizeNew = true)
    else: discard

  proc paletteSchemeLabel(scheme: PaletteScheme): string =
    case scheme
    of psOpenColor: "Open Color"
    of psGolden: "Golden"
    of psSpectrum: "Spectrum"
    of psWarm: "Warm"
    of psCool: "Cool"

  let paletteSchemeArray* = block:
    let jsArray = newJsArray()
    for scheme in [psOpenColor, psGolden, psSpectrum, psWarm, psCool]:
      let entry = newJsObject()
      entry["id"] = toJs(cstring(schemeId(scheme)))
      entry["label"] = toJs(cstring(paletteSchemeLabel(scheme)))
      jsArray.push(entry)
    jsArray
