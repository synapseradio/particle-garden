# The analytic mirror rd-step.wgsl is written against (sph_core.nim and
# physics_core.nim play the same role for the SPH and species force math). The
# field itself, activator and inhibitor, lives only on the GPU as a storage
# texture; these functions take one cell's neighborhood as nine scalars and
# return the next step's two.

import std/math

const
  FIELD_WORLD_ASPECT* = 16.0 / 9.0
    ## The aspect of the world the field covers, src/world/config.nim's WORLD_W
    ## over WORLD_H. Stated here because field_core is pure and cannot import
    ## config.nim; tests/test_field_core.nim checks the two agree.
  FIELD_PATTERN_SHRINK* = 4
    ## The one knob for how big the pattern draws: the grid, RD_DEFAULT_FIELD_FORCE,
    ## RD_FIELD_FORCE_MAX in config_ranges and RD_SEED_BLOB_RADIUS derive from
    ## it. Reads as a multiple of a 512-cell square field: at 1 a spot draws that
    ## width, at 4 a quarter of it. Raising it costs memory and bandwidth
    ## quadratically and nothing else, since the chemistry lives in cell space
    ## (RD_DIFFUSION_A says what happens when something moves the chemistry).
  FIELD_W* = 512 * FIELD_PATTERN_SHRINK
    ## Storage-texture width; its own grid, not derived from the spatial hash the particle passes use.
  FIELD_H* = 288 * FIELD_PATTERN_SHRINK
    ## Storage-texture height. FIELD_W:FIELD_H holds FIELD_WORLD_ASPECT so a cell
    ## is square in world units: field-deposit.wgsl maps the whole world rect
    ## onto FIELD_W x FIELD_H, and a square 512x512 grid over a 16:9 world would
    ## give cells 7.5 by 4.22 units, so every spot, the 9-point Laplacian being
    ## isotropic in cells, would come out an ellipse 1.78x wider than tall.
    ## Resolution is the only safe lever for pattern size: Gray-Scott's dynamics
    ## live in cell space, so shrinking the cell shrinks what the eye sees and
    ## changes no chemistry; every ignition threshold, regime coordinate and
    ## collapse bound in this file is measured in cells. Cost at the shipped
    ## shrink of 4: 2.36M cells in two rgba16float ping-pong textures (~19 MB
    ## each) plus one i32 deposit buffer (~9 MB); a frame runs 1 + its field-step
    ## count passes over all of it, so FIELD_STEPS_PER_REFERENCE_FRAME is the
    ## lever if the field pass costs too much, trading evolution speed for
    ## bandwidth.

const
  RD_DIFFUSION_A* = 1.0
    ## Activator diffusion rate Da, the reference rate 1.0. These rates are not a
    ## tuning knob for pattern size, though the sqrt law in patternDiameterCells
    ## makes them look like one: Pearson's (F, k) phase map, which RD_REGIMES
    ## cites and the feed and kill ranges are drawn against, is drawn at these
    ## rates. Measured at Da=0.25, a floored regime settled 2.5x further from its
    ## own unforced morphology than from a different regime's, scattered deposits
    ## ignited without the coherence the shipped rate requires, and the
    ## chemotactic collapse the safety bound is measured against stopped
    ## reproducing. Pattern size is set by FIELD_W/FIELD_H, which leaves the
    ## chemistry in cell space untouched.
    ## covers and leaves the chemistry in cell space untouched.
  RD_DIFFUSION_B* = 0.5
    ## Inhibitor diffusion rate Db, half the activator's: the ratio that produces
    ## Turing-pattern instability rather than a field that smooths itself flat.
    ## that smooths itself flat.
  RD_DELTA_T* = 1.0
    ## Per-substep timestep. Gray-Scott's explicit-Euler update is stable at dt=1
    ## for these rates because the Laplacian is the normalized (center weight -1)
    ## 9-point stencil, laplacian9, whose worst-mode amplification factor reaches
    ## the unit circle exactly at Da*dt == 1, so the activator channel runs on
    ## that boundary. The -4-center 5-point form would need dt <= 0.25.
    ## -4-center 5-point form would need dt <= 0.25 at these rates.
  FIELD_STEPS_PER_REFERENCE_FRAME* = 7
    ## Reaction-diffusion substeps owed per reference frame of world time
    ## (`advanceFieldClock`); the pattern evolves slowly, so several steps buy
    ## visible motion without lowering dt. Not a free performance lever: deposits
    ## fold once per rendered frame, so lowering this raises the deposit rate per
    ## unit of field time and dissolves the coherence requirement on ignition
    ## (measured unscaled at 3: a scattered deposit ignites on frame 6, the
    ## critical splat radius falls from 5 to 3, and the single-cell negative
    ## control lights the field). RD_DEPOSIT_FRAME_SCALE holds the deposit rate
    ## per field step invariant under a frame's actual count, which is what makes
    ## this a speed lever.
    ## speed lever at all.
  RD_DEPOSIT_STEP_REFERENCE* = 8
    ## Field steps per frame, 1 + FIELD_STEPS_PER_REFERENCE_FRAME, at which every
    ## deposit constant in this file is picked by ear and checked: the splat
    ## radius, the cell cap, the collapse bounds and the regime deposit floors.
    ## The fold scales against it so those runs stay valid at any step count;
    ## re-picking the deposit constants is the only reason to change it.
  RD_REFERENCE_TIME_SCALE* = 0.5
    ## The Time Scale at which a 60 Hz frame spans one reference frame, the
    ## shipped default in world/simulation_state.nim, which
    ## tests/test_field_core.nim ties this to; stated here because field_core is
    ## pure and cannot import the state record.

  RD_DEPOSIT_FRAME_SCALE* =
    float(1 + FIELD_STEPS_PER_REFERENCE_FRAME) / float(RD_DEPOSIT_STEP_REFERENCE)
    ## The deposit fold's scale at the reference step count: exactly 1.0.
    ## depositFrameScale(steps) is the general form.
  RD_DEFAULT_FEED* = 0.030
    ## Feed rate F. With RD_DEFAULT_KILL this sits in Pearson's
    ## self-replicating-spots regime.
  RD_DEFAULT_KILL* = 0.062
  RD_DEFAULT_DEPOSIT* = 0.02
    ## Default inhibitor concentration each particle folds into the field per
    ## frame; field-deposit.wgsl splats it (fixed-point) across the cells within
    ## RD_DEPOSIT_SPLAT_RADIUS and field-resolve.wgsl adds the decoded sum onto
    ## the inhibitor channel. Spread over a splat radius this magnitude ignites
    ## the field from a colony; in one isolated cell it cannot, since diffusion
    ## strips an isolated peak of Db*B per substep, so no usable deposit lifts a
    ## single-cell perturbation off the trivial (activator=1, inhibitor=0) fixed
    ## point: coherence, not magnitude, crosses the threshold. 0.02 is picked by
    ## ear: on a 64x64 grid at the Pearson defaults, seeded, deposit folded once
    ## per frame ahead of FIELD_STEPS_PER_REFERENCE_FRAME substeps, the pattern
    ## survives largely intact; from ~0.15 the field floods into a uniform bath;
    ## at ~0.30 it diverges. RD_DEPOSIT_MAX in config_ranges sits well below the
    ## flood point because the feed/kill sliders can weaken the depletion that
    ## opposes the deposit.
  RD_DEFAULT_FIELD_FORCE* = 30.0 / float(FIELD_PATTERN_SHRINK)
    ## Default conversion from the sampled field gradient to a per-frame velocity
    ## impulse: field-force.wgsl multiplies the central-difference inhibitor
    ## gradient by this and writes it to the velocity-delta buffer integrate.wgsl
    ## consumes. Divided by the shrink because the gradient is per cell while the
    ## impulse lands in world units: holding the number fixed while the cell
    ## shrinks would leave a particle moving the same distance per frame across a
    ## pattern that has itself shrunk, so its response to a feature would
    ## strengthen by exactly the shrink. What holds behaviour fixed is the
    ## product `cells crossed per frame = gradient * scale * FIELD_W /
    ## worldWidth`: 30 against the 512-cell field's 7.5 world units per cell is
    ## the same motion through the same pattern as 7.5 against 1.875. Every
    ## measurement in the chemotactic collapse suite is taken in cell space and
    ## rests on that identity; tests/test_field_core.nim derives its harness
    ## geometry from FIELD_W. At the gradients RD_INHIBITOR_GRADIENT_PEAK
    ## records, 30 against the original grid is roughly 1.5 velocity units per
    ## frame against a maxVelocity of 50.
  RD_INHIBITOR_GRADIENT_PEAK* = 0.0868
    ## The largest inhibitor gradient per cell the field presents to
    ## field-force.wgsl's central difference at diffusion scale 1. Picked by ear:
    ## a 128x128 torus settled at the Pearson defaults showed peak 0.0868, mean
    ## 0.0364. One regime only; other feed and kill points are unmeasured.

func depositFrameScale*(steps: int): float =
  ## Deposits fold once per rendered frame while the chemistry runs `steps`
  ## times, so the rate per field step is what the ignition measurements were
  ## taken against; scaling the fold by the step count holds it fixed, so buying
  ## pattern speed with Time Scale does not change what it takes to ignite.
  float(1 + steps) / float(RD_DEPOSIT_STEP_REFERENCE)

# The chemistry lives in field steps rather than seconds; Time Scale reaches it
# only by changing how many steps a frame runs. advanceFieldClock owes
# FIELD_STEPS_PER_REFERENCE_FRAME steps per reference frame of world time and
# carries the remainder to the next rendered frame, so a slow display and a fast
# one run the same total steps over the same world time.

const
  FIELD_STEPS_CEILING* = 71
    ## Steps a held frame may run, at most: the shipped Time Scale slider's
    ## fastest setting under the retired per-frame model (`7 * 5 / 0.5`, rounded
    ## to the nearest odd count), so the field's per-frame cost never exceeds what
    ## that setting shipped at. A frame that owes more drops the rest, as the
    ## 0.05s wall-clock cap drops time.

type
  FieldSteps* = object
    raw: int
      ## Always odd, 1 <= raw <= FIELD_STEPS_CEILING; reachable only through
      ## fieldSteps(), so an even or out-of-range count cannot reach the frame builder.

func fieldSteps*(count: int): FieldSteps =
  ## Panics outside its range: the parity the field's ping-pong chain closes on.
  doAssert count mod 2 == 1 and count in 1..FIELD_STEPS_CEILING
  FieldSteps(raw: count)

func count*(steps: FieldSteps): int =
  steps.raw

type
  FieldClock* = object
    carry*: float
      ## Field steps owed and not yet run, in [-1, 2); zero-initialized is a valid starting clock.

func advanceFieldClock*(clock: FieldClock, frameFactor: float):
    tuple[steps: FieldSteps, clock: FieldClock] =
  ## `frameFactor` is the whole frame's world time in reference frames. `owed`
  ## accumulates FIELD_STEPS_PER_REFERENCE_FRAME per reference frame; `steps`
  ## takes the largest odd count at or below it, clamped to [1,
  ## FIELD_STEPS_CEILING]. Below one owed step the floor of 1 runs the field
  ## ahead of world time rather than stalling it, and the carry clamps at -1 so
  ## that lead is never paid back; at the ceiling the carry clamps at 1, so a
  ## held frame drops the rest rather than owing it to later frames.
  let owed = clock.carry + float(FIELD_STEPS_PER_REFERENCE_FRAME) * frameFactor
  var raw = int(floor(owed))
  if raw mod 2 == 0: dec raw
  let bounded = clamp(raw, 1, FIELD_STEPS_CEILING)
  let residual = owed - float(bounded)
  let carry =
    if bounded == FIELD_STEPS_CEILING: min(residual, 1.0)
    else: max(residual, -1.0)
  (steps: fieldSteps(bounded), clock: FieldClock(carry: carry))

# Two levers set a spot's size on screen, and only their product is visible:
# Gray-Scott's wavelength in cells, which scales as sqrt(diffusion), and the
# world extent one cell covers. These functions state that product so a change
# to either lever can be checked against the other. No caller in src/: a
# reference oracle the native suite measures the shipped constants against.

const
  RD_DIAMETER_CELLS_AT_UNIT_DIFFUSION* = 9.30
    ## Mean spot diameter in cells at the conventional Da=1.0, Db=0.5. Picked by
    ## ear: a run on a 128x128 torus (Pearson defaults, 30 seeded blobs, 6000
    ## steps, components above half the peak inhibitor) showed diameter tracking
    ## sqrt(diffusion): 9.30 cells at scale 1.0, 6.55 at 0.5 (predicted 6.58),
    ## 4.47 at 0.25 (predicted 4.65), 3.71 at 0.16 (predicted 3.72).
  RD_MIN_RESOLVED_DIAMETER_CELLS* = 4.0
    ## Narrowest pattern the grid still carries as a pattern. Picked by ear:
    ## below scale 0.16 the sqrt law stops holding and the pattern dies rather
    ## than shrinking (at 0.09 coverage collapses from 0.22 to 0.03, and by 0.04
    ## every surviving component is a single cell); 4.0 sits above that cliff.

func patternDiameterCells*(diffusionA: float): float =
  ## Assumes Db/Da holds at 0.5. Turing wavelength goes as the square root of the
  ## diffusion coefficient, so quartering the rate halves the pattern.
  RD_DIAMETER_CELLS_AT_UNIT_DIFFUSION * sqrt(diffusionA)

func worldUnitsPerCell*(fieldExtent, worldExtent: float): float =
  ## field-deposit.wgsl maps the whole world rect onto the field.
  worldExtent / fieldExtent

func patternDiameterWorld*(diffusionA, fieldExtent, worldExtent: float): float =
  ## What the eye judges. Takes the field and world extents rather than reading
  ## FIELD_W, so the shipped geometry can be compared against another.
  patternDiameterCells(diffusionA) * worldUnitsPerCell(fieldExtent, worldExtent)

func rdDiffusionRates*(scale: float): tuple[activator, inhibitor: float] =
  (activator: RD_DIFFUSION_A * scale, inhibitor: RD_DIFFUSION_B * scale)

static:
  # Field cells must be square in world units: field-deposit.wgsl maps the whole
  # world rect onto FIELD_W x FIELD_H, so an aspect mismatch stretches every
  # pattern by exactly that mismatch.
  doAssert abs(FIELD_W.float / FIELD_H.float - FIELD_WORLD_ASPECT) < 1e-9

# A particle's deposit spreads over a disc because coherence is what escapes the
# trivial fixed point and a single cell has none.
# web/shaders/src/field/field-deposit.wgsl mirrors these two functions; the
# radius and normalization reach it as substituted constants, so the sides
# cannot disagree about kernel weight. The kernel is normalized: a particle
# contributes the same total deposit whatever the radius, so widening it cannot
# flood the field past the ceiling RD_DEPOSIT_MAX is picked against.

const
  RD_DEPOSIT_SPLAT_RADIUS* = 5.0
    ## Radius in field cells over which one particle's deposit spreads. Picked by
    ## ear: tests/test_field_core.nim, on a 64x64 grid from the flat trivial fixed
    ## point with deposit coverage matched to the scattered baseline, found the
    ## minimum igniting (radius, amplitude) at the Pearson defaults: Gaussian
    ## radius 5 at 0.02 ignites on frame 12; top-hat radius 8 at 0.02 on frame 9;
    ## radius 3 needs 0.04; radius 1 never ignites up to RD_DEPOSIT_MAX in 120
    ## frames. So 5 is the floor at the shipped deposit, and the Gaussian profile
    ## buys it: at radius 5 the top-hat does not ignite at 0.02, since flat
    ## spreading reaches a lower peak. The run uses uniform coverage, so it is a
    ## lower bound; a real colony concentrates deposits and ignites sooner. The
    ## splat costs one atomic per covered cell per particle, ~79 here versus ~201
    ## at radius 8; 5 is the smallest radius that ignited at the default deposit,
    ## the cheapest honest choice.
  RD_DEPOSIT_SPLAT_SIGMA_FRACTION* = 0.5
    ## Sigma as a fraction of the splat radius, so the width scales with any
    ## radius `depositSplatWeight` is handed.
  RD_DEPOSIT_SPLAT_SIGMA* = RD_DEPOSIT_SPLAT_RADIUS * RD_DEPOSIT_SPLAT_SIGMA_FRACTION
    ## Gaussian falloff width. Half the radius puts the truncation at 2 sigma,
    ## where the weight is ~13% of the peak: far enough out that the cut does not
    ## visibly square off the splat, close enough that the kernel stays compact.
  FIELD_ALIVE_THRESHOLD* = 0.15
    ## Inhibitor level above which a cell counts as alive: the single authority
    ## read by the pattern tests, the stepped probes and field-resolve.wgsl's
    ## census (substituted through shader_config).
  RD_DEPOSIT_CELL_MAX* = 0.10
    ## Most inhibitor one cell may take from particles in one frame.
    ## RD_DEPOSIT_MAX bounds one particle; this bounds their sum, the quantity the
    ## stability argument needs and nothing else limits: particles per cell has
    ## no ceiling, so any input that gathers a crowd into one place drives a cell
    ## without limit. At 0.02 it takes ~342 co-located particles to reach a
    ## diverging deposit and ~86 at RD_DEPOSIT_MAX, which a held mouse passes
    ## immediately. A run on a 64x64 grid, 100 feed/kill samples across the full
    ## slider ranges, a block of cells taking the cap every frame for 400 frames
    ## on a living pattern: cap 0.10 stable (peak inhibitor 0.637), cap 0.20
    ## stable (0.658), cap 0.25 with a 21x21 block diverges at feed 0.010, kill
    ## 0.040. 0.10 is picked by ear; tests/test_field_core.nim's "A Cell's
    ## Per-Frame Deposit Is Bounded" runs that block and checks the field stays
    ## finite. The stable boundary is not monotone near its edge: clamping the
    ## state instead held at 0.75 and failed at 0.72 and 0.80. Bounding the
    ## injection rather than the state leaves the reaction alone: a living
    ## pattern reaches 0.515 inhibitor in steady state and excursions above 0.7
    ## while igniting, all self-limiting, which a state ceiling would clip.

func resolveCellDeposit*(inhibitor, deposit: float,
    scale = RD_DEPOSIT_FRAME_SCALE, cap = RD_DEPOSIT_CELL_MAX): float =
  ## One cell's inhibitor after this frame's deposits land. Mirrors
  ## field-resolve.wgsl in order: cap the incoming deposit, scale it per field
  ## step, fold it onto the inhibitor, floor the fold at 0.0. The cap is on what
  ## arrives, never on what the reaction produces, so the dynamics keep every
  ## excursion. `scale` and `cap` exist for the invariance test and the cap's
  ## stability margin. The cap bounds excess only from above (min() against a
  ## negative deposit is a no-op), so the floor is needed: enough eroders sharing
  ## a cell drive the fold negative, and a negative inhibitor erodes activator
  ## through the reaction term (activator * inhibitor^2) the way a positive one
  ## would spend it.
  max(0.0, inhibitor + scale * min(deposit, cap))

func depositSplatWeight*(distance, radius: float): float =
  ## Gaussian out to the radius, zero beyond it; truncation keeps the
  ## covered-cell count finite and the shader's loop bounded.
  if distance > radius: return 0.0
  let sigma = radius * RD_DEPOSIT_SPLAT_SIGMA_FRACTION
  exp(-(distance * distance) / (2.0 * sigma * sigma))

func depositSplatNormalization*(radius: float): float =
  ## Total unnormalized weight the kernel places, summed over the same integer
  ## cell offsets the shader visits; dividing by it conserves a particle's total
  ## deposit across radii. Summed rather than integrated: the continuous
  ## Gaussian integral would disagree with the shader's discrete sum, more as the
  ## radius shrinks toward a cell.
  let extent = int(radius)
  for dy in -extent .. extent:
    for dx in -extent .. extent:
      result += depositSplatWeight(
        sqrt((dx * dx + dy * dy).float), radius)

# Each species couples to the field through two signed scalars: SECRETION scales
# what it deposits (positive builds inhibitor structure, negative erodes it),
# TROPISM scales the gradient force it feels (negative moves a particle down the
# inhibitor gradient, away from its own deposits; positive up). The directions
# are not symmetric: climbing a self-deposited gradient is a positive feedback
# loop, and the Keller-Segel chemotactic-collapse threshold chi*M > 8*pi applies
# to that sign alone (docs/research/chemotaxis-stability.md), which is why
# TROPISM_MAX in config_ranges is half of |TROPISM_MIN|.
# web/shaders/src/field/field-deposit.wgsl and field-force.wgsl mirror the two
# functions below; gpu_types.SpeciesChemistryLayout carries the values to them.

const
  SPECIES_CHEMISTRY_STRIDE* = 2
    ## Values per species in the CPU-side chemistry array: secretion, then
    ## tropism, interleaved for the UI to edit in place. The GPU packs two
    ## parallel channels (gpu_types.SpeciesChemistryLayout).
  SPECIES_SECRETION_SLOT* = 0
  SPECIES_TROPISM_SLOT* = 1
  RD_DEFAULT_SECRETION* = 1.0
    ## Full positive secretion: a species deposits exactly RD_DEFAULT_DEPOSIT.
    ## Every measurement behind RD_DEPOSIT_MAX and RD_DEPOSIT_SPLAT_RADIUS is
    ## taken here.
  RD_DEFAULT_TROPISM* = -1.0
    ## Full down-gradient response, the stabilizing sign: particles are pushed
    ## from their own deposits and spread across the pattern instead of piling
    ## onto one seed. The default sits at the bound because the bound is the safe
    ## end of an asymmetric range.

func speciesDeposit*(depositAmount, secretion: float): float =
  ## What one species folds into the field per frame before the splat kernel
  ## redistributes it; a negative secretion removes inhibitor. Mirrors
  ## field-deposit.wgsl.
  depositAmount * secretion

func speciesTropismForce*(gradient, fieldForceScale, tropism: float): float =
  ## One axis of the velocity impulse from the field gradient. Mirrors
  ## field-force.wgsl. The sign lives in `tropism`.
  gradient * fieldForceScale * tropism

# The render-pass clear (activator=1, inhibitor=0) is Gray-Scott's trivial fixed
# point for any feed/kill/dt, and per-cell noise cannot escape it: an isolated
# peak loses Db*B to diffusion every substep with no neighbors to replenish it.
# Only a spatially coherent perturbation ignites the system, which these blobs
# are. web/shaders/src/field/field-seed.wgsl mirrors rdSeedCell exactly,
# hand-maintained with no compile-time link, the same contract grayScottStep
# and rd-step.wgsl have. Blob centers are integers and the hash is pure 32-bit
# integer arithmetic so Nim's float64 and WGSL's f32 cannot disagree about where
# a blob is.

const
  RD_SEED_BLOB_COUNT* = 48
    ## Blobs the seed scatters across the field. Picked by ear for the shipped
    ## FIELD_W x FIELD_H: enough that spots fill the frame within seconds, few
    ## enough that the seed reads as scattered structure rather than a uniform bath.
  RD_SEED_BLOB_RADIUS* = 6.0 * float(FIELD_PATTERN_SHRINK)
    ## Blob radius in cells. The floor that matters is coherence: below ~2 cells
    ## diffusion erases the blob before it can react. Multiplied by the shrink so
    ## a spore holds the same world footprint at any field resolution.
  RD_SEED_CORE_ACTIVATOR* = 0.5
    ## Activator at a blob's core, depressed from the background 1.0:
    ## Gray-Scott spots are activator-depleted, inhibitor-rich regions.
  RD_SEED_CORE_INHIBITOR* = 0.25

func rdSeedHash*(value: uint32): uint32 =
  ## Pure 32-bit integer lowbias32 hash, so f32-only field-seed.wgsl places
  ## blobs at identical coordinates.
  var mixed = value
  mixed = mixed xor (mixed shr 16)
  mixed = mixed * 0x7feb352d'u32
  mixed = mixed xor (mixed shr 15)
  mixed = mixed * 0x846ca68b'u32
  mixed = mixed xor (mixed shr 16)
  mixed

func rdSeedBlobCenter*(blobIndex: int, nonce: uint32, width, height: int):
    tuple[x, y: int] =
  ## The nonce makes Reset produce a different pattern rather than the same again.
  let stream = rdSeedHash(uint32(blobIndex) * 2'u32 + 1'u32) xor
    rdSeedHash(nonce)
  (x: int(rdSeedHash(stream) mod uint32(width)),
   y: int(rdSeedHash(stream xor 0x9e3779b9'u32) mod uint32(height)))

func rdSeedCell*(x, y: int, nonce: uint32, width, height, blobCount: int,
    blobRadius: float): tuple[activator, inhibitor: float] =
  ## Seeded state of one cell: background (activator 1, inhibitor 0) blended
  ## toward the blob core by the strongest covering blob. Distances are toroidal.
  ## MAX over blobs, not sum, so overlaps saturate instead of stacking into the
  ## flooded regime.
  var coverage = 0.0
  for blobIndex in 0 ..< blobCount:
    let center = rdSeedBlobCenter(blobIndex, nonce, width, height)
    var dx = abs(x - center.x).float
    if dx > width.float * 0.5: dx = width.float - dx
    var dy = abs(y - center.y).float
    if dy > height.float * 0.5: dy = height.float - dy
    let distance = sqrt(dx * dx + dy * dy)
    let falloff = clamp((blobRadius - distance) / (blobRadius * 0.5), 0.0, 1.0)
    coverage = max(coverage, falloff)
  (activator: 1.0 + (RD_SEED_CORE_ACTIVATOR - 1.0) * coverage,
   inhibitor: RD_SEED_CORE_INHIBITOR * coverage)

func fieldWrap*(cell, dims: int): int =
  ## Floor-mod toroidal wrap; `(cell + dims) mod dims` survives only one span of
  ## negativity. web/shaders/modules/field_grid.wgsl mirrors it per axis.
  result = cell mod dims
  if result < 0:
    result += dims

func laplacian9*(center, north, south, east, west, ne, nw, se, sw: float):
    float =
  ## The normalized 9-point Laplacian: 0.2 per axis-neighbor, 0.05 per diagonal,
  ## -1 center.
  0.2 * (north + south + east + west) + 0.05 * (ne + nw + se + sw) - center

func grayScottStep*(activator, inhibitor, laplacianA, laplacianB,
    diffusionA, diffusionB, feed, kill, deltaT: float):
    tuple[activator, inhibitor: float] =
  ## One explicit-Euler Gray-Scott step for a cell, from its Laplacians:
  ##   reaction = activator * inhibitor^2
  ##   activator' = activator + dt*(Da*lapA - reaction + feed*(1-activator))
  ##   inhibitor' = inhibitor + dt*(Db*lapB + reaction - (feed+kill)*inhibitor)
  let reaction = activator * inhibitor * inhibitor
  let nextActivator = activator + deltaT * (
    diffusionA * laplacianA - reaction + feed * (1.0 - activator))
  let nextInhibitor = inhibitor + deltaT * (
    diffusionB * laplacianB + reaction - (feed + kill) * inhibitor)
  (activator: nextActivator, inhibitor: nextInhibitor)
