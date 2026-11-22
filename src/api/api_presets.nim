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
    ## Wall-clock ISO-8601 timestamp for a preset's createdAt. preset.nim has
    ## no clock access (pure, no FFI) by design; this is the one place a
    ## real value gets stamped in.

  proc snapshotPreset*(name: string): Preset =
    ## Capture the STORED settings, attraction matrix, species chemistry, and
    ## species palette as a Preset named `name`, stamped with the current
    ## wall-clock time.
    ##
    ## Stored, not live: CONFIG carries what the frame runs, which is each
    ## derived parameter bounded by this world's ceiling and each modulated
    ## parameter mid-excursion. Saving that would bake a ceiling into the
    ## preset, so a preset saved in a narrow-kernel world came back weaker every
    ## time it was re-saved, and would export a knob's or a microphone's
    ## momentary lift as though the player had written it. `stored` is CONFIG's
    ## shape with the two stored records mirrored over it.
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
    ## Apply every field of `sourcePreset` onto the live simulation, walking
    ## presetApplySteps() in the fixed order that module documents and pins
    ## natively. Never persists anything — storage belongs to the UI side.
    for step in presetApplySteps():
      case step
      of pasSpeciesCount:
        # No re-init here: particleCount is the one step that triggers it,
        # after the matrix bookkeeping is already sized for the target.
        updateSimulation(proc(simState: var SimulationState) =
          simState.speciesCount = sourcePreset.settings.speciesCount)
        applySpeciesCountChange(sourcePreset.settings.speciesCount,
          randomizeNew = false)
      of pasParticleCount:
        # THE ALLOCATION CEILING APPLIES HERE. Slider bounds alone would let a
        # preset — hand-edited, or saved by a build with a different buffer
        # size — leave the world running above what this build's buffers can
        # hold, so the starter presets need no count clamp of their own.
        #
        # A full reinit rather than a resize: applying a preset is adopting a
        # different world, so there is no population the user expects to
        # survive it.
        let clampedCount =
          min(sourcePreset.settings.particleCount, PARTICLE_COUNT_MAX)
        updateSimulation(proc(simState: var SimulationState) =
          simState.particleCount = clampedCount)
        triggerParticleReinit()
      of pasMatrix:
        for matrixIdx in 0 ..< sourcePreset.matrix.len:
          buffers.matrix[matrixIdx] = sourcePreset.matrix[matrixIdx]
      of pasChemistry:
        # Already clamped per channel by validateChemistry, against the same
        # asymmetric bounds the secretion and tropism descriptors enforce on a
        # grid edit — so a hand-edited preset cannot put a secretion or tropism
        # into the uniform that the editor would refuse.
        for chemistryIdx in 0 ..< sourcePreset.chemistry.len:
          config.SPECIES_CHEMISTRY[chemistryIdx] =
            sourcePreset.chemistry[chemistryIdx]
      of pasPalette:
        for speciesIndex in 0 ..< sourcePreset.palette.len:
          let color = sourcePreset.palette[speciesIndex]
          COLORS[speciesIndex * 3] = color[0]
          COLORS[speciesIndex * 3 + 1] = color[1]
          COLORS[speciesIndex * 3 + 2] = color[2]
        # Mark COLORS externally set so the palette editor's next touch
        # cannot regenerate over the loaded colors (see applyPaletteToColors).
        paletteEditorState = paletteEditorState.withCustom()
      of pasScalars:
        var simState = currentSimulation
        var renderState = currentRender
        applySettings(sourcePreset.settings, simState, renderState)
        updateSimulation(proc(state: var SimulationState) = state = simState)
        updateRender(proc(state: var RenderState) = state = renderState)
      of pasUiRefresh:
        # Display refresh belongs to the Solid UI: the controller re-reads
        # everything through gardenAPI after a successful apply.
        discard

  # Complete, already-valid presets served as JSON strings and applied through
  # the ordinary applyPresetJson path — no separate apply route, no schema
  # variant, nothing for the panel to interpret. They never touch localStorage,
  # which is the whole separation from the user's saved presets: no key to
  # collide with, no write path to be overwritten through, and "cannot be
  # deleted" holds without any code enforcing it.

  let builtinPresetArray* = block:
    let jsArray = newJsArray()
    # Built FROM the regime table, not beside it: one set of coordinates, so a
    # starter and its slider notch cannot name the same point differently. The
    # feed and kill notches read the same table, so a starter lands on a tick.
    #
    # builtinRegimePreset reads regimeRow at RD_PATTERN_SCALE_DEFAULT, the
    # scale a starter ships at — not the raw RD_REGIMES row: Coral and Worms
    # drift at that scale (RD_REGIME_SCALE_ROWS), and the raw row would open
    # a different regime than the one it is named for.
    for regime in RD_REGIMES:
      let entry = newJsObject()
      entry["id"] = toJs(cstring("regime-" & regime.id))
      entry["label"] = toJs(cstring(regime.label))
      entry["json"] = toJs(cstring(toJsonString(builtinRegimePreset(
        regime.id, regime.label, RD_PATTERN_SCALE_DEFAULT))))
      jsArray.push(entry)
    jsArray
