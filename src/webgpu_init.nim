# WebGPU adapter and device acquisition, and one GPU buffer per buffer row of
# gpu_resources.RESOURCES, with a graceful "unavailable" result when the
# browser lacks WebGPU.

from std/jsffi import JsObject, toJs, `[]`, `[]=`
import std/asyncjs
import bindings/js_interop
import bindings/webgpu
import memory_layout
import field_core
import gpu_resources
import gpu_passes

proc makeJsObject(): JsObject {.importjs: "({})".}
proc makeJsArray(): JsObject {.importjs: "([])".}
proc push(arr: JsObject, item: JsObject): int {.importjs: "#.push(#)", discardable.}

type
  InitResult* = ref object of JsObject
    success* {.importjs: "success".}: bool
    error* {.importjs: "error".}: cstring
    info* {.importjs: "info".}: JsObject

proc jsCeilDiv*(numerator, denominator: int): int {.importjs: "Math.ceil(# / #)".}
proc makeFeatureList(name: cstring): JsObject {.importjs: "[#]".}

var adapter* {.exportc.}: GPUAdapter = nil
var device* {.exportc.}: GPUDevice = nil
var queue* {.exportc.}: GPUQueue = nil
var buffers*: array[Resource, GPUBuffer]
  ## One buffer per storage and uniform row; nil at texture and sampler rows.
var views*: array[Resource, JsObject]
  ## The texture view or sampler bound at each texture and sampler row.
var fieldAliveReadback*: GPUBuffer = nil
  ## The MAP_READ staging copy of sbFieldAlive.
var isWebGPUAvailable* {.exportc.}: bool = false
var hasTimestampQuery* {.exportc.}: bool = false

# The field lives in two rgba16float ping-pong storage textures (.r = activator,
# .g = inhibitor; .ba unused padding), FIELD_W x FIELD_H, spanning the full world
# rect. rgba16float rather than rg16float because core WebGPU requires the
# optional "texture-formats-tier1" feature for rg16float write-only storage
# binding, while rgba16float's is unconditional:
# https://www.w3.org/TR/webgpu/#texture-format-caps. This is the app's only
# use of STORAGE_BINDING: the rd-step / resolve passes sample one texture and
# write the other. fieldTextureA, bound as txFieldFront, is the fixed front
# the force pass always reads; fieldTextureB, bound as txFieldTrail, is the
# scratch the ping-pong bounces through (see field-resolve.wgsl for why the
# half-float format forces a ping-pong rather than an in-place update).
var fieldTextureA {.exportc: "pgFieldTextureA".}: GPUTexture = nil
var fieldTextureB {.exportc: "pgFieldTextureB".}: GPUTexture = nil
var fieldViewA {.exportc: "pgFieldViewA".}: GPUTextureView = nil
var fieldViewB {.exportc: "pgFieldViewB".}: GPUTextureView = nil

proc createFieldResources() =
  ## (Re)create the reaction-diffusion field textures, then clear them and
  ## the deposit buffer. Called once from initWebGPU after the buffers exist.
  if not fieldTextureA.isNil: fieldTextureA.destroy()
  if not fieldTextureB.isNil: fieldTextureB.destroy()

  let fieldUsage = bitwiseOr(bitwiseOr(
    gpuTextureUsageStorageBinding, gpuTextureUsageTextureBinding),
    gpuTextureUsageRenderAttachment)

  proc createFieldTexture(label: cstring): GPUTexture =
    let desc = makeJsObject()
    let size = makeJsObject()
    size["width".cstring] = FIELD_W.toJs
    size["height".cstring] = FIELD_H.toJs
    desc["size".cstring] = size
    desc["format".cstring] = "rgba16float".cstring.toJs
    desc["usage".cstring] = fieldUsage.toJs
    desc["label".cstring] = label.toJs
    return device.createTexture(desc)

  fieldTextureA = createFieldTexture("RD Field A (front)")
  fieldTextureB = createFieldTexture("RD Field B (trailing)")
  fieldViewA = fieldTextureA.createView()
  fieldViewB = fieldTextureB.createView()
  views[txFieldFront] = fieldViewA.toJs
  views[txFieldTrail] = fieldViewB.toJs

  # Clear both field textures to (activator=1, inhibitor=0) via a render-pass
  # clear (rgba16float is renderable). This is the PRE-SEED BASELINE, not the
  # seed: it is Gray-Scott's trivial fixed point, inert for any feed/kill, and
  # the field stays exactly here until particle deposits lift it off, or
  # field-seed.wgsl writes a pattern over it on a reset or a deliberate scatter.
  # What this clear guarantees is a defined starting state, so a frame encoded
  # before the first deposit reads sane values rather than uninitialized texture
  # memory. Also zero the deposit buffer so frame 0 folds no garbage.
  let seedEncoder = device.createCommandEncoderLabeled("RD Field Seed")

  proc clearFieldTexture(view: GPUTextureView, label: cstring) =
    let passDesc = makeJsObject()
    passDesc["label".cstring] = label.toJs
    let attachments = makeJsArray()
    let attachment = makeJsObject()
    attachment["view".cstring] = view.toJs
    attachment["loadOp".cstring] = "clear".cstring.toJs
    let seedColor = makeJsObject()
    seedColor["r".cstring] = 1.0.toJs   # activator = 1
    seedColor["g".cstring] = 0.0.toJs   # inhibitor = 0
    seedColor["b".cstring] = 0.0.toJs
    seedColor["a".cstring] = 1.0.toJs
    attachment["clearValue".cstring] = seedColor
    attachment["storeOp".cstring] = "store".cstring.toJs
    discard attachments.push(attachment.toJs)
    passDesc["colorAttachments".cstring] = attachments
    let clearPass = seedEncoder.beginRenderPass(passDesc)
    clearPass.endPass()

  clearFieldTexture(fieldViewA, "Seed RD Field A")
  clearFieldTexture(fieldViewB, "Seed RD Field B")
  seedEncoder.clearBuffer(buffers[sbFieldDeposit], 0,
    allocationBytes(sbFieldDeposit))

  let seedCommands = seedEncoder.finish()
  let seedArray = makeJsArray()
  discard seedArray.push(seedCommands.toJs)
  queue.submit(seedArray)

proc detectWebGPU*(): bool {.exportc.} =
  if not hasWebGPU():
    {.emit: "console.warn('WebGPU not supported: navigator.gpu is undefined');".}
    return false

  if not isJsFunction(navigator.gpu.toJs["requestAdapter".cstring]):
    {.emit: "console.warn('WebGPU not supported: requestAdapter method missing');".}
    return false

  return true

proc initWebGPU*(): Future[JsObject] {.async, exportc.} =
  if not detectWebGPU():
    let errorResult = makeJsObject()
    errorResult["success".cstring] = false.toJs
    errorResult["error".cstring] = "WebGPU is not available in this browser. Try Chrome 113+ or Edge 113+.".cstring.toJs
    return errorResult

  let adapterOptions = makeJsObject()
  adapterOptions["powerPreference".cstring] = "high-performance".cstring.toJs

  adapter = await navigator.gpu.requestAdapter(adapterOptions)

  if adapter.isNil or adapter.isNullOrUndefined:
    let errorResult = makeJsObject()
    errorResult["success".cstring] = false.toJs
    errorResult["error".cstring] = "Failed to obtain WebGPU adapter. Your GPU may not support WebGPU.".cstring.toJs
    return errorResult

  let adapterInfo = adapter.info
  if adapterInfo.isNullOrUndefined:
    {.emit: "console.log('WebGPU adapter acquired:', 'Info unavailable');".}
  else:
    {.emit: "console.log('WebGPU adapter acquired:', `adapterInfo`);".}

  var maxBufferSize = 0
  for resource in BufferResource:
    maxBufferSize = max(maxBufferSize, allocationBytes(resource))

  let requiredLimits = makeJsObject()
  requiredLimits["maxBufferSize".cstring] = toJs(maxBufferSize * 2)  # 2x headroom
  requiredLimits["maxStorageBufferBindingSize".cstring] = toJs(maxBufferSize * 2)
  requiredLimits["maxComputeWorkgroupSizeX".cstring] = toJs(256)
  requiredLimits["maxComputeWorkgroupsPerDimension".cstring] = toJs(jsCeilDiv(memory_layout.MAX_PARTICLES, 256))

  let deviceDescriptor = makeJsObject()
  deviceDescriptor["requiredLimits".cstring] = requiredLimits

  # timestamp-query is optional: request it when the adapter offers it,
  # degrade to CPU-side performance.now timing otherwise.
  hasTimestampQuery = adapter.hasFeature("timestamp-query")
  if hasTimestampQuery:
    deviceDescriptor["requiredFeatures".cstring] = makeFeatureList("timestamp-query")
    {.emit: "console.log('GPU timestamp-query: enabled');".}
  else:
    {.emit: "console.log('GPU timestamp-query: unavailable, per-pass GPU timing disabled');".}

  device = await adapter.requestDevice(deviceDescriptor)

  if device.isNil or device.isNullOrUndefined:
    let errorResult = makeJsObject()
    errorResult["success".cstring] = false.toJs
    errorResult["error".cstring] = "Failed to create WebGPU device.".cstring.toJs
    return errorResult

  queue = device.queue

  device.addEventListener("uncapturederror", proc(event: JsObject) =
    let errorObj = event["error".cstring]
    {.emit: "console.error('WebGPU uncaptured error:', `errorObj`);".}
  )

  let lostPromise = cast[JsPromise[JsObject]](device.lost)
  discard lostPromise.jsThen(proc(info: JsObject): JsObject =
    let msg = info["message".cstring]
    {.emit: "console.error('WebGPU device lost:', `msg`);".}
    isWebGPUAvailable = false
    return cast[JsObject](js_interop.jsNull)
  )

  {.emit: "console.log('WebGPU device created with limits:', `device`.limits);".}

  let storageUsage = bitwiseOr(bitwiseOr(gpuBufferUsageStorage,
    gpuBufferUsageCopySrc), gpuBufferUsageCopyDst)
  let uniformUsage = bitwiseOr(gpuBufferUsageUniform, gpuBufferUsageCopyDst)
  for resource in BufferResource:
    let usage =
      if RESOURCES[resource].kind == rkUniform: uniformUsage else: storageUsage
    buffers[resource] = device.createBufferLabeled(allocationBytes(resource),
      usage, ($resource).cstring)
  fieldAliveReadback = device.createBufferLabeled(
    allocationBytes(sbFieldAlive),
    bitwiseOr(gpuBufferUsageCopyDst, gpuBufferUsageMapRead),
    "sbFieldAlive readback")
  let bufferCount = BufferResource.high.ord - BufferResource.low.ord + 1
  {.emit: "console.log('WebGPU buffers created:', `bufferCount`, 'buffers');".}

  createFieldResources()
  {.emit: "console.log('WebGPU RD field resources created (512x512 rgba16float ping-pong)');".}

  isWebGPUAvailable = true

  let infoObj = makeJsObject()
  if adapter.info.isNullOrUndefined:
    infoObj["adapter".cstring] = "Unknown adapter".cstring.toJs
  else:
    infoObj["adapter".cstring] = adapter.info.toJs
  infoObj["limits".cstring] = device.limits.toJs
  infoObj["bufferCount".cstring] = bufferCount.toJs
  infoObj["particleBufferSize".cstring] = allocationBytes(sbParticlesA).toJs

  let successResult = makeJsObject()
  successResult["success".cstring] = true.toJs
  successResult["info".cstring] = infoObj

  return successResult

proc cleanup*() {.exportc.} =
  for resource in BufferResource:
    if not buffers[resource].isNil: buffers[resource].destroy()
    buffers[resource] = nil
  if not fieldAliveReadback.isNil: fieldAliveReadback.destroy()
  fieldAliveReadback = nil

  if not fieldTextureA.isNil: fieldTextureA.destroy()
  if not fieldTextureB.isNil: fieldTextureB.destroy()
  fieldTextureA = nil
  fieldTextureB = nil
  fieldViewA = nil
  fieldViewB = nil
  views[txFieldFront] = nil
  views[txFieldTrail] = nil

  if not device.isNil and not device.isNullOrUndefined:
    device.destroy()

  adapter = nil
  device = nil
  queue = nil
  isWebGPUAvailable = false

  {.emit: "console.log('WebGPU resources cleaned up');".}
