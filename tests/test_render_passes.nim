# The render rows of src/gpu/gpu_passes.nim: the trail ping-pong picks draws whose rows sample the right trail, and the render uniforms hold the structs the renderer writes.

import std/unittest
import ../src/gpu/gpu_resources
import ../src/gpu/gpu_passes
import ../src/gpu/gpu_types
from ../src/core/memory_layout import MAX_SPECIES

const RENDER_PASSES_TESTS_LOADED* = true

func sampled(pass: Pass): Resource =
  PASSES[pass].resources[0]

suite "Each Frame Fades One Trail And Presents The Other":
  test "the fade samples the trail the frame reads":
    check sampled(trailDraws(readsTrailA = true).fade) == txTrailA
    check sampled(trailDraws(readsTrailA = false).fade) == txTrailB

  test "the composite and the tonemap present the trail the frame writes":
    for readsTrailA in [true, false]:
      let draws = trailDraws(readsTrailA)
      checkpoint($readsTrailA)
      check sampled(draws.composite) != sampled(draws.fade)
      check sampled(draws.tonemap) == sampled(draws.composite)

suite "Every Render Uniform Is Allocated At Its Struct's Size":
  test "each render uniform's allocation equals its hand-written size":
    let expected = [
      (ubRenderParams, wgslUniformSize(RenderParamsLayout)),
      (ubSpeciesColors, MAX_SPECIES * 4 * 4),
      (ubCamera, wgslUniformSize(CameraLayout)),
      (ubPrevCamera, wgslUniformSize(CameraLayout)),
      (ubFadeParams, wgslUniformSize(FadeParamsLayout)),
      (ubBloomParamsH, wgslUniformSize(BloomParamsLayout)),
      (ubBloomParamsV, wgslUniformSize(BloomParamsLayout)),
      (ubTonemapParams, wgslUniformSize(TonemapParamsLayout)),
      (ubOverlayParams, wgslUniformSize(OverlayParamsLayout))]
    for (resource, bytes) in expected:
      checkpoint($resource)
      check allocationBytes(resource) == bytes
