# WebGPU particle rendering: reads particle data directly from the compute
# shaders' storage buffers, with no CPU readback. The vertex shader draws six
# vertices per particle as one instanced quad, splitting vertex_index into
# particle (id / 6) and corner (id % 6); the fragment shader turns each quad
# into a circular point sprite with a soft edge. Every layout and bind group
# comes from the pass tables through gpu_bind.

from std/jsffi import JsObject, toJs, `[]`, `[]=`
import std/dom
import ../bindings/js_interop
import ../bindings/webgpu
import ../bindings/typed_arrays
import ../bindings/dom_extensions
import ../bindings/window
import ../world/config
import webgpu_init
import ../gpu/gpu_resources
import ../gpu/gpu_passes
import gpu_bind
import gpu_profiler
import ../gpu/gpu_types
# Imported for the state it holds; the import order carries no constraint.
import webgpu_compute
# camera_core is pure; it owns the Camera type and the toroidal transform that
# camera_transform.wgsl mirrors. The uniform written here is that type's fields.
import ../core/camera_core
# trail_core is pure; it owns the trail length -> fade multiplier mapping and
# mirrors the decay fade.wgsl runs with it. The uniform written below is that
# mapping's output, so the number the GPU receives is the one the native suite
# measures rather than a second copy of the same arithmetic.
import ../core/trail_core
# overlay_core is pure; it owns the spatial drag overlay's closed set and
# mirrors overlay.wgsl's coverage math.
import ../core/overlay_core
# live_input carries the drag-active parameter id the panel writes and the
# cursor the ring follows.
import ../control/observable
import live_input

var canvas*: HTMLCanvasElement
var gpuContext: GPUCanvasContext
var renderPipeline: GPURenderPipeline
var glowPipeline: GPURenderPipeline
var fadePipeline: GPURenderPipeline
var blitPipeline: GPURenderPipeline
var overlayPipeline: GPURenderPipeline
var groups: array[Pass, GPUBindGroup]
  ## Each render pass's bind group; nil at compute passes.
var activeCamera: Camera
  ## The live view. Owned here because the render loop is the only thing that
  ## reads it every frame; the input handlers move it through setCamera.
var previousCamera: Camera
  ## The view the trail texture was last drawn under. The fade pass needs BOTH
  ## cameras to reproject: where a world point is now, and where it sat on the
  ## frame whose trail it is reading. Updated at the END of each render, so
  ## within a frame it still names the previous one.
var lastUploadedCamera: Camera = Camera(centerX: 0.0, centerY: 0.0, zoom: 0.0)
  ## The view the camera uniform holds. A frame that moved nothing
  ## skips the upload, which is most frames. Zoom 0 sits below CAMERA_ZOOM_MIN
  ## and so matches no reachable camera, which forces the first upload after
  ## the buffer is created; initWebGPURender puts it back so a new device's
  ## buffer is never left holding a stale view.
var lastUploadedPrevCamera: Camera = Camera(centerX: 0.0, centerY: 0.0, zoom: 0.0)
  ## The same record for the previous-frame buffer, armed the same way. The two
  ## buffers change on different frames — the live view moves when the user
  ## moves it, the previous view follows one frame behind — so each carries its
  ## own skip test.
let cameraData = newFloat32Array(CAMERA_PARAMS_F32_COUNT)
  ## Scratch for those uploads, allocated once and refilled in place. Shared by
  ## both because queue.writeBuffer copies what it is given before it returns.

# Staging arrays for the other per-frame uniform uploads, allocated once and
# refilled in place. Every slot each one carries is written unconditionally
# before its upload, so nothing survives a frame; the slots no writer touches
# stay at the zero they were allocated with, exactly as a freshly allocated
# array gave them.
let renderParamsData = newFloat32Array(RENDER_PARAMS_F32_COUNT)
let overlayParamsData = newFloat32Array(OVERLAY_PARAMS_F32_COUNT)
let fadeData = newFloat32Array(FADE_PARAMS_F32_COUNT)
let tonemapData = newFloat32Array(TONEMAP_PARAMS_F32_COUNT)
let colorData = newFloat32Array(config.MAX_SPECIES * 4)
  ## Species colors, one vec4f each for 16-byte alignment. Unlike the
  ## arrays above this one is also the record of what ubSpeciesColors already
  ## holds, which is what lets a frame that changed no color skip the upload
  ## entirely — the palette moves when someone edits it, not once a frame.
var isInitialized: bool = false

var trailTextureA: GPUTexture
var trailTextureB: GPUTexture
var trailViewA: GPUTextureView
var trailViewB: GPUTextureView
var trailParity: int = 0  # 0 = read A write B, 1 = read B write A

var linearSampler: GPUSampler

# Depth texture for Z-ordering (larger particles behind smaller ones)
var depthTexture: GPUTexture
var depthTextureView: GPUTextureView

var canvasFormat: cstring

# When CONFIG.bloomIntensity is above 0, the glow draw is retargeted from the
# present pass into a half-resolution rgba16float HDR target, separably blurred
# (H then V ping-pong between the two half-res targets), and composited over the
# trail by the tonemap pass, scaled by the strength. At exactly 0 every bloom
# pass is skipped: the glow draws straight into the swap chain and the plain
# blit presents the trail. The glow is the bloom source: there is no full-res
# HDR scene and no bright-pass.
const BLOOM_DOWNSCALE = 2

var glowHdrPipeline: GPURenderPipeline   # Glow -> half-res HDR target (additive, no depth)
var blurPipeline: GPURenderPipeline      # Separable Gaussian blur, one axis per pass
var tonemapPipeline: GPURenderPipeline   # HDR composite + ACES + grade -> swap chain

# Half-res HDR ping-pong targets. Glow writes A; blur H does A->B; blur V does
# B->A; tonemap samples the final blurred A.
var bloomTargetA: GPUTexture
var bloomTargetB: GPUTexture
var bloomViewA: GPUTextureView
var bloomViewB: GPUTextureView

const BLOOM_HDR_FORMAT = "rgba16float".cstring

func halfDimension(fullSize: int): int =
  ## Half-resolution size for the bloom targets, never below 1.
  max(1, fullSize div BLOOM_DOWNSCALE)

proc createBloomTargets()
proc rebuildGroups()
proc resetCamera*()

proc pipelineLayoutOf(shader: Shader): GPUPipelineLayout =
  ## A pipeline layout holding the shader's table-built layout as group 0.
  let layouts = newJsArray()
  discard layouts.push(layoutFor(shader).toJs)
  let desc = newJsObject()
  desc["label"] = ($shader).cstring.toJs
  desc["bindGroupLayouts"] = layouts
  webgpu_init.device.createPipelineLayout(desc)

proc initWebGPURender*(): bool =
  ## Initialize WebGPU render pipeline.
  ## Must be called AFTER webgpu_init.initWebGPU() succeeds.

  if webgpu_init.device.isNil:
    {.emit: "console.error('WebGPU device not initialized');".}
    return false

  canvas = document.getElementById("canvas").toHTMLCanvasElement()
  if canvas.isNil:
    {.emit: "console.error('Canvas not found');".}
    return false

  # Set canvas to window size (critical for correct particle sizing)
  canvas.width = windowInnerWidth()
  canvas.height = windowInnerHeight()

  gpuContext = cast[JsObject](canvas).getContextWebGPU()
  if gpuContext.isNil:
    {.emit: "console.error('Failed to get WebGPU context');".}
    return false

  canvasFormat = getPreferredCanvasFormat()
  let configObj = newJsObject()
  configObj["device"] = webgpu_init.device.toJs
  configObj["format"] = canvasFormat.toJs
  configObj["alphaMode"] = "opaque".cstring.toJs
  gpuContext.configure(configObj)

  let shaderDesc = newJsObject()
  shaderDesc["label"] = "Particle Render Shader".cstring.toJs
  shaderDesc["code"] = shaderCode[shRender].cstring.toJs
  let shaderModule = webgpu_init.device.createShaderModule(shaderDesc)

  # A new device's buffers hold no colors and no view, so clear the color
  # record and arm the camera sentinels, forcing the first frame to upload each.
  colorData.fill(0.0)
  lastUploadedCamera = Camera(centerX: 0.0, centerY: 0.0, zoom: 0.0)
  lastUploadedPrevCamera = Camera(centerX: 0.0, centerY: 0.0, zoom: 0.0)

  let pipelineDesc = newJsObject()
  pipelineDesc["label"] = "Particle Render Pipeline".cstring.toJs
  pipelineDesc["layout"] = pipelineLayoutOf(shRender).toJs

  let vertexStage = newJsObject()
  vertexStage["module"] = shaderModule.toJs
  vertexStage["entryPoint"] = "vs_main".cstring.toJs
  pipelineDesc["vertex"] = vertexStage

  let fragmentStage = newJsObject()
  fragmentStage["module"] = shaderModule.toJs
  fragmentStage["entryPoint"] = "fs_main".cstring.toJs

  let targets = newJsArray()
  let target0 = newJsObject()
  target0["format"] = canvasFormat.toJs

  # Alpha blending for soft edges
  let blend = newJsObject()
  let colorBlend = newJsObject()
  colorBlend["srcFactor"] = "src-alpha".cstring.toJs
  colorBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  colorBlend["operation"] = "add".cstring.toJs
  blend["color"] = colorBlend
  let alphaBlend = newJsObject()
  alphaBlend["srcFactor"] = "one".cstring.toJs
  alphaBlend["dstFactor"] = "zero".cstring.toJs
  alphaBlend["operation"] = "add".cstring.toJs
  blend["alpha"] = alphaBlend
  target0["blend"] = blend

  discard targets.push(target0)
  fragmentStage["targets"] = targets
  pipelineDesc["fragment"] = fragmentStage

  let primitive = newJsObject()
  primitive["topology"] = "triangle-list".cstring.toJs
  primitive["cullMode"] = "none".cstring.toJs
  pipelineDesc["primitive"] = primitive

  let depthStencil = newJsObject()
  depthStencil["format"] = "depth24plus".cstring.toJs
  depthStencil["depthWriteEnabled"] = true.toJs
  depthStencil["depthCompare"] = "less".cstring.toJs  # Lower Z = closer to camera
  pipelineDesc["depthStencil"] = depthStencil

  renderPipeline = webgpu_init.device.createRenderPipeline(pipelineDesc)

  let glowShaderDesc = newJsObject()
  glowShaderDesc["label"] = "Glow Render Shader".cstring.toJs
  glowShaderDesc["code"] = shaderCode[shGlow].cstring.toJs
  let glowShaderModule = webgpu_init.device.createShaderModule(glowShaderDesc)

  # Create glow pipeline (same bindings, different blending)
  let glowPipelineDesc = newJsObject()
  glowPipelineDesc["label"] = "Glow Render Pipeline".cstring.toJs
  glowPipelineDesc["layout"] = pipelineLayoutOf(shGlow).toJs

  # Vertex stage (same structure as particle shader)
  let glowVertexStage = newJsObject()
  glowVertexStage["module"] = glowShaderModule.toJs
  glowVertexStage["entryPoint"] = "vs_main".cstring.toJs
  glowPipelineDesc["vertex"] = glowVertexStage

  let glowFragmentStage = newJsObject()
  glowFragmentStage["module"] = glowShaderModule.toJs
  glowFragmentStage["entryPoint"] = "fs_main".cstring.toJs

  let glowTargets = newJsArray()
  let glowTarget0 = newJsObject()
  glowTarget0["format"] = canvasFormat.toJs

  # Additive blending for glow: src + dst
  let glowBlend = newJsObject()
  let glowColorBlend = newJsObject()
  glowColorBlend["srcFactor"] = "one".cstring.toJs
  glowColorBlend["dstFactor"] = "one".cstring.toJs
  glowColorBlend["operation"] = "add".cstring.toJs
  glowBlend["color"] = glowColorBlend
  let glowAlphaBlend = newJsObject()
  glowAlphaBlend["srcFactor"] = "one".cstring.toJs
  glowAlphaBlend["dstFactor"] = "one".cstring.toJs
  glowAlphaBlend["operation"] = "add".cstring.toJs
  glowBlend["alpha"] = glowAlphaBlend
  glowTarget0["blend"] = glowBlend

  discard glowTargets.push(glowTarget0)
  glowFragmentStage["targets"] = glowTargets
  glowPipelineDesc["fragment"] = glowFragmentStage

  let glowPrimitive = newJsObject()
  glowPrimitive["topology"] = "triangle-list".cstring.toJs
  glowPrimitive["cullMode"] = "none".cstring.toJs
  glowPipelineDesc["primitive"] = glowPrimitive

  # Glow reads depth so it never draws in front of a particle, but does not
  # write it, since a later glow layering on top must pass the same test.
  let glowDepthStencil = newJsObject()
  glowDepthStencil["format"] = "depth24plus".cstring.toJs
  glowDepthStencil["depthWriteEnabled"] = false.toJs
  glowDepthStencil["depthCompare"] = "less".cstring.toJs
  glowPipelineDesc["depthStencil"] = glowDepthStencil

  glowPipeline = webgpu_init.device.createRenderPipeline(glowPipelineDesc)

  let samplerDesc = newJsObject()
  samplerDesc["magFilter"] = "linear".cstring.toJs
  samplerDesc["minFilter"] = "linear".cstring.toJs
  # Repeat addressing for the same reason the field sampler uses it: the world
  # wraps, and fade.wgsl reprojects through worldToScreenUv, which deliberately
  # returns UVs outside [0,1] so a trail crosses the seam without a
  # discontinuity. Clamping would smear the boundary row across everything the
  # reprojection reaches past the edge.
  samplerDesc["addressModeU"] = "repeat".cstring.toJs
  samplerDesc["addressModeV"] = "repeat".cstring.toJs
  samplerDesc["label"] = "Linear Sampler".cstring.toJs
  linearSampler = webgpu_init.device.createSampler(samplerDesc)
  views[smLinear] = linearSampler.toJs

  let fadeShaderDesc = newJsObject()
  fadeShaderDesc["label"] = "Fade Overlay Shader".cstring.toJs
  fadeShaderDesc["code"] = shaderCode[shFade].cstring.toJs
  let fadeShaderModule = webgpu_init.device.createShaderModule(fadeShaderDesc)

  let fadePipelineDesc = newJsObject()
  fadePipelineDesc["label"] = "Fade Overlay Pipeline".cstring.toJs
  fadePipelineDesc["layout"] = pipelineLayoutOf(shFade).toJs

  let fadeVertexStage = newJsObject()
  fadeVertexStage["module"] = fadeShaderModule.toJs
  fadeVertexStage["entryPoint"] = "vs_main".cstring.toJs
  fadePipelineDesc["vertex"] = fadeVertexStage

  let fadeFragmentStage = newJsObject()
  fadeFragmentStage["module"] = fadeShaderModule.toJs
  fadeFragmentStage["entryPoint"] = "fs_main".cstring.toJs

  let fadeTargets = newJsArray()
  let fadeTarget0 = newJsObject()
  fadeTarget0["format"] = canvasFormat.toJs
  discard fadeTargets.push(fadeTarget0)
  fadeFragmentStage["targets"] = fadeTargets
  fadePipelineDesc["fragment"] = fadeFragmentStage

  let fadePrimitive = newJsObject()
  fadePrimitive["topology"] = "triangle-list".cstring.toJs
  fadePrimitive["cullMode"] = "none".cstring.toJs
  fadePipelineDesc["primitive"] = fadePrimitive

  # Fade is a fullscreen overlay, so every fragment passes the depth test
  # regardless of what the particles left behind.
  let fadeDepthStencil = newJsObject()
  fadeDepthStencil["format"] = "depth24plus".cstring.toJs
  fadeDepthStencil["depthWriteEnabled"] = false.toJs
  fadeDepthStencil["depthCompare"] = "always".cstring.toJs
  fadePipelineDesc["depthStencil"] = fadeDepthStencil

  fadePipeline = webgpu_init.device.createRenderPipeline(fadePipelineDesc)

  let blitShaderDesc = newJsObject()
  blitShaderDesc["label"] = "Blit Shader".cstring.toJs
  blitShaderDesc["code"] = shaderCode[shComposite].cstring.toJs
  let blitShaderModule = webgpu_init.device.createShaderModule(blitShaderDesc)

  let blitPipelineDesc = newJsObject()
  blitPipelineDesc["label"] = "Blit Pipeline".cstring.toJs
  blitPipelineDesc["layout"] = pipelineLayoutOf(shComposite).toJs

  let blitVertexStage = newJsObject()
  blitVertexStage["module"] = blitShaderModule.toJs
  blitVertexStage["entryPoint"] = "vs_main".cstring.toJs
  blitPipelineDesc["vertex"] = blitVertexStage

  let blitFragmentStage = newJsObject()
  blitFragmentStage["module"] = blitShaderModule.toJs
  blitFragmentStage["entryPoint"] = "fs_main".cstring.toJs

  let blitTargets = newJsArray()
  let blitTarget0 = newJsObject()
  blitTarget0["format"] = canvasFormat.toJs

  # Alpha blending so trail composites over glow
  let blitBlend = newJsObject()
  let blitColorBlend = newJsObject()
  blitColorBlend["srcFactor"] = "src-alpha".cstring.toJs
  blitColorBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  blitColorBlend["operation"] = "add".cstring.toJs
  blitBlend["color"] = blitColorBlend
  let blitAlphaBlend = newJsObject()
  blitAlphaBlend["srcFactor"] = "one".cstring.toJs
  blitAlphaBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  blitAlphaBlend["operation"] = "add".cstring.toJs
  blitBlend["alpha"] = blitAlphaBlend
  blitTarget0["blend"] = blitBlend

  discard blitTargets.push(blitTarget0)
  blitFragmentStage["targets"] = blitTargets
  blitPipelineDesc["fragment"] = blitFragmentStage

  let blitPrimitive = newJsObject()
  blitPrimitive["topology"] = "triangle-list".cstring.toJs
  blitPrimitive["cullMode"] = "none".cstring.toJs
  blitPipelineDesc["primitive"] = blitPrimitive

  # Depth-stencil config for compatibility with present pass (which has depth for glow)
  let blitDepthStencil = newJsObject()
  blitDepthStencil["format"] = "depth24plus".cstring.toJs
  blitDepthStencil["depthWriteEnabled"] = false.toJs
  blitDepthStencil["depthCompare"] = "always".cstring.toJs
  blitPipelineDesc["depthStencil"] = blitDepthStencil

  blitPipeline = webgpu_init.device.createRenderPipeline(blitPipelineDesc)

  # The overlay draws last in both present paths, only while a spatial slider
  # is dragged.
  let overlayShaderDesc = newJsObject()
  overlayShaderDesc["label"] = "Overlay Shader".cstring.toJs
  overlayShaderDesc["code"] = shaderCode[shOverlay].cstring.toJs
  let overlayShaderModule = webgpu_init.device.createShaderModule(overlayShaderDesc)

  let overlayPipelineDesc = newJsObject()
  overlayPipelineDesc["label"] = "Overlay Pipeline".cstring.toJs
  overlayPipelineDesc["layout"] = pipelineLayoutOf(shOverlay).toJs

  let overlayVertexStage = newJsObject()
  overlayVertexStage["module"] = overlayShaderModule.toJs
  overlayVertexStage["entryPoint"] = "vs_main".cstring.toJs
  overlayPipelineDesc["vertex"] = overlayVertexStage

  let overlayFragmentStage = newJsObject()
  overlayFragmentStage["module"] = overlayShaderModule.toJs
  overlayFragmentStage["entryPoint"] = "fs_main".cstring.toJs

  let overlayTargets = newJsArray()
  let overlayTarget0 = newJsObject()
  overlayTarget0["format"] = canvasFormat.toJs
  # Premultiplied alpha over the finished frame.
  let overlayBlend = newJsObject()
  let overlayColorBlend = newJsObject()
  overlayColorBlend["srcFactor"] = "one".cstring.toJs
  overlayColorBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  overlayColorBlend["operation"] = "add".cstring.toJs
  overlayBlend["color"] = overlayColorBlend
  let overlayAlphaBlend = newJsObject()
  overlayAlphaBlend["srcFactor"] = "one".cstring.toJs
  overlayAlphaBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  overlayAlphaBlend["operation"] = "add".cstring.toJs
  overlayBlend["alpha"] = overlayAlphaBlend
  overlayTarget0["blend"] = overlayBlend
  discard overlayTargets.push(overlayTarget0)
  overlayFragmentStage["targets"] = overlayTargets
  overlayPipelineDesc["fragment"] = overlayFragmentStage

  let overlayPrimitive = newJsObject()
  overlayPrimitive["topology"] = "triangle-list".cstring.toJs
  overlayPrimitive["cullMode"] = "none".cstring.toJs
  overlayPipelineDesc["primitive"] = overlayPrimitive

  # Matches the present passes' depth attachment without touching it.
  let overlayDepthStencil = newJsObject()
  overlayDepthStencil["format"] = "depth24plus".cstring.toJs
  overlayDepthStencil["depthWriteEnabled"] = false.toJs
  overlayDepthStencil["depthCompare"] = "always".cstring.toJs
  overlayPipelineDesc["depthStencil"] = overlayDepthStencil

  overlayPipeline = webgpu_init.device.createRenderPipeline(overlayPipelineDesc)

  # Glow-to-HDR pipeline: the glow shader, retargeted to the half-res
  # rgba16float bloom source. Same layout/bindings/additive-blend as the
  # present-pass glow, but no depth attachment (bloom needs no Z-ordering).
  let glowHdrPipelineDesc = newJsObject()
  glowHdrPipelineDesc["label"] = "Glow HDR Pipeline".cstring.toJs
  glowHdrPipelineDesc["layout"] = pipelineLayoutOf(shGlow).toJs
  let glowHdrVertex = newJsObject()
  glowHdrVertex["module"] = glowShaderModule.toJs
  glowHdrVertex["entryPoint"] = "vs_main".cstring.toJs
  glowHdrPipelineDesc["vertex"] = glowHdrVertex
  let glowHdrFragment = newJsObject()
  glowHdrFragment["module"] = glowShaderModule.toJs
  glowHdrFragment["entryPoint"] = "fs_main".cstring.toJs
  let glowHdrTargets = newJsArray()
  let glowHdrTarget0 = newJsObject()
  glowHdrTarget0["format"] = BLOOM_HDR_FORMAT.toJs
  let glowHdrBlend = newJsObject()
  let glowHdrColorBlend = newJsObject()
  glowHdrColorBlend["srcFactor"] = "one".cstring.toJs
  glowHdrColorBlend["dstFactor"] = "one".cstring.toJs
  glowHdrColorBlend["operation"] = "add".cstring.toJs
  glowHdrBlend["color"] = glowHdrColorBlend
  let glowHdrAlphaBlend = newJsObject()
  glowHdrAlphaBlend["srcFactor"] = "one".cstring.toJs
  glowHdrAlphaBlend["dstFactor"] = "one".cstring.toJs
  glowHdrAlphaBlend["operation"] = "add".cstring.toJs
  glowHdrBlend["alpha"] = glowHdrAlphaBlend
  glowHdrTarget0["blend"] = glowHdrBlend
  discard glowHdrTargets.push(glowHdrTarget0)
  glowHdrFragment["targets"] = glowHdrTargets
  glowHdrPipelineDesc["fragment"] = glowHdrFragment
  let glowHdrPrimitive = newJsObject()
  glowHdrPrimitive["topology"] = "triangle-list".cstring.toJs
  glowHdrPrimitive["cullMode"] = "none".cstring.toJs
  glowHdrPipelineDesc["primitive"] = glowHdrPrimitive
  glowHdrPipeline = webgpu_init.device.createRenderPipeline(glowHdrPipelineDesc)

  let blurShaderDesc = newJsObject()
  blurShaderDesc["label"] = "Blur Shader".cstring.toJs
  blurShaderDesc["code"] = shaderCode[shBlur].cstring.toJs
  let blurShaderModule = webgpu_init.device.createShaderModule(blurShaderDesc)

  let blurPipelineDesc = newJsObject()
  blurPipelineDesc["label"] = "Blur Pipeline".cstring.toJs
  blurPipelineDesc["layout"] = pipelineLayoutOf(shBlur).toJs
  let blurVertex = newJsObject()
  blurVertex["module"] = blurShaderModule.toJs
  blurVertex["entryPoint"] = "vs_main".cstring.toJs
  blurPipelineDesc["vertex"] = blurVertex
  let blurFragment = newJsObject()
  blurFragment["module"] = blurShaderModule.toJs
  blurFragment["entryPoint"] = "fs_main".cstring.toJs
  let blurTargets = newJsArray()
  let blurTarget0 = newJsObject()
  blurTarget0["format"] = BLOOM_HDR_FORMAT.toJs
  discard blurTargets.push(blurTarget0)
  blurFragment["targets"] = blurTargets
  blurPipelineDesc["fragment"] = blurFragment
  let blurPrimitive = newJsObject()
  blurPrimitive["topology"] = "triangle-list".cstring.toJs
  blurPrimitive["cullMode"] = "none".cstring.toJs
  blurPipelineDesc["primitive"] = blurPrimitive
  blurPipeline = webgpu_init.device.createRenderPipeline(blurPipelineDesc)

  # The tonemap presents to the swap chain, alpha-blended over the backdrop
  # already in it.
  let tonemapShaderDesc = newJsObject()
  tonemapShaderDesc["label"] = "Tonemap Shader".cstring.toJs
  tonemapShaderDesc["code"] = shaderCode[shTonemap].cstring.toJs
  let tonemapShaderModule = webgpu_init.device.createShaderModule(tonemapShaderDesc)

  let tonemapPipelineDesc = newJsObject()
  tonemapPipelineDesc["label"] = "Tonemap Pipeline".cstring.toJs
  tonemapPipelineDesc["layout"] = pipelineLayoutOf(shTonemap).toJs
  let tonemapVertex = newJsObject()
  tonemapVertex["module"] = tonemapShaderModule.toJs
  tonemapVertex["entryPoint"] = "vs_main".cstring.toJs
  tonemapPipelineDesc["vertex"] = tonemapVertex
  let tonemapFragment = newJsObject()
  tonemapFragment["module"] = tonemapShaderModule.toJs
  tonemapFragment["entryPoint"] = "fs_main".cstring.toJs
  let tonemapTargets = newJsArray()
  let tonemapTarget0 = newJsObject()
  tonemapTarget0["format"] = canvasFormat.toJs
  # Alpha blend so empty pixels keep the backdrop (flat clear / RD field).
  let tonemapBlend = newJsObject()
  let tonemapColorBlend = newJsObject()
  tonemapColorBlend["srcFactor"] = "src-alpha".cstring.toJs
  tonemapColorBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  tonemapColorBlend["operation"] = "add".cstring.toJs
  tonemapBlend["color"] = tonemapColorBlend
  let tonemapAlphaBlend = newJsObject()
  tonemapAlphaBlend["srcFactor"] = "one".cstring.toJs
  tonemapAlphaBlend["dstFactor"] = "one-minus-src-alpha".cstring.toJs
  tonemapAlphaBlend["operation"] = "add".cstring.toJs
  tonemapBlend["alpha"] = tonemapAlphaBlend
  tonemapTarget0["blend"] = tonemapBlend
  discard tonemapTargets.push(tonemapTarget0)
  tonemapFragment["targets"] = tonemapTargets
  tonemapPipelineDesc["fragment"] = tonemapFragment
  let tonemapPrimitive = newJsObject()
  tonemapPrimitive["topology"] = "triangle-list".cstring.toJs
  tonemapPrimitive["cullMode"] = "none".cstring.toJs
  tonemapPipelineDesc["primitive"] = tonemapPrimitive
  # The present pass carries a depth attachment (the RD field pipeline needs
  # one); the tonemap draw ignores depth, matching the blit's config.
  let tonemapDepthStencil = newJsObject()
  tonemapDepthStencil["format"] = "depth24plus".cstring.toJs
  tonemapDepthStencil["depthWriteEnabled"] = false.toJs
  tonemapDepthStencil["depthCompare"] = "always".cstring.toJs
  tonemapPipelineDesc["depthStencil"] = tonemapDepthStencil
  tonemapPipeline = webgpu_init.device.createRenderPipeline(tonemapPipelineDesc)

  let trailTextureDesc = newJsObject()
  let trailSize = newJsArray()
  discard trailSize.push(canvas.width.toJs)
  discard trailSize.push(canvas.height.toJs)
  trailTextureDesc["size"] = trailSize
  trailTextureDesc["format"] = canvasFormat.toJs
  trailTextureDesc["usage"] = bitwiseOr(gpuTextureUsageRenderAttachment, gpuTextureUsageTextureBinding).toJs
  trailTextureDesc["label"] = "Trail Texture A".cstring.toJs
  trailTextureA = webgpu_init.device.createTexture(trailTextureDesc)
  trailTextureDesc["label"] = "Trail Texture B".cstring.toJs
  trailTextureB = webgpu_init.device.createTexture(trailTextureDesc)

  trailViewA = trailTextureA.createView()
  trailViewB = trailTextureB.createView()
  views[txTrailA] = trailViewA.toJs
  views[txTrailB] = trailViewB.toJs

  let depthTextureDesc = newJsObject()
  let depthSize = newJsArray()
  discard depthSize.push(canvas.width.toJs)
  discard depthSize.push(canvas.height.toJs)
  depthTextureDesc["size"] = depthSize
  depthTextureDesc["format"] = "depth24plus".cstring.toJs
  depthTextureDesc["usage"] = gpuTextureUsageRenderAttachment.toJs
  depthTextureDesc["label"] = "Depth Texture".cstring.toJs
  depthTexture = webgpu_init.device.createTexture(depthTextureDesc)
  depthTextureView = depthTexture.createView()

  # The trail textures' starting state for the ping-pong.
  # WebGPU zero-initializes new resources by spec
  # (https://www.w3.org/TR/webgpu/#security-uninitialized); this pass makes
  # the trail textures' starting value explicit rather than relying on it.

  let initEncoderDesc = newJsObject()
  initEncoderDesc["label"] = "Trail Texture Init".cstring.toJs
  let initEncoder = webgpu_init.device.createCommandEncoder(initEncoderDesc)

  # Transparent clear for trail textures (glow shows through from present pass)
  let bgColor = newJsObject()
  bgColor["r"] = 0.0.toJs
  bgColor["g"] = 0.0.toJs
  bgColor["b"] = 0.0.toJs
  bgColor["a"] = 0.0.toJs

  let clearPassDescA = newJsObject()
  clearPassDescA["label"] = "Clear Trail Texture A".cstring.toJs
  let attachmentsA = newJsArray()
  let attachmentA = newJsObject()
  attachmentA["view"] = trailViewA.toJs
  attachmentA["loadOp"] = "clear".cstring.toJs
  attachmentA["clearValue"] = bgColor
  attachmentA["storeOp"] = "store".cstring.toJs
  discard attachmentsA.push(attachmentA)
  clearPassDescA["colorAttachments"] = attachmentsA
  let clearPassA = initEncoder.beginRenderPass(clearPassDescA)
  clearPassA.endPass()

  let clearPassDescB = newJsObject()
  clearPassDescB["label"] = "Clear Trail Texture B".cstring.toJs
  let attachmentsB = newJsArray()
  let attachmentB = newJsObject()
  attachmentB["view"] = trailViewB.toJs
  attachmentB["loadOp"] = "clear".cstring.toJs
  attachmentB["clearValue"] = bgColor
  attachmentB["storeOp"] = "store".cstring.toJs
  discard attachmentsB.push(attachmentB)
  clearPassDescB["colorAttachments"] = attachmentsB
  let clearPassB = initEncoder.beginRenderPass(clearPassDescB)
  clearPassB.endPass()

  let initCommandBuffer = initEncoder.finish()
  let initCommandArray = newJsArray()
  discard initCommandArray.push(cast[JsObject](initCommandBuffer))
  webgpu_init.queue.submit(initCommandArray)

  createBloomTargets()
  rebuildGroups()

  # Seed the camera at the default view before the first frame reads it. Both
  # copies, so the first frame's trail reprojection is an identity rather than a
  # jump from an uninitialized zero-zoom camera.
  resetCamera()
  previousCamera = activeCamera

  isInitialized = true
  {.emit: "console.log('WebGPU render pipeline initialized with glow, trails, and bloom');".}
  return true

proc rebuildGroups() =
  ## Rebuilds every draw pass's bind group over webgpu_init's buffers and
  ## the views the last resize left.
  for pass in Pass:
    if SHADERS[PASSES[pass].shader].stage == skRender:
      groups[pass] = groupFor(pass)

proc camera*(): Camera =
  ## The live view. Input handlers read it, move it with camera_core's pure
  ## movers, and hand the result back through setCamera.
  activeCamera

proc cameraSeeded*(): bool =
  ## Whether initWebGPURender has set the camera to the default view. Before
  ## then camera() returns a zero-zoom Camera.
  isInitialized

proc setCamera*(next: Camera) =
  ## Replace the live view. The uniform follows on the next frame; nothing here
  ## writes the GPU, so a burst of input events costs one buffer write, not one
  ## per event.
  activeCamera = next

proc resetCamera*() =
  ## Back to the whole world, centred.
  activeCamera = initCamera(float32(config.WORLD_W), float32(config.WORLD_H))

proc uploadCamera(buffer: GPUBuffer, view: Camera) =
  ## Write one Camera record into one uniform buffer.
  ##
  ## The live view and the previous frame's view go through this same proc, so
  ## the two records are filled by one piece of code and cannot disagree about
  ## where a field sits. The world extent rides along because every camera
  ## transform needs the span it wraps around, and the pass reading a camera
  ## should not have to be handed that separately.
  ##
  ## Callers skip this whenever the view has not moved, which is safe only
  ## because config.WORLD_W/WORLD_H are immutable: a world that could resize
  ## under a still camera would leave the extent in the buffer stale, and would
  ## have to force an upload on the resize.
  cameraData[CAMERA_CENTER_X] = view.centerX
  cameraData[CAMERA_CENTER_Y] = view.centerY
  cameraData[CAMERA_ZOOM] = view.zoom
  cameraData[CAMERA_WORLD_WIDTH] = float32(config.WORLD_W)
  cameraData[CAMERA_WORLD_HEIGHT] = float32(config.WORLD_H)
  cameraData[CAMERA_PAD0] = 0.0
  cameraData[CAMERA_PAD1] = 0.0
  cameraData[CAMERA_PAD2] = 0.0
  webgpu_init.queue.writeBuffer(buffer, 0, cameraData)

proc createBloomTargets() =
  ## (Re)create the two half-resolution rgba16float bloom targets at the current
  ## canvas size and rewrite the per-axis BloomParams (their texelSize tracks
  ## the half-res dimensions). Destroys any prior targets first. Called at init
  ## and on resize, mirroring recreateTrailTextures.
  if not bloomTargetA.isNil:
    bloomTargetA.destroy()
  if not bloomTargetB.isNil:
    bloomTargetB.destroy()

  let halfWidth = halfDimension(canvas.width)
  let halfHeight = halfDimension(canvas.height)

  proc createBloomTexture(label: cstring): GPUTexture =
    let desc = newJsObject()
    let size = newJsArray()
    discard size.push(halfWidth.toJs)
    discard size.push(halfHeight.toJs)
    desc["size"] = size
    desc["format"] = BLOOM_HDR_FORMAT.toJs
    desc["usage"] = bitwiseOr(gpuTextureUsageRenderAttachment, gpuTextureUsageTextureBinding).toJs
    desc["label"] = label.toJs
    return webgpu_init.device.createTexture(desc)

  bloomTargetA = createBloomTexture("Bloom Target A")
  bloomTargetB = createBloomTexture("Bloom Target B")
  bloomViewA = bloomTargetA.createView()
  bloomViewB = bloomTargetB.createView()
  views[txBloomA] = bloomViewA.toJs
  views[txBloomB] = bloomViewB.toJs

  # Per-tap UV step = direction * texelSize. Direction picks the blur axis;
  # texelSize is one over the half-res dimensions.
  let texelX = 1.0 / float32(halfWidth)
  let texelY = 1.0 / float32(halfHeight)

  let bloomH = newFloat32Array(BLOOM_PARAMS_F32_COUNT)
  bloomH[BLOOM_DIRECTION_X] = 1.0
  bloomH[BLOOM_DIRECTION_Y] = 0.0
  bloomH[BLOOM_TEXEL_SIZE_X] = texelX
  bloomH[BLOOM_TEXEL_SIZE_Y] = texelY
  webgpu_init.queue.writeBuffer(buffers[ubBloomParamsH], 0, bloomH)

  let bloomV = newFloat32Array(BLOOM_PARAMS_F32_COUNT)
  bloomV[BLOOM_DIRECTION_X] = 0.0
  bloomV[BLOOM_DIRECTION_Y] = 1.0
  bloomV[BLOOM_TEXEL_SIZE_X] = texelX
  bloomV[BLOOM_TEXEL_SIZE_Y] = texelY
  webgpu_init.queue.writeBuffer(buffers[ubBloomParamsV], 0, bloomV)

proc render*(particleCount: int, frameFactor: float) =
  ## Render particles using WebGPU with ping-pong trail rendering.
  ##
  ## Ping-pong architecture:
  ##   Frame N (trailParity=0): Read from A, Write to B, Blit B to screen
  ##   Frame N+1 (trailParity=1): Read from B, Write to A, Blit A to screen

  if not isInitialized:
    return

  # Layout matches RenderParams indices in gpu_types.nim
  renderParamsData[RENDER_RESOLUTION_X] = float32(canvas.width)
  renderParamsData[RENDER_RESOLUTION_Y] = float32(canvas.height)
  renderParamsData[RENDER_WORLD_SIZE_X] = float32(config.WORLD_W)
  renderParamsData[RENDER_WORLD_SIZE_Y] = float32(config.WORLD_H)
  renderParamsData[RENDER_BASE_SIZE] = float32(config.CONFIG.particleSize + 1)
  renderParamsData[RENDER_GLOW_INTENSITY] = float32(config.CONFIG.glowIntensity)
  renderParamsData[RENDER_VELOCITY_GLOW_SCALE] = float32(config.CONFIG.velocityGlowScale)
  renderParamsData[RENDER_MAX_VELOCITY] = float32(config.CONFIG.maxVelocity)
  # Motion-blur elongation; trail_core owns the mapping.
  renderParamsData[RENDER_TRAIL_LENGTH_SCALE] =
    float32(trailElongationScale(config.CONFIG.trailLength))
  renderParamsData[RENDER_GLOW_RADIUS_SCALE] = float32(config.CONFIG.glowRadiusScale)
  renderParamsData[RENDER_GLOW_FALLOFF] = float32(config.CONFIG.glowFalloff)
  renderParamsData[RENDER_GLOW_WARMTH] = float32(config.CONFIG.glowWarmth)
  # No floor: the neighbour sweep is world-intrinsic, so every particle in every
  # world carries a measured density and the glow reads it directly.
  renderParamsData[RENDER_GLOW_DENSITY_FLOOR] = 0.0'f32
  renderParamsData[RENDER_PAD1] = 0.0'f32
  renderParamsData[RENDER_PAD2] = 0.0'f32
  webgpu_init.queue.writeBuffer(buffers[ubRenderParams], 0, renderParamsData)

  # Camera uniform. One buffer feeds render, glow, fade, tonemap and the field
  # composite, so they all read the same view of the same instant. The upload
  # happens only when the view differs from what the buffer already holds — a
  # still camera leaves the contents correct, and comparing the whole Camera
  # (Nim lifts == over every field) keeps a future field from slipping past.
  if activeCamera != lastUploadedCamera:
    uploadCamera(buffers[ubCamera], activeCamera)
    lastUploadedCamera = activeCamera

  # The view the trail texture was drawn under, in its own buffer of the same
  # layout. The fade pass reprojects between the two, so it needs the previous
  # one as a whole camera rather than as scalars it reassembles. On the first
  # frame this equals the live view, which makes the reprojection an identity —
  # correct, since there is no history yet.
  if previousCamera != lastUploadedPrevCamera:
    uploadCamera(buffers[ubPrevCamera], previousCamera)
    lastUploadedPrevCamera = previousCamera

  # Species colors, packed as vec4f for 16-byte alignment. colorData already
  # holds what the buffer holds, so writing through it doubles as the change
  # test: a palette edit lands the same frame it happens, and every other frame
  # skips the upload. The alpha slot is what guarantees the first frame uploads
  # — colorData starts zeroed, and 1.0 never matches that.
  var colorsChanged = false
  for speciesIndex in 0 ..< config.MAX_SPECIES:
    for channel in 0 ..< 3:
      let channelValue = config.COLORS[speciesIndex * 3 + channel]
      if colorData[speciesIndex * 4 + channel] != channelValue:
        colorData[speciesIndex * 4 + channel] = channelValue
        colorsChanged = true
    if colorData[speciesIndex * 4 + 3] != 1.0:
      colorData[speciesIndex * 4 + 3] = 1.0
      colorsChanged = true
  if colorsChanged:
    webgpu_init.queue.writeBuffer(buffers[ubSpeciesColors], 0, colorData)

  # Layout matches FadeParams indices in gpu_types.nim
  # The trail length the user set, in particle diameters, becomes the
  # multiplier fade.wgsl keeps of the previous frame: higher = more of the
  # previous frame retained = longer trails, and zero clears outright. The
  # mapping lives in trail_core, where the suite measures the reference
  # frames it buys. `frameFactor` is the whole rendered frame's, since the
  # fade pass runs once per frame, after every substep.
  fadeData[FADE_AMOUNT] =
    float32(frameFadeFor(config.CONFIG.trailLength, frameFactor))
  fadeData[FADE_PAD0] = 0.0
  fadeData[FADE_PAD1] = 0.0
  fadeData[FADE_PAD2] = 0.0
  webgpu_init.queue.writeBuffer(buffers[ubFadeParams], 0, fadeData)

  # Tonemap/grade uniforms — written every frame.
  tonemapData[TONEMAP_EXPOSURE] = float32(config.CONFIG.exposure)
  tonemapData[TONEMAP_BLOOM_INTENSITY] = float32(config.CONFIG.bloomIntensity)
  tonemapData[TONEMAP_SATURATION] = float32(config.CONFIG.saturation)
  tonemapData[TONEMAP_CONTRAST] = float32(config.CONFIG.contrast)
  tonemapData[TONEMAP_TEMPERATURE] = float32(config.CONFIG.temperature)
  tonemapData[TONEMAP_PAD0] = 0.0
  tonemapData[TONEMAP_PAD1] = 0.0
  tonemapData[TONEMAP_PAD2] = 0.0
  webgpu_init.queue.writeBuffer(buffers[ubTonemapParams], 0, tonemapData)

  # The spatial drag overlay: uniform written only while a spatial slider is
  # dragged; the closed set lives in overlay_core.
  let overlayKind = overlayKindFor(live_input.dragOverlayId)
  if overlayKind != okNone:
    overlayParamsData[OVERLAY_KIND] = float32(ord(overlayKind))
    if overlayKind == okRing:
      let input = live_input.currentInput.get()
      let cursor = screenPixelToWorld(
        float32(input.mouseX), float32(input.mouseY),
        float32(canvas.width), float32(canvas.height),
        activeCamera, float32(config.WORLD_W), float32(config.WORLD_H))
      overlayParamsData[OVERLAY_CENTER_X] = cursor.x
      overlayParamsData[OVERLAY_CENTER_Y] = cursor.y
      overlayParamsData[OVERLAY_RADIUS] =
        float32(config.CONFIG.interactionRadius)
    else:
      overlayParamsData[OVERLAY_CENTER_X] = 0.0
      overlayParamsData[OVERLAY_CENTER_Y] = 0.0
      overlayParamsData[OVERLAY_RADIUS] = 0.0
    webgpu_init.queue.writeBuffer(buffers[ubOverlayParams], 0, overlayParamsData)

  # Select pre-created resources based on trail parity (ZERO allocations)
  let writeView = if trailParity == 0: trailViewB else: trailViewA
  let draws = trailDraws(readsTrailA = trailParity == 0)

  let encoderDesc = newJsObject()
  encoderDesc["label"] = "Render Command Encoder".cstring.toJs
  let commandEncoder = webgpu_init.device.createCommandEncoder(encoderDesc)

  let offscreenPassDesc = newJsObject()
  offscreenPassDesc["label"] = "Offscreen Render Pass".cstring.toJs
  gpu_profiler.attachTimestamps(offscreenPassDesc, gpu_profiler.passDraw)

  let offscreenAttachments = newJsArray()
  let offscreenAttachment = newJsObject()
  offscreenAttachment["view"] = writeView.toJs
  offscreenAttachment["loadOp"] = "clear".cstring.toJs
  # Transparent clear - glow shows through from present pass
  let clearColor = newJsObject()
  clearColor["r"] = 0.0.toJs
  clearColor["g"] = 0.0.toJs
  clearColor["b"] = 0.0.toJs
  clearColor["a"] = 0.0.toJs
  offscreenAttachment["clearValue"] = clearColor
  offscreenAttachment["storeOp"] = "store".cstring.toJs
  discard offscreenAttachments.push(offscreenAttachment)
  offscreenPassDesc["colorAttachments"] = offscreenAttachments

  let depthAttachment = newJsObject()
  depthAttachment["view"] = depthTextureView.toJs
  depthAttachment["depthLoadOp"] = "clear".cstring.toJs
  depthAttachment["depthClearValue"] = 1.0.toJs  # Far plane
  depthAttachment["depthStoreOp"] = "store".cstring.toJs
  offscreenPassDesc["depthStencilAttachment"] = depthAttachment

  let offscreenPass = commandEncoder.beginRenderPass(offscreenPassDesc)

  if config.CONFIG.trails:
    offscreenPass.setPipeline(fadePipeline)
    offscreenPass.setBindGroup(0, groups[draws.fade])
    offscreenPass.draw(3, 1, 0, 0)  # Fullscreen triangle

  # Glow draws in the present pass instead, so it never accumulates into the
  # trail texture.
  offscreenPass.setPipeline(renderPipeline)
  offscreenPass.setBindGroup(0, groups[psRender])
  offscreenPass.draw(6 * particleCount, 1, 0, 0)

  offscreenPass.endPass()

  let currentTexture = gpuContext.getCurrentTexture()
  let swapChainView = currentTexture.createView()

  # Present pass descriptor shared by both paths below: clear to background,
  # write the swap chain, and clear+discard the depth buffer glow draws against.
  proc makePresentPassDesc(label: cstring): JsObject =
    result = newJsObject()
    result["label"] = label.toJs
    gpu_profiler.attachTimestamps(result, gpu_profiler.passPresent)
    let attachments = newJsArray()
    let attachment = newJsObject()
    attachment["view"] = swapChainView.toJs
    attachment["loadOp"] = "clear".cstring.toJs
    let clearColor = newJsObject()
    clearColor["r"] = 0.04.toJs
    clearColor["g"] = 0.04.toJs
    clearColor["b"] = 0.06.toJs
    clearColor["a"] = 1.0.toJs
    attachment["clearValue"] = clearColor
    attachment["storeOp"] = "store".cstring.toJs
    discard attachments.push(attachment)
    result["colorAttachments"] = attachments
    # Every pipeline drawn in this pass (glow, tonemap, overlay) declares a
    # depthStencil state, so the pass must supply a matching attachment.
    let depthAttachment = newJsObject()
    depthAttachment["view"] = depthTextureView.toJs
    depthAttachment["depthLoadOp"] = "clear".cstring.toJs
    depthAttachment["depthClearValue"] = 1.0.toJs
    depthAttachment["depthStoreOp"] = "discard".cstring.toJs
    result["depthStencilAttachment"] = depthAttachment

  if config.CONFIG.bloomIntensity > 0.0:
    # Bloom: glow -> half-res HDR -> separable blur (H,V) -> tonemap. The
    # trail texture stays the crisp 8-bit particle layer; the tonemap
    # composites it over the blurred glow.

    # Helper: a single-color-attachment render pass clearing to black.
    # spanBegin/spanEnd mark the edges of the single passBloom profiling span
    # across the three bloom passes (first pass opens, last pass closes).
    proc beginBloomPass(view: GPUTextureView, label: cstring,
        spanBegin = false, spanEnd = false): GPURenderPassEncoder =
      let passDesc = newJsObject()
      passDesc["label"] = label.toJs
      if spanBegin:
        gpu_profiler.attachBeginTimestamp(passDesc, gpu_profiler.passBloom)
      if spanEnd:
        gpu_profiler.attachEndTimestamp(passDesc, gpu_profiler.passBloom)
      let attachments = newJsArray()
      let attachment = newJsObject()
      attachment["view"] = view.toJs
      attachment["loadOp"] = "clear".cstring.toJs
      let clear = newJsObject()
      clear["r"] = 0.0.toJs
      clear["g"] = 0.0.toJs
      clear["b"] = 0.0.toJs
      clear["a"] = 1.0.toJs
      attachment["clearValue"] = clear
      attachment["storeOp"] = "store".cstring.toJs
      discard attachments.push(attachment)
      passDesc["colorAttachments"] = attachments
      return commandEncoder.beginRenderPass(passDesc)

    # Bloom pass A: glow additively into the half-res HDR target A.
    let glowHdrPass = beginBloomPass(bloomViewA, "Glow HDR Pass",
      spanBegin = true)
    glowHdrPass.setPipeline(glowHdrPipeline)
    glowHdrPass.setBindGroup(0, groups[psGlowHdr])
    glowHdrPass.draw(6 * particleCount, 1, 0, 0)
    glowHdrPass.endPass()

    # Blur H: sample A, write B.
    let blurHPass = beginBloomPass(bloomViewB, "Bloom Blur H")
    blurHPass.setPipeline(blurPipeline)
    blurHPass.setBindGroup(0, groups[psBlurH])
    blurHPass.draw(3, 1, 0, 0)
    blurHPass.endPass()

    # Blur V: sample B, write back into A (final blurred bloom).
    let blurVPass = beginBloomPass(bloomViewA, "Bloom Blur V",
      spanEnd = true)
    blurVPass.setPipeline(blurPipeline)
    blurVPass.setBindGroup(0, groups[psBlurV])
    blurVPass.draw(3, 1, 0, 0)
    blurVPass.endPass()

    # Present: clear bg, then tonemap the trail + bloom over it.
    let presentPassDesc = makePresentPassDesc("Tonemap Present Pass")
    let presentPass = commandEncoder.beginRenderPass(presentPassDesc)

    presentPass.setPipeline(tonemapPipeline)
    presentPass.setBindGroup(0, groups[draws.tonemap])
    presentPass.draw(3, 1, 0, 0)  # Fullscreen triangle

    if overlayKind != okNone:
      presentPass.setPipeline(overlayPipeline)
      presentPass.setBindGroup(0, groups[psOverlay])
      presentPass.draw(3, 1, 0, 0)

    presentPass.endPass()

  else:
    # Bloom strength 0: additive glow, then the plain alpha blit of the trail.
    let presentPassDesc = makePresentPassDesc("Present Pass")
    let presentPass = commandEncoder.beginRenderPass(presentPassDesc)

    # Glow draws here with depthCompare="less" against a depth buffer cleared
    # to 1.0, so it sits behind every particle. The trail blit that follows
    # uses depthCompare="always" and ignores depth entirely, so particles in
    # the trail texture alpha-blend on top of the glow.
    presentPass.setPipeline(glowPipeline)
    presentPass.setBindGroup(0, groups[psGlow])
    presentPass.draw(6 * particleCount, 1, 0, 0)

    # Trail has transparent background where no particles, so glow shows through
    presentPass.setPipeline(blitPipeline)
    presentPass.setBindGroup(0, groups[draws.composite])
    presentPass.draw(3, 1, 0, 0)  # Fullscreen triangle

    if overlayKind != okNone:
      presentPass.setPipeline(overlayPipeline)
      presentPass.setBindGroup(0, groups[psOverlay])
      presentPass.draw(3, 1, 0, 0)

    presentPass.endPass()

  # Resolve pass timestamps (render encoder is the frame's final submit)
  gpu_profiler.encodeResolve(commandEncoder)

  let commandBuffer = commandEncoder.finish()
  let commandBufferArray = newJsArray()
  discard commandBufferArray.push(cast[JsObject](commandBuffer))
  webgpu_init.queue.submit(commandBufferArray)
  gpu_profiler.pumpReadback()

  trailParity = 1 - trailParity

  # The trail texture just written was drawn under THIS camera, so from the next
  # frame's point of view that is the previous one. Recorded after the submit,
  # so any camera move arriving between frames is reprojected across rather than
  # silently absorbed.
  previousCamera = activeCamera

proc recreateTrailTextures() =
  ## Recreate trail textures and bind groups at current canvas size.
  ## Called on resize. Destroys old resources before creating new ones.

  # Destroy old textures (safe even if nil on first call)
  if not trailTextureA.isNil:
    trailTextureA.destroy()
  if not trailTextureB.isNil:
    trailTextureB.destroy()
  if not depthTexture.isNil:
    depthTexture.destroy()

  let trailTextureDesc = newJsObject()
  let trailSize = newJsArray()
  discard trailSize.push(canvas.width.toJs)
  discard trailSize.push(canvas.height.toJs)
  trailTextureDesc["size"] = trailSize
  trailTextureDesc["format"] = canvasFormat.toJs
  trailTextureDesc["usage"] = bitwiseOr(gpuTextureUsageRenderAttachment, gpuTextureUsageTextureBinding).toJs
  trailTextureDesc["label"] = "Trail Texture A".cstring.toJs
  trailTextureA = webgpu_init.device.createTexture(trailTextureDesc)
  trailTextureDesc["label"] = "Trail Texture B".cstring.toJs
  trailTextureB = webgpu_init.device.createTexture(trailTextureDesc)

  trailViewA = trailTextureA.createView()
  trailViewB = trailTextureB.createView()
  views[txTrailA] = trailViewA.toJs
  views[txTrailB] = trailViewB.toJs

  let depthTextureDesc = newJsObject()
  let depthSize = newJsArray()
  discard depthSize.push(canvas.width.toJs)
  discard depthSize.push(canvas.height.toJs)
  depthTextureDesc["size"] = depthSize
  depthTextureDesc["format"] = "depth24plus".cstring.toJs
  depthTextureDesc["usage"] = gpuTextureUsageRenderAttachment.toJs
  depthTextureDesc["label"] = "Depth Texture".cstring.toJs
  depthTexture = webgpu_init.device.createTexture(depthTextureDesc)
  depthTextureView = depthTexture.createView()

  # Clear new textures to transparent (same as initWebGPURender)
  let clearEncoderDesc = newJsObject()
  clearEncoderDesc["label"] = "Trail Texture Clear (resize)".cstring.toJs
  let clearEncoder = webgpu_init.device.createCommandEncoder(clearEncoderDesc)

  let bgColorResize = newJsObject()
  bgColorResize["r"] = 0.0.toJs
  bgColorResize["g"] = 0.0.toJs
  bgColorResize["b"] = 0.0.toJs
  bgColorResize["a"] = 0.0.toJs

  let clearDescA = newJsObject()
  clearDescA["label"] = "Clear Trail A (resize)".cstring.toJs
  let clearAttachA = newJsArray()
  let clearAttA = newJsObject()
  clearAttA["view"] = trailViewA.toJs
  clearAttA["loadOp"] = "clear".cstring.toJs
  clearAttA["clearValue"] = bgColorResize
  clearAttA["storeOp"] = "store".cstring.toJs
  discard clearAttachA.push(clearAttA)
  clearDescA["colorAttachments"] = clearAttachA
  let clearA = clearEncoder.beginRenderPass(clearDescA)
  clearA.endPass()

  let clearDescB = newJsObject()
  clearDescB["label"] = "Clear Trail B (resize)".cstring.toJs
  let clearAttachB = newJsArray()
  let clearAttB = newJsObject()
  clearAttB["view"] = trailViewB.toJs
  clearAttB["loadOp"] = "clear".cstring.toJs
  clearAttB["clearValue"] = bgColorResize
  clearAttB["storeOp"] = "store".cstring.toJs
  discard clearAttachB.push(clearAttB)
  clearDescB["colorAttachments"] = clearAttachB
  let clearB = clearEncoder.beginRenderPass(clearDescB)
  clearB.endPass()

  let clearCmdBuf = clearEncoder.finish()
  let clearCmdArr = newJsArray()
  discard clearCmdArr.push(cast[JsObject](clearCmdBuf))
  webgpu_init.queue.submit(clearCmdArr)

  createBloomTargets()
  rebuildGroups()

  trailParity = 0

proc resize*() =
  ## Handle canvas resize. Recreates trail textures at new dimensions.
  canvas.width = windowInnerWidth()
  canvas.height = windowInnerHeight()

  if isInitialized:
    recreateTrailTextures()
