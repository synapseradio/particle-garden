// The crowd moves the body back: one thread per body, semi-implicit Euler on the accumulated reaction.

//! import body
//! import body_params

//! bindings

// Matches body_core.wrapToTorus.
fn wrapToTorus(position: f32, size: f32) -> f32 {
  var wrapped = position % size;
  if (wrapped < 0.0) {
    wrapped = wrapped + size;
  }
  return wrapped;
}

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn integrateBodies(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let slot = globalId.x;

  if (slot >= params.count) {
    return;
  }

  // A free slot and an expired body both read zero presence; the next ignition
  // overwrites the record.
  if (envelope[slot] == 0.0) {
    return;
  }

  var body = bodies[slot];

  let force = vec2<f32>(
    f32(bodyAccum[slot * 3u]) / params.forceScale,
    f32(bodyAccum[slot * 3u + 1u]) / params.forceScale) * params.frames;
  let torque = f32(bodyAccum[slot * 3u + 2u]) / params.torqueScale *
    params.frames;

  // The caps bound one substep's change to a body, not what a player may ask
  // for: a larger crowd still pushes harder but cannot teleport the body.
  var change = force * body.invMass;
  let allowance = params.maxSpeedChange * params.frames;
  let asked = length(change);
  if (asked > allowance) {
    change = change * allowance / asked;
  }
  let spinAllowance = params.maxSpinChange * params.frames;
  let changeSpin = clamp(torque * body.invInertia,
    -spinAllowance, spinAllowance);

  let velocity = (vec2<f32>(body.velX, body.velY) + change) *
    pow(params.linearDamping, params.frames);
  let spin = (body.angVel + changeSpin) *
    pow(params.angularDamping, params.frames);

  body.velX = velocity.x;
  body.velY = velocity.y;
  body.angVel = spin;
  body.centerX = wrapToTorus(body.centerX + velocity.x * params.dtSeconds,
    params.worldW);
  body.centerY = wrapToTorus(body.centerY + velocity.y * params.dtSeconds,
    params.worldH);
  body.angle = body.angle + spin * params.dtSeconds;

  bodies[slot] = body;
}
