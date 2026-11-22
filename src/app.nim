import std/asyncjs
from std/math import sqrt
from std/jsffi import JsObject, toJs, to, `[]`, `[]=`
from std/dom import Window, requestAnimationFrame

# Imports follow the dependency chain below; alphabetizing them breaks
# compilation, since each layer imports from the layer before it.
#
# Dependency chain: config → buffers → {grid, canvas_input, web_api} → webgpu_*

# Layer 1: Configuration (no dependencies)
import config

# Layer 2: Buffers (depends on config)
import buffers

# Pure camera math (depends only on physics_core): the pointer-to-world
# conversion the physics params below go through.
import camera_core

# The camera's self-motion (pure, depends on camera_core): the per-frame
# advance the loop applies to the live camera.
import camera_drift

# Shader tuning constants (pure): the mouse-range base the per-frame
# zoom-scaled radius divides.
import shader_config

# Reference-frame arithmetic (pure): dt as a multiple of the reference frame,
# read by the render call below.
from physics_core import frameFactor

# Layer 3: Browser integration modules
import grid
import canvas_input
import web_api
import audio_input
import midi_input

# Layer 4: WebGPU modules
import webgpu_init
import gpu_profiler
import webgpu_compute
import webgpu_render

# Layer 5: UI state types
import ui/state/app_state
import ui/state/sim_config

from bindings/js_interop import
  console, jsRandom, newJsObject, setRandomSeed,
  setGlobal, getGlobal, consoleLog, consoleWarn, consoleError, performanceNow

from bindings/dom_extensions import
  HTMLCanvasElement, domDocument, domWindow, addEventListener

import bindings/typed_arrays

# Disambiguate newJsObject (both jsffi and js_interop export it)
proc makeJsObject(): JsObject {.importjs: "({})".}

# Bitwise OR for int truncation
proc bitwiseOr(value: float, mask: int): int {.importjs: "(#|#)".}
proc logGpuProfile(particleCount: int, gridMs: float, physicsMs: float, drawMs: float,
                   presentMs: float, bloomMs: float, fieldMs: float,
                   fluidMs: float, scentMs: float, longRangeMs: float,
                   lrForceMs: float, depositMs: float, bodiesMs: float,
                   coupledMs: float) {.importjs: "console.log('[gpu-profile] n=' + # + ' grid=' + #.toFixed(3) + 'ms physics=' + #.toFixed(3) + 'ms draw=' + #.toFixed(3) + 'ms present=' + #.toFixed(3) + 'ms bloom=' + #.toFixed(3) + 'ms field=' + #.toFixed(3) + 'ms fluid=' + #.toFixed(3) + 'ms scent=' + #.toFixed(3) + 'ms lr=' + #.toFixed(3) + 'ms lrforce=' + #.toFixed(3) + 'ms deposit=' + #.toFixed(3) + 'ms bodies=' + #.toFixed(3) + 'ms coupled=' + #.toFixed(3) + 'ms')".}
proc urlParamInt(name: cstring, fallback: int): int {.importjs: "(parseInt(new URLSearchParams(location.search).get(#)) || #)".}
proc urlParamFloat(name: cstring, fallback: float): float {.importjs: "(parseFloat(new URLSearchParams(location.search).get(#)) || #)".}
proc urlParamHas(name: cstring): bool {.importjs: "(new URLSearchParams(location.search).has(#))".}

# Runtime state aggregate (isRunning, particleCount, fps, timing, profiling).
# The exportc name keeps the JS backend from losing the global's generated
# name when it emits the forward-declared loop body at its call site.
var runtimeState {.exportc: "pgAppState".}: AppState = initAppState()

var useWebGPU* {.exportc.}: bool = false

proc canvasWidth*(): int =
  webgpu_render.canvas.width

proc canvasHeight*(): int =
  webgpu_render.canvas.height

# Loop-local timing accumulators (not part of the AppState model)
var lastTime {.exportc.}: float = 0
var frameCount {.exportc.}: int = 0
var lastFpsTime {.exportc.}: float = 0
var computeTimeMs {.exportc.}: float = 0
var gpuLogCounter {.exportc.}: int = 0
var cameraDriftState {.exportc.}: DriftState = initDriftState()
  ## What one frame of camera drift hands the next: the quiet clock and the
  ## breath it is moving through. Loop bookkeeping like lastTime above, and it
  ## holds no camera position, so nothing here duplicates the view.

# Per-frame timing staging; folded into runtimeState via withTiming each frame
var currentTiming* = initTimingState()

proc initParticles*() {.exportc.} =
  ## Positions are in WORLD coordinates (decoupled from canvas).

  let newCount = config.CONFIG.particleCount
  runtimeState = runtimeState.withParticleCount(newCount)
  let ns = config.CONFIG.speciesCount

  let worldWidth = config.WORLD_W
  let worldHeight = config.WORLD_H

  # The GPU-owned density channels (sphDensity, crowdDensity) are left at the
  # zero the shared buffer was allocated with — no CPU writer touches either
  # slot, so a fresh world starts uncrowded and the integrate pass fills them
  # from the first frame onward.
  for particleIndex in 0 ..< newCount:
    let base = particleIndex * buffers.FLOATS_PER_PARTICLE
    buffers.particlesA[base + buffers.FIELD_POS_X] = jsRandom() * worldWidth
    buffers.particlesA[base + buffers.FIELD_POS_Y] = jsRandom() * worldHeight
    buffers.particlesA[base + buffers.FIELD_VEL_X] = (jsRandom() - 0.5) * 2.0
    buffers.particlesA[base + buffers.FIELD_VEL_Y] = (jsRandom() - 0.5) * 2.0
    buffers.particlesA[base + buffers.FIELD_SPECIES] = float32(particleIndex mod ns)
    buffers.particlesA[base + buffers.FIELD_DENSITY] = 0.0

  # Fisher-Yates shuffle for even species distribution
  for shuffleIndex in countdown(newCount - 1, 1):
    let swapIndex = bitwiseOr(jsRandom() * float(shuffleIndex + 1), 0)
    let shuffleBase = shuffleIndex * buffers.FLOATS_PER_PARTICLE + buffers.FIELD_SPECIES
    let swapBase = swapIndex * buffers.FLOATS_PER_PARTICLE + buffers.FIELD_SPECIES
    let tempSpecies = buffers.particlesA[shuffleBase]
    buffers.particlesA[shuffleBase] = buffers.particlesA[swapBase]
    buffers.particlesA[swapBase] = tempSpecies

  if useWebGPU:
    discard webgpu_compute.uploadInitialData(newCount)

proc resizeParticles*() {.exportc.} =
  ## Change how many particles the world runs without restarting it, so the
  ## slider can feed a settled world or thin a clogged one. The reset control is
  ## how you ask for a fresh world.
  ##
  ## Lowering the count keeps every survivor where it is — the simulation just
  ## stops iterating past the new count. Raising it seeds and uploads only the
  ## arrivals, leaving the living population untouched.
  let previousCount = runtimeState.particleCount
  let newCount = config.CONFIG.particleCount
  if newCount == previousCount:
    return
  runtimeState = runtimeState.withParticleCount(newCount)
  if newCount < previousCount:
    return

  let ns = config.CONFIG.speciesCount
  for particleIndex in previousCount ..< newCount:
    let base = particleIndex * buffers.FLOATS_PER_PARTICLE
    buffers.particlesA[base + buffers.FIELD_POS_X] = jsRandom() * config.WORLD_W
    buffers.particlesA[base + buffers.FIELD_POS_Y] = jsRandom() * config.WORLD_H
    buffers.particlesA[base + buffers.FIELD_VEL_X] = (jsRandom() - 0.5) * 2.0
    buffers.particlesA[base + buffers.FIELD_VEL_Y] = (jsRandom() - 0.5) * 2.0
    # Species drawn at random rather than round-robin. The arrivals are joining
    # a population whose species balance the user may have already shifted, and
    # a deterministic cycle over a handful of new particles would bias whichever
    # species the cycle happened to start on.
    buffers.particlesA[base + buffers.FIELD_SPECIES] =
      float32(bitwiseOr(jsRandom() * float(ns), 0))
    buffers.particlesA[base + buffers.FIELD_DENSITY] = 0.0

  if useWebGPU:
    webgpu_compute.uploadParticleRange(previousCount, newCount)

proc resetParticles*() {.exportc.} =
  initParticles()  # also triggers the GPU upload

proc physics(dt: float): Future[void] {.async.} =
  let physicsStart = performanceNow()

  if not (useWebGPU and webgpu_compute.isPipelineReady):
    consoleWarn(toJs("WebGPU not ready - skipping physics frame"))
    return

  # Sorting runs in the GPU bin-count/prefix-sum/bin-scatter passes; this only
  # sizes the grid.
  let gridResult = grid.computeGridDimensions(canvasWidth(), canvasHeight())
  currentTiming.gridTimeMs = 0  # Grid built on GPU

  let tPhysics0 = performanceNow()

  let params = makeJsObject()
  params["dt"] = toJs(dt)
  params["particleCount"] = toJs(runtimeState.particleCount)
  params["width"] = toJs(config.WORLD_W)
  params["height"] = toJs(config.WORLD_H)
  params["gridW"] = gridResult["gridW"]
  params["gridH"] = gridResult["gridH"]
  params["rMax"] = toJs(config.CONFIG.interactionRadius)
  params["fMul"] = toJs(config.CONFIG.forceStrength)
  params["friction"] = toJs(1.0 - config.CONFIG.friction)
  # The cursor passes through the live camera, so the force lands under it at
  # any pan or zoom. forces.wgsl expects world space; its single-step toroidal
  # wrap covers the transformed range because the camera centre stays wrapped
  # in [0, worldSize).
  let camera = webgpu_render.camera()
  let mouseWorld = screenPixelToWorld(
    float32(canvas_input.getMouseX()), float32(canvas_input.getMouseY()),
    float32(canvasWidth()), float32(canvasHeight()),
    camera, float32(config.WORLD_W), float32(config.WORLD_H))
  params["mouseX"] = toJs(mouseWorld.x)
  params["mouseY"] = toJs(mouseWorld.y)
  params["mouseDown"] = toJs(if canvas_input.getMouseDown(): 1 else: 0)
  params["mouseRightDown"] = toJs(if canvas_input.getMouseRightDown(): 1 else: 0)
  # The influence radius shrinks in world units as the camera closes in, so
  # the disc the user sees keeps one size at every zoom. At zoom 1 this is
  # exactly the 300-unit base. The blast radius stays world-fixed: a blast is
  # a world event, not a screen one.
  params["mouseRange"] =
    toJs(sqrt(shader_config.getTunableFloat("MOUSE_RANGE_SQ")) /
      float(camera.zoom))
  # Blast coordinates are world-space already, converted at capture in
  # canvas_input: a blast pins a past click to the world, so panning during
  # its decay must not drag it with the screen.
  params["blastX"] = toJs(canvas_input.getBlastX())
  params["blastY"] = toJs(canvas_input.getBlastY())
  params["blastStrength"] = toJs(canvas_input.getBlastStrength())
  params["matrix"] = toJs(buffers.matrix)

  await webgpu_compute.runPhysicsFrame(params)

  canvas_input.updateInputState()

  currentTiming.physicsTimeMs = performanceNow() - tPhysics0
  currentTiming.integrationTimeMs = 0  # Integration happens on GPU

  computeTimeMs = performanceNow() - physicsStart

proc loop(now: float): Future[void] {.async.}

proc loop(now: float): Future[void] {.async.} =
  ## Main animation loop.

  if not runtimeState.isRunning: return

  let frameStart = performanceNow()

  # Compute delta time, capped to prevent spiral of death
  let rawDt = (now - lastTime) / 1000.0
  let cappedDt = if rawDt > 0.05: 0.05 else: rawDt
  let dt = cappedDt * config.CONFIG.timeScale
  lastTime = now

  # The camera's own weather, on the same wall clock as the mapping flush. The
  # touch stamp is taken every frame, drifting or not, so a gesture from before
  # the toggle went on does not cost the quiet interval after it.
  let cameraTouched = canvas_input.takeCameraTouch()
  if config.CONFIG.cameraDrift:
    # Ahead of physics, which reads the live camera to place the cursor in the
    # world and to shrink the mouse influence by zoom.
    let advanced = driftAdvance(cameraDriftState, webgpu_render.camera(),
      config.CONFIG.cameraDriftSpeed, cappedDt, cameraTouched,
      float32(config.WORLD_W), float32(config.WORLD_H))
    cameraDriftState = advanced.state
    webgpu_render.setCamera(advanced.camera)

  # On the wall clock (cappedDt), not the timeScale-scaled dt: the analyser
  # reports what the room is doing right now.
  audio_input.pollAudioFrame(cappedDt)

  # The mapping, after every family has delivered for this frame and before
  # physics runs against what it writes. On the same wall clock as the audio
  # poll and the drifts above (cappedDt): a tour named in minutes takes that
  # many minutes whatever timeScale is doing, and a row's envelope is a span of
  # real time.
  web_api.flushMatrix(cappedDt)

  # The bodies age on that same wall clock, and the world lights its own on it:
  # a lifetime in seconds means seconds whatever Time Scale says, and capped
  # delta means a stalled frame neither retires a body nobody watched live nor
  # fires a burst of new ones to catch up.
  webgpu_compute.advanceBodies(cappedDt)

  await physics(dt)

  # Render using WebGPU - data stays on GPU, no readback needed. Render/glow
  # bind groups are built once at init (webgpu_render.initWebGPURender);
  # nothing about them varies per frame, so they are never rebuilt here.
  webgpu_render.render(runtimeState.particleCount, frameFactor(dt))

  currentTiming.frameTimeMs = performanceNow() - frameStart
  currentTiming.computeTimeMs = computeTimeMs

  runtimeState = runtimeState.withTiming(currentTiming).accumulateProfiling()

  frameCount = frameCount + 1
  if now - lastFpsTime > 500.0:
    runtimeState = runtimeState.withFps(
      bitwiseOr(float(frameCount * 1000) / (now - lastFpsTime), 0))
    frameCount = 0
    lastFpsTime = now
    var gpuGridMs = 0.0
    var gpuPhysicsMs = 0.0
    var gpuDrawMs = 0.0
    var gpuPresentMs = 0.0
    var gpuFieldMs = 0.0
    var gpuLongRangeMs = 0.0
    var gpuBodiesMs = 0.0
    if gpu_profiler.isActive():
      # Grid build and the field are both world-intrinsic, so both slots carry
      # a real number every frame. They stay separate so neither time can
      # stand in for the other.
      gpuGridMs = gpu_profiler.passTimeMs(gpu_profiler.passGridBuild)
      # Force pass plus integrate. They are separate slots because composable
      # frames put the field passes between them, but "physics" means both,
      # and splitting the reported number would silently break every
      # comparison against a recorded baseline.
      gpuPhysicsMs = gpu_profiler.passTimeMs(gpu_profiler.passPhysics) +
        gpu_profiler.passTimeMs(gpu_profiler.passIntegrate)
      gpuDrawMs = gpu_profiler.passTimeMs(gpu_profiler.passDraw)
      gpuPresentMs = gpu_profiler.passTimeMs(gpu_profiler.passPresent)
      gpuFieldMs = gpu_profiler.passTimeMs(gpu_profiler.passField)
      # At strength 0 the bloom passes are skipped, and the slot would keep
      # its last average.
      let bloomMs =
        if config.CONFIG.bloomIntensity == 0.0: 0.0
        else: gpu_profiler.passTimeMs(gpu_profiler.passBloom)
      let gpuFluidMs = gpu_profiler.passTimeMs(gpu_profiler.passFluid)
      let gpuScentMs = gpu_profiler.passTimeMs(gpu_profiler.passScent)
      let gpuLrForceMs = gpu_profiler.passTimeMs(gpu_profiler.passLrForce)
      let gpuDepositMs = gpu_profiler.passTimeMs(gpu_profiler.passDeposit)
      # A skipped pass writes no timestamps and readback keeps the slot's last
      # average, so after a strength returns to zero these hold a stale figure.
      gpuLongRangeMs = gpu_profiler.passTimeMs(gpu_profiler.passLongRange)
      gpuBodiesMs = gpu_profiler.passTimeMs(gpu_profiler.passBodies)
      let gpuCoupledMs = gpuPhysicsMs + gpuFluidMs + gpuScentMs +
        gpuLongRangeMs + gpuLrForceMs + gpuDepositMs + gpuBodiesMs
      # Leave a capturable baseline record in the console every ~5s
      gpuLogCounter = gpuLogCounter + 1
      if gpuLogCounter >= 10:
        gpuLogCounter = 0
        logGpuProfile(runtimeState.particleCount, gpuGridMs, gpuPhysicsMs,
          gpuDrawMs, gpuPresentMs, bloomMs, gpuFieldMs, gpuFluidMs, gpuScentMs,
          gpuLongRangeMs, gpuLrForceMs, gpuDepositMs, gpuBodiesMs, gpuCoupledMs)
    web_api.pushStats(runtimeState.fps, runtimeState.particleCount, 0,
      computeTimeMs, gpuGridMs, gpuPhysicsMs, gpuDrawMs, gpuPresentMs,
      gpuFieldMs, gpuLongRangeMs, gpuBodiesMs,
      webgpu_compute.latestFieldAliveCells())

  if runtimeState.profiling.frameCount >= 60:
    runtimeState = runtimeState.resetProfiling()

  discard domWindow.requestAnimationFrame(proc(timestamp: float) = discard loop(timestamp))

proc init(): Future[void] {.async, exportc.} =
  ## Requires WebGPU; there is no fallback path.

  # Before anything can wait: the connect affordance answers Unavailable until
  # the transport is wired, and the panel is live while WebGPU is still
  # initializing below.
  midi_input.wireMidiControl()

  # Optional ?n=<count> URL override for profiling runs at a chosen scale
  let requestedCount = urlParamInt("n", config.CONFIG.particleCount)
  let clampedCount = clamp(requestedCount, 1000, config.MAX_PARTICLES)
  web_api.updateSimulation(proc(simState: var SimulationState) =
    simState.particleCount = clampedCount)

  # Optional ?seed=<int> URL override for deterministic init: routes
  # jsRandom() (matrix randomization, particle init/shuffle) through a
  # seeded PRNG instead of Math.random(), so two loads with the same seed
  # produce an identical matrix and identical initial particle state. Set
  # before any randomness is drawn below. Absent: unchanged Math.random()
  # behavior. This is a machine interface (test harness) - no UI surface.
  if urlParamHas("seed"):
    setRandomSeed(urlParamInt("seed", 0))

  buffers.allocateBuffers()

  consoleLog(toJs("Initializing WebGPU..."))
  let webgpuResult = await webgpu_init.initWebGPU()
  if not webgpuResult["success"].to(bool):
    consoleError(toJs("WebGPU initialization failed:"), webgpuResult["error"])
    consoleError(toJs("This application requires WebGPU. Please use a browser with WebGPU support."))
    web_api.showWebGpuRequiredOverlay()
    return

  consoleLog(toJs("WebGPU device acquired:"), webgpuResult["info"])

  gpu_profiler.initProfiler()

  consoleLog(toJs("Initializing WebGPU compute pipelines..."))
  let pipelineResult = await webgpu_compute.initPipelines()
  if not pipelineResult["success"].to(bool):
    consoleError(toJs("WebGPU pipeline initialization failed:"), pipelineResult["error"])
    web_api.showWebGpuRequiredOverlay()
    return

  consoleLog(toJs("WebGPU compute pipelines ready:"), pipelineResult["info"])
  useWebGPU = true
  consoleLog(toJs("Physics acceleration: WebGPU compute shaders"))

  consoleLog(toJs("Initializing WebGPU render pipeline..."))
  if not webgpu_render.initWebGPURender():
    consoleError(toJs("WebGPU render pipeline initialization failed."))
    web_api.showWebGpuRequiredOverlay()
    return
  consoleLog(toJs("WebGPU rendering: ENABLED (zero CPU readback)"))

  canvas_input.setInitParticlesCallback(initParticles)
  canvas_input.setResizeParticlesCallback(resizeParticles)
  canvas_input.setResizeCallback(webgpu_render.resize)
  canvas_input.setReseedFieldCallback(webgpu_compute.requestFieldSeed)
  canvas_input.setIgniteBodyCallback(webgpu_compute.igniteBody)
  # Camera hooks. canvas_input sits a layer below webgpu_render and cannot read
  # the camera directly, so the wheel and key handlers reach it through these.
  # Wired BEFORE setupEvents, so no event can arrive against a nil hook.
  canvas_input.cameraGetter = webgpu_render.camera
  canvas_input.cameraSetter = webgpu_render.setCamera
  canvas_input.setupEvents(cast[JsObject](webgpu_render.canvas))

  # A strength crossing zero drives the compute executor's frame description.
  subscribeSimple(sim_config.worldCouplings, proc(couplings: WorldCouplings) =
    webgpu_compute.setCouplings(couplings))

  web_api.randomizeMatrix()

  initParticles()

  consoleLog(toJs("Uploading initial particle data to GPU..."))
  let uploadResult = await webgpu_compute.uploadInitialData(runtimeState.particleCount)
  if not uploadResult["success"].to(bool):
    consoleError(toJs("Failed to upload initial data:"), uploadResult["error"])
    return

  consoleLog(toJs("Initial data uploaded to GPU"))

  # Optional ?bloom=<strength> URL override (machine interface, like ?n= and
  # ?seed=, never a user-facing surface), clamped as the slider clamps it.
  if urlParamHas("bloom"):
    web_api.setBloomStrength(urlParamFloat("bloom", 0.0))

  lastTime = performanceNow()
  lastFpsTime = lastTime
  runtimeState = runtimeState.withRunning(true)
  discard domWindow.requestAnimationFrame(proc(timestamp: float) = discard loop(timestamp))

  # Buffers and pipelines exist now; release gardenAPI consumers waiting on
  # matrix/COLORS/stats access.
  web_api.signalReady()

domDocument.addEventListener("DOMContentLoaded", proc() = discard init())
