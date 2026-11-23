# Preset snapshot and apply against the live world, and the built-in presets.
# The panel owns localStorage I/O under preset_store_core's keys.

when defined(js):
  from std/jsffi import toJs, `[]=`

  from ../bindings/js_interop import newJsObject, newJsArray, push
  from ../bindings/typed_arrays import `[]`, `[]=`

  import ../world/config
  import ../world/config_ranges
  import ../runtime/buffers
  import ../world/preset
  import ../world/preset_bridge
  import ../world/preset_store_core
  import ../world/palette_state
  import ../control/sim_config
  import api_state
  import api_params

  proc isoTimestampNow(): cstring {.importjs: "new Date().toISOString()".}
    ## preset.nim is pure and has no clock; this stamps createdAt.

  proc snapshotPreset*(name: string): Preset =
    ## Capture the stored settings, matrix, chemistry and palette. Stored, not live:
    ## CONFIG carries ceiling-bounded and mid-excursion values, and saving those
    ## would bake a ceiling into the preset and export a momentary lift as the
    ## player's choice.
    var stored = CONFIG[]
    mirrorInto(currentSimulation, stored)
    mirrorInto(currentRender, stored)
    let settings = settingsOf(stored)

    var matrixSnapshot: Matrix
    for matrixIdx in 0 ..< preset.MATRIX_LEN:
      matrixSnapshot[matrixIdx] = buffers.matrix[matrixIdx]

    var chemistrySnapshot: preset.Chemistry
    for chemistryIdx in 0 ..< preset.CHEMISTRY_LEN:
      chemistrySnapshot[chemistryIdx] = config.SPECIES_CHEMISTRY[chemistryIdx]

    var paletteSnapshot: Palette
    for speciesIndex in 0 ..< preset.MAX_SPECIES:
      paletteSnapshot[speciesIndex] = [
        COLORS[speciesIndex * 3],
        COLORS[speciesIndex * 3 + 1],
        COLORS[speciesIndex * 3 + 2]
      ]

    Preset(
      schemaVersion: preset.CURRENT_SCHEMA_VERSION,
      name: name,
      createdAt: $isoTimestampNow(),
      settings: settings,
      matrix: matrixSnapshot,
      chemistry: chemistrySnapshot,
      palette: paletteSnapshot
    )

  proc applyPresetImpl*(sourcePreset: Preset) =
    ## Walks presetApplySteps() in its fixed order. Never persists; storage belongs
    ## to the UI.
    for step in presetApplySteps():
      case step
      of pasSpeciesCount:
        # No re-init here: particleCount triggers it, after the matrix bookkeeping is
        # sized.
        updateSimulation(proc(simState: var SimulationState) =
          simState.speciesCount = sourcePreset.settings.speciesCount)
        applySpeciesCountChange(sourcePreset.settings.speciesCount,
          randomizeNew = false)
      of pasParticleCount:
        # THE ALLOCATION CEILING APPLIES HERE: a hand-edited preset, or one saved by a
        # build with a different buffer size, could otherwise run above this build's
        # buffers. A full reinit, not a resize: applying a preset adopts a different
        # world.
        let clampedCount =
          min(sourcePreset.settings.particleCount, PARTICLE_COUNT_MAX)
        updateSimulation(proc(simState: var SimulationState) =
          simState.particleCount = clampedCount)
        triggerParticleReinit()
      of pasMatrix:
        for matrixIdx in 0 ..< sourcePreset.matrix.len:
          buffers.matrix[matrixIdx] = sourcePreset.matrix[matrixIdx]
      of pasChemistry:
        # Already clamped per channel by validateChemistry against the bounds the grid
        # edit enforces.
        for chemistryIdx in 0 ..< sourcePreset.chemistry.len:
          config.SPECIES_CHEMISTRY[chemistryIdx] =
            sourcePreset.chemistry[chemistryIdx]
      of pasPalette:
        for speciesIndex in 0 ..< sourcePreset.palette.len:
          let color = sourcePreset.palette[speciesIndex]
          COLORS[speciesIndex * 3] = color[0]
          COLORS[speciesIndex * 3 + 1] = color[1]
          COLORS[speciesIndex * 3 + 2] = color[2]
        # Marks COLORS externally set so the palette editor cannot regenerate over
        # them.
        paletteEditorState = paletteEditorState.withCustom()
      of pasScalars:
        var simState = currentSimulation
        var renderState = currentRender
        applySettings(sourcePreset.settings, simState, renderState)
        updateSimulation(proc(state: var SimulationState) = state = simState)
        updateRender(proc(state: var RenderState) = state = renderState)
      of pasUiRefresh:
        # The UI re-reads through gardenAPI after an apply.
        discard

  # Complete JSON presets applied through applyPresetJson. They never touch
  # localStorage, so no key collides and none can be deleted or overwritten.

  let builtinPresetArray* = block:
    let jsArray = newJsArray()
    # Built from the regime table so a starter and its slider notch name the same
    # point. builtinRegimePreset reads regimeRow at RD_PATTERN_SCALE_DEFAULT, the
    # scale a starter ships at: Coral and Worms drift there (RD_REGIME_SCALE_ROWS)
    # and the raw row would open a different regime.
    for regime in RD_REGIMES:
      let entry = newJsObject()
      entry["id"] = toJs(cstring("regime-" & regime.id))
      entry["label"] = toJs(cstring(regime.label))
      entry["json"] = toJs(cstring(toJsonString(builtinRegimePreset(
        regime.id, regime.label, RD_PATTERN_SCALE_DEFAULT))))
      jsArray.push(entry)
    jsArray
