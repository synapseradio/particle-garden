// What the bodies do to the particles: a pull toward each body's surface, and a hold across it.

//! import particle
//! import fixed_point
//! import grid_params
//! import body
//! import body_params

//! bindings

// Shortest displacement across a torus over the full extent: a body's reach is
// not bounded by a grid cell, unlike camera_transform's half-size form.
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
    // Zero is an ordinary envelope value with no threshold: a living body
    // contributes whatever it says, however small.
    if (presence == 0.0) {
      continue;
    }

    let body = bodies[slot];
    let toPoint = vec2<f32>(
      bodyMinimumImage(position.x - body.centerX, world.x),
      bodyMinimumImage(position.y - body.centerY, world.y));
    let cosA = cos(body.angle);
    let sinA = sin(body.angle);
    let local = vec2<f32>(
      toPoint.x * cosA + toPoint.y * sinA,
      -toPoint.x * sinA + toPoint.y * cosA);

    let semiX = body.radius;
    let semiY = body.radius * body.anisotropy;
    let unit = vec2<f32>(local.x / semiX, local.y / semiY);
    let unitLength = length(unit);
    let smaller = min(semiX, semiY);
    let distance = (unitLength - 1.0) * smaller;

    // Dividing by each semi-axis a second time tilts the normal away from the
    // radius on an ellipse.
    var gradient = vec2<f32>(unit.x / semiX, unit.y / semiY);
    let gradientLength = length(gradient);
    if (gradientLength > 0.0) {
      gradient = gradient / gradientLength;
    } else {
      // Dead centre has no outward direction; a unit vector keeps this finite
      // where normalize would give NaN.
      gradient = vec2<f32>(1.0, 0.0);
    }
    let normal = vec2<f32>(
      gradient.x * cosA - gradient.y * sinA,
      gradient.x * sinA + gradient.y * cosA);

    let spanned = abs(distance) / body.bandWidth;
    // Proximity pulls toward the surface from either side, easing to zero with
    // zero slope at the band's edge, so crossing it feels no step or corner.
    let towardSurface = -sign(distance) * body.proximity *
      smoothstep(0.0, 1.0, 1.0 - spanned);
    // Enclosure is one signed strength read against the distance's sign:
    // positive pushes what is outside in, negative pushes what is inside out.
    // It peaks at the band's edge and falls to zero at twice the band, with
    // zero slope at the surface, the edge and the reach's end.
    let actingSide = select(0.0, 1.0, distance * sign(body.enclosure) >= 0.0);
    let holding = -body.enclosure * actingSide *
      smoothstep(0.0, 1.0, 1.0 - abs(spanned - 1.0));

    let contribution = normal * (towardSurface + holding) * presence * params.strength;
    total = total + contribution;

    // Equal and opposite, before any damping or cap: the body feels every push
    // it gives. The lever arm is the minimum-image displacement, which keeps
    // the torque finite on a torus.
    let reaction = -contribution;
    atomicAdd(&bodyAccum[slot * 3u],
      i32(reaction.x * params.forceScale));
    atomicAdd(&bodyAccum[slot * 3u + 1u],
      i32(reaction.y * params.forceScale));
    atomicAdd(&bodyAccum[slot * 3u + 2u],
      i32((toPoint.x * reaction.y - toPoint.y * reaction.x) *
        params.torqueScale));
  }

  // Accumulate, never overwrite: other passes write this buffer and integrate
  // reads the sum.
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u],
    i32(total.x * FIXED_POINT_SCALE));
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u + 1u],
    i32(total.y * FIXED_POINT_SCALE));
}
