// Species forces and both density channels. Each pair is visited once and
// applied to both sides through atomics, over the sorted buffer so the sweep
// touches memory sequentially.
//
// For particle i the sweep visits its own cell (only j > i), the cell to the
// right, and the three cells of the bottom row; the top row is skipped because
// those particles visit i.

//! import particle
//! import fixed_point
//! import sim_params
//! import crowd

// Fixed-point atomic accumulators (scales in fixed_point.wgsl). The crowd
// density channel counts every neighbour with no species gate; the stiffness
// words carry the summed pair slope D that integrate.wgsl's step limit reads,
// and the species words the pair force it scales.
//! bindings

const MIN_DISTANCE_SQ: f32 = {{TUNABLE_MIN_DISTANCE_SQ}};  // Prevents division-by-zero when particles overlap
const BLAST_RANGE_SQ: f32 = {{TUNABLE_BLAST_RANGE_SQ}};
const BLAST_RANGE: f32 = {{TUNABLE_BLAST_RANGE}};

// One pair's species law at its distance, before either side's attraction a
// and crowding c: a side's force is force + a*gain*c and its slope in
// normalized distance dForce + a*dGain*c. Mirrors physics_core's
// polynomialForce, exponentialForce, polynomialRestoringSlope and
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
// entry makes that term repulsive and the gate leaves it at full strength:
// damping repulsion would partly cancel the cap the term serves.
fn sideCrowding(attraction: f32, attenuation: f32) -> f32 {
  return select(1.0, attenuation, attraction > 0.0);
}

fn sideForce(law: PairLaw, attraction: f32, attenuation: f32) -> f32 {
  return law.force + attraction * law.gain * sideCrowding(attraction, attenuation);
}

// The positive part of the side's force slope over one reference frame, its
// share of D.
fn sideRestoringSlope(law: PairLaw, attraction: f32, attenuation: f32,
    forceMultiplier: f32, invRadius: f32) -> f32 {
  let slope = law.dForce +
    attraction * law.dGain * sideCrowding(attraction, attenuation);
  return max(0.0, forceMultiplier * FRAME_DT_REFERENCE * invRadius * slope);
}

// The fraction of its attraction a particle keeps at this local density.
// Mirrors physics_core.crowdingAttenuation. Logarithmic because the range that
// matters spans two orders of magnitude. At strength 0, the shipped value, the
// formula gives exactly 1, so the per-pair log is skipped.
fn crowdingAttenuation(density: f32, strength: f32) -> f32 {
  if (strength == 0.0) {
    return 1.0;
  }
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

  var forceOnThisX = 0.0;
  var forceOnThisY = 0.0;
  var densityAccum = 0.0;
  var crowdDensityAccum = 0.0;
  var stiffnessAccum = 0.0;
  var speciesOnThisX = 0.0;
  var speciesOnThisY = 0.0;

  // Accumulate only: the frame clears velocityDelta and both density deltas
  // before anything writes them (sim_registry.buildFrame), so a self-reset here
  // would erase what a co-running contributor already added.

  // Hoisted: this particle's density is constant across the loop. Each side of
  // a pair is attenuated by the density of the particle receiving the force, so
  // the other side's is computed per pair.
  let attenuationOnThis =
    crowdingAttenuation(thisParticle.crowdDensity, params.crowdingStrength) *
    crowdOnsetFade(thisParticle.crowdDensity, params.crowdOnset);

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

    let cellEnd = cellStart + particlesInCell;
    // Same cell: only other > this, so the walk starts past this particle.
    let walkStart = select(cellStart,
      max(cellStart, i32(thisSortedIdx) + 1), neighborIdx == 0);

    for (var otherSortedIdx: i32 = walkStart; otherSortedIdx < cellEnd; otherSortedIdx++) {
      if (u32(otherSortedIdx) == thisSortedIdx) {
        continue;
      }

      let otherParticle = particlesSorted[otherSortedIdx];

      let separationX = (otherParticle.pos.x + toroidalOffsetX) - thisParticle.pos.x;
      let separationY = (otherParticle.pos.y + toroidalOffsetY) - thisParticle.pos.y;
      let distanceSq = separationX * separationX + separationY * separationY;

      if (distanceSq > 0.0 && distanceSq < radiusSq) {
        // Loaded only for a pair in range: the five cells hold about three
        // times the half-disc the radius reaches.
        let otherOriginalIdx = sortedToOriginal[otherSortedIdx];
        let clampedDistSq = max(distanceSq, MIN_DISTANCE_SQ);
        let distance = sqrt(clampedDistSq);
        let invDistance = 1.0 / distance;
        let normalizedDist = distance * invRadius;
        let proximityWeight = 1.0 - normalizedDist;

        // Asymmetric: Red may attract Blue while Blue repels Red.
        let matrixIdxThisToOther = thisParticle.species * MAX_SPECIES + otherParticle.species;
        let matrixIdxOtherToThis = otherParticle.species * MAX_SPECIES + thisParticle.species;
        let attractionThisToOther = params.attractionMatrix[matrixIdxThisToOther / 4u][matrixIdxThisToOther % 4u];
        let attractionOtherToThis = params.attractionMatrix[matrixIdxOtherToThis / 4u][matrixIdxOtherToThis % 4u];

        let attenuationOnOther =
          crowdingAttenuation(otherParticle.crowdDensity, params.crowdingStrength) *
          crowdOnsetFade(otherParticle.crowdDensity, params.crowdOnset);

        var law: PairLaw;
        if (params.forceModel == 1u) {
          law = exponentialPairLaw(normalizedDist, params.expAlpha, params.expBeta);
        } else {
          law = polynomialPairLaw(normalizedDist, params.repulsionEnd,
            params.attractionPeak);
        }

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

        // THIS's share accumulates in a register (this thread owns it); OTHER
        // is a neighbour of several threads, so its share goes through an atomic.
        speciesOnThisX += separationX * forceMagnitudeOnThis;
        speciesOnThisY += separationY * forceMagnitudeOnThis;
        let forceOnOtherX = -separationX * forceMagnitudeOnOther;
        let forceOnOtherY = -separationY * forceMagnitudeOnOther;
        atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 3u],
          i32(forceOnOtherX * FRAME_DT_REFERENCE * FIXED_POINT_SCALE));
        atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 4u],
          i32(forceOnOtherY * FRAME_DT_REFERENCE * FIXED_POINT_SCALE));

        // Mirrors balance_core.addStiffness. THIS's share accumulates in a
        // register and splits once after the loop; OTHER's goes by atomic, the
        // coarse word only when the slope reaches it.
        if (slopeOnThis > 0.0) {
          stiffnessAccum += slopeOnThis;
        }
        if (slopeOnOther > 0.0) {
          let stiffnessOtherFixed =
            i32(round(slopeOnOther * STIFFNESS_FIXED_POINT_SCALE));
          atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 1u],
            stiffnessOtherFixed & STIFFNESS_FINE_MASK);
          let stiffnessOtherCoarse = stiffnessOtherFixed >> STIFFNESS_COARSE_SHIFT;
          if (stiffnessOtherCoarse != 0) {
            atomicAdd(&crowdDensityDeltaFixed[otherOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 2u],
              stiffnessOtherCoarse);
          }
        }

        // Colony density is species-gated and crowd density is not;
        // particle.wgsl's THREE DENSITIES block says why they stay separate.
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

  // Left attracts, right repels.
  if (params.mouseLeftDown > 0.5 || params.mouseRightDown > 0.5) {
    var mouseOffsetX = params.mouseX - thisParticle.pos.x;
    var mouseOffsetY = params.mouseY - thisParticle.pos.y;

    if (mouseOffsetX > halfWorldWidth) { mouseOffsetX -= params.worldWidth; }
    else if (mouseOffsetX < -halfWorldWidth) { mouseOffsetX += params.worldWidth; }
    if (mouseOffsetY > halfWorldHeight) { mouseOffsetY -= params.worldHeight; }
    else if (mouseOffsetY < -halfWorldHeight) { mouseOffsetY += params.worldHeight; }

    let mouseDistSq = mouseOffsetX * mouseOffsetX + mouseOffsetY * mouseOffsetY;
    // params.mouseRange is the 300-unit base over the camera zoom, so the disc
    // keeps a constant on-screen size; peak strength is the same at every zoom.
    if (mouseDistSq > 0.0 && mouseDistSq < params.mouseRange * params.mouseRange) {
      let mouseDist = sqrt(mouseDistSq);
      let mouseForce = {{MOUSE_FORCE_PEAK}} * (1.0 - mouseDist / params.mouseRange) / mouseDist;

      var mouseSign = 0.0;
      if (params.mouseLeftDown > 0.5) { mouseSign += 1.0; }
      if (params.mouseRightDown > 0.5) { mouseSign -= 1.0; }

      forceOnThisX += mouseOffsetX * mouseForce * mouseSign;
      forceOnThisY += mouseOffsetY * mouseForce * mouseSign;
    }
  }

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
      let blastForce = params.blastStrength * {{BLAST_FORCE_PEAK}} * (1.0 - blastDist / BLAST_RANGE) /
        max(blastDist, {{BLAST_DISTANCE_FLOOR}});
      forceOnThisX += blastOffsetX * blastForce;
      forceOnThisY += blastOffsetY * blastForce;
    }
  }

  // Atomic because other threads may have added forces to this particle
  // (half-neighbor symmetry works both ways). Per reference frame, like every
  // writer: integrate applies the frame factor.
  atomicAdd(&velocityDeltaFixed[thisOriginalIdx * 2u],
    i32(forceOnThisX * FRAME_DT_REFERENCE * FIXED_POINT_SCALE));
  atomicAdd(&velocityDeltaFixed[thisOriginalIdx * 2u + 1u],
    i32(forceOnThisY * FRAME_DT_REFERENCE * FIXED_POINT_SCALE));
  atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 3u],
    i32(speciesOnThisX * FRAME_DT_REFERENCE * FIXED_POINT_SCALE));
  atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS + 4u],
    i32(speciesOnThisY * FRAME_DT_REFERENCE * FIXED_POINT_SCALE));

  // Temporal smoothing happens in integrate, which has the previous density.
  let densityThisFixed = i32(densityAccum * FIXED_POINT_SCALE);
  atomicAdd(&densityDeltaFixed[thisOriginalIdx], densityThisFixed);

  atomicAdd(&crowdDensityDeltaFixed[thisOriginalIdx * CROWD_DENSITY_DELTA_WORDS],
    i32(crowdDensityAccum * CROWD_DENSITY_FIXED_POINT_SCALE));

  // Split once rather than per pair; stiffnessAccum stays 0 outside every
  // species' restoring zone, so no add happens.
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
}
