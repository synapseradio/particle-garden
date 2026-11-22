# Every shader's binding interface and every pass that runs one, as tables the
# build checks: each static check below fails compilation naming the row that
# breaks it. Pure; compiles on both backends.

import std/[os, strutils]
import gpu_resources
import sim_registry except PassDecl
from long_range_core import LR_FFT_WORKGROUP_SIZE
from field_core import fieldSteps, FIELD_W, FIELD_H
from memory_layout import MAX_PARTICLES, MAX_GRID, MAX_BODIES, MAX_SPECIES,
  LR_GRID_MAX_W, LR_GRID_MAX_H

type
  Access* = enum
    acUniform
    acRead
    acReadWrite
    acTexture
    acStorageTexture
    acSampler

  Stage* = enum
    stVertex
    stFragment

  StageKind* = enum
    skCompute
    skRender

  Binding* = object
    number*: int       ## the @binding number; the group is always 0
    name*: string
    wgslType*: string  ## as the source spells it, placeholders included
    access*: Access
    stages*: set[Stage]  ## render visibility; compute rows leave it empty
    note*: string

  ShaderDecl* = object
    file*: string      ## the source's stem under web/shaders/src
    stage*: StageKind
    workgroup*: array[3, int]  ## [0, 0, 0] for render shaders
    bindings*: seq[Binding]
    mirror*: string    ## the native oracle module; "" where none exists

  Shader* = enum
    shBinCount
    shPrefixSumLocal
    shPrefixSumBlocks
    shPrefixSumFinal
    shBinScatter
    shForces
    shForcesSph
    shIntegrate
    shFieldSeed
    shFieldDeposit
    shFieldResolve
    shRdStep
    shFieldForce
    shBodyForce
    shBodyIntegrate
    shLrDeposit
    shLrFftRows
    shLrFftRowsInverse
    shLrFftCols
    shLrKernel
    shLrForce
    shRender
    shGlow
    shFade
    shComposite
    shBlur
    shTonemap
    shOverlay

  PassDecl* = object
    shader*: Shader
    entry*: string     ## the compute entry, or the vertex entry of a render pass
    resources*: seq[Resource]  ## one per binding, in binding order
    size*: DispatchSize  ## unread for render passes, which draw

  Pass* = enum
    psBinCount
    psPrefixLocal
    psPrefixBlocks
    psPrefixFinal
    psBinScatter
    psForces
    psForcesSph
    psIntegrate
    psFieldSeed
    psFieldDeposit
    psFieldResolve
    psRdStepToFront
    psRdStepToTrail
    psFieldForce
    psBodyForce
    psBodyIntegrate
    psLrDeposit
    psLrFftRows
    psLrFftCols
    psLrKernel
    psLrFftColsInv
    psLrFftRowsInv
    psLrForce
    psRender
    psGlow
    psGlowHdr
    psFadeFromTrailA
    psFadeFromTrailB
    psCompositeTrailA
    psCompositeTrailB
    psBlurH
    psBlurV
    psTonemapTrailA
    psTonemapTrailB
    psOverlay

const FRAGMENT_ENTRY* = "fs_main"
  ## Every render shader's fragment entry.

const OUTSIDE_FRAME*: set[Pass] = {psFieldSeed}
  ## Compute passes the executor dispatches on demand rather than from a frame
  ## node: the seed runs when the field is reseeded.

const COUPLING_OWNER*: array[Coupling, Owner] = [
  cpSpecies: owSpecies,
  cpFluid: owFluid,
  cpScent: owScent,
  cpDeposit: owDeposit,
  cpLongRange: owLongRange,
  cpBodies: owBodies,
]

func pipelineKey*(pass: Pass): string =
  ## The key the frame and the executor name this pass by: psRdStepToFront is
  ## "rdStepToFront".
  let name = $pass
  $name[2].toLowerAscii & name[3 .. ^1]

func b(number: int; name, wgslType: string; access: Access;
    stages: set[Stage] = {}; note = ""): Binding =
  Binding(number: number, name: name, wgslType: wgslType, access: access,
    stages: stages, note: note)

func line(size: int): array[3, int] = [size, 1, 1]

const
  ParticleGroup = line(128)
    ## Every per-particle shader's width: the executor divides the particle
    ## count by bin-count's width for all of them.
  ScanBlock = line(256)
    ## The `BLOCK_SIZE` constant in prefix-sum-local.wgsl and
    ## prefix-sum-blocks.wgsl spells this width by hand.
  FieldTile = [16, 16, 1]
  NoWorkgroup = [0, 0, 0]
  Fragment = {stFragment}

const SHADERS*: array[Shader, ShaderDecl] = [
  shBinCount: ShaderDecl(file: "bin-count", stage: skCompute,
    workgroup: ParticleGroup, mirror: "grid_core",
    bindings: @[
      b(0, "params", "GridParams", acUniform),
      b(1, "particles", "array<Particle>", acRead),
      b(2, "cellCounts", "array<atomic<u32>>", acReadWrite)]),
  shPrefixSumLocal: ShaderDecl(file: "prefix-sum-local", stage: skCompute,
    workgroup: ScanBlock,
    mirror: "grid_core", bindings: @[
      b(0, "params", "ScanParams", acUniform),
      b(1, "data", "array<u32>", acRead),
      b(2, "offsets", "array<u32>", acReadWrite),
      b(3, "blockSums", "array<u32>", acReadWrite)]),
  shPrefixSumBlocks: ShaderDecl(file: "prefix-sum-blocks", stage: skCompute,
    workgroup: ScanBlock,
    mirror: "grid_core", bindings: @[
      b(0, "params", "ScanParams", acUniform),
      b(1, "blockSums", "array<u32>", acRead),
      b(2, "blockOffsets", "array<u32>", acReadWrite)]),
  shPrefixSumFinal: ShaderDecl(file: "prefix-sum-final", stage: skCompute,
    workgroup: ScanBlock,
    mirror: "grid_core", bindings: @[
      b(0, "params", "ScanParams", acUniform),
      b(1, "offsets", "array<u32>", acReadWrite),
      b(2, "blockOffsets", "array<u32>", acRead)]),
  shBinScatter: ShaderDecl(file: "bin-scatter", stage: skCompute,
    workgroup: ParticleGroup, mirror: "grid_core",
    bindings: @[
      b(0, "params", "GridParams", acUniform),
      b(1, "srcParticles", "array<Particle>", acRead),
      b(2, "dstParticlesSorted", "array<Particle>", acReadWrite),
      b(3, "sortedIndices", "array<u32>", acReadWrite),
      b(4, "fillOffsets", "array<atomic<u32>>", acReadWrite,
        note = "running write cursors, seeded from the exclusive scan")]),
  shForces: ShaderDecl(file: "forces", stage: skCompute,
    workgroup: ParticleGroup, mirror: "physics_core",
    bindings: @[
      b(0, "params", "SimParams", acUniform),
      b(1, "particlesSorted", "array<Particle>", acRead),
      b(2, "sortedToOriginal", "array<u32>", acRead),
      b(3, "cellStartOffsets", "array<u32>", acRead),
      b(4, "cellParticleCounts", "array<u32>", acRead),
      b(5, "velocityDeltaFixed", "array<atomic<i32>>", acReadWrite),
      b(6, "densityDeltaFixed", "array<atomic<i32>>", acReadWrite,
        note = "same-species density, the renderer's"),
      b(7, "crowdDensityDeltaFixed", "array<atomic<i32>>", acReadWrite,
        note = "species-blind crowd density")]),
  shForcesSph: ShaderDecl(file: "forces-sph", stage: skCompute,
    workgroup: ParticleGroup, mirror: "sph_core",
    bindings: @[
      b(0, "params", "SimParams", acUniform),
      b(1, "particlesSorted", "array<Particle>", acRead),
      b(2, "sortedToOriginal", "array<u32>", acRead),
      b(3, "cellStartOffsets", "array<u32>", acRead),
      b(4, "cellParticleCounts", "array<u32>", acRead),
      b(5, "velocityDeltaFixed", "array<atomic<i32>>", acReadWrite),
      b(6, "sphDensityDeltaFixed", "array<atomic<i32>>", acReadWrite,
        note = "the fluid's own kernel density"),
      b(7, "velocityCoarseFixed", "array<atomic<i32>>", acReadWrite,
        note = "the velocity accumulator's coarse word")]),
  shIntegrate: ShaderDecl(file: "integrate", stage: skCompute,
    workgroup: ParticleGroup, mirror: "physics_core",
    bindings: @[
      b(0, "params", "IntegrationParams", acUniform),
      b(1, "particles", "array<Particle>", acReadWrite),
      b(2, "velocityDeltaFixed", "array<i32>", acRead),
      b(3, "densityDeltaFixed", "array<i32>", acRead),
      b(4, "sphDensityDeltaFixed", "array<i32>", acRead),
      b(5, "crowdDensityDeltaFixed", "array<i32>", acRead),
      b(6, "velocityCoarseFixed", "array<i32>", acRead)]),
  shFieldSeed: ShaderDecl(file: "field-seed", stage: skCompute,
    workgroup: FieldTile, mirror: "field_core", bindings: @[
      b(0, "dstField", "texture_storage_2d<rgba16float, write>",
        acStorageTexture),
      b(1, "params", "FieldParams", acUniform)]),
  shFieldDeposit: ShaderDecl(file: "field-deposit", stage: skCompute,
    workgroup: ParticleGroup,
    mirror: "field_core", bindings: @[
      b(0, "grid", "GridParams", acUniform),
      b(1, "particles", "array<Particle>", acRead),
      b(2, "fieldDeposit", "array<atomic<i32>>", acReadWrite),
      b(3, "params", "FieldParams", acUniform),
      b(4, "chemistry", "SpeciesChemistry", acUniform)]),
  shFieldResolve: ShaderDecl(file: "field-resolve", stage: skCompute,
    workgroup: FieldTile, bindings: @[
      b(0, "srcField", "texture_2d<f32>", acTexture),
      b(1, "dstField", "texture_storage_2d<rgba16float, write>",
        acStorageTexture),
      b(2, "fieldDeposit", "array<atomic<i32>>", acReadWrite,
        note = "zeroed cell by cell as it is consumed"),
      b(3, "aliveCells", "array<atomic<u32>>", acReadWrite,
        note = "the one-word census the dormancy signal reads back")]),
  shRdStep: ShaderDecl(file: "rd-step", stage: skCompute,
    workgroup: FieldTile, mirror: "field_core", bindings: @[
      b(0, "srcField", "texture_2d<f32>", acTexture),
      b(1, "dstField", "texture_storage_2d<rgba16float, write>",
        acStorageTexture),
      b(2, "params", "FieldParams", acUniform)]),
  shFieldForce: ShaderDecl(file: "field-force", stage: skCompute,
    workgroup: ParticleGroup, mirror: "field_core",
    bindings: @[
      b(0, "grid", "GridParams", acUniform),
      b(1, "particles", "array<Particle>", acRead),
      b(2, "field", "texture_2d<f32>", acTexture),
      b(3, "velocityDeltaFixed", "array<atomic<i32>>", acReadWrite),
      b(4, "params", "FieldParams", acUniform),
      b(5, "chemistry", "SpeciesChemistry", acUniform)]),
  shBodyForce: ShaderDecl(file: "body-force", stage: skCompute,
    workgroup: ParticleGroup, mirror: "body_core",
    bindings: @[
      b(0, "grid", "GridParams", acUniform),
      b(1, "particles", "array<Particle>", acRead),
      b(2, "bodies", "array<Body>", acRead),
      b(3, "envelope", "array<f32>", acRead,
        note = "written from Nim every frame"),
      b(4, "velocityDeltaFixed", "array<atomic<i32>>", acReadWrite),
      b(5, "params", "BodyParams", acUniform),
      b(6, "bodyAccum", "array<atomic<i32>>", acReadWrite,
        note = "the reaction each body receives")]),
  shBodyIntegrate: ShaderDecl(file: "body-integrate", stage: skCompute,
    workgroup: line(64),
    mirror: "body_core", bindings: @[
      b(0, "bodies", "array<Body>", acReadWrite),
      b(1, "envelope", "array<f32>", acRead),
      b(2, "bodyAccum", "array<i32>", acRead),
      b(3, "params", "BodyParams", acUniform)]),
  shLrDeposit: ShaderDecl(file: "lr-deposit", stage: skCompute,
    workgroup: ParticleGroup,
    mirror: "long_range_core", bindings: @[
      b(0, "grid", "GridParams", acUniform),
      b(1, "particles", "array<Particle>", acRead),
      b(2, "lrDensity", "array<atomic<i32>>", acReadWrite),
      b(3, "params", "LrParams", acUniform)]),
  shLrFftRows: ShaderDecl(file: "lr-fft-rows", stage: skCompute,
    workgroup: line(LR_FFT_WORKGROUP_SIZE), mirror: "long_range_core",
    bindings: @[
      b(0, "srcDensity", "array<i32>", acRead),
      b(1, "dstSpectrum", "array<vec2<f32>>", acReadWrite),
      b(2, "params", "LrParams", acUniform)]),
  shLrFftRowsInverse: ShaderDecl(file: "lr-fft-rows-inverse",
    stage: skCompute, workgroup: line(LR_FFT_WORKGROUP_SIZE),
    mirror: "long_range_core", bindings: @[
      b(0, "srcSpectrum", "array<vec2<f32>>", acRead),
      b(1, "dstPotential", "array<f32>", acReadWrite),
      b(2, "params", "LrParams", acUniform)]),
  shLrFftCols: ShaderDecl(file: "lr-fft-cols", stage: skCompute,
    workgroup: line(LR_FFT_WORKGROUP_SIZE), mirror: "long_range_core",
    bindings: @[
      b(0, "srcSpectrum", "array<vec2<f32>>", acRead),
      b(1, "dstSpectrum", "array<vec2<f32>>", acReadWrite),
      b(2, "params", "LrParams", acUniform)]),
  shLrKernel: ShaderDecl(file: "lr-kernel", stage: skCompute,
    workgroup: line(256),
    mirror: "long_range_core", bindings: @[
      b(0, "srcSpectrum", "array<vec2<f32>>", acRead),
      b(1, "dstSpectrum", "array<vec2<f32>>", acReadWrite),
      b(2, "params", "LrParams", acUniform),
      b(3, "sim", "SimParams", acUniform,
        note = "where the attraction matrix lives")]),
  shLrForce: ShaderDecl(file: "lr-force", stage: skCompute,
    workgroup: ParticleGroup,
    mirror: "long_range_core", bindings: @[
      b(0, "grid", "GridParams", acUniform),
      b(1, "particles", "array<Particle>", acRead),
      b(2, "lrPotential", "array<f32>", acRead),
      b(3, "velocityDeltaFixed", "array<atomic<i32>>", acReadWrite),
      b(4, "params", "LrParams", acUniform)]),
  shRender: ShaderDecl(file: "render", stage: skRender,
    workgroup: NoWorkgroup, mirror: "trail_core", bindings: @[
      b(0, "particles", "array<Particle>", acRead, {stVertex}),
      b(1, "params", "RenderParams", acUniform, {stVertex, stFragment}),
      b(2, "colors", "array<vec4f, {{MAX_SPECIES}}>", acUniform, {stVertex}),
      b(4, "cam", "Camera", acUniform, {stVertex},
        note = "binding 3 stays free: render shares this layout with glow")]),
  shGlow: ShaderDecl(file: "glow", stage: skRender,
    workgroup: NoWorkgroup, mirror: "glow_core", bindings: @[
      b(0, "particles", "array<Particle>", acRead, {stVertex}),
      b(1, "params", "RenderParams", acUniform, {stVertex, stFragment}),
      b(2, "colors", "array<vec4f, {{MAX_SPECIES}}>", acUniform, {stVertex}),
      b(4, "cam", "Camera", acUniform, {stVertex})]),
  shFade: ShaderDecl(file: "fade", stage: skRender,
    workgroup: NoWorkgroup, mirror: "trail_core", bindings: @[
      b(0, "prevFrame", "texture_2d<f32>", acTexture, Fragment),
      b(1, "prevSampler", "sampler", acSampler, Fragment),
      b(2, "params", "FadeParams", acUniform, Fragment),
      b(4, "cam", "Camera", acUniform, Fragment),
      b(5, "prevCam", "Camera", acUniform, Fragment,
        note = "the previous frame's camera, for the trail reprojection")]),
  shComposite: ShaderDecl(file: "composite", stage: skRender,
    workgroup: NoWorkgroup, bindings: @[
      b(0, "inputTexture", "texture_2d<f32>", acTexture, Fragment),
      b(1, "inputSampler", "sampler", acSampler, Fragment)]),
  shBlur: ShaderDecl(file: "blur", stage: skRender,
    workgroup: NoWorkgroup, mirror: "bloom_core", bindings: @[
      b(0, "srcTexture", "texture_2d<f32>", acTexture, Fragment),
      b(1, "srcSampler", "sampler", acSampler, Fragment),
      b(2, "params", "BloomParams", acUniform, Fragment)]),
  shTonemap: ShaderDecl(file: "tonemap", stage: skRender,
    workgroup: NoWorkgroup, mirror: "bloom_core", bindings: @[
      b(0, "trailTexture", "texture_2d<f32>", acTexture, Fragment),
      b(1, "bloomTexture", "texture_2d<f32>", acTexture, Fragment),
      b(2, "texSampler", "sampler", acSampler, Fragment),
      b(3, "params", "TonemapParams", acUniform, Fragment)]),
  shOverlay: ShaderDecl(file: "overlay", stage: skRender,
    workgroup: NoWorkgroup, mirror: "overlay_core", bindings: @[
      b(0, "overlay", "OverlayParams", acUniform, Fragment),
      b(1, "cam", "Camera", acUniform, Fragment),
      b(2, "params", "RenderParams", acUniform, Fragment)]),
]

func compute(shader: Shader; entry: string; size: DispatchSize;
    resources: seq[Resource]): PassDecl =
  PassDecl(shader: shader, entry: entry, resources: resources, size: size)

func draw(shader: Shader; resources: seq[Resource]): PassDecl =
  PassDecl(shader: shader, entry: "vs_main", resources: resources, size: dsOne)

const
  ParticleDraw = @[sbParticlesA, ubRenderParams, ubSpeciesColors, ubCamera]

const PASSES*: array[Pass, PassDecl] = [
  psBinCount: compute(shBinCount, "main", dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, sbGridCounts]),
  psPrefixLocal: compute(shPrefixSumLocal, "main", dsScanBlocks,
    @[ubScanParams, sbGridCounts, sbGridOffsets, sbBlockSums]),
  psPrefixBlocks: compute(shPrefixSumBlocks, "main", dsOne,
    @[ubScanParams, sbBlockSums, sbBlockOffsets]),
  psPrefixFinal: compute(shPrefixSumFinal, "main", dsScanBlocks,
    @[ubScanParams, sbGridOffsets, sbBlockOffsets]),
  psBinScatter: compute(shBinScatter, "main", dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, sbParticlesSorted, sbSortedIndices,
      sbFillPointers]),
  psForces: compute(shForces, "computeForces", dsParticleWorkgroups,
    @[ubSimParams, sbParticlesSorted, sbSortedIndices, sbGridOffsets,
      sbGridCounts, sbVelocityDelta, sbDensityDelta, sbCrowdDensityDelta]),
  psForcesSph: compute(shForcesSph, "computeForces", dsParticleWorkgroups,
    @[ubSimParams, sbParticlesSorted, sbSortedIndices, sbGridOffsets,
      sbGridCounts, sbVelocityDelta, sbSphDensityDelta, sbVelocityCoarse]),
  psIntegrate: compute(shIntegrate, "integrate", dsParticleWorkgroups,
    @[ubIntegrationParams, sbParticlesA, sbVelocityDelta, sbDensityDelta,
      sbSphDensityDelta, sbCrowdDensityDelta, sbVelocityCoarse]),
  psFieldSeed: compute(shFieldSeed, "seedField", dsFieldWorkgroups,
    @[txFieldFront, ubFieldParams]),
  psFieldDeposit: compute(shFieldDeposit, "depositField",
    dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, sbFieldDeposit, ubFieldParams,
      ubSpeciesChemistry]),
  psFieldResolve: compute(shFieldResolve, "resolveField", dsFieldWorkgroups,
    @[txFieldFront, txFieldTrail, sbFieldDeposit, sbFieldAlive]),
  psRdStepToFront: compute(shRdStep, "rdStep", dsFieldWorkgroups,
    @[txFieldTrail, txFieldFront, ubFieldParams]),
  psRdStepToTrail: compute(shRdStep, "rdStep", dsFieldWorkgroups,
    @[txFieldFront, txFieldTrail, ubFieldParams]),
  psFieldForce: compute(shFieldForce, "applyFieldForce", dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, txFieldFront, sbVelocityDelta,
      ubFieldParams, ubSpeciesChemistry]),
  psBodyForce: compute(shBodyForce, "applyBodyForce", dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, sbBodies, sbBodyEnvelope, sbVelocityDelta,
      ubBodyParams, sbBodyAccum]),
  psBodyIntegrate: compute(shBodyIntegrate, "integrateBodies", dsOne,
    @[sbBodies, sbBodyEnvelope, sbBodyAccum, ubBodyParams]),
  psLrDeposit: compute(shLrDeposit, "depositCharge", dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, sbLrDensity, ubLrParams]),
  psLrFftRows: compute(shLrFftRows, "transformRows", dsLrRowWorkgroups,
    @[sbLrDensity, sbLrSpectrumA, ubLrParams]),
  psLrFftCols: compute(shLrFftCols, "transformCols", dsLrColWorkgroups,
    @[sbLrSpectrumA, sbLrSpectrumB, ubLrParams]),
  psLrKernel: compute(shLrKernel, "mixSpectra", dsLrBinWorkgroups,
    @[sbLrSpectrumB, sbLrSpectrumA, ubLrParams, ubSimParams]),
  psLrFftColsInv: compute(shLrFftCols, "transformColsInverse",
    dsLrColWorkgroups, @[sbLrSpectrumA, sbLrSpectrumB, ubLrParams]),
  psLrFftRowsInv: compute(shLrFftRowsInverse, "transformRowsInverse",
    dsLrRowWorkgroups, @[sbLrSpectrumB, sbLrPotential, ubLrParams]),
  psLrForce: compute(shLrForce, "applyLongRangeForce", dsParticleWorkgroups,
    @[ubGridParams, sbParticlesA, sbLrPotential, sbVelocityDelta,
      ubLrParams]),
  psRender: draw(shRender, ParticleDraw),
  psGlow: draw(shGlow, ParticleDraw),
  psGlowHdr: draw(shGlow, ParticleDraw),
  psFadeFromTrailA: draw(shFade,
    @[txTrailA, smLinear, ubFadeParams, ubCamera, ubPrevCamera]),
  psFadeFromTrailB: draw(shFade,
    @[txTrailB, smLinear, ubFadeParams, ubCamera, ubPrevCamera]),
  psCompositeTrailA: draw(shComposite, @[txTrailA, smLinear]),
  psCompositeTrailB: draw(shComposite, @[txTrailB, smLinear]),
  psBlurH: draw(shBlur, @[txBloomA, smLinear, ubBloomParamsH]),
  psBlurV: draw(shBlur, @[txBloomB, smLinear, ubBloomParamsV]),
  psTonemapTrailA: draw(shTonemap,
    @[txTrailA, txBloomA, smLinear, ubTonemapParams]),
  psTonemapTrailB: draw(shTonemap,
    @[txTrailB, txBloomA, smLinear, ubTonemapParams]),
  psOverlay: draw(shOverlay, @[ubOverlayParams, ubCamera, ubRenderParams]),
]

type TrailDraws* = object
  fade*, composite*, tonemap*: Pass

func trailDraws*(readsTrailA: bool): TrailDraws =
  ## The draws of a frame that reads last frame's trail from one texture and
  ## draws this frame's into the other: the fade samples the trail read, and
  ## the composite and the tonemap present the trail drawn.
  if readsTrailA:
    TrailDraws(fade: psFadeFromTrailA, composite: psCompositeTrailB,
      tonemap: psTonemapTrailB)
  else:
    TrailDraws(fade: psFadeFromTrailB, composite: psCompositeTrailA,
      tonemap: psTonemapTrailA)

const SHADER_SOURCES*: array[Shader, string] = block:
  const sourceDir = currentSourcePath().parentDir.parentDir /
    "web" / "shaders" / "src"
  var sources: array[Shader, string]
  for shader in Shader:
    sources[shader] = staticRead(sourceDir / SHADERS[shader].file & ".wgsl")
  sources

proc embedShaders*(dir: static string): array[Shader, string] {.compileTime.} =
  ## Every shader's WGSL from `dir`, read at compile time.
  for shader in Shader:
    result[shader] = staticRead(dir / SHADERS[shader].file & ".wgsl")

const FULL_FRAME* = buildFrame(WorldCouplings(forces: 1.0, fluid: 1.0,
  deposit: 1.0, fieldForce: 1.0, bodies: 1.0, longRange: 1.0), fieldSteps(3))
  ## The frame with every coupling acting and both field step directions run.

func writes(access: Access): bool =
  access in {acReadWrite, acStorageTexture}

func fits(kind: ResourceKind; access: Access): bool =
  case kind
  of rkStorage: access in {acRead, acReadWrite}
  of rkUniform: access == acUniform
  of rkTexture: access in {acTexture, acStorageTexture}
  of rkSampler: access == acSampler

func bindingCountErrors*(shaders: array[Shader, ShaderDecl];
    passes: array[Pass, PassDecl]): seq[string] =
  ## Static check 1: a pass binds one resource per binding its shader declares.
  for pass in Pass:
    let shader = passes[pass].shader
    if passes[pass].resources.len != shaders[shader].bindings.len:
      result.add $pass & " binds " & $passes[pass].resources.len &
        " resources against the " & $shaders[shader].bindings.len &
        " bindings " & $shader & " declares"

func accessErrors*(resources: array[Resource, ResourceDecl];
    shaders: array[Shader, ShaderDecl];
    passes: array[Pass, PassDecl]): seq[string] =
  ## Static check 2: each binding's access fits the kind of resource bound there.
  for pass in Pass:
    let bindings = shaders[passes[pass].shader].bindings
    for i in 0 ..< min(bindings.len, passes[pass].resources.len):
      let resource = passes[pass].resources[i]
      if not fits(resources[resource].kind, bindings[i].access):
        result.add $pass & " binding " & $bindings[i].number & " binds " &
          $resource & " (" & $resources[resource].kind & ") where " &
          $passes[pass].shader & " declares " & $bindings[i].access

func aliasErrors*(shaders: array[Shader, ShaderDecl];
    passes: array[Pass, PassDecl]): seq[string] =
  ## Static check 3: no pass binds one resource twice where either binding writes.
  for pass in Pass:
    let bindings = shaders[passes[pass].shader].bindings
    let bound = passes[pass].resources
    let count = min(bindings.len, bound.len)
    for i in 0 ..< count:
      for j in i + 1 ..< count:
        if bound[i] == bound[j] and
            (bindings[i].access.writes or bindings[j].access.writes):
          result.add $pass & " binds " & $bound[i] & " at bindings " &
            $bindings[i].number & " and " & $bindings[j].number &
            ", and one of them writes"

func cadenceOf(reset: Reset): FrameNodeCadence =
  case reset
  of rsNever, rsEverySubstep: fncEverySubstep
  of rsOncePerFrame: fncOncePerFrame

func resetErrors*(resources: array[Resource, ResourceDecl];
    shaders: array[Shader, ShaderDecl]; passes: array[Pass, PassDecl];
    frame: FrameDescription): seq[string] =
  ## Static check 4: a resource that resets is written only atomically, and the
  ## frame clears it at its reset's cadence and clears nothing else.
  for pass in Pass:
    let bindings = shaders[passes[pass].shader].bindings
    for i in 0 ..< min(bindings.len, passes[pass].resources.len):
      let resource = passes[pass].resources[i]
      if resources[resource].reset != rsNever and bindings[i].access.writes and
          "atomic<" notin bindings[i].wgslType:
        result.add $pass & " writes " & $resource & " as " &
          bindings[i].wgslType & ", but " & $resource &
          " resets, so it may only be accumulated atomically"
  var cleared: array[Resource, seq[FrameNodeCadence]]
  for node in frame:
    if node.kind == fnkClearBuffer:
      cleared[node.clearTarget].add node.cadence
  for resource in Resource:
    let reset = resources[resource].reset
    if reset == rsNever:
      if cleared[resource].len > 0:
        result.add "the frame clears " & $resource &
          ", which declares no reset"
    elif cleared[resource] != @[cadenceOf(reset)]:
      result.add $resource & " resets " & $reset & " but the frame clears it " &
        $cleared[resource]

func ownerOf(pass: Pass; couplings: array[Coupling, CouplingDecl]): Owner =
  result = owWorld
  for coupling in Coupling:
    for owned in couplings[coupling].passes:
      if owned.pipeline == pipelineKey(pass):
        return COUPLING_OWNER[coupling]

func privacyErrors*(resources: array[Resource, ResourceDecl];
    passes: array[Pass, PassDecl];
    couplings: array[Coupling, CouplingDecl]): seq[string] =
  ## Static check 5: a private resource is bound only by its owner's passes.
  for pass in Pass:
    let owner = ownerOf(pass, couplings)
    for resource in passes[pass].resources:
      let privateTo = resources[resource].private
      if privateTo != owWorld and privateTo != owner:
        result.add $pass & " binds " & $resource & ", private to " &
          $privateTo & ", from a pass " & $owner & " owns"

func coverageErrors*(shaders: array[Shader, ShaderDecl];
    passes: array[Pass, PassDecl]; frame: FrameDescription): seq[string] =
  ## Static check 6: every compute pass sits in exactly one node of the frame at
  ## its row's size, every dispatch names a pass, and every shader has a pass.
  var nodesHolding: array[Pass, int]
  for node in frame:
    if node.kind != fnkComputePass:
      continue
    var inThisNode: set[Pass]
    for step in node.dispatches:
      var named = false
      for pass in Pass:
        if pipelineKey(pass) == step.pipelineKey and
            shaders[passes[pass].shader].stage == skCompute:
          named = true
          inThisNode.incl pass
          if step.size != passes[pass].size:
            result.add $pass & " is dispatched at " & $step.size &
              " but its row says " & $passes[pass].size
      if not named:
        result.add "the frame dispatches \"" & step.pipelineKey &
          "\", which names no compute pass"
    for pass in inThisNode:
      inc nodesHolding[pass]
  for pass in Pass:
    if shaders[passes[pass].shader].stage != skCompute:
      continue
    let expected = if pass in OUTSIDE_FRAME: 0 else: 1
    if nodesHolding[pass] != expected:
      result.add $pass & " sits in " & $nodesHolding[pass] &
        " nodes of the frame, not " & $expected
  for shader in Shader:
    var run = false
    for pass in Pass:
      if passes[pass].shader == shader:
        run = true
    if not run:
      result.add $shader & " has no pass"

func entryErrors*(shaders: array[Shader, ShaderDecl];
    passes: array[Pass, PassDecl];
    sources: array[Shader, string]): seq[string] =
  ## Static check 7: each pass's entry point is defined in its shader's source.
  for pass in Pass:
    let shader = passes[pass].shader
    var entries = @[passes[pass].entry]
    if shaders[shader].stage == skRender:
      entries.add FRAGMENT_ENTRY
    for entry in entries:
      if ("fn " & entry & "(") notin sources[shader]:
        result.add $pass & " enters " & $shader & " at " & entry &
          ", which " & shaders[shader].file & ".wgsl does not define"

func parseDeclaration(line: string): Binding =
  ## One `@group(0) @binding(n) var<...> name: type;` line, comment stripped.
  let numberStart = line.find("@binding(") + "@binding(".len
  result.number = parseInt(line[numberStart ..< line.find(')', numberStart)])
  var rest = line[line.find("var", numberStart) + "var".len .. ^1]
  var qualifier = ""
  if rest.startsWith("<"):
    qualifier = rest[1 ..< rest.find('>')].replace(" ", "")
    rest = rest[rest.find('>') + 1 .. ^1]
  let colon = rest.find(':')
  result.name = rest[0 ..< colon].strip
  result.wgslType = rest[colon + 1 ..< rest.rfind(';')].strip
  result.access =
    if qualifier == "uniform": acUniform
    elif qualifier == "storage,read": acRead
    elif qualifier == "storage,read_write": acReadWrite
    elif result.wgslType.startsWith("texture_storage"): acStorageTexture
    elif result.wgslType.startsWith("texture"): acTexture
    else: acSampler

const BINDINGS_DIRECTIVE* = "//! bindings"
  ## The source line the bundler replaces with the row's declarations.

func withoutComment(line: string): string =
  let commentAt = line.find("//")
  if commentAt >= 0: line[0 ..< commentAt] else: line

func bindingSiteErrors*(shaders: array[Shader, ShaderDecl];
    sources: array[Shader, string]): seq[string] =
  ## Each source holds the bindings directive once and declares no binding by
  ## hand, so its row is the only declaration.
  for shader in Shader:
    var directives = 0
    for rawLine in sources[shader].splitLines:
      if rawLine.strip == BINDINGS_DIRECTIVE:
        inc directives
      let line = rawLine.withoutComment
      if "@binding(" in line:
        let declared = parseDeclaration(line)
        result.add $shader & " declares binding " & $declared.number & " " &
          declared.name & " in " & shaders[shader].file &
          ".wgsl; declare it in its SHADERS row instead"
    if directives != 1:
      result.add shaders[shader].file & ".wgsl holds " & $directives &
        " `" & BINDINGS_DIRECTIVE & "` lines where " & $shader & " needs one"

func isIdentChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

func skipSpaces(code: string; at: int): int =
  result = at
  while result < code.len and code[result] in {' ', '\t', '\n', '\r'}:
    inc result

func endOfAccessChain(code: string; at: int): int =
  ## The index past `[...]` and `.field` accessors following an identifier.
  result = code.skipSpaces(at)
  while result < code.len:
    if code[result] == '[':
      var depth = 0
      while result < code.len:
        if code[result] == '[': inc depth
        elif code[result] == ']':
          dec depth
          if depth == 0:
            break
        inc result
      result = code.skipSpaces(result + 1)
    elif code[result] == '.':
      inc result
      while result < code.len and code[result].isIdentChar:
        inc result
      result = code.skipSpaces(result)
    else:
      break

func isAssignedAt(code: string; at: int): bool =
  ## Whether the text at `at` is an assignment, compound assignment, or
  ## increment rather than a comparison.
  let rest = code[at ..< min(at + 3, code.len)]
  if rest.startsWith("<<=") or rest.startsWith(">>=") or
      rest.startsWith("++") or rest.startsWith("--"):
    return true
  if rest.len >= 2 and rest[0] in {'+', '-', '*', '/', '%', '&', '|', '^'} and
      rest[1] == '=':
    return true
  rest.len >= 1 and rest[0] == '=' and (rest.len < 2 or rest[1] != '=')

func callBefore(code: string; at: int): string =
  ## The callee whose opening parenthesis precedes `at`, skipping one `&`.
  var i = at - 1
  while i >= 0 and code[i] in {' ', '\t', '&'}:
    dec i
  if i < 0 or code[i] != '(':
    return ""
  dec i
  while i >= 0 and code[i] in {' ', '\t'}:
    dec i
  let calleeEnd = i + 1
  while i >= 0 and code[i].isIdentChar:
    dec i
  code[i + 1 ..< calleeEnd]

func writesAt(code: string; at, nameLen: int): bool =
  let callee = code.callBefore(at)
  if callee == "textureStore" or
      (callee.startsWith("atomic") and callee != "atomicLoad"):
    return true
  code.isAssignedAt(code.endOfAccessChain(at + nameLen))

func readOnlyWriteErrors*(shaders: array[Shader, ShaderDecl];
    sources: array[Shader, string]): seq[string] =
  ## A source stores into no binding its row declares read-only, uniform, or
  ## sampled. A store through a pointer taken with `let p = &name` goes unseen.
  for shader in Shader:
    var code = ""
    for line in sources[shader].splitLines:
      code.add line.withoutComment & "\n"
    for binding in shaders[shader].bindings:
      if binding.access.writes:
        continue
      var at = code.find(binding.name)
      while at >= 0:
        let after = at + binding.name.len
        let whole = (at == 0 or not (code[at - 1].isIdentChar or
          code[at - 1] == '.')) and
          (after >= code.len or not code[after].isIdentChar)
        if whole and code.writesAt(at, binding.name.len):
          result.add $shader & " writes binding " & $binding.number & " " &
            binding.name & ", which its row declares " & $binding.access
          break
        at = code.find(binding.name, after)

func addressSpace(access: Access): string =
  case access
  of acUniform: "<uniform>"
  of acRead: "<storage, read>"
  of acReadWrite: "<storage, read_write>"
  of acTexture, acStorageTexture, acSampler: ""

func declarationLines*(shader: ShaderDecl): string =
  ## The WGSL declaration of each binding, one line each, its note as a
  ## trailing comment.
  for binding in shader.bindings:
    result.add "@group(0) @binding(" & $binding.number & ") var" &
      binding.access.addressSpace & " " & binding.name & ": " &
      binding.wgslType & ";"
    if binding.note.len > 0:
      result.add "  // " & binding.note
    result.add "\n"

template requireNone*(errors: seq[string]) =
  ## Fails compilation listing each error.
  static: doAssert errors.len == 0, "\n" & errors.join("\n")

requireNone(bindingCountErrors(SHADERS, PASSES))
requireNone(accessErrors(RESOURCES, SHADERS, PASSES))
requireNone(aliasErrors(SHADERS, PASSES))
requireNone(resetErrors(RESOURCES, SHADERS, PASSES, FULL_FRAME))
requireNone(privacyErrors(RESOURCES, PASSES, COUPLINGS))
requireNone(coverageErrors(SHADERS, PASSES, FULL_FRAME))
requireNone(entryErrors(SHADERS, PASSES, SHADER_SOURCES))
requireNone(bindingSiteErrors(SHADERS, SHADER_SOURCES))
requireNone(readOnlyWriteErrors(SHADERS, SHADER_SOURCES))

type BufferResource* = range[sbGridCounts .. ubOverlayParams]
  ## The rows that allocate a GPU buffer.

func ceilDiv(numerator, denominator: int): int =
  (numerator + denominator - 1) div denominator

# The largest count of each extent, which sizes every buffer.
const CEILINGS*: array[Extent, int] = [
  exParticles: MAX_PARTICLES,
  exGridCells: MAX_GRID * MAX_GRID,
  exScanBlocks: ceilDiv(MAX_GRID * MAX_GRID,
    SHADERS[shPrefixSumLocal].workgroup[0]),
  exFieldCells: FIELD_W * FIELD_H,
  exBodies: MAX_BODIES,
  exLrCells: LR_GRID_MAX_W * LR_GRID_MAX_H * MAX_SPECIES,
  exCanvas: 0,
  exHalfCanvas: 0,
  exOne: 1,
]

static:
  for resource in BufferResource:
    doAssert RESOURCES[resource].kind in {rkStorage, rkUniform}, $resource
    doAssert CEILINGS[RESOURCES[resource].extent] > 0, $resource &
      " allocates from an extent with no buffer ceiling"

func liveBytes*(resource: BufferResource; live: array[Extent, int]): int =
  ## The bytes a buffer holds at the live count of its extent.
  live[RESOURCES[resource].extent] * RESOURCES[resource].words * 4

func allocationBytes*(resource: BufferResource): int =
  liveBytes(resource, CEILINGS)
