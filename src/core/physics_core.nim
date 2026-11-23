# Reference oracle, like grid_core: the forces the simulation applies live in
# forces.wgsl, which no native test can execute. These mirror that math so the
# shader has something to be wrong against.

import std/math

const
  INV_03* = 1.0f / 0.3f
  INV_07* = 1.0f / 0.7f
  MIN_DIST_SQ* = 4.0f

  FRAME_DT_REFERENCE* = 1.0 / 120.0
    ## The dt a shipped frame carries: a 60 Hz frame at the default timeScale of
    ## 0.5. Every force constant is stated per a frame worth this much.

  VELOCITY_FIXED_POINT_SCALE* = 65536.0

  MOUSE_FORCE_PEAK* = 300.0

  BLAST_FORCE_PEAK* = 3000.0

  BLAST_DISTANCE_FLOOR* = 10.0
    ## The blast divisor's floor: the magnitude peaks here, not at the centre.

func frameFactor*(dt: float): float =
  ## Every velocity writer hands over its impulse per reference frame, and
  ## integrate.wgsl multiplies the decoded sum by this once: the one place Time
  ## Scale reaches particle velocity.
  dt / FRAME_DT_REFERENCE

func calculateForce*(normalizedDistance, attr, fMul, invD: float32): float32 =
  var force: float32

  if normalizedDistance < 0.3f:
    force = normalizedDistance * INV_03 - 1.0f
  else:
    let triangleOffset = 2.0f * normalizedDistance - 1.3f
    let absTriangleOffset = if triangleOffset < 0.0f: -triangleOffset else: triangleOffset
    force = attr * (1.0f - absTriangleOffset * INV_07)

  result = force * fMul * invD


func crowdingAttenuation*(density, strength: float32): float32 =
  ## Logarithmic because the range that matters spans two orders of magnitude,
  ## and a linear coefficient tuned for one end does nothing at the other.
  1.0f / (1.0f + strength * ln(1.0f + density))

func crowdOnsetFade*(density, onset: float32): float32 =
  if density > onset: onset / density else: 1.0f


func calculateAttenuatedForce*(normalizedDistance, attr, fMul, invD, density,
    crowdingStrength: float32): float32 =
  ## Attractive means the attraction zone entered with a positive matrix entry.
  ## The repulsion zone, and an attraction-zone pair with a negative entry, keep
  ## calculateForce's force: damping that push would partly cancel the cap the
  ## term serves.
  let plain = calculateForce(normalizedDistance, attr, fMul, invD)
  if normalizedDistance >= 0.3f and attr > 0.0f:
    plain * crowdingAttenuation(density, crowdingStrength)
  else:
    plain


func calculateForceMagnitude*(normalizedDistance, attr: float32): float32 =
  if normalizedDistance < 0.3f:
    result = normalizedDistance * INV_03 - 1.0f
  else:
    let triangleOffset = 2.0f * normalizedDistance - 1.3f
    let absTriangleOffset = if triangleOffset < 0.0f: -triangleOffset else: triangleOffset
    result = attr * (1.0f - absTriangleOffset * INV_07)


func normalizeDistance*(dx, dy, rMax: float32; minDistSq: float32 = MIN_DIST_SQ): tuple[
    normalizedDist: float32, invD: float32, valid: bool] =
  let distSq = dx * dx + dy * dy
  let rMaxSq = rMax * rMax

  if distSq <= 0.0f or distSq >= rMaxSq:
    return (normalizedDist: 0.0f, invD: 0.0f, valid: false)

  let distSqClamped = if distSq < minDistSq: minDistSq else: distSq
  let dist = sqrt(distSqClamped)
  let invD = 1.0f / dist
  let normalizedDistance = dist / rMax

  result = (normalizedDist: normalizedDistance, invD: invD, valid: true)


func accumulateDensity*(normalizedDistance: float32; sameSpecies: bool): float32 =
  if sameSpecies:
    result = 1.0f - normalizedDistance
  else:
    result = 0.0f


func wrapDelta*(delta, size, halfSize: float32): float32 =
  if delta > halfSize:
    result = delta - size
  elif delta < -halfSize:
    result = delta + size
  else:
    result = delta


func wrapPosition*(pos, size: float32): float32 =
  if pos < 0.0f:
    result = pos + size
  elif pos >= size:
    result = pos - size
  else:
    result = pos


func computeCellCoords*(px, py: float32; gridW, gridH: int;
    invCellW, invCellH: float32): tuple[cx: int, cy: int] =
  var cx = int(px * invCellW)
  var cy = int(py * invCellH)

  if cx < 0:
    cx = 0
  elif cx >= gridW:
    cx = gridW - 1

  if cy < 0:
    cy = 0
  elif cy >= gridH:
    cy = gridH - 1

  result = (cx: cx, cy: cy)


func cellCoordsToIndex*(cx, cy, gridW: int): int =
  result = cy * gridW + cx


func getNeighborCell*(cx, cy, dx, dy, gridW, gridH: int;
    canvasW, canvasH: float32): tuple[nx: int, ny: int, cell: int,
        wrapX: float32, wrapY: float32] =
  var nx = cx + dx
  var ny = cy + dy
  var wrapX = 0.0f
  var wrapY = 0.0f

  if nx < 0:
    nx += gridW
    wrapX = -canvasW
  elif nx >= gridW:
    nx -= gridW
    wrapX = canvasW

  if ny < 0:
    ny += gridH
    wrapY = -canvasH
  elif ny >= gridH:
    ny -= gridH
    wrapY = canvasH

  let cell = ny * gridW + nx
  result = (nx: nx, ny: ny, cell: cell, wrapX: wrapX, wrapY: wrapY)

# forces.wgsl selects polynomialPairLaw or exponentialPairLaw by
# params.forceModel; these mirror the two without the force multiplier or
# inverse distance, which the shader applies after the law and callers apply likewise.

func polynomialForce*(normalizedDist, attraction, repulsionEnd,
    attractionPeak, attenuation: float32): float32 =
  ## Repulsion over [0, repulsionEnd] is the Hermite ramp -1 + 3t² - 2t³ in the
  ## zone-normalized t; attraction over [repulsionEnd, 1] is a squared bump
  ## peaking at attractionPeak scaled by 4, attenuated only when the matrix entry
  ## attracts. Zone degeneracy (attractionPeak at or outside [repulsionEnd, 1])
  ## is unguarded exactly as the shader leaves it; the ranges keep it unreachable.
  if normalizedDist < repulsionEnd:
    let t = normalizedDist / repulsionEnd
    let t2 = t * t
    -1.0'f32 + 3.0'f32 * t2 - 2.0'f32 * t2 * t
  else:
    let zoneWidth = 1.0'f32 - repulsionEnd
    let peakPos = (attractionPeak - repulsionEnd) / zoneWidth
    let t = (normalizedDist - repulsionEnd) / zoneWidth
    let leftDist = t / peakPos
    let rightDist = (1.0'f32 - t) / (1.0'f32 - peakPos)
    let bump = min(leftDist, 1.0'f32) * min(leftDist, 1.0'f32) *
      min(rightDist, 1.0'f32) * min(rightDist, 1.0'f32)
    let crowding = (if attraction > 0.0'f32: attenuation else: 1.0'f32)
    attraction * bump * 4.0'f32 * crowding

func exponentialForce*(normalizedDist, attraction, alpha, beta,
    attenuation: float32): float32 =
  ## -exp(-alpha r) repulsion plus attr * exp(-beta r) * 2 attraction,
  ## attenuated under the same positive-entry gate as the polynomial bump.
  let repulsion = exp(-alpha * normalizedDist)
  let attract = exp(-beta * normalizedDist)
  let crowding = (if attraction > 0.0'f32: attenuation else: 1.0'f32)
  -repulsion + attraction * attract * 2.0'f32 * crowding

func polynomialRestoringSlope*(normalizedDist, attraction, repulsionEnd,
    attractionPeak, attenuation, forceMultiplier, invRadius: float32): float32 =
  ## The positive part of polynomialForce's radial derivative over one reference
  ## frame: forceMultiplier * FRAME_DT_REFERENCE * invRadius * max(0, dF/d(normalizedDist)).
  let slope =
    if normalizedDist < repulsionEnd:
      let t = normalizedDist / repulsionEnd
      (6.0'f32 * t - 6.0'f32 * t * t) / repulsionEnd
    else:
      let zoneWidth = 1.0'f32 - repulsionEnd
      let peakPos = (attractionPeak - repulsionEnd) / zoneWidth
      let t = (normalizedDist - repulsionEnd) / zoneWidth
      let leftDist = t / peakPos
      let rightDist = (1.0'f32 - t) / (1.0'f32 - peakPos)
      let left = min(leftDist, 1.0'f32)
      let right = min(rightDist, 1.0'f32)
      let leftSlope = if leftDist < 1.0'f32: 1.0'f32 / peakPos else: 0.0'f32
      let rightSlope =
        if rightDist < 1.0'f32: -1.0'f32 / (1.0'f32 - peakPos) else: 0.0'f32
      let crowding = (if attraction > 0.0'f32: attenuation else: 1.0'f32)
      let bumpSlope = 2.0'f32 * left * leftSlope * right * right +
        2.0'f32 * right * rightSlope * left * left
      attraction * 4.0'f32 * crowding * bumpSlope / zoneWidth
  max(0.0'f32, forceMultiplier * FRAME_DT_REFERENCE.float32 * invRadius * slope)

func exponentialRestoringSlope*(normalizedDist, attraction, alpha, beta,
    attenuation, forceMultiplier, invRadius: float32): float32 =
  let crowding = (if attraction > 0.0'f32: attenuation else: 1.0'f32)
  let slope = alpha * exp(-alpha * normalizedDist) -
    attraction * 2.0'f32 * crowding * beta * exp(-beta * normalizedDist)
  max(0.0'f32, forceMultiplier * FRAME_DT_REFERENCE.float32 * invRadius * slope)

func mouseForce*(offsetX, offsetY, mouseRange, buttonSign: float32):
    tuple[x, y: float32] =
  ## `offset` runs from the particle to the pointer, minimum-imaged; `buttonSign`
  ## is +1 for the left button, -1 for the right and 0 for both. The magnitude is
  ## 300 at the pointer easing to zero at `mouseRange`.
  let distSq = offsetX * offsetX + offsetY * offsetY
  if distSq > 0.0'f32 and distSq < mouseRange * mouseRange:
    let dist = sqrt(distSq)
    let force = MOUSE_FORCE_PEAK.float32 * (1.0'f32 - dist / mouseRange) / dist
    (x: offsetX * force * buttonSign, y: offsetY * force * buttonSign)
  else:
    (x: 0.0'f32, y: 0.0'f32)

func blastForce*(offsetX, offsetY, blastStrength, blastRange: float32):
    tuple[x, y: float32] =
  ## `offset` runs from the blast centre to the particle, minimum-imaged. The
  ## divisor is floored at BLAST_DISTANCE_FLOOR, so the magnitude peaks there
  ## rather than at the centre.
  let distSq = offsetX * offsetX + offsetY * offsetY
  if blastStrength > 0.01'f32 and distSq > 0.0'f32 and
      distSq < blastRange * blastRange:
    let dist = sqrt(distSq)
    let force = blastStrength * BLAST_FORCE_PEAK.float32 *
      (1.0'f32 - dist / blastRange) /
      max(dist, BLAST_DISTANCE_FLOOR.float32)
    (x: offsetX * force, y: offsetY * force)
  else:
    (x: 0.0'f32, y: 0.0'f32)

func encodeVelocityDelta*(value, fixedPointScale: float32): int32 =
  ## The word a velocity-delta writer adds, WGSL's truncating
  ## `i32(value * FIXED_POINT_SCALE)`. Search that form to find the writers:
  ## forces.wgsl, forces-sph.wgsl, field-force.wgsl, lr-force.wgsl,
  ## body-force.wgsl.
  int32(value * fixedPointScale)

func forcesVelocityDeltaFixed*(force, fixedPointScale: float32): int32 =
  encodeVelocityDelta(force * FRAME_DT_REFERENCE.float32, fixedPointScale)

func decodeVelocityDelta*(deltaFixed: int32;
    invFixedPointScale, frameFactor: float32): float32 =
  ## Mirrors integrate.wgsl: the decoded word times the substep's frame factor,
  ## the one time factor a velocity receives.
  float32(deltaFixed) * invFixedPointScale * frameFactor

type VelocityWords* = tuple[fine, coarse: int32]
  ## A particle's velocity delta on one axis: fine quanta plus coarse units of
  ## 2^coarseShift fine quanta each.

func splitVelocityWord*(deltaFixed: int32; coarseShift: int): VelocityWords =
  ## forces-sph.wgsl's per-pair split. The arithmetic shift rounds toward
  ## negative infinity, so the fine remainder is never negative and the words
  ## sum back to `deltaFixed` exactly.
  (fine: deltaFixed and int32((1 shl coarseShift) - 1),
   coarse: ashr(deltaFixed, coarseShift))

func splitVelocitySum*(value, fixedPointScale: float32;
    coarseShift: int): VelocityWords =
  ## forces-sph.wgsl's split of a particle's own register, which a full crowd
  ## takes past any i32. Every step is exact in f32: the truncated value is an
  ## integer, dividing by a power of two is exact, and the remainder lies in
  ## [0, 2^coarseShift).
  let scaled = trunc(value * fixedPointScale)
  let unit = float32(1 shl coarseShift)
  let coarse = floor(scaled / unit)
  (fine: int32(scaled - coarse * unit), coarse: int32(coarse))

func addVelocityWords*(sum, words: VelocityWords): VelocityWords =
  ## Wraps as WGSL's i32 atomics do.
  (fine: cast[int32](cast[uint32](sum.fine) + cast[uint32](words.fine)),
   coarse: cast[int32](cast[uint32](sum.coarse) + cast[uint32](words.coarse)))

func decodeVelocityWords*(words: VelocityWords;
    invFixedPointScale, frameFactor: float32; coarseShift: int): float32 =
  (float32(words.fine) + float32(words.coarse) * float32(1 shl coarseShift)) *
    invFixedPointScale * frameFactor

func postStepSpeed*(speed, friction, maxVelocity: float32): float32 =
  ## integrate.wgsl. Friction multiplies the post-delta velocity (it is
  ## a retention factor, not a drag), then speeds above half maxVelocity are
  ## compressed as threshold + ln(1 + excess) and hard-capped at maxVelocity.
  let damped = speed * friction
  let softCapThreshold = maxVelocity * 0.5'f32
  if damped > softCapThreshold and damped > 0.0'f32:
    min(softCapThreshold + ln(1.0'f32 + damped - softCapThreshold),
      maxVelocity)
  else:
    damped

type
  StepClock* = object
    ## The reference-frame clock: how far a substep travels (`ff`), how much
    ## carried velocity survives it (`retention`), and how much of one reference
    ## frame's force gain lands (`forceGain`). `r` carries the substep's own
    ## retention input for the long-step bound's `1 - rho/r` term, which `rho`
    ## and `ff` alone cannot reconstruct.
    ff, rho, h, r: float32

func stopped(retention: float32): StepClock =
  StepClock(ff: 0.0'f32, rho: 1.0'f32, h: 0.0'f32, r: retention)

func frictionless(ff: float32): StepClock =
  StepClock(ff: ff, rho: 1.0'f32, h: ff, r: 1.0'f32)

func damped(ff, retention: float32): StepClock =
  let rho = pow(retention, ff)
  StepClock(ff: ff, rho: rho,
    h: retention * (1.0'f32 - rho) / (1.0'f32 - retention), r: retention)

func stepClock*(ff, retention: float32): StepClock =
  ## rho = r^ff over the whole substep, h its force gain, with h = ff at
  ## retention 1 and at ff 0 alike, so a stopped or frictionless clock never
  ## divides by a vanishing (1 - retention).
  assert retention >= 0.5'f32 and retention <= 1.0'f32,
    "stepClock retention " & $retention & " outside [0.5, 1]"
  if ff == 0.0'f32:
    stopped(retention)
  elif retention >= 1.0'f32:
    frictionless(ff)
  else:
    damped(ff, retention)

func travel*(clock: StepClock): float32 = clock.ff
func retention*(clock: StepClock): float32 = clock.rho
func forceGain*(clock: StepClock): float32 = clock.h

func densityCarry*(clock: StepClock; factor: float32): float32 =
  ## `factor` raised to the substep's frame factor, so N substeps summing to ff
  ## compose to the same carry as one substep of ff.
  pow(factor, clock.ff)

func integrateVelocityFromDelta*(velocity, delta, species: tuple[x, y: float32];
    clock: StepClock; stepLimit, maxVelocity: float32): tuple[x, y: float32] =
  ## Mirrors integrate.wgsl given `delta` and `species` decoded for one
  ## reference frame: u' = rho*v + h*(delta + stepLimit*species), capped on the
  ## speed itself since the cap bounds travel per reference frame however many
  ## the substep spans. The step limit scales the species force alone, the term
  ## whose stiffness it measures.
  let newVelX = clock.retention * velocity.x +
    clock.forceGain * (delta.x + stepLimit * species.x)
  let newVelY = clock.retention * velocity.y +
    clock.forceGain * (delta.y + stepLimit * species.y)
  let speed = sqrt(newVelX * newVelX + newVelY * newVelY)
  if speed <= 0.0'f32:
    return (x: newVelX, y: newVelY)
  let scale = postStepSpeed(speed, 1.0'f32, maxVelocity) / speed
  (x: newVelX * scale, y: newVelY * scale)

func integrateVelocity*(velocity: tuple[x, y: float32];
    deltaFixed: tuple[x, y: int32]; invFixedPointScale: float32;
    clock: StepClock; maxVelocity: float32): tuple[x, y: float32] =
  ## Mirrors integrate.wgsl with no species force.
  let delta = (x: decodeVelocityDelta(deltaFixed.x, invFixedPointScale, 1.0'f32),
    y: decodeVelocityDelta(deltaFixed.y, invFixedPointScale, 1.0'f32))
  integrateVelocityFromDelta(velocity, delta, (x: 0.0'f32, y: 0.0'f32), clock,
    1.0'f32, maxVelocity)

func stepLimit*(frameFactor, stiffness, bound: float32): float32 =
  ## 1 unless one step would carry `frameFactor * 2 * stiffness` past `bound`.
  let reach = 2.0'f32 * frameFactor * stiffness
  if reach > bound: bound / reach else: 1.0'f32

func longStepB*(clock: StepClock; bound, longStepBound: float32): float32 =
  ## `bound * rho`, loosened toward `longStepBound` as the substep's retention
  ## falls (`B = bound` frictionless, where `rho` and `rho / r` are 1).
  bound * clock.rho + longStepBound * (1.0'f32 - clock.rho / clock.r)

func stepLimit*(clock: StepClock; stiffness, bound, longStepBound: float32):
    float32 =
  ## 1 unless the substep would carry `2 * ff * h * stiffness` past `B`.
  let b = longStepB(clock, bound, longStepBound)
  let reach = 2.0'f32 * clock.ff * clock.h * stiffness
  if reach > b: b / reach else: 1.0'f32

func smoothingGain*(clock: StepClock; nuMax, bound, longStepBound: float32):
    float32 =
  ## Whole at or below a substep of ff 1, clamped past it so the smoothing's
  ## reach per step never outgrows ff 1's, and by `r/h` so `h*g` never passes the
  ## substep's retention `r`.
  let b = longStepB(clock, bound, longStepBound)
  min(1.0'f32, min(
    (b / bound) / (clock.h * min(1.0'f32, 2.0'f32 * nuMax)),
    clock.r / clock.h))

func encodeStiffness*(slope, fixedPointScale: float32): int32 =
  int32(round(slope * fixedPointScale))

func decodeStiffness*(words: VelocityWords; invFixedPointScale: float32;
    coarseShift: int): float32 =
  ## Decoded as decodeVelocityWords decodes a velocity delta, minus the
  ## frame-factor multiply: `D` is per reference frame and integrate multiplies
  ## by the frame factor inside `stepLimit`.
  (float32(words.fine) + float32(words.coarse) * float32(1 shl coarseShift)) *
    invFixedPointScale

type
  PairImpulseParams* = object
    forceMultiplier*: float32

  PairImpulse* = object
    ## One pair's species force over one reference frame, each side landing in
    ## that particle's species words.
    speciesOnThis*, speciesOnOther*: tuple[x, y: float32]

func pairImpulse*(params: PairImpulseParams;
    separationX, separationY, invDistance: float32;
    speciesMagnitudeOnThis, speciesMagnitudeOnOther: float32): PairImpulse =
  ## `separation` runs from this particle to the other, minimum-imaged; each
  ## species magnitude already carries the receiving particle's crowding
  ## attenuation and onset fade. Keeps forces.wgsl's grouping, the law's output
  ## times `(params.forceMultiplier * invDistance)`.
  let forceOnThis = speciesMagnitudeOnThis * (params.forceMultiplier * invDistance)
  let forceOnOther = speciesMagnitudeOnOther * (params.forceMultiplier * invDistance)
  PairImpulse(
    speciesOnThis: (x: separationX * forceOnThis, y: separationY * forceOnThis),
    speciesOnOther: (x: -separationX * forceOnOther,
      y: -separationY * forceOnOther))
