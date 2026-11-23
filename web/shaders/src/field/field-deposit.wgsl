// Particles splat inhibitor into the reaction-diffusion field.

//! import particle
//! import fixed_point
//! import grid_params
//! import field_params
//! import species_chemistry
//! import field_grid

//! bindings

// Mirrors field_core.depositSplatWeight and its normalization. The deposit
// spreads over a disc because coherence, not magnitude, escapes Gray-Scott's
// trivial fixed point: tests/test_field_core.nim measures a single-cell deposit
// failing to ignite at any amplitude the slider offers. The weights are
// normalized, so widening the kernel redistributes and never amplifies past
// the ceiling RD_DEPOSIT_MAX was measured against.
const SPLAT_RADIUS: f32 = {{RD_DEPOSIT_SPLAT_RADIUS}};
const SPLAT_EXTENT: i32 = {{RD_DEPOSIT_SPLAT_EXTENT}};
const SPLAT_SIGMA: f32 = {{RD_DEPOSIT_SPLAT_SIGMA}};
const SPLAT_NORMALIZATION: f32 = {{RD_DEPOSIT_SPLAT_NORMALIZATION}};

@compute @workgroup_size({{WORKGROUP_SIZE}}, 1, 1)
fn depositField(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let particleIdx = globalId.x;

  // Threads past the active count own no particle.
  if (particleIdx >= grid.particleCount) {
    return;
  }

  let particle = particles[particleIdx];

  let secretion =
    chemistry.secretion[particle.species / 4u][particle.species % 4u];
  let speciesDeposit = params.depositAmount * secretion;

  let cell = fieldCellFor(particle.pos,
    vec2<f32>(grid.worldWidth, grid.worldHeight));
  // The field wraps, so a colony on the world edge deposits across the seam.
  for (var offsetY: i32 = -SPLAT_EXTENT; offsetY <= SPLAT_EXTENT; offsetY++) {
    for (var offsetX: i32 = -SPLAT_EXTENT; offsetX <= SPLAT_EXTENT; offsetX++) {
      let distSq = f32(offsetX * offsetX + offsetY * offsetY);
      if (distSq > SPLAT_RADIUS * SPLAT_RADIUS) {
        continue;
      }
      let weight = exp(-distSq /
        (2.0 * SPLAT_SIGMA * SPLAT_SIGMA)) / SPLAT_NORMALIZATION;
      let splat = fieldWrap(cell + vec2<i32>(offsetX, offsetY));
      let depositFixed = i32(speciesDeposit * weight * FIXED_POINT_SCALE);
      atomicAdd(&fieldDeposit[fieldCellIndex(splat)], depositFixed);
    }
  }
}
