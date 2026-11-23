# Executes the GPU compute frame sim_registry.buildFrame describes, binding
# each pass as its row in gpu_passes.PASSES states.

from std/jsffi import JsObject, toJs, to, `[]`, `[]=`
import std/asyncjs
import std/options
from std/os import parentDir, `/`
import std/tables
import ../bindings/js_interop
import ../bindings/webgpu
import ../bindings/typed_arrays

# Local aliases to avoid ambiguity with std/jsffi (which js_interop exports)
proc createJsObject(): JsObject {.importjs: "({})".}
proc createJsArray(): JsObject {.importjs: "([])".}

import webgpu_init
import gpu_profiler
import buffers as cpuBuffers
import ../world/config
import ../gpu/shader_config
import ../gpu/gpu_types
import ../gpu/sim_registry
import ../gpu/gpu_resources
import ../gpu/gpu_passes
import gpu_bind
import ../core/sph_core
import ../core/field_core
import ../core/long_range_core
import ../world/config_ranges
from ../core/physics_core import frameFactor
from ../core/memory_layout import MAX_BODIES, CROWD_DENSITY_DELTA_WORDS
from ../core/body_core import nil
  # Qualified throughout: gpu_types generates BodyParams' field indices under the
  # same BODY_ prefix this module's physical constants carry.

const ComputePasses = block:
  var passes: set[Pass]
  for pass in Pass:
    if SHADERS[PASSES[pass].shader].stage == skCompute:
      passes.incl pass
  passes

let passByKey = block:
  var keys = initTable[string, Pass]()
  for pass in ComputePasses:
    keys[pipelineKey(pass)] = pass
  keys

var pipelines: array[Pass, GPUComputePipeline]
var groups: array[Pass, GPUBindGroup]
var isPipelineReady*: bool = false

# Rebuilt when a strength crosses zero (setCouplings) or the field clock's step
# count changes (advanceField).
var activeFrame: FrameDescription = @[]
var activeCouplings*: WorldCouplings
var activeRdSteps = fieldSteps(FIELD_STEPS_PER_REFERENCE_FRAME)
  ## Field steps the active description encodes; the reference count until
  ## advanceField first runs. activeCouplings is zero until app.nim's subscription
  ## delivers the live strengths, before the frame loop starts.
var fieldClock: FieldClock
  ## Carries the field's owed-but-unrun steps across rendered frames.
var frameCache = initTable[int, FrameDescription]()
  ## Frame descriptions built at the active couplings, keyed by field step count;
  ## cleared when the couplings shape changes.

proc frameFor(couplings: WorldCouplings; steps: FieldSteps): FrameDescription =
  if frameCache.hasKey(steps.count):
    return frameCache[steps.count]
  result = buildFrame(couplings, steps)
  frameCache[steps.count] = result

var pendingFieldSeed = false
  ## Consumed by the next encoded frame.
var fieldSeedNonce = 0
  ## Written into FieldParams.seedNonce, which field-seed.wgsl hashes to place its
  ## blobs; incrementing it makes each re-seed a different pattern.

# Staging arrays for the per-frame uniform uploads, allocated once and refilled
# in place; every slot is written unconditionally before upload. The *Uint
# aliases are views over one buffer so a layout can mix u32 and f32 members.
let gridParamsData = newUint32Array(GRID_PARAMS_U32_COUNT)
let gridParamsFloat = newFloat32Array(gridParamsData.buffer)
let scanParamsData = newUint32Array(SCAN_PARAMS_U32_COUNT)
let simParamsData = newFloat32Array(SIM_PARAMS_F32_COUNT)
let simParamsUint = newUint32Array(simParamsData.buffer)
let integrationParamsData = newFloat32Array(INTEG_PARAMS_F32_COUNT)
let integrationParamsUint = newUint32Array(integrationParamsData.buffer)
let fieldParamsData = newFloat32Array(FIELD_PARAMS_F32_COUNT)
let chemistryData = newFloat32Array(CHEM_PARAMS_F32_COUNT)
let bodyParamsData = newFloat32Array(BODY_PARAMS_F32_COUNT)
let bodyParamsUint = newUint32Array(bodyParamsData.buffer)
let bodyEnvelopeData = newFloat32Array(MAX_BODIES)
  ## Not a uniform: a storage buffer both bodies passes read, refilled from the
  ## slot table every frame.

var bodyState = body_core.initBodyState()
  ## Pose is absent: the GPU owns it.
var bodySeconds = 0.0
  ## Wall-clock seconds advanced by app.nim's frame loop. Wall clock, not the
  ## timeScale-scaled dt, because an eight-second lifetime means eight seconds
  ## however fast the world runs. A capped delta, so a pause or stall does not age
  ## a body nothing was drawing.

var bodyGenerator = body_core.initBodyGenerator(body_core.BODY_GENERATOR_SEED)
  ## The world's source of bodies, beside the table because every ignition, a
  ## player's included, restarts its cadence.

let bodySlotData = newFloat32Array(BODY_SLOT_PARAMS_F32_COUNT)
  ## One body record, refilled per ignition; the pads and the four pose slots a
  ## new body starts at rest with stay zero.

proc writeBodySlot(slot: int) =
  ## Writes one slot's record at its own byte offset. The table is never
  ## rewritten wholesale: body-integrate owns pose, so Nim's copy of a living
  ## body's centre is stale from the substep after ignition.
  let body = bodyState.slots[slot].body
  bodySlotData[BODY_SLOT_CENTER_X] = float32(body.centerX)
  bodySlotData[BODY_SLOT_CENTER_Y] = float32(body.centerY)
  bodySlotData[BODY_SLOT_VEL_X] = float32(body.velX)
  bodySlotData[BODY_SLOT_VEL_Y] = float32(body.velY)
  bodySlotData[BODY_SLOT_ANGLE] = float32(body.angle)
  bodySlotData[BODY_SLOT_ANG_VEL] = float32(body.angVel)
  bodySlotData[BODY_SLOT_RADIUS] = float32(body.radius)
  bodySlotData[BODY_SLOT_ANISOTROPY] = float32(body.anisotropy)
  bodySlotData[BODY_SLOT_BAND_WIDTH] = float32(body.bandWidth)
  bodySlotData[BODY_SLOT_PROXIMITY] = float32(body.proximity)
  bodySlotData[BODY_SLOT_ENCLOSURE] = float32(body.enclosure)
  bodySlotData[BODY_SLOT_INV_MASS] = float32(body.invMass)
  bodySlotData[BODY_SLOT_INV_INERTIA] = float32(body.invInertia)
  # Ordered against the frames already submitted on this queue, so an ignition
  # between frames lands before the next dispatch rather than racing it.
  queue.writeBufferTyped(buffers[sbBodies],
    slot * BodyLayout.totalSize, bodySlotData)

proc lightBody(atX, atY: float; shaping: body_core.BodyShaping): bool =
  ## Reports whether a slot was free. Before the buffers exist an ignition is
  ## refused rather than held.
  if not isPipelineReady:
    return false
  let disposition = body_core.BodyDisposition(
    radius: config.CONFIG.bodyRadius,
    bandWidth: config.CONFIG.bodyBand,
    proximity: config.CONFIG.bodyProximity,
    enclosure: config.CONFIG.bodyEnclosure,
    lifetime: config.CONFIG.bodyLifetime)
  # The allocator answers where before whether, and igniteBody runs the same
  # search, so the index and the record cannot disagree.
  let slot = body_core.freeSlotIndex(bodyState, bodySeconds)
  result = body_core.igniteBody(bodyState, atX, atY, disposition, shaping,
    bodySeconds)
  if result:
    writeBodySlot(slot)

proc igniteBody*(atX, atY: float): bool =
  ## The point is the caller's and the shape is the world's next draw, so a
  ## player's body and one the world lights are the same kind, and the draw
  ## restarts the cadence so the world does not fire on top of the gesture.
  lightBody(atX, atY, body_core.drawIgnition(bodyGenerator).shaping)

proc advanceBodies*(seconds: float) =
  ## Advances the clock every envelope is read against and the cadence the world
  ## lights its own bodies on; called with the same capped delta the weathers run
  ## on.
  bodySeconds += seconds
  let lit = body_core.worldIgnition(bodyGenerator,
    config.CONFIG.bodyIgnitionRate, seconds)
  if lit.isSome:
    discard lightBody(lit.get.atX, lit.get.atY, lit.get.shaping)
let lrParamsData = newFloat32Array(LR_PARAMS_F32_COUNT)
let lrParamsUint = newUint32Array(lrParamsData.buffer)

proc requestFieldSeed*() =
  ## Synchronous and fire-and-forget, callable from an Observable subscription or
  ## initParticles. Honoured in every world: the field exists in every world, and
  ## scattering spores still leaves a pattern to watch.
  inc fieldSeedNonce
  pendingFieldSeed = true

proc setCouplings*(couplings: WorldCouplings) =
  ## Adopt the world these strengths describe. Called after every write to the
  ## simulation state, so the common case is nothing to do. A strength crossing
  ## zero rebuilds the frame, synchronously because every pipeline is already
  ## created (initPipelines).
  ##
  ## Nothing is seeded here: the field starts at its trivial fixed point and
  ## ignites where colonies deposit, so the pattern records the particles.
  ## Seeding is a deliberate user action (requestFieldSeed). The step count comes
  ## from advanceField.
  let shapeChanged = not sameFrameShape(activeCouplings, couplings)
  let rebuild = activeFrame.len == 0 or shapeChanged
  if shapeChanged:
    frameCache.clear()
  activeCouplings = couplings
  if rebuild:
    activeFrame = frameFor(couplings, activeRdSteps)

proc advanceField*(frameFactorNow: float) =
  ## Owes this frame's field steps from world time (field_core.advanceFieldClock)
  ## and adopts the frame description they need. Called once per rendered frame,
  ## ahead of the deposit fold, which scales by the count left in activeRdSteps.
  let (steps, next) = advanceFieldClock(fieldClock, frameFactorNow)
  fieldClock = next
  if steps.count != activeRdSteps.count:
    activeRdSteps = steps
    activeFrame = frameFor(activeCouplings, steps)

proc jsArrayLength*(arr: JsObject): int {.importjs: "#.length".}
proc jsArrayFilter*(arr: JsObject, predicate: proc(item: JsObject): bool): JsObject {.importjs: "#.filter(#)".}
proc msgType*(msg: JsObject): cstring {.importjs: "#.type".}
proc msgMessage*(msg: JsObject): cstring {.importjs: "#.message".}
proc msgLineNum*(msg: JsObject): int {.importjs: "#.lineNum".}

proc validateShaderCompilation*(shaderModule: GPUShaderModule, label: cstring): Future[void] {.async.} =
  let compilationInfo = await shaderModule.getCompilationInfo()
  let messages = compilationInfo.messages

  if jsArrayLength(messages) > 0:
    let errors = jsArrayFilter(messages, proc(msg: JsObject): bool =
      msg.msgType == "error"
    )
    let warnings = jsArrayFilter(messages, proc(msg: JsObject): bool =
      msg.msgType == "warning"
    )

    if jsArrayLength(errors) > 0:
      var errorDetails = ""
      for errorIndex in 0..<jsArrayLength(errors):
        let err = cast[JsObject](errors[errorIndex])
        errorDetails &= "  Line " & $err.msgLineNum & ": " & $err.msgMessage & "\n"
      raise newException(CatchableError, "Shader compilation failed for \"" & $label & "\":\n" & errorDetails)

    if jsArrayLength(warnings) > 0:
      for warningIndex in 0..<jsArrayLength(warnings):
        let warning = cast[JsObject](warnings[warningIndex])
        consoleWarn(("Shader warning for \"" & $label & "\" Line " & $warning.msgLineNum & ": " & $warning.msgMessage).toJs)

proc push(arr: JsObject, item: JsObject): int {.importjs: "#.push(#)", discardable.}

proc createBindGroups(): Future[void] {.async.} =
  for pass in ComputePasses:
    device.pushErrorScope("validation")
    groups[pass] = groupFor(pass)
    let error = await device.popErrorScope()
    if not error.isNullOrUndefined:
      raise newException(CatchableError, "Bind group creation failed for \"" &
        pipelineKey(pass) & "\": " & $error.message)

const EmbeddedShaders = embedShaders(
  currentSourcePath().parentDir.parentDir.parentDir / "web" / "shaders",
  flat = true)
let shaderCode*: array[Shader, string] = EmbeddedShaders
  ## A `let`, not the const: the JS backend inlines a const indexed by a
  ## constant, which would put each render shader in app.js twice.

proc compileShader(shader: Shader): Future[GPUShaderModule] {.async.} =
  let label = SHADERS[shader].file.cstring
  let descriptor = createJsObject()
  descriptor["code"] = shaderCode[shader].cstring.toJs
  descriptor["label"] = label.toJs

  let shaderModule = device.createShaderModule(descriptor)
  await validateShaderCompilation(shaderModule, label)
  return shaderModule

proc createPipeline(pass: Pass; shaderModule: GPUShaderModule):
    Future[GPUComputePipeline] {.async.} =
  let name = pipelineKey(pass)
  device.pushErrorScope("validation")

  let descriptor = createJsObject()
  descriptor["layout"] = "auto".cstring.toJs
  let compute = createJsObject()
  compute["module"] = cast[JsObject](shaderModule)
  compute["entryPoint"] = PASSES[pass].entry.cstring.toJs
  descriptor["compute"] = compute
  descriptor["label"] = (name & " Pipeline").cstring.toJs

  let pipeline = device.createComputePipeline(descriptor)
  adoptAutoLayout(pass, pipeline)
  let error = await device.popErrorScope()

  if not error.isNullOrUndefined:
    raise newException(CatchableError, "Pipeline creation failed for \"" & name & "\": " & $error.message)

  consoleLog(("  + " & name & " pipeline created").toJs)
  return pipeline

proc initPipelines*(): Future[JsObject] {.async.} =
  if not isWebGPUAvailable or device.isNil:
    let resultObj = createJsObject()
    resultObj["success"] = false.toJs
    resultObj["error"] = "WebGPU device not available".cstring.toJs
    return resultObj

  try:
    # Every pipeline the world can dispatch is created once, so a strength leaving
    # zero waits for no shader compile.
    consoleLog("[PHASE: SHADER LOADING] Loading compute shaders...".toJs)
    var modules: array[Shader, GPUShaderModule]
    var shaderCount = 0
    for pass in ComputePasses:
      let shader = PASSES[pass].shader
      if modules[shader].isNil:
        modules[shader] = await compileShader(shader)
        inc shaderCount
    consoleLog(("[PHASE: SHADER LOADING] Success - " & $shaderCount & " compute shaders loaded").toJs)

    consoleLog("[PHASE: PIPELINE CREATION] Creating compute pipelines...".toJs)
    for pass in ComputePasses:
      pipelines[pass] = await createPipeline(pass, modules[PASSES[pass].shader])
    await createBindGroups()
    consoleLog(("[PHASE: PIPELINE CREATION] Success - " & $ComputePasses.card & " pipelines and bind groups created").toJs)

    setCouplings(activeCouplings)
    isPipelineReady = true

    let resultObj = createJsObject()
    resultObj["success"] = true.toJs
    let infoObj = createJsObject()
    infoObj["shaderCount"] = shaderCount.toJs
    infoObj["pipelineCount"] = ComputePasses.card.toJs
    resultObj["info"] = infoObj
    return resultObj

  except CatchableError as err:
    consoleError(("Pipeline initialization failed: " & err.msg).toJs)
    let resultObj = createJsObject()
    resultObj["success"] = false.toJs
    resultObj["error"] = ("Pipeline initialization error: " & err.msg).cstring.toJs
    return resultObj

proc uint32At(view: JsObject, index: int): int {.importjs: "#[#]".}
proc uint32View(buffer: JsObject): JsObject {.importjs: "new Uint32Array(#)".}

var fieldAliveReadbackBusy = false
var latestFieldAlive = 0

proc latestFieldAliveCells*(): int =
  ## Cells above field_core's aliveness threshold at the last readback; zero
  ## means the field is dark. One map-latency stale.
  latestFieldAlive

proc readFieldAlive(): Future[void] {.async.} =
  let readback = fieldAliveReadback
  await mapAsyncRead(readback)
  latestFieldAlive = uint32At(uint32View(readback.getMappedRange()), 0)
  readback.unmap()
  fieldAliveReadbackBusy = false

proc runPhysicsFrame*(params: JsObject): Future[void] {.async.} =
  if not isPipelineReady:
    raise newException(CatchableError, "Pipelines not initialized. Call initPipelines() first.")

  let dt = params["dt"].to(float)
  let particleCount = params["particleCount"].to(int)
  let width = params["width"].to(float)
  let height = params["height"].to(float)
  let gridW = params["gridW"].to(int)
  let gridH = params["gridH"].to(int)
  let rMax = params["rMax"].to(float)
  let fMul = params["fMul"].to(float)
  let retention = params["friction"].to(float)
  let mouseX = params["mouseX"].to(float)
  let mouseY = params["mouseY"].to(float)
  let mouseDown = params["mouseDown"].to(int)
  let mouseRightDown = params["mouseRightDown"].to(int)
  let mouseRange = params["mouseRange"].to(float)
  let blastX = params["blastX"].to(float)
  let blastY = params["blastY"].to(float)
  let blastStrength = params["blastStrength"].to(float)
  let matrix = params["matrix"]

  let numCells = gridW * gridH

  # The long-range mesh's live size, from the declared table the selector
  # indexes. Buffers are allocated at the ceiling, so this bounds only what the
  # chain reads, writes and clears.
  let lrSize = LR_GRID_SIZES[clamp(config.CONFIG.longRangeGridIndex,
    LONG_RANGE_GRID_INDEX_MIN, LONG_RANGE_GRID_INDEX_MAX)]
  let lrSpecies = config.CONFIG.speciesCount
  let lrCells = lrSize.w * lrSize.h * lrSpecies
  let scanBlocks = groupsFor(psPrefixLocal, numCells)

  gridParamsData[GRID_W] = gridW
  gridParamsData[GRID_H] = gridH
  gridParamsData[GRID_PARTICLE_COUNT] = particleCount
  gridParamsFloat[GRID_WORLD_WIDTH] = width
  gridParamsFloat[GRID_WORLD_HEIGHT] = height
  queue.writeBufferTyped(buffers[ubGridParams], 0, gridParamsData)

  scanParamsData[SCAN_NUM_CELLS] = numCells
  scanParamsData[SCAN_NUM_BLOCKS] = scanBlocks
  queue.writeBufferTyped(buffers[ubScanParams], 0, scanParamsData)

  # The executor runs the whole frame description framePlan.count times per
  # rendered frame, each substep advancing dt/count. The count is what this
  # frame's couplings need at this frame factor, not a setting; past the plan's
  # ceiling the plan hands back the two effect-time values that hold the bounds
  # the count could not.
  let frameFactorNow = frameFactor(dt)
  advanceField(frameFactorNow)
  let framePlan = substepPlan(frameFactorNow, LiveValues(
    forces: CouplingStrength(config.CONFIG.forceStrength),
    fluid: CouplingStrength(config.CONFIG.fluidStrength),
    scent: CouplingStrength(config.CONFIG.rdFieldForce),
    deposit: CouplingStrength(config.CONFIG.rdDeposit),
    bodies: CouplingStrength(config.CONFIG.bodiesStrength),
    longRange: CouplingStrength(config.CONFIG.longRangeStrength),
    maxVelocity: config.CONFIG.maxVelocity,
    interactionRadius: float(config.CONFIG.interactionRadius),
    sphRadiusFraction: config.CONFIG.sphRadiusFraction,
    sphStiffness: config.CONFIG.sphStiffness,
    sphViscosity: config.CONFIG.sphViscosity,
    retention: Retention(retention),
    timeScale: config.CONFIG.timeScale,
    bodyBand: config.CONFIG.bodyBand,
    bodyLive: body_core.liveSlots(bodyState, bodySeconds) > 0))
  let substepCount = framePlan.count
  let substepDt = dt / substepCount.float
  let substepFrameFactor = frameFactorNow / substepCount.float

  simParamsData[SIM_WORLD_WIDTH] = width
  simParamsData[SIM_WORLD_HEIGHT] = height
  simParamsData[SIM_INTERACTION_RADIUS] = rMax
  simParamsData[SIM_FORCE_MULTIPLIER] = fMul
  simParamsUint[SIM_GRID_CELLS_X] = gridW
  simParamsUint[SIM_GRID_CELLS_Y] = gridH
  simParamsData[SIM_MOUSE_X] = mouseX
  simParamsData[SIM_MOUSE_Y] = mouseY
  simParamsData[SIM_MOUSE_LEFT_DOWN] = if mouseDown != 0: 1.0 else: 0.0
  simParamsData[SIM_MOUSE_RIGHT_DOWN] = if mouseRightDown != 0: 1.0 else: 0.0
  simParamsUint[SIM_PARTICLE_COUNT] = particleCount
  simParamsData[SIM_BLAST_X] = blastX
  simParamsData[SIM_BLAST_Y] = blastY
  simParamsData[SIM_BLAST_STRENGTH] = blastStrength
  simParamsData[SIM_FLUID_STRENGTH] = float32(config.CONFIG.fluidStrength)
  for matrixSlot in 0 .. SIM_ATTRACTION_MATRIX_END - SIM_ATTRACTION_MATRIX_START:
    simParamsData[SIM_ATTRACTION_MATRIX_START + matrixSlot] = cast[JsObject](matrix[matrixSlot]).to(float)
  simParamsData[SIM_REPULSION_END] = float32(config.CONFIG.repulsionEnd)
  simParamsData[SIM_ATTRACTION_PEAK] = float32(config.CONFIG.attractionPeak)
  simParamsUint[SIM_FORCE_MODEL] = uint32(config.CONFIG.forceModel)  # 0=polynomial, 1=exponential
  simParamsData[SIM_EXP_ALPHA] = float32(config.CONFIG.expRepulsionAlpha)
  simParamsData[SIM_EXP_BETA] = float32(config.CONFIG.expAttractionBeta)
  simParamsData[SIM_MOUSE_RANGE] = mouseRange
  # Read by forces-sph.wgsl, ignored by forces.wgsl. gamma is the fixed Tait
  # exponent from sph_core, not a CONFIG value.
  simParamsData[SIM_SPH_REST_DENSITY] = float32(config.CONFIG.sphRestDensity)
  # The plan's stiffness: the stored one until the substep count clamps, then
  # what that count holds still.
  simParamsData[SIM_SPH_STIFFNESS] = float32(framePlan.effStiffness)
  simParamsData[SIM_SPH_GAMMA] = float32(SPH_DEFAULT_GAMMA)
  simParamsData[SIM_SPH_VISCOSITY] = float32(config.CONFIG.sphViscosity)
  # The smoothing gain for this frame's substep clock, multiplied into every
  # pair's smoothing coefficient in forces-sph.wgsl.
  simParamsData[SIM_SPH_SMOOTH_GAIN] = float32(framePlan.effSmoothGain)

  simParamsData[SIM_CROWDING_STRENGTH] = float32(config.CONFIG.crowdingStrength)

  # One is the whole radius; the range caps it there, so the smoothing radius
  # never exceeds the sweep's reach.
  simParamsData[SIM_SPH_RADIUS_FRACTION] =
    float32(config.CONFIG.sphRadiusFraction)

  # Recomputed here because the count, the radius and the world size all change.
  # rMax is the radius the sweep uses, so the onset spans the neighbourhood
  # forces.wgsl counts.
  let onset = float32(crowdOnset(CrowdOnsetWorld(
    particleCount: particleCount,
    interactionRadius: rMax,
    worldWidth: width,
    worldHeight: height,
    repulsionEnd: float(config.CONFIG.repulsionEnd))))
  simParamsData[SIM_CROWD_ONSET] = onset
  queue.writeBufferTyped(buffers[ubSimParams], 0, simParamsData)

  integrationParamsData[INTEG_WORLD_WIDTH] = width
  integrationParamsData[INTEG_WORLD_HEIGHT] = height
  let clock = integrationUniforms(float32(substepFrameFactor), float32(retention),
    float32(shader_config.activeConfig.tuning.densitySmoothFactor))
  integrationParamsData[INTEG_FRICTION] = clock.retention
  # The plan's Max Velocity: the stored one until the substep count clamps, then
  # the speed holds the travel bound.
  integrationParamsData[INTEG_MAX_VELOCITY] =
    float32(framePlan.effMaxVelocity)
  integrationParamsUint[INTEG_PARTICLE_COUNT] = particleCount
  # The one time factor a particle's velocity receives: every writer accumulates
  # per reference frame.
  integrationParamsData[INTEG_FRAME_FACTOR] = clock.frameFactor
  integrationParamsData[INTEG_FORCE_GAIN] = clock.forceGain
  integrationParamsData[INTEG_DENSITY_CARRY] = clock.densityCarry
  integrationParamsData[INTEG_STEP_BOUND] = clock.stepBound
  queue.writeBufferTyped(buffers[ubIntegrationParams], 0, integrationParamsData)

  # feed, kill, deposit and field force are live UI knobs, descriptor-clamped
  # before CONFIG; the diffusion rates and timestep come from field_core because
  # the shader's stability depends on them and no slider offers them.
  #
  # Unguarded: the field belongs to the world and evolves at every strength
  # setting, and a guard would starve a live pass whenever chemistry's strengths
  # sit at zero.
  fieldParamsData[FIELD_FEED] = float32(config.CONFIG.rdFeed)
  fieldParamsData[FIELD_KILL] = float32(config.CONFIG.rdKill)
  let diffusionRates = rdDiffusionRates(config.CONFIG.rdPatternScale)
  fieldParamsData[FIELD_DIFFUSION_A] = float32(diffusionRates.activator)
  fieldParamsData[FIELD_DIFFUSION_B] = float32(diffusionRates.inhibitor)
  fieldParamsData[FIELD_DELTA_T] = float32(RD_DELTA_T)
  # field-resolve.wgsl multiplies the deposit by the RD_DEPOSIT_FRAME_SCALE the
  # bundler substituted, pinned to the shipped step count. The field clock moves
  # the live count, so this ratio restores the product: the deposit rate per field
  # step is what every ignition constant is picked against, which keeps the count
  # a speed control.
  fieldParamsData[FIELD_DEPOSIT_AMOUNT] = float32(config.CONFIG.rdDeposit *
    depositFrameScale(activeRdSteps.count) / RD_DEPOSIT_FRAME_SCALE)
  # The pattern shrinks under Pattern Scale and its per-cell gradient grows as
  # 1/sqrt(scale); rdScentGainFactor keeps a fixed strength's push from scale 1.
  fieldParamsData[FIELD_FORCE_SCALE] = float32(config.CONFIG.rdFieldForce *
    rdScentGainFactor(config.CONFIG.rdPatternScale))
  fieldParamsData[FIELD_SEED_NONCE] = float32(fieldSeedNonce)
  queue.writeBufferTyped(buffers[ubFieldParams], 0, fieldParamsData)

  # The CPU array interleaves (secretion, tropism) per species; the uniform holds
  # two parallel channels, so this de-interleaves. Slots past speciesCount are
  # never indexed but are written so the uniform never holds allocation garbage.
  for speciesIndex in 0 ..< config.MAX_SPECIES:
    let base = speciesIndex * SPECIES_CHEMISTRY_STRIDE
    chemistryData[CHEM_SECRETION_START + speciesIndex] =
      config.SPECIES_CHEMISTRY[base + SPECIES_SECRETION_SLOT]
    chemistryData[CHEM_TROPISM_START + speciesIndex] =
      config.SPECIES_CHEMISTRY[base + SPECIES_TROPISM_SLOT]
  queue.writeBufferTyped(
    buffers[ubSpeciesChemistry], 0, chemistryData)

  # Both uploads are unguarded by the strength: acts() is the only place a
  # strength is compared, and the envelope is 128 bytes, cheaper than a second
  # site that could disagree. count is every slot, not the live ones: a free slot
  # says zero, so the walk needs no census.
  bodyParamsUint[BODY_COUNT] = uint32(MAX_BODIES)
  bodyParamsData[BODY_STRENGTH] = float32(config.CONFIG.bodiesStrength)
  bodyParamsData[BODY_WORLD_W] = width
  bodyParamsData[BODY_WORLD_H] = height
  # Both clocks, read only by body-integrate: seconds is what a body travels
  # over, frames multiplies its per-reference-frame reaction, damping and caps.
  bodyParamsData[BODY_DT_SECONDS] = substepDt
  bodyParamsData[BODY_FRAMES] = float32(substepFrameFactor)
  # body-force multiplies by the two scales to encode and body-integrate divides
  # to decode, so each scale reaches both sides as one number.
  bodyParamsData[BODY_FORCE_SCALE] = float32(body_core.BODY_FIXED_POINT_SCALE)
  bodyParamsData[BODY_TORQUE_SCALE] = float32(body_core.BODY_TORQUE_FIXED_SCALE)
  bodyParamsData[BODY_LINEAR_DAMPING] = float32(body_core.BODY_LINEAR_DAMPING)
  bodyParamsData[BODY_ANGULAR_DAMPING] = float32(body_core.BODY_ANGULAR_DAMPING)
  bodyParamsData[BODY_MAX_SPEED_CHANGE] =
    float32(body_core.BODY_MAX_SPEED_CHANGE)
  bodyParamsData[BODY_MAX_SPIN_CHANGE] = float32(body_core.BODY_MAX_SPIN_CHANGE)
  queue.writeBufferTyped(
    buffers[ubBodyParams], 0, bodyParamsData)

  let presences = body_core.envelopeValues(bodyState, bodySeconds)
  for slot in 0 ..< MAX_BODIES:
    bodyEnvelopeData[slot] = presences[slot]
  queue.writeBufferTyped(
    buffers[sbBodyEnvelope], 0, bodyEnvelopeData)
  # The three counts bound every loop in the chain; the rest arrive pre-divided so
  # no shader in it divides.
  lrParamsUint[LR_GRID_W] = uint32(lrSize.w)
  lrParamsUint[LR_GRID_H] = uint32(lrSize.h)
  lrParamsUint[LR_SPECIES_COUNT] = uint32(lrSpecies)
  lrParamsData[LR_FORCE_SCALE] = float32(lrForceScale(
    config.CONFIG.longRangeStrength, float(config.CONFIG.interactionRadius),
    CROWD_ONSET_RATIO, lrSize.w, lrSize.h, width, height))
  # 1/lambda^2 from the reach the user set. The reach's range floor is strictly
  # positive so this inverse always exists.
  lrParamsData[LR_INV_REACH_SQ] =
    float32(lrInverseReachSq(config.CONFIG.longRangeReach))
  lrParamsData[LR_SOFTENING] =
    float32(lrSofteningWorld(lrSize.w, lrSize.h, width, height))
  lrParamsData[LR_WORLD_WIDTH] = float32(width)
  lrParamsData[LR_WORLD_HEIGHT] = float32(height)
  # The inverse transform's normalization, folded into the kernel where a
  # multiply already happens rather than given a pass of its own.
  lrParamsData[LR_INV_CELLS] = float32(lrInverseCells(lrSize.w, lrSize.h))
  queue.writeBufferTyped(buffers[ubLrParams], 0,
    lrParamsData)

  var live = CEILINGS
  live[exParticles] = particleCount
  live[exGridCells] = numCells
  live[exScanBlocks] = scanBlocks
  # The live mesh region only: clearing the whole allocation would cost the
  # ceiling's bytes every frame however small the chosen mesh.
  live[exLrCells] = lrCells

  let fieldStepX = SHADERS[shRdStep].workgroup[0]
  let fieldStepY = SHADERS[shRdStep].workgroup[1]
  let fieldGroupsX = jsCeil(FIELD_W.float / fieldStepX.float)
  let fieldGroupsY = jsCeil(FIELD_H.float / fieldStepY.float)

  # The mesh chain's three-dimensional dispatches. The transform gives one line
  # to one workgroup, so the extent is the count of lines; the kernel runs one
  # invocation per bin. Every one of them batches species on z at the LIVE
  # species count, so a four-species world pays for four.
  let lrBinSize = SHADERS[shLrKernel].workgroup[0]
  let lrBinGroups = jsCeil(float(lrSize.w * lrSize.h) / lrBinSize.float)

  proc resolveDispatchExtents(pass: Pass, size: DispatchSize): (int, int, int) =
    ## One-integer sizes resolve through sim_registry's pure path, which raises on
    ## sizes carrying more than one dimension; those are answered here.
    case size
    of dsFieldWorkgroups: (fieldGroupsX, fieldGroupsY, 1)
    of dsLrRowWorkgroups: (lrSize.h, 1, lrSpecies)
    of dsLrColWorkgroups: (lrSize.w, 1, lrSpecies)
    # No species extent: one invocation writes every receiving species, since it
    # already holds all sources.
    of dsLrBinWorkgroups: (lrBinGroups, 1, 1)
    of dsParticleWorkgroups, dsScanBlocks, dsOne:
      (resolveOneDimensional(size, groupsFor(pass, particleCount),
        groupsFor(pass, numCells)), 1, 1)

  let commandEncoder = device.createCommandEncoderLabeled("Physics Frame Command Encoder")

  # One-shot field seed, ahead of everything else this frame. Encoded here
  # because both prerequisites hold only here: createBindGroups has run and the
  # fieldParams uniform carrying the nonce is written. It holds no profiler slot.
  if pendingFieldSeed:
    pendingFieldSeed = false
    let seedPassDesc = createJsObject()
    seedPassDesc["label"] = "Field Seed Compute Pass".cstring.toJs
    let seedPass = commandEncoder.beginComputePass(seedPassDesc)
    seedPass.setPipeline(pipelines[psFieldSeed])
    seedPass.setBindGroup(0, groups[psFieldSeed])
    seedPass.dispatchWorkgroups(fieldGroupsX, fieldGroupsY)
    seedPass.endPass()

  # Each repetition is a full physics step reading and writing particlesA in
  # place; passes in one encoder execute in order, so substeps advance
  # sequentially.
  for substep in 0 ..< substepCount:
    # Timestamps write a fixed query slot per profiler pass; attach them only on
    # the first substep so multiple substeps never double-write the same query.
    let attachProfiling = (substep == 0)
    for node in activeFrame:
      if node.cadence == fncOncePerFrame and substep > 0:
        continue
      case node.kind
      of fnkClearBuffer:
        commandEncoder.clearBuffer(buffers[node.clearTarget], 0,
          liveBytes(node.clearTarget, live))
      of fnkCopyBuffer:
        commandEncoder.copyBufferToBuffer(
          buffers[node.copySource], 0,
          buffers[node.copyDest], 0,
          liveBytes(node.copySource, live))
      of fnkComputePass:
        let passDesc = createJsObject()
        passDesc["label"] = (node.label & " Compute Pass").cstring.toJs
        if attachProfiling:
          gpu_profiler.attachTimestamps(passDesc, slot(node.id))
        let computePass = commandEncoder.beginComputePass(passDesc)
        for dispatchStep in node.dispatches:
          let pass = passByKey[dispatchStep.pipelineKey]
          computePass.setPipeline(pipelines[pass])
          computePass.setBindGroup(0, groups[pass])
          let (groupsX, groupsY, groupsZ) =
            resolveDispatchExtents(pass, dispatchStep.size)
          computePass.dispatchWorkgroups(groupsX, groupsY, groupsZ)
        computePass.endPass()

  # Census readback: 4 bytes, mapped only when the previous map finished, so
  # a slow readback thins the sampling instead of queueing work.
  let sampleFieldAlive = not fieldAliveReadbackBusy
  if sampleFieldAlive:
    commandEncoder.copyBufferToBuffer(
      buffers[sbFieldAlive], 0, fieldAliveReadback, 0,
      allocationBytes(sbFieldAlive))

  let commandBuffer = commandEncoder.finish()
  let commandBufferArray = createJsArray()
  discard commandBufferArray.push(cast[JsObject](commandBuffer))
  queue.submit(commandBufferArray)

  if sampleFieldAlive:
    fieldAliveReadbackBusy = true
    discard readFieldAlive()

proc packParticles(first, count: int): Float32Array =
  ## The staging buffer shares the layout's first six words; the GPU-only
  ## densities start at zero.
  let packed = newFloat32Array(count * PARTICLE_PARAMS_F32_COUNT)
  let packedUint = newUint32Array(packed.buffer)
  for offsetIndex in 0 ..< count:
    let source = (first + offsetIndex) * PARTICLE_PARAMS_F32_COUNT
    let dest = offsetIndex * PARTICLE_PARAMS_F32_COUNT
    for word in [PARTICLE_POS_X, PARTICLE_POS_Y, PARTICLE_VEL_X, PARTICLE_VEL_Y,
        PARTICLE_DENSITY]:
      packed[dest + word] = cpuBuffers.particlesA[source + word]
    packedUint[dest + PARTICLE_SPECIES] =
      uint32(cpuBuffers.particlesA[source + PARTICLE_SPECIES])
    packedUint[dest + PARTICLE_SPH_DENSITY] = 0
    packedUint[dest + PARTICLE_CROWD_DENSITY] = 0
  packed

proc uploadParticleRange*(startIndex, endIndex: int) =
  ## Uploads particles [startIndex, endIndex), leaving everything below untouched.
  ## Particles live on the GPU and are never read back, so cpuBuffers.particlesA is
  ## stale for anything the simulation moved; uploading the whole array would snap
  ## living particles to their startup positions.
  if device.isNil or queue.isNil or endIndex <= startIndex:
    return
  let count = endIndex - startIndex
  queue.writeBufferTyped(
    buffers[sbParticlesA], startIndex * ParticleLayout.totalSize,
    packParticles(startIndex, count))

proc uploadInitialData*(particleCount: int): Future[JsObject] {.async.} =
  if device.isNil or queue.isNil:
    consoleError("Cannot upload initial data: WebGPU device not initialized".toJs)
    let resultObj = createJsObject()
    resultObj["success"] = false.toJs
    resultObj["error"] = "Device not initialized".cstring.toJs
    return resultObj

  try:
    let particleData = packParticles(0, particleCount)
    let bytesTotal = particleCount * ParticleLayout.totalSize
    queue.writeBufferTyped(buffers[sbParticlesA], 0, particleData)

    consoleLog(("Uploaded " & $particleCount & " particles to GPU (AoS, " & $bytesTotal & " bytes)").toJs)

    let resultObj = createJsObject()
    resultObj["success"] = true.toJs
    return resultObj

  except CatchableError as err:
    consoleError(("Failed to upload initial data: " & err.msg).toJs)
    let resultObj = createJsObject()
    resultObj["success"] = false.toJs
    resultObj["error"] = err.msg.cstring.toJs
    return resultObj
