# WebGPU adapter and device acquisition, and one GPU buffer per buffer row of
# gpu_resources.RESOURCES; reports unavailable when the browser lacks WebGPU.

from std/jsffi import JsObject, toJs, `[]`, `[]=`
import std/asyncjs
import ../bindings/js_interop
import ../bindings/webgpu
import ../core/memory_layout
import ../core/field_core
import ../gpu/gpu_resources
import ../gpu/gpu_passes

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

var adapter*: GPUAdapter = nil
var device*: GPUDevice = nil
var queue*: GPUQueue = nil
var buffers*: array[Resource, GPUBuffer]
  ## One buffer per storage and uniform row; nil at texture and sampler rows.
var views*: array[Resource, JsObject]
var fieldAliveReadback*: GPUBuffer = nil
  ## The MAP_READ staging copy of sbFieldAlive.
var isWebGPUAvailable*: bool = false
var hasTimestampQuery*: bool = false

# The field is two rgba16float ping-pong storage textures (.r activator, .g
# inhibitor), FIELD_W x FIELD_H over the world rect. rgba16float rather than
# rg16float because write-only storage binding of rg16float needs the optional
# "texture-formats-tier1" feature
# (https://www.w3.org/TR/webgpu/#texture-format-caps). The rd-step and resolve
# passes sample one texture and write the other; field-resolve.wgsl explains why
# half-float forces a ping-pong. fieldTextureA (txFieldFront) is the fixed front
# the force pass reads; fieldTextureB (txFieldTrail) is the scratch.
var fieldTextureA: GPUTexture = nil
var fieldTextureB: GPUTexture = nil
var fieldViewA: GPUTextureView = nil
var fieldViewB: GPUTextureView = nil

proc createFieldResources() =
  ## Called from initWebGPU after the buffers exist.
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

  # Clears both textures to (activator=1, inhibitor=0) through a render pass
  # (rgba16float is renderable). This is the pre-seed baseline, Gray-Scott's inert
  # fixed point, not the seed: field-seed.wgsl writes patterns over it. It gives
  # the first frame defined values instead of uninitialized memory. The deposit
  # buffer is zeroed so frame 0 folds no garbage.
  let seedEncoder = device.createCommandEncoderLabeled("RD Field Seed")

  proc clearFieldTexture(view: GPUTextureView, label: cstring) =
    let passDesc = makeJsObject()
    passDesc["label".cstring] = label.toJs
    let attachments = makeJsArray()
    let attachment = makeJsObject()
    attachment["view".cstring] = view.toJs
    attachment["loadOp".cstring] = "clear".cstring.toJs
    let seedColor = makeJsObject()
    seedColor["r".cstring] = 1.0.toJs
    seedColor["g".cstring] = 0.0.toJs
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

proc detectWebGPU*(): bool =
  if not hasWebGPU():
    {.emit: "console.warn('WebGPU not supported: navigator.gpu is undefined');".}
    return false

  if not isJsFunction(navigator.gpu.toJs["requestAdapter".cstring]):
    {.emit: "console.warn('WebGPU not supported: requestAdapter method missing');".}
    return false

  return true

proc initWebGPU*(): Future[JsObject] {.async.} =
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

proc cleanup*() =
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
