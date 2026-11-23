import std/asyncjs
from std/math import sqrt
from std/jsffi import JsObject, toJs, to, `[]`, `[]=`
from std/dom import Window, requestAnimationFrame

import world/config

import runtime/buffers

import core/camera_core

import world/camera_drift

import gpu/shader_config

from core/physics_core import frameFactor

import world/grid
import runtime/canvas_input
import api/web_api
import audio_input
import midi_input

import runtime/webgpu_init
import runtime/gpu_profiler
import runtime/webgpu_compute
import runtime/webgpu_render

import world/app_state
import control/sim_config

from bindings/js_interop import
  console, jsRandom, newJsObject, setRandomSeed,
  setGlobal, getGlobal, consoleLog, consoleWarn, consoleError, performanceNow

from bindings/dom_extensions import
  HTMLCanvasElement, domDocument, domWindow, addEventListener

import bindings/typed_arrays

# Disambiguate newJsObject (both jsffi and js_interop export it)
proc makeJsObject(): JsObject {.importjs: "({})".}

proc bitwiseOr(value: float, mask: int): int {.importjs: "(#|#)".}
proc logLine(line: cstring) {.importjs: "console.log(#)".}
proc toFixed3(value: float): cstring {.importjs: "#.toFixed(3)".}
proc urlParamInt(name: cstring, fallback: int): int {.importjs: "(parseInt(new URLSearchParams(location.search).get(#)) || #)".}
proc urlParamFloat(name: cstring, fallback: float): float {.importjs: "(parseFloat(new URLSearchParams(location.search).get(#)) || #)".}
proc urlParamHas(name: cstring): bool {.importjs: "(new URLSearchParams(location.search).has(#))".}

proc physicsMs(): float =
  ## The sweep plus integrate: separate nodes because the field passes run
  ## between them, one figure because every recorded baseline holds the sum.
  gpu_profiler.passTimeMs(slot(ndPhysics)) +
    gpu_profiler.passTimeMs(slot(ndIntegrate))

proc gpuProfileLine(particleCount: int): string =
  # A skipped pass writes no timestamps and readback keeps the slot's last
  # average, so after a strength returns to zero its node holds a stale figure.
  result = "[gpu-profile] n=" & $particleCount
  var coupledMs = 0.0
  for node in Node:
    if node == ndIntegrate:
      continue
    let ms =
      if node == ndPhysics: physicsMs()
      else: gpu_profiler.passTimeMs(slot(node))
    if node == ndPhysics or NODES[node].owner != owWorld:
      coupledMs += ms
    result.add " " & $node & "=" & $toFixed3(ms) & "ms"
  for span in RenderSpan:
    # At strength 0 the bloom passes are skipped, and the slot would keep its
    # last average.
    let ms =
      if span == spBloom and config.CONFIG.bloomIntensity == 0.0: 0.0
      else: gpu_profiler.passTimeMs(slot(span))
    result.add " " & $span & "=" & $toFixed3(ms) & "ms"
  result.add " coupled=" & $toFixed3(coupledMs) & "ms"

# The exportc name keeps the JS backend from losing the global's generated name
# when it emits the forward-declared loop body at its call site.
var runtimeState {.exportc: "pgAppState".}: AppState = initAppState()

var useWebGPU*: bool = false

proc canvasWidth*(): int =
  webgpu_render.canvas.width

proc canvasHeight*(): int =
  webgpu_render.canvas.height

var lastTime: float = 0
var frameCount: int = 0
var lastFpsTime: float = 0
var computeTimeMs: float = 0
var gpuLogCounter: int = 0
var cameraDriftState: DriftState = initDriftState()
  ## What one frame of camera drift hands the next: the quiet clock and the breath
  ## it is moving through. It holds no camera position.

var currentTiming* = initTimingState()

proc initParticles*() =
  ## Positions are in WORLD coordinates (decoupled from canvas).

  let newCount = config.CONFIG.particleCount
  runtimeState = runtimeState.withParticleCount(newCount)
  let ns = config.CONFIG.speciesCount

  let worldWidth = config.WORLD_W
  let worldHeight = config.WORLD_H

  # The GPU-owned density channels stay at the zero the shared buffer was
  # allocated with: no CPU writer touches them, so a fresh world starts uncrowded
  # and the integrate pass fills them.
  for particleIndex in 0 ..< newCount:
    let base = particleIndex * buffers.FLOATS_PER_PARTICLE
    buffers.particlesA[base + buffers.FIELD_POS_X] = jsRandom() * worldWidth
    buffers.particlesA[base + buffers.FIELD_POS_Y] = jsRandom() * worldHeight
    buffers.particlesA[base + buffers.FIELD_VEL_X] = (jsRandom() - 0.5) * 2.0
    buffers.particlesA[base + buffers.FIELD_VEL_Y] = (jsRandom() - 0.5) * 2.0
    buffers.particlesA[base + buffers.FIELD_SPECIES] = float32(particleIndex mod ns)
    buffers.particlesA[base + buffers.FIELD_DENSITY] = 0.0

  for shuffleIndex in countdown(newCount - 1, 1):
    let swapIndex = bitwiseOr(jsRandom() * float(shuffleIndex + 1), 0)
    let shuffleBase = shuffleIndex * buffers.FLOATS_PER_PARTICLE + buffers.FIELD_SPECIES
    let swapBase = swapIndex * buffers.FLOATS_PER_PARTICLE + buffers.FIELD_SPECIES
    let tempSpecies = buffers.particlesA[shuffleBase]
    buffers.particlesA[shuffleBase] = buffers.particlesA[swapBase]
    buffers.particlesA[swapBase] = tempSpecies

  if useWebGPU:
    discard webgpu_compute.uploadInitialData(newCount)

proc resizeParticles*() =
  ## Changes the particle count without restarting the world. Lowering keeps every
  ## survivor in place; raising seeds and uploads only the arrivals.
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
    # Species drawn at random, not round-robin: the arrivals join a population
    # whose balance the user may have shifted, and a cycle over a few particles
    # would bias its starting species.
    buffers.particlesA[base + buffers.FIELD_SPECIES] =
      float32(bitwiseOr(jsRandom() * float(ns), 0))
    buffers.particlesA[base + buffers.FIELD_DENSITY] = 0.0

  if useWebGPU:
    webgpu_compute.uploadParticleRange(previousCount, newCount)

proc resetParticles*() =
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

  # After every family has delivered and before physics runs against what the
  # mapping writes. On the wall clock (cappedDt): a tour named in minutes takes
  # that long whatever timeScale does, and a row's envelope is a span of real
  # time.
  web_api.flushMatrix(cappedDt)

  # The bodies age on the same wall clock, and the world lights its own on it: a
  # stalled frame neither retires a body nobody watched live nor fires a burst to
  # catch up.
  webgpu_compute.advanceBodies(cappedDt)

  await physics(dt)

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
      gpuGridMs = gpu_profiler.passTimeMs(gpu_profiler.passGridBuild)
      gpuPhysicsMs = physicsMs()
      gpuDrawMs = gpu_profiler.passTimeMs(gpu_profiler.passDraw)
      gpuPresentMs = gpu_profiler.passTimeMs(gpu_profiler.passPresent)
      gpuFieldMs = gpu_profiler.passTimeMs(gpu_profiler.passField)
      gpuLongRangeMs = gpu_profiler.passTimeMs(gpu_profiler.passLongRange)
      gpuBodiesMs = gpu_profiler.passTimeMs(gpu_profiler.passBodies)
      # Leave a capturable baseline record in the console every ~5s
      gpuLogCounter = gpuLogCounter + 1
      if gpuLogCounter >= 10:
        gpuLogCounter = 0
        logLine(cstring(gpuProfileLine(runtimeState.particleCount)))
    web_api.pushStats(runtimeState.fps, runtimeState.particleCount, 0,
      computeTimeMs, gpuGridMs, gpuPhysicsMs, gpuDrawMs, gpuPresentMs,
      gpuFieldMs, gpuLongRangeMs, gpuBodiesMs,
      webgpu_compute.latestFieldAliveCells())

  if runtimeState.profiling.frameCount >= 60:
    runtimeState = runtimeState.resetProfiling()

  discard domWindow.requestAnimationFrame(proc(timestamp: float) = discard loop(timestamp))

proc init(): Future[void] {.async.} =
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

  # Optional ?seed=<int> routes jsRandom() through a seeded PRNG, so two loads
  # with the same seed give an identical matrix and initial particles. Set before
  # any randomness is drawn. A machine interface for test harnesses; no UI
  # surface.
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
  # After initWebGPURender, so every camera event lands on the seeded view.
  canvas_input.setupEvents(cast[JsObject](webgpu_render.canvas))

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

  # Buffers and pipelines exist now; releases gardenAPI consumers waiting on
  # matrix/COLORS/stats.
  web_api.signalReady()

domDocument.addEventListener("DOMContentLoaded", proc() = discard init())
