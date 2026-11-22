# The typed state records and their mirror into CONFIG, the flat record the GPU
# hot paths read every frame. Every write stores the record and mirrors it in
# the same tick, never on a subscription: a subscription flushes on a microtask
# and lets a frame run against a stale CONFIG.

when defined(js):
  from std/macros import error

  import ../world/config
  import ../control/param_descriptor
  import ../control/sim_config

  var currentSimulation* = initSimulationState()
  var currentRender* = initRenderState()
  var bloomSwitch* = initBloomSwitch()

  proc mirrorInto*[S, T](source: S; target: var T) =
    ## Write every field of `source` into the field of `target` carrying the
    ## same name and type.
    ##
    ## `fieldPairs` unrolls at compile time, so this compiles to the flat list
    ## of assignments it replaces. What it removes is the list: a field added to
    ## a state record mirrors itself, and one that finds no counterpart fails
    ## the build at the gate below rather than reaching the GPU as a zero.
    for sourceName, sourceValue in source.fieldPairs:
      for targetName, targetField in target.fieldPairs:
        # `when`, never `if`: both names are compile-time literals, so a runtime
        # comparison would emit every non-matching pair as dead code. Measured
        # at 145 KB of `if (false)` blocks in nim's JS output before minify.
        when targetField is typeof(sourceValue) and targetName == sourceName:
          targetField = sourceValue

  static:
    # The gate promised in mirrorInto's doc comment above: fails the build if
    # any SimulationState or RenderState field has no landing spot in
    # ConfigObject. The failing field's name is in the error, searchable in
    # config.nim.
    var configProbe = default(typeof(CONFIG[]))
    for sourceName, sourceValue in default(SimulationState).fieldPairs:
      var landed = false
      for targetName, targetField in configProbe.fieldPairs:
        when targetField is typeof(sourceValue):
          if targetName == sourceName: landed = true
      if not landed:
        error("[gardenAPI] SimulationState." & sourceName &
          " has no ConfigObject field of that name and type, so it would " &
          "never reach the frame")
    for sourceName, sourceValue in default(RenderState).fieldPairs:
      var landed = false
      for targetName, targetField in configProbe.fieldPairs:
        when targetField is typeof(sourceValue):
          if targetName == sourceName: landed = true
      if not landed:
        error("[gardenAPI] RenderState." & sourceName &
          " has no ConfigObject field of that name and type, so it would " &
          "never reach the frame")

  proc applySimulationToConfig*(storedState: SimulationState) =
    ## THE EFFECT-TIME CLAMP LIVES HERE, and nowhere else on the write path.
    ##
    ## CONFIG is what the frame runs, so it takes the EFFECTIVE state: every
    ## stored value, with each derived parameter bounded by its live ceiling
    ## (param_descriptor.effectiveSimulation). `currentSimulation` keeps the
    ## stored one untouched, and getParam, the modulation base and the preset
    ## snapshot all read it from there.
    ##
    ## Recomputed on every write rather than only when the bounded parameter
    ## moves, because a ceiling INPUT moving is what usually changes the answer,
    ## so the effective value is correct in the same tick as whatever moved it.
    ##
    ## The couplings publish from the same effective state, so a strength lifted
    ## off zero by a Modulate row reaches the executor, which would otherwise
    ## keep that pass out of the frame while CONFIG carried the lift.
    let effective = effectiveSimulation(storedState)
    mirrorInto(effective, CONFIG[])
    worldCouplings.set(couplingsOf(effective))

  proc applyRenderToConfig*(renderState: RenderState) =
    mirrorInto(renderState, CONFIG[])

  proc updateSimulation*(mutate: proc(simState: var SimulationState)) =
    ## Mutate a copy of the simulation state, store it, and mirror it into
    ## CONFIG synchronously.
    var simState = currentSimulation
    mutate(simState)
    currentSimulation = simState
    applySimulationToConfig(simState)

  proc updateRender*(mutate: proc(renderState: var RenderState)) =
    ## Mutate a copy of the render state, store it, and mirror it into
    ## CONFIG synchronously.
    var renderState = currentRender
    mutate(renderState)
    bloomSwitch = bloomSwitch.remembering(renderState.bloomIntensity)
    currentRender = renderState
    applyRenderToConfig(renderState)
