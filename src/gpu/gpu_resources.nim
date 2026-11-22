# Every GPU resource a pass binds, one row each: what kind it is, how many it
# holds, who may bind it, and when the frame clears it. Pure; compiles on both
# backends.

import gpu_types
from ../core/memory_layout import MAX_SPECIES

type
  Extent* = enum
    ## What one resource scales with. Allocation is ceiling(extent) * words * 4
    ## bytes; a clear covers the live count of the same extent.
    exParticles
    exGridCells
    exScanBlocks
    exFieldCells
    exBodies
    exLrCells       ## mesh cells times species
    exCanvas
    exHalfCanvas
    exOne

  Reset* = enum
    ## When the frame clears a resource. The frame owns every clear, so a
    ## pass only accumulates into a resource that resets.
    rsNever
    rsEverySubstep
    rsOncePerFrame

  Owner* = enum
    ## Who may bind a resource: owWorld shares it with every pass; each other
    ## member names the one coupling whose passes alone may bind it.
    owWorld
    owSpecies
    owFluid
    owScent
    owDeposit
    owLongRange
    owBodies

  ResourceKind* = enum
    rkStorage
    rkUniform
    rkTexture
    rkSampler

  ResourceDecl* = object
    kind*: ResourceKind
    extent*: Extent
    words*: int        ## 4-byte words per unit of extent; 0 for textures and samplers
    layout*: string    ## a uniform's GpuStruct name; "" where none exists
    reset*: Reset
    private*: Owner

  Resource* = enum
    sbGridCounts
    sbGridOffsets
    sbFillPointers
    sbVelocityDelta
    sbVelocityCoarse
    sbDensityDelta
    sbSphDensityDelta
    sbCrowdDensityDelta
    sbFieldDeposit
    sbFieldAlive
    sbBodies
    sbBodyEnvelope
    sbBodyAccum
    sbLrDensity
    sbLrSpectrumA
    sbLrSpectrumB
    sbLrPotential
    sbParticlesA
    sbParticlesSorted
    sbSortedIndices
    sbBlockSums
    sbBlockOffsets
    ubGridParams
    ubScanParams
    ubSimParams
    ubIntegrationParams
    ubFieldParams
    ubSpeciesChemistry
    ubBodyParams
    ubLrParams
    ubRenderParams
    ubSpeciesColors
    ubCamera
    ubPrevCamera
    ubFadeParams
    ubBloomParamsH
    ubBloomParamsV
    ubTonemapParams
    ubOverlayParams
    txFieldFront
    txFieldTrail
    txTrailA
    txTrailB
    txBloomA
    txBloomB
    smLinear

  SimBuffer* = range[sbGridCounts .. sbLrPotential]
    ## The buffers a frame node may clear or copy.

func storage(extent: Extent; words: int; reset = rsNever;
    private = owWorld): ResourceDecl =
  ResourceDecl(kind: rkStorage, extent: extent, words: words, reset: reset,
    private: private)

func uniform(layout: GpuStruct; name: string; private = owWorld): ResourceDecl =
  ResourceDecl(kind: rkUniform, extent: exOne,
    words: wgslUniformSize(layout) div 4, layout: name, private: private)

func texture(extent: Extent): ResourceDecl =
  ResourceDecl(kind: rkTexture, extent: extent)

const RESOURCES*: array[Resource, ResourceDecl] = [
  sbGridCounts: storage(exGridCells, 1, rsEverySubstep),
  sbGridOffsets: storage(exGridCells, 1),
  sbFillPointers: storage(exGridCells, 1),
  sbVelocityDelta: storage(exParticles, 2, rsEverySubstep),
  # Each coarse word counts 2^VELOCITY_COARSE_SHIFT quanta of the fine word.
  sbVelocityCoarse: storage(exParticles, 2, rsEverySubstep),
  sbDensityDelta: storage(exParticles, 1, rsEverySubstep),
  # Apart from sbDensityDelta, which the renderer reads: shared, the glow would
  # track the fluid strength.
  sbSphDensityDelta: storage(exParticles, 1, rsEverySubstep),
  # The species-blind crowd count, two stiffness words and two species velocity
  # words. Apart from sbDensityDelta, or dot size would track species mixing.
  sbCrowdDensityDelta: storage(exParticles, 5, rsEverySubstep),
  # field-resolve zeroes each cell as it consumes it, so the frame never clears it.
  sbFieldDeposit: storage(exFieldCells, 1),
  sbFieldAlive: storage(exOne, 1, rsOncePerFrame),
  # Never cleared: a cleared body sits at the origin with no mass.
  sbBodies: storage(exBodies, BodyLayout.totalSize div 4, private = owBodies),
  # Apart from the record because Nim writes it every frame while body-integrate
  # writes the record; a strided CPU write into the record would race it.
  sbBodyEnvelope: storage(exBodies, 1, private = owBodies),
  sbBodyAccum: storage(exBodies, 3, rsEverySubstep, owBodies),
  sbLrDensity: storage(exLrCells, 1, rsOncePerFrame, owLongRange),
  sbLrSpectrumA: storage(exLrCells, 2, private = owLongRange),
  sbLrSpectrumB: storage(exLrCells, 2, private = owLongRange),
  sbLrPotential: storage(exLrCells, 1, private = owLongRange),
  sbParticlesA: storage(exParticles, ParticleLayout.totalSize div 4),
  sbParticlesSorted: storage(exParticles, ParticleLayout.totalSize div 4),
  sbSortedIndices: storage(exParticles, 1),
  sbBlockSums: storage(exScanBlocks, 1),
  sbBlockOffsets: storage(exScanBlocks, 1),
  ubGridParams: uniform(GridParamsLayout, "GridParamsLayout"),
  ubScanParams: uniform(ScanParamsLayout, "ScanParamsLayout"),
  ubSimParams: uniform(SimParamsLayout, "SimParamsLayout"),
  ubIntegrationParams: uniform(IntegrationParamsLayout,
    "IntegrationParamsLayout"),
  ubFieldParams: uniform(FieldParamsLayout, "FieldParamsLayout"),
  ubSpeciesChemistry: uniform(SpeciesChemistryLayout,
    "SpeciesChemistryLayout"),
  ubBodyParams: uniform(BodyParamsLayout, "BodyParamsLayout", owBodies),
  ubLrParams: uniform(LrParamsLayout, "LrParamsLayout", owLongRange),
  ubRenderParams: uniform(RenderParamsLayout, "RenderParamsLayout"),
  ubSpeciesColors: ResourceDecl(kind: rkUniform, extent: exOne,
    words: MAX_SPECIES * 4),
  ubCamera: uniform(CameraLayout, "CameraLayout"),
  ubPrevCamera: uniform(CameraLayout, "CameraLayout"),
  ubFadeParams: uniform(FadeParamsLayout, "FadeParamsLayout"),
  ubBloomParamsH: uniform(BloomParamsLayout, "BloomParamsLayout"),
  ubBloomParamsV: uniform(BloomParamsLayout, "BloomParamsLayout"),
  ubTonemapParams: uniform(TonemapParamsLayout, "TonemapParamsLayout"),
  ubOverlayParams: uniform(OverlayParamsLayout, "OverlayParamsLayout"),
  txFieldFront: texture(exFieldCells),
  txFieldTrail: texture(exFieldCells),
  txTrailA: texture(exCanvas),
  txTrailB: texture(exCanvas),
  txBloomA: texture(exHalfCanvas),
  txBloomB: texture(exHalfCanvas),
  smLinear: ResourceDecl(kind: rkSampler, extent: exOne),
]
