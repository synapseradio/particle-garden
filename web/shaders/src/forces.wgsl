// =============================================================================
// PARTICLE FORCES + DENSITY SHADER (Half-Neighbor with Newton's 3rd Law)
// =============================================================================
//
// This shader reads the SORTED AoS buffer (particlesSorted[]), which the
// scatter pass fills in spatial order, so neighbour sweeps touch memory
// sequentially. Struct layout and cache behaviour: particle.wgsl and
// web/shaders/README.md.
//
// ALGORITHM:
// Computes inter-particle forces AND local density using half-neighbor iteration.
// Each pair (i,j) is computed ONCE, with force applied to both particles via atomics.
//
// For particle i, we ONLY check:
// +---+---+---+
// |   |   |   |  Top row: SKIP (those particles will check us when it's their turn)
// +---+---+---+
// |   | i | Y |  Same cell: only j>i (avoid i checking i). Right: all particles.
// +---+---+---+
// | Y | Y | Y |  Bottom row: all three cells (they haven't checked us yet).
// +---+---+---+
//
// This gives us 5 cells instead of 9, cutting work nearly in half.
//
// =============================================================================

//! import particle
//! import fixed_point
//! import sim_params
//! import crowd

// SimParams is generated from src/gpu_types.nim (SimParamsLayout) and provided
// by the sim_params module imported above.
@group(0) @binding(0) var<uniform> params: SimParams;

@group(0) @binding(1) var<storage, read> particlesSorted: array<Particle>;

// Index mapping: sortedIdx → originalIdx (needed to write results back to original buffers)
@group(0) @binding(2) var<storage, read> sortedToOriginal: array<u32>;
@group(0) @binding(3) var<storage, read> cellStartOffsets: array<u32>;
@group(0) @binding(4) var<storage, read> cellParticleCounts: array<u32>;

// Fixed-point atomic accumulators; rationale and scales in fixed_point.wgsl.
@group(0) @binding(5) var<storage, read_write> velocityDeltaFixed: array<atomic<i32>>;
@group(0) @binding(6) var<storage, read_write> densityDeltaFixed: array<atomic<i32>>;

// Stride 5 per particle: [crowd, stiffnessFine, stiffnessCoarse, cFine,
// cCoarse]. crowd is the second density channel, every neighbour with no
// species gate, encoded at the crowd scale rather than the velocity one —
// see fixed_point.wgsl for why a neighbour count needs the coarser of the
// two. The two stiffness words carry the particle's summed pair slope D that
// integrate.wgsl's step limit reads; the two C words carry the density-loop
// source term (design.md D5) that its loop limit reads. Both pairs share the
// stiffness fixed-point scale: both are pressure-slope-shaped sums over the
// same neighbourhood.
@group(0) @binding(7) var<storage, read_write> crowdDensityDeltaFixed: array<atomic<i32>>;

// The coarse velocity word, which the world pressure below splits into.
@group(0) @binding(8) var<storage, read_write> velocityCoarseFixed: array<atomic<i32>>;

const MIN_DISTANCE_SQ: f32 = {{TUNABLE_MIN_DISTANCE_SQ}};  // Prevents division-by-zero when particles overlap
const BLAST_RANGE_SQ: f32 = {{TUNABLE_BLAST_RANGE_SQ}};  // Blast influence radius squared
const BLAST_RANGE: f32 = {{TUNABLE_BLAST_RANGE}};        // Its root, for the linear falloff

// The world pressure's stiffness and the largest impulse one pair may exchange.
// No coupling strength scales either, so both arrive as substituted constants
// rather than uniforms.
const WORLD_PRESSURE_STIFFNESS: f32 = {{WORLD_PRESSURE_STIFFNESS}};
const WORLD_PRESSURE_IMPULSE_MAX: f32 = {{WORLD_PRESSURE_IMPULSE_MAX}};

// One pair's species law at its distance, before either side's attraction a
// and crowding c: that side's force is force + a*gain*c, and its slope in
// normalized distance dForce + a*dGain*c. Mirrored by physics_core's
// calculateForce, exponentialForce, polynomialRestoringSlope and
// exponentialRestoringSlope.
struct PairLaw {
  force: f32,
  gain: f32,
  dForce: f32,
  dGain: f32,
}

// Hermite repulsion on [0, repulsionEnd), f(0)=-1, f(end)=0, f'(end)=0; then a
// bump on [repulsionEnd, 1] peaking at attractionPeak.
fn polynomialPairLaw(normalizedDist: f32, repulsionEnd: f32,
    attractionPeak: f32) -> PairLaw {
  if (normalizedDist < repulsionEnd) {
    let t = normalizedDist / repulsionEnd;
    let t2 = t * t;
    return PairLaw(-1.0 + 3.0 * t2 - 2.0 * t2 * t, 0.0,
      (6.0 * t - 6.0 * t2) / repulsionEnd, 0.0);
  }
  let zoneWidth = 1.0 - repulsionEnd;
  let peakPos = (attractionPeak - repulsionEnd) / zoneWidth;
  let t = (normalizedDist - repulsionEnd) / zoneWidth;
  let leftDist = t / peakPos;
  let rightDist = (1.0 - t) / (1.0 - peakPos);
  let left = min(leftDist, 1.0);
  let right = min(rightDist, 1.0);
  let leftSlope = select(0.0, 1.0 / peakPos, leftDist < 1.0);
  let rightSlope = select(0.0, -1.0 / (1.0 - peakPos), rightDist < 1.0);
  let bumpSlope = 2.0 * left * leftSlope * right * right +
    2.0 * right * rightSlope * left * left;
  return PairLaw(0.0, left * left * right * right * 4.0, 0.0,
    4.0 * bumpSlope / zoneWidth);
}

// -exp(-alpha*r) + a * 2 * exp(-beta*r).
fn exponentialPairLaw(normalizedDist: f32, alpha: f32, beta: f32) -> PairLaw {
  let repulsion = exp(-alpha * normalizedDist);
  let attract = exp(-beta * normalizedDist);
  return PairLaw(-repulsion, attract * 2.0, alpha * repulsion,
    -2.0 * beta * attract);
}

// The crowding term multiplies the attraction term alone. A negative matrix
// entry turns that term repulsive, so the gate leaves it at full strength:
// damping repulsion would partly cancel the cap the term exists to serve.
fn sideCrowding(attraction: f32, attenuation: f32) -> f32 {
  return select(1.0, attenuation, attraction > 0.0);
}

fn sideForce(law: PairLaw, attraction: f32, attenuation: f32) -> f32 {
  return law.force + attraction * law.gain * sideCrowding(attraction, attenuation);
}

// The positive part of the side's force slope over one reference frame, the
// share of D integrate.wgsl's step limit reads beside the pressure's slope.
fn sideRestoringSlope(law: PairLaw, attraction: f32, attenuation: f32,
    forceMultiplier: f32, invRadius: f32) -> f32 {
  let slope = law.dForce +
    attraction * law.dGain * sideCrowding(attraction, attenuation);
  return max(0.0, forceMultiplier * FRAME_DT_REFERENCE * invRadius * slope);
}

// =============================================================================
// CROWDING ATTENUATION
// =============================================================================
// The fraction of its attraction a particle keeps at this local density.
// Mirrored by physics_core.crowdingAttenuation, which the native suite checks.
//
// Logarithmic because the range that matters spans two orders of magnitude — a
// few neighbours against a collapsing blob. Three properties follow by
// construction: identity at zero density, monotone decreasing in density, and
// identity at strength zero, which is today's force law exactly.
fn crowdingAttenuation(density: f32, strength: f32) -> f32 {
  return 1.0 / (1.0 + strength * log(1.0 + density));
}

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn computeForces(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let thisSortedIdx = globalId.x;

  if (thisSortedIdx >= params.particleCount) {
    return;
  }

  let thisParticle = particlesSorted[thisSortedIdx];
  let thisOriginalIdx = sortedToOriginal[thisSortedIdx];

  let radiusSq = params.interactionRadius * params.interactionRadius;
  let invRadius = 1.0 / params.interactionRadius;
  let halfWorldWidth = params.worldWidth * 0.5;
  let halfWorldHeight = params.worldHeight * 0.5;
  let invCellWidth = f32(params.gridCellsX) / params.worldWidth;
  let invCellHeight = f32(params.gridCellsY) / params.worldHeight;
  let totalCells = i32(params.gridCellsX * params.gridCellsY);
  let gridWidth = i32(params.gridCellsX);
  let gridHeight = i32(params.gridCellsY);

  // Accumulators for THIS particle (held in GPU registers, not global memory)
  var forceOnThisX = 0.0;
  var forceOnThisY = 0.0;
  var densityAccum = 0.0;
  var crowdDensityAccum = 0.0;
  var stiffnessAccum = 0.0;
  var loopSourceAccum = 0.0;

  // THIS PASS ACCUMULATES ONLY. The frame clears velocityDelta and both density
  // deltas before anything writes them (sim_registry.buildFrame opens with those
  // clears), so a self-reset here would erase whatever a co-running
  // contributor — the field force, or forces-sph — had already added.

  // How much of its attraction THIS particle keeps, at the crowd density it
  // carried into this frame. Hoisted: this particle's density does not change
  // while the loop runs, so the neighbour loop reads it rather than recomputing
  // a log per pair. Each side of a half-neighbour pair is attenuated by the
  // density of the particle RECEIVING the force, so the other side's is
  // computed per pair.
  let attenuationOnThis =
    crowdingAttenuation(thisParticle.crowdDensity, params.crowdingStrength);

  // The world pressure THIS particle carries into the loop, hoisted for the
  // same reason: its density is fixed while the loop runs.
  let crowdPressureOnThis =
    crowdPressure(thisParticle.crowdDensity, params.pressureOnset);
  let crowdPressureDerivativeThis =
    crowdPressureDerivative(thisParticle.crowdDensity, params.pressureOnset);

  var cellX = i32(thisParticle.pos.x * invCellWidth);
  var cellY = i32(thisParticle.pos.y * invCellHeight);
  cellX = clamp(cellX, 0, gridWidth - 1);
  cellY = clamp(cellY, 0, gridHeight - 1);

  for (var neighborIdx: i32 = 0; neighborIdx < 5; neighborIdx++) {
    var offsetX: i32;
    var offsetY: i32;

    if (neighborIdx == 0) { offsetX = 0; offsetY = 0; }
    else if (neighborIdx == 1) { offsetX = 1; offsetY = 0; }
    else if (neighborIdx == 2) { offsetX = -1; offsetY = 1; }
    else if (neighborIdx == 3) { offsetX = 0; offsetY = 1; }
    else { offsetX = 1; offsetY = 1; }

    var neighborCellX = cellX + offsetX;
    var neighborCellY = cellY + offsetY;
    var toroidalOffsetX = 0.0;
    var toroidalOffsetY = 0.0;

    // Toroidal wrapping: the world wraps at the edges, so the neighbor cell
    // index wraps and the neighbor position is shifted by one world span for
    // the distance calculation.
    if (neighborCellX < 0) {
      neighborCellX += gridWidth;
      toroidalOffsetX = -params.worldWidth;
    } else if (neighborCellX >= gridWidth) {
      neighborCellX -= gridWidth;
      toroidalOffsetX = params.worldWidth;
    }

    if (neighborCellY < 0) {
      neighborCellY += gridHeight;
      toroidalOffsetY = -params.worldHeight;
    } else if (neighborCellY >= gridHeight) {
      neighborCellY -= gridHeight;
      toroidalOffsetY = params.worldHeight;
    }

    let neighborCellIndex = neighborCellY * gridWidth + neighborCellX;
    if (neighborCellIndex < 0 || neighborCellIndex >= totalCells) {
      continue;
    }

    let particlesInCell = i32(cellParticleCounts[neighborCellIndex]);
    if (particlesInCell <= 0) {
      continue;
    }

    let cellStart = i32(cellStartOffsets[neighborCellIndex]);
    if (cellStart < 0 || cellStart + particlesInCell > i32(params.particleCount)) {
      continue;
    }

    let isSameCell = (neighborIdx == 0);
    let cellEnd = cellStart + particlesInCell;

    for (var otherSortedIdx: i32 = cellStart; otherSortedIdx < cellEnd; otherSortedIdx++) {
      // For same cell, only process pairs where other > this (half-neighbor optimization)
      if (isSameCell && u32(otherSortedIdx) <= thisSortedIdx) {
        continue;
      }

      if (u32(otherSortedIdx) == thisSortedIdx) {
        continue;
      }

      let otherParticle = particlesSorted[otherSortedIdx];
      let otherOriginalIdx = sortedToOriginal[otherSortedIdx];

      let separationX = (otherParticle.pos.x + toroidalOffsetX) - thisParticle.pos.x;
      let separationY = (otherParticle.pos.y + toroidalOffsetY) - thisParticle.pos.y;
      let distanceSq = separationX * separationX + separationY * separationY;

      if (distanceSq > 0.0 && distanceSq < radiusSq) {
        let clampedDistSq = max(distanceSq, MIN_DISTANCE_SQ);
        let distance = sqrt(clampedDistSq);
        let invDistance = 1.0 / distance;
        let normalizedDist = distance * invRadius;  // 0.0 = touching, 1.0 = at radius edge
        // Shared by the world pressure's radial falloff, the density
        // accumulation below and the loop source term: touching = 1, at the
        // radius edge = 0.
        let proximityWeight = 1.0 - normalizedDist;

        // Matrix is asymmetric: Red may attract Blue, while Blue repels Red
        let matrixIdxThisToOther = thisParticle.species * MAX_SPECIES + otherParticle.species;
        let matrixIdxOtherToThis = otherParticle.species * MAX_SPECIES + thisParticle.species;
        let attractionThisToOther = params.attractionMatrix[matrixIdxThisToOther / 4u][matrixIdxThisToOther % 4u];
        let attractionOtherToThis = params.attractionMatrix[matrixIdxOtherToThis / 4u][matrixIdxOtherToThis % 4u];

        // The crowding term for the particle receiving each half of the pair.
        let attenuationOnOther =
          crowdingAttenuation(otherParticle.crowdDensity, params.crowdingStrength);

        var law: PairLaw;
        if (params.forceModel == 1u) {
          law = exponentialPairLaw(normalizedDist, params.expAlpha, params.expBeta);
        } else {
          law = polynomialPairLaw(normalizedDist, params.repulsionEnd,
            params.attractionPeak);
        }

        // invDistance turns each magnitude into a vector scale on the separation.
        let forceMagnitudeOnThis =
          sideForce(law, attractionThisToOther, attenuationOnThis) *
          (params.forceMultiplier * invDistance);
        let forceMagnitudeOnOther =
          sideForce(law, attractionOtherToThis, attenuationOnOther) *
          (params.forceMultiplier * invDistance);
        let slopeOnThis = sideRestoringSlope(law, attractionThisToOther,
          attenuationOnThis, params.forceMultiplier, invRadius);
        let slopeOnOther = sideRestoringSlope(law, attractionOtherToThis,
          attenuationOnOther, params.forceMultiplier, invRadius);

        // Accumulate force on THIS in register (no atomic needed - we own this thread)
        forceOnThisX += separationX * forceMagnitudeOnThis;
        forceOnThisY += separationY * forceMagnitudeOnThis;

        // Apply force to OTHER particle via global atomic
        // WHY ATOMICS? Multiple threads might find the same OTHER particle.
        // Example: Particle 7 is a neighbor of particles 3, 5, and 12.
        // Threads for 3, 5, and 12 all try to update particle 7 simultaneously.
        // Without atomics, updates would race and overwrite each other (data loss).
        // atomicAdd ensures all three contributions are correctly summed.
        let forceOnOtherX = -separationX * forceMagnitudeOnOther;  // Newton's 3rd: opposite direction
        let forceOnOtherY = -separationY * forceMagnitudeOnOther;
        let deltaVxOtherFixed = i32(forceOnOtherX * FRAME_DT_REFERENCE * FIXED_POINT_SCALE);
        let deltaVyOtherFixed = i32(forceOnOtherY * FRAME_DT_REFERENCE * FIXED_POINT_SCALE);
        atomicAdd(&velocityDeltaFixed[otherOriginalIdx * 2u], deltaVxOtherFixed);
        atomicAdd(&velocityDeltaFixed[otherOriginalIdx * 2u + 1u], deltaVyOtherFixed);

        // The world pressure: the pair's resistance to compression, formed
        // apart from the species product above so the force multiplier does not
        // scale it. Mirrored by physics_core.pairImpulse, which the native
        // suite checks, down to this expression's grouping.
        //
        // Quantized once for the pair and negated for the other side, so the
        // two sides stay equal and opposite and the world gains no momentum
        // from the rounding. It is already over one reference frame, hence no
        // second FRAME_DT_REFERENCE at the atomics.
        let crowdPressureOnOther =
          crowdPressure(otherParticle.crowdDensity, params.pressureOnset);
        // Saturated here, before the proximity weight, so the pair's radial
        // slope below stays bounded by WORLD_PRESSURE_IMPULSE_MAX / R at every
        // distance. Mirrored by physics_core.worldPressureSum.
        let pressureSum = min(
          WORLD_PRESSURE_STIFFNESS * (crowdPressureOnThis + crowdPressureOnOther)
            * FRAME_DT_REFERENCE,
          WORLD_PRESSURE_IMPULSE_MAX);
        let pressureMagnitude = pressureSum * (1.0 - normalizedDist);
        let pressureVxFixed =
          i32(-pressureMagnitude * separationX * invDistance * FIXED_POINT_SCALE);
        let pressureVyFixed =
          i32(-pressureMagnitude * separationY * invDistance * FIXED_POINT_SCALE);
        // A pair's pressure integer outruns what one particle's fine word holds
        // once the crowd is deep, so each side's goes into both words.
        atomicAdd(&velocityDeltaFixed[thisOriginalIdx * 2u],
          pressureVxFixed & VELOCITY_FINE_MASK);
        atomicAdd(&velocityDeltaFixed[thisOriginalIdx * 2u + 1u],
          pressureVyFixed & VELOCITY_FINE_MASK);
        atomicAdd(&velocityCoarseFixed[thisOriginalIdx * 2u],
          pressureVxFixed >> VELOCITY_COARSE_SHIFT);
        atomicAdd(&velocityCoarseFixed[thisOriginalIdx * 2u + 1u],
          pressureVyFixed >> VELOCITY_COARSE_SHIFT);
        atomicAdd(&velocityDeltaFixed[otherOriginalIdx * 2u],
          (-pressureVxFixed) & VELOCITY_FINE_MASK);
        atomicAdd(&velocityDeltaFixed[otherOriginalIdx * 2u + 1u],
          (-pressureVyFixed) & VELOCITY_FINE_MASK);
        atomicAdd(&velocityCoarseFixed[otherOriginalIdx * 2u],
          (-pressureVxFixed) >> VELOCITY_COARSE_SHIFT);
        atomicAdd(&velocityCoarseFixed[otherOriginalIdx * 2u + 1u],
          (-pressureVyFixed) >> VELOCITY_COARSE_SHIFT);

        // The pair's contribution to each particle's summed stiffness D: the
        // saturated pressure sum's radial slope, the same for both sides,
        // plus each side's own species restoring slope (design.md D4).
        // Mirrored by physics_core.pairStiffnessSlope / balance_core.
        // addStiffness. THIS's share accumulates in a register and splits
        // once after the loop; OTHER's goes by atomic here, and the coarse
        // word only when the pair's slope reaches it — below the onset and
        // outside every species' restoring zone no add happens at all.
        let pressureSlope = pressureSum * invRadius;
        let stiffnessOnThis = pressureSlope + slopeOnThis;
        let stiffnessOnOther = pressureSlope + slopeOnOther;
        if (stiffnessOnThis > 0.0) {
          stiffnessAccum += stiffnessOnThis;
        }
        if (stiffnessOnOther > 0.0) {
          let stiffnessOtherFixed =
            i32(round(stiffnessOnOther * STIFFNESS_FIXED_POINT_SCALE));
          atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 1u],
            stiffnessOtherFixed & STIFFNESS_FINE_MASK);
          let stiffnessOtherCoarse = stiffnessOtherFixed >> STIFFNESS_COARSE_SHIFT;
          if (stiffnessOtherCoarse != 0) {
            atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 2u],
              stiffnessOtherCoarse);
          }
        }

        // The pair's contribution to C, the density-lag loop's source term
        // (design.md D5): K * FRAME_DT_REFERENCE * (6/R) * (1 - d/R) *
        // (phi'(rho_i)*rho_i + phi'(rho_j)*rho_j), identical for both sides
        // since neither phi' term singles out a receiver the way the species
        // slope does. THIS's share accumulates in a register and splits once
        // after the loop, like D's; OTHER's goes by atomic here.
        let crowdPressureDerivativeOther =
          crowdPressureDerivative(otherParticle.crowdDensity, params.pressureOnset);
        let loopSource = WORLD_PRESSURE_STIFFNESS * FRAME_DT_REFERENCE *
          (6.0 * invRadius) * proximityWeight *
          (crowdPressureDerivativeThis * thisParticle.crowdDensity +
            crowdPressureDerivativeOther * otherParticle.crowdDensity);
        if (loopSource > 0.0) {
          loopSourceAccum += loopSource;
          let loopSourceOtherFixed =
            i32(round(loopSource * STIFFNESS_FIXED_POINT_SCALE));
          atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 3u],
            loopSourceOtherFixed & STIFFNESS_FINE_MASK);
          let loopSourceOtherCoarse = loopSourceOtherFixed >> STIFFNESS_COARSE_SHIFT;
          if (loopSourceOtherCoarse != 0) {
            atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 4u],
              loopSourceOtherCoarse);
          }
        }

        // Symmetric density accumulation into two channels, colony
        // (species-gated) and crowd (ungated); what each answers and why they
        // stay separate: particle.wgsl's THREE DENSITIES block. Both share the
        // proximity weight above and differ only in the gate above them.
        //
        // CRITICAL: Half-neighbor iteration means each pair is processed ONCE.
        // Both particles must receive the contribution from this pair. Same
        // atomic pattern as velocity: write to OTHER immediately, accumulate
        // THIS in a register and write once at the end.
        crowdDensityAccum += proximityWeight;
        atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS],
          i32(proximityWeight * CROWD_DENSITY_FIXED_POINT_SCALE));

        if (otherParticle.species == thisParticle.species) {
          densityAccum += proximityWeight;

          let densityFixed = i32(proximityWeight * FIXED_POINT_SCALE);
          atomicAdd(&densityDeltaFixed[otherOriginalIdx], densityFixed);
        }
      }
    }
  }

  // Mouse interaction (left attracts, right repels)
  if (params.mouseLeftDown > 0.5 || params.mouseRightDown > 0.5) {
    var mouseOffsetX = params.mouseX - thisParticle.pos.x;
    var mouseOffsetY = params.mouseY - thisParticle.pos.y;

    if (mouseOffsetX > halfWorldWidth) { mouseOffsetX -= params.worldWidth; }
    else if (mouseOffsetX < -halfWorldWidth) { mouseOffsetX += params.worldWidth; }
    if (mouseOffsetY > halfWorldHeight) { mouseOffsetY -= params.worldHeight; }
    else if (mouseOffsetY < -halfWorldHeight) { mouseOffsetY += params.worldHeight; }

    let mouseDistSq = mouseOffsetX * mouseOffsetX + mouseOffsetY * mouseOffsetY;
    // params.mouseRange is the 300-unit base over the camera zoom, so the
    // influence disc keeps a constant on-screen size. Peak strength stays
    // 300 at every zoom; only the extent scales.
    if (mouseDistSq > 0.0 && mouseDistSq < params.mouseRange * params.mouseRange) {
      let mouseDist = sqrt(mouseDistSq);
      let mouseForce = 300.0 * (1.0 - mouseDist / params.mouseRange) / mouseDist;

      var mouseSign = 0.0;
      if (params.mouseLeftDown > 0.5) { mouseSign += 1.0; }
      if (params.mouseRightDown > 0.5) { mouseSign -= 1.0; }

      forceOnThisX += mouseOffsetX * mouseForce * mouseSign;
      forceOnThisY += mouseOffsetY * mouseForce * mouseSign;
    }
  }

  // Blast effect (double-click repellent explosion)
  if (params.blastStrength > 0.01) {
    var blastOffsetX = thisParticle.pos.x - params.blastX;
    var blastOffsetY = thisParticle.pos.y - params.blastY;

    if (blastOffsetX > halfWorldWidth) { blastOffsetX -= params.worldWidth; }
    else if (blastOffsetX < -halfWorldWidth) { blastOffsetX += params.worldWidth; }
    if (blastOffsetY > halfWorldHeight) { blastOffsetY -= params.worldHeight; }
    else if (blastOffsetY < -halfWorldHeight) { blastOffsetY += params.worldHeight; }

    let blastDistSq = blastOffsetX * blastOffsetX + blastOffsetY * blastOffsetY;
    if (blastDistSq > 0.0 && blastDistSq < BLAST_RANGE_SQ) {
      let blastDist = sqrt(blastDistSq);
      let blastForce = params.blastStrength * 3000.0 * (1.0 - blastDist / BLAST_RANGE) / max(blastDist, 10.0);
      forceOnThisX += blastOffsetX * blastForce;
      forceOnThisY += blastOffsetY * blastForce;
    }
  }

  // Apply accumulated force to THIS particle via single atomic
  // Why atomic for THIS? Other threads might have added forces to us while we
  // were processing (half-neighbor symmetry works both ways).
  // Per reference frame, like every writer: integrate applies the frame factor.
  let deltaVxThisFixed = i32(forceOnThisX * FRAME_DT_REFERENCE * FIXED_POINT_SCALE);
  let deltaVyThisFixed = i32(forceOnThisY * FRAME_DT_REFERENCE * FIXED_POINT_SCALE);
  atomicAdd(&velocityDeltaFixed[thisOriginalIdx * 2u], deltaVxThisFixed);
  atomicAdd(&velocityDeltaFixed[thisOriginalIdx * 2u + 1u], deltaVyThisFixed);

  // Temporal smoothing happens in integrate pass (needs previous density value).
  let densityThisFixed = i32(densityAccum * FIXED_POINT_SCALE);
  atomicAdd(&densityDeltaFixed[thisOriginalIdx], densityThisFixed);

  atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS],
    i32(crowdDensityAccum * CROWD_DENSITY_FIXED_POINT_SCALE));

  // THIS particle's summed stiffness, split once rather than per pair
  // (forces-sph.wgsl:317-322 splits a register the same way). Below the
  // onset stiffnessAccum stays exactly 0 and no add happens.
  if (stiffnessAccum > 0.0) {
    let stiffnessThisFixed =
      i32(round(stiffnessAccum * STIFFNESS_FIXED_POINT_SCALE));
    atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 1u],
      stiffnessThisFixed & STIFFNESS_FINE_MASK);
    let stiffnessThisCoarse = stiffnessThisFixed >> STIFFNESS_COARSE_SHIFT;
    if (stiffnessThisCoarse != 0) {
      atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 2u],
        stiffnessThisCoarse);
    }
  }

  // THIS particle's summed loop source C, split the same way.
  if (loopSourceAccum > 0.0) {
    let loopSourceThisFixed =
      i32(round(loopSourceAccum * STIFFNESS_FIXED_POINT_SCALE));
    atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 3u],
      loopSourceThisFixed & STIFFNESS_FINE_MASK);
    let loopSourceThisCoarse = loopSourceThisFixed >> STIFFNESS_COARSE_SHIFT;
    if (loopSourceThisCoarse != 0) {
      atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 4u],
        loopSourceThisCoarse);
    }
  }
}
