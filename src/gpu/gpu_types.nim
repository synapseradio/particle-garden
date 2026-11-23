# The GPU struct layouts, from which tools/wgsl_bundle.nim generates the
# struct modules in web/shaders/modules/ and genFieldIndices the Nim write
# indices.

import std/macros
import std/strutils

import ../core/memory_layout

type
  GpuType* = enum
    gtF32
    gtU32
    gtI32
    gtVec2F32
    gtVec3F32
    gtVec4F32
    gtVec2U32
    gtVec4U32
    gtArray

  GpuField* = object
    name*: string
    kind*: GpuType
    offset*: int
    size*: int
    count*: int       ## 1 for non-arrays
    elemKind*: GpuType  ## Element type for gtArray fields, defaulting to gtF32;
                        ## drives the WGSL `array<T, N>` toWgslStruct emits.

  GpuStruct* = object
    name*: string
    fields*: seq[GpuField]
    totalSize*: int
    notes*: string    ## WGSL comment lines (each pre-prefixed "// ") carrying
                       ## domain knowledge toWgslStruct cannot recover from the
                       ## field list; tools/wgsl_bundle.nim's structModuleHeader
                       ## emits them.

func gpuTypeSize*(t: GpuType): int =
  case t
  of gtF32, gtU32, gtI32: 4
  of gtVec2F32, gtVec2U32: 8
  of gtVec3F32: 12  # Note: aligns to 16 in structs!
  of gtVec4F32, gtVec4U32: 16
  of gtArray: 0

func gpuTypeAlignment*(t: GpuType): int =
  case t
  of gtF32, gtU32, gtI32: 4
  of gtVec2F32, gtVec2U32: 8
  of gtVec3F32, gtVec4F32, gtVec4U32: 16
  of gtArray: 16    # Arrays align to 16 bytes in WGSL

const
  ParticleLayout* = GpuStruct(
    name: "Particle",
    fields: @[
      GpuField(name: "pos",     kind: gtVec2F32, offset: 0,  size: 8,  count: 1),
      GpuField(name: "vel",     kind: gtVec2F32, offset: 8,  size: 8,  count: 1),
      GpuField(name: "species", kind: gtU32,     offset: 16, size: 4,  count: 1),
      GpuField(name: "density", kind: gtF32,     offset: 20, size: 4,  count: 1),
      GpuField(name: "sphDensity", kind: gtF32,  offset: 24, size: 4,  count: 1),
      GpuField(name: "crowdDensity", kind: gtF32, offset: 28, size: 4, count: 1),
    ],
    totalSize: 32,
    notes: "// CACHE BEHAVIOR:\n" &
      "// - Two particles fit in one 64-byte CPU cache line\n" &
      "// - Four particles fit in one 128-byte GPU cache line\n" &
      "// - 32-byte alignment avoids straddling cache line boundaries\n" &
      "//\n" &
      "// THREE DENSITIES, NONE INTERCHANGEABLE. Each answers a different question, and\n" &
      "// a field carrying two of them makes one consumer track the other's parameter.\n" &
      "//\n" &
      "//   density      - same-species neighbours, proximity-weighted. What a COLONY\n" &
      "//                  looks like; dot size, brightness and glow read it.\n" &
      "//   sphDensity   - kernel-weighted and species-blind, unsmoothed, in the units\n" &
      "//                  the Tait equation of state wants. Nothing outside\n" &
      "//                  forces-sph.wgsl reads it.\n" &
      "//   crowdDensity - every neighbour, proximity-weighted, species-blind, smoothed\n" &
      "//                  the same way `density` is. What the crowding cap reads: the\n" &
      "//                  spatial hash a mixed blob fills costs exactly what a\n" &
      "//                  single-species one costs, so the signal bounding that cost\n" &
      "//                  counts neighbours the way the hash does.\n"
  )

  GridParamsLayout* = GpuStruct(
    name: "GridParams",
    fields: @[
      GpuField(name: "gridW",        kind: gtU32, offset: 0,  size: 4, count: 1),
      GpuField(name: "gridH",        kind: gtU32, offset: 4,  size: 4, count: 1),
      GpuField(name: "worldWidth",   kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "worldHeight",  kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "particleCount", kind: gtU32, offset: 16, size: 4, count: 1),
      GpuField(name: "padding0",     kind: gtU32, offset: 20, size: 4, count: 1),
      GpuField(name: "padding1",     kind: gtU32, offset: 24, size: 4, count: 1),
      GpuField(name: "padding2",     kind: gtU32, offset: 28, size: 4, count: 1),
    ],
    totalSize: 32,
    notes: "// Used by: bin-count, bin-scatter, field-deposit, field-force\n" &
      "//\n" &
      "// The three padding fields carry the struct to a 16-byte uniform-buffer\n" &
      "// boundary; nothing reads them.\n"
  )

  ScanParamsLayout* = GpuStruct(
    name: "ScanParams",
    fields: @[
      GpuField(name: "numCells",  kind: gtU32, offset: 0,  size: 4, count: 1),
      GpuField(name: "numBlocks", kind: gtU32, offset: 4,  size: 4, count: 1),
      GpuField(name: "padding1",  kind: gtU32, offset: 8,  size: 4, count: 1),
      GpuField(name: "padding2",  kind: gtU32, offset: 12, size: 4, count: 1),
    ],
    totalSize: 16,
    notes: "// Used by: prefix-sum-local, prefix-sum-blocks, prefix-sum-final\n" &
      "//\n" &
      "// numCells is the total grid cell count (gridW * gridH).\n" &
      "// numBlocks is the workgroup count (ceil(numCells / BLOCK_SIZE)).\n"
  )

  IntegrationParamsLayout* = GpuStruct(
    name: "IntegrationParams",
    fields: @[
      GpuField(name: "worldWidth",        kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "worldHeight",       kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "friction",          kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "maxVelocity",       kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "particleCount",     kind: gtU32, offset: 16, size: 4, count: 1),
      GpuField(name: "frameFactor",       kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "forceGain",         kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "stepBound",         kind: gtF32, offset: 28, size: 4, count: 1),
      GpuField(name: "densityCarry",      kind: gtF32, offset: 32, size: 4, count: 1),
      GpuField(name: "pad0",              kind: gtF32, offset: 36, size: 4, count: 1),
      GpuField(name: "pad1",              kind: gtF32, offset: 40, size: 4, count: 1),
      GpuField(name: "pad2",              kind: gtF32, offset: 44, size: 4, count: 1),
    ],
    totalSize: 48,
    notes: "// Used by: integrate\n" &
      "//\n" &
      "// friction is the clock's retention rho = r^ff, forceGain its h, stepBound\n" &
      "// the long-step bound B, and densityCarry alpha = densitySmoothFactor^ff.\n"
  )

  SimParamsLayout* = GpuStruct(
    name: "SimParams",
    fields: @[
      # No writer reads a timestep; integrate carries the frame factor.
      GpuField(name: "pad0",            kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "worldWidth",      kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "worldHeight",     kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "interactionRadius", kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "forceMultiplier", kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "gridCellsX",      kind: gtU32, offset: 20, size: 4, count: 1),
      GpuField(name: "gridCellsY",      kind: gtU32, offset: 24, size: 4, count: 1),
      GpuField(name: "mouseX",          kind: gtF32, offset: 28, size: 4, count: 1),
      GpuField(name: "mouseY",          kind: gtF32, offset: 32, size: 4, count: 1),
      GpuField(name: "mouseLeftDown",   kind: gtF32, offset: 36, size: 4, count: 1),
      GpuField(name: "mouseRightDown",  kind: gtF32, offset: 40, size: 4, count: 1),
      GpuField(name: "particleCount",   kind: gtU32, offset: 44, size: 4, count: 1),
      GpuField(name: "blastX",          kind: gtF32, offset: 48, size: 4, count: 1),
      GpuField(name: "blastY",          kind: gtF32, offset: 52, size: 4, count: 1),
      GpuField(name: "blastStrength",   kind: gtF32, offset: 56, size: 4, count: 1),
      # forces-sph.wgsl is the sole reader.
      GpuField(name: "fluidStrength",   kind: gtF32, offset: 60, size: 4, count: 1),
      # MAX_SPECIES^2 floats packed as 36 vec4s
      GpuField(name: "attractionMatrix", kind: gtArray, offset: 64, size: 576, count: 36, elemKind: gtVec4F32),
      GpuField(name: "repulsionEnd",    kind: gtF32, offset: 640, size: 4, count: 1),
      GpuField(name: "attractionPeak",  kind: gtF32, offset: 644, size: 4, count: 1),
      GpuField(name: "forceModel",      kind: gtU32, offset: 648, size: 4, count: 1),
      GpuField(name: "expAlpha",        kind: gtF32, offset: 652, size: 4, count: 1),
      GpuField(name: "expBeta",         kind: gtF32, offset: 656, size: 4, count: 1),
      # The mouse influence radius in world units: the 300-unit base
      # (shader_config's mouseRangeSq) divided by the camera zoom each frame, so
      # the on-screen disc keeps a constant size.
      GpuField(name: "mouseRange",      kind: gtF32, offset: 660, size: 4, count: 1),
      # forces-sph.wgsl reads these; the species force shader ignores them.
      GpuField(name: "sphRestDensity",  kind: gtF32, offset: 664, size: 4, count: 1),
      GpuField(name: "sphStiffness",    kind: gtF32, offset: 668, size: 4, count: 1),
      GpuField(name: "sphGamma",        kind: gtF32, offset: 672, size: 4, count: 1),
      GpuField(name: "sphViscosity",    kind: gtF32, offset: 676, size: 4, count: 1),
      # forces.wgsl reads it; the fluid ignores it.
      GpuField(name: "crowdingStrength", kind: gtF32, offset: 680, size: 4, count: 1),
      # The SPH smoothing radius as a fraction of interactionRadius, capped at 1 by
      # its range so it cannot outrun the neighbour sweep, whose cells are sized to
      # the interaction radius (src/world/grid.nim).
      GpuField(name: "sphRadiusFraction", kind: gtF32, offset: 684, size: 4, count: 1),
      # Where the crowd density attraction starts fading, recomputed each frame
      # (sim_registry.crowdOnset). forces.wgsl divides by it per pair, and the
      # contact floor keeps it above zero.
      GpuField(name: "crowdOnset",      kind: gtF32, offset: 688, size: 4, count: 1),
      # The fluid's smoothing-gain clamp for this substep
      # (sim_registry.SubstepPlan.effSmoothGain), read once from the substep's
      # clock rather than per pair. forces-sph.wgsl multiplies the pair's smoothing
      # coefficient by it alone.
      GpuField(name: "sphSmoothGain",   kind: gtF32, offset: 692, size: 4, count: 1),
    ],
    totalSize: 696
  )

  # glowDensityFloor floors the glow's density factor for a world where colony
  # density is unavailable. forces.wgsl is world-intrinsic and writes that
  # density every frame, so webgpu_render.nim writes the floor at 0 and
  # glow.wgsl's max is inert.
  RenderParamsLayout* = GpuStruct(
    name: "RenderParams",
    fields: @[
      GpuField(name: "resolution",        kind: gtVec2F32, offset: 0,  size: 8, count: 1),
      GpuField(name: "worldSize",         kind: gtVec2F32, offset: 8,  size: 8, count: 1),
      GpuField(name: "baseSize",          kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "glowIntensity",     kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "velocityGlowScale", kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "maxVelocity",       kind: gtF32, offset: 28, size: 4, count: 1),
      GpuField(name: "trailLengthScale",  kind: gtF32, offset: 32, size: 4, count: 1),
      GpuField(name: "glowRadiusScale",   kind: gtF32, offset: 36, size: 4, count: 1),
      GpuField(name: "glowFalloff",       kind: gtF32, offset: 40, size: 4, count: 1),
      GpuField(name: "glowWarmth",        kind: gtF32, offset: 44, size: 4, count: 1),
      GpuField(name: "glowDensityFloor",  kind: gtF32, offset: 48, size: 4, count: 1),
      GpuField(name: "_pad1",             kind: gtF32, offset: 52, size: 4, count: 1),
      GpuField(name: "_pad2",             kind: gtF32, offset: 56, size: 4, count: 1),
      GpuField(name: "_pad0",             kind: gtF32, offset: 60, size: 4, count: 1),
    ],
    totalSize: 64
  )

  # The fade pass's one setting: how much of the previous frame survives. The
  # views it reprojects through arrive as Camera records on their own bindings,
  # so the pass reads the same struct the renderer transforms through.
  FadeParamsLayout* = GpuStruct(
    name: "FadeParams",
    fields: @[
      GpuField(name: "fadeAmount", kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "pad0",       kind: gtF32, offset: 4, size: 4, count: 1),
      GpuField(name: "pad1",       kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "pad2",       kind: gtF32, offset: 12, size: 4, count: 1),
    ],
    totalSize: 16
  )

  # Its own uniform because RenderParams has one pad left, and glow.wgsl needs
  # the camera without the rest of RenderParams. centerX/centerY are always
  # wrapped into [0, worldSize), which the shaders' nearest-image arithmetic
  # depends on.
  #
  # The extent travels with the view: every transform in camera_transform.wgsl
  # needs the span the torus wraps around, so one record carries both rather than
  # two structs holding one number. A pass wanting a second view (fade, from the
  # previous frame's camera) binds a second buffer of this layout.
  CameraLayout* = GpuStruct(
    name: "Camera",
    fields: @[
      GpuField(name: "centerX",     kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "centerY",     kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "zoom",        kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "worldWidth",  kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "worldHeight", kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "pad0",        kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "pad1",        kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "pad2",        kind: gtF32, offset: 28, size: 4, count: 1),
    ],
    totalSize: 32
  )

  # kind selects ring/frame per overlay_core.OverlayKind's ordinals; the centre
  # is in world coordinates, the radius in world units.
  OverlayParamsLayout* = GpuStruct(
    name: "OverlayParams",
    fields: @[
      GpuField(name: "kind",    kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "centerX", kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "centerY", kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "radius",  kind: gtF32, offset: 12, size: 4, count: 1),
    ],
    totalSize: 16
  )

  # The struct is FULL: a ninth field pushes it to 48 bytes and breaks the static
  # offset assertions below along with every uniform write in webgpu_compute.
  FieldParamsLayout* = GpuStruct(
    name: "FieldParams",
    fields: @[
      GpuField(name: "feed",            kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "kill",            kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "diffusionA",      kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "diffusionB",      kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "deltaT",          kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "depositAmount",   kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "fieldForceScale", kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "seedNonce",       kind: gtF32, offset: 28, size: 4, count: 1),
    ],
    totalSize: 32
  )

  # The grid size is data, not a compiled constant: buffers are allocated once at
  # the memory_layout ceiling and every pass bounds itself by gridW and gridH, so
  # resizing the mesh destroys and rebuilds nothing. The species stride is the
  # LIVE grid area, so the used region is compact.
  #
  # No attraction matrix: the kernel pass reads the one in SimParams.
  #
  # Three values arrive pre-divided so nothing in the chain divides: invReachSq
  # is 1/lambda^2, invCells is 1/(W*H), and forceScale is over the cell area
  # (long_range_core.lrForceScale) and carries no frame term.
  LrParamsLayout* = GpuStruct(
    name: "LrParams",
    fields: @[
      GpuField(name: "gridW",        kind: gtU32, offset: 0,  size: 4, count: 1),
      GpuField(name: "gridH",        kind: gtU32, offset: 4,  size: 4, count: 1),
      GpuField(name: "speciesCount", kind: gtU32, offset: 8,  size: 4, count: 1),
      GpuField(name: "forceScale",   kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "invReachSq",   kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "softening",    kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "worldWidth",   kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "worldHeight",  kind: gtF32, offset: 28, size: 4, count: 1),
      GpuField(name: "invCells",     kind: gtF32, offset: 32, size: 4, count: 1),
      GpuField(name: "padding0",     kind: gtU32, offset: 36, size: 4, count: 1),
      GpuField(name: "padding1",     kind: gtU32, offset: 40, size: 4, count: 1),
      GpuField(name: "padding2",     kind: gtU32, offset: 44, size: 4, count: 1),
    ],
    totalSize: 48,
    notes: "// Used by: lr-deposit, lr-fft-rows, lr-fft-cols, lr-kernel,\n" &
      "//          lr-force\n" &
      "//\n" &
      "// gridW/gridH are the LIVE mesh size, never the allocation ceiling:\n" &
      "// every pass returns early past them, and a species' slice starts at\n" &
      "// species * gridW * gridH.\n" &
      "//\n" &
      "// softening is a world-unit width, not a cell count, and one scalar\n" &
      "// rather than one per axis: the kernel reads |k|, so a per-axis width\n" &
      "// would make the force anisotropic in world units.\n" &
      "//\n" &
      "// The three padding fields carry the struct to a 16-byte uniform-buffer\n" &
      "// boundary; nothing reads them.\n"
  )

  # Per-species coupling to the field: what a species SECRETES into it (the
  # signed scale on its deposit) and its TROPISM (the signed scale on the
  # gradient force it feels).
  #
  # PACKING. Two parallel `array<vec4<f32>, 3>` rather than interleaved pairs,
  # because WGSL's uniform address space rounds an array's element stride up to
  # 16 bytes: `array<vec2<f32>, 12>` would occupy 192 bytes, not 96. Shaders index
  # a species as `secretion[i / 4u][i % 4u]`.
  SpeciesChemistryLayout* = GpuStruct(
    name: "SpeciesChemistry",
    fields: @[
      GpuField(name: "secretion", kind: gtArray, offset: 0,  size: 48, count: 3, elemKind: gtVec4F32),
      GpuField(name: "tropism",   kind: gtArray, offset: 48, size: 48, count: 3, elemKind: gtVec4F32),
    ],
    totalSize: 96
  )

  # One element of sbBodies. body-integrate is the only writer of the pose; the
  # shaping is written once by Nim at ignition, because a body keeps what it was
  # ignited with while the sliders move on. It rides the body rather than the
  # pass uniform, which would restyle every living body as a slider moved.
  #
  # Thirteen f32 and three pads make a 64-byte stride: one GPU cache line per
  # body.
  BodyLayout* = GpuStruct(
    name: "Body",
    fields: @[
      GpuField(name: "centerX",    kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "centerY",    kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "velX",       kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "velY",       kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "angle",      kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "angVel",     kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "radius",     kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "anisotropy", kind: gtF32, offset: 28, size: 4, count: 1),
      GpuField(name: "bandWidth",  kind: gtF32, offset: 32, size: 4, count: 1),
      GpuField(name: "proximity",  kind: gtF32, offset: 36, size: 4, count: 1),
      GpuField(name: "enclosure",  kind: gtF32, offset: 40, size: 4, count: 1),
      GpuField(name: "invMass",    kind: gtF32, offset: 44, size: 4, count: 1),
      GpuField(name: "invInertia", kind: gtF32, offset: 48, size: 4, count: 1),
      GpuField(name: "pad0",       kind: gtF32, offset: 52, size: 4, count: 1),
      GpuField(name: "pad1",       kind: gtF32, offset: 56, size: 4, count: 1),
      GpuField(name: "pad2",       kind: gtF32, offset: 60, size: 4, count: 1),
    ],
    totalSize: 64,
    notes: "// invMass and invInertia are derived from the body's area at\n" &
      "// ignition and stored INVERTED, so neither pass divides.\n"
  )

  # What both bodies passes need that is not a property of any one body.
  #
  # TWO CLOCKS. `dtSeconds` is the substep's length, what a body TRAVELS over;
  # `frames` is that length in reference frames (physics_core.frameFactor), what
  # the reaction, damping and impulse caps are measured in, read only by
  # body-integrate. Folding them into one number makes a frame's effect scale as
  # the square of its timestep.
  BodyParamsLayout* = GpuStruct(
    name: "BodyParams",
    fields: @[
      GpuField(name: "count",          kind: gtU32, offset: 0,  size: 4, count: 1),
      GpuField(name: "strength",       kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "worldW",         kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "worldH",         kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "dtSeconds",      kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "frames",         kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "forceScale",     kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "torqueScale",    kind: gtF32, offset: 28, size: 4, count: 1),
      GpuField(name: "linearDamping",  kind: gtF32, offset: 32, size: 4, count: 1),
      GpuField(name: "angularDamping", kind: gtF32, offset: 36, size: 4, count: 1),
      GpuField(name: "maxSpeedChange", kind: gtF32, offset: 40, size: 4, count: 1),
      GpuField(name: "maxSpinChange",  kind: gtF32, offset: 44, size: 4, count: 1),
      GpuField(name: "pad0",           kind: gtF32, offset: 48, size: 4, count: 1),
      GpuField(name: "pad1",           kind: gtF32, offset: 52, size: 4, count: 1),
      GpuField(name: "pad2",           kind: gtF32, offset: 56, size: 4, count: 1),
      GpuField(name: "pad3",           kind: gtF32, offset: 60, size: 4, count: 1),
    ],
    totalSize: 64
  )

  # `direction` selects the blur axis, (1,0) or (0,1); `texelSize` is one over the
  # half-resolution target, so `direction * texelSize` is the per-tap UV step.
  # The Gaussian weights are compile-time placeholders from bloom_core.nim, not
  # uniform data.
  BloomParamsLayout* = GpuStruct(
    name: "BloomParams",
    fields: @[
      GpuField(name: "direction", kind: gtVec2F32, offset: 0, size: 8, count: 1),
      GpuField(name: "texelSize", kind: gtVec2F32, offset: 8, size: 8, count: 1),
    ],
    totalSize: 16
  )

  TonemapParamsLayout* = GpuStruct(
    name: "TonemapParams",
    fields: @[
      GpuField(name: "exposure",       kind: gtF32, offset: 0,  size: 4, count: 1),
      GpuField(name: "bloomIntensity", kind: gtF32, offset: 4,  size: 4, count: 1),
      GpuField(name: "saturation",     kind: gtF32, offset: 8,  size: 4, count: 1),
      GpuField(name: "contrast",       kind: gtF32, offset: 12, size: 4, count: 1),
      GpuField(name: "temperature",    kind: gtF32, offset: 16, size: 4, count: 1),
      GpuField(name: "pad0",           kind: gtF32, offset: 20, size: 4, count: 1),
      GpuField(name: "pad1",           kind: gtF32, offset: 24, size: 4, count: 1),
      GpuField(name: "pad2",           kind: gtF32, offset: 28, size: 4, count: 1),
    ],
    totalSize: 32
  )

func fieldByName*(gpuStruct: GpuStruct, name: string): GpuField =
  ## Raises KeyError if the field is absent.
  for field in gpuStruct.fields:
    if field.name == name:
      return field
  raise newException(KeyError, "Field not found: " & name & " in struct " & gpuStruct.name)

func fieldOffset*(gpuStruct: GpuStruct, name: string): int =
  fieldByName(gpuStruct, name).offset

func fieldIndex*(gpuStruct: GpuStruct, name: string): int =
  ## Array index of a scalar field (offset div 4).
  let field = fieldByName(gpuStruct, name)
  if field.kind in {gtF32, gtU32, gtI32}:
    field.offset div 4
  else:
    raise newException(ValueError, "fieldIndex only valid for scalar types")

func roundUpTo(value, multiple: int): int {.inline.} =
  ((value + multiple - 1) div multiple) * multiple

func wgslTypeName(gpuType: GpuType): string =
  ## gtArray has no standalone spelling; toWgslType renders it from its element type.
  case gpuType
  of gtF32: "f32"
  of gtU32: "u32"
  of gtI32: "i32"
  of gtVec2F32: "vec2<f32>"
  of gtVec3F32: "vec3<f32>"
  of gtVec4F32: "vec4<f32>"
  of gtVec2U32: "vec2<u32>"
  of gtVec4U32: "vec4<u32>"
  of gtArray: ""

func fieldAlignment(field: GpuField): int =
  ## An array (and its vec4 elements) aligns to 16.
  if field.kind == gtArray: gpuTypeAlignment(gtArray)
  else: gpuTypeAlignment(field.kind)

func toWgslType*(field: GpuField): string =
  if field.kind == gtArray:
    "array<" & wgslTypeName(field.elemKind) & ", " & $field.count & ">"
  else:
    wgslTypeName(field.kind)

func wgslComputedOffsets*(layout: GpuStruct): seq[int] =
  ## The byte offset WGSL's layout algorithm assigns each member. Equality with
  ## the declared offsets proves the shader compiler and the Nim writer agree.
  var cursor = 0
  for field in layout.fields:
    cursor = roundUpTo(cursor, fieldAlignment(field))
    result.add cursor
    cursor += field.size

func wgslUniformSize*(layout: GpuStruct): int =
  roundUpTo(layout.totalSize, 16)

func toWgslStruct*(layout: GpuStruct): string =
  ## Raises (failing the build) on a misaligned offset, an offset WGSL would not
  ## itself choose, or an array whose size <> elemSize*count.
  let computedOffsets = wgslComputedOffsets(layout)
  for fieldIndex, field in layout.fields:
    doAssert field.offset mod fieldAlignment(field) == 0,
      layout.name & "." & field.name & " offset " & $field.offset &
      " is not aligned to " & $fieldAlignment(field)
    doAssert field.offset == computedOffsets[fieldIndex],
      layout.name & "." & field.name & " declared offset " & $field.offset &
      " != WGSL-computed offset " & $computedOffsets[fieldIndex] &
      " (layout would corrupt)"
    if field.kind == gtArray:
      doAssert field.size == gpuTypeSize(field.elemKind) * field.count,
        layout.name & "." & field.name & " array size " & $field.size &
        " != elemSize*count"
  result = "struct " & layout.name & " {\n"
  for field in layout.fields:
    result &= "  " & field.name & ": " & toWgslType(field) & ",\n"
  result &= "}\n"

func toUpperSnake*(name: string): string =
  ## camelCase or _leading-underscore name -> UPPER_SNAKE: "gridCellsX" ->
  ## "GRID_CELLS_X", "_pad2" -> "PAD2".
  var charIndex = 0
  while charIndex < name.len and name[charIndex] == '_':
    inc charIndex
  var prevWasLower = false
  while charIndex < name.len:
    let currentChar = name[charIndex]
    if currentChar in {'A'..'Z'}:
      if prevWasLower: result.add '_'
      result.add currentChar
      prevWasLower = false
    elif currentChar in {'a'..'z'}:
      result.add char(ord(currentChar) - 32)
      prevWasLower = true
    else:
      result.add currentChar
      prevWasLower = false
    inc charIndex

proc newExportedIntConst(constName: string, constValue: int): NimNode =
  nnkConstDef.newTree(
    nnkPostfix.newTree(ident"*", ident(constName)),
    newEmptyNode(),
    newLit(constValue),
  )

macro genFieldIndices*(layout: static GpuStruct, prefix: static string): untyped =
  ## Emit an exported const per field of `layout`, named `<prefix>_<FIELD>` and
  ## valued at the field's f32-array index (byte offset div 4). An array field
  ## emits `<prefix>_<FIELD>_START` and `_END`; a vec2 field emits `_X` and `_Y`;
  ## `<prefix>_PARAMS_F32_COUNT` gives the total f32 count. A field whose
  ## upper-snake name already begins with the prefix keeps a single prefix
  ## ("fadeAmount" under "FADE" -> FADE_AMOUNT).
  result = nnkConstSection.newTree()
  for field in layout.fields:
    let upperName = toUpperSnake(field.name)
    let constBase =
      if upperName.startsWith(prefix & "_"): upperName
      else: prefix & "_" & upperName
    case field.kind
    of gtArray:
      result.add newExportedIntConst(constBase & "_START", field.offset div 4)
      result.add newExportedIntConst(constBase & "_END", (field.offset + field.size) div 4 - 1)
    of gtVec2F32, gtVec2U32:
      result.add newExportedIntConst(constBase & "_X", field.offset div 4)
      result.add newExportedIntConst(constBase & "_Y", field.offset div 4 + 1)
    else:
      result.add newExportedIntConst(constBase, field.offset div 4)
  result.add newExportedIntConst(prefix & "_PARAMS_F32_COUNT", layout.totalSize div 4)

static:
  assert ParticleLayout.totalSize == 32, "Particle must be 32 bytes"
  assert ParticleLayout.fieldOffset("pos") == 0
  assert ParticleLayout.fieldOffset("vel") == 8
  assert ParticleLayout.fieldOffset("species") == 16
  assert ParticleLayout.fieldOffset("density") == memory_layout.PARTICLE_DENSITY_OFFSET
  assert ParticleLayout.fieldOffset("sphDensity") ==
    memory_layout.PARTICLE_SPH_DENSITY_OFFSET
  assert ParticleLayout.fieldOffset("crowdDensity") ==
    memory_layout.PARTICLE_CROWD_DENSITY_OFFSET

  assert GridParamsLayout.totalSize == 32, "GridParams must be 32 bytes"

  assert ScanParamsLayout.totalSize == 16, "ScanParams must be 16 bytes"

  assert SimParamsLayout.fieldOffset("pad0") == 0
  assert SimParamsLayout.fieldOffset("attractionMatrix") == 64
  # Stated against MAX_SPECIES, so raising the ceiling without resizing the run
  # fails here rather than in a shader read that WGSL clamps into range.
  assert SimParamsLayout.fieldByName("attractionMatrix").count * 4 ==
    MAX_SPECIES * MAX_SPECIES, "attractionMatrix must hold MAX_SPECIES^2 floats"
  assert SimParamsLayout.fieldOffset("repulsionEnd") ==
    64 + MAX_SPECIES * MAX_SPECIES * 4

  block:
    let computedOffsets = SimParamsLayout.wgslComputedOffsets
    for fieldIndex in 0 ..< SimParamsLayout.fields.len:
      assert computedOffsets[fieldIndex] == SimParamsLayout.fields[fieldIndex].offset,
        "SimParams." & SimParamsLayout.fields[fieldIndex].name & " offset drift"
    assert SimParamsLayout.totalSize == 696, "SimParams writes 696 bytes"
    assert SimParamsLayout.wgslUniformSize == 704, "SimParams allocates 704 bytes"

genFieldIndices(ParticleLayout, "PARTICLE")
genFieldIndices(SimParamsLayout, "SIM")

const
  GRID_W* = 0
  GRID_H* = 1
  GRID_WORLD_WIDTH* = 2
  GRID_WORLD_HEIGHT* = 3
  GRID_PARTICLE_COUNT* = 4
  GRID_PAD0* = 5
  GRID_PAD1* = 6
  GRID_PAD2* = 7
  GRID_PARAMS_U32_COUNT* = 8

const
  SCAN_NUM_CELLS* = 0
  SCAN_NUM_BLOCKS* = 1
  SCAN_PAD1* = 2
  SCAN_PAD2* = 3
  SCAN_PARAMS_U32_COUNT* = 4

genFieldIndices(IntegrationParamsLayout, "INTEG")

genFieldIndices(RenderParamsLayout, "RENDER")
genFieldIndices(FadeParamsLayout, "FADE")
genFieldIndices(CameraLayout, "CAMERA")
genFieldIndices(OverlayParamsLayout, "OVERLAY")

static:
  # One sweep over every layout that shares the offset check; per-struct size
  # assertions stay beside the struct they size.
  for layout in [RenderParamsLayout, FadeParamsLayout, CameraLayout,
      OverlayParamsLayout, FieldParamsLayout, SpeciesChemistryLayout, BodyLayout, BodyParamsLayout, LrParamsLayout]:
    let computedOffsets = layout.wgslComputedOffsets
    for fieldIndex in 0 ..< layout.fields.len:
      assert computedOffsets[fieldIndex] == layout.fields[fieldIndex].offset,
        layout.name & "." & layout.fields[fieldIndex].name & " offset drift"
  assert RenderParamsLayout.wgslUniformSize == 64, "RenderParams allocates 64 bytes"
  assert FadeParamsLayout.totalSize == 16, "FadeParams must be 16 bytes"
  assert FadeParamsLayout.wgslUniformSize == 16, "FadeParams allocates 16 bytes"
  assert CameraLayout.totalSize == 32, "Camera must be 32 bytes"
  assert CameraLayout.wgslUniformSize == 32, "Camera allocates 32 bytes"
  assert OverlayParamsLayout.totalSize == 16, "OverlayParams must be 16 bytes"
  assert OverlayParamsLayout.wgslUniformSize == 16,
    "OverlayParams allocates 16 bytes"

genFieldIndices(FieldParamsLayout, "FIELD")

static:
  assert FieldParamsLayout.totalSize == 32, "FieldParams must be 32 bytes"
  assert FieldParamsLayout.wgslUniformSize == 32, "FieldParams allocates 32 bytes"

genFieldIndices(LrParamsLayout, "LR")

static:
  assert LrParamsLayout.totalSize == 48, "LrParams must be 48 bytes"
  assert LrParamsLayout.wgslUniformSize == 48, "LrParams allocates 48 bytes"

# Both arrays are contiguous f32 runs, so species i writes at
# CHEM_SECRETION_START + i and CHEM_TROPISM_START + i, as the shader's
# `[i / 4u][i % 4u]` does on the vec4 side.
genFieldIndices(SpeciesChemistryLayout, "CHEM")

const CHEMISTRY_SPECIES_SLOTS* = 12
  ## Species slots each chemistry channel holds: three vec4s of four.

static:
  assert SpeciesChemistryLayout.totalSize == 96, "SpeciesChemistry must be 96 bytes"
  assert SpeciesChemistryLayout.wgslUniformSize == 96, "SpeciesChemistry allocates 96 bytes"
  # Raising MAX_SPECIES past the slot count means widening the arrays, not
  # silently dropping the species that do not fit.
  assert SpeciesChemistryLayout.fieldByName("secretion").count * 4 ==
    CHEMISTRY_SPECIES_SLOTS
  assert SpeciesChemistryLayout.fieldByName("tropism").count * 4 ==
    CHEMISTRY_SPECIES_SLOTS
  assert MAX_SPECIES <= CHEMISTRY_SPECIES_SLOTS,
    "SpeciesChemistry's species slots cannot hold MAX_SPECIES"

# The count is a u32 read through the aliased uniform buffer, as
# INTEG_PARTICLE_COUNT is.
genFieldIndices(BodyParamsLayout, "BODY")

# The body record's write indices, for the one slot Nim writes at ignition.
genFieldIndices(BodyLayout, "BODY_SLOT")

static:
  assert BodyLayout.totalSize == 64, "Body must be 64 bytes"
  assert BodyParamsLayout.totalSize == 64, "BodyParams must be 64 bytes"
  assert BodyParamsLayout.wgslUniformSize == 64, "BodyParams allocates 64 bytes"

genFieldIndices(BloomParamsLayout, "BLOOM")
genFieldIndices(TonemapParamsLayout, "TONEMAP")

static:
  for layout in [BloomParamsLayout, TonemapParamsLayout]:
    let computedOffsets = layout.wgslComputedOffsets
    for fieldIndex in 0 ..< layout.fields.len:
      assert computedOffsets[fieldIndex] == layout.fields[fieldIndex].offset,
        layout.name & "." & layout.fields[fieldIndex].name & " offset drift"
  assert BloomParamsLayout.wgslUniformSize == 16, "BloomParams allocates 16 bytes"
  assert TonemapParamsLayout.totalSize == 32, "TonemapParams must be 32 bytes"
  assert TonemapParamsLayout.wgslUniformSize == 32, "TonemapParams allocates 32 bytes"
