// Pushes particles along the reaction-diffusion field gradient.

//! import particle
//! import fixed_point
//! import grid_params
//! import field_params
//! import species_chemistry
//! import field_grid

//! bindings

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn applyFieldForce(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let particleIdx = globalId.x;

  if (particleIdx >= grid.particleCount) {
    return;
  }

  let particle = particles[particleIdx];

  let cell = fieldCellFor(particle.pos,
    vec2<f32>(grid.worldWidth, grid.worldHeight));
  let gradient = fieldInhibitorGradient(field, cell);

  let tropism =
    chemistry.tropism[particle.species / 4u][particle.species % 4u];

  let force = gradient * params.fieldForceScale * tropism;

  // Accumulate, never overwrite: other passes write this buffer and integrate
  // reads the sum. The frame clears it once, before any contributor runs.
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u],
    i32(force.x * FIXED_POINT_SCALE));
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u + 1u],
    i32(force.y * FIXED_POINT_SCALE));
}
