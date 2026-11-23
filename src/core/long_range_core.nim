# The analytic mirror of the five WGSL passes that carry the long-range
# coupling (lr-deposit, lr-fft-rows, lr-fft-cols, lr-kernel, lr-force): the
# transform, the wavenumber a bin stands for, the kernel, the charge assignment,
# the accumulator's fixed point, the species mix and the gradient sampler. The
# mirror is held by review alone: change a shader and the function here in the
# same diff, or the pair drifts silently (src/guarantees.nim, the
# reference-oracles entry).

import std/math
import memory_layout
from physics_core import FRAME_DT_REFERENCE

type
  LrComplex* = object
    ## One complex value of a spectrum. The GPU holds `vec2<f32>`; this module
    ## computes in f64, so any disagreement is the shader's precision.
    re*: float
    im*: float

func lrIsPowerOfTwo*(n: int): bool =
  n > 0 and (n and (n - 1)) == 0

func lrLineStages*(n: int): int =
  doAssert lrIsPowerOfTwo(n), "a radix-2 line length must be a power of two"
  var stages = 0
  var size = n
  while size > 1:
    size = size shr 1
    stages += 1
  stages

func lrTransformLine*(line: seq[LrComplex]; inverse: bool): seq[LrComplex] =
  ## Stockham autosort radix-2, in the shape lr-fft-rows.wgsl and
  ## lr-fft-cols.wgsl run it: a ping-pong of 2N entries where each stage reads
  ## one half and writes the other, so one barrier per stage suffices on the GPU.
  ## Neither direction normalizes: the 1/(W*H) a round trip owes is folded into
  ## the kernel, and normalizing here would apply it twice.
  let n = line.len
  doAssert lrIsPowerOfTwo(n), "a radix-2 line length must be a power of two"
  let stages = lrLineStages(n)
  let half = n div 2
  # The twiddle's sign is the only difference between the directions, so the two
  # WGSL entry points share one file.
  let dirSign = if inverse: 1.0 else: -1.0

  var pingPong = newSeq[LrComplex](2 * n)
  for i in 0 ..< n:
    pingPong[i] = line[i]

  var ns = 1
  for stage in 0 ..< stages:
    let readBase = if (stage and 1) == 1: n else: 0
    let writeBase = n - readBase
    for j in 0 ..< half:
      let k = j and (ns - 1)
      let ang = dirSign * PI * float(k) / float(ns)
      let twRe = cos(ang)
      let twIm = sin(ang)
      let v0 = pingPong[readBase + j]
      let v1 = pingPong[readBase + j + half]
      let wRe = v1.re * twRe - v1.im * twIm
      let wIm = v1.re * twIm + v1.im * twRe
      let dst = (j - k) * 2 + k
      pingPong[writeBase + dst] = LrComplex(re: v0.re + wRe, im: v0.im + wIm)
      pingPong[writeBase + dst + ns] =
        LrComplex(re: v0.re - wRe, im: v0.im - wIm)
    ns = ns * 2

  let finalBase = if (stages and 1) == 1: n else: 0
  result = newSeq[LrComplex](n)
  for i in 0 ..< n:
    result[i] = pingPong[finalBase + i]

const
  LR_SOFTENING_CELLS* = 1.5
    ## The kernel's Gaussian softening width, in cells of the live grid. It
    ## suppresses the grid's own scale and cloud-in-cell aliasing; at the shipped
    ## 512 x 256 that is about 12.7 world units, inside the neighbour sweep's
    ## reach of 10 to 150 (INTERACTION_RADIUS_MIN/MAX), so the long-range force
    ## adds to the species force there. That overlap is intended: the species
    ## force is an authored polynomial with no long-range tail to subtract, so no
    ## particle-particle particle-mesh split exists. Measured, held by "Softening
    ## Attenuates The Cell Scale": at this width the kernel at the grid's Nyquist
    ## wavenumber carries 9.2e-14 to 1.9e-17 of its value at the reach's
    ## wavenumber across the reach's range; dropping the softening leaves 7.1e-3
    ## to 1.6e-6, and reading it as world units 6.5e-3 to 1.5e-6, both failing
    ## that suite's 1e-9 bound.

func lrInverseReachSq*(reach: float): float =
  ## 1/lambda^2, the form the uniform carries so no shader divides.
  doAssert reach > 0.0, "a reach of zero has no inverse squared screening length"
  1.0 / (reach * reach)

func lrInverseCells*(gridW, gridH: int): float =
  ## The inverse transform's normalization, folded into the kernel where a multiply already happens.
  doAssert gridW > 0 and gridH > 0
  1.0 / (float(gridW) * float(gridH))

func lrSofteningWorld*(gridW, gridH: int; worldW, worldH: float): float =
  ## LR_SOFTENING_CELLS of the larger cell dimension: one scalar because a
  ## per-axis width would make the kernel anisotropic in world units, and the
  ## larger because a power-of-two grid over a 16:9 world has cells 12.5% taller
  ## than wide, and the coarser axis is the one whose aliasing needs suppressing.
  LR_SOFTENING_CELLS * max(worldW / float(gridW), worldH / float(gridH))

func lrCellArea*(gridW, gridH: int; worldW, worldH: float): float =
  (worldW / float(gridW)) * (worldH / float(gridH))

func lrPairUnit*(radius, onsetRatio, worldW, worldH: float): float =
  ## U(R) = u0 R^2 (a + R) / a^2, the long-range pull's unit, where `a` is the
  ## radius of every particle gathered in one disc at the onset density. Under it
  ## the reference colony's pull one radius past its edge grows as R^2, as the
  ## pair force's edge impulse does, so one full effect holds at every radius.
  let a = sqrt(worldW * worldH / (PI * onsetRatio))
  FRAME_DT_REFERENCE * radius * radius * (a + radius) / (a * a)

func lrForceScale*(strength, radius, onsetRatio: float; gridW, gridH: int;
                   worldW, worldH: float): float =
  ## The value written to LR_FORCE_SCALE: the strength in the pair unit, over
  ## the cell area lrKernel's 1/(W*H) leaves in the potential, so the impulse
  ## is the same on every mesh size.
  strength * lrPairUnit(radius, onsetRatio, worldW, worldH) /
    lrCellArea(gridW, gridH, worldW, worldH)

func lrDiscPull*(strength, entry, unit, mass, distance: float): float =
  ## The pull the mesh hands a particle `distance` from the centre of a uniform
  ## disc of `mass` particles, outside it: `strength * entry * unit * mass /
  ## (2 pi distance)`, with `unit` from lrPairUnit. Unscreened and unsoftened:
  ## the limit of lr-force.wgsl's read at a reach far past `distance` and a
  ## distance far past the softening.
  strength * entry * unit * mass / (2.0 * PI * distance)

func lrFoldBin*(index, extent: int): int =
  ## Bins above the half point are the negative frequencies, not high positive ones.
  if index >= extent div 2: index - extent else: index

func lrWavenumber*(binX, binY, gridW, gridH: int;
                   worldW, worldH: float): tuple[kx, ky: float] =
  ## The physical wavenumber a bin stands for, in radians per world unit.
  ## Landmine: a power-of-two grid over a 16:9 world cannot have square cells
  ## (512 x 288 is not a power of two), so taking the wavenumber from the bin
  ## index instead of the world's extent stretches the force along one axis by
  ## the ratio of the cell's sides, with no other symptom.
  let m = float(lrFoldBin(binX, gridW))
  let n = float(lrFoldBin(binY, gridH))
  (kx: 2.0 * PI * m / worldW, ky: 2.0 * PI * n / worldH)

func lrKernel*(kx, ky, invReachSq, softening, invCells: float): float =
  ## G(k) = exp(-|k|^2 sigma^2 / 2) / (|k|^2 + 1/lambda^2) / (W*H), G(0) = 0.
  ## G(0) is exactly zero at every reach: forced in the unscreened limit, and at
  ## a finite reach it keeps the force answering density contrast rather than
  ## absolute density, so adding particles uniformly moves nothing.
  let kSq = kx * kx + ky * ky
  if kSq == 0.0:
    return 0.0
  exp(-kSq * softening * softening / 2.0) * invCells / (kSq + invReachSq)

func lrTransformGrid*(grid: seq[LrComplex]; gridW, gridH: int;
                      inverse: bool): seq[LrComplex] =
  ## The frame's inverse runs columns first; the axes' transforms commute, so
  ## the order changes only rounding. Unnormalized in both directions, like the
  ## line transform.
  doAssert grid.len == gridW * gridH, "a grid is gridW * gridH values"
  result = newSeq[LrComplex](gridW * gridH)

  var line = newSeq[LrComplex](gridW)
  for y in 0 ..< gridH:
    for x in 0 ..< gridW:
      line[x] = grid[y * gridW + x]
    let transformed = lrTransformLine(line, inverse)
    for x in 0 ..< gridW:
      result[y * gridW + x] = transformed[x]

  var column = newSeq[LrComplex](gridH)
  for x in 0 ..< gridW:
    for y in 0 ..< gridH:
      column[y] = result[y * gridW + x]
    let transformed = lrTransformLine(column, inverse)
    for y in 0 ..< gridH:
      result[y * gridW + x] = transformed[y]

const
  LR_DENSITY_SCALE* = 1024
    ## The fixed point the density accumulator encodes at, its own rather than
    ## the velocity deltas' 65536. The worst case is MAX_PARTICLES in one cell: a
    ## particle deposits unit charge across four cells with weights summing to
    ## one, so the value counts particles. The velocity scale would cap a cell at
    ## 32768 particles, which the particle ceiling passes, and an i32 past its
    ## maximum wraps negative: a density the kernel reads as a hole exactly where
    ## the world is densest, with the force reversed there. Headroom carries this
    ## in place of a check, because the total is formed by atomicAdd across
    ## threads and no contribution sees the running total. At 1024 the
    ## accumulator holds 2.1M particle-equivalents per cell and resolves a
    ## thousandth of a particle. The strength multiplies in the force pass alone,
    ## not the deposit, which keeps this bound a function of the particle ceiling
    ## and not of a slider's maximum.
  LR_FFT_WORKGROUP_SIZE* = 256
    ## Invocations per workgroup in the two transform shaders; a line longer than
    ## this loops each thread over several butterflies.
  LR_FFT_MAX_LINE* = max(LR_GRID_MAX_W, LR_GRID_MAX_H)
    ## The longest line the workgroup array is compiled to hold, the allocation
    ## ceiling's longer side; the array holds 2N complex values, 2 * N * 8 bytes
    ## of workgroup storage.
  LR_WORKGROUP_STORAGE_GUARANTEE* = 16384
    ## WebGPU's default guaranteed maxComputeWorkgroupStorageSize, in bytes. The
    ## line length derives from it: this machine's adapter grants twice it, so a
    ## grid sized against the adapter would run here and fail to compile elsewhere.

static:
  doAssert MAX_PARTICLES * LR_DENSITY_SCALE < high(int32).int,
    "the whole particle budget in one cell must encode inside a signed 32-bit " &
    "integer; past its maximum an i32 wraps negative and the kernel reads the " &
    "densest cell in the world as a hole"
  doAssert 2 * LR_FFT_MAX_LINE * 8 <= LR_WORKGROUP_STORAGE_GUARANTEE,
    "one line of the long-range grid must fit the workgroup storage WebGPU " &
    "guarantees, or the transform compiles on this adapter and nowhere else"

type
  LrCellAssignment* = object
    cells*: array[4, int]
      ## Flat row-major indices into the live grid, wrapped on the torus; order
      ## (x0,y0), (x1,y0), (x0,y1), (x1,y1).
    weights*: array[4, float]

func lrWrapCell*(cell, extent: int): int =
  ## Nim's `mod` keeps the sign of its left operand, so a negative index needs the second fold.
  ((cell mod extent) + extent) mod extent

func lrAssign*(px, py: float; gridW, gridH: int;
               worldW, worldH: float): LrCellAssignment =
  ## CIC rather than nearest-cell because the force is a gradient of this field,
  ## and nearest-cell puts a step at every cell boundary, which reads as
  ## particles falling into lanes spaced at the cell size. The depositing
  ## species' chemistry secretion is not read here: the species relationship
  ## lives in the attraction matrix the kernel pass applies, and applying a sign
  ## twice would mean two controls for one relationship.
  let cellW = worldW / float(gridW)
  let cellH = worldH / float(gridH)
  # Cell centres sit at (i + 0.5) cells, so the four cells whose centres
  # bracket a position are found by shifting half a cell before the floor.
  let u = px / cellW - 0.5
  let v = py / cellH - 0.5
  let baseX = int(floor(u))
  let baseY = int(floor(v))
  let fx = u - float(baseX)
  let fy = v - float(baseY)
  let x0 = lrWrapCell(baseX, gridW)
  let x1 = lrWrapCell(baseX + 1, gridW)
  let y0 = lrWrapCell(baseY, gridH)
  let y1 = lrWrapCell(baseY + 1, gridH)
  result.cells = [y0 * gridW + x0, y0 * gridW + x1,
                  y1 * gridW + x0, y1 * gridW + x1]
  result.weights = [(1.0 - fx) * (1.0 - fy), fx * (1.0 - fy),
                    (1.0 - fx) * fy, fx * fy]

func lrEncodeDensity*(charge: float): int32 =
  ## Truncating rather than rounding, as `i32(x)` does in WGSL.
  int32(charge * float(LR_DENSITY_SCALE))

func lrDecodeDensity*(fixed: int32): float =
  float(fixed) / float(LR_DENSITY_SCALE)

func lrMixBin*(sources: openArray[LrComplex]; matrix: openArray[float];
               stride, receiver, speciesCount: int; kernel: float): LrComplex =
  ## Phi_r(k) = G(k) * sum over s of A[r][s] * rho_s(k). The receiving species
  ## indexes the row, the source the column, as forces.wgsl reads it
  ## (thisSpecies * MAX_SPECIES + otherSpecies), so one matrix entry names one
  ## relationship acting at two ranges; the column instead swaps who is pulled
  ## toward whom. The kernel multiplies the mixed sum, equal to multiplying each
  ## source because the kernel is a scalar and the mix linear; the shader does it
  ## so because one thread owns one bin and writes the S receivers from
  ## registers. The matrix is asymmetric, so no single potential every species
  ## reads exists and the long-range term does not conserve momentum; that is a
  ## property of this coupling, not a defect.
  var accRe = 0.0
  var accIm = 0.0
  for source in 0 ..< speciesCount:
    let entry = matrix[receiver * stride + source]
    accRe += entry * sources[source].re
    accIm += entry * sources[source].im
  LrComplex(re: accRe * kernel, im: accIm * kernel)

func lrSamplePotential*(potential: openArray[float]; gridW, gridH: int;
                        worldW, worldH, px, py: float): float =
  ## It reads the same four cells and weights the deposit wrote with, which
  ## makes the population's impulses sum to the grid's own quantity, and so makes
  ## momentum cancel exactly under a symmetric matrix.
  let assignment = lrAssign(px, py, gridW, gridH, worldW, worldH)
  result = 0.0
  for i in 0 .. 3:
    result += assignment.weights[i] * potential[assignment.cells[i]]

func lrGradient*(potential: openArray[float]; gridW, gridH: int;
                 worldW, worldH, px, py: float): tuple[gx, gy: float] =
  ## The impulse direction before the strength scales it: a central difference
  ## of the bilinearly interpolated potential, one cell apart on each axis. The
  ## step is exactly one cell: shifting the sample point by a whole cell equals
  ## shifting the cell index by one, so summed over a population the sampled
  ## gradients equal the grid's central difference contracted with the deposited
  ## density, the step in the momentum argument; half a cell or a fixed number of
  ## world units loses that. The sign is positive: the kernel is positive, so a
  ## positive matrix entry raises the potential where the source species is dense
  ## and a receiver following +grad(Phi) accelerates toward it.
  let cellW = worldW / float(gridW)
  let cellH = worldH / float(gridH)
  let right = lrSamplePotential(potential, gridW, gridH, worldW, worldH,
                                px + cellW, py)
  let left = lrSamplePotential(potential, gridW, gridH, worldW, worldH,
                               px - cellW, py)
  let above = lrSamplePotential(potential, gridW, gridH, worldW, worldH,
                                px, py + cellH)
  let below = lrSamplePotential(potential, gridW, gridH, worldW, worldH,
                                px, py - cellH)
  (gx: (right - left) / (2.0 * cellW), gy: (above - below) / (2.0 * cellH))
