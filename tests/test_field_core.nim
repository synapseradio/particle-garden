# field_core: the Laplacian stencil and Gray-Scott step that rd-step.wgsl mirrors, plus ignition and stability bounds.

import std/unittest
import std/math
import std/random
import std/[os, strutils]
import ../src/core/field_core
import ../src/world/config_ranges
from ../src/core/physics_core import wrapPosition, FRAME_DT_REFERENCE, frameFactor,
  encodeVelocityDelta, decodeVelocityDelta

const FIELD_CORE_TESTS_LOADED* = true

const EPSILON = 1e-9

const PATTERN_SCALE_STEPS = RD_PATTERN_SCALE_STEPS

func configWorldExtent(source, name: string): float =
  ## config.nim carries FFI pragmas, so a native test cannot import it; the
  ## dimension is parsed from its source.
  result = -1.0
  for line in source.splitLines():
    if line.startsWith("let " & name & "*"):
      return parseFloat(line.rsplit('=', 1)[1].strip())

const CONFIG_WORLD_W = configWorldExtent(staticRead("../src/world/config.nim"),
  "WORLD_W")

# evolve() mirrors one reaction-diffusion frame in the order webgpu_compute
# encodes it: fieldResolve folds every particle's deposit into the inhibitor
# channel once, then FIELD_STEPS_PER_REFERENCE_FRAME Gray-Scott substeps run. A
# claim that a seed ignites must be measured in this order, since a per-substep
# deposit would force the field ~7x harder than the real frame. The grid is held
# at HARNESS_GRID (64x64) and the frame count low, because `just test` compiles
# debug and this is the only compute-heavy test in the suite.

const
  HARNESS_GRID = 64
    ## Small enough to keep the native suite fast, large enough that a blob of
    ## HARNESS_BLOB_RADIUS has room to grow structure rather than wrapping into
    ## itself.
  HARNESS_FRAMES = 60
  HARNESS_BLOB_COUNT = 6
    ## RD_SEED_BLOB_COUNT is calibrated for the shipped field, far larger than
    ## this grid; 6 keeps the same rough coverage fraction instead of flooding
    ## it.
  HARNESS_BLOB_RADIUS = 6.0
  HARNESS_DEPOSIT_COVERAGE = 16
    ## One cell in HARNESS_DEPOSIT_COVERAGE receives a particle deposit. The
    ## fraction (6.25%) is far denser than the shipped FIELD_W x FIELD_H field,
    ## where the 32000-particle default puts that population on ~1.4% of cells
    ## and the 128000 maximum on ~5.4%; as an areal rate this models the densest
    ## legitimate population, ~4.6x the default's.
  ALIVE_THRESHOLD = FIELD_ALIVE_THRESHOLD
    ## Inhibitor concentration above which a cell reads as pattern rather than
    ## background; Gray-Scott's background sits at ~0 inhibitor. field_core's
    ## single aliveness authority, shared with the stepped probes and the
    ## shader's alive-cell census.
  IGNITION_FRAME_BUDGET = 30
    ## Frames a colony may take to lift the field off the trivial fixed point
    ## before the cold start reads as a bug. At the shipped radius and deposit
    ## ignition comes on frame 12 (frame 4 at radius 8); the budget sits at 2.5x
    ## so retuning a diffusion or climate constant has to slow ignition
    ## substantially before this flakes. It also caps the sweeps below: a run
    ## that has not ignited by here counts as not igniting.

type
  DepositProfile = enum
    ## The two seed families the reaction-diffusion literature sweeps when
    ## locating a critical nucleus, since no closed-form 2D critical radius
    ## exists (docs/research/ignition-threshold.md).
    dpTopHat, dpGaussian
  HarnessField = array[HARNESS_GRID, array[HARNESS_GRID, float]]
  FieldStats = object
    ## std/mean is the structure metric: a flat field (dead or flooded) has a
    ## low ratio, real spots a high one.
    mean: float
    std: float
    maxB: float
    aliveFraction: float

func grayScottDiscriminant(feed, kill: float): float =
  ## Discriminant of (F+k)*V^2 - F*V + F*(F+k) = 0, non-negative exactly where a
  ## nontrivial homogeneous fixed point exists.
  feed * (feed - 4.0 * (feed + kill) * (feed + kill))

const
  HARNESS_PREV = block:
    ## Wrapped neighbour indices are resolved at compile time because the
    ## stencil needs eight wrapped lookups per cell per channel and a runtime
    ## `mod` there dominates the sweep's cost.
    var table: array[HARNESS_GRID, int]
    for i in 0 ..< HARNESS_GRID:
      table[i] = (i + HARNESS_GRID - 1) mod HARNESS_GRID
    table
  HARNESS_NEXT = block:
    var table: array[HARNESS_GRID, int]
    for i in 0 ..< HARNESS_GRID:
      table[i] = (i + 1) mod HARNESS_GRID
    table

func harnessStencil(field: HarnessField, x, y: int): float =
  let
    north = HARNESS_PREV[y]
    south = HARNESS_NEXT[y]
    east = HARNESS_NEXT[x]
    west = HARNESS_PREV[x]
  laplacian9(
    center = field[y][x],
    north = field[north][x], south = field[south][x],
    east = field[y][east], west = field[y][west],
    ne = field[north][east], nw = field[north][west],
    se = field[south][east], sw = field[south][west])

func depositMask(): HarnessField =
  ## Deterministic (index-derived, not random), so a failing threshold means the
  ## physics moved, never the mask.
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      result[y][x] =
        if (y * HARNESS_GRID + x) mod HARNESS_DEPOSIT_COVERAGE == 0: 1.0
        else: 0.0

func maskTotal(mask: HarnessField): float =
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      result += mask[y][x]

const SCATTERED_MASK_TOTAL = (HARNESS_GRID * HARNESS_GRID) div
  HARNESS_DEPOSIT_COVERAGE
  ## One cell in HARNESS_DEPOSIT_COVERAGE holds 1.0; the clustered masks
  ## normalize to this total so the comparison isolates coherence from
  ## magnitude.

func clusteredDepositMask(radius: float, profile: DepositProfile):
    HarnessField =
  ## depositMask()'s total deposit gathered into discs of `radius`. The total
  ## weight is normalized to match exactly, so a difference in outcome is
  ## spatial coherence and nothing else; without it a wider kernel would simply
  ## deposit more and "clustering ignites" would be an artifact. Disc centers
  ## sit on a square lattice, so a failing threshold means the physics moved.
  ## Only each disc's bounding box is visited, wrapping into the grid; both
  ## profiles are zero beyond the radius, so this writes the same cells a
  ## full-grid scan would.
  let target = SCATTERED_MASK_TOTAL.float
  let perDisc = max(1.0, PI * radius * radius)
  let discCount = max(1, int(round(target / perDisc)))
  let side = max(1, int(ceil(sqrt(discCount.float))))
  let spacing = HARNESS_GRID.float / side.float
  let extent = int(ceil(radius))
  var placed = 0
  for gridY in 0 ..< side:
    for gridX in 0 ..< side:
      if placed >= discCount: break
      let centerX = int((gridX.float + 0.5) * spacing)
      let centerY = int((gridY.float + 0.5) * spacing)
      for dy in -extent .. extent:
        for dx in -extent .. extent:
          let distance = sqrt((dx * dx + dy * dy).float)
          let weight =
            case profile
            of dpTopHat: (if distance <= radius: 1.0 else: 0.0)
            of dpGaussian: depositSplatWeight(distance, radius)
          if weight == 0.0: continue
          let y = (centerY + dy + HARNESS_GRID) mod HARNESS_GRID
          let x = (centerX + dx + HARNESS_GRID) mod HARNESS_GRID
          result[y][x] = result[y][x] + weight
      inc placed
  let actual = maskTotal(result)
  if actual > 0.0:
    let scale = target / actual
    for y in 0 ..< HARNESS_GRID:
      for x in 0 ..< HARNESS_GRID:
        result[y][x] = result[y][x] * scale

func flatSeed(): tuple[a, b: HarnessField] =
  ## createFieldResources clears the field textures to activator 1, inhibitor 0:
  ## Gray-Scott's trivial fixed point.
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      result.a[y][x] = 1.0
      result.b[y][x] = 0.0

func blobSeed(nonce: uint32): tuple[a, b: HarnessField] =
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      let cell = rdSeedCell(x, y, nonce, HARNESS_GRID, HARNESS_GRID,
        HARNESS_BLOB_COUNT, HARNESS_BLOB_RADIUS)
      result.a[y][x] = cell.activator
      result.b[y][x] = cell.inhibitor

func substep(sourceA, sourceB: HarnessField, targetA, targetB: var HarnessField,
    feed, kill, patternScale: float) =
  let rates = rdDiffusionRates(patternScale)
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      let (a, b) = grayScottStep(
        activator = sourceA[y][x], inhibitor = sourceB[y][x],
        laplacianA = harnessStencil(sourceA, x, y),
        laplacianB = harnessStencil(sourceB, x, y),
        diffusionA = rates.activator, diffusionB = rates.inhibitor,
        feed = feed, kill = kill, deltaT = RD_DELTA_T)
      targetA[y][x] = a
      targetB[y][x] = b

func advanceFrame(fieldA, fieldB, scratchA, scratchB: var HarnessField,
    mask: HarnessField, deposit, feed, kill: float,
    substeps = FIELD_STEPS_PER_REFERENCE_FRAME, depositScale = RD_DEPOSIT_FRAME_SCALE,
    patternScale = 1.0) =
  ## One shipped frame in the order webgpu_compute encodes it: fieldResolve
  ## folds every particle's deposit into the inhibitor channel once, scaled by
  ## RD_DEPOSIT_FRAME_SCALE as field-resolve.wgsl does, then
  ## FIELD_STEPS_PER_REFERENCE_FRAME Gray-Scott substeps run. The two trailing
  ## parameters exist for the fold-invariance test. A non-default substep count
  ## must stay odd or the copy-back returns the wrong buffer: the substeps
  ## ping-pong between the field pair and a caller-owned scratch pair as the GPU
  ## ping-pongs its two textures, and with an odd count the live state lands in
  ## scratch, so the frame closes with one copy back.
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      fieldB[y][x] = fieldB[y][x] + depositScale * mask[y][x] * deposit
  for index in 0 ..< substeps:
    if index mod 2 == 0:
      substep(fieldA, fieldB, scratchA, scratchB, feed, kill, patternScale)
    else:
      substep(scratchA, scratchB, fieldA, fieldB, feed, kill, patternScale)
  fieldA = scratchA
  fieldB = scratchB

func evolve(seedA, seedB: HarnessField, frames: int, deposit: float,
    feed = RD_DEFAULT_FEED, kill = RD_DEFAULT_KILL,
    mask = depositMask(), substeps = FIELD_STEPS_PER_REFERENCE_FRAME,
    depositScale = RD_DEPOSIT_FRAME_SCALE, patternScale = 1.0): FieldStats =
  var fieldA = seedA
  var fieldB = seedB
  var scratchA, scratchB: HarnessField

  for _ in 0 ..< frames:
    advanceFrame(fieldA, fieldB, scratchA, scratchB, mask, deposit, feed, kill,
      substeps, depositScale, patternScale)

  const CELLS = HARNESS_GRID * HARNESS_GRID
  var total = 0.0
  var alive = 0
  var peak = 0.0
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      let value = fieldB[y][x]
      total += value
      if value > peak: peak = value
      if value > ALIVE_THRESHOLD: inc alive
  let mean = total / CELLS.float
  var variance = 0.0
  for y in 0 ..< HARNESS_GRID:
    for x in 0 ..< HARNESS_GRID:
      let centered = fieldB[y][x] - mean
      variance += centered * centered
  FieldStats(
    mean: mean,
    std: sqrt(variance / CELLS.float),
    maxB: peak,
    aliveFraction: alive.float / CELLS.float)

func framesToIgnite(mask: HarnessField, deposit: float,
    budget = IGNITION_FRAME_BUDGET,
    feed = RD_DEFAULT_FEED, kill = RD_DEFAULT_KILL, patternScale = 1.0): int =
  ## Returning the frame rather than a bool answers both "does this radius
  ## ignite" and "does it ignite fast enough", and stops early on success, which
  ## is most of why the sweep is affordable.
  let seed = flatSeed()
  var fieldA = seed.a
  var fieldB = seed.b
  var scratchA, scratchB: HarnessField
  for frame in 0 ..< budget:
    advanceFrame(fieldA, fieldB, scratchA, scratchB, mask, deposit, feed, kill,
      patternScale = patternScale)
    for y in 0 ..< HARNESS_GRID:
      for x in 0 ..< HARNESS_GRID:
        if fieldB[y][x] > ALIVE_THRESHOLD: return frame + 1
  -1


# The field harness above holds its deposit mask fixed; this one lets the
# particles move, which is what a tropism bound is a claim about: deposit raises
# the field, the field's gradient moves the particle, the moved particle
# deposits again. Positive tropism closes that loop with the sign Keller-Segel
# says admits chemotactic collapse
# (https://github.com/synapseradio/particle-garden/blob/main/docs/research/chemotaxis-stability.md).
# The particle half mirrors field-force.wgsl's gradient sample and
# integrate.wgsl's friction, soft velocity cap and toroidal wrap.
# field-force.wgsl computes an impulse in world units from a gradient per field
# cell, so the world units a cell spans decide how far a given fieldForceScale
# moves a particle; the harness runs at the shipped span, WORLD_W / FIELD_W =
# 1.875 units per cell, and the collapse bracket is a statement about that span.

const
  CHEMOTAXIS_PARTICLES = 256
  CHEMOTAXIS_FRAMES = 120
    ## Long enough for the field to ignite (frame 12 under uniform coverage) and
    ## for aggregation to develop and settle; held down because the field half
    ## of a frame is the suite's most expensive operation.
  CHEMOTAXIS_WORLD_PX =
    HARNESS_GRID.float * worldUnitsPerCell(FIELD_W.float, CONFIG_WORLD_W)
  CHEMOTAXIS_FRICTION = 0.95
    ## The multiplier integrate.wgsl applies at simulation_state's default
    ## friction of 0.05 (app.nim passes 1 - friction).
  CHEMOTAXIS_MAX_VELOCITY = 50.0
  CHEMOTAXIS_TILE = 8
    ## Wider than the deposit splat radius, so one tile is about the scale at
    ## which a cluster's deposits fully overlap and reinforce each other.
  CHEMOTAXIS_TILES = HARNESS_GRID div CHEMOTAXIS_TILE
  CHEMOTAXIS_UNIFORM_OCCUPANCY = 1.0 / (CHEMOTAXIS_TILES * CHEMOTAXIS_TILES).float
    ## Peak tile occupancy a perfectly uniform population would show: 1/64.

type
  ChemotaxisParticle = object
    x, y: float
    vx, vy: float
  ChemotaxisRun = object
    ## peakTile is clustering: the fraction of the population inside the most
    ## crowded CHEMOTAXIS_TILE square. peakCell is concentration: the fraction
    ## inside a single field cell. The pair separates a colony pooling in a spot
    ## (high tile, low cell) from a chemotactic collapse, which drives both
    ## toward 1.
    peakTile: float
    peakCell: float
    maxB: float
    finite: bool

func chemotaxisSeed(count: int): seq[ChemotaxisParticle] =
  ## A fixed LCG rather than a lattice, which would place every particle on a
  ## tile boundary, the one arrangement that flatters an occupancy metric.
  var state = 0x9E3779B9'u32
  for _ in 0 ..< count:
    state = state * 1664525'u32 + 1013904223'u32
    let sampleX = (state shr 8).float / 16777216.0
    state = state * 1664525'u32 + 1013904223'u32
    let sampleY = (state shr 8).float / 16777216.0
    result.add ChemotaxisParticle(
      x: sampleX * CHEMOTAXIS_WORLD_PX, y: sampleY * CHEMOTAXIS_WORLD_PX)

func chemotaxisCell(position: float): int =
  clamp(int(position / CHEMOTAXIS_WORLD_PX * HARNESS_GRID.float),
    0, HARNESS_GRID - 1)

func chemotaxisMask(particles: seq[ChemotaxisParticle], secretion: float):
    HarnessField =
  ## Every particle's normalized splat kernel scaled by its species' signed
  ## secretion; advanceFrame multiplies the result by the deposit amplitude.
  let normalization = depositSplatNormalization(RD_DEPOSIT_SPLAT_RADIUS)
  let extent = int(RD_DEPOSIT_SPLAT_RADIUS)
  for particle in particles:
    let cellX = chemotaxisCell(particle.x)
    let cellY = chemotaxisCell(particle.y)
    for dy in -extent .. extent:
      for dx in -extent .. extent:
        let weight = depositSplatWeight(
          sqrt((dx * dx + dy * dy).float), RD_DEPOSIT_SPLAT_RADIUS)
        if weight == 0.0: continue
        let y = (cellY + dy + HARNESS_GRID) mod HARNESS_GRID
        let x = (cellX + dx + HARNESS_GRID) mod HARNESS_GRID
        result[y][x] = result[y][x] + weight / normalization * secretion

func chemotaxisAdvanceParticles(particles: var seq[ChemotaxisParticle],
    inhibitor: HarnessField, fieldForceScale, tropism: float) =
  for particle in particles.mitems:
    let cellX = chemotaxisCell(particle.x)
    let cellY = chemotaxisCell(particle.y)
    let east = inhibitor[cellY][HARNESS_NEXT[cellX]]
    let west = inhibitor[cellY][HARNESS_PREV[cellX]]
    let north = inhibitor[HARNESS_PREV[cellY]][cellX]
    let south = inhibitor[HARNESS_NEXT[cellY]][cellX]
    let gradX = (east - west) * 0.5
    let gradY = (south - north) * 0.5

    var velocityX = (particle.vx +
      speciesTropismForce(gradX, fieldForceScale, tropism)) * CHEMOTAXIS_FRICTION
    var velocityY = (particle.vy +
      speciesTropismForce(gradY, fieldForceScale, tropism)) * CHEMOTAXIS_FRICTION

    let speed = sqrt(velocityX * velocityX + velocityY * velocityY)
    let softCap = CHEMOTAXIS_MAX_VELOCITY * 0.5
    if speed > softCap:
      let compressed = softCap + ln(1.0 + (speed - softCap))
      let scale = min(compressed, CHEMOTAXIS_MAX_VELOCITY) / speed
      velocityX = velocityX * scale
      velocityY = velocityY * scale

    particle.vx = velocityX
    particle.vy = velocityY
    # wrapPosition carries a position across at most one world span, all a step
    # here can cross: the soft cap holds each velocity component at or below
    # CHEMOTAXIS_MAX_VELOCITY, a fraction of CHEMOTAXIS_WORLD_PX. f32 at the
    # boundary because that is the width integrate.wgsl wraps in.
    particle.x = wrapPosition(
      float32(particle.x + velocityX), float32(CHEMOTAXIS_WORLD_PX)).float
    particle.y = wrapPosition(
      float32(particle.y + velocityY), float32(CHEMOTAXIS_WORLD_PX)).float

func chemotaxisPeakOccupancy(particles: seq[ChemotaxisParticle]):
    tuple[tile, cell: float] =
  ## Uniform gives 1/64 and roughly 1/4096; a collapse drives both toward 1.
  var tiles: array[CHEMOTAXIS_TILES, array[CHEMOTAXIS_TILES, int]]
  var cells: array[HARNESS_GRID, array[HARNESS_GRID, int]]
  for particle in particles:
    let cellX = chemotaxisCell(particle.x)
    let cellY = chemotaxisCell(particle.y)
    inc tiles[cellY div CHEMOTAXIS_TILE][cellX div CHEMOTAXIS_TILE]
    inc cells[cellY][cellX]
  var peakTile = 0
  for row in tiles:
    for count in row:
      if count > peakTile: peakTile = count
  var peakCell = 0
  for row in cells:
    for count in row:
      if count > peakCell: peakCell = count
  (tile: peakTile.float / particles.len.float,
   cell: peakCell.float / particles.len.float)

proc runChemotaxis(tropism: float, deposit = RD_DEPOSIT_MAX,
    fieldForceScale = RD_DEFAULT_FIELD_FORCE,
    secretion = SECRETION_MAX, frames = CHEMOTAXIS_FRAMES,
    patternScale = 1.0): ChemotaxisRun =
  ## Reports the worst aggregation seen at any point in the run, not the final
  ## frame's: a collapse that forms and then scatters is still a collapse.
  let seed = flatSeed()
  var fieldA = seed.a
  var fieldB = seed.b
  var scratchA, scratchB: HarnessField
  var particles = chemotaxisSeed(CHEMOTAXIS_PARTICLES)
  result.finite = true
  for _ in 0 ..< frames:
    advanceFrame(fieldA, fieldB, scratchA, scratchB,
      chemotaxisMask(particles, secretion), deposit,
      RD_DEFAULT_FEED, RD_DEFAULT_KILL, patternScale = patternScale)
    chemotaxisAdvanceParticles(particles, fieldB, fieldForceScale, tropism)
    let occupancy = chemotaxisPeakOccupancy(particles)
    if occupancy.tile > result.peakTile: result.peakTile = occupancy.tile
    if occupancy.cell > result.peakCell: result.peakCell = occupancy.cell
    for y in 0 ..< HARNESS_GRID:
      for x in 0 ..< HARNESS_GRID:
        let value = fieldB[y][x]
        # NaN fails both comparisons with itself; an infinity fails neither, so
        # both have to be named to catch a diverged field.
        if value != value or value > 1.0e30: result.finite = false
        if value > result.maxB: result.maxB = value
    # A diverged field has answered the question and every later frame only
    # propagates infinities; stopping keeps the divergence-locating runs cheap
    # enough to ship.
    if not result.finite: return


suite "Gray-Scott Fixed-Point Structure":
  test "the nontrivial fixed points exist exactly where F >= 4*(F+k)^2":
    # Substituting the second fixed-point equation U*V = F+k into the first,
    # F*(1-U) = U*V^2, yields (F+k)*V^2 - F*V + F*(F+k) = 0. Its discriminant
    # factors to F*(F - 4*(F+k)^2), so with F > 0 a real nontrivial V exists
    # exactly where F >= 4*(F+k)^2. The test asserts the equivalence: where the
    # condition holds it constructs the root and checks grayScottStep maps it to
    # itself, and where it fails it checks no real root exists.
    for feedStep in 0 .. 14:
      for killStep in 0 .. 14:
        let feed = RD_FEED_MIN +
          (RD_FEED_MAX - RD_FEED_MIN) * feedStep.float / 14.0
        let kill = RD_KILL_MIN +
          (RD_KILL_MAX - RD_KILL_MIN) * killStep.float / 14.0
        let discriminant = grayScottDiscriminant(feed, kill)
        let conditionHolds = feed >= 4.0 * (feed + kill) * (feed + kill)
        check (discriminant >= 0.0) == conditionHolds

        if conditionHolds:
          let inhibitor = (feed + sqrt(discriminant)) / (2.0 * (feed + kill))
          let activator = (feed + kill) / inhibitor
          let (nextA, nextB) = grayScottStep(
            activator = activator, inhibitor = inhibitor,
            laplacianA = 0.0, laplacianB = 0.0,
            diffusionA = RD_DIFFUSION_A, diffusionB = RD_DIFFUSION_B,
            feed = feed, kill = kill, deltaT = RD_DELTA_T)
          check abs(nextA - activator) < 1e-12
          check abs(nextB - inhibitor) < 1e-12

  test "the shipped defaults sit where only the trivial fixed point exists":
    # This is why the field needs no automatic seed: at F = 0.030, k = 0.062,
    # 4*(F+k)^2 = 0.033856 > 0.030, so the trivial state is the only homogeneous
    # fixed point and it is linearly stable; a pattern must be nucleated. That
    # guarantees the field records life rather than decorating it. If a default
    # moves into the self-starting region this test goes red, as it should: the
    # field would paint itself with no particles.
    check grayScottDiscriminant(RD_DEFAULT_FEED, RD_DEFAULT_KILL) < 0.0
    check 4.0 * (RD_DEFAULT_FEED + RD_DEFAULT_KILL) *
      (RD_DEFAULT_FEED + RD_DEFAULT_KILL) > RD_DEFAULT_FEED

  test "the self-starting region stays reachable from the shipped sliders":
    # The default is deliberately outside the self-starting region, but a user
    # who wants spontaneous chemistry must be able to choose it; if no reachable
    # (feed, kill) satisfies the condition, the sliders have locked away a
    # regime and the notch tables would label a place the user cannot go.
    var anyReachable = false
    for feedStep in 0 .. 20:
      for killStep in 0 .. 20:
        let feed = RD_FEED_MIN +
          (RD_FEED_MAX - RD_FEED_MIN) * feedStep.float / 20.0
        let kill = RD_KILL_MIN +
          (RD_KILL_MAX - RD_KILL_MIN) * killStep.float / 20.0
        if grayScottDiscriminant(feed, kill) >= 0.0:
          anyReachable = true
    check anyReachable


suite "Field Grid Wrap":
  test "the wrap lands every cell in range at any span":
    # The field is a torus, so every integer cell coordinate, however far
    # outside the grid, names exactly one in-range cell. The single-mod spelling
    # `(cell + dims) mod dims` survives only one span of negativity; this oracle
    # is the floor-mod every shader's fieldWrap mirrors.
    check fieldWrap(3, 8) == 3
    check fieldWrap(0, 8) == 0
    check fieldWrap(7, 8) == 7
    check fieldWrap(8, 8) == 0
    check fieldWrap(-1, 8) == 7
    check fieldWrap(-8, 8) == 0
    # Beyond one span of negativity: single-mod yields -1 here.
    check fieldWrap(-9, 8) == 7
    check fieldWrap(-17, 8) == 7
    check fieldWrap(-16, 8) == 0
    check fieldWrap(17, 8) == 1


suite "9-Point Laplacian Stencil":
  test "the laplacian is zero on a constant field":
    # A cell surrounded by eight neighbors at its own value has no curvature to
    # diffuse away: the weights sum to 0, so the stencil must report exactly 0.
    for value in [0.0, 0.5, 1.0, -3.0]:
      check laplacian9(
        value, value, value, value, value, value, value, value, value) == 0.0

  test "the laplacian is linear: laplacian of a sum is the sum of laplacians":
    # The stencil is a fixed linear combination of its nine inputs, so
    # superposition must hold exactly.
    let neighborhoodA = [0.2, 0.5, 0.1, 0.4, 0.3, 0.6, 0.8, 0.7, 0.9]
    let neighborhoodB = [0.9, 0.1, 0.6, 0.2, 0.7, 0.3, 0.4, 0.5, 0.8]
    var summed: array[9, float]
    for i in 0 ..< 9:
      summed[i] = neighborhoodA[i] + neighborhoodB[i]
    let sumLaplacian = laplacian9(
      summed[0], summed[1], summed[2], summed[3], summed[4],
      summed[5], summed[6], summed[7], summed[8])
    let separateSum =
      laplacian9(
        neighborhoodA[0], neighborhoodA[1], neighborhoodA[2], neighborhoodA[3],
        neighborhoodA[4], neighborhoodA[5], neighborhoodA[6], neighborhoodA[7],
        neighborhoodA[8]) +
      laplacian9(
        neighborhoodB[0], neighborhoodB[1], neighborhoodB[2], neighborhoodB[3],
        neighborhoodB[4], neighborhoodB[5], neighborhoodB[6], neighborhoodB[7],
        neighborhoodB[8])
    check abs(sumLaplacian - separateSum) < EPSILON

  test "a single spike at the center produces -1 times the center value":
    check laplacian9(1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) == -1.0
    check laplacian9(2.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) == -2.5

  test "a single spike in one axis neighbor contributes 0.2 times its value":
    # Each axis neighbor contributes exactly its own value times the 0.2 axis
    # weight.
    check laplacian9(0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) == 0.2
    check laplacian9(0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) == 0.2
    check laplacian9(0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0) == 0.2
    check laplacian9(0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0) == 0.2

  test "a single spike in one diagonal neighbor contributes 0.05 times its value":
    # Each diagonal neighbor contributes exactly its own value times the 0.05
    # diagonal weight.
    check laplacian9(0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0) == 0.05
    check laplacian9(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0) == 0.05
    check laplacian9(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0) == 0.05
    check laplacian9(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0) == 0.05


suite "Gray-Scott Reaction Fixed Point":
  test "the trivial steady state (A=1, B=0, no diffusion) maps to itself for any feed/kill":
    # At A=1, B=0 the reaction term A*B^2 vanishes, so feed only multiplies
    # (1-A)=0 and kill only multiplies B=0: a fixed point independent of feed,
    # kill or the timestep.
    for feed in [0.01, 0.03, 0.08]:
      for kill in [0.04, 0.062, 0.075]:
        for deltaT in [0.5, 1.0, 2.0]:
          let (nextA, nextB) = grayScottStep(
            activator = 1.0, inhibitor = 0.0,
            laplacianA = 0.0, laplacianB = 0.0,
            diffusionA = RD_DIFFUSION_A, diffusionB = RD_DIFFUSION_B,
            feed = feed, kill = kill, deltaT = deltaT)
          check abs(nextA - 1.0) < EPSILON
          check abs(nextB - 0.0) < EPSILON


suite "Gray-Scott Reaction Direction Properties":
  test "the inhibitor decays when feed+kill depletion outweighs the reaction gain":
    # A=0.1, B=0.5: the reaction gain A*B^2 = 0.025 is smaller than the
    # depletion (feed+kill)*B = 0.046 at the Pearson defaults, so the inhibitor
    # must shrink.
    let (_, nextB) = grayScottStep(
      activator = 0.1, inhibitor = 0.5,
      laplacianA = 0.0, laplacianB = 0.0,
      diffusionA = RD_DIFFUSION_A, diffusionB = RD_DIFFUSION_B,
      feed = RD_DEFAULT_FEED, kill = RD_DEFAULT_KILL, deltaT = RD_DELTA_T)
    check nextB < 0.5

  test "the activator relaxes toward 1 via the feed term when the inhibitor is absent":
    # B=0 kills the reaction term outright, so the only force on the activator
    # is feed*(1-A), positive whenever A < 1: the activator must move up without
    # overshooting the 1.0 it is fed toward.
    let (nextA, _) = grayScottStep(
      activator = 0.5, inhibitor = 0.0,
      laplacianA = 0.0, laplacianB = 0.0,
      diffusionA = RD_DIFFUSION_A, diffusionB = RD_DIFFUSION_B,
      feed = RD_DEFAULT_FEED, kill = RD_DEFAULT_KILL, deltaT = RD_DELTA_T)
    check nextA > 0.5
    check nextA < 1.0


suite "Gray-Scott Step Stays Finite And Bounded":
  test "the step stays finite and within a sane bound over in-range grid inputs":
    # Sampled over A,B in [0, 1.2] and both laplacians in [-1, 1] at the default
    # constants (dt=1, Da=1.0, Db=0.5, Pearson feed/kill). newA = A + (Da*lapA -
    # A*B^2 + feed*(1-A)) lies in roughly [-2.8, 2.3] and newB = B + (Db*lapB +
    # A*B^2 - (feed+kill)*B) in roughly [-0.7, 3.5], both comfortably inside
    # +/-10.
    const BOUND = 10.0
    for activator in [0.0, 0.3, 0.6, 0.9, 1.2]:
      for inhibitor in [0.0, 0.3, 0.6, 0.9, 1.2]:
        for laplacianA in [-1.0, 0.0, 1.0]:
          for laplacianB in [-1.0, 0.0, 1.0]:
            let (nextA, nextB) = grayScottStep(
              activator = activator, inhibitor = inhibitor,
              laplacianA = laplacianA, laplacianB = laplacianB,
              diffusionA = RD_DIFFUSION_A, diffusionB = RD_DIFFUSION_B,
              feed = RD_DEFAULT_FEED, kill = RD_DEFAULT_KILL, deltaT = RD_DELTA_T)
            check nextA == nextA  # false for NaN under IEEE 754
            check nextB == nextB
            check abs(nextA) < BOUND
            check abs(nextB) < BOUND


suite "Reaction-Diffusion Ignition":
  test "the flat activator=1 inhibitor=0 seed plus particle deposits never leaves the trivial fixed point":
    # The render-pass clear createFieldResources performs leaves Gray-Scott's
    # trivial fixed point, and RD_DEFAULT_DEPOSIT splatted into isolated cells
    # is too weak to leave it; only a spatially coherent seed ignites this
    # system, so nothing may be simplified back to the clear. Measured: mean
    # 0.0015, maxB 0.0050, alive 0.0; the threshold sits an order of magnitude
    # above that maxB. The default mask deposits at HARNESS_DEPOSIT_COVERAGE,
    # denser than any shipped particle count, so staying below the threshold
    # here holds at every rate the app can produce.
    let seed = flatSeed()
    let stats = evolve(seed.a, seed.b, HARNESS_FRAMES, RD_DEFAULT_DEPOSIT)
    check stats.maxB < 0.05
    check stats.aliveFraction == 0.0

  test "a spatially coherent blob seed develops structure that survives the deposit forcing":
    # rdSeedCell's blobs must ignite Gray-Scott and the pattern must still be
    # pattern, not a uniform flood, after the particle deposit is folded in
    # every frame; std/mean separates the two. Measured: mean 0.102, std/mean
    # 1.12, maxB 0.407, alive 0.292. Each threshold sits at roughly half its
    # observation.
    let seed = blobSeed(1'u32)
    let stats = evolve(seed.a, seed.b, HARNESS_FRAMES, RD_DEFAULT_DEPOSIT)
    check stats.aliveFraction > 0.15
    check stats.std / stats.mean > 0.55
    check stats.maxB > 0.20

  test "an isolated single-cell perturbation dies out":
    # Diffusion costs an isolated peak Db*(-B) per substep with no neighbors to
    # replenish it, so per-cell noise cannot seed this system; only coherent
    # structure can. This stops anyone replacing rdSeedCell's blobs with a
    # per-cell random field. Measured maxB 1.2e-19; the 0.01 threshold pins
    # "dies", not the exact rate.
    var seedA, seedB: HarnessField
    for y in 0 ..< HARNESS_GRID:
      for x in 0 ..< HARNESS_GRID:
        seedA[y][x] = 1.0
        seedB[y][x] = if (y * HARNESS_GRID + x) mod 50 == 0: 0.5 else: 0.0
    let stats = evolve(seedA, seedB, HARNESS_FRAMES, 0.0)
    check stats.maxB < 0.01

  test "the deposit range ceiling stays bounded at every feed/kill corner":
    # The warrant for RD_DEPOSIT_MAX: a user dragging Deposit to its ceiling
    # must not drive the field to NaN or wash it out at any corner of the
    # feed/kill sliders. The weakest corner is (RD_FEED_MIN, RD_KILL_MIN), where
    # the (feed+kill)*B depletion opposing the deposit is smallest. If this
    # fails, lower RD_DEPOSIT_MAX, never the assertion. maxB per corner: (0.010,
    # 0.040) 0.281, (0.010, 0.075) 0.052, (0.080, 0.040) 0.545, (0.080, 0.075)
    # 0.012; the worst sits at roughly a third of the 1.5 bound. The
    # high-feed/low-kill corner floods (alive 1.0), a user's own choice of feed
    # and kill, and stays finite, which is what is asserted. The default mask
    # deposits at HARNESS_DEPOSIT_COVERAGE, denser than any shipped particle
    # count, so this holds at every rate the app can produce.
    for feed in [RD_FEED_MIN, RD_FEED_MAX]:
      for kill in [RD_KILL_MIN, RD_KILL_MAX]:
        let seed = blobSeed(1'u32)
        let stats = evolve(seed.a, seed.b, HARNESS_FRAMES, RD_DEPOSIT_MAX,
          feed = feed, kill = kill)
        check stats.maxB == stats.maxB  # false for NaN under IEEE 754
        check stats.maxB < 1.5


suite "Ignition From Coherent Deposits":
  # RD_DEPOSIT_SPLAT_RADIUS is whatever this sweep says the floor is: the
  # literature offers no closed-form 2D critical radius
  # (docs/research/ignition-threshold.md), so sweeping top-hat and Gaussian
  # seeds over radius and amplitude is the field's own method. Every run starts
  # from the flat trivial fixed point with no seed, the state the app opens in.
  # clusteredDepositMask normalizes to depositMask()'s total, which scales with
  # HARNESS_DEPOSIT_COVERAGE, so these frame counts are measured at that
  # inflated deposit rate and do not survive de-inflation (measured: no ignition
  # at 1/9.2 of this drive); real cold-start ignition is per-nucleus, carried by
  # the splat kernel and colony density.

  test "a clustered deposit ignites where a scattered deposit of equal coverage does not":
    # Same total deposit, different spatial arrangement, different
    # outcome. clusteredDepositMask normalizes to depositMask()'s total, so the
    # only variable is coherence.
    #
    # At scale 1 (frame of ignition at 0.02 / 0.08, -1 for none):
    #   radius    1       2      3      4      5      8
    #   top-hat  -1/-1   -1/5   -1/3   -1/2   -1/2    9/2
    #   gaussian -1/-1   -1/3   -1/2   30/1    8/1    3/1
    # The scattered baseline first ignites at 0.0875 at scale 1. It is a
    # criterion at scale 1 only: it first ignites at 0.06 at 0.5 and 0.04 at
    # 0.25, where a smaller diffusion no longer demands coherence.
    for amplitude in [RD_DEFAULT_DEPOSIT, RD_DEPOSIT_MAX]:
      check framesToIgnite(depositMask(), amplitude) == -1
    for scale in PATTERN_SCALE_STEPS:
      checkpoint("pattern scale " & $scale)
      var anyClusteredIgnited = false
      for radius in [1.0, 2.0, 3.0, 5.0, 8.0]:
        for profile in [dpTopHat, dpGaussian]:
          for amplitude in [RD_DEPOSIT_MIN, RD_DEFAULT_DEPOSIT, RD_DEPOSIT_MAX]:
            let ignitedOn = framesToIgnite(
              clusteredDepositMask(radius, profile), amplitude,
              patternScale = scale)
            if ignitedOn > 0:
              anyClusteredIgnited = true
              check amplitude > 0.0
              # The shipped radius is the smallest that ignites at the shipped
              # deposit where it was measured, scale 1; below it smaller radii
              # ignite too (radius 3 from 0.5), which leaves the radius wider
              # than needed there and breaks no criterion.
              if scale == 1.0 and amplitude <= RD_DEFAULT_DEPOSIT:
                check radius >= RD_DEPOSIT_SPLAT_RADIUS
      check anyClusteredIgnited

  test "the shipped splat radius ignites at the shipped deposit":
    # The warrant for RD_DEPOSIT_SPLAT_RADIUS's value, red if a change shrinks
    # the kernel for cost or weakens the deposit default; the pairing is what
    # matters, neither constant is meaningful alone.
    for scale in PATTERN_SCALE_STEPS:
      checkpoint("pattern scale " & $scale)
      check framesToIgnite(
        clusteredDepositMask(RD_DEPOSIT_SPLAT_RADIUS, dpGaussian),
        RD_DEFAULT_DEPOSIT, patternScale = scale) > 0

  test "a clustered deposit below the critical radius relaxes to background":
    # The negative control: without it "clustering ignites" could be satisfied
    # by a kernel so wide that everything ignites. Radius 1 is the narrowest
    # splat and must stay dead even at the deposit ceiling. Run to twice the
    # budget, because "has not ignited yet" is weaker than "has relaxed to
    # background". At scale 1: no ignition up to 0.10; maxB 0.017 top-hat, 0.023
    # Gaussian after 60 frames at 0.08. A criterion at scale 1 only: a smaller
    # diffusion strips an isolated peak more slowly, and the Gaussian radius-1
    # mask first ignites at 0.0625 at scale 0.5 and 0.0325 at 0.25, inside the
    # deposit range.
    for profile in [dpTopHat, dpGaussian]:
      checkpoint("profile " & $profile)
      let mask = clusteredDepositMask(1.0, profile)
      check framesToIgnite(mask, RD_DEPOSIT_MAX,
        budget = IGNITION_FRAME_BUDGET * 2) == -1
      let seed = flatSeed()
      let stats = evolve(seed.a, seed.b, HARNESS_FRAMES, RD_DEPOSIT_MAX,
        mask = mask)
      check stats.aliveFraction == 0.0
      check stats.maxB < 0.05

  test "ignition completes within the cold-start budget at the shipped defaults":
    # The cold start must read as a dawn, not a hang: frame 8 at scale 1, 5 at
    # 0.5, 4 at 0.25, against a budget of 30.
    for scale in PATTERN_SCALE_STEPS:
      checkpoint("pattern scale " & $scale)
      let ignitedOn = framesToIgnite(
        clusteredDepositMask(RD_DEPOSIT_SPLAT_RADIUS, dpGaussian),
        RD_DEFAULT_DEPOSIT, patternScale = scale)
      check ignitedOn > 0
      check ignitedOn <= IGNITION_FRAME_BUDGET

  test "ignition survives the weakest climate corner the sliders offer":
    # The shipped radius is measured at the Pearson defaults but a user may drag
    # feed and kill anywhere; the corner where the (feed+kill)*B depletion
    # opposing the deposit is weakest must not break ignition. Frame 4 at scale
    # 1, 3 at 0.5 and 0.25.
    for scale in PATTERN_SCALE_STEPS:
      checkpoint("pattern scale " & $scale)
      check framesToIgnite(
        clusteredDepositMask(RD_DEPOSIT_SPLAT_RADIUS, dpGaussian),
        RD_DEFAULT_DEPOSIT, feed = RD_FEED_MIN, kill = RD_KILL_MIN,
        patternScale = scale) > 0

  test "the high-feed regimes ignite at their deposit floor and not at the default":
    # Worms and Coral need their minDeposit to appear, and the default deposit
    # leaves them blank at every band step, each at the row its selection
    # applies there. At the floor 0.04: frame 4 at scale 1, 3 at 0.5 and 0.25.
    # Worms' scale-1 row ignites at the default on frame 22 at 0.25; its 0.25
    # row stays dark.
    for scale in PATTERN_SCALE_STEPS:
      for base in RD_REGIMES:
        let regime = regimeRow(base.id, scale)
        if regime.minDeposit <= 0.0: continue
        checkpoint("pattern scale " & $scale & " regime " & regime.id)
        let mask = clusteredDepositMask(RD_DEPOSIT_SPLAT_RADIUS, dpGaussian)
        let atFloor = framesToIgnite(mask, regime.minDeposit,
          feed = regime.feed, kill = regime.kill, patternScale = scale)
        check atFloor > 0
        check atFloor <= IGNITION_FRAME_BUDGET
        check framesToIgnite(mask, RD_DEFAULT_DEPOSIT, feed = regime.feed,
          kill = regime.kill, patternScale = scale) == -1

  test "the splat kernel conserves a particle's total deposit at every radius":
    # Normalization keeps widening the kernel from becoming a backdoor amplitude
    # increase that floods the field past the ceiling RD_DEPOSIT_MAX is measured
    # against; the shader divides by depositSplatNormalization, so the
    # normalized weights sum to 1.
    for radius in [1.0, 2.0, 3.0, RD_DEPOSIT_SPLAT_RADIUS, 8.0]:
      let normalization = depositSplatNormalization(radius)
      check normalization > 0.0
      var summed = 0.0
      let extent = int(radius)
      for dy in -extent .. extent:
        for dx in -extent .. extent:
          summed += depositSplatWeight(
            sqrt((dx * dx + dy * dy).float), radius) / normalization
      check abs(summed - 1.0) < 1e-12

  test "the splat weight falls monotonically to zero at the radius":
    # A falloff kernel that rose anywhere, or cut off at a nonzero weight, would
    # put a visible ring or square edge on every colony's deposit.
    var previous = depositSplatWeight(0.0, RD_DEPOSIT_SPLAT_RADIUS)
    check previous > 0.0
    for step in 1 .. 20:
      let distance = RD_DEPOSIT_SPLAT_RADIUS * step.float / 20.0
      let weight = depositSplatWeight(distance, RD_DEPOSIT_SPLAT_RADIUS)
      check weight <= previous
      previous = weight
    check depositSplatWeight(
      RD_DEPOSIT_SPLAT_RADIUS * 1.001, RD_DEPOSIT_SPLAT_RADIUS) == 0.0


suite "Species Chemistry Coupling":
  # The two shader expressions species chemistry adds, as pure functions. These
  # pin the sign convention, which a later edit is most likely to invert:
  # config_ranges' asymmetric tropism range and field-force.wgsl's direction
  # depend on positive meaning up-gradient.

  test "opposite secretion signs push the field in opposite directions":
    let builder = speciesDeposit(RD_DEFAULT_DEPOSIT, SECRETION_MAX)
    let grazer = speciesDeposit(RD_DEFAULT_DEPOSIT, SECRETION_MIN)
    check builder > 0.0
    check grazer < 0.0
    check abs(builder + grazer) < EPSILON

  test "zero secretion leaves no mark whatever the deposit amount":
    for deposit in [RD_DEPOSIT_MIN, RD_DEFAULT_DEPOSIT, RD_DEPOSIT_MAX]:
      check speciesDeposit(deposit, 0.0) == 0.0

  test "negative tropism descends the gradient and positive climbs it":
    # A species' tropism sets whether it climbs or descends the field gradient:
    # with a positive inhibitor gradient, a climbing species is pushed toward +x
    # and a fleeing one toward -x.
    const RISING_GRADIENT = 0.05
    let climbing = speciesTropismForce(
      RISING_GRADIENT, RD_DEFAULT_FIELD_FORCE, TROPISM_MAX)
    let fleeing = speciesTropismForce(
      RISING_GRADIENT, RD_DEFAULT_FIELD_FORCE, TROPISM_MIN)
    check climbing > 0.0
    check fleeing < 0.0
    # The shipped default is the fleeing sign at full strength: every species
    # descends the gradient unless the user says otherwise.
    check RD_DEFAULT_TROPISM < 0.0
    check speciesTropismForce(
      RISING_GRADIENT, RD_DEFAULT_FIELD_FORCE, RD_DEFAULT_TROPISM) < 0.0

  test "zero tropism leaves a species blind to any gradient":
    for gradient in [-0.5, -0.05, 0.0, 0.05, 0.5]:
      check speciesTropismForce(gradient, RD_FIELD_FORCE_MAX, 0.0) == 0.0

  test "the chemistry stride names two distinct slots":
    # config.nim lays the CPU-side array out at this stride and the panel
    # indexes it through the served slot numbers; two fields sharing a slot
    # would alias secretion onto tropism.
    check SPECIES_CHEMISTRY_STRIDE == 2
    check SPECIES_SECRETION_SLOT != SPECIES_TROPISM_SLOT
    check SPECIES_SECRETION_SLOT >= 0
    check SPECIES_SECRETION_SLOT < SPECIES_CHEMISTRY_STRIDE
    check SPECIES_TROPISM_SLOT >= 0
    check SPECIES_TROPISM_SLOT < SPECIES_CHEMISTRY_STRIDE

  test "the tropism range grants less authority up-gradient than down":
    # The tropism range's asymmetry as an executable claim: a tidy-up to a
    # symmetric [-1, +1] fails here.
    check TROPISM_MAX < abs(TROPISM_MIN)
    check TROPISM_MIN < 0.0
    check TROPISM_MAX > 0.0
    # Secretion carries no such hazard, so its range stays symmetric.
    check SECRETION_MAX == abs(SECRETION_MIN)


suite "Chemotactic Collapse Bound":
  # The measurement gate for TROPISM_MAX: tropism is bounded asymmetrically
  # because Keller-Segel gives a chemotactic-collapse threshold (chi*M > 8*pi in
  # 2D) for positive chemosensitivity only, agents climbing their own deposited
  # gradient, while negative chemosensitivity is stabilizing
  # (docs/research/chemotaxis-stability.md). Collapse lives in the product of
  # tropism and deposit, so a scan that holds one at its ceiling cannot find it:
  # sweeping tropism alone at the shipped deposit ceiling never diverges.
  # Widening the deposit axis locates the boundary, and the control below proves
  # the divergence belongs to the chemotaxis rather than the deposit. Every run
  # starts from the trivial fixed point with a scattered population and every
  # species at SECRETION_MAX; the deposit is stated per test in multiples of
  # RD_DEPOSIT_MAX.

  const CHEMOTAXIS_CONCENTRATION_CEILING = 0.25
    ## Fraction of the population one field cell may hold before aggregation
    ## reads as collapse rather than a colony pooling: a collapse drives this to
    ## 1.0 exactly, and nothing in the reachable range exceeds 0.11, so this
    ## sits at roughly 2.5x the worst reachable measurement.

  # Evaluated once for the suite: each is 120 frames of the field, the most
  # expensive operation in the suite.
  let frozenRun = runChemotaxis(0.0, secretion = SECRETION_MAX)
  let boundRunDefault = runChemotaxis(TROPISM_MAX)
  let boundRunMaxForce = runChemotaxis(
    TROPISM_MAX, fieldForceScale = RD_FIELD_FORCE_MAX)
  let downRun = runChemotaxis(TROPISM_MIN, fieldForceScale = RD_FIELD_FORCE_MAX)
  let reachableExtremeRun = runChemotaxis(
    TROPISM_MAX * 1024.0, fieldForceScale = RD_FIELD_FORCE_MAX)
  const COLLAPSE_DEPOSIT_SAFE_MULTIPLE = 5.0
    ## Largest deposit, in multiples of RD_DEPOSIT_MAX, at which no tropism
    ## sampled diverges the field: the lower half of the bracket.
  const COLLAPSE_DEPOSIT_MULTIPLE = 7.5
    ## Smallest deposit sampled at which some tropism diverges the field, and
    ## low enough that the deposit alone cannot: a frozen population stays
    ## finite here and through 30x, and diverges only by 40x.
  const COLLAPSE_TROPISM_MULTIPLE = 2.0
    ## The tropism, in multiples of TROPISM_MAX, that diverges the field at
    ## COLLAPSE_DEPOSIT_MULTIPLE. Measured at the reference step count: if
    ## FIELD_STEPS_PER_REFERENCE_FRAME moves, the demonstration needs field-time
    ## parity: the nominal multiple scaled by the inverse of
    ## RD_DEPOSIT_FRAME_SCALE and demo frames scaled to the same total field
    ## steps.

  let boundAtSafeDeposit = runChemotaxis(
    TROPISM_MAX, deposit = RD_DEPOSIT_MAX * COLLAPSE_DEPOSIT_SAFE_MULTIPLE,
    fieldForceScale = RD_FIELD_FORCE_MAX)
  let extremeAtSafeDeposit = runChemotaxis(
    TROPISM_MAX * 128.0,
    deposit = RD_DEPOSIT_MAX * COLLAPSE_DEPOSIT_SAFE_MULTIPLE,
    fieldForceScale = RD_FIELD_FORCE_MAX)
  let frozenAtHighDeposit = runChemotaxis(
    0.0, deposit = RD_DEPOSIT_MAX * COLLAPSE_DEPOSIT_MULTIPLE,
    fieldForceScale = RD_FIELD_FORCE_MAX)
  let chemotaxisAtHighDeposit = runChemotaxis(
    TROPISM_MAX * 8.0, deposit = RD_DEPOSIT_MAX * COLLAPSE_DEPOSIT_MULTIPLE,
    fieldForceScale = RD_FIELD_FORCE_MAX)
  let collapsedRun = runChemotaxis(
    TROPISM_MAX * COLLAPSE_TROPISM_MULTIPLE,
    deposit = RD_DEPOSIT_MAX * COLLAPSE_DEPOSIT_MULTIPLE,
    fieldForceScale = RD_FIELD_FORCE_MAX)

  test "the harness maps world units to cells as the shipped field does":
    # A particle 10.5 shipped cell widths along the world sits in cell 10.
    let shippedCell = worldUnitsPerCell(FIELD_W.float, CONFIG_WORLD_W)
    check CONFIG_WORLD_W > 0.0
    check chemotaxisCell(10.5 * shippedCell) == 10

  test "positive tropism at its bound does not produce unbounded aggregation over N steps":
    # The first half of the warrant for TROPISM_MAX: at the positive bound with
    # the maximum deposit, neither population nor field runs away, at the
    # default field force and the strongest the slider offers. Over 120 frames
    # (peak tile / peak cell / maxB): fieldForceScale 7.5: 0.082 / 0.047 /
    # 0.796; fieldForceScale 37.5: 0.184 / 0.051 / 0.812.
    for run in [boundRunDefault, boundRunMaxForce]:
      check run.finite
      check run.maxB < 1.5
      check run.peakCell < CHEMOTAXIS_CONCENTRATION_CEILING

  test "collapse needs a deposit well outside the range the slider offers":
    # The deposit ceiling is what protects the world, not the tropism bound.
    # fieldForceScale at its maximum, tropism 0 to 1024x the bound: finite
    # everywhere at deposit 5x ceiling; DIVERGED at 2x tropism at 7.5x; at 1x
    # and 4x at 10x; at 2x, 4x, 8x, 128x and 1024x at 15x; at every tropism but
    # 0 and 32x at 30x. So the deposit bracket is (5x, 7.5x] of a ceiling the
    # slider already caps. Collapse lives in a middle band of tropism: at zero
    # there is no aggregation to run away, and from 16x to 64x particles
    # overshoot the well and scatter. Only moderate chemotaxis dwells long
    # enough to concentrate a deposit, and the band widens downward from the top
    # as the deposit rises, so a tropism bound cannot sit below a band whose
    # floor it is already inside.
    check boundAtSafeDeposit.finite
    check boundAtSafeDeposit.peakCell < CHEMOTAXIS_CONCENTRATION_CEILING
    check extremeAtSafeDeposit.finite
    check not collapsedRun.finite

  test "the collapse belongs to the chemotaxis, not to the deposit alone":
    # The control: 7.5 times the deposit ceiling is far outside the slider
    # range, so a divergence there could be the deposit flooding the field
    # alone. It is not: with the same deposit and no chemotaxis the field stays
    # finite and saturates where it always does; only up-gradient motion
    # concentrating that deposit diverges it. Frozen population, fieldForceScale
    # at maximum: maxB 0.876 at 7.5x the deposit ceiling, still finite at 30x
    # (maxB 1.008), divergent by 40x.
    check frozenAtHighDeposit.finite
    check frozenAtHighDeposit.maxB < 1.5
    # The pair is the claim: same deposit, same field, chemotaxis added gives
    # divergence; neither run alone supports it.
    check not collapsedRun.finite

  test "no tropism collapses the field at any deposit the sliders allow":
    # The bound the user can reach: inside the deposit range, tropism has
    # enormous margin, a thousandfold over the bound stays finite, which is why
    # RD_DEPOSIT_MAX carries more of the safety than TROPISM_MAX. At
    # RD_DEPOSIT_MAX, fieldForceScale at its maximum, tropism at 1024x the
    # bound: finite and bounded.
    check reachableExtremeRun.finite
    check reachableExtremeRun.maxB < 1.5
    check reachableExtremeRun.peakCell < CHEMOTAXIS_CONCENTRATION_CEILING

  test "the field saturates against deposit magnitude but not against concentration":
    # The inhibitor's linear (feed+kill)*B sink grows with B while the deposit
    # rate per cell does not, so raising the deposit uniformly moves the
    # saturation point only a little: 7.5x and 30x the ceiling peak at 0.876 and
    # 1.008. Concentrating the same deposit raises the rate per cell, and past a
    # threshold the autocatalytic A*B^2 term outruns the sink and the peak runs
    # away. Gray-Scott bounds the inhibitor against amplitude, not against
    # concentration. Frozen, uniform deposits: 1x maxB 0.015 (never ignites),
    # 7.5x 0.876, 30x 1.008; 7.5 times the deposit ceiling under twice the
    # tropism bound diverges from that same band.
    check frozenAtHighDeposit.maxB < 1.5
    check chemotaxisAtHighDeposit.maxB < 1.5
    # A uniform deposit and the same deposit under bounded chemotaxis land in
    # the same saturated band (0.876 frozen against 0.906 under chemotaxis at 8x
    # the bound); only unbounded concentration escapes it.
    check abs(frozenAtHighDeposit.maxB - chemotaxisAtHighDeposit.maxB) < 0.3

  test "the down-gradient sign does not aggregate beyond the scattering floor":
    # Measured against the frozen control rather than the uniform ideal: 256
    # particles dropped into 64 tiles already put twice the uniform share in the
    # fullest tile by sampling alone, so a bare comparison against 1/64 would
    # read that noise as chemotaxis. Down-gradient motion leaves the population
    # no more clustered than never moving it, and holds exactly. Frozen 0.031 /
    # 0.008, down-gradient 0.031 / 0.008. The sampling floor is asserted too:
    # the frozen control sits above the uniform ideal.
    check frozenRun.peakTile > CHEMOTAXIS_UNIFORM_OCCUPANCY
    check downRun.finite
    check downRun.peakTile <= frozenRun.peakTile
    check downRun.peakCell <= frozenRun.peakCell
    # The up-gradient sign at the same magnitude does aggregate: the asymmetry
    # the range encodes.
    check boundRunMaxForce.peakTile > frozenRun.peakTile * 2.0

  test "up-gradient motion nucleates the field where a scattered deposit cannot":
    # A frozen population laying down a uniform scatter never ignites the field,
    # nor does a down-gradient one, because fleeing its own trail keeps the
    # deposit scattered. Up-gradient motion concentrates the same deposit into a
    # coherent nucleus and ignites it: chemotaxis manufactures coherence from a
    # uniform scatter. This harness runs no inter-particle forces; in a world
    # coupling forces alongside the field, particle-life colonies supply the
    # coherence, and the shipped default tropism is negative, so the field
    # ignites from colonies, never from chemistry alone. Frozen maxB 0.015,
    # down-gradient 0.014, up-gradient 0.812.
    check frozenRun.maxB < 0.05
    check downRun.maxB < 0.05
    check boundRunMaxForce.maxB > 0.5

  # The scent force follows the scale as the contract's gain does, sqrt(s) times
  # the scale-1 ceiling, so the strength-1 push holds while the gradient per
  # cell steepens; a fixed 37.5 gives the same lower edges or higher.
  const BRACKET_TROPISMS = [0.0, 1.0, 2.0, 4.0, 8.0, 16.0, 32.0, 64.0, 128.0,
    1024.0]

  func bandFieldForce(scale: float): float = RD_FIELD_FORCE_MAX * sqrt(scale)

  test "no sampled tropism collapses the field at the deposit ceiling at any band step":
    # The lower deposit edge must sit above what the slider reaches.
    for scale in PATTERN_SCALE_STEPS:
      for multiple in BRACKET_TROPISMS:
        checkpoint("pattern scale " & $scale & " tropism " & $multiple &
          "x TROPISM_MAX")
        let run = runChemotaxis(TROPISM_MAX * multiple,
          fieldForceScale = bandFieldForce(scale), patternScale = scale)
        check run.finite
        check run.peakCell < CHEMOTAXIS_CONCENTRATION_CEILING

  test "each band step's collapse bracket holds as recorded":
    for bracket in TROPISM_COLLAPSE_BRACKETS:
      let force = bandFieldForce(bracket.scale)
      for multiple in BRACKET_TROPISMS:
        checkpoint("pattern scale " & $bracket.scale & " safe deposit " &
          $bracket.safe & "x, tropism " & $multiple & "x")
        check runChemotaxis(TROPISM_MAX * multiple,
          deposit = RD_DEPOSIT_MAX * bracket.safe, fieldForceScale = force,
          patternScale = bracket.scale).finite
      checkpoint("pattern scale " & $bracket.scale & " collapse deposit " &
        $bracket.collapse & "x")
      check not runChemotaxis(TROPISM_MAX * bracket.witness,
        deposit = RD_DEPOSIT_MAX * bracket.collapse, fieldForceScale = force,
        patternScale = bracket.scale).finite
      check runChemotaxis(0.0, deposit = RD_DEPOSIT_MAX * bracket.collapse,
        fieldForceScale = force, patternScale = bracket.scale).finite


suite "A Regime Selection Reads The Row For The Nearest Step":
  func nearestStep(scale: float): float =
    result = RD_PATTERN_SCALE_STEPS[0]
    for step in RD_PATTERN_SCALE_STEPS:
      if abs(step - scale) < abs(result - scale): result = step

  test "every scale row applies at its own step and nearer to it than any other":
    for row in RD_REGIME_SCALE_ROWS:
      for scale in [row.scale, row.scale * 1.1, row.scale * 0.95]:
        if nearestStep(scale) != row.scale: continue
        checkpoint("regime " & row.id & " at scale " & $scale)
        let applied = regimeRow(row.id, scale)
        check applied.feed == row.feed
        check applied.kill == row.kill
        check applied.minDeposit == row.minDeposit

  test "a step with no row applies the scale-1 row":
    for regime in RD_REGIMES:
      for step in RD_PATTERN_SCALE_STEPS:
        var hasRow = false
        for row in RD_REGIME_SCALE_ROWS:
          if row.id == regime.id and row.scale == step: hasRow = true
        if hasRow: continue
        checkpoint("regime " & regime.id & " at scale " & $step)
        check regimeRow(regime.id, step) == regime


suite "The Scent Gain Corrects sqrt(s) To The Measured Step":
  # A measurement of the strength-1 stepped impulse under g(s) = g(1)*sqrt(s)
  # misses the recorded ratio by more than the scent oracle's tolerance from
  # scale 0.5 down; rdScentGainFactor corrects sqrt(s) by the recorded
  # RD_SCENT_STEPPED_IMPULSE ratio, interpolated in s.

  test "at scale 1 the factor leaves today's gain unchanged":
    check rdScentGainFactor(RD_PATTERN_SCALE_MAX) == 1.0

  test "at each recorded step the factor is sqrt(s) over the measured ratio":
    for entry in RD_SCENT_STEPPED_IMPULSE:
      let expected = sqrt(entry.scale) / entry.ratio
      checkpoint("scale " & $entry.scale)
      check abs(rdScentGainFactor(entry.scale) - expected) < 1e-12

  test "below scale 1 the factor differs from raw sqrt(s), since sqrt(s) misses the recorded ratio":
    for entry in RD_SCENT_STEPPED_IMPULSE:
      if entry.scale == RD_PATTERN_SCALE_MAX: continue
      checkpoint("scale " & $entry.scale)
      check abs(rdScentGainFactor(entry.scale) - sqrt(entry.scale)) > 1e-9

  test "between recorded steps the ratio interpolates linearly":
    let midScale = (RD_SCENT_STEPPED_IMPULSE[0].scale +
      RD_SCENT_STEPPED_IMPULSE[1].scale) / 2.0
    let midRatio = (RD_SCENT_STEPPED_IMPULSE[0].ratio +
      RD_SCENT_STEPPED_IMPULSE[1].ratio) / 2.0
    let expected = sqrt(midScale) / midRatio
    check abs(rdScentGainFactor(midScale) - expected) < 1e-12


suite "The Regime Deposit Floor Preserves The Regime":
  # Two named regimes (Worms, Coral) do not ignite at the default deposit, so
  # the regime buttons raise it to RD_REGIME_HIGH_FEED_DEPOSIT, and more
  # inhibitor could push a regime into a neighbouring morphology: a lying button
  # would be worse than a dead one. The reference is the unforced attractor, the
  # pattern Gray-Scott settles into at a regime's own (F, k) from a
  # supercritical nucleus with no particle deposit; comparing two elevated
  # deposits against each other would show only that two high deposits resemble
  # each other. Two controls keep the comparison from being vacuous: a regime
  # that gets no floor (Labyrinth) run through the identical procedure, and a
  # separation check that two different regimes are further apart in this
  # statistic than any regime is from its own floored self. Settling time is
  # load-bearing: at 60 frames the shipped path has not settled and Coral reads
  # as a different morphology, so both sides run the same number of frames.

  const SETTLE_FRAMES = 150
    ## Frames both sides settle for: long enough that the shipped path has
    ## converged (at 60 it has not), short enough to stay affordable.
  const NUCLEUS_RADIUS = 16.0
  const NUCLEUS_INHIBITOR = 0.25
  const NUCLEUS_ACTIVATOR = 0.75
    ## A flat-topped supercritical nucleus: rdSeedCell's blob tapers from half
    ## its radius and is too weak to ignite the high-feed regimes, and at
    ## activator 0.5 even a flat disc dies there. This seed exists to reach the
    ## attractor, not to model anything the app does.

  type Morphology = tuple[alive, structure: float]

  func morphologyOf(stats: FieldStats): Morphology =
    ## std/mean separates real morphology from a flat flood, as the ignition
    ## suite's discriminator does.
    (alive: stats.aliveFraction,
     structure: (if stats.mean > 1e-12: stats.std / stats.mean else: 0.0))

  func morphologyDistance(a, b: Morphology): float =
    abs(a.alive - b.alive) + abs(a.structure - b.structure)

  proc unforcedMorphology(feed, kill, patternScale: float): Morphology =
    var seedA, seedB: HarnessField
    for y in 0 ..< HARNESS_GRID:
      for x in 0 ..< HARNESS_GRID:
        let dx = float(x - HARNESS_GRID div 2)
        let dy = float(y - HARNESS_GRID div 2)
        let inside = sqrt(dx * dx + dy * dy) <= NUCLEUS_RADIUS
        seedA[y][x] = if inside: NUCLEUS_ACTIVATOR else: 1.0
        seedB[y][x] = if inside: NUCLEUS_INHIBITOR else: 0.0
    morphologyOf(evolve(seedA, seedB, SETTLE_FRAMES, RD_DEPOSIT_MIN,
      feed = feed, kill = kill, patternScale = patternScale))

  proc shippedMorphology(feed, kill, deposit, patternScale: float):
      Morphology =
    let flat = flatSeed()
    morphologyOf(evolve(flat.a, flat.b, SETTLE_FRAMES, deposit,
      feed = feed, kill = kill,
      mask = clusteredDepositMask(RD_DEPOSIT_SPLAT_RADIUS, dpGaussian),
      patternScale = patternScale))

  type StepMorphologies = object
    scale: float
    wormsUnforced, coralUnforced, labyrinthUnforced: Morphology
    wormsFloored, coralFloored, labyrinthUnfloored: Morphology

  proc unforcedAt(id: string, scale: float): Morphology =
    let regime = regimeRow(id, RD_PATTERN_SCALE_MAX)
    unforcedMorphology(regime.feed, regime.kill, scale)

  proc shippedAt(id: string, scale: float): Morphology =
    let regime = regimeRow(id, scale)
    let deposit =
      if regime.minDeposit > 0.0: regime.minDeposit else: RD_DEFAULT_DEPOSIT
    shippedMorphology(regime.feed, regime.kill, deposit, scale)

  proc measureStep(scale: float): StepMorphologies =
    StepMorphologies(scale: scale,
      wormsUnforced: unforcedAt("worms", scale),
      coralUnforced: unforcedAt("coral", scale),
      labyrinthUnforced: unforcedAt("labyrinth", scale),
      wormsFloored: shippedAt("worms", scale),
      coralFloored: shippedAt("coral", scale),
      labyrinthUnfloored: shippedAt("labyrinth", scale))

  var steps: seq[StepMorphologies]
  for scale in PATTERN_SCALE_STEPS:
    steps.add measureStep(scale)

  test "the statistic separates different regimes from each other":
    # The vacuity guard, run first on purpose: a statistic that cannot tell two
    # regimes apart would report any two patterns as the same morphology.
    # Separations W/C, W/L, C/L: 1.04, 1.73, 0.69 at scale 1; 1.21, 1.70, 0.49
    # at 0.5; 1.12, 1.82, 0.70 at 0.25.
    for step in steps:
      checkpoint("pattern scale " & $step.scale)
      let separations = [
        morphologyDistance(step.wormsUnforced, step.coralUnforced),
        morphologyDistance(step.wormsUnforced, step.labyrinthUnforced),
        morphologyDistance(step.coralUnforced, step.labyrinthUnforced)]
      for separation in separations:
        check separation > 0.35

  test "a floored regime settles into its own unforced morphology":
    # Each floored regime must land closer to its own unforced attractor than to
    # any other regime's, at every step, through the row its selection applies
    # there; the attractor stays at the scale-1 coordinates, so a row moves the
    # path and never the target. Distance to own / half the own-to-nearest
    # separation: scale 1: Worms 0.075 / 0.520, Coral 0.177 / 0.343; scale 0.5:
    # Worms 0.151 / 0.603, Coral 0.082 / 0.245 (row); scale 0.25: Worms 0.197 /
    # 0.559 (row), Coral 0.202 / 0.348 (row). Coral's scale-1 row misses at 0.5
    # (0.402) and lands nearer Worms at 0.25. If this goes red a regime has
    # moved into a neighbouring morphology at that step and the button would be
    # lying; the remedy is a row for that step that restores the regime, or a
    # floor above the step, never a wider tolerance here.
    for step in steps:
      let attractors = [step.wormsUnforced, step.coralUnforced,
        step.labyrinthUnforced]
      for (name, floored, ownIndex) in [
          ("worms", step.wormsFloored, 0), ("coral", step.coralFloored, 1)]:
        checkpoint("pattern scale " & $step.scale & " regime " & name)
        let own = attractors[ownIndex]
        check floored.alive > 0.05  # a dead field would "match" nothing
        var nearestSeparation = Inf
        for index, other in attractors:
          if index != ownIndex:
            check morphologyDistance(floored, own) <
              morphologyDistance(floored, other)
            nearestSeparation = min(nearestSeparation,
              morphologyDistance(own, other))
        check morphologyDistance(floored, own) < nearestSeparation * 0.5

  test "a regime that gets no floor behaves the same way under the same procedure":
    # The negative control on the procedure: Labyrinth needs no deposit floor,
    # it ignites at the default, so running it through the identical comparison
    # shows what agreement looks like when nothing is raised; if the floored
    # regimes matched but this did not, the procedure would be measuring the
    # floor rather than the morphology. Distance to own against Labyrinth/Coral:
    # 0.033 / 0.685 at scale 1, 0.381 / 0.490 at 0.5, 0.451 / 0.696 at 0.25.
    # Spots, Mitosis and Waves have no unforced attractor in this harness: at
    # their low feed a nucleus cannot sustain itself without continuous deposit.
    for step in steps:
      checkpoint("pattern scale " & $step.scale)
      check morphologyDistance(step.labyrinthUnfloored,
        step.labyrinthUnforced) <
        morphologyDistance(step.labyrinthUnforced, step.coralUnforced)

  test "every regime the buttons can select settles into something alive":
    for scale in PATTERN_SCALE_STEPS:
      for regime in RD_REGIMES:
        checkpoint("pattern scale " & $scale & " regime " & regime.id)
        let settled = shippedAt(regime.id, scale)
        check settled.alive > 0.05
        check settled.structure > 0.3


suite "Reaction-Diffusion Tuning Constants":
  test "tuning constants hold their documented values":
    # Field dimensions and diffusion rates are pinned by the relations they
    # satisfy rather than by their literals.
    check RD_DELTA_T == 1.0
    check FIELD_STEPS_PER_REFERENCE_FRAME == 7
    check RD_DEFAULT_FEED == 0.030
    check RD_DEFAULT_KILL == 0.062
    check RD_DEPOSIT_STEP_REFERENCE == 8
    check RD_DEPOSIT_FRAME_SCALE ==
      float(1 + FIELD_STEPS_PER_REFERENCE_FRAME) / float(RD_DEPOSIT_STEP_REFERENCE)

  test "the substep count keeps the field ping-pong chain closed":
    # fieldResolve is itself one ping-pong stage (it reads the trail texture and
    # writes the front), so a frame performs 1 + FIELD_STEPS_PER_REFERENCE_FRAME
    # texture swaps; that total must be even for the live field to land on the
    # texture the next frame's resolve reads and the renderer samples. An even
    # FIELD_STEPS_PER_REFERENCE_FRAME silently discards the last substep every
    # frame.
    check FIELD_STEPS_PER_REFERENCE_FRAME mod 2 == 1

  test "the deposit fold is invariant per field step under the substep knob":
    # Deposits fold once per frame while the reaction runs 1 +
    # FIELD_STEPS_PER_REFERENCE_FRAME steps, so without the frame scale a lower
    # substep count delivers more deposit per unit of field time: unscaled at 3
    # substeps a scattered mask ignited on frame 6, the critical radius fell
    # from 5 to 3, and the single-cell negative control lit the field. Equal
    # field steps at equal per-step deposit must land near the same field
    # whatever the frame granularity; nearness is bounded rather than exact
    # because the fold arrives every 4 steps in one variant and every 8 in the
    # other.
    let mask = clusteredDepositMask(RD_DEPOSIT_SPLAT_RADIUS, dpGaussian)
    let seed = flatSeed()
    # 12 frames x 8 steps and 24 frames x 4 steps are the same 96 field steps.
    let reference = evolve(seed.a, seed.b, 12, RD_DEFAULT_DEPOSIT,
      mask = mask, substeps = 7, depositScale = 8.0 / 8.0)
    let halved = evolve(seed.a, seed.b, 24, RD_DEFAULT_DEPOSIT,
      mask = mask, substeps = 3, depositScale = 4.0 / 8.0)
    check (reference.aliveFraction > 0.0) == (halved.aliveFraction > 0.0)
    check abs(reference.maxB - halved.maxB) < 0.05
    check abs(reference.aliveFraction - halved.aliveFraction) < 0.05
    # The unscaled fold fails at the ignition threshold, not in peak amplitude:
    # without the scale a scattered deposit ignites at 3 substeps, dissolving
    # the coherence requirement, while the scaled fold keeps the scatter dead as
    # the reference does.
    let scattered = evolve(seed.a, seed.b, 24, RD_DEPOSIT_MAX,
      mask = depositMask(), substeps = 3, depositScale = 1.0)
    let scatteredScaled = evolve(seed.a, seed.b, 24, RD_DEPOSIT_MAX,
      mask = depositMask(), substeps = 3, depositScale = 4.0 / 8.0)
    check scattered.aliveFraction > 0.0
    check scatteredScaled.aliveFraction == 0.0

  test "the deposit rate per field step is held across the step count":
    # RD_DEPOSIT_STEP_REFERENCE is the step count every deposit constant here
    # was measured at; buying pattern speed must not change what it takes to
    # ignite, so the per-frame fold is renormalized by the step count.
    for steps in [1, 3, 7, 15, 71]:
      let perFieldStep = depositFrameScale(steps) / float(1 + steps)
      check abs(perFieldStep - 1.0 / float(RD_DEPOSIT_STEP_REFERENCE)) < 1e-12

  test "the shipped constant is the shipped step count's scale":
    check depositFrameScale(FIELD_STEPS_PER_REFERENCE_FRAME) == RD_DEPOSIT_FRAME_SCALE

  test "the Pearson defaults sit in the classic self-replicating-spots regime":
    # Pearson 1993 (https://www.science.org/doi/10.1126/science.261.5118.189):
    # the (F, k) parameter map's "spots that divide" region sits roughly at
    # F in [0.01, 0.04], k in [0.05, 0.065].
    check RD_DEFAULT_FEED > 0.01
    check RD_DEFAULT_FEED < 0.04
    check RD_DEFAULT_KILL > 0.05
    check RD_DEFAULT_KILL < 0.065

  test "particle-field coupling defaults sit inside their slider ranges":
    # RD_DEFAULT_DEPOSIT is the inhibitor concentration each particle folds into
    # its field cell per frame (field-deposit.wgsl), a perturbation on an
    # already-ignited field. RD_DEFAULT_FIELD_FORCE converts the sampled
    # gradient into a velocity impulse (field-force.wgsl); zero decouples
    # particles from the field. Both are live sliders, so both defaults must
    # land inside their slider's range.
    check RD_DEFAULT_DEPOSIT >= RD_DEPOSIT_MIN
    check RD_DEFAULT_DEPOSIT <= RD_DEPOSIT_MAX
    check RD_DEFAULT_FIELD_FORCE >= RD_FIELD_FORCE_MIN
    check RD_DEFAULT_FIELD_FORCE <= RD_FIELD_FORCE_MAX


# Gray-Scott's pattern wavelength scales as sqrt(diffusion) in cells and a cell
# covers worldExtent/fieldExtent of the world; their product is the only thing
# the eye sees, so either lever moves it and neither is meaningful alone. A
# 512x512 field over a 16:9 world made cells 7.5 x 4.22 world units, so every
# spot, round in cells because the Laplacian is isotropic, rendered as an
# ellipse 1.78x wider than tall.

suite "The Field Draws A Small Pattern On Square Cells":
  const CONFIG_FILE = "src" / "world" / "config.nim"

  # The 10x claim is a comparison, so the baseline geometry before the shrink is
  # written down.
  const LEGACY_FIELD_W = 512.0
  const LEGACY_DIFFUSION_A = 1.0

  proc worldExtent(name: string): float =
    ## field_core is pure and cannot import config.nim (it carries FFI pragmas),
    ## so the link between the world's aspect and the field's is checked from
    ## source.
    result = -1.0
    if not fileExists(CONFIG_FILE): return
    for line in readFile(CONFIG_FILE).splitLines():
      if line.startsWith("let " & name & "*"):
        return parseFloat(line.rsplit('=', 1)[1].strip())

  test "the config source is where this suite says it is":
    # Without this the reads below return -1 from the wrong working directory
    # and every comparison against them passes vacuously.
    check fileExists(CONFIG_FILE)
    check worldExtent("WORLD_W") > 0.0
    check worldExtent("WORLD_H") > 0.0

  test "the field grid holds the aspect of the world it covers":
    # Field cells are square in world units: field-deposit.wgsl maps the whole
    # world rect onto FIELD_W x FIELD_H, so any aspect mismatch stretches every
    # pattern by exactly that mismatch.
    check abs(FIELD_W.float / FIELD_H.float - FIELD_WORLD_ASPECT) < 1e-9

  test "the world config still holds the aspect the field is sized against":
    # Changing WORLD_W or WORLD_H without FIELD_WORLD_ASPECT would silently
    # bring the stretch back.
    check abs(worldExtent("WORLD_W") / worldExtent("WORLD_H") -
      FIELD_WORLD_ASPECT) < 1e-9

  test "a field cell is square in world units":
    let cellW = worldExtent("WORLD_W") / FIELD_W.float
    let cellH = worldExtent("WORLD_H") / FIELD_H.float
    check abs(cellW - cellH) < 1e-9

  test "the pattern shrinks by exactly the factor the shrink knob names":
    # FIELD_PATTERN_SHRINK is documented as a multiple of LEGACY_FIELD_W's
    # 512-cell square field, so it has to be that multiple; turn it and the
    # pattern follows, in both directions.
    let worldW = worldExtent("WORLD_W")
    let legacy = patternDiameterWorld(LEGACY_DIFFUSION_A, LEGACY_FIELD_W, worldW)
    let shipped = patternDiameterWorld(RD_DIFFUSION_A, FIELD_W.float, worldW)
    check abs(legacy / shipped - FIELD_PATTERN_SHRINK.float) < 1e-9

  test "the field force divides by the same knob the grid multiplies by":
    # RD_DEFAULT_FIELD_FORCE has a unit mismatch: the gradient is per cell and
    # the impulse lands in world units, so a finer grid strengthens a fixed
    # number by exactly the shrink; deriving both from one constant keeps a
    # particle's response to the pattern fixed as the knob turns.
    check RD_DEFAULT_FIELD_FORCE * FIELD_PATTERN_SHRINK.float == 30.0
    check RD_FIELD_FORCE_MAX == RD_DEFAULT_FIELD_FORCE * 5.0
    # A field seeded with RD_SEED_BLOB_RADIUS (24 cells) alone does not ignite.
    # Measured on the shipped 2048x1152 grid, RD_SEED_BLOB_COUNT=48, feed=0.030,
    # kill=0.062, no particle deposit: 1.776% of cells start above
    # FIELD_ALIVE_THRESHOLD and none is live by frame 50 of 200. Particle
    # deposit folds chemical in each frame through a route this measurement
    # excludes, so it does not settle whether the shipped world ignites.
    check RD_SEED_BLOB_RADIUS / FIELD_PATTERN_SHRINK.float == 6.0

  test "the shrink comes from the cell size and not from the chemistry":
    # Gray-Scott's dynamics live in cell space, so every ignition threshold,
    # regime coordinate and collapse bound this file measures stays valid only
    # while the diffusion rates do; the whole shrink is the cell getting
    # smaller.
    check RD_DIFFUSION_A == 1.0
    check RD_DIFFUSION_B == 0.5
    check patternDiameterCells(RD_DIFFUSION_A) ==
      RD_DIAMETER_CELLS_AT_UNIT_DIFFUSION

  test "the pattern stays wide enough for the grid to resolve it":
    # The floor the other lever would run into. Measured (128x128 torus, Pearson
    # defaults, 6000 steps): diameter tracks sqrt(diffusion) down to scale 0.25
    # (4.47 cells) and holds at 0.16 (3.71), then collapses: at 0.09 coverage
    # falls from 0.22 to 0.03 and by 0.04 every surviving component is a single
    # cell.
    check patternDiameterCells(RD_DIFFUSION_A) >= RD_MIN_RESOLVED_DIAMETER_CELLS

  test "the diffusion rates scale the pattern at every band step":
    for scale in PATTERN_SCALE_STEPS:
      let rates = rdDiffusionRates(scale)
      checkpoint("pattern scale " & $scale)
      check rates.inhibitor / rates.activator == 0.5
      check patternDiameterCells(rates.activator) ==
        patternDiameterCells(RD_DIFFUSION_A * scale)

  test "the inhibitor diffuses at half the activator's rate":
    # The ratio is what makes the system form Turing patterns rather than smooth
    # itself flat.
    check abs(RD_DIFFUSION_B / RD_DIFFUSION_A - 0.5) < 1e-12

  test "the activator channel sits on the explicit-Euler stability boundary":
    # The 9-point stencil carries center weight -1, so the worst-mode
    # amplification reaches the unit circle exactly at diffusionA * deltaT == 1;
    # the activator runs on that line, so the field has no margin against excess
    # injection, which is why RD_DEPOSIT_CELL_MAX exists.
    check RD_DIFFUSION_A * RD_DELTA_T <= 1.0
    check RD_DIFFUSION_B * RD_DELTA_T < 1.0


suite "Reaction-Diffusion Seed Field":
  test "the seed hash places every blob center inside the field":
    # field-seed.wgsl mirrors rdSeedBlobCenter with the same integer hash; a
    # center outside the texture would silently drop a blob on the GPU.
    for nonce in [0'u32, 1'u32, 7'u32, 4294967295'u32]:
      for blobIndex in 0 ..< RD_SEED_BLOB_COUNT:
        let center = rdSeedBlobCenter(blobIndex, nonce, FIELD_W, FIELD_H)
        check center.x >= 0
        check center.x < FIELD_W
        check center.y >= 0
        check center.y < FIELD_H

  test "the seed is deterministic in the nonce and moves the pattern when it changes":
    # The same nonce must reproduce the same field (so the Nim oracle and the
    # WGSL mirror can be compared) and a different nonce a different one (so
    # Reset gives a new pattern).
    let firstCell = rdSeedCell(10, 10, 3'u32, FIELD_W, FIELD_H,
      RD_SEED_BLOB_COUNT, RD_SEED_BLOB_RADIUS)
    let repeatCell = rdSeedCell(10, 10, 3'u32, FIELD_W, FIELD_H,
      RD_SEED_BLOB_COUNT, RD_SEED_BLOB_RADIUS)
    check firstCell == repeatCell
    var anyCenterMoved = false
    for blobIndex in 0 ..< RD_SEED_BLOB_COUNT:
      if rdSeedBlobCenter(blobIndex, 3'u32, FIELD_W, FIELD_H) !=
          rdSeedBlobCenter(blobIndex, 4'u32, FIELD_W, FIELD_H):
        anyCenterMoved = true
    check anyCenterMoved

  test "overlapping blobs never stack past the core values":
    # RdSeedCell takes the max over blobs rather than the sum, so a cell covered
    # by several blobs saturates at the core; sampled over the whole shipped
    # field at the shipped blob count, the configuration most likely to overlap.
    var minActivator = 2.0
    var maxInhibitor = 0.0
    for y in countup(0, FIELD_H - 1, 4):
      for x in countup(0, FIELD_W - 1, 4):
        let cell = rdSeedCell(x, y, 1'u32, FIELD_W, FIELD_H,
          RD_SEED_BLOB_COUNT, RD_SEED_BLOB_RADIUS)
        if cell.activator < minActivator: minActivator = cell.activator
        if cell.inhibitor > maxInhibitor: maxInhibitor = cell.inhibitor
    check minActivator >= RD_SEED_CORE_ACTIVATOR - EPSILON
    check maxInhibitor <= RD_SEED_CORE_INHIBITOR + EPSILON

  test "a cell far from every blob keeps the untouched background state":
    # Outside the blobs the seed must leave the trivial (activator=1,
    # inhibitor=0) background: a nonzero background would make the whole field
    # react.
    var backgroundCells = 0
    for y in countup(0, FIELD_H - 1, 8):
      for x in countup(0, FIELD_W - 1, 8):
        let cell = rdSeedCell(x, y, 1'u32, FIELD_W, FIELD_H,
          RD_SEED_BLOB_COUNT, RD_SEED_BLOB_RADIUS)
        if cell.inhibitor == 0.0:
          inc backgroundCells
          check abs(cell.activator - 1.0) < EPSILON
    check backgroundCells > 0


# RD_DEPOSIT_MAX bounds what one particle lays down per frame; the stability
# argument that cites it is about the value in a cell, the same number only
# while particles are spread out. Nothing bounds the sum, so any input that
# gathers a crowd into one place, a held mouse most directly, drives a cell's
# inhibitor without limit, past the range explicit Euler integrates stably, into
# a grid-scale oscillation that fills the screen. resolveCellDeposit is the
# bound, applied where the unbounded external input enters; the dynamics
# self-limit, and clamping their state would clip excursions a living pattern
# makes on its own.

suite "A Cell's Per-Frame Deposit Is Bounded":

  const UNBOUNDED_DEPOSIT = 1000.0

  test "an ordinary deposit folds uncapped, at the frame scale":
    # The bound must be invisible in normal play: a spread-out population puts a
    # small fraction of one particle's deposit into any cell, so the ceiling
    # sits orders of magnitude above what a cell normally receives. The fold
    # applies RD_DEPOSIT_FRAME_SCALE to everything that arrives: deposit per
    # field step, not per frame, is the conserved quantity.
    check resolveCellDeposit(0.0, 0.001) == RD_DEPOSIT_FRAME_SCALE * 0.001
    check resolveCellDeposit(0.3, 0.01) == 0.3 + RD_DEPOSIT_FRAME_SCALE * 0.01
    # At an explicit scale of one the raw arithmetic is the identity the
    # pre-scale fold shipped.
    check resolveCellDeposit(0.0, 0.001, scale = 1.0) == 0.001
    check resolveCellDeposit(0.3, 0.01, scale = 1.0) == 0.31

  test "the ceiling exceeds what a dense legitimate crowd deposits":
    let onePartcleAtMax = RD_DEPOSIT_MAX *
      depositSplatWeight(0.0, RD_DEPOSIT_SPLAT_RADIUS) /
      depositSplatNormalization(RD_DEPOSIT_SPLAT_RADIUS)
    check RD_DEPOSIT_CELL_MAX > onePartcleAtMax * 40.0

  test "an unbounded deposit saturates at the scaled ceiling":
    # The cap applies before the scale, so the effective per-frame injection
    # bound moves with the substep count and the measured stability margin holds
    # in field time.
    check resolveCellDeposit(0.0, 1000.0) ==
      RD_DEPOSIT_FRAME_SCALE * RD_DEPOSIT_CELL_MAX
    check resolveCellDeposit(0.2, 1000.0) ==
      0.2 + RD_DEPOSIT_FRAME_SCALE * RD_DEPOSIT_CELL_MAX

  test "the inhibitor never goes negative however many eroders stack on one cell":
    # RD_DEPOSIT_CELL_MAX bounds excess from above only (min() is a no-op on a
    # deposit already below it), so full-erosion secretion (SECRETION_MIN) has
    # no counterpart holding the fold above zero. A crowd of eroders sharing one
    # empty cell (inhibitor 0.0) exposes it: each contributes its own-cell splat
    # fraction of RD_DEPOSIT_MAX at SECRETION_MIN. Measured unfloored: 20
    # eroders reach B = -0.047, 100 reach B = -0.23. The reaction term A*B^2
    # does not distinguish sign, so a negative B erodes activator the way a
    # positive one would spend it.
    let onePartcleAtMax = RD_DEPOSIT_MAX * SECRETION_MIN *
      depositSplatWeight(0.0, RD_DEPOSIT_SPLAT_RADIUS) /
      depositSplatNormalization(RD_DEPOSIT_SPLAT_RADIUS)
    check resolveCellDeposit(0.0, onePartcleAtMax * 20.0) >= 0.0
    check resolveCellDeposit(0.0, onePartcleAtMax * 100.0) >= 0.0

  # A held mouse, as the field sees it: a block of cells receives an unbounded
  # deposit every frame while the substeps run; `bounded` selects the shipped
  # path against the raw addition, so the two tests differ in exactly the one
  # thing under test.
  proc heldMouseWorst(bounded: bool, frames: int): float =
    const gridW = 32
    const gridH = 32
    var activator: array[gridH, array[gridW, float]]
    var inhibitor: array[gridH, array[gridW, float]]
    for y in 0 ..< gridH:
      for x in 0 ..< gridW:
        activator[y][x] = 1.0
        inhibitor[y][x] = 0.0
    for frame in 0 ..< frames:
      for dy in -3 .. 3:
        for dx in -3 .. 3:
          let yy = fieldWrap(gridH div 2 + dy, gridH)
          let xx = fieldWrap(gridW div 2 + dx, gridW)
          inhibitor[yy][xx] =
            if bounded: resolveCellDeposit(inhibitor[yy][xx], UNBOUNDED_DEPOSIT)
            else: inhibitor[yy][xx] + UNBOUNDED_DEPOSIT
      for substep in 0 ..< FIELD_STEPS_PER_REFERENCE_FRAME:
        var nextA = activator
        var nextB = inhibitor
        for y in 0 ..< gridH:
          for x in 0 ..< gridW:
            let n = fieldWrap(y - 1, gridH)
            let s = fieldWrap(y + 1, gridH)
            let e = fieldWrap(x + 1, gridW)
            let w = fieldWrap(x - 1, gridW)
            let lapA = laplacian9(activator[y][x],
              activator[n][x], activator[s][x], activator[y][e], activator[y][w],
              activator[n][e], activator[n][w], activator[s][e], activator[s][w])
            let lapB = laplacian9(inhibitor[y][x],
              inhibitor[n][x], inhibitor[s][x], inhibitor[y][e], inhibitor[y][w],
              inhibitor[n][e], inhibitor[n][w], inhibitor[s][e], inhibitor[s][w])
            let stepped = grayScottStep(activator[y][x], inhibitor[y][x],
              lapA, lapB, RD_DIFFUSION_A, RD_DIFFUSION_B,
              RD_FEED_MIN, RD_KILL_MIN, RD_DELTA_T)
            nextA[y][x] = stepped.activator
            nextB[y][x] = stepped.inhibitor
        activator = nextA
        inhibitor = nextB
        for y in 0 ..< gridH:
          for x in 0 ..< gridW:
            result = max(result, max(abs(activator[y][x]), abs(inhibitor[y][x])))
        if result.classify in {fcNan, fcInf, fcNegInf} or result > 1.0e6:
          return result

  proc heldBlockStaysFinite(cap, patternScale, feed, kill: float,
      halfSide: int): bool =
    let seed = blobSeed(1'u32)
    var fieldA = seed.a
    var fieldB = seed.b
    var scratchA, scratchB: HarnessField
    let center = HARNESS_GRID div 2
    for _ in 0 ..< 400:
      for y in center - halfSide .. center + halfSide:
        for x in center - halfSide .. center + halfSide:
          fieldB[y][x] = resolveCellDeposit(fieldB[y][x], UNBOUNDED_DEPOSIT,
            cap = cap)
      advanceFrame(fieldA, fieldB, scratchA, scratchB, default(HarnessField),
        0.0, feed, kill, patternScale = patternScale)
    for y in 0 ..< HARNESS_GRID:
      for x in 0 ..< HARNESS_GRID:
        if fieldB[y][x].classify in {fcNan, fcInf, fcNegInf} or
            abs(fieldB[y][x]) > 1.0e6:
          return false
    true

  test "twice the ceiling still holds a living pattern finite at every step":
    # The cap sits at most half the largest measured stable cap, so twice it
    # must stay finite. Largest measured stable cap (10x10 feed/kill grid, 3x3
    # and 21x21 blocks): 0.20 at scale 1 (0.25 diverges at feed 0.010, kill
    # 0.040), 0.30 at 0.5, at least 0.40 at 0.25. Checked at the climate corners
    # and the Pearson defaults.
    for scale in PATTERN_SCALE_STEPS:
      for (feed, kill) in [(RD_FEED_MIN, RD_KILL_MIN), (RD_FEED_MIN, RD_KILL_MAX),
          (RD_FEED_MAX, RD_KILL_MIN), (RD_FEED_MAX, RD_KILL_MAX),
          (RD_DEFAULT_FEED, RD_DEFAULT_KILL)]:
        for halfSide in [1, 10]:
          checkpoint("pattern scale " & $scale & " feed " & $feed & " kill " &
            $kill & " block " & $(2 * halfSide + 1))
          check heldBlockStaysFinite(2.0 * RD_DEPOSIT_CELL_MAX, scale, feed,
            kill, halfSide)

  test "the ceiling holds the field finite under a mouse held forever":
    # Checked at the feed and kill minimums, the corner that goes first because
    # nothing there removes what the deposit adds.
    let worst = heldMouseWorst(bounded = true, frames = 120)
    check worst.classify notin {fcNan, fcInf, fcNegInf}
    check worst < 2.0

  test "without the ceiling the same held mouse diverges":
    # Identical in every respect but the bound, so a passing pair states that
    # the bound holds the field finite rather than the scenario being too gentle
    # to break anything.
    let worst = heldMouseWorst(bounded = false, frames = 120)
    check worst > 1.0e6 or worst.classify in {fcNan, fcInf, fcNegInf}

suite "The Field Force Carries No Time Factor":
  # field-force.wgsl hands integrate the slider's scale times the gradient, an
  # impulse per reference frame, and integrate applies the substep's frame
  # factor once to the summed delta; these hold the field's impulse to the
  # slider's value alone and the frame's response to that single decode.

  test "the field impulse is the slider's scale times the gradient":
    for scale in [0.0, RD_DEFAULT_FIELD_FORCE, RD_FIELD_FORCE_MAX]:
      check speciesTropismForce(0.08, scale, -1.0) == -0.08 * scale

  test "a frame split into substeps decodes to one frame's field impulse":
    # The field force runs once per substep with the same per-reference-frame
    # word, so n decodes at dt/n must sum to the one decode at dt.
    let fixedScale = 65536'f32
    let word = encodeVelocityDelta(
      speciesTropismForce(0.08, RD_DEFAULT_FIELD_FORCE, -1.0).float32,
      fixedScale)
    let dt = 2.0 * FRAME_DT_REFERENCE
    let whole = decodeVelocityDelta(word, 1'f32 / fixedScale,
      frameFactor(dt).float32)
    for substeps in [1, 2, 3]:
      let part = decodeVelocityDelta(word, 1'f32 / fixedScale,
        frameFactor(dt / substeps.float).float32)
      checkpoint("substeps " & $substeps)
      check abs(part * substeps.float32 - whole) < 1e-5 * abs(whole)

suite "The Field Clock Owes Steps From World Time":
  # The chemistry lives in field steps, not seconds, so the clock reaches it
  # only by owing FIELD_STEPS_PER_REFERENCE_FRAME steps per reference frame of
  # world time, carried across rendered frames.

  test "The Field Runs Seven Steps Per Reference Frame On Any Display":
    proc totalSteps(ff: float, frames: int): int =
      var clock: FieldClock
      for _ in 0 ..< frames:
        let (steps, next) = advanceFieldClock(clock, ff)
        result += steps.count
        clock = next
    let atFf1 = totalSteps(1.0, 600)
    let atFf042 = totalSteps(0.42, 1429)
    checkpoint("ff 1: " & $atFf1 & ", ff 0.42: " & $atFf042)
    check abs(atFf1 - 4200) <= 2
    check abs(atFf042 - 4200) <= 2

  test "Every Field Step Count Is Odd And Within Its Bounds":
    var rng = initRand(9001)
    for trial in 0 ..< 500:
      var clock: FieldClock
      for frame in 0 ..< 20:
        let ff = rng.rand(0.0 .. 30.0)
        let (steps, next) = advanceFieldClock(clock, ff)
        checkpoint("trial " & $trial & " frame " & $frame & " ff " & $ff &
          " steps " & $steps.count & " carry " & $next.carry)
        check steps.count mod 2 == 1
        check steps.count >= 1
        check steps.count <= FIELD_STEPS_CEILING
        check next.carry >= -1.0
        check next.carry < 2.0
        clock = next

  test "A Held Frame Drops The Field Steps Past The Ceiling":
    let (steps, next) = advanceFieldClock(FieldClock(), 30.0)
    check steps.count == FIELD_STEPS_CEILING
    check next.carry <= 1.0

