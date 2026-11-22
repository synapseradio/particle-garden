# Tests for src/gpu_bind.nim: the layouts, groups and buffers the executor
# builds from the pass tables bind what the hand-written code bound before it.

import std/[unittest, strutils]
import ../src/gpu_resources
import ../src/gpu_passes
import ../src/gpu_bind
import ../src/memory_layout
import ../src/gpu_types
from ../src/field_core import FIELD_W, FIELD_H

const GPU_BIND_TESTS_LOADED* = true

func entry(binding, visibility: int; kind: EntryKind;
    detail: string): LayoutEntry =
  LayoutEntry(binding: binding, visibility: visibility, kind: kind,
    detail: detail)

suite "Every Buffer Is Allocated At Its Ceiling":
  # The sizes webgpu_init allocated by hand before the tables existed.
  test "each storage buffer's allocation equals its hand-written size":
    let gridCells = MAX_GRID * MAX_GRID
    let lrCells = LR_GRID_MAX_W * LR_GRID_MAX_H * MAX_SPECIES
    let expected = [
      (sbParticlesA, MAX_PARTICLES * PARTICLE_STRIDE),
      (sbParticlesSorted, MAX_PARTICLES * PARTICLE_STRIDE),
      (sbSortedIndices, MAX_PARTICLES * 4),
      (sbVelocityDelta, MAX_PARTICLES * 2 * 4),
      (sbVelocityCoarse, MAX_PARTICLES * 2 * 4),
      (sbDensityDelta, MAX_PARTICLES * 4),
      (sbSphDensityDelta, MAX_PARTICLES * 4),
      (sbCrowdDensityDelta, MAX_PARTICLES * CROWD_DENSITY_DELTA_WORDS * 4),
      (sbFieldAlive, 4),
      (sbFieldDeposit, FIELD_W * FIELD_H * 4),
      (sbBodies, MAX_BODIES * BodyLayout.totalSize),
      (sbBodyEnvelope, MAX_BODIES * 4),
      (sbBodyAccum, MAX_BODIES * 3 * 4),
      (sbLrDensity, lrCells * 4),
      (sbLrSpectrumA, lrCells * 8),
      (sbLrSpectrumB, lrCells * 8),
      (sbLrPotential, lrCells * 4),
      (sbGridCounts, gridCells * 4),
      (sbGridOffsets, gridCells * 4),
      (sbFillPointers, gridCells * 4),
      (sbBlockSums, 256 * 4),
      (sbBlockOffsets, 256 * 4)]
    for (resource, bytes) in expected:
      checkpoint($resource)
      check allocationBytes(resource) == bytes

  test "each compute uniform's allocation equals its struct's WGSL size":
    let expected = [
      (ubGridParams, wgslUniformSize(GridParamsLayout)),
      (ubScanParams, wgslUniformSize(ScanParamsLayout)),
      (ubSimParams, wgslUniformSize(SimParamsLayout)),
      (ubIntegrationParams, wgslUniformSize(IntegrationParamsLayout)),
      (ubFieldParams, wgslUniformSize(FieldParamsLayout)),
      (ubSpeciesChemistry, wgslUniformSize(SpeciesChemistryLayout)),
      (ubBodyParams, wgslUniformSize(BodyParamsLayout)),
      (ubLrParams, wgslUniformSize(LrParamsLayout))]
    for (resource, bytes) in expected:
      checkpoint($resource)
      check allocationBytes(resource) == bytes

suite "A Clear Covers Every Word The Frame Wrote":
  # A clear shorter than the allocation passes WebGPU validation and leaves
  # the uncleared words accumulating frame over frame.
  test "the crowd buffer clears five words per live particle":
    var live = CEILINGS
    live[exParticles] = 1000
    check liveBytes(sbCrowdDensityDelta, live) == 1000 * 5 * 4

suite "Each Pass's Group Binds What Its Entry Point Uses":
  # "auto" layouts carry only the bindings an entry point uses, and a group
  # holding any other entry fails validation:
  # https://www.w3.org/TR/webgpu/#default-pipeline-layout
  test "the forward row transform binds its spectrum, params and density":
    check groupEntries(psLrFftRows) ==
      @[(1, sbLrSpectrumA), (2, ubLrParams), (3, sbLrDensity)]

  test "the inverse row transform binds its spectrum, params and potential":
    check groupEntries(psLrFftRowsInv) ==
      @[(0, sbLrSpectrumB), (2, ubLrParams), (4, sbLrPotential)]

  test "every other pass binds each resource its row names at its binding":
    for pass in Pass:
      if pass in {psLrFftRows, psLrFftRowsInv}: continue
      let decl = PASSES[pass]
      var expected: seq[(int, Resource)]
      for index, binding in SHADERS[decl.shader].bindings:
        expected.add (binding.number, decl.resources[index])
      checkpoint($pass)
      check groupEntries(pass) == expected

  test "a binding left out of a group is named nowhere in its entry's body":
    for pass in Pass:
      let decl = PASSES[pass]
      let source = SHADER_SOURCES[decl.shader]
      let opening = source.find("fn " & decl.entry & "(")
      require opening >= 0
      let nextFn = source.find("\nfn ", opening + 1)
      let body = source[opening ..< (if nextFn < 0: source.len else: nextFn)]
      for binding in SHADERS[decl.shader].bindings:
        if binding.number notin UNUSED_BY_ENTRY[pass]: continue
        checkpoint($pass & " binding " & $binding.number)
        check binding.name notin body

suite "A Layout Is Built From Its Shader's Rows":
  # Visibility bits are GPUShaderStage's: VERTEX 1, FRAGMENT 2, COMPUTE 4.
  # https://www.w3.org/TR/webgpu/#typedefdef-gpushaderstageflags
  test "the particle draw layout matches the hand-built render layout":
    check layoutEntries(shRender) == @[
      entry(0, 1, ekBuffer, "read-only-storage"),
      entry(1, 3, ekBuffer, "uniform"),
      entry(2, 1, ekBuffer, "uniform"),
      entry(4, 1, ekBuffer, "uniform")]

  test "the fade layout matches the hand-built fade layout":
    check layoutEntries(shFade) == @[
      entry(0, 2, ekTexture, "float"),
      entry(1, 2, ekSampler, "filtering"),
      entry(2, 2, ekBuffer, "uniform"),
      entry(4, 2, ekBuffer, "uniform"),
      entry(5, 2, ekBuffer, "uniform")]

  test "a compute layout carries storage, sampled and storage textures":
    check layoutEntries(shFieldResolve) == @[
      entry(0, 4, ekTexture, "float"),
      entry(1, 4, ekStorageTexture, "rgba16float"),
      entry(2, 4, ekBuffer, "storage"),
      entry(3, 4, ekBuffer, "storage")]
    check layoutEntries(shPrefixSumBlocks)[1] ==
      entry(1, 4, ekBuffer, "read-only-storage")
