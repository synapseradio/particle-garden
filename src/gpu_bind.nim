# Bind group layouts and bind groups built from the pass tables. The entry
# lists are pure and compile on both backends; the GPU objects are JS-only.

import std/strutils
import gpu_resources
import gpu_passes

type
  EntryKind* = enum
    ekBuffer
    ekTexture
    ekStorageTexture
    ekSampler

  LayoutEntry* = object
    binding*: int
    visibility*: int  ## GPUShaderStage bits
    kind*: EntryKind
    detail*: string   ## the buffer type, sample type, storage format or sampler type

# GPUShaderStage's bits: https://www.w3.org/TR/webgpu/#typedefdef-gpushaderstageflags
const
  StageVertex = 1
  StageFragment = 2
  StageCompute = 4

static:
  for shader in Shader:
    for binding in SHADERS[shader].bindings:
      if binding.access == acTexture:
        doAssert binding.wgslType == "texture_2d<f32>", $shader & " binding " &
          $binding.number & " is not a float texture, so its sample type is not \"float\""

func visibilityOf(stage: StageKind; stages: set[Stage]): int =
  case stage
  of skCompute: StageCompute
  of skRender:
    (if stVertex in stages: StageVertex else: 0) or
      (if stFragment in stages: StageFragment else: 0)

func storageFormat(wgslType: string): string =
  ## "texture_storage_2d<rgba16float, write>" is "rgba16float".
  wgslType[wgslType.find('<') + 1 ..< wgslType.find(',')].strip

func layoutEntries*(shader: Shader): seq[LayoutEntry] =
  ## One layout entry per binding row of the shader.
  let decl = SHADERS[shader]
  for binding in decl.bindings:
    let (kind, detail) =
      case binding.access
      of acUniform: (ekBuffer, "uniform")
      of acRead: (ekBuffer, "read-only-storage")
      of acReadWrite: (ekBuffer, "storage")
      of acTexture: (ekTexture, "float")
      of acStorageTexture: (ekStorageTexture, storageFormat(binding.wgslType))
      of acSampler: (ekSampler, "filtering")
    result.add LayoutEntry(binding: binding.number,
      visibility: visibilityOf(decl.stage, binding.stages), kind: kind,
      detail: detail)

func groupEntries*(pass: Pass): seq[(int, Resource)] =
  ## Each binding number the pass's group fills, with the resource its row
  ## names there.
  let decl = PASSES[pass]
  for index, binding in SHADERS[decl.shader].bindings:
    if binding.number notin UNUSED_BY_ENTRY[pass]:
      result.add (binding.number, decl.resources[index])

when defined(js):
  from std/jsffi import JsObject, toJs, `[]=`
  import bindings/webgpu
  import webgpu_init

  proc newObject(): JsObject {.importjs: "({})".}
  proc newArray(): JsObject {.importjs: "([])".}
  proc push(items, item: JsObject) {.importjs: "#.push(#)".}

  var shaderLayouts: array[Shader, GPUBindGroupLayout]
  var autoLayouts: array[Pass, GPUBindGroupLayout]

  proc layoutFor*(shader: Shader): GPUBindGroupLayout =
    ## The explicit layout of the shader's binding rows, created once.
    if shaderLayouts[shader].isNil:
      let entries = newArray()
      for row in layoutEntries(shader):
        let entry = newObject()
        entry["binding"] = row.binding.toJs
        entry["visibility"] = row.visibility.toJs
        let detail = newObject()
        case row.kind
        of ekBuffer:
          detail["type"] = row.detail.cstring.toJs
          entry["buffer"] = detail
        of ekTexture:
          detail["sampleType"] = row.detail.cstring.toJs
          entry["texture"] = detail
        of ekStorageTexture:
          detail["access"] = "write-only".cstring.toJs
          detail["format"] = row.detail.cstring.toJs
          entry["storageTexture"] = detail
        of ekSampler:
          detail["type"] = row.detail.cstring.toJs
          entry["sampler"] = detail
        entries.push entry
      let descriptor = newObject()
      descriptor["label"] = ($shader).cstring.toJs
      descriptor["entries"] = entries
      shaderLayouts[shader] = device.createBindGroupLayout(descriptor)
    shaderLayouts[shader]

  proc adoptAutoLayout*(pass: Pass; pipeline: GPUComputePipeline) =
    ## Makes groupFor build the pass's group against the layout an "auto"
    ## pipeline derived, which no other pipeline accepts.
    autoLayouts[pass] = pipeline.getBindGroupLayout(0)

  proc groupFor*(pass: Pass): GPUBindGroup =
    ## The pass's bind group over webgpu_init's buffers and views, against
    ## its adopted auto layout, or else its shader's explicit layout.
    let layout =
      if autoLayouts[pass].isNil: layoutFor(PASSES[pass].shader)
      else: autoLayouts[pass]
    let entries = newArray()
    for (binding, resource) in groupEntries(pass):
      let entry = newObject()
      entry["binding"] = binding.toJs
      case RESOURCES[resource].kind
      of rkStorage, rkUniform:
        let wrapped = newObject()
        wrapped["buffer"] = buffers[resource].toJs
        entry["resource"] = wrapped
      of rkTexture, rkSampler:
        entry["resource"] = views[resource]
      entries.push entry
    let descriptor = newObject()
    descriptor["label"] = pipelineKey(pass).cstring.toJs
    descriptor["layout"] = layout.toJs
    descriptor["entries"] = entries
    device.createBindGroup(descriptor)
