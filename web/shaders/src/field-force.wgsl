// Pushes particles along the reaction-diffusion field gradient.
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#field-forcewgsl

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

  // This species' signed tropism. Packed four species per vec4, the same
  // arithmetic forces.wgsl uses to reach an attraction-matrix entry.
  let tropism =
    chemistry.tropism[particle.species / 4u][particle.species % 4u];

  // Direction lives in the tropism sign; magnitude in fieldForceScale.
  let force = gradient * params.fieldForceScale * tropism;

  // ACCUMULATE, never overwrite. Four other passes write the same buffer, and
  // integrate must see the sum of all five. The frame clears velocityDelta
  // once at the top, before any contributor runs.
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u],
    i32(force.x * FIXED_POINT_SCALE));
  atomicAdd(&velocityDeltaFixed[particleIdx * 2u + 1u],
    i32(force.y * FIXED_POINT_SCALE));
}
