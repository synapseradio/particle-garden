# long-range-mesh

## Why

Nothing in the garden reaches past 150 units — `INTERACTION_RADIUS_MAX` (`src/config_ranges.nim`),
4% of the 3840-wide world — so every structure the instrument can play is local, and a colony on one
side of the screen cannot answer one on the other. The pass that would most naturally carry that
reach is also the one already spending the budget: the physics bucket measures 0.851–1.471 ms at 30
seconds and 6.529–7.929 ms at 150 seconds at 128 000 particles, still climbing when the window
closed, because the neighbour sweep's cost tracks clustering (`docs/records/perf-report.md`, rows `w1-128k`
and `w1-128k-150`). A settled 128k frame leaves 3.75 ms (`docs/records/perf-report.md`, "Per-frame figures
and headroom", row `w1-128k-150`). A
long-range coupling built on pairs or a tree spends that headroom exactly when clustering makes it
scarcest; a particle-mesh solve on a fixed grid costs the same whatever the particles do, which is
why `docs/research/long-range-coupling.md` chose it over pyramid Barnes-Hut and FMM.

## What Changes

- **A sixth coupling, `longRange`.** A strength whose floor is zero, joining the five that
  `WorldCouplings` (`src/sim_registry.nim`) held when this change was proposed (`forces`, `fluid`,
  `deposit`, `fieldForce`, `bodies`), and the build-asserted loop over coupling floors at the bottom
  of `src/config_ranges.nim`. It ships at zero, like `fluidStrength` did
  (the shipped preset in `src/preset.nim`), so the shipped world is unchanged until a slider moves.
- **A `reach` control.** The k-space kernel is Yukawa, `1 / (|k|² + 1/λ²)`, so `reach` is the
  screening length λ in world units: small is local, large is 2D gravity, every value between is a
  continuous reach. No mode, no kernel selector — one number the player drags.
- **Seven GPU pipelines over five shaders, registered and dispatched like every other coupling.**
  Deposit (per-species
  charge assignment onto a coarse grid, the shape of `web/shaders/src/field-deposit.wgsl`), a row
  FFT, a column FFT, a per-bin kernel multiply, the two inverse transforms (the row and column
  shaders each serve a forward and an inverse pipeline key), and a force pass that
  samples the gradient and accumulates a velocity delta atomically (the shape of the two
  `atomicAdd`s into `velocityDeltaFixed` in `web/shaders/src/field-force.wgsl`). No new abstraction over passes: new `ShaderSpec`
  entries, new `SimBuffer` values, new `acts(...)` guards in `buildFrame`.
- **Our own FFT in WGSL.** One row pass and one column pass per direction, each line transformed
  inside one workgroup, species batched through the dispatch's z dimension. No library dependency;
  no JavaScript FFT runs on the GPU (`docs/research/long-range-coupling.md`, "FFT in WGSL and GLSL").
- **The frame gains a 3D dispatch and a second two-cadence chain.** The executor special-cases
  `dsFieldWorkgroups` as 2D (`runPhysicsFrame` in `src/webgpu_compute.nim`); the species-batched
  passes add a 3D case. The solve runs once per rendered frame and the force pass once per substep,
  the split the chemistry makes between its once-per-frame field node and its per-substep Field Force
  node (`buildFrame` in `src/sim_registry.nim`).
- **The grid's live size is a uniform below an allocated ceiling.** Buffers are allocated at a Nim
  constant maximum power of two, 1024 x 512, the longest line WebGPU's default workgroup storage
  holds; the shader indexes by the live size the uniform carries. Because
  the allocation never changes, a resize needs no resource recreation and no bind-group rebuild —
  unlike the chemistry field, whose dimensions are compile-time constants
  (`FIELD_DIMS` in `web/shaders/modules/field_grid.wgsl`) baked from `FIELD_PATTERN_SHRINK`
  (`FIELD_W` and `FIELD_H` in `src/field_core.nim`). This change opens that seam for its own grid
  only; resizing the chemistry grid is a later change and carries its own landmines
  (`docs/research/long-range-coupling.md`, "Landmines").
- **Newton's third law does not hold for this term, and the change says so rather than hiding it.**
  The attraction matrix is asymmetric (`MATRIX_MIN_VALUE`/`MATRIX_MAX_VALUE`,
  `src/config_ranges.nim`), so no single shared potential exists. Linearity in k-space gives
  one potential per *receiving* species: the kernel times the matrix-weighted sum of the source
  species' spectra. Momentum is not conserved by the long-range term. The mesh tolerates that; an
  FMM would not.
- **The k = 0 mode is zeroed.** The uniform-background convention on a periodic domain: the force
  answers density contrast, not absolute density, so adding particles uniformly changes nothing.
- **Help ships with the feature.** A `long-range` group under `docs/help/`, named by the same
  test-held coverage relations every other group answers to
  (`tests/test_help_content.nim`, `docs/enforcement.md`, the "Every slider is documented" row).

Out of scope, named as follow-ups rather than designed here: a tunable kernel family (the kernel is
one k-space multiply, so a second kernel is a formula, not a pass); per-body or per-particle charges
distinct from unit charge; the chemistry-grid resize; long-range links between chosen pairs
(`docs/research/long-range-coupling.md`, "Cheap coupling between arbitrary particles"); a real-input transform halving the spectrum
buffers.

## Capabilities

### New Capabilities

- `long-range-coupling`: the sixth strength and its `reach`, the deposit-solve-force chain and the
  order it composes in, the Yukawa kernel with its k = 0 convention and cell-scale softening, the
  asymmetric-matrix mixing in k-space and the momentum it does not conserve, the fixed-point density
  and the overflow bound that sizes it, and the grid's live-size-under-a-ceiling seam.

### Modified Capabilities

- `gpu-frame-registry`: the coupling space widens from five strengths to six (thirty-two corner worlds
  to sixty-four, `tests/coupling_space.nim`); a coupling becomes a *chain* of passes that the frame
  skips together, which the "a strength may skip a pass only when it multiplies everything that pass
  produces" rule has to be restated to cover; the executor gains a 3D dispatch size.
- `gpu-buffer-layout`: four new GPU buffers and one new uniform layout table (`LrParamsLayout`),
  each with the offset assertions every layout carries.
- `parameter-range-authority`: ranges, defaults, notches and the clamp for the strength, the reach,
  and the grid-size selector.

`in-app-help` is deliberately absent: its coverage requirement already ranges over the whole
descriptor table, so a `long-range` group file is work this change owes and not a requirement that
changes.

## Impact

- **Nim.** `src/config_ranges.nim` (three ranges, the floor loop), `src/field_core.nim`'s sibling —
  a new pure oracle `src/long_range_core.nim` mirroring the kernel, the CIC weights, the k mapping
  and the fixed-point scale, natively tested (`docs/engineering-principles.md`, article 5, "Mirror what you cannot test");
  `src/sim_registry.nim` (the strength, two frame nodes, four `SimBuffer` values);
  `src/profiler_slots.nim` (two profiler slots, the solve's and the force pass's);
  `src/shader_manifest.nim`; `src/gpu_types.nim` (`LrParamsLayout`); `tools/wgsl_bundle.nim` (one
  `generateStructModule` call); `sameFrameShape` (defined in `src/sim_registry.nim`, called from
  `src/webgpu_compute.nim`); `src/webgpu_compute.nim` (`byteLengthFor`,
  bind groups and their entry counts, the 3D dispatch case, the per-frame uniform write);
  `src/webgpu_init.nim` (buffer creation); `src/wgsl_lint.nim` (the binding manifest);
  `src/main.nim` (`StaticFiles` entries, or the compute shaders are unserved);
  `src/ui/api/param_descriptor.nim`, `src/ui/state/simulation_state.nim`,
  `src/ui/state/sim_config.nim`, `src/preset.nim`.
- **Shaders.** Five new sources under `web/shaders/src/` and one new module
  (`web/shaders/modules/lr_grid.wgsl`), which is where the live-size indexing lives.
- **Panel.** A `long-range` group in `web-ui/src/components/Panel.tsx`, or its sliders never reach
  the screen and `tests/test_panel_reachability.nim` goes red.
- **Dependencies.** None added.
- **Memory.** About 151 MB of GPU buffers at the 1024 x 512 x 12 ceiling, derived from WebGPU's
  default guaranteed workgroup storage (`design.md` D3): density 25.2 MB, two complex spectra at
  50.3 MB each, potential 25.2 MB. The code allocates at 512 x 256 x 12, about 38 MB, until task 6.7
  raises it.
- **Recorded cost readings, which set no value.** The sibling change
  `openspec/changes/archive/2026-09-18-fft-mesh-spike/` measured one batched round trip with the
  12 x 12 asymmetric species mix at 512 x 256 x 12: **0.417 to 0.450 ms of GPU time**, beside the
  settled 128k headroom of 3.75 ms (`docs/records/perf-report.md`, row `w1-128k-150`). `design.md` D3 carries
  the figure and its conditions, beside the same spike's 1.18 to 1.25 ms at 1024 x 512 x 12. The
  default grid size is a declared choice, 512 x 256, not a result of either reading. The reading excludes the deposit and gradient-force passes, the two per-particle passes in
  the chain, and was taken on Chromium 152 where the perf record ran Chromium 150.
