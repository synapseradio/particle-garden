// What the bodies do to the particles: a pull toward each body's surface, and a hold across it.
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#body-forcewgsl

//! import particle
//! import fixed_point
//! import grid_params
//! import body
//! import body_params

@group(0) @binding(0) var<uniform> grid: GridParams;
@group(0) @binding(1) var<storage, read> particles: array<Particle>;
@group(0) @binding(2) var<storage, read> bodies: array<Body>;
@group(0) @binding(3) var<storage, read> envelope: array<f32>;
@group(0) @binding(4) var<storage, read_write> velocityDeltaFixed: array<atomic<i32>>;
@group(0) @binding(5) var<uniform> params: BodyParams;
@group(0) @binding(6) var<storage, read_write> bodyAccum: array<atomic<i32>>;

// The shortest displacement across a torus. A body's reach is not bounded by a
// grid cell, so this takes the full extent rather than the half-size form
// camera_transform's note describes.
fn bodyMinimumImage(delta: f32, size: f32) -> f32 {
  let half = size * 0.5;
  if (delta > half) {
    return delta - size;
  }
  if (delta < -half) {
    return delta + size;
  }
  return delta;
}

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn applyBodyForce(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let particleIdx = globalId.x;

  if (particleIdx >= grid.particleCount) {
    return;
  }

  let position = particles[particleIdx].pos;
  let world = vec2<f32>(params.worldW, params.worldH);
  var total = vec2<f32>(0.0, 0.0);

  for (var slot = 0u; slot < params.count; slot = slot + 1u) {
    let presence = envelope[slot];
    // Zero is an ordinary value of the envelope and no threshold is compared
    // against it: a free slot and an expired body both carry exactly zero, and
    // a living body contributes whatever it says, however small.
    if (presence == 0.0) {
      continue;
    }

    let body = bodies[slot];
    let toPoint = vec2<f32>(
      bodyMinimumImage(position.x - body.centerX, world.x),
      bodyMinimumImage(position.y - body.centerY, world.y));
    let cosA = cos(body.angle);
    let sinA = sin(body.angle);
    // rot(-angle): into the body's own frame.
    let local = vec2<f32>(
      toPoint.x * cosA + toPoint.y * sinA,
      -toPoint.x * sinA + toPoint.y * cosA);

    let semiX = body.radius;
    let semiY = body.radius * body.anisotropy;
    let unit = vec2<f32>(local.x / semiX, local.y / semiY);
    let unitLength = length(unit);
    let smaller = min(semiX, semiY);
    let distance = (unitLength - 1.0) * smaller;

    // Dividing a second time by each semi-axis is what tilts the normal away
    // from the radius on an ellipse.
    var gradient = vec2<f32>(unit.x / semiX, unit.y / semiY);
    let gradientLength = length(gradient);
    if (gradientLength > 0.0) {
      gradient = gradient / gradientLength;
    } else {
      // Dead centre: no direction is outward. Any unit vector keeps this
      // finite, where a normalize would hand every later term a NaN.
      gradient = vec2<f32>(1.0, 0.0);
    }
    let normal = vec2<f32>(
      gradient.x * cosA - gradient.y * sinA,
      gradient.x * sinA + gradient.y * cosA);

    let spanned = abs(distance) / body.bandWidth;
    // PROXIMITY acts inside the band and pulls toward the surface from either
    // side, easing to zero with zero slope at the band's edge, so a particle
    // drifting across that edge feels neither a step nor a corner.
    let towardSurface = -sign(distance) * body.proximity *
      smoothstep(0.0, 1.0, 1.0 - spanned);
    // ENCLOSURE is one signed strength read against the distance's sign:
    // positive acts on what is outside and pushes it in, negative acts on what
    // is inside and pushes it out. It rises to full at the band's edge and
    // falls to exactly zero at twice the band, with zero slope at the surface,
    // the edge and the reach's end; past that a body hands a particle nothing.
    let actingSide = select(0.0, 1.0, distance * sign(body.enclosure) >= 0.0);
    let holding = -body.enclosure * actingSide *
      smoothstep(0.0, 1.0, 1.0 - abs(spanned - 1.0));

    let contribution = normal * (towardSurface + holding) * presence * params.strength;
    total = total + contribution;

    // EQUAL AND OPPOSITE, before any damping or cap: the reaction is the
    // negation of what the particle just received, so this pass cannot give a
    // push the body does not feel. The lever arm is the same minimum-image
    // displacement the force was evaluated over, which is what makes the torque
    // finite on a torus.
    let reaction = -contribution;
    atomicAdd(&bodyAccum[slot * 3u],
      i32(reaction.x * params.forceScale));
    atomicAdd(&bodyAccum[slot * 3u + 1u],
      i32(reaction.y * params.forceScale));
    atomicAdd(&bodyAccum[slot * 3u + 2u],
      i32((toPoint.x * reaction.y - toPoint.y * reaction.x) *
        params.torqueScale));
  }

  // ACCUMULATE, never overwrite: four other passes write this buffer and
  // integrate must see the sum of all of them.
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u],
    i32(total.x * FIXED_POINT_SCALE));
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u + 1u],
    i32(total.y * FIXED_POINT_SCALE));
}
