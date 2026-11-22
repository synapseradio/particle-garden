# The parameters the panel reads and writes, the toggles and the regimes. Every
# write clamps against the descriptor table (control/param_descriptor.nim), the
# clamp authority, so no out-of-range value reaches CONFIG whatever the UI
# sends.

when defined(js):
  import std/tables
  # The parameter dispatch's build gate names the offending descriptor in its
  # message, so it needs a compile-time error built from a computed string;
  # the `{.error.}` pragma (https://nim-lang.org/docs/manual.html#pragmas-error-pragma)
  # takes a literal instead. `error` from std/macros
  # (https://nim-lang.org/docs/macros.html#error%2Cstring%2CNimNode) takes a
  # runtime-built string.
  from std/macros import error
  from std/jsffi import JsObject, toJs, `[]`, `[]=`

  from ../bindings/js_interop import newJsObject, newJsArray, push, consoleWarn,
    gaussian

  import ../world/config
  import ../world/config_ranges
  import ../runtime/buffers
  import ../runtime/canvas_input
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
    # The travel curve. The panel converts between position and
    # value through paramValueAt/paramPositionOf and computes no mapping.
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
    # The precondition line resolves from the registry, so the panel prints
    # text it never authored.
    result["dormantWhen"] = toJs(cstring(descriptor.dormantWhen))
    result["dormantLine"] = toJs(cstring(
      if descriptor.dormantWhen.len > 0:
        dormancyRegistry()[descriptor.dormantWhen].line
      else:
        ""))
    # Labelled positions worth stopping at. Empty for most parameters; the
    # panel renders whatever arrives and invents none of its own.
    let notchArray = newJsArray()
    for entry in descriptor.notches:
      let notchObj = newJsObject()
      notchObj["value"] = toJs(entry.value)
      notchObj["label"] = toJs(cstring(entry.label))
      notchArray.push(notchObj)
    result["notches"] = toJs(notchArray)
    # What bounds the value beyond the envelope above. Constant for all but one
    # of them; a derived bound carries the citation the live ceiling arrives
    # under on the stats push, and the reason the panel prints beside the
    # dormant region — the claim about the simulation belongs to the
    # simulation, so the panel restates neither it nor the number.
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
    # Cardinality. The panel branches on it to draw a grid row rather than a
    # slider, and only a per-species entry carries the slot that indexes a
    # species' stride — so the two shapes stay distinguishable on the TS side
    # without a second table to tell them apart.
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
    ## Clamp a value against its descriptor's range without writing it. The
    ## per-species grid needs this because it writes cells of the live
    ## chemistry array by reference rather than through setParam, and a cell
    ## must still be bounded by the table. An unknown id returns the value
    ## untouched and warns: the panel builds its inputs from the served
    ## descriptors, so an unknown id means the two sides have drifted rather
    ## than that a user typed something odd.
    if id notin paramsById:
      consoleWarn(toJs("[gardenAPI] unknown param id: " & id))
      return value
    clampParamValue(paramsById[id], value)

  # Session-only UI state, deliberately not part of SimConfig or the preset
  # store (see palette_state.nim). Changing any knob regenerates the six
  # species colors into COLORS in place; webgpu_render repacks COLORS into
  # the GPU colors uniform every frame, so no explicit upload is needed.

  var paletteEditorState* = initPaletteEditorState()

  proc applyPaletteToColors() =
    ## Regenerate species colors from paletteEditorState into COLORS.
    ## Inert while the state is custom (a preset load set COLORS directly):
    ## regenerating would clobber the loaded colors, so the saturation/
    ## lightness knobs stay inert until a scheme is explicitly chosen.
    if paletteEditorState.isCustom:
      return
    let flatPalette = flatPaletteFor(paletteEditorState)
    for colorIndex in 0 ..< flatPalette.len:
      COLORS[colorIndex] = flatPalette[colorIndex]

  proc setPaletteSchemeImpl*(scheme: PaletteScheme) =
    ## An explicit scheme pick clears the custom flag — it is the intended
    ## overwrite of preset-loaded colors.
    paletteEditorState = paletteEditorState.withScheme(scheme)
    applyPaletteToColors()

  # The species count the matrix bookkeeping last saw; lets a grow
  # distinguish newly exposed cells from established ones.
  var lastSpeciesCount = CONFIG.speciesCount

  proc randomizeMatrix*() =
    ## Randomize all active matrix cells with the bell-curve rule sampler
    ## (gaussian draws scaled by CONFIG.ruleWildness, rejection-sampled
    ## into [MATRIX_MIN_VALUE, MATRIX_MAX_VALUE] by matrix_state.sampleRuleValue).
    let activeSpecies = CONFIG.speciesCount
    for row in 0 ..< activeSpecies:
      for col in 0 ..< activeSpecies:
        buffers.matrix[matrixIndex(row, col)] =
          sampleRuleValue(CONFIG.ruleWildness, gaussian)

  proc applySpeciesCountChange*(newCount: int; randomizeNew: bool) =
    ## React to a species-count change: a grow randomizes only the newly
    ## exposed matrix band (when randomizeNew); hidden values persist in the
    ## buffer through a shrink and reappear on re-grow.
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
    ## Apply a new particle count while the world keeps running. See
    ## app.resizeParticles for what survives.
    if not canvas_input.onResizeParticles.isNil:
      canvas_input.onResizeParticles()

  proc triggerFieldReseed*() =
    if not canvas_input.onReseedField.isNil:
      canvas_input.onReseedField()

  proc triggerIgnition*(atX, atY: float): bool =
    ## A body at a world point. False before app.nim wires the hook, which is
    ## the same answer a full table gives: no body was lit.
    if canvas_input.onIgniteBody.isNil: false
    else: canvas_input.onIgniteBody(atX, atY)

  proc setTrailsImpl*(enabled: bool) =
    ## Delegates to render_state.withTrails, which is where the "a toggle must
    ## do something" rule lives and where it is natively tested.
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
    ## The species slider's full release behavior: clamp, update the typed
    ## state, resize the matrix bookkeeping, then re-initialize particles.
    let clamped = clampParamValue(paramsById["speciesCount"], count.float).int
    updateSimulation(proc(simState: var SimulationState) =
      simState.speciesCount = clamped)
    applySpeciesCountChange(clamped, randomizeNew)
    triggerParticleReinit()

  const ReadElsewhere = ["paletteSaturation", "paletteLightness", "cameraZoom"]
    ## The ids whose answer lives outside the two state records. getParamImpl
    ## serves each with its own arm and the gate below exempts exactly these, so
    ## an id drops out of the generated read only by being named here.

  proc getParamImpl*(id: string): float =
    case id
    of "paletteSaturation": return paletteEditorState.saturation
    of "paletteLightness": return paletteEditorState.lightness
    of "cameraZoom":
      # Read back from the live camera, not from CONFIG — it is not there. The
      # panel needs this so the slider tracks a zoom the WHEEL performed.
      if canvas_input.cameraGetter.isNil: return CAMERA_DEFAULT_ZOOM.float
      return canvas_input.cameraGetter().zoom.float
    else: discard

    if id in paramsById:
      # The STORED value, from the record its store routes to. CONFIG carries
      # the effective one a ceiling or a live excursion already moved, so a read
      # of the mirror would report that motion as what the player chose.
      let stored = storedParamValue(currentSimulation, currentRender,
        paramsById[id])
      if stored.found:
        return stored.value
    consoleWarn(toJs("[gardenAPI] unknown param id: " & id))
    0.0

  static:
    # THE READ GATE, the counterpart of the write gate below. Every descriptor
    # the scalar path serves must be answerable out of the store it routes to:
    # a readable field of that record, or an arm in getParamImpl named in
    # ReadElsewhere. Without it a descriptor naming no field of its store
    # builds green and writes correctly while getParam answers 0.0 forever.
    #
    # Per-species chemistry is excluded rather than exempted: those descriptors
    # carry one value per species in a live array, so getParam has no single
    # number to answer with and the panel reads the cells directly.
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

    # ReadElsewhere earns its exemptions or loses them. Without this an id that
    # left the descriptor set would keep an arm nobody reaches, and the next
    # descriptor to reuse that id would inherit a silent exemption from the
    # walk above.
    for exempt in ReadElsewhere:
      var named = false
      for descriptor in buildParamDescriptors():
        if descriptor.id == exempt:
          named = true
      if not named:
        error("[gardenAPI] ReadElsewhere names \"" & exempt &
          "\", which no descriptor declares; drop it and its getParamImpl arm")

  static:
    # Every descriptor that routes to a state record is written into a
    # throwaway copy of that record here, at compile time, through the same
    # walk setParamImpl runs. An id that names no assignable field of its
    # store fails the build instead of clamping a value and writing it
    # nowhere while reporting success. The id inside the error is what to
    # search for in control/param_descriptor.nim.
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
        # The two arms below are written against these ids by name, because
        # neither is a field assignment. A third palette knob has to decide what
        # it writes, so it stops the build here rather than reaching an arm that
        # does not know it exists.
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
        # Deliberately unrouted: the panel writes these cells into the live
        # chemistry array by reference, and setParamImpl says so below.
        discard

  proc setParamImpl*(id: string; rawValue: float) =
    ## Clamp against the descriptor, then route by the descriptor's STORE.
    ##
    ## The two stores that write a typed state record dispatch through
    ## control/param_fields' assignParamField, so a parameter whose id is its
    ## field name needs nothing written here; the two that write something else
    ## keep an arm each.
    ## The static block above is what makes the field walk safe to ignore the
    ## result of: it proves at compile time that every routed id lands.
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
      # Not a field assignment: these write the palette EDITOR state, and the
      # species colours have to be regenerated from it afterwards.
      if id == "paletteSaturation":
        paletteEditorState.saturation = value
      else:
        # Lightness, and the gate above is what makes that exhaustive.
        paletteEditorState.lightness = value
      applyPaletteToColors()
    of psCamera:
      # Writes the live view, never CONFIG. Reached through a hook because
      # webgpu_render sits a layer above this file in app.nim's import order,
      # the same wiring canvas_input's wheel and key handlers use. Nil until
      # app.nim wires it, so a write arriving before the render pipeline
      # initializes is dropped rather than crashing.
      #
      # Reuses canvas_input's camera hooks rather than declaring a second pair:
      # webgpu_render sits a layer above both files, and one wiring point means
      # the slider and the wheel cannot end up pointed at different cameras.
      if not canvas_input.cameraGetter.isNil and
          not canvas_input.cameraSetter.isNil:
        let current = canvas_input.cameraGetter()
        # Anchored at the view CENTRE, like the +/- keys and unlike the wheel.
        # A slider has no cursor position to zoom toward.
        canvas_input.setCameraFromUser(current.zoomedAt(
          clampZoom(value.float32, CAMERA_ZOOM_MIN.float32,
            CAMERA_ZOOM_MAX.float32),
          0.0'f32, 0.0'f32,
          float32(config.WORLD_W), float32(config.WORLD_H)))
    of psSpeciesChemistry:
      # The per-species columns, whose cells the panel writes into the live
      # chemistry array by reference. Silence would read as a dead control, so
      # name the path the caller wanted instead.
      consoleWarn(toJs("[gardenAPI] setParam does not route " & id &
        "; per-species values are written through chemistry()"))

  proc setBloomStrength*(strength: float) =
    ## The bloom strength, clamped as the slider clamps it.
    setParamImpl("bloomIntensity", strength)

  # The named regimes, and what selecting one does. A regime is a POINT in the
  # feed/kill plane, so both axes move together — a notch on one axis alone
  # does not locate one.
  proc regimeArrayImpl*(): JsObject =
    ## Built fresh per call, not cached: regimeRow reads the LIVE Pattern
    ## Scale, so a regime whose scale-1 coordinates drift (Coral, Worms)
    ## must serve the row that restores it at whatever scale is live now.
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

  # The ids the weather writes, served so the panel derives them instead of
  # keeping its own copy. Built once: the list is a constant.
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
    ## Set feed and kill to a named regime's coordinates, through the ordinary
    ## descriptor-clamped setParam path so the sliders read back what landed.
    ##
    ## THE DEPOSIT FLOOR. Two regimes (Worms, Coral) do not ignite at the
    ## default deposit at all — measured in tests/test_field_core.nim and
    ## recorded at RD_REGIMES — so setting only feed and kill would leave the
    ## field blank and the button looking broken. Their `minDeposit` is applied
    ## as a FLOOR, never a set: a user who has deliberately raised the deposit
    ## keeps their value, and a regime that ignites at the default (minDeposit
    ## 0) never touches it.
    for regime in RD_REGIMES:
      if regime.id == id:
        # regimeRow, not the scale-1 regime above: it exists only to
        # validate the id before this reads the row that restores it at the
        # live Pattern Scale.
        let row = regimeRow(id, CONFIG.rdPatternScale)
        setParamImpl("rdFeed", row.feed)
        setParamImpl("rdKill", row.kill)
        if row.minDeposit > CONFIG.rdDeposit:
          setParamImpl("rdDeposit", row.minDeposit)
        return
    consoleWarn(toJs("[gardenAPI] unknown regime id: " & id))

  proc activeRegimeImpl*(): string =
    ## The regime whose coordinates the current feed and kill both match, or
    ## "" between regimes. Compared at slider precision rather than exactly:
    ## the value that came back from setParam is what the slider holds, and
    ## asking for bit equality against the table would leave every button
    ## unlit.
    const REGIME_EPSILON = 1e-6
    for regime in RD_REGIMES:
      if abs(CONFIG.rdFeed - regime.feed) < REGIME_EPSILON and
          abs(CONFIG.rdKill - regime.kill) < REGIME_EPSILON:
        return regime.id
    ""

  proc commitParamImpl*(id: string) =
    ## The slider-release side effect (the DOM "change" event): only the two
    ## count parameters carry one — everything else applies fully on set.
    ##
    ## The particle count RESIZES rather than reinitializes: dragging it does
    ## not destroy the world it is adjusting. The species count still
    ## reinitializes, and that asymmetry is real rather than an oversight —
    ## changing how many species exist changes what every particle's species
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
