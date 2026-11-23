// Folds the particle deposits into the field texture.

//! import fixed_point
//! import field_grid

// aliveCells counts the cells above the aliveness threshold; the frame clears
// it at its top, so it is one frame stale.
//! bindings

const RD_DEPOSIT_CELL_MAX: f32 = {{RD_DEPOSIT_CELL_MAX}};
const RD_DEPOSIT_FRAME_SCALE: f32 = {{RD_DEPOSIT_FRAME_SCALE}};
const FIELD_ALIVE_THRESHOLD: f32 = {{FIELD_ALIVE_THRESHOLD}};

@compute @workgroup_size({{WORKGROUP_SIZE_FIELD_X}}, {{WORKGROUP_SIZE_FIELD_Y}}, 1)
fn resolveField(@builtin(global_invocation_id) globalId: vec3<u32>) {
  let cellX = globalId.x;
  let cellY = globalId.y;
  if (cellX >= FIELD_DIMS_U.x || cellY >= FIELD_DIMS_U.y) {
    return;
  }

  let coord = vec2<i32>(i32(cellX), i32(cellY));
  // x activator, y inhibitor, zw reserved.
  let current = textureLoad(srcField, coord, 0);

  // field-deposit.wgsl writes with the same fieldCellIndex addressing.
  let cellIndex = fieldCellIndex(coord);
  // Mirrors field_core.resolveCellDeposit: cap, scale, fold, floor. The cap
  // is on what arrives, since nothing bounds how many particles share a cell.
  // The frame scale keeps the deposit rate per field step invariant under the
  // step count: the fold lands once per frame while the reaction runs 1 + that
  // count steps.
  let depositB = RD_DEPOSIT_FRAME_SCALE * min(
    f32(atomicLoad(&fieldDeposit[cellIndex])) * INV_FIXED_POINT_SCALE,
    RD_DEPOSIT_CELL_MAX);

  // This pass owns the deposit buffer's reset: one thread owns each cell, so a
  // plain store is race-free and no frame-level clear is needed.
  atomicStore(&fieldDeposit[cellIndex], 0);

  // WebGPU does not permit rg16float as a write-only storage format
  // (https://www.w3.org/TR/webgpu/#plain-color-formats), so .b and .a are
  // allocated and carried through.
  // The cap bounds only from above, so enough eroders sharing a cell would
  // drive the inhibitor negative without the floor.
  let resolvedInhibitor = max(0.0, current.y + depositB);
  textureStore(dstField, coord,
    vec4<f32>(current.x, resolvedInhibitor, current.z, current.w));

  if (resolvedInhibitor > FIELD_ALIVE_THRESHOLD) {
    atomicAdd(&aliveCells[0], 1u);
  }
}
