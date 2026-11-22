# Executes the GPU compute frame sim_registry.buildFrame describes, binding
# each pass as its row in gpu_passes.PASSES states.

from std/jsffi import JsObject, toJs, to, `[]`, `[]=`
import std/asyncjs
import std/options
import std/strutils
import std/tables
import bindings/js_interop
import bindings/webgpu
import bindings/typed_arrays

# Local aliases to avoid ambiguity with std/jsffi (which js_interop exports)
proc createJsObject(): JsObject {.importjs: "({})".}
proc createJsArray(): JsObject {.importjs: "([])".}

import webgpu_init
import gpu_profiler
import buffers as cpuBuffers
import config
import shader_config
import gpu_types
import sim_registry except PassDecl
import gpu_resources
import gpu_passes
import gpu_bind
import sph_core
import field_core
import long_range_core
# config_ranges owns LR_GRID_SIZES, the declared mesh sizes the selector
# indexes; the live size bounds every long-range dispatch and clear below.
import config_ranges
from physics_core import frameFactor
from memory_layout import MAX_BODIES, CROWD_DENSITY_DELTA_WORDS
from body_core import nil
  # Qualified throughout: gpu_types generates BodyParams' field indices under
  # the same BODY_ prefix this module's physical constants carry, so
  # `bodyParamsData[BODY_LINEAR_DAMPING] = body_core.BODY_LINEAR_DAMPING` is
  # the index on the left and the number on the right.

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
var isPipelineReady* {.exportc.}: bool = false

# The frame description the executor walks. Rebuilt when a strength crosses
# zero (setCouplings) or the field clock's step count changes (advanceField,
# called once per rendered frame) — see sim_registry.nim.
var activeFrame: FrameDescription = @[]
var activeCouplings*: WorldCouplings
var activeRdSteps = fieldSteps(FIELD_STEPS_PER_REFERENCE_FRAME)
  ## Field steps the active description encodes. Holds the reference count
  ## until the first advanceField call moves it.
  ## activeCouplings sits at its zero value until app.nim's subscription
  ## delivers the live strengths, which it does before the frame loop starts.
  ## This module sits below the typed state in the import order and reads the
  ## couplings only through setCouplings.
var fieldClock: FieldClock
  ## Carries the field's owed-but-unrun steps across rendered frames
  ## (field_core.advanceFieldClock). Zero-initialized, a valid starting clock.
var frameCache = initTable[int, FrameDescription]()
  ## Frame descriptions already built at the active couplings, keyed by field
  ## step count. Cleared whenever the couplings shape changes; holds at most
  ## the ceiling's 36 odd counts otherwise, since the count is the only thing
  ## that varies frame to frame.

proc frameFor(couplings: WorldCouplings; steps: FieldSteps): FrameDescription =
  if frameCache.hasKey(steps.count):
    return frameCache[steps.count]
  result = buildFrame(couplings, steps)
  frameCache[steps.count] = result

var pendingFieldSeed = false
  ## Set when something asks for a fresh reaction-diffusion pattern; consumed
  ## by the next encoded frame.
var fieldSeedNonce = 0
  ## Written into FieldParams.seedNonce, which field-seed.wgsl hashes to place
  ## its blobs. Incrementing it is what makes each re-seed a DIFFERENT pattern
  ## rather than the same one again.

# Staging arrays for the per-frame uniform uploads, allocated once and refilled
# in place. Every slot each one carries is written unconditionally before its
# upload, so nothing survives a frame; the slots no writer touches stay at the
# zero they were allocated with, exactly as a freshly allocated array gave them.
# A pair of views over one buffer (the *Uint aliases) lets a layout mix u32 and
# f32 members without a second allocation.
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
  ## Not a uniform: the envelope is a storage buffer both bodies passes read,
  ## refilled here from the slot table every frame.

var bodyState = body_core.initBodyState()
  ## Everything Nim knows about the bodies. Pose is absent — the GPU owns it —
  ## so this module writes a slot at ignition and reads the clock for the rest.
var bodySeconds = 0.0
  ## The bodies' own clock, in wall-clock seconds, advanced by app.nim's frame
  ## loop. Wall clock rather than the timeScale-scaled dt, because a lifetime
  ## slider set to eight seconds means eight seconds however fast the world is
  ## running; capped delta rather than a timestamp, because a pause or a stall
  ## must not age a body that nothing was drawing.

var bodyGenerator = body_core.initBodyGenerator(body_core.BODY_GENERATOR_SEED)
  ## The world's own source of bodies. It lives beside the table rather than in
  ## the frame loop because every ignition restarts its cadence, including the
  ## ones a player makes, and the table is where those arrive.

let bodySlotData = newFloat32Array(BODY_SLOT_PARAMS_F32_COUNT)
  ## One body record, refilled per ignition. The pads it was allocated with stay
  ## zero, and so do the four pose slots a new body starts at rest with.

proc writeBodySlot(slot: int) =
  ## Put one slot's record on the GPU, at that slot's own byte offset. The table
  ## is never rewritten wholesale: body-integrate owns pose, so Nim's copy of a
  ## living body's centre is stale from the substep after it ignited.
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
  ## Put a body at a world point, with the dispositions the sliders describe
  ## right now, and report whether a slot was free.
  ##
  ## The world has nowhere to put a body before its buffers exist, so an
  ## ignition arriving then is refused rather than held.
  if not isPipelineReady:
    return false
  let disposition = body_core.BodyDisposition(
    radius: config.CONFIG.bodyRadius,
    bandWidth: config.CONFIG.bodyBand,
    proximity: config.CONFIG.bodyProximity,
    enclosure: config.CONFIG.bodyEnclosure,
    lifetime: config.CONFIG.bodyLifetime)
  # The allocator answers where before it answers whether, and it is the same
  # search igniteBody runs, so the index and the record cannot disagree.
  let slot = body_core.freeSlotIndex(bodyState, bodySeconds)
  result = body_core.igniteBody(bodyState, atX, atY, disposition, shaping,
    bodySeconds)
  if result:
    writeBodySlot(slot)

proc igniteBody*(atX, atY: float): bool =
  ## A body at a world point, asked for from outside — the canvas gesture, the
  ## boundary method. The point is the caller's and the shape is the world's
  ## next draw, so a player's body and one the world lights on its own are the
  ## same kind of thing, and the draw restarts the cadence so the world does not
  ## fire on top of the gesture.
  lightBody(atX, atY, body_core.drawIgnition(bodyGenerator).shaping)

proc advanceBodies*(seconds: float) =
  ## One frame of wall-clock time for the bodies: the clock every envelope is
  ## read against, and the cadence the world lights its own bodies on. Called
  ## from the frame loop with the same capped delta the weathers run on.
  bodySeconds += seconds
  let lit = body_core.worldIgnition(bodyGenerator,
    config.CONFIG.bodyIgnitionRate, seconds)
  if lit.isSome:
    discard lightBody(lit.get.atX, lit.get.atY, lit.get.shaping)
let lrParamsData = newFloat32Array(LR_PARAMS_F32_COUNT)
let lrParamsUint = newUint32Array(lrParamsData.buffer)

proc requestFieldSeed*() =
  ## Ask for the field to be re-seeded on the next frame. Synchronous and
  ## fire-and-forget, so it is callable straight from an Observable
  ## subscription or from initParticles. Honoured in every world, because the
  ## field exists in every world — scattering spores into a world whose
  ## particles neither feed the field nor feel it still leaves a pattern to
  ## watch, which is the point of the control.
  inc fieldSeedNonce
  pendingFieldSeed = true

proc setCouplings*(couplings: WorldCouplings) =
  ## Adopt the world these strengths describe.
  ##
  ## Called after every write to the simulation state, so the common case is a
  ## slider moving within its range and nothing to do. A strength crossing zero
  ## rebuilds the frame, which is pure sequence construction: every pipeline
  ## this world can dispatch is already created (initPipelines), so a coupling
  ## switching on is synchronous.
  ##
  ## Nothing is seeded here. The field starts at its trivial fixed point and
  ## ignites where colonies deposit, which is what makes the pattern a record of
  ## the particles rather than a backdrop they sit on. Seeding is only ever a
  ## deliberate user action (requestFieldSeed).
  ##
  ## The field step count comes from advanceField, called once per rendered
  ## frame; this proc reacts only to the couplings shape, at whatever count
  ## advanceField last set.
  let shapeChanged = not sameFrameShape(activeCouplings, couplings)
  let rebuild = activeFrame.len == 0 or shapeChanged
  if shapeChanged:
    frameCache.clear()
  activeCouplings = couplings
  if rebuild:
    activeFrame = frameFor(couplings, activeRdSteps)

proc advanceField*(frameFactorNow: float) =
  ## Owes this rendered frame's field steps from world time
  ## (field_core.advanceFieldClock) and adopts the frame description they
  ## need. Called once per rendered frame, ahead of the deposit fold, which
  ## scales by the count this leaves in activeRdSteps.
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

proc validateShaderCompilation*(shaderModule: GPUShaderModule, label: cstring): Future[void] {.async, exportc.} =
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

proc fetch*(path: cstring): Future[JsObject] {.importjs: "fetch(#)".}
proc ok*(response: JsObject): bool {.importjs: "#.ok".}
proc statusText*(response: JsObject): cstring {.importjs: "#.statusText".}
proc text*(response: JsObject): Future[cstring] {.importjs: "#.text()".}

proc loadShader(path: cstring, label: cstring): Future[GPUShaderModule] {.async.} =
  let response = await fetch(path)
  if not response.ok:
    raise newException(CatchableError, "Failed to load shader " & $path & ": " & $response.statusText)

  let code = await response.text()

  let bindingCount = ($code).count("@binding")
  consoleLog(("[SHADER LOAD] " & $label & " - Length: " & $len($code) & " bytes, @binding count: " & $bindingCount).toJs)

  let descriptor = createJsObject()
  descriptor["code"] = code.toJs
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

proc initPipelines*(): Future[JsObject] {.async, exportc.} =
  ## Create every compute pipeline the world can dispatch and arm the frame
  ## description the executor walks.
  if not isWebGPUAvailable or device.isNil:
    let resultObj = createJsObject()
    resultObj["success"] = false.toJs
    resultObj["error"] = "WebGPU device not available".cstring.toJs
    return resultObj

  try:
    # Every pipeline the world can dispatch, created once, so a strength
    # leaving zero waits for no shader to be fetched and compiled.
    consoleLog("[PHASE: SHADER LOADING] Loading compute shaders...".toJs)
    var modules: array[Shader, GPUShaderModule]
    var shaderCount = 0
    for pass in ComputePasses:
      let shader = PASSES[pass].shader
      if modules[shader].isNil:
        let file = SHADERS[shader].file
        modules[shader] = await loadShader(("./shaders/" & file & ".wgsl").cstring,
          file.cstring)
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

proc runPhysicsFrame*(params: JsObject): Future[void] {.async, exportc.} =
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

  # The long-range mesh's LIVE size, read from the declared table the selector
  # indexes. Buffers are allocated at the ceiling, so this bounds only what the
  # chain reads, writes and clears — no allocation moves when the user picks a
  # different mesh.
  let lrSize = LR_GRID_SIZES[clamp(config.CONFIG.longRangeGridIndex,
    LONG_RANGE_GRID_INDEX_MIN, LONG_RANGE_GRID_INDEX_MAX)]
  let lrSpecies = config.CONFIG.speciesCount
  let lrCells = lrSize.w * lrSize.h * lrSpecies
  # Every per-particle pass dispatches at bin-count's width, the width each
  # of their SHADERS rows holds. Giving one its own width needs
  # dsParticleWorkgroups split into per-pass dispatch kinds in sim_registry.
  let workgroupSize = SHADERS[shBinCount].workgroup[0]
  let particleWorkgroups = jsCeil(particleCount.float / workgroupSize.float)
  # The scan block size is the prefix-sum-local workgroup size; the WGSL side
  # receives the same value via its WORKGROUP_SIZE placeholder.
  let scanBlockSize = SHADERS[shPrefixSumLocal].workgroup[0]
  let scanBlocks = jsCeil(numCells.float / scanBlockSize.float)

  # Grid parameters (used by bin-count and bin-scatter)
  # Layout matches GridParamsLayout in gpu_types.nim
  gridParamsData[GRID_W] = gridW
  gridParamsData[GRID_H] = gridH
  gridParamsData[GRID_PARTICLE_COUNT] = particleCount
  gridParamsFloat[GRID_WORLD_WIDTH] = width
  gridParamsFloat[GRID_WORLD_HEIGHT] = height
  queue.writeBufferTyped(buffers[ubGridParams], 0, gridParamsData)

  # Scan parameters (used by the prefix-sum passes)
  scanParamsData[SCAN_NUM_CELLS] = numCells
  scanParamsData[SCAN_NUM_BLOCKS] = scanBlocks
  queue.writeBufferTyped(buffers[ubScanParams], 0, scanParamsData)

  # Substepping: the executor runs the whole frame description framePlan.count
  # times per rendered frame, each substep advancing dt/count. The count is what
  # this frame's couplings need at this frame factor rather than a setting; past
  # the plan's ceiling it hands back the two effect-time values that hold the
  # bounds the count could not.
  let frameFactorNow = frameFactor(dt)
  advanceField(frameFactorNow)
  let framePlan = substepPlan(frameFactorNow, LiveValues(
    forces: config.CONFIG.forceStrength,
    fluid: config.CONFIG.fluidStrength,
    scent: config.CONFIG.rdFieldForce,
    deposit: config.CONFIG.rdDeposit,
    bodies: config.CONFIG.bodiesStrength,
    longRange: config.CONFIG.longRangeStrength,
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

  # Simulation parameters (used by forces)
  # Layout matches SimParamsLayout in gpu_types.nim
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
  # Copy the attraction matrix into its SIM_ATTRACTION_MATRIX_START.._END run
  for matrixSlot in 0 .. SIM_ATTRACTION_MATRIX_END - SIM_ATTRACTION_MATRIX_START:
    simParamsData[SIM_ATTRACTION_MATRIX_START + matrixSlot] = cast[JsObject](matrix[matrixSlot]).to(float)
  simParamsData[SIM_REPULSION_END] = float32(config.CONFIG.repulsionEnd)
  simParamsData[SIM_ATTRACTION_PEAK] = float32(config.CONFIG.attractionPeak)
  simParamsUint[SIM_FORCE_MODEL] = uint32(config.CONFIG.forceModel)  # 0=polynomial, 1=exponential
  simParamsData[SIM_EXP_ALPHA] = float32(config.CONFIG.expRepulsionAlpha)
  simParamsData[SIM_EXP_BETA] = float32(config.CONFIG.expAttractionBeta)
  simParamsData[SIM_MOUSE_RANGE] = mouseRange
  # SPH fluid params (read by forces-sph.wgsl; ignored by forces.wgsl).
  # gamma is the fixed Tait exponent from sph_core, not a live CONFIG value.
  simParamsData[SIM_SPH_REST_DENSITY] = float32(config.CONFIG.sphRestDensity)
  # The plan's stiffness, which is the stored one until the substep count
  # clamps and the fluid has to be served what that count holds still at.
  simParamsData[SIM_SPH_STIFFNESS] = float32(framePlan.effStiffness)
  simParamsData[SIM_SPH_GAMMA] = float32(SPH_DEFAULT_GAMMA)
  simParamsData[SIM_SPH_VISCOSITY] = float32(config.CONFIG.sphViscosity)
  # The smoothing gain for this frame's own substep clock, read once and multiplied into
  # every pair's smoothing coefficient in forces-sph.wgsl.
  simParamsData[SIM_SPH_SMOOTH_GAIN] = float32(framePlan.effSmoothGain)

  # Crowding: how hard local density attenuates the attractive half of the
  # species force. Zero is the force law without it.
  simParamsData[SIM_CROWDING_STRENGTH] = float32(config.CONFIG.crowdingStrength)

  # The fraction of the interaction radius the fluid's kernel spans. One is the
  # whole radius; the range caps it there, so the smoothing radius can never
  # exceed the sweep's reach.
  simParamsData[SIM_SPH_RADIUS_FRACTION] =
    float32(config.CONFIG.sphRadiusFraction)

  # The crowd density attraction starts fading at, recomputed here because
  # the count, the radius and the world size all move under the user's hand.
  # rMax is the radius the sweep uses, so the onset is measured over the same
  # neighbourhood forces.wgsl counts.
  let onset = float32(crowdOnset(CrowdOnsetWorld(
    particleCount: particleCount,
    interactionRadius: rMax,
    worldWidth: width,
    worldHeight: height,
    repulsionEnd: float(config.CONFIG.repulsionEnd))))
  simParamsData[SIM_CROWD_ONSET] = onset
  queue.writeBufferTyped(buffers[ubSimParams], 0, simParamsData)

  # Layout matches IntegrationParams indices in gpu_types.nim
  integrationParamsData[INTEG_WORLD_WIDTH] = width
  integrationParamsData[INTEG_WORLD_HEIGHT] = height
  let clock = integrationUniforms(float32(substepFrameFactor), float32(retention),
    float32(shader_config.activeConfig.tuning.densitySmoothFactor))
  integrationParamsData[INTEG_FRICTION] = clock.retention
  # The plan's Max Velocity, which is the stored one until the substep count
  # clamps and the travel bound has to be held by the speed instead.
  integrationParamsData[INTEG_MAX_VELOCITY] =
    float32(framePlan.effMaxVelocity)
  integrationParamsUint[INTEG_PARTICLE_COUNT] = particleCount
  # The one time factor a particle's velocity receives: every writer
  # accumulates per reference frame.
  integrationParamsData[INTEG_FRAME_FACTOR] = clock.frameFactor
  integrationParamsData[INTEG_FORCE_GAIN] = clock.forceGain
  integrationParamsData[INTEG_DENSITY_CARRY] = clock.densityCarry
  integrationParamsData[INTEG_STEP_BOUND] = clock.stepBound
  queue.writeBufferTyped(buffers[ubIntegrationParams], 0, integrationParamsData)

  # Field parameters. feed, kill, deposit, and field force are the live UI
  # knobs, descriptor-clamped in web_api before they reach CONFIG; the diffusion
  # rates and timestep come from field_core (the natively-tested authority)
  # because the shader's stability depends on them and no slider offers them.
  #
  # Unguarded, because the field belongs to the world and evolves at every
  # setting of every strength. A guard here starves a live pass of its
  # parameters whenever chemistry's strengths sit at zero.
  fieldParamsData[FIELD_FEED] = float32(config.CONFIG.rdFeed)
  fieldParamsData[FIELD_KILL] = float32(config.CONFIG.rdKill)
  let diffusionRates = rdDiffusionRates(config.CONFIG.rdPatternScale)
  fieldParamsData[FIELD_DIFFUSION_A] = float32(diffusionRates.activator)
  fieldParamsData[FIELD_DIFFUSION_B] = float32(diffusionRates.inhibitor)
  fieldParamsData[FIELD_DELTA_T] = float32(RD_DELTA_T)
  # field-resolve.wgsl multiplies the deposit by the RD_DEPOSIT_FRAME_SCALE the
  # bundler substituted, which is pinned to the shipped step count. The field
  # clock moves the live count frame to frame, so the ratio here restores the
  # product: the deposit rate per FIELD STEP is what every ignition constant
  # is picked against, and holding it fixed is what keeps that count a
  # speed control rather than a second control on what it takes to ignite.
  fieldParamsData[FIELD_DEPOSIT_AMOUNT] = float32(config.CONFIG.rdDeposit *
    depositFrameScale(activeRdSteps.count) / RD_DEPOSIT_FRAME_SCALE)
  # The pattern shrinks under Pattern Scale, and its per-cell gradient grows
  # as 1/sqrt(scale) as it does; rdScentGainFactor corrects the gain so a
  # fixed strength keeps the push it had at scale 1.
  fieldParamsData[FIELD_FORCE_SCALE] = float32(config.CONFIG.rdFieldForce *
    rdScentGainFactor(config.CONFIG.rdPatternScale))
  fieldParamsData[FIELD_SEED_NONCE] = float32(fieldSeedNonce)
  queue.writeBufferTyped(buffers[ubFieldParams], 0, fieldParamsData)

  # Per-species chemistry. The CPU array interleaves (secretion, tropism)
  # per species; the uniform holds them as two parallel channels, so this
  # write de-interleaves. Slots past the active speciesCount carry their
  # defaults and are never indexed — no particle holds a species above the
  # count — but they are written anyway so the uniform never contains
  # whatever the buffer was allocated with.
  for speciesIndex in 0 ..< config.MAX_SPECIES:
    let base = speciesIndex * SPECIES_CHEMISTRY_STRIDE
    chemistryData[CHEM_SECRETION_START + speciesIndex] =
      config.SPECIES_CHEMISTRY[base + SPECIES_SECRETION_SLOT]
    chemistryData[CHEM_TROPISM_START + speciesIndex] =
      config.SPECIES_CHEMISTRY[base + SPECIES_TROPISM_SLOT]
  queue.writeBufferTyped(
    buffers[ubSpeciesChemistry], 0, chemistryData)

  # The bodies' two per-frame uploads, both unguarded by the strength. acts() is
  # the only place a strength is compared to anything, and the envelope is 128
  # bytes — cheaper than a second site that could disagree with it.
  #
  # count is every slot, not the live ones: presence is what a slot says it is,
  # and a free slot says zero, so the walk needs no second census to skip it.
  bodyParamsUint[BODY_COUNT] = uint32(MAX_BODIES)
  bodyParamsData[BODY_STRENGTH] = float32(config.CONFIG.bodiesStrength)
  bodyParamsData[BODY_WORLD_W] = width
  bodyParamsData[BODY_WORLD_H] = height
  # Both clocks, read only by body-integrate: seconds is what a body travels
  # over, frames multiplies its per-reference-frame reaction, damping and caps.
  bodyParamsData[BODY_DT_SECONDS] = substepDt
  bodyParamsData[BODY_FRAMES] = float32(substepFrameFactor)
  # The accumulator's two scales, unchanged: body-force multiplies by them to
  # encode and body-integrate divides to decode, so each scale reaches both
  # sides as one number.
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
  # The long-range mesh. The three counts bound every loop in the chain; the
  # rest arrive pre-divided so no shader in it divides.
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

  # The live count of each extent this frame, which sizes every clear and copy.
  var live = CEILINGS
  live[exParticles] = particleCount
  live[exGridCells] = numCells
  live[exScanBlocks] = scanBlocks
  # The live mesh region only: clearing the whole allocation would cost the
  # ceiling's bytes every frame however small the chosen mesh.
  live[exLrCells] = lrCells

  # The 2D field dispatch (dsFieldWorkgroups) covers FIELD_W x FIELD_H in
  # fieldStepX x fieldStepY tiles.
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

  proc resolveDispatchExtents(size: DispatchSize): (int, int, int) =
    ## The (x, y, z) a size dispatches at. The one-integer sizes resolve
    ## through sim_registry's pure path, which raises on the sizes that carry
    ## more than one dimension; those are answered here instead.
    case size
    of dsFieldWorkgroups: (fieldGroupsX, fieldGroupsY, 1)
    of dsLrRowWorkgroups: (lrSize.h, 1, lrSpecies)
    of dsLrColWorkgroups: (lrSize.w, 1, lrSpecies)
    # No species extent: the kernel pass writes every receiving species from
    # one invocation, since each receiver's value is a mix over all sources the
    # invocation already holds.
    of dsLrBinWorkgroups: (lrBinGroups, 1, 1)
    of dsParticleWorkgroups, dsScanBlocks, dsOne:
      (resolveOneDimensional(size, particleWorkgroups, scanBlocks), 1, 1)

  let commandEncoder = device.createCommandEncoderLabeled("Physics Frame Command Encoder")

  # One-shot field seed, ahead of everything else this frame. Encoded here
  # rather than at the request site because both prerequisites are only
  # guaranteed at this point: createBindGroups has run, and the fieldParams
  # uniform carrying the nonce has been written. It holds no profiler slot.
  if pendingFieldSeed:
    pendingFieldSeed = false
    let seedPassDesc = createJsObject()
    seedPassDesc["label"] = "Field Seed Compute Pass".cstring.toJs
    let seedPass = commandEncoder.beginComputePass(seedPassDesc)
    seedPass.setPipeline(pipelines[psFieldSeed])
    seedPass.setBindGroup(0, groups[psFieldSeed])
    seedPass.dispatchWorkgroups(fieldGroupsX, fieldGroupsY)
    seedPass.endPass()

  # Encode the frame description substepCount times into this one encoder. Each
  # repetition is a full physics step (grid build + scatter + forces + integrate)
  # reading and writing particlesA in place; passes in a single encoder execute
  # in order, so the substeps advance sequentially.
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
        if attachProfiling and node.profilerSlot != PROFILER_SLOT_NONE:
          gpu_profiler.attachTimestamps(passDesc, node.profilerSlot)
        let computePass = commandEncoder.beginComputePass(passDesc)
        for dispatchStep in node.dispatches:
          let pass = passByKey[dispatchStep.pipelineKey]
          computePass.setPipeline(pipelines[pass])
          computePass.setBindGroup(0, groups[pass])
          let (groupsX, groupsY, groupsZ) =
            resolveDispatchExtents(dispatchStep.size)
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

proc uploadParticleRange*(startIndex, endIndex: int) =
  ## Upload particles [startIndex, endIndex) from the CPU staging buffer into
  ## the GPU buffer, leaving every particle below startIndex untouched.
  ##
  ## Particles live on the GPU and are never read back, so cpuBuffers.particlesA
  ## is stale for anything the simulation has moved. Uploading the whole array to
  ## append particles would snap every living one back to its startup position;
  ## writing only the tail lets the population grow without the world restarting.
  if device.isNil or queue.isNil or endIndex <= startIndex:
    return
  let count = endIndex - startIndex
  let particleData = newFloat32Array(count * 8)
  let particleDataUint = newUint32Array(particleData.buffer)
  for offsetIndex in 0 ..< count:
    let sourceBase = (startIndex + offsetIndex) * 8
    let destBase = offsetIndex * 8
    particleData[destBase + 0] = cpuBuffers.particlesA[sourceBase + 0]
    particleData[destBase + 1] = cpuBuffers.particlesA[sourceBase + 1]
    particleData[destBase + 2] = cpuBuffers.particlesA[sourceBase + 2]
    particleData[destBase + 3] = cpuBuffers.particlesA[sourceBase + 3]
    particleDataUint[destBase + 4] = uint32(cpuBuffers.particlesA[sourceBase + 4])
    particleData[destBase + 5] = cpuBuffers.particlesA[sourceBase + 5]
    particleDataUint[destBase + 6] = 0
    particleDataUint[destBase + 7] = 0
  queue.writeBufferTyped(
    buffers[sbParticlesA], startIndex * 32, particleData)

proc uploadInitialData*(particleCount: int): Future[JsObject] {.async, exportc.} =
  ## Reads from CPU buffers and packs into 32-byte Particle structs.
  if device.isNil or queue.isNil:
    consoleError("Cannot upload initial data: WebGPU device not initialized".toJs)
    let resultObj = createJsObject()
    resultObj["success"] = false.toJs
    resultObj["error"] = "Device not initialized".cstring.toJs
    return resultObj

  try:
    # Each particle: 8 words (32 bytes) = pos.x, pos.y, vel.x, vel.y,
    # species (u32), density, sphDensity, crowdDensity.
    let particleData = newFloat32Array(particleCount * 8)
    let particleDataUint = newUint32Array(particleData.buffer)

    for particleIndex in 0..<particleCount:
      let baseIdx = particleIndex * 8
      particleData[baseIdx + 0] = cpuBuffers.particlesA[particleIndex * 8 + 0]  # pos.x
      particleData[baseIdx + 1] = cpuBuffers.particlesA[particleIndex * 8 + 1]  # pos.y
      particleData[baseIdx + 2] = cpuBuffers.particlesA[particleIndex * 8 + 2]  # vel.x
      particleData[baseIdx + 3] = cpuBuffers.particlesA[particleIndex * 8 + 3]  # vel.y
      particleDataUint[baseIdx + 4] = uint32(cpuBuffers.particlesA[particleIndex * 8 + 4])  # species (reinterpret as u32)
      particleData[baseIdx + 5] = cpuBuffers.particlesA[particleIndex * 8 + 5]  # density
      particleDataUint[baseIdx + 6] = 0  # sphDensity
      particleDataUint[baseIdx + 7] = 0  # crowdDensity

    let bytesTotal = particleCount * 32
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
