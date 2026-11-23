# Measures GPU execution time per pass with timestamp queries. Inactive when
# the adapter lacks timestamp-query, so callers see zeroed timings. Each pass
# slot owns two timestamps (begin at 2p, end at 2p+1). A readback in flight
# skips the resolve step because the copy target is mapped, so timings sample
# about every other frame.

from std/jsffi import JsObject, toJs, `[]`, `[]=`
import std/asyncjs
import ../bindings/webgpu
import webgpu_init
import ../gpu/profiler_slots

const
  passGridBuild* = slot(ndGrid)
  passPhysics* = slot(ndPhysics)
  passDraw* = slot(spDraw)
  passPresent* = slot(spPresent)
  passBloom* = slot(spBloom)
    ## One span bucket across the three bloom passes: the first writes the begin
    ## edge and the last the end edge (attachBeginTimestamp/attachEndTimestamp), so
    ## the delta includes inter-pass gaps. Written only when bloom is enabled.
  passField* = slot(ndField)
  passIntegrate* = slot(ndIntegrate)
    ## A node apart from passPhysics because the field passes run between them.
  passLongRange* = slot(ndLongRange)
    ## The long-range mesh solve, once per frame; a slot shared with any other pass
    ## could only report a sum.
  passBodies* = slot(ndBodies)
    ## Per substep, with timestamps attached on substep 0 only, so like passPhysics
    ## it reports one substep's span.
  passFluid* = slot(ndFluid)
  passScent* = slot(ndScent)
  passLrForce* = slot(ndLrForce)
  passDeposit* = slot(ndDeposit)
  numPasses* = SLOT_COUNT
  numQueries = numPasses * 2

proc createJsObject(): JsObject {.importjs: "({})".}
proc bigInt64View(buffer: JsObject): JsObject {.importjs: "new BigInt64Array(#)".}
proc timestampNs(view: JsObject, idx: int): float {.importjs: "Number(#[#])".}

var
  active = false
  querySet: GPUQuerySet = nil
  resolveBuffer: GPUBuffer = nil
  readbackBuffer: GPUBuffer = nil
  copyPending = false
  readbackBusy = false
  sampleCount = 0
  passMs: array[numPasses, float]

proc isActive*(): bool =
  active

proc passTimeMs*(pass: int): float =
  ## Smoothed GPU time for a pass slot, in milliseconds.
  passMs[pass]

proc initProfiler*() =
  ## No-op without timestamp-query.
  if not hasTimestampQuery or device.isNil:
    return
  let desc = createJsObject()
  desc["type"] = "timestamp".cstring.toJs
  desc["count"] = numQueries.toJs
  querySet = device.createQuerySet(desc)
  resolveBuffer = device.createBufferLabeled(numQueries * 8,
    bitwiseOr(gpuBufferUsageQueryResolve, gpuBufferUsageCopySrc),
    "Timestamp Resolve Buffer")
  readbackBuffer = device.createBufferLabeled(numQueries * 8,
    bitwiseOr(gpuBufferUsageCopyDst, gpuBufferUsageMapRead),
    "Timestamp Readback Buffer")
  active = true

proc attachTimestamps*(passDesc: JsObject, pass: int) =
  if not active:
    return
  let tw = createJsObject()
  tw["querySet"] = querySet.toJs
  tw["beginningOfPassWriteIndex"] = (pass * 2).toJs
  tw["endOfPassWriteIndex"] = (pass * 2 + 1).toJs
  passDesc["timestampWrites"] = tw

proc attachBeginTimestamp*(passDesc: JsObject, pass: int) =
  ## Opens a span that a later pass closes with attachEndTimestamp.
  if not active:
    return
  let tw = createJsObject()
  tw["querySet"] = querySet.toJs
  tw["beginningOfPassWriteIndex"] = (pass * 2).toJs
  passDesc["timestampWrites"] = tw

proc attachEndTimestamp*(passDesc: JsObject, pass: int) =
  if not active:
    return
  let tw = createJsObject()
  tw["querySet"] = querySet.toJs
  tw["endOfPassWriteIndex"] = (pass * 2 + 1).toJs
  passDesc["timestampWrites"] = tw

proc encodeResolve*(encoder: GPUCommandEncoder) =
  if not active or readbackBusy or copyPending:
    return
  encoder.resolveQuerySet(querySet, 0, numQueries, resolveBuffer, 0)
  encoder.copyBufferToBuffer(resolveBuffer, 0, readbackBuffer, 0, numQueries * 8)
  copyPending = true

proc readback(): Future[void] {.async.} =
  await readbackBuffer.mapAsyncRead()
  let view = bigInt64View(readbackBuffer.getMappedRange())
  for passIdx in 0 ..< numPasses:
    let deltaMs = (timestampNs(view, passIdx * 2 + 1) - timestampNs(view, passIdx * 2)) / 1e6
    # Negative or zero deltas mean the slot was not written this frame; skip.
    if deltaMs > 0.0:
      passMs[passIdx] =
        if sampleCount == 0: deltaMs
        else: passMs[passIdx] * 0.9 + deltaMs * 0.1
  readbackBuffer.unmap()
  sampleCount = sampleCount + 1
  readbackBusy = false

proc pumpReadback*() =
  if not active or not copyPending or readbackBusy:
    return
  copyPending = false
  readbackBusy = true
  discard readback()
