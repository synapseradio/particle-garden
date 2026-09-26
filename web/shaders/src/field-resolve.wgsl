// Folds the particle deposits into the field texture.
// See https://github.com/synapseradio/particle-garden/blob/main/web/shaders/README.md#field-resolvewgsl

//! import fixed_point
//! import field_grid

@group(0) @binding(0) var srcField: texture_2d<f32>;
// rgba16float format rationale: field_grid.wgsl.
@group(0) @binding(1) var dstField: texture_storage_2d<rgba16float, write>;
@group(0) @binding(2) var<storage, read_write> fieldDeposit: array<atomic<i32>>;
// One u32 census the frame clears at its top; each cell above the aliveness
// threshold adds one. Written here because this is the per-cell pass that
// already reads the resolved inhibitor. One frame stale.
@group(0) @binding(3) var<storage, read_write> aliveCells: array<atomic<u32>>;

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
  // .x = activator, .y = inhibitor, .zw = reserved state channels.
  let current = textureLoad(srcField, coord, 0);

  // One i32 per cell: fieldCellIndex is the same addressing field-deposit.wgsl
  // writes with, shared through field_grid so the two sides cannot disagree.
  // See that file for what a second channel would cost on both sides.
  let cellIndex = fieldCellIndex(coord);
  // Mirrors field_core.resolveCellDeposit in the same order: cap, scale,
  // fold, floor. RD_DEPOSIT_MAX bounds one particle; nothing bounds how many
  // share a cell, so an input that gathers a crowd into one place drives this
  // past the range explicit Euler integrates stably. The cap is on what
  // arrives, never on what the reaction produces. The frame scale holds the
  // deposit rate per FIELD STEP invariant under the frame's step count — the
  // fold lands once per frame while the reaction runs 1 + that count steps,
  // so an unscaled fold would strengthen deposits whenever the count fell.
  let depositB = RD_DEPOSIT_FRAME_SCALE * min(
    f32(atomicLoad(&fieldDeposit[cellIndex])) * INV_FIXED_POINT_SCALE,
    RD_DEPOSIT_CELL_MAX);

  // This pass is the deposit buffer's single reset owner: it consumes each
  // cell and zeroes it in the same invocation. One thread owns each cell, so a
  // plain store is race-free and no frame-level clear is needed.
  atomicStore(&fieldDeposit[cellIndex], 0);

  // RESERVED CHANNELS: WebGPU does not permit rg16float as a write-only
  // storage format (https://www.w3.org/TR/webgpu/#plain-color-formats), so
  // .b and .a are already allocated; carried through, not overwritten, so a
  // later reaction can use them without a format change.
  // Floors the fold at 0.0, mirroring field_core.resolveCellDeposit in the
  // same order (cap, fold, floor): the cap above bounds excess only from
  // above, so enough eroders sharing a cell still drive this negative
  // without the floor.
  let resolvedInhibitor = max(0.0, current.y + depositB);
  textureStore(dstField, coord,
    vec4<f32>(current.x, resolvedInhibitor, current.z, current.w));

  if (resolvedInhibitor > FIELD_ALIVE_THRESHOLD) {
    atomicAdd(&aliveCells[0], 1u);
  }
}
