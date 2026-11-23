# The byte offsets of the particle struct and staging buffers, and the
# allocation ceilings the GPU buffers are sized from.
#
# AoS PARTICLE STRUCT (32 bytes, cache-aligned):
# ┌─────────┬──────────┬───────┬─────────────────────────────────────────────┐
# │ Offset  │ Field    │ Size  │ Description                                 │
# ├─────────┼──────────┼───────┼─────────────────────────────────────────────┤
# │ 0       │ pos.x    │ 4     │ X position (f32)                            │
# │ 4       │ pos.y    │ 4     │ Y position (f32)                            │
# │ 8       │ vel.x    │ 4     │ X velocity (f32)                            │
# │ 12      │ vel.y    │ 4     │ Y velocity (f32)                            │
# │ 16      │ species  │ 4     │ Species ID (u32)                            │
# │ 20      │ density  │ 4     │ Colony density, same-species (f32)          │
# │ 24      │sphDensity│ 4     │ SPH kernel density, fluid-private (f32)      │
# │ 28      │crowdDens.│ 4     │ Crowd density, species-blind (f32)          │
# └─────────┴──────────┴───────┴─────────────────────────────────────────────┘
#
# 32 bytes: two particles fit in a 64-byte CPU cache line, four in a 128-byte
# GPU one, and every field is 4-byte aligned. The layout matches the WGSL struct
# exactly, so CPU and GPU buffers copy directly.

const
  MAX_PARTICLES* = 128000
  MAX_SPECIES* = 12
    ## A multiple of 4, so every vec4-packed GPU layout indexed by species (the
    ## attraction matrix, both chemistry channels) fills whole slots.
  MAX_GRID* = 256
  MAX_BODIES* = 32
    ## Parametric bodies the world holds at once. The particle-side pass
    ## evaluates every slot for every particle, so this is a per-particle cost.
    ## Raising it past the bodyIntegrate workgroup size turns the compile red in
    ## shader_config.nim: that pass dispatches one workgroup.
  LR_GRID_MAX_W* = 512
    ## The long-range mesh's allocation ceiling, width, unrelated to MAX_GRID.
    ## Every long-range buffer is allocated once at LR_GRID_MAX_W x
    ## LR_GRID_MAX_H x MAX_SPECIES and the shaders index by a live size the
    ## uniform carries, so a resize recreates no buffer and no bind group; about
    ## 38 MB at this ceiling. A power of two because a radix-2 transform cannot
    ## run on any other line. Raising it costs memory quadratically and workgroup
    ## storage linearly: LR_FFT_MAX_LINE in src/core/long_range_core.nim holds
    ## 2 * N * 8 bytes inside WebGPU's default 16384-byte workgroup storage, a
    ## bound that admits N = 1024; 512 is the allocated ceiling, not that bound.
  LR_GRID_MAX_H* = 256
    ## Height. 512 x 256 over a 3840 x 2160 world gives cells 7.5 by 8.4375 world
    ## units, not square (512 x 288 is not a power of two), so the kernel takes
    ## its wavenumbers from the world's extent (lrWavenumber in
    ## src/core/long_range_core.nim).


const
  PARTICLE_STRIDE* = 32

  PARTICLE_POS_X_OFFSET* = 0
  PARTICLE_POS_Y_OFFSET* = 4
  PARTICLE_VEL_X_OFFSET* = 8
  PARTICLE_VEL_Y_OFFSET* = 12
  PARTICLE_SPECIES_OFFSET* = 16
  PARTICLE_DENSITY_OFFSET* = 20
    ## Colony density: same-species neighbours, proximity-weighted; read by dot
    ## size, brightness and glow radius.
  PARTICLE_SPH_DENSITY_OFFSET* = 24
    ## The fluid's species-blind density, private to its equation of state; a
    ## separate field because one carrying both would make the glow track the fluid.
  PARTICLE_CROWD_DENSITY_OFFSET* = 28
    ## Every neighbour, proximity-weighted, no species gate. The crowding cap
    ## reads it because the spatial hash a mixed blob fills costs what a
    ## single-species one costs, so the signal bounding that cost must count
    ## neighbours the way the hash does.

  CROWD_DENSITY_DELTA_WORDS* = 5
    ## i32 words per particle in the crowd delta buffer: crowd, stiffnessFine,
    ## stiffnessCoarse, speciesVx, speciesVy.

const
  WASM_MEMORY_PAGES* = 2048
  WASM_MEMORY_PAGES_MAX* = 8192
  WASM_DATA_OFFSET* = 1024 * 1024

const
  PARTICLES_BUFFER_SIZE = MAX_PARTICLES * PARTICLE_STRIDE

func align4*(value: int): int {.inline.} =
  ## Exported so the alignment contract every buffer offset depends on is tested directly.
  (value + 3) and (not 3)

type
  MemoryOffsets* = object
    particlesA*: int
    matrix*: int    ## Float32Array: MAX_SPECIES x MAX_SPECIES attraction matrix

    totalSize*: int

func computeMemoryOffsets(): MemoryOffsets =
  var offset = WASM_DATA_OFFSET

  let particlesA = offset
  offset += PARTICLES_BUFFER_SIZE

  let matrix = offset
  offset += MAX_SPECIES * MAX_SPECIES * 4

  let totalSize = offset

  result = MemoryOffsets(
    particlesA: particlesA,
    matrix: matrix,
    totalSize: totalSize
  )

const OFFSETS* = computeMemoryOffsets()

static:
  assert OFFSETS.particlesA mod 4 == 0, "particlesA must be 4-byte aligned"
  assert OFFSETS.matrix mod 4 == 0, "matrix must be 4-byte aligned"
  assert OFFSETS.matrix >= OFFSETS.particlesA + PARTICLES_BUFFER_SIZE

  assert PARTICLE_STRIDE == 32, "Particle stride must be 32 bytes for cache alignment"

  # The long-range allocation ceiling: a radix-2 transform has no meaning on a line that is not a power of two.
  assert LR_GRID_MAX_W > 0 and (LR_GRID_MAX_W and (LR_GRID_MAX_W - 1)) == 0,
    "the long-range grid's width ceiling must be a power of two"
  assert LR_GRID_MAX_H > 0 and (LR_GRID_MAX_H and (LR_GRID_MAX_H - 1)) == 0,
    "the long-range grid's height ceiling must be a power of two"

  assert OFFSETS.totalSize <= WASM_MEMORY_PAGES * 65536, "Total size exceeds allocated memory"
