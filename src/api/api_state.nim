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
    ## Write every field of `source` into the same-named, same-typed field of
    ## `target`. A field with no counterpart fails the build at the gate below
    ## rather than reaching the GPU as a zero.
    for sourceName, sourceValue in source.fieldPairs:
      for targetName, targetField in target.fieldPairs:
        # `when`, never `if`: a runtime comparison would emit every non-matching pair
        # as dead code, 145 KB of `if (false)` blocks in the JS output before minify.
        when targetField is typeof(sourceValue) and targetName == sourceName:
          targetField = sourceValue

  static:
    # Fails the build if a SimulationState or RenderState field has no landing spot
    # in ConfigObject; the error names the field.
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
    ## THE EFFECT-TIME CLAMP LIVES HERE, and nowhere else on the write path. CONFIG
    ## takes the effective state, each derived parameter bounded by its live ceiling
    ## (param_descriptor.effectiveSimulation); currentSimulation keeps the stored
    ## one. Recomputed on every write, since a ceiling input moving is what usually
    ## changes the answer. Couplings publish from the effective state, so a strength
    ## lifted off zero by a Modulate row reaches the executor.
    let effective = effectiveSimulation(storedState)
    mirrorInto(effective, CONFIG[])
    worldCouplings.set(couplingsOf(effective))

  proc applyRenderToConfig*(renderState: RenderState) =
    mirrorInto(renderState, CONFIG[])

  proc updateSimulation*(mutate: proc(simState: var SimulationState)) =
    var simState = currentSimulation
    mutate(simState)
    currentSimulation = simState
    applySimulationToConfig(simState)

  proc updateRender*(mutate: proc(renderState: var RenderState)) =
    var renderState = currentRender
    mutate(renderState)
    bloomSwitch = bloomSwitch.remembering(renderState.bloomIntensity)
    currentRender = renderState
    applyRenderToConfig(renderState)
