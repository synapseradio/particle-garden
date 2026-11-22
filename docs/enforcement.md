# Enforcement status

What each guarantee in this repository rests on. Every entry names its tier, and an entry below
test-held names what would raise it. Read this before crediting any "cannot" in a comment, a
commit message, or a spec.

## Tiers

| Tier | Meaning |
|---|---|
| Derived | One side is computed from the other, so nothing can disagree |
| Build-asserted | A static check fails the compile on disagreement |
| Test-held | A native test fails on disagreement, and `just check` runs it |
| Agent-checkable | An agent launches the app, drives it, and observes; nothing automated |
| Unenforced | Nothing detects a violation |

## Where authority lives

One home per fact.

| Fact | Home |
|---|---|
| Ranges and bounds | `src/world/config_ranges.nim` |
| Particle buffer layout | `src/core/memory_layout.nim` |
| Parameter contract | `src/control/param_descriptor.nim` |
| Preset schema | `src/world/preset.nim` |
| What a frame dispatches, in what order, and each node's owner and cadence | `NODES` and `FRAME` in `src/gpu/sim_registry.nim` |
| The profiler slot of each compute node and render span, and its `[gpu-profile]` name | The `Node` and `RenderSpan` enums in `src/gpu/profiler_slots.nim` |
| Shader bindings, the passes that run them, and the resources they bind | `src/gpu/gpu_passes.nim`, `src/gpu/gpu_resources.nim` |
| Probe registry and context slices | `src/control/response_probe.nim` |
| Slider travel mapping (the panel computes none) | `src/control/slider_curve.nim` |
| Every mouse, touch, and key binding, as data | `src/control/binding_table.nim` |
| Weather tours and their step ceilings | `src/world/climate_core.nim` for the tables, `src/control/shipped_mapping.nim` for their registration |
| The self-moving view | `src/world/camera_drift.nim` |
| Per-capability requirements, each citing its gate | `openspec/specs/` |
| The inventory of facts stated at two sites, each with its tier | `src/agreements.nim`, explained in [agreements.md](agreements.md) |
| Shader sources and shared modules | `web/shaders/src/`, `web/shaders/modules/`, bundled by `tools/wgsl_bundle.nim` |
| Audio feature definitions, thresholds and windows | `src/control/audio_core.nim` |
| The control matrix: rows, validation, arbitration, takeover, envelopes, the mapping document schema | `src/control/control_matrix.nim` |
| The shipped mapping, its source declarations and tour registrations | `src/control/shipped_mapping.nim` |

## Guarantees

| Guarantee | Tier | Held by | Raised by |
|---|---|---|---|
| A descriptor id names a field of its store's record, on the write path and the read path | Build-asserted | `fieldPairs` unrolling and static gates in `src/api/api_params.nim` | |
| Every routed id maps to one field | Test-held | `tests/test_param_descriptor.nim` | |
| Every slider is documented: group has a file, group id exists, descriptor named by its file, no file names a missing id | Test-held | `tests/test_help_content.nim`, ranging over the descriptor table | |
| Every toggle, selector, and button is documented | Unenforced | Convention; these are `gardenAPI` functions outside the descriptor table | The four relations ranging over served action and toggle ids too |
| The bundled shader set equals the `SHADERS` rows, and each bundled shader declares exactly the bindings its row generates | Test-held | `tests/test_wgsl_lint.nim`; `just check` bundles first so the sweep has a subject | |
| A shader's binding declarations equal its `SHADERS` row in number, name, type and access | Derived | `tools/wgsl_bundle.nim` writes them from the row at the source's `//! bindings` line | |
| A source declares no binding by hand, holds the `//! bindings` line once, stores into no binding its row declares read-only, uniform or sampled, and defines each pass's entry point | Build-asserted | Static checks in `src/gpu/gpu_passes.nim`, compiled by `just shaders` and `just build-app`, each naming the shader and binding. A store through a pointer (`let p = &name; *p = ...`) goes unseen | A WGSL parser, which the bundler declines |
| A compute shader's `@workgroup_size` and the executor's dispatch divisor equal its row's `workgroup` | Derived | The bundler substitutes `{{WORKGROUP_SIZE}}` from the row; `runPhysicsFrame` in `src/runtime/webgpu_compute.nim` takes each pass's divisor through `groupsFor`, which reads that pass's own row | |
| The scan shaders' `BLOCK_SIZE` equals their workgroup width | Derived | Both shaders declare `BLOCK_SIZE` as `{{WORKGROUP_SIZE}}u`; "the scan shaders take BLOCK_SIZE from their workgroup placeholder" in `tests/test_agreements.nim` rejects a hand-written width | |
| The mouse and blast peaks, the blast distance floor and the overlay kinds in the shaders equal their cores' constants | Derived | `forces.wgsl` and `overlay.wgsl` read `{{MOUSE_FORCE_PEAK}}`, `{{BLAST_FORCE_PEAK}}`, `{{BLAST_DISTANCE_FLOOR}}`, `{{OVERLAY_KIND_RING}}` and `{{OVERLAY_KIND_FRAME}}`, emitted from `physics_core` and `overlay_core`; `tests/test_shader_config.nim` relates each to its core and `tests/test_agreements.nim` rejects a hand copy | |
| A placeholder with no source stops `just shaders`, naming it | Test-held | `firstUnreplaced` in `src/gpu/shader_config.nim`, which the bundler calls on each shader's substituted text; `tests/test_shader_config.nim` | |
| Each row in `PASSES` binds one resource per binding, of a kind its access fits, never binding a written resource twice; a resource that resets is written only atomically and the frame clears it at its cadence; every compute pass sits in one frame node at its row's size | Build-asserted over the rows; Derived for the groups | Static checks in `src/gpu/gpu_passes.nim` for the bindings and in `src/gpu/sim_registry.nim` for the resets and the node coverage. `groupFor` in `src/runtime/gpu_bind.nim` builds every compute and render group from its row, every render layout comes from its shader's row through `layoutFor`, and every buffer is allocated from its `RESOURCES` row | |
| The frame runs its nodes in `FRAME`'s order, each with the passes, owner and cadence its `NODES` row gives; each compute node and render span times into its own profiler slot, and the `[gpu-profile]` line names each by its enum string | Derived; Test-held for slot distinctness | `buildFrame` in `src/gpu/sim_registry.nim` walks `FRAME`; `slot` in `src/gpu/profiler_slots.nim` numbers the enums; `gpuProfileLine` in `src/app.nim` iterates them; "Profiler Slots" in `tests/test_sim_registry.nim` | |
| A compute pass's group holds only the bindings its entry point uses, as its `"auto"` layout requires | Test-held per shader file; Agent-checkable per entry point | Every compute group binds its shader's whole row. "every compute shader names each binding its row declares" in `tests/test_gpu_bind.nim` reads each source file, and the bundled modules it imports go unread. A file whose entry points use different subsets of its row passes that test and fails `createBindGroups` at init, naming the pass; each such file splits by entry point, as the long-range row transform does | Explicit layouts from the rows |
| The compiler flag list in `justfile` equals the one in `particle_garden.nimble` | Test-held | `tests/test_build_flags.nim` | One file reading the other |
| Every coupling strength's range reaches zero, so each coupling turns off through its own slider | Build-asserted | A static loop over the six floors at the bottom of `src/world/config_ranges.nim`; crowding, which shapes the force law instead of gating a pass, is asserted beside it | |
| A body's GPU record and its params match the Nim layouts field for field | Build-asserted | `BodyLayout` and `BodyParamsLayout` ride the static offset sweep in `src/gpu/gpu_types.nim`, and both the shader structs and the Nim write indices are generated from them | |
| One workgroup covers the whole body table | Build-asserted | `static: assert MAX_BODIES <= SHADERS[shBodyIntegrate].workgroup[0]` in `src/gpu/shader_config.nim`, which is what makes `bodyIntegrate`'s `dsOne` dispatch correct | |
| The smallest SPH smoothing radius exceeds the 2 px pair-distance floor, so the kernels see a neighbour at every slider position | Build-asserted | `SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN.float > sqrt(minDistanceSq)` as a `static: doAssert` in `src/gpu/shader_config.nim` | |
| A full crowd cannot overflow a body's force or torque accumulator | Build-asserted | Static assertions in `src/core/body_core.nim` relating `MAX_PARTICLES`, the largest contribution the ranges admit (`BODY_MAX_FORCE_PER_PARTICLE`, `2.0 * BODY_FORCE_CEILING * BODY_STRENGTH_CEILING` per particle per body: proximity and enclosure, each at its ceiling), the world's half-diagonal and the two fixed-point scales | |
| A body's pull on a particle is bounded in size and in region: at most one `BODY_FORCE_CEILING` times strength and envelope, and exactly zero past twice the band in the evaluation's distance | Test-held on the mirror for one body; Unenforced for the sum across slots | In `tests/test_body_core.nim`, the reach, peak, corner and ceiling-sweep tests in "One Evaluation Yields Both Proximity And Enclosure", and "overlapping bodies add and a body out of reach adds nothing" in "A Body Is Blind Past Its Reach". The sum across slots is `body-force.wgsl`'s loop, which the mirror has no entry for, so the pair holds it by review (Reference oracles) | A multi-body entry in `body_core` whose slot loop the shader's mirrors, held by the overlap test |
| No reachable crowd drives a body unstable | Test-held | The sweep in `tests/test_body_core.nim` over the corners of the expressible space, against the ceiling the change caps and damping set | |
| The fastest particle cannot tunnel through an enclosing body | Test-held | `BODY_BAND_MIN` is a literal 25.0 in `config_ranges` that nothing derives; containment comes from `sim_registry.substepPlan`, which counts the substeps the particle's travel needs and clamps the effective Max Velocity past `SUBSTEPS_MAX`. The suite "An Enclosing Body Cannot Be Tunnelled" in `tests/test_body_core.nim` checks the fastest particle lands on the enclosure ramp at the floor and below it | |
| The bodies group is documented, like every other slider group | Test-held | `tests/test_help_content.nim` over `docs/help/35-bodies.md` and the seven descriptors | |
| A gesture cannot exist without appearing in the help reference | Derived | `help_content.bindingReferenceBody` renders the same `InputBindings` rows the handlers read | |
| `LrParamsLayout`'s field offsets and its written and allocated sizes | Build-asserted | Static offset and size assertions in `src/gpu/gpu_types.nim`, the same set every layout carries; `tools/wgsl_bundle.nim` generates `lr_params.wgsl` from that table | |
| A full crowd at the range maxima fits both velocity words, and decodes to its impulse | Build-asserted, and Test-held on the mirror | The word assertions at the bottom of `src/world/config_ranges.nim` over each writer's named maximum; "A Full Crowd Decodes To Its Impulse" in `tests/test_physics.nim` sums a full crowd through the split and decode oracles with wrapping adds. The shaders' split and decode follow the oracles by review (Reference oracles) | |
| The whole particle budget deposits into one mesh cell without wrapping an `i32` negative | Build-asserted | `static: doAssert MAX_PARTICLES * LR_DENSITY_SCALE < high(int32)` beside the constant in `src/core/long_range_core.nim`; exact because the deposit is unit charge and the strength multiplies in the force pass alone | |
| Every declared long-range grid size fits the allocation ceiling, and one of its lines fits WebGPU's guaranteed workgroup storage | Build-asserted | Static assertions in `src/world/config_ranges.nim` against `LR_GRID_MAX_W`/`LR_GRID_MAX_H`, and in `src/core/long_range_core.nim` against `LR_WORKGROUP_STORAGE_GUARANTEE` — the guarantee rather than this adapter's limit, which is twice it | |
| The long-range transform equals a discrete Fourier transform, and its round trip is the identity | Test-held | `tests/test_long_range_core.nim` against a naive O(N²) DFT written in the test file | |
| The mesh kernel answers to physical wavenumbers, so equal world distances along x and along y give equal potential on a grid whose cells are not square | Test-held | The isotropy test in `tests/test_long_range_core.nim`, the one that catches a kernel indexed by bin number | |
| WGSL struct modules match the Nim layout tables | Derived | `tools/wgsl_bundle.nim` generates every module from `src/gpu/gpu_types.nim`, whose offsets are static-asserted | |
| A shader constant equals its config value | Derived where it travels by `{{PLACEHOLDER}}` from `src/gpu/shader_config.nim` | The bundler fails on an unresolved placeholder | |
| The blast radius in `forces.wgsl` equals `shader_config.blastRangeSq` | Derived | The shader reads `{{TUNABLE_BLAST_RANGE_SQ}}` and `{{TUNABLE_BLAST_RANGE}}`, both emitted from the one field | |
| Every key `getPlaceholderMap` emits is read by a shader source | Test-held | `tests/test_agreements.nim`, enumerating the map against `web/shaders/src/` and `web/shaders/modules/` | |
| `GardenAPI` in `web-ui/src/garden-api.ts` declares every method `buildGardenApi` installs | Unenforced | Nothing relates the two: `tsc` only reddens for a method the panel actually calls, so a declaration for a boundary method no component calls — `igniteBody`, whose caller is the Nim-side canvas gesture — is documentation | A test relating the installed key set to the declared members, in both directions |
| Every audio feature is finite and in [0, 1], with silence reading zero | Test-held | `tests/test_audio_core.nim` | |
| The capture chain is created inside the listen gesture and released on stop | Unenforced | Review against `src/audio_input.nim` | |
| Audio is analysed before the frame's physics | Unenforced | Review of the loop in `src/app.nim` | |
| Every shipped mapping row validates against the descriptor table and the declared sources | Build-asserted | The `static:` gate in `src/control/shipped_mapping.nim` | |
| Arbitration, takeover and envelopes | Test-held | `tests/test_control_matrix.nim` | |
| The flush is the frame's only parameter writer | Test-held for the source sweep over `src/app.nim` | `tests/test_control_matrix.nim` | |
| MIDI transport acquisition and hot-plug | Unenforced | Review against `src/midi_input.nim` | |
| The modulation base and `getParam` read the stored record, never the CONFIG mirror | Test-held | `tests/test_control_matrix.nim` | |
| The preset snapshot reads stored state for every modulated field | Unenforced | Review at `snapshotPreset` in `src/api/api_presets.nim`, which mirrors the stored simulation and render records over a copy of `CONFIG` (`mirrorInto`) and hands that copy to `settingsOf` (`src/world/preset_bridge.nim`), which reads every setting from it by name | Routing each settings line through `storedParamValue` (`src/control/param_fields.nim`), the one read that answers from the stored record |
| Stopping a source family returns its Modulate rows to base | Test-held for the primitive, Agent-checkable at the call sites | `tests/test_control_matrix.nim`; `src/audio_input.nim`, `src/midi_input.nim` | |
| A module in `src/` imports only its own layer or one below it, in the order bindings, core, world, gpu, control, runtime, api, then the files directly in `src/` | Test-held | "no module in src imports a layer above its own" in `tests/test_import_direction.nim`, which names the file, its layer, the import and the target's layer. It reads `import`, `from` and `include` lines whose path resolves to a file under `src/`; an import by `--path` name or a path built in a macro goes unread | |
| A Modulate row on an event source is an impulse that releases to base | Test-held | `tests/test_control_matrix.nim` | |

## Reference oracles

GPU math the native suite cannot execute keeps a pure Nim mirror. Constants that reach the shader
by placeholder agree by construction. The expressions are held by review, which is unenforced:
change a shader and its mirror in the same diff, or the pair drifts. Each module's header names
the shader it mirrors, and this table restates those headers by hand. Raised by a test that
derives the table from the headers and compares.

| Mirror | Shader it is written against |
|---|---|
| `physics_core.nim` | `forces.wgsl` (force curve, toroidal wrapping, density) and `integrate.wgsl` (friction, speed cap, step limit, velocity decode) |
| `balance_core.nim` | the stepped world the gates run on: each arm calls the mirror above it for `forces.wgsl`, `forces-sph.wgsl`, `body-force.wgsl` and `integrate.wgsl`, and assembles the pair sweep, the fluid sweep and the step |
| `grid_core.nim` | `bin-count` / `prefix-sum-*` / `bin-scatter.wgsl` |
| `sph_core.nim` | `forces-sph.wgsl` (kernels, Tait pressure, XSPH) |
| `field_core.nim` | `rd-step.wgsl`, `field-seed.wgsl`, `field-deposit.wgsl`, and the frame-scaled force `field-force.wgsl` reads |
| `bloom_core.nim` | `blur.wgsl` (kernel weights substituted from here) and `tonemap_grade.wgsl` (ACES and grade steps, run by `tonemap.wgsl`) |
| `camera_core.nim` | `camera_transform.wgsl`, mirrored by `render`, `glow` and `fade` |
| `glow_core.nim` | `glow.wgsl` (halo radius, falloff, warmth, alpha integral) |
| `trail_core.nim` | `fade.wgsl` (per-frame decay), `render.wgsl`'s motion-blur taper, plus the trail-length mapping the renderer writes |
| `overlay_core.nim` | `overlay.wgsl` (ring and frame coverage) |
| `body_core.nim` | `body-force.wgsl` (the anisotropic signed distance, proximity, enclosure, and the reaction it accumulates) and `body-integrate.wgsl` (the semi-implicit rigid step, its change caps, the exponential damping and the torus wrap) |
| `long_range_core.nim` | all five mesh passes: `lr-deposit.wgsl` (cloud-in-cell weights, toroidal wrap, the density fixed point), `lr-fft-rows.wgsl` and `lr-fft-cols.wgsl` (the transform, measured against a naive DFT in the suite), `lr-kernel.wgsl` (wavenumbers, the Yukawa kernel, the matrix mix), `lr-force.wgsl` (bilinear sampling and the one-cell central difference) |

**Known drift in `sph_core` against `forces-sph.wgsl`.** The shader clamps the Tait density to
`restDensity * SPH_MAX_DENSITY_RATIO`; `flooredTaitPressure` applies only the floor.
`xsphVelocityCorrection` bounds a coefficient of its own, where the shader fuses viscosity into
the smoothing coefficient and divides by the larger density. `sphPairVelocityDelta` mirrors the
pair term, fused coefficient included, and takes densities already clamped;
`balance_core.sweepFluid` clamps them at both ends through its own `maxDensityRatio`. The
response probe (`fluidStrengthProbe`, `sphStiffnessProbe` and `sphViscosityProbe` in `src/control/response_probe.nim`) reads the two drifting functions. The
cause is structural: `SPH_MAX_DENSITY_RATIO` lives in `src/gpu/shader_config.nim` as a tuning value,
downstream of `sph_core`, so the oracle cannot import it. Raised by passing the ratio into
`flooredTaitPressure`, as `sweepFluid` does.

**Shader math with no mirror.** Each of these runs on the GPU with no native function computing it,
so no test can hold it: the body slot sum (the per-slot loop in `applyBodyForce`, `body-force.wgsl`, row above); the cell count and
the scatter permutation (`bin-count.wgsl`, `bin-scatter.wgsl`); the SPH density accumulation and
its encode (`forces-sph.wgsl`); the inhibitor's central-difference gradient
(`web/shaders/modules/field_grid.wgsl`) and the alive-cell census (`field-resolve.wgsl`); the density-driven
particle size and brightness (`render.wgsl`); the velocity whitening in `glow.wgsl`; the coverage
alpha in `tonemap.wgsl`; and the overlay's pixel-to-world line thickness (`overlay.wgsl`). Raised
per item by a mirror function and a test against it.

## Two-sided agreements

A fact stated at two sites.

| Fact | Sites | Tier | Raised by |
|---|---|---|---|
| Species ceiling, preset copy | `memory_layout.MAX_SPECIES`, `preset.MAX_SPECIES` | Build-asserted (`doAssert` in `src/world/preset.nim`) | Stays: `preset` is a leaf that imports no other `src/` module |
| Chemistry stride | `field_core.SPECIES_CHEMISTRY_STRIDE`, `preset.CHEMISTRY_STRIDE` | Unenforced | A native test relating the two |
| State record field lists | `settingsOf` and `applySettings` in `src/world/preset_bridge.nim`, `createConfig`, and the three walkers in `preset.nim` | Test-held for the bridge, by the round trip in "A Preset Restores The Records It Was Saved From" in `tests/test_preset.nim`, with a `static:` gate in `settingsOf` failing the build on a setting the stored copy lacks; Unenforced for `createConfig`; one round-trip test covers `preset.nim` | For `createConfig`, a pure module compiled on both backends, held by a round trip |

## Landmines

Each is unenforced. Verify in a running app until its raising step lands.

| Landmine | What happens | Raised by |
|---|---|---|
| The bodies skip at zero is exact only while bodies are invisible | `acts(couplings.bodies)` drops both bodies passes at zero, including the body's own integrate, and that is exact because everything a body does reaches the world through forces the strength scales. Give a body any observable route the strength does not scale — draw it, let it deposit into the field, report its pose — and a frozen body stops being indistinguishable from a drifting one, which makes the integrate world-intrinsic and this guard wrong | Making the integrate intrinsic at the same time as making a body observable, or scaling the new route by the same strength |
| The long-range skip at zero | Skipping the seven-dispatch chain (the six dispatches of the "Long Range Solve" node, then `lrForce` in its own node) at zero strength is exact only while nothing outside it reads its buffers. Give the mesh density, either spectrum, or the potential a reader elsewhere — a renderer, a probe, a second coupling — and the deposit and the solve become world-intrinsic: the strength stops multiplying everything the chain produces, and the world jumps as the slider leaves zero. Every group comes from `PASSES`, where static check 5 in `src/gpu/sim_registry.nim` rejects any pass outside the nodes `NODES` gives the long-range owner binding `sbLrDensity`, `sbLrSpectrumA`, `sbLrSpectrumB` or `sbLrPotential` | |
| Import order in `src/app.nim` | The JS backend hoists variables, so a misordered import fails at runtime. Never alphabetize it | |
| nimble builds | nimble exits 0 on task failure, and its tasks never build `web/ui-bundle.*`, which `src/main.nim` embeds, so a fresh clone fails the native compile and a stale bundle ships an old panel. Build through `just`, whose recipes call `nim` directly | |
| Hardcoded buffer offsets | A byte offset written outside `src/core/memory_layout.nim` keeps its old value when the layout changes, and reads or writes the wrong particle field with no error | |
| Silent stop | Device loss clears `isWebGPUAvailable`, which the frame guard in `src/app.nim` never reads, and no handler wraps the loop, so one throw or one lost device stops the world with nothing visible | A guard that reads the loss flag, and a handler that reinitializes or reports |
| Incremental shader rebuild | `NimInputs` in `tools/wgsl_bundle.nim` omits `sph_core`, `trail_core`, and `glow_core`, all of which `shader_config.nim` imports, and the walk is direct-import only, so editing an unlisted constant ships the old value under a green build | Deriving the list from the import closure; `just shaders` on a clean tree meanwhile |

## Gates that cannot fail

| Gate | Why it passes vacuously | Raised by |
|---|---|---|
| `tests/test_config.nim` | Asserts against local copies of the defaults, so a change in `config.nim` leaves it green | Parsing the source, as `test_field_core` does for the world size |
| `tools/wgsl_bundle.nim` | Prints a note and exits without bundling when the source directory is absent | Treating absence as failure |
| `tests/test_meta_vacuity.nim` | Guards filesystem-reading tests only; zero-value lookups, local-copy tests, and success on absent input have no detector | One detector per signature |

## Related

[engineering-principles.md](engineering-principles.md) holds the nine principles this status
answers to. [one-world.md](one-world.md) holds the couplings model, [tests/README.md](../tests/README.md)
the test layout, and [gpu_passes.nim](../src/gpu/gpu_passes.nim) the GPU pipeline.
