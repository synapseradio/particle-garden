// Applies the summed velocity and density deltas and moves each particle.
// Density resolves here, not in forces: forces visits each pair once and both
// sides accumulate through atomics.

//! import particle
//! import fixed_point
//! import integration_params
//! import crowd

//! bindings

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn integrate(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let particleIdx = globalId.x;

  if (particleIdx >= params.particleCount) {
    return;
  }

  var p = particles[particleIdx];

  // Every writer accumulates per reference frame; the force gain below is the
  // only place frameFactor enters the velocity.
  let deltaVx = (f32(velocityDeltaFixed[particleIdx * 2u]) +
    f32(velocityCoarseFixed[particleIdx * 2u]) * VELOCITY_COARSE_UNIT) *
    INV_FIXED_POINT_SCALE;
  let deltaVy = (f32(velocityDeltaFixed[particleIdx * 2u + 1u]) +
    f32(velocityCoarseFixed[particleIdx * 2u + 1u]) * VELOCITY_COARSE_UNIT) *
    INV_FIXED_POINT_SCALE;

  let deltaDensityFixed = densityDeltaFixed[particleIdx];
  let deltaDensity = f32(deltaDensityFixed) * INV_FIXED_POINT_SCALE;

  let smoothedDensity = p.density * params.densityCarry + deltaDensity * (1.0 - params.densityCarry);
  p.density = smoothedDensity;

  // Resolved like colony density, at its own scale (see fixed_point.wgsl).
  // Smoothed, since a flickering density would flicker the crowding cap's force
  // law.
  let deltaCrowdDensity =
    f32(crowdDensityDeltaFixed[particleIdx * CROWD_DENSITY_DELTA_WORDS]) * CROWD_DENSITY_INV_FIXED_POINT_SCALE;
  p.crowdDensity = p.crowdDensity * params.densityCarry +
    deltaCrowdDensity * (1.0 - params.densityCarry);

  // Summed pair stiffness D, from the crowd buffer's two stiffness words. s_D
  // is 1 unless one step would carry frameFactor * 2 * forceGain * D past
  // params.stepBound (folded in on the host). It scales the species pair force
  // alone, the term D measures; carried velocity, the mouse and every other
  // writer pass at full strength. Mirrors physics_core.stepLimit.
  let stiffness = (f32(crowdDensityDeltaFixed[particleIdx * CROWD_DENSITY_DELTA_WORDS + 1u]) +
    f32(crowdDensityDeltaFixed[particleIdx * CROWD_DENSITY_DELTA_WORDS + 2u]) * STIFFNESS_COARSE_UNIT) *
    STIFFNESS_INV_FIXED_POINT_SCALE;
  let stiffnessReach = 2.0 * params.frameFactor * params.forceGain * stiffness;
  let stepLimit = select(1.0, params.stepBound / stiffnessReach,
    stiffnessReach > params.stepBound);

  let speciesVx = f32(crowdDensityDeltaFixed[particleIdx * CROWD_DENSITY_DELTA_WORDS + 3u]) *
    INV_FIXED_POINT_SCALE;
  let speciesVy = f32(crowdDensityDeltaFixed[particleIdx * CROWD_DENSITY_DELTA_WORDS + 4u]) *
    INV_FIXED_POINT_SCALE;

  // Unsmoothed: the Tait equation of state wants this frame's density, and
  // smoothing lags the pressure behind the compression. Decoded at the density
  // scale: forces-sph.wgsl encodes it coarser to keep MAX_PARTICLES neighbours
  // inside an i32, so INV_FIXED_POINT_SCALE would give a wrong number.
  p.sphDensity =
    f32(sphDensityDeltaFixed[particleIdx]) * SPH_DENSITY_INV_FIXED_POINT_SCALE;

  var newVelX = params.friction * p.vel.x +
    params.forceGain * (deltaVx + stepLimit * speciesVx);
  var newVelY = params.friction * p.vel.y +
    params.forceGain * (deltaVy + stepLimit * speciesVy);

  // The cap bounds travel per reference frame; newVel carries that unit, so the
  // curve takes the speed directly. Mirrors
  // physics_core.integrateVelocityFromDelta.
  let speed = sqrt(newVelX * newVelX + newVelY * newVelY);
  let softCapThreshold = params.maxVelocity * 0.5;
  if (speed > softCapThreshold && speed > 0.0) {
    let excess = speed - softCapThreshold;
    let compressedSpeed = softCapThreshold + log(1.0 + excess);
    let cappedSpeed = min(compressedSpeed, params.maxVelocity);
    let scale = cappedSpeed / speed;
    newVelX *= scale;
    newVelY *= scale;
  }

  p.vel.x = newVelX;
  p.vel.y = newVelY;

  // Velocity is travel per reference frame; a substep spans frameFactor of them.
  var newPosX = p.pos.x + params.frameFactor * newVelX;
  var newPosY = p.pos.y + params.frameFactor * newVelY;

  if (newPosX < 0.0) {
    newPosX += params.worldWidth;
  } else if (newPosX >= params.worldWidth) {
    newPosX -= params.worldWidth;
  }

  if (newPosY < 0.0) {
    newPosY += params.worldHeight;
  } else if (newPosY >= params.worldHeight) {
    newPosY -= params.worldHeight;
  }

  p.pos.x = newPosX;
  p.pos.y = newPosY;

  particles[particleIdx] = p;
}
