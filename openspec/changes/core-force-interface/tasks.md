Conventions every task below uses:

- **In-app procedure (Claude in Chrome).**
  1. Load the Claude in Chrome tools in one ToolSearch call: `tabs_context_mcp`, `tabs_create_mcp`,
     `navigate`, `computer`, `read_page`, `find`, `javascript_tool` and `read_console_messages`. Call
     `tabs_context_mcp`. If the extension does not answer, ask the caller to open Chrome and connect
     Claude in Chrome, and start nothing until they confirm.
  2. Run `just happen`, then `./main --serve` as a persistent background shell (the Bash tool's
     `run_in_background`), and confirm `http://127.0.0.1:8089` answers 200 before any browser call.
  3. Open a new tab at that URL with `tabs_create_mcp`. Never reuse a tab id from another session.
  4. Drive `window.gardenAPI` through `javascript_tool`, or through the panel's controls. Read
     `[gpu-profile]` lines with `read_console_messages` and the pattern `\[gpu-profile\]`, and GPU
     validation errors with the pattern `error|validation`. Trigger no alert, confirm or prompt dialog.
  5. Stop the server by killing the port's listener.

  Browser MCP (`mcp__browsermcp__*`) is not used. Never install Playwright or another browser driver.
  In-app runs use the development display, which runs at about 143 Hz: frame factor ≈ 0.84 × time scale
  (0.42 at the shipped 0.5), and 30 only on frames held past the 0.05 s cap at time scale 5.
- **Gate seeds**: every behavioural gate runs the three seeds 42, 7 and 1001 at 128 000 particles. A
  gate passes when the three-seed mean is at most its bound.
- **Constants**: every constant is arithmetic on code or picked by ear, and states which beside itself
  (`parameter-range-authority`, "A bound is arithmetic or picked by ear, and says which"). A run checks
  a constant and never sets it.
- **Tolerances**: a test's tolerance is derived from the arithmetic of what the test compares (`F_edge`,
  cell count, the pair unit, float precision) and states that derivation beside itself. No tolerance
  is a run's spread.
- **Red first**: a new test fails on values against a stub or a today-convention oracle before its
  code lands, not on a missing symbol, unless the task says otherwise.
- **Checks**: `just happen` after every task. `just check` runs once, in 12.2.

## 1. Oracles, the unit, profiler slots and the declaration table (no behaviour change)

- [x] 1.1 **Red.** Create `tests/test_balance_core.nim` (new) with suite "Every Writer Answers In The Pair Unit", linked from `tests/test_all.nim`, and `src/core/balance_core.nim` (new) exporting `u0 = FRAME_DT_REFERENCE`, the `UnitFnId` enum (species, fluid, scent, long range, bodies, mouse, blast, deposit) and a stub `unitImpulse(id, cfg)` returning 0. The suite checks that one touching neighbour's repulsion at pair gain 1 over the reference frame is exactly `u0`, and, per id, sweeps that writer's oracle over a grid of configurations inside its ranges: no swept impulse exceeds `unitImpulse`, and the function's own configuration attains it within the oracle's tolerance. Verify it fails on values for every id against the stub.
- [x] 1.2 Fill every `unitImpulse` arm in `src/core/balance_core.nim` with an exhaustive `case` (design N1, C1 table): species from `src/core/physics_core.nim` with the ×4.0 recorded as the pair law's shape; fluid from `src/core/sph_core.nim` with `SPH_FORCE_SCALE` as its shape; scent at pattern scale `s` from `src/core/field_core.nim` through a new `worldUnitsPerCell()` there, which `patternDiameterWorld` also calls; long range in today's `cellArea` form from `src/core/long_range_core.nim` (group 6 replaces it); bodies from `src/core/body_core.nim` with `BODY_FORCE_CEILING` as its shape; mouse 300/120; blast `3000 · b / 120`; deposit in concentration per cell per field step. `src/core/balance_core.nim` imports the oracles and never `config_ranges`. Verify 1.1 passes, that `grep -n config_ranges src/core/balance_core.nim` is empty, and that evaluating the species arm with the attraction peak moved off the bump's maximum turns 1.1 red (mutation).
- [x] 1.3 **Red, then green.** Write the today-convention encode and decode oracles (design N3 step 1), each docstring naming the shader lines it mirrors: pair, mouse and blast encoded with `params.dt` and integrate's single-word decode, friction and soft cap in `src/core/physics_core.nim` (the `params.dt` multiplies before the atomic adds in `forces.wgsl`, and integrate's decode through `INV_FIXED_POINT_SCALE` onward in `integrate.wgsl`); SPH pressure × `dt` and blend × frame factor in `src/core/sph_core.nim` (`pairDeltaVelocityX/Y` in `forces-sph.wgsl`); the long-range `frameFactor` multiply in `src/core/long_range_core.nim` (the `LR_FORCE_SCALE` write in `src/runtime/webgpu_compute.nim`); the body `frames` multiply in `src/core/body_core.nim` (`params.strength * params.frames` in `body-force.wgsl`); `frameScaledFieldForce` stays in `src/core/field_core.nim`. First write suite "Today's Writers Each Scale By Their Own Time Factor" in `tests/test_physics.nim`: each oracle's integer at frame factor 2 and 30 is that factor times its integer at 1, within one quantum per conversion. Verify it fails against a stub oracle that omits the factor, then passes.
  > 2026-10-03: corrected; replaced the shader and `src/runtime/webgpu_compute.nim` line cites with the expressions they pointed at.
- [x] 1.4 **Red.** Extend suite "Profiler Slot Constants" in `tests/test_sim_registry.nim`. Walking every coupling mask, each of `forces`, `forcesSph`, `fieldForce`, `lrForce`, `bodyForce` and `fieldDeposit` must sit in a node whose slot is not `PROFILER_SLOT_NONE` and that holds no other coupling's writer. Verify it fails today and names the keys: `fieldForce` and `lrForce` carry `PROFILER_SLOT_NONE` (the "Field Force" and "Long Range Force" nodes in `src/gpu/sim_registry.nim`), `forcesSph` shares the Physics node (`forceDispatches`), and `fieldDeposit` shares the Field node (`fieldDispatches`).
  > 2026-10-03: corrected; replaced the line cites into `src/gpu/sim_registry.nim` with node and symbol names.
- [x] 1.5 Create `src/gpu/profiler_slots.nim` (new, pure) holding every slot constant, with FLUID 9, SCENT 10, LR_FORCE 11 and DEPOSIT 12 added. `src/runtime/gpu_profiler.nim` (`numPasses = 13`) and `src/gpu/sim_registry.nim` import it, and the mirrored `PROFILER_SLOT_*` constants in `src/gpu/sim_registry.nim` are deleted. In `src/gpu/sim_registry.nim`, `forcesSph` moves to its own per-substep "Fluid" node and `fieldDeposit` to its own once-per-frame "Deposit" node ahead of the Field node, and Field Force and Long Range Force get slots 10 and 11. `src/app.nim` names every slot in the `[gpu-profile]` line and adds `coupled=`, which is `physics=` plus every coupling slot, while `physics=` keeps its meaning of sweep plus integrate (`gpuPhysicsMs` in `src/app.nim`, `passPhysics` plus `passIntegrate`). Verify 1.4 passes, "Delta Buffers Have One Reset Owner" and "The Field Chemistry Runs Once Per Rendered Frame" stay green, and `just happen` compiles `gpu_profiler` against the shared module.
  > 2026-10-03: corrected; replaced the line cites into `src/gpu/sim_registry.nim` and `src/app.nim` with symbols.
- [x] 1.6 **Red.** In `tests/test_sim_registry.nim` add the suites "Every Writer Belongs To One Coupling" (walks the frame descriptions for every coupling mask; each velocity-delta or field writer maps to one declaration or is the neighbour sweep), "Bounds Read Only Declared Parameters" (each registered `ParamCeilingId`'s inputs equal the `boundsRead` of its coupling's declaration) and "Every Size Names Its Space" (every length-valued descriptor in a declaration or in `RENDER_SIZES` carries exactly one `SizeSpace`). In `tests/test_dormancy.nim`, check that each declaration's dormancy predicate is registered, reads only that coupling's strength, and is cited by every descriptor in its `ownParams`. Declare the `COUPLINGS` table in `src/gpu/sim_registry.nim` with empty `passes`. Verify the first suite fails naming each unmapped writer, and that the dormancy check fails on the unregistered `bodiesOff`.
- [x] 1.7 Fill `COUPLINGS` and `RENDER_SIZES` in `src/gpu/sim_registry.nim` per design N1 (strength, unit id, passes with cadence, slot and cost scaling, dormancy, bounds read, own params, sizes, raises-crowd). Add the `bodiesOff` predicate to `src/control/dormancy.nim` and cite it from the body-only descriptors in `src/control/param_descriptor.nim`. Say in `docs/help/35-bodies.md` that the body sliders dim with Bodies at zero. Verify 1.6 passes, `tests/test_help_content.nim` passes, and adding a member to `Coupling` without a table entry fails the build (mutation).
- [x] 1.8 **Baseline for 2.6.** Taken 2026-09-19 on a display running about 143 Hz, so shipped defaults ran at frame factor ≈ 0.42, not 1. This baseline is kept, and 2.6 repeats it on the same display at shipped defaults. Run the in-app procedure at shipped defaults on that display. Settle for 60 s, then read a screenshot and the last four `[gpu-profile]` lines' `physics=` and `coupled=`. The reading at 16 000 particles: `physics=` 0.747–0.916 ms and `coupled=` 0.947–1.115 ms over the last four lines, still climbing as clumps formed; dense two- and three-colour clumps with blue loose rafts, and no field backdrop.
  > 2026-10-03: corrected; replaced a person-attributed choice to keep the baseline and a scratchpad record cite with the readings stated inline.
- [x] 1.9 Group 1 closes with `just happen` and `just check` green.

## 2. One time site and the two velocity words

- [x] 2.1 **Red.** Add suite "Only Integrate Reads The Frame Factor" to `tests/test_sim_registry.nim`. It reads the writer shader sources (`forces`, `forces-sph`, `field-force`, `lr-force`, `body-force`) for `dt`, `frameFactor` and `frames`, and checks the CPU parameter writes, holding that the frame factor reaches only the particle integrate and `bodyIntegrate` (exempt by name, design N3). Verify it fails today and names each coupling: `forces` reads `params.dt`, `forcesSph` its blend factor, `fieldForce` and `lrForce` the CPU `frameFactor` (the `FIELD_FORCE_SCALE` and `LR_FORCE_SCALE` writes in `src/runtime/webgpu_compute.nim`), and `bodyForce` `frames`.
  > 2026-10-03: corrected; replaced the `src/runtime/webgpu_compute.nim` line cites with the two parameter writes.
- [x] 2.2 **Guard.** Write suite "Today's Low Bits Move By Less Than The Frame Factor" in `tests/test_physics.nim` (design C10 test 4b). At frame factors 1, 2 and 30, each writer's per-reference-frame encode followed by the integrate decode differs from today's convention by fewer than `max(1, ff)` quanta, so it is bit-identical at ff 1. The suite compares against a copy of the 1.3 today-convention oracles kept test-local. Verify it passes before the switch and turns red when one writer's new-convention oracle keeps its frame-factor multiply (mutation).
- [x] 2.3 **The switch, in one commit** (design N3 step 2):
  - `web/shaders/src/integrate.wgsl` multiplies the decoded delta by `frameFactor` once. `INTEG_PAD1` becomes `frameFactor` and `SIM_DT` becomes a pad (the `INTEG_*` indices in `src/gpu/gpu_types.nim`, written through `integrationParamsData` in `src/runtime/webgpu_compute.nim`).
  - `web/shaders/src/forces.wgsl` uses `FRAME_DT_REFERENCE` for the pair, mouse and blast, through a `src/gpu/shader_config.nim` placeholder.
  - `web/shaders/src/forces-sph.wgsl` multiplies pressure by `FRAME_DT_REFERENCE`, and its blend drops the frame factor.
  - `src/runtime/webgpu_compute.nim` drops `frameScaledFieldForce` and the long-range `frameFactor`, and `frameScaledFieldForce` leaves `src/core/field_core.nim`.
  - `web/shaders/src/body-force.wgsl` drops `frames`, and `web/shaders/src/body-integrate.wgsl` multiplies the decoded reaction by `frames` at the decode.
  - The body accumulator's static assertion beside `BODY_MAX_FORCE_PER_PARTICLE` in `src/core/body_core.nim` drops `BODY_LARGEST_FRAME_FACTOR`, with `BODY_MAX_FORCE_PER_PARTICLE = 2 · BODY_FORCE_CEILING · BODY_STRENGTH_CEILING`. 3.3 removed `BODY_LARGEST_FRAME_FACTOR` from `src/core/body_core.nim` and `tests/test_body_core.nim`.
  - The oracles move to the new convention, and 1.3's suite is deleted.
  - `tests/test_field_core.nim` "The Field Force Answers To The Frame" and `tests/test_sph_core.nim` "XSPH Smoothing Answers To The Frame" are rewritten to hold that no writer carries a time factor.

  Verify that 2.1 passes, 2.2 stays green, and `just happen` builds.
  > 2026-10-03: corrected; replaced "the body accumulator's assertion (`src/core/body_core.nim:195-199`) drops `BODY_LARGEST_FRAME_FACTOR`", which named a constant that is gone. Also replaced the `src/gpu/gpu_types.nim`, `src/runtime/webgpu_compute.nim` and test-file line cites with symbols and suite names.
- [x] 2.4 **Red, then the coarse word** (design C8, N3 step 3):
  - **Red.** Write suite "A Full Crowd Decodes To Its Impulse" in `tests/test_physics.nim` (C10 test 11): a full crowd at each writer's maxima is encoded through its oracle and decoded through the integrate oracle at frame factors 1, 2 and 30. Add the fine-word and coarse-word full-crowd static assertions at the bottom of `src/world/config_ranges.nim`, each term naming its constants. Extend "Delta Buffers Have One Reset Owner" in `tests/test_sim_registry.nim` so both velocity words are cleared before all five writer keys. Verify each goes red: the single-word assertion fails the build because SPH is 1 335× the span, the suite fails on SPH's wrapped per-pair adds, and the registry suite fails because nothing clears a coarse word.
  - **Green.** Add the coarse velocity buffer to `src/gpu/sim_registry.nim`'s buffers and its per-substep clear, allocate it in `src/runtime/webgpu_compute.nim`, and bind it in `web/shaders/src/forces.wgsl` (the eighth storage binding), `web/shaders/src/forces-sph.wgsl` and `web/shaders/src/integrate.wgsl`. `forces-sph` splits each integer into `q >> k` and `q & (2^k − 1)`. Integrate decodes both words. `k` reaches `web/shaders/modules/fixed_point.wgsl` by placeholder, and `src/gpu/wgsl_lint.nim`'s `ExpectedShaderBindings` gains the entries. Record in `src/world/config_ranges.nim`: `k = 12`, SPH's 5 467 coarse units, `VELOCITY_FINE_ROOM` (24 102 velocity per reference frame left in the fine word) and the static assertion `g_fluid ≤ 1`. Scent and long range are budgeted at their live range maxima until 7.5 re-budgets them at `F_c`. If either exceeds `VELOCITY_FINE_ROOM`, `k` becomes 11. The species force is held in its own words, outside the two velocity words, and no assertion records `k` as the largest value that fits. Superseded by 7933c07 for `forces.wgsl`: the coarse word is bound only in `forces-sph.wgsl` and `integrate.wgsl`, and `forces.wgsl` binds seven storage buffers.
  - Verify the three go green, and that replacing the split's `>>` by a division (mutation) turns the suite red. No range is narrowed.
  > 2026-10-03: corrected; replaced the fine-word room of 7 251 with `VELOCITY_FINE_ROOM` (24 102), and added that the species force sits in its own words and that `forces.wgsl` binds no coarse word.
- [x] 2.5 Correct the header of `web/shaders/modules/fixed_point.wgsl`: its "far more range than a per-frame impulse ever needs" becomes the per-reference-frame convention, the two words and the assertions that hold them (N9.17). Correct the header of `web/shaders/src/forces-sph.wgsl`, whose claim of integrate's 0.7 smoothing of the fluid density the unsmoothed `p.sphDensity` decode in `web/shaders/src/integrate.wgsl` contradicts. The `sbVelocityDelta` doc in `src/gpu/sim_registry.nim` lists five writers and both words (N9.3). In `docs/one-world.md`, section "Delta buffers have one reset owner", "Four passes" becomes the five writers into two words (N9.2). Verify `just happen` green, and read the `sbVelocityDelta` doc against the writer keys in "Delta Buffers Have One Reset Owner" (the gpu-frame-registry agent check).
  > 2026-10-03: corrected; replaced the `integrate.wgsl`, `src/gpu/sim_registry.nim` and `docs/one-world.md` line cites with the symbol and section they pointed at.
- [x] 2.6 **In-app comparison at shipped defaults.** On the development display this runs at about 143 Hz, frame factor ≈ 0.42, matching 1.8's baseline. There the switch moves the low bits by less than one quantum; it is not the frame-factor-1 identity. Run the in-app procedure at shipped defaults on that display, settle 60 s, and read the same four `[gpu-profile]` lines as 1.8. The observation that settles it is no visible change in the settled look against 1.8's screenshot, and a `physics=` difference no larger than the coarse word's added cost. A difference in look returns the switch to the oracles before group 3 starts. Run seeded at `?seed=1` (`setRandomSeed(urlParamInt("seed", 0))` in `src/app.nim`), which fixes the attraction matrix and the initial particle state, so both sides settle the same world. The look matches and `physics=` differs by 0.017 ms per frame over 18 matched samples, an order of magnitude below the within-run spread. The DevTools console check is run by hand and blocks nothing.
  > 2026-10-03: corrected; replaced "the user's display", a person-owned DevTools check and scratchpad record paths with the development display and an unowned check, and the `src/app.nim` line cite with the seed call.
- [x] 2.7 Group 2 closes with `just happen` and `just check` green.

## 3. The integrator owns the substep count

- [x] 3.1 **Red.** Write suite "Substeps Follow The Tightest Coupling" in `tests/test_sim_registry.nim`
  over a stub `substepPlan` that returns count 1. It holds design N4's worked values,
  `n = max(n_T, n_c)`, with no frame-factor count: the species force's stability is the step limit's
  job (C4b), which asks for no substep count.
  - shipped settings (band 120, Max Velocity 50, ff 1, fluid off) give `n = 1`
  - stiffness 40 at `h` 50 and ff 1 gives 3
  - ff 10 with a live body gives `n_T = 5`, so the frame runs 3 at `effMaxVelocity` 36
  - ff 30 with no travel or fluid ask gives `n = 1` (not 3: the step limit holds it stable, under T1–T4 and T6 and suite "The Resized Limit Keeps Every Contact Mode Decaying")
  - the band floor 25 at ff 1 and Max Velocity 50 gives 2
  - Bodies above 0 with no live body declares no length
  - a fluid request past `SUBSTEPS_MAX` runs 3 at `effStiffness` with the stored value unchanged

  Verify it fails on values against the stub. The suite holds all seven cases in `tests/test_sim_registry.nim`.
  > 2026-10-03: corrected; replaced the reopened `n = max(n_ff, n_T, n_c)` with `ff_stable` 12 and the ff-30 case at `⌈30/12⌉ = 3`.
- [x] 3.2 **Red.** Four more failing tests:
  - Extend "Post-Step Speed Mirror" in `tests/test_physics.nim`: the cap is per reference frame (today's curve applied to `speed / ff_sub`, rescaled by `ff_sub`), per-step travel is at most `maxVelocity · ff_sub`, and the result is bit-identical at `ff_sub = 1`. It fails today because the per-step cap clips travel at `maxVelocity`.
  - Rewrite "An Enclosing Body Cannot Be Tunnelled" (`tests/test_body_core.nim`) to step at `substepPlan`'s count with the per-step travel model. It fails against the stub, because at band 25, Max Velocity 50 and ff 1 one step carries a particle 50.
  - Add suite "The Fluid Declares The Substeps Its Stiffness Needs" to `tests/test_sph_core.nim`: at every corner of the input box the declared count is the smallest whose ceiling holds the stiffness, and the harness comes to rest there.
  - In `tests/test_param_descriptor.nim`, "Descriptor Table Covers The Full Tunable Inventory" drops `sphSubsteps` from the id set, and "A Derived Bound Cites A Registered Ceiling" uses a box with no substep axis. Both fail while the descriptor and `CeilingInputs.sphSubsteps` exist.
  > 2026-10-03: corrected; replaced the `tests/test_body_core.nim` line cite with the file alone, the suite already named.
- [x] 3.3 Implement `func substepPlan*(ff: float; live: LiveValues): SubstepPlan` in
  `src/gpu/sim_registry.nim` (N1, N4) as `n = min(max(n_T, n_c), SUBSTEPS_MAX)`, with no frame-factor
  count; `FF_STABLE` and every reader of it are gone. `substepPlan` reads the `substepNeed` field each
  declaration carries (`SubstepNeedId`). In `src/world/config_ranges.nim`, `SUBSTEPS_MAX = 3` replaces
  `SPH_MAX_SUBSTEPS`, with the per-extra-substep cost at 128k beside it as a reading: 1.56 ms from the
  30 s run and 7.95 ms from the 150 s run, a lower bound (`docs/records/perf-report.md`); its comment's
  picked-by-ear wording is 4.14. The frame's substep count in `src/runtime/webgpu_compute.nim` becomes the plan, writing
  `frameFactor = ff / count`, the effective Max Velocity into the integrate params and the effective
  stiffness into the SPH params, with `bodyLive` from `liveSlots` (`src/core/body_core.nim`). The
  per-reference-frame cap goes in `web/shaders/src/integrate.wgsl` and its oracle in
  `src/core/physics_core.nim`. `BODY_BAND_MIN = 25.0` becomes a stated literal in `src/world/config_ranges.nim`,
  and `BODY_BAND_FLOOR`, `BODY_LARGEST_SUBSTEP_DT`, `BODY_LARGEST_FRAME_FACTOR` and the tests pinning
  them leave `src/core/body_core.nim` and `tests/test_body_core.nim`. Verify 3.1 and the first three parts of
  3.2 pass.
  > 2026-10-03: corrected; replaced the reopened plan that removed `FF_STABLE` at named line cites and re-derived `SUBSTEPS_MAX` from the fluid's ceiling.
- [x] 3.4 Remove the Substeps slider:
  - the `sphSubsteps` descriptor in `src/control/param_descriptor.nim`
  - `CeilingInputs.sphSubsteps`, where `ceilingInputs` fills it, where `evaluateCeiling` reads it, the `ceilingInputBox` axis and `minimumCeiling`'s corner; the reason text (`ceilingReason`) and the Stiffness hint name the interaction radius, fluid radius and time scale. The ceiling is then evaluated at `SUBSTEPS_MAX` throughout, which is the count the plan serves (the `stableStiffnessCeiling` call in `substepPlan`, `src/gpu/sim_registry.nim`), so `minimumCeiling` rises — that rise is what 3.2's three red tests in `tests/test_param_descriptor.nim` expect.
  - the `sphSubsteps` state field in `src/world/simulation_state.nim` and `src/world/config.nim`
  - the `sphSubsteps` preset field and its read and write in `src/world/preset.nim`; an old file's key is then left unread
  - `SPH_SUBSTEPS_MIN/MAX` and their static assertion in `src/world/config_ranges.nim`. `SPH_SUBSTEPS_MAX` is already an alias of `SUBSTEPS_MAX`, landed by 3.3, so every remaining reader takes `SUBSTEPS_MAX` directly.
  - `sphSubsteps` in the exemption list in `tests/test_response_probe.nim`. Its `PreCalibrationTable` is a frozen measurement record, so principle 12 has it annotated rather than rewritten: the `sphSubsteps` FAIL row and the prose naming its exemption both stay, under a note saying the slider is gone. Then every `sphSubsteps` and `SPH_SUBSTEPS_*` reference in `tests/test_sph_core.nim`, `tests/test_sim_config.nim`, `tests/test_preset.nim`, `tests/test_config.nim`, `tests/test_sim_registry.nim` and `tests/test_param_descriptor.nim`

  Then fix the docs. `docs/help/30-fluid.md` loses the Substeps line and each Interacts line naming Substeps, and its stiffness line names Interaction Radius, fluid radius and time scale (N9.7). `docs/research/slider-interactions.md` edges 38, 39 and 40 and the Body Reach floor edge 10 are rewired to the integrator's count, and so is every other place that file makes the count a fluid setting: the `sphSubsteps` row in the slider table, `fluidStrength`'s "turns substeps on", the substep-loop line `clamp(sphSubsteps,1,3)` only when `fluidStrength ≠ 0`, the edge index row, the `fluid -->|substep count|` arrow in the diagram, the open-problem entries naming Substeps and `ceilingReason`, and the two lines of the "Planned rewiring" section that name this removal as pending ("Removes Substeps" and "Replaces Body Reach's velocity floor"). Verify 3.2's last part passes, `tests/test_help_content.nim` passes, and a read of the three strings finds the ceiling's three inputs and no substep control (the sph-scale agent check).
  > 2026-10-03: corrected; replaced the line cites into the removal sites, test files and docs with symbols, rows and section names.
- [x] 3.5 Amend the other changes' artifacts that name the removed floor and slider:
  - `parametric-bodies` design D13: the band floor is the stated 25.0, and the integrator's travel count holds a particle inside it (N4, N10).
  - `calibrate-shipped-defaults` names no `sphSubsteps`: it runs no fixtures, and its one derived value is the SPH radius fraction floor of 0.21 from `2 / INTERACTION_RADIUS_MIN` (its design, Decision 2).

  Verify `openspec validate parametric-bodies --strict` and `openspec validate calibrate-shipped-defaults --strict` pass.
  > 2026-10-03: corrected; replaced path:line cites and the drop of fixture F's `sphSubsteps` in `calibrate-shipped-defaults`, which runs no fixtures.
- [x] 3.6 Group 3 closes with `just happen` and `just check` green.

## 4. Onset fade and gates G1.1–G1.5

- [x] 4.1 **Red.** Add three suites to `tests/test_physics.nim`, each over a stub fade in `src/core/physics_core.nim` that returns 1:
  - "Attraction Fades Past The Onset" (crowd-onset: the fade is exactly 1 at and below the onset and `ρ_on / ρ` past it; repulsion untouched, attraction scaled)
  - "The Species Term Is Zero At Strength Zero"
  - "The Species Term Is Untouched Below The Onset", at pair gain × strength 0.7, 1, 2.5 and 5 (new Force Strength 0.14, 0.2, 0.5 and 1, C10 test 4) and frame factor 1

  Verify each goes red. The first fails on values against the stub. The third turns red when the fade is folded into `forceMultiplier * invDistance` (mutation).
  > 2026-10-03: corrected; replaced the removed world pressure's stub oracle and suite "Pressure Past The Onset", with its saturation and Tait mutations, by the onset fade's.
- [ ] 4.2 **Verify the oracle's fade and limit** (design C3, C4b). On disk: `crowdOnsetFade`, `polynomialRestoringSlope`, `exponentialRestoringSlope` and `stepLimit` in `src/core/physics_core.nim`; `meanCrowdDensity`, `contactFloorDensity` (reading `CROWD_PACKING_CONSTANT`) and the onset `max(x_on·ρ̄, ρ_floor)` in `src/core/balance_core.nim`; the density-ceiling block and suite "The Density Ceiling" deleted. The binned stepped oracle world with `parametric-bodies` D16 bodies belongs to 4.3, which holds its only readers. What remains:
  - Read the crowding-ceiling comments under `FORCE_STRENGTH_MIN`, `CROWDING_STRENGTH_MIN` and `CROWDING_STRENGTH_MAX` in `src/world/config_ranges.nim` (N9.9, C9) and confirm they say crowding shapes texture and bounds no compression; rewrite any that do not.
  - Verify 4.1's three suites pass.
- [x] 4.3 **Simplify the calibration suites.** The binned oracle world and its suites exist (`src/core/balance_core.nim`, and the calibration suites in `tests/test_balance_core.nim`). In `tests/test_balance_core.nim`:
  - replace `CALIBRATION_SEEDS` and `HELD_OUT_SEEDS` with `GATE_SEEDS = [42, 7, 1001]`, delete `boundMargin`, and have every gate compare its three-seed mean with its bound
  - run every arm at 128 000 particles under `calibrateBalance`; the 16 000-particle arms and the `calibrateBalance128k` define go
  - "Compression Is Not Remembered" holds the mean ratio at most 1, and `RELAXATION_BOUND_16K` goes

  In `justfile`, delete `calibrate-balance-128k` and restate the comment above `calibrate-balance` for three seeds at 128 000. Verify `nim c {{native_flags}} -d:calibrateBalance tests/test_balance_core.nim` compiles, `just test`'s output names none of the calibration suites, and `grep -rn 'calibrateBalance128k\|HELD_OUT_SEEDS\|CALIBRATION_SEEDS\|boundMargin\|RELAXATION_BOUND_16K' tests justfile` is empty.
  > 2026-10-03: corrected; replaced a step that rewrote a scratchpad seeds file, and the `tests/test_balance_core.nim` line range with the suites it pointed at.
- [x] 4.4 **Gate G1.1, the onset; it gates 4.7.** Add one reporting arm under `calibrateBalance` that asserts nothing. On the gate seeds at 128 000 particles and radius 50, polynomial model, one and four species, no coupling but the species force, it prints the p99.9 of `x` at the end of the window, the floor at the preset `repulsionEnd`, and the band's lower edge. Other counts, radii, species counts and the exponential model are unmeasured. `x_on = 6.3` is picked by ear and is not derived from this run. The run read, at uniform crowd density 40.40 and a contact floor of `x` 0.094: one species 10.56–11.46 (mean 10.99), four species each attracting only itself 2.88–3.34 (mean 3.13), so 6.3 lies below every one-species settle and above every four-species settle.
  > 2026-10-03: corrected; replaced a person-attributed placement of `x_on` and a scratchpad record destination with "picked by ear" and the readings inline.
- [ ] 4.4b **Red, then green: the lumped stiffness step limit (design C4b).** In
  writing order:
  - **Red, unit grain (`tests/test_physics.nim`), against a stub `stepLimit` returning 1 and a stub
    slope returning 0, so each fails on values, not on a missing symbol:** in suite "The Step Limit", T1 test "a
    calm particle's step is untouched at every frame factor", T2 test "a limited step never carries 2 *
    ff * s * D past the bound" and T4 test "the stiffness words decode to the summed slope"; T3 suite
    "A Species Pair's Restoring Slope Is Its Radial Derivative"; T6 suite "A Limited Step Leaves The
    Carried Velocity" (the step limit scales the species force and nothing else), T8
    (amend "A Full Crowd Decodes To Its Impulse" with a `D > 0` arm). T5a–T5d, T7 and T10 belonged to
    the removed pressure and are dropped; "The Resized Limit Keeps Every Contact Mode Decaying" holds the
    overshoot property.
  - **Green.** `src/core/physics_core.nim`: `stepLimit`, the species pair's radial slope
    (`polynomialRestoringSlope`, `exponentialRestoringSlope`), and `decodeStiffness`. `src/core/balance_core.nim`: `sweepPairs` accumulates the
    stiffness words (both particles, since the slope is symmetric) and the species force words;
    `integrateParticles` decodes them and applies `stepLimit` to the species force alone.
    `src/world/config_ranges.nim`: `STIFFNESS_FIXED_POINT_SCALE`, `STIFFNESS_COARSE_SHIFT` with its static
    assertions (C8), `PRESSURE_STEP_BOUND = 2` with its condition. `FF_STABLE` and `n_ff` are deleted.

  On disk: the green part (`stepLimit` and the restoring slopes in `src/core/physics_core.nim`, the words
  in `src/core/balance_core.nim`) and the suites above. What remains: swap in the stub `stepLimit` and the
  stub slope, confirm each red test fails on values for its stated reason, restore, and confirm green.
- [ ] 4.5 **Gate G1.5, the stability gate's arms A and D (design C15); it gates 4.7.** The step
  limit replaces the `ff_stable` bisection (C15). Gate G1.2, the
  stiffness trade, is moot: the stiffness `K` and loop limit `B_L` it measured no longer exist. On the
  gate seeds at 128 000 particles, radius 50, one self-attracting species, under the species step limit
  (4.4b):
  - run arms A (sustained shipped friction) and D (unsteady/held-frame schedules) at 16 000 and
    128 000 particles, radius 50, plus 16 000 at radius 150, in place of the `ff_stable` bisection and
    the jittered arms through substeps. Arms B (sustained `FRICTION_MIN` against the stiffness-zero
    world) and C (cap contact) went with the pressure
  - first, give `src/core/balance_core.nim` a float64 position sum behind a calibration define, storing each
    position rounded to f32 after the sum. Below ff 1 the f32 sum adds about 5e-5 to 7e-5 of travel
    per step: in a time-model-units spike, ff 0.42 read 0.000131 in f32 and 0.000062 in float64, under
    ff 1's 0.000077

  An arm warmer than frame factor 1 (for an arm whose frames run below frame factor 1, read with
  positions summed in float64, and report its f32 reading beside it ungated) fails the check on the
  step limit. The fix goes in the limit's mechanism (design C4b), `θ` stays the arithmetic bound it
  is, and 4.7 waits. Report per-seed readings and means; the arm's bound is the ff-1 reading itself,
  so no run sets it.
  - **First smoke reading, under `time-model-units`' design D4, D5 and D9, 2000 particles, not the
    gate's 16 000/128 000.** `nim c -r -d:release -d:calibrateBalance -d:calibrateSmoke
    --styleCheck:error --styleCheck:usages --warningAsError:Deprecated --warningAsError:BareExcept
    --warningAsError:CStringConv --warningAsError:EnumConv --warningAsError:HoleEnumConv
    --warningAsError:SmallLshouldNotBeUsed --warningAsError:ProveInit --warningAsError:UnusedImport
    --warningAsError:Effect --hint:XDeclaredButNotUsed:on tests/test_balance_core.nim`: the held
    crowd's mean peak density failed against the stiffness-zero control; the released crowd's mean
    neighbour count read a compression ratio of 1.232 against Compression Is Not Remembered's ≤ 1.0;
    arm A at frame factor 0.42 read a mean ratio of 2.867 against frame factor 1's f32 sum, ungated per
    this task. These readings were taken with the removed pressure acting.
- [ ] 4.6 **Reopened**: reruns under the lumped stiffness step limit
  (4.4b) rather than the explicit push. **Gate G1.3, the stacked hold; it gates 4.7.** At `x_on`, run
  the 128 000-particle stacked hold on the gate seeds with a no-body control bounded to 100 held
  frames, under the step limit. Record the after-release neighbour ratios, and the far crowd's mean
  speed under the hold over the same seed's no-body run, checked against `FAR_SPEED_MARGIN`. The run
  checks the margin and does not set it. The held-peak comparison against the stiffness-zero control
  went with the pressure.
- [ ] 4.7 **Rewritten**: `FF_STABLE` is deleted (proven dead, 3.1/3.3),
  not recorded. Record `CROWD_ONSET_RATIO` (`x_on` = 6.3, picked by ear, with the settles G1.1 records
  on either side of it), `PRESSURE_STEP_BOUND` (`θ = 2`, with the symplectic-bound condition from 4.4b) and
  `FAR_SPEED_MARGIN`, each with one or two lines saying whether it is arithmetic or picked by ear.
  `K` and `B_L` no longer exist. `FAR_SPEED_MARGIN` is a test tolerance and stays in
  `tests/test_balance_core.nim`. It SHALL be derived from what suite "A Compressed Crowd Stays Local"
  compares (4.16), not picked by ear and not set by a run's spread. The 0.0734 on disk is not yet
  derived.
  The test reads the owner in `src/world/config_ranges.nim`. Verify `just happen` green.
- [ ] 4.8 **Verify the wired onset fade** (design N3 step 5, C3). On disk: `web/shaders/src/forces.wgsl`
  reads `crowdOnsetFade(crowdDensity, params.crowdOnset)` beside `attenuationOnThis` and writes the
  stiffness and species force words (both particles get the same slope, per pair); the crowd buffer
  is stride 5 (crowd density, stiffness fine, stiffness coarse, species velocity x and y) in
  `src/gpu/sim_registry.nim`; `stepLimit` runs in `web/shaders/src/integrate.wgsl`;
  `PRESSURE_STEP_BOUND`, `STIFFNESS_COARSE_SHIFT` and `STIFFNESS_FIXED_POINT_SCALE` reach the shaders
  by placeholder in `src/gpu/shader_config.nim`; the producer `crowdOnset` in `src/gpu/sim_registry.nim`
  composes `max(x_on · ρ̄, ρ_floor)` from `src/core/balance_core.nim`'s two density functions, and suite
  "The Crowd Onset Comes From The Density Functions" in `tests/test_sim_registry.nim` holds it. What
  remains, after 4.7: verify that suite passes and `just calibrate-balance` is green at the recorded
  constants.
- [ ] 4.9 **Reopened**: re-read with the stiffness atomics counted (S4),
  and the "frame factor 30, 3 substeps" reading (design N4) becomes 1 substep unless travel or fluid
  asks for more (4.4b, 3.1/3.3). **Gate G1.4, the settled headroom and the added words' in-app cost;
  the group cannot close before it.** The pressure's in-app cost is moot. Run the in-app procedure at `MAX_PARTICLES` and the shipped radius. Read `physics=` and `coupled=` on:
  - a settled world with the coarse word bound and unbound
  - a uniform world at two radii
  - a world settled over a window long enough that its last four readings stop rising

  From these, record the per-neighbour cost, the word's cost and the settled headroom, and check them against the neighbour-sweep allotment. The allotment is picked by ear at 10.57 ms (design, "Constants") and states so beside itself; this run checks it and does not set it. Then read `physics=` and the frame time at time scale 0.5 and 5 on the 143 Hz display (frame factor ≈ 0.42 and 4.2), and with frames held past the 0.05 s cap at time scale 5 (frame factor 30, one substep unless travel or the fluid asks for more). Record the added cost per substep against the allotment, and whether a capped frame recovers when its load goes.
  - Record in `docs/records/perf-report.md`.
  - **Done:** the comment on `LONG_RANGE_GRID_INDEX_DEFAULT` in `src/world/config_ranges.nim` no longer calls 3.75 ms "the settled 128k headroom"; it reads "A declared choice: 512 x 256" and points to `docs/records/perf-report.md` for the solve's GPU time (N9.15).
  - A cost past the allotment is returned to the caller without narrowing the time-scale range.
- [ ] 4.10 **Reopened.** Help and docs for the onset fade. The task was checked off for the removed pressure.
  - `docs/help/12-species.md`, the `forceStrength` entry: say that below the onset particles of different species still pass through each other at any Force Strength, while attraction past the onset fades (N9.8). The entry states pass-through only at Force Strength 0.
  - **Done:** the `crowdingStrength` entry in `docs/help/12-species.md` says crowding shapes clump texture, and that past the onset the pull fades whatever the slider says.
  - **Done:** `docs/one-world.md` states the fade as part of the pair law, one onset for the whole world.
  - `docs/research/slider-interactions.md`: edge 30 is rewired (**done**). Edge 27 still says "no term pushes a packed crowd apart", which contradicts `crowd-onset`, "A compressed crowd relaxes when the compressor goes": the pair law's repulsive core pushes a packed crowd apart while Force Strength is above 0. Reword it to that.
  - **Done:** `docs/help/10-simulation.md`, the `timeScale` entry, says that in a dense crowd a higher Time Scale makes the species forces act more weakly per 1/120 s of world time, and that the mouse, a blast and a body keep their full strength.

  Verify `tests/test_help_content.nim` passes.
  > 2026-10-03: reopened; replaced "Help and docs for the pressure": help saying crowds above the onset push apart, crowding as what bounds collapse, the pressure as part of the pair law, and a Time Scale line that dense crowds answer the mouse, blast and bodies more slowly per reference frame.
- [x] 4.12 Amend the other changes' artifacts that waited on `coupling-balance`'s pressure:
  - `openspec/changes/parametric-bodies/tasks.md`, tasks 9.2 and 9.3: they wait on `core-force-interface` 12.1, not on `coupling-balance`.
  - `openspec/changes/parametric-bodies/design.md` gains the findings from design C6 (held-world heat) and design Risks (a body's own motion is not in the travel count).
  - `calibrate-shipped-defaults` waits on nothing here: it runs no fixtures and no calibration runs. The crowding ceiling `CROWDING_STRENGTH_MAX` is a look choice picked by ear, bounding no compression because the onset fade thins attraction at every crowding strength (its design, Decision 1; C12).

  Verify `openspec validate parametric-bodies --strict` and `openspec validate calibrate-shipped-defaults --strict` pass.
  > 2026-10-03: corrected; replaced path:line cites and the `calibrate-shipped-defaults` fixture C, `c_hold` and `c_soften` amendment, which that change no longer has.
- 4.13 **Withdrawn**, no longer a task: the comment beside `CROWDING_STRENGTH_MAX` is rewritten as a look choice picked by ear by `calibrate-shipped-defaults` task 3.1, which owns "The crowding and scale ranges".
- [x] 4.14 **The integrator's picked values say so.** The comments on `SUBSTEPS_MAX` and `CROWD_ONSET_RATIO` in `src/world/config_ranges.nim` state that each is picked by ear; the per-extra-substep cost beside `SUBSTEPS_MAX` stays as a reading, which `docs/records/perf-report.md` records. G1.1's settles on either side of `CROWD_ONSET_RATIO` are recorded in design C3, not beside the constant. Verify by reading each comment against `parameter-range-authority`, "A bound is arithmetic or picked by ear, and says which".
  > 2026-10-03: corrected; replaced the factor-3 margin comment, now derivation work in 4.16, and the settles beside `CROWD_ONSET_RATIO`, which the comment on disk does not carry.
- [ ] 4.15 **Red, then green: a suite for "Crowding leaves the onset fade alone"** (`bounded-crowding`). In `tests/test_physics.nim`, suite "Crowding Leaves The Onset Fade Alone" holds that `crowdOnsetFade` at a fixed density and onset returns the same value at crowding 0 and at `CROWDING_STRENGTH_MAX`, and that the onset `crowdOnset` composes reads no crowding input. Verify it fails against a stub fade that multiplies by `1 + crowding`, then passes.
- [ ] 4.16 **Red, then green: derive the frame-factor settle margin.** In `tests/test_balance_core.nim`, replace the factor 3 in suites "The Species-Only World Stays Settled At Every Frame Factor" (mean speed per reference frame, ff 10 and 30 against ff 1) and "The Fluid Stays Settled At Every Frame Factor" (p99.9 speed per reference frame, ff 12 and 30 against ff 1, at the stiffness and viscosity ceilings) with a bound derived from the arithmetic of what each suite compares, written beside the bound (`crowd-onset`, "The step cannot overshoot at any frame factor"). The derivation is built from:
  - friction per reference frame, `retention^ff`, which matches ff 1's decay at matched world time
  - the step limit, `2·ff·s·D` held to `PRESSURE_STEP_BOUND`, which bounds how far one large step can move a particle past ff 1's path
  - the sampling of the statistic each suite reads at `T7_PARTICLES` particles on `T7_SEEDS`
  - f32 rounding over the steps each suite runs, at 2^-24 per operation

  Verify it fails against a `stepFrame` that applies retention once per step instead of `retention^ff`, then passes against the code.

  In the same file, replace `FAR_SPEED_MARGIN` (0.0734, a run's mean ratio plus its largest seed distance) in suite "A Compressed Crowd Stays Local" with a margin derived from what that suite compares: the far crowd's mean speed under the stacked hold over the same seed's no-body run (`crowd-onset`, "A hold does not heat the far world"). The derivation is built from:
  - the body force falling to exactly zero at `STACK_CLEARANCE`, twice the band (`bodyForceAt`), so a far particle draws no body force
  - the sampling of the far crowd's mean speed at the far crowd's particle count on the gate seeds
  - f32 rounding over the held frames, at 2^-24 per operation

  Verify it fails against a body force that keeps a nonzero tail past twice the band, then passes against the code.

## 5. The field reaches particles only as force

- [x] 5.1 **Red.** Four failing checks:
  - Suite "No Render Shader Reads The Field" in `tests/test_wgsl_lint.nim`. It reads the shader names `src/runtime/webgpu_render.nim` embeds from its `staticRead` lines, and holds that none of those sources imports `field_grid` or `colormap` or names `fieldTexture`, and that `src/runtime/webgpu_render.nim` names neither `activeFieldView` nor `fieldSampledView`. It fails today on `render`, `fade`, `tonemap` and `field-composite`, and on the view names.
  - `tests/test_param_descriptor.nim`'s id set drops `fieldOpacity`.
  - `tests/test_response_probe.nim`'s `MustPass` swaps `fieldOpacity` for `rdFieldForce`, per control-legibility.
  - `tests/test_preset.nim`: a previous-version preset carrying `colormapIndex` and `fieldOpacity` applies without error, and neither value reaches the decoded preset.

  Verify each fails for its stated reason.
- [x] 5.2 Remove every visual path from the field (design N6):
  - **Delete** `web/shaders/src/field-composite.wgsl`, `web/shaders/modules/colormap.wgsl`, `src/colormap_core.nim`, `tests/test_colormap_core.nim` (and its import in `tests/test_all.nim`) and `docs/help/41-rd-field.md`.
  - **Shaders.** Remove the field reads in `web/shaders/src/render.wgsl` (`fieldTint`, `fieldPull`), `web/shaders/src/fade.wgsl` (`fieldGradient`) and `web/shaders/src/tonemap.wgsl` (`fieldLight`, `fieldCoverage`), and the field bindings from the render, fade and tonemap layouts. Glow keeps its camera at binding 4.
  - **Struct members become pads** in `src/gpu/gpu_types.nim`: `RenderParams.fieldOpacity` and `colormapIndex`, `FadeParams.fieldDriftScale`, and `TonemapParams.colormapIndex` and `fieldOpacity`.
  - **Nim.** Remove:
    - `FIELD_LIGHT_STRENGTH` and `FIELD_DRIFT_SCALE` from `src/gpu/shader_config.nim`
    - the field-composite pipeline, layout, bind group and present step, and every field view, from `src/runtime/webgpu_render.nim`
    - the field entries from `src/gpu/wgsl_lint.nim`'s `ExpectedShaderBindings`
    - `setColormapImpl`, the preset capture and apply, the colormap catalog and the `colormaps`/`getColormap` accessors from `src/api/web_api.nim`
    - the `rd-field` group, the `fieldOpacity` descriptor and `fieldUnlit` from `src/control/param_descriptor.nim` and `src/control/dormancy.nim`
    - `fieldOpacityProbe` from `src/control/response_probe.nim`
    - the `colormap_core` entry from `tools/wgsl_bundle.nim`
    - the fields in `src/world/config.nim` and `src/world/render_state.nim`
    - the `colormapIndex` and `fieldOpacity` preset fields, with their capture, apply and clamp, in `src/world/preset.nim`
  - **Panel.** Remove the colormap and `rd-field` uses in `web-ui/src/components/Panel.tsx`, `web-ui/src/state.ts`, `web-ui/src/garden-api.ts`, `web-ui/test/state.test.ts` and `web-ui/test/param-groups.test.ts`.
  - **Comment.** Drop the field-composite remark in `src/main.nim`.

  Verify 5.1 passes, "The Bundled Shaders Declare Their Registered Bindings" and `tests/test_gpu_types.nim` pass, `just test-ui` passes, and `just happen` fails while any importer of `colormap_core` remains.
  > 2026-10-03: corrected; replaced the line cites into the removal sites with the symbols and files they pointed at.
- [x] 5.3 Update the docs for the removal:
  - `docs/help/52-bloom.md`: the Field Opacity mentions go, and the bloom-off dimming is now true (N9.4).
  - `docs/research/slider-interactions.md`: edges 53–58 and the Field Opacity and Colormap nodes go.
  - `docs/one-world.md`, `docs/enforcement.md` (the `colormap_core` oracle row, and `field-composite` in the `bloom_core` row), `tests/README.md` (the `test_colormap_core` rows and oracle lists) and `web/shaders/README.md` lose their field-composite and colormap lines.
  - Regenerate `docs/records/control-legibility-report.md` through suite "The Measured Table Is The Deliverable".

  Verify `tests/test_help_content.nim` and `tests/test_response_probe.nim` pass.
  > 2026-10-03: corrected; replaced the `docs/help/52-bloom.md` line cites with the file alone.

## 6. The long-range pull in the pair unit

- [x] 6.1 **Red.** Add three suites to `tests/test_long_range_core.nim`:
  - "The Pull Does Not Depend On Mesh Size": every size in `LR_GRID_SIZES`, sampled 240 and 600 from the clump's centre along +x and +y, clump placed by seeds 42/7/1001 (design C2)
  - "The Pull Is The Pair Unit Spread By The Green's Function": reach `LONG_RANGE_REACH_MAX`, sampled 240 from the centre along +x and +y on every size, same seeds, radii 10, 50 and 150 (design C1)
  - "One Long-Range Full Effect Holds At Every Radius": `F_LR`'s derivation in `src/core/balance_core.nim` returns one value at radii 10, 50 and 150

  Verify all three fail on today's code: the 4.006–4.010 mesh ratio, the `cellArea` factor, and a full effect moving with the radius. The first two suites' tolerances are re-derived by 6.4.
  > 2026-10-03: corrected; replaced tolerances taken from a run's spread (0.1977%, 0.2607%, 0.1063%, 0.1258%, 0.7466%, 4.320%) with a pointer to 6.4's derived tolerances.
- [x] 6.2 Add a `long_range_core` force-scale function to `src/core/long_range_core.nim`: `U(R) = u0 · R² · (a + R) / a²` with `a = √(A_world / (π · x_on))`, reading `CROWD_ONSET_RATIO` from 4.7. `src/runtime/webgpu_compute.nim` writes it to `LR_FORCE_SCALE`. The long-range arm of `unitImpulse` and the `F_LR` reference-colony derivation go in `src/core/balance_core.nim`. Verify 6.1 passes and "The Solve Is Linear In The Source Densities" stays green. Until 7.6's conversion lands, a saved non-zero long-range world loads unconverted. No shipped preset carries one: the long-range default in `src/world/preset.nim` is 0.0.
  > 2026-10-03: corrected; replaced the name `X_ON` with `CROWD_ONSET_RATIO`, and the line cites `src/runtime/webgpu_compute.nim:1125-1126` and `src/world/preset.nim:276` with symbols.
- [x] 6.3 Update the long-range help. The `longRangeStrength` line in `docs/help/35-long-range.md` says that at a fixed strength a larger interaction radius strengthens the pull about as its square, and `docs/research/slider-interactions.md` edge 46 is rewired to mesh-independent. Verify `tests/test_help_content.nim` passes.
- [ ] 6.4 **Red, then green: derive the long-range tolerances.** Replace each run-derived tolerance in suites "The Pull Does Not Depend On Mesh Size" and "The Pull Is The Pair Unit Spread By The Green's Function" (`tests/test_long_range_core.nim`) with one derived from the arithmetic of what the suite compares, written beside the tolerance (`coupling-contract`, "The long-range pull is measured in the pair unit and not in mesh cells"). The derivation is built from:
  - the mesh cell width on each size in `LR_GRID_SIZES` against the sample distance (240 and 600), which bounds the deposit and gradient discretisation error at the sample
  - the clump's deposit footprint, its radius in cells on each size
  - the pair unit `U(R)` at radii 10, 50 and 150, which scales the compared impulse
  - f32 rounding over the solve: the solve's operation count times `2^-24`

  **Red:** with the derived tolerance in place, confirm the suites fail with the `cellArea` form swapped back in (the 4.006–4.010 ratio) and with a `2π` slip (mutations). **Green:** confirm they pass on the landed unit. Where a derived tolerance is tighter than the solve meets, the fix goes in the solve or the derivation's stated terms, never a widened literal.

## 7. The 0–1 strengths and schema version 5

- [ ] 7.1 **Red.** Write suite "Strength Is A Fraction Of The Full Effect" in `tests/test_balance_core.nim`. Per coupling, the stepped oracle's impulse at strengths 0.25, 0.5 and 1 is that fraction of `F_c · u0` within the oracle's tolerance, at the reference configuration (N2). For fluid and scent, the ratio of today's impulse at the old maximum to `F_c` is above 1. Verify it fails on values against today's gains. If the fluid or scent ratio is not above 1, stop and return the numbers to the caller without choosing another constant (N2).
- [ ] 7.2 **Red.** The coupling loop in the static block of `src/world/config_ranges.nim` (the `strengthFloor` loop) also holds each of the six ceilings at exactly 1. A per-coupling static assertion holds `g_c` equal to `F_c / unitImpulse(unit_c, referenceConfig)`. The waypoint assertion holds every `FORCE_WEATHER_WAYPOINTS` strength inside the new range. `tests/test_param_descriptor.nim` "Descriptors Agree With The Range Authority" holds each strength descriptor to `[0, 1]`. Verify the build fails on today's 5, 37.5 and 0.08 maxima and on the waypoints above 1.
- [ ] 7.3 **Red.** Write the version-5 suite in `tests/test_preset.nim` (C10 test 8, N7). It converts every coupling strength at each size in `LR_GRID_SIZES` and at radii 10, 50 and 150 by the N7 table, and holds:
  - zero stays exactly zero
  - the clamp applies once, last
  - a version-4 preset with Force Strength 2.5 decodes to 0.5
  - a version-1 fixture carrying Force Strength converts through both branches
  - `V1_FIELD_FORCE_SCALE` composes with the scent factor (the extension of test "a legacy preset zeroes the strengths its mode excluded" in suite "A Legacy Preset Loads As The World It Described")
  - `sphSubsteps`, `colormapIndex` and `fieldOpacity` are dropped without error

  Add the check `V1_FIELD_FORCE_SCALE == 1 / FIELD_PATTERN_SHRINK` that the comment on `V1_FIELD_FORCE_SCALE` in `src/world/preset.nim` claims exists (N9.11). Verify the suite fails at `CURRENT_SCHEMA_VERSION` 4. The `V1` check passes on first run, because the relation holds today.
- [ ] 7.4 **Red, then green: the full effects are arithmetic** (N2). The species step limit scales the
  species force alone (4.4b), so `F_edge` is computed with the onset fade acting and no step limit.
  - **Red.** In `tests/test_balance_core.nim`, a check that the fluid's, scent's and long range's `F_c`
    each equal `F_edge`, the pair force's peak edge impulse on a clump at the onset density at pair
    strength 1, and that the deposit's equals `RD_DEPOSIT_MAX`. It fails against a stub `F_edge`.
  - **Green.** `F_edge` in `src/core/balance_core.nim`, computed from the pair law at the reference configuration (N2). Each `F_c`
    in `src/world/config_ranges.nim` reads it or states the arithmetic beside itself.

  The check holds the derived values; it is not their source. Verify red then green.
- [ ] 7.5 Set the gains, ranges and defaults (N2, N7):
  - **Constants in `src/world/config_ranges.nim`.** Each `F_c` and `g_c` states the arithmetic that sets it (7.4).
  - **Ranges.** The six strength ranges run 0–1. **Done:** the comment on `LONG_RANGE_STRENGTH_MAX` states the uniform coupling range, "Zero to one, the same range as FLUID_STRENGTH_MAX." (`parameter-range-authority`, "Every coupling strength ranges from 0 to 1").
  - **Gain sites.** `g_pair` 5 in `forceMultiplier`, `g_fluid`, `g_scent`, `g_LR · U(R)` and the deposit × 0.08 each reach their one site, through `src/runtime/webgpu_compute.nim` or `src/gpu/shader_config.nim`. `g_scent(s)` carries 8.4's `rdScentGainFactor(s)` correction over: `g_scent(s) = g_scent(1) · rdScentGainFactor(s)` (design N5). `rdDeposit`'s concentration full effect becomes its own constant, and every reading of `RD_DEPOSIT_MAX` as a concentration reads that constant: every `RD_DEPOSIT_MAX` read in `tests/test_field_core.nim`, the static assertions and regime floors on `RD_REGIMES` in the static block of `src/world/config_ranges.nim`, and the comments that name `RD_DEPOSIT_MAX` as a concentration in `src/core/field_core.nim`, `src/world/config_ranges.nim`, `web/shaders/src/field-deposit.wgsl` (the normalized-weights note) and `web/shaders/src/field-resolve.wgsl` (the cap-scale-fold-floor note). The strength range reaches the `rdDeposit` descriptor in `src/control/param_descriptor.nim`, the `rdDeposit` clamp in `src/world/preset.nim` and the `rdDeposit` row of "Descriptors Agree With The Range Authority" in `tests/test_param_descriptor.nim`, and the `rdDeposit == RD_DEPOSIT_MAX` check in suite "Preset Clamp Behavior Contract" (`tests/test_preset.nim`) is checked against the one it means.
  - **Restated constants.** Force Weather waypoints become 0.16, 0.32, 0.48, 0.24 and 0.10 (`FORCE_WEATHER_WAYPOINTS` in `src/world/config_ranges.nim`). This change owns these numbers, because its 0–1 rescale converts them; `calibrate-shipped-defaults` owns only their provenance, that the waypoints were picked by ear (design N7). `FORCE_WEATHER_MAX_STEPS[fxStrength]` becomes 0.002 (`src/world/climate_core.nim`). `RD_REGIME_HIGH_FEED_DEPOSIT` becomes 0.5, and every `RD_REGIMES` `minDeposit` is restated on the strength scale.
  - **Defaults.** Force Strength 0.2, `rdDeposit` 0.25, and the scent default converted, in `src/world/simulation_state.nim` and `src/world/preset.nim`.
  - **Precision.** `forceStrength` precision goes from 1 to 2 in the `forceStrength` descriptor in `src/control/param_descriptor.nim`, with the before (a 0.1 step against the 0.2 default) and the after recorded beside it (N9.12).
  - **Word budget.** The scent and long-range word budgets from 2.4 are re-budgeted at `F_c`. Scent's 2.4 budget (18.75 fine-word units) assumes the inhibitor stays in [0, 1], which no code holds: `web/shaders/src/field-resolve.wgsl` floors the fold at 0 with no ceiling (`resolvedInhibitor`), and the Gray-Scott update in `web/shaders/src/rd-step.wgsl` (`nextA`, `nextB`) clamps nothing. The re-budget either adds a ceiling or a test that holds one, or budgets scent from a gradient peak picked by ear and stated so beside the budget, which the band sweep checks; the gradient reading beside `RD_INHIBITOR_GRADIENT_PEAK` in `src/core/field_core.nim` may stay as explanation, not as the budget's source.

  Verify 7.1 and 7.2 pass, the `src/control/shipped_mapping.nim` static gate is green with MIDI and audio rows unchanged, and "The Sweep At Calibrated Thresholds" in `tests/test_response_probe.nim` stays green with `rdFieldForce` in `MustPass`.
- [ ] 7.6 Land schema version 5 in `src/world/preset.nim` (C7, N7):
  - `CURRENT_SCHEMA_VERSION` becomes 5, with a `fromVersion < 5` branch after the version-1 and 3/4 branches of `migrate`.
  - The branch records the `x_on` and the `F_c`/`g_c` set version 5 converts against, each held equal to its live constant by a static assertion.

  Verify 7.3 passes.
- [ ] 7.7 **Runs after the limit lands**: the one-frame stepped
  measurements pass through integrate's step limit (4.4b) like every other writer. **Red, then green.** Write suite "Couplings Are Compared On One Scale" in `tests/test_response_probe.nim` (C10 test 9). Each strength probe's impulse, in `u0` at the reference configuration, must match a one-frame stepped measurement of its coupling in `src/core/balance_core.nim`'s binned world. The suite reports each coupling's `x*` and asserts no bound on it. Then make `src/control/response_probe.nim` report every strength probe in `u0`, `longRange.impulseShare` included. Verify red then green.
- [ ] 7.8 Update the help and docs for the 0–1 scale:
  - `docs/help/12-species.md`, `docs/help/30-fluid.md`, `docs/help/35-long-range.md`, `docs/help/35-bodies.md`, `docs/help/40-rd.md` and `docs/help/42-chemistry.md`: each strength line says what 1 means under the contract, and every Interacts line naming a rescaled strength is updated.
  - `docs/research/slider-interactions.md`: edges 11–18 and section 7's unit mismatch are rewired.
  - **Done:** the version-5 conversion of the long-range strength (7.6, N7) agrees with `long-range-mesh`'s requirement "A long-range world serializes as its numbers". That requirement is scoped to its own three keys: introducing them adds no schema version, absent keys decode at defaults through the absent-key path, and a later version that converts one of their scales does so in its own branch (`openspec/changes/long-range-mesh/specs/long-range-coupling/spec.md`).

  Verify `tests/test_help_content.nim` passes.

## 8. Pattern Scale and gate G3

- [x] 8.1 **Red.**
  - **Diffusion rates.** Extend "The Field Draws A Small Pattern On Square Cells" in `tests/test_field_core.nim` over a stub `rdDiffusionRates(scale)` in `src/core/field_core.nim` that returns the base rates. At each band step, the rate ratio is exactly 0.5 and the diameter is `patternDiameterCells(RD_DIFFUSION_A · s)`. It fails on values at every step below 1.
  - **Harness geometry.** The chemotaxis harness (its units comment and `CHEMOTAXIS_REFERENCE_WORLD_WIDTH`/`CHEMOTAXIS_WORLD_PX` in `tests/test_field_core.nim`) must derive its world units per cell from `WORLD_W` and `FIELD_W`, 1.875, and take the pattern scale (N9.10). It failed at the 0.94 per cell the 1920 reference width gave. The harness now derives `CHEMOTAXIS_WORLD_PX` through `worldUnitsPerCell`, and no 3.75-per-cell comment remains.
  > 2026-10-03: corrected; replaced the path:line cite into `tests/test_field_core.nim` with the harness's constant names, and the present-tense claim that the harness reads 0.94 per cell under a 3.75-per-cell comment.
- [x] 8.2 **Gate G3, the band; it gates 8.3 and 8.4.** Parameterize over the steps 1, 0.5, 0.25 and candidate floors below 0.25, down to the first step that fails:
  - the `tests/test_field_core.nim` suites "The Regime Deposit Floor Preserves The Regime", "Ignition From Coherent Deposits", "A Cell's Per-Frame Deposit Is Bounded" and "Chemotactic Collapse Bound"
  - the splat-radius check

  Record, per step:
  - each regime's distance to its own attractor
  - Worms/Coral dark at the default deposit and ignition at their floor
  - that the splat ignites at the default deposit, and at scale 1 that a single cell never does
  - that a block of cells taking `RD_DEPOSIT_CELL_MAX` every frame for 400 frames stays finite; the cap is picked by ear (8.5), and the run checks it
  - the scent's strength-1 stepped impulse
  - the collapse bracket

  If a bracket's lower deposit edge falls to or below the deposit full effect, the suite fails naming the step. The remedy is a raised floor, scent gain or deposit ceiling, never a skipped step. Report the readings. The suites check the floor and the band's constants; they set none of them (8.5), and no tolerance in them is a run's spread (Conventions, Tolerances).
  > 2026-10-03: corrected; replaced "the cell cap at most half the largest measured stable cap" and the scratchpad record destination with the cap's finite-block check and reported readings.
- [x] 8.3 Record the band's constants in `src/world/config_ranges.nim`:
  - `RD_PATTERN_SCALE_MIN`, with `RD_PATTERN_SCALE_DEFAULT = RD_PATTERN_SCALE_MIN` tied by assertion (its source is restated in 8.5)
  - ceiling 1
  - the static assertions: `RD_DIFFUSION_A · ceiling · RD_DELTA_T ≤ 1`, `patternDiameterCells(RD_DIFFUSION_A · floor) ≥ RD_MIN_RESOLVED_DIAMETER_CELLS`, and default in range
  - `RD_REGIME_SCALE_ROWS` for each step where a regime drifts, with `regimeRow(id, scale)`; the regime assertions in `src/world/config_ranges.nim` extend over it (its source is restated in 8.5)
  - the per-step scent correction, `RD_SCENT_STEPPED_IMPULSE`, beside the band constants for 8.4 (its source is restated in 8.5)
  - the splat radius and cell cap as one constant where one value passes, and per-frame values otherwise
  - the per-step collapse bracket beside `TROPISM_MAX` (species-chemistry)

  Implement `rdDiffusionRates`. Verify 8.1 passes.
  > 2026-10-03: corrected; replaced "`RD_PATTERN_SCALE_MIN` at G3's floor", rows "where G3 finds a regime drifting" and the "stepped scent impulse", which made G3's runs the source of the band's constants.
- [x] 8.4 **Red, then green.**
  - **Red.** `tests/test_preset.nim`: a preset with no `rdPatternScale` decodes at 1. Probe coverage in `tests/test_response_probe.nim` and help coverage in `tests/test_help_content.nim` fail for the new id.
  - **Green.**
    - The `rdPatternScale` descriptor in `src/control/param_descriptor.nim`: group `rd`, linear, step 0.01, precision 2, no dormancy.
    - A closed-form probe over `patternDiameterWorld` in `src/control/response_probe.nim`.
    - The state field in `src/world/simulation_state.nim`, and the preset field in `src/world/preset.nim`, which decodes absent as 1.
    - The `FIELD_DIFFUSION_A`/`FIELD_DIFFUSION_B` writes in `src/runtime/webgpu_compute.nim` write `rdDiffusionRates` and the scent gain `rdFieldForce · rdScentGainFactor(s)` each frame. The factor corrects √s by `RD_SCENT_STEPPED_IMPULSE`, a table picked by ear that the band sweep checks. Until group 7 defines `F_scent`, the gain reads today's strength (design N5).
    - `applyRegimeImpl` and the regime catalog (`regimeArray`) in `src/api/web_api.nim` read `regimeRow` at the live scale, and the served rows reach `web-ui/src/garden-api.ts`'s catalog type.
    - `rdClimateTour` in `src/world/climate_core.nim` takes the scale.
    - The help line in `docs/help/40-rd.md`, and a Pattern Scale node in `docs/research/slider-interactions.md`.

  Verify red then green, and that "Every Writer Answers In The Pair Unit" sweeps the scent arm over the band steps.
  > 2026-10-03: corrected; replaced "√s alone misses G3's stepped impulse from 0.5 down", which made G3's run the correction's source; replaced the path:line cites into `src/runtime/webgpu_compute.nim`, `src/api/web_api.nim` and `src/world/climate_core.nim` with symbol names.
- [x] 8.5 **The band's picked values say so.** The comments on `RD_REGIME_SCALE_ROWS` and `RD_SCENT_STEPPED_IMPULSE` in `src/world/config_ranges.nim` state that each is picked by ear and checked by the band suites, not set by them; the torus reading may stay as explanation of the scent values. In `src/world/config_ranges.nim`, the comment on `RD_PATTERN_SCALE_MIN` (0.25) states that it is picked by ear, above the arithmetic floor the static assertion `patternDiameterCells(RD_DIFFUSION_A · RD_PATTERN_SCALE_MIN) >= RD_MIN_RESOLVED_DIAMETER_CELLS` holds, and that the band suites check it. The Coral reading at 0.22 and 0.2 leaves the comment, and the block header "Every scale-dependent field constant was measured at scale 1.0, 0.5 and 0.25" becomes that each is checked at those steps. In `src/core/field_core.nim`, the comment on `RD_DEPOSIT_CELL_MAX` states that the cap is picked by ear and that the 400-frame block run checks it stays finite; the run's readings may stay as explanation, and no "half the largest stable cap" rule sets it. The comment on `RD_MIN_RESOLVED_DIAMETER_CELLS` (4.0) states that it is picked by ear, and that the diameter sweep beside `patternDiameterCells` checks it sits above the scale-0.16 cliff. Verify by reading the comments against `field-scale`, "Pattern Scale sets how big the pattern draws, through the chemistry" and "Every field constant is checked across the pattern-scale band".

## 9. Gate G4 reads in the final in-app pass (12.1)

## 10. The fluid's look choices

- [x] 10.1 **Red.** Extend `src/core/balance_core.nim`'s binned oracle world with a mirror of `sph_core`'s pair loop (the pair loop of `web/shaders/src/forces-sph.wgsl`). Add suite "The Fluid Mirror Steps As The Oracle Does" to `tests/test_balance_core.nim`, holding one mirrored step equal to `src/core/sph_core.nim`'s oracle within its tolerance. Add suite "Each Effect Is Read Alone", holding that each one-term arm's two sides differ in exactly one term (design N8 removes the arms). Verify both fail against a stub mirror that drops the blend. The mirror stays: "The Fluid Stays Settled At Every Frame Factor" steps it. 10.5 removes "Each Effect Is Read Alone" with the arms.
  > 2026-10-03: corrected; replaced the "(sph-scale)" cite, which no sph-scale requirement holds, and stated that 10.5 removes the arms' suite while the mirror stays; replaced the path:line cite into `forces-sph.wgsl` with the loop it named.
- 10.2 **Withdrawn** (design N8), no longer a task: the fluid defaults are look choices picked by ear, so no run sets them; 10.5 removes the `calibrate-fluid` recipe and the three one-term arms.
- [ ] 10.3 Set the fluid defaults by ear in play, each stating beside itself that it is a look choice:
  - `SPH_XSPH_EPSILON` in `src/core/sph_core.nim`
  - the `sphStiffness` default, beside `SPH_FORCE_SCALE`
  - the `sphRadiusFraction` default, which stays 1.0
  - the note beside `SPH_RADIUS_FRACTION_MIN` in `src/world/config_ranges.nim`

  The Viscosity line in `docs/help/30-fluid.md` says whether smoothing acts at Viscosity 0. Verify `just happen` green, and "Preset Clamp Behavior Contract" and "A Legacy Preset Loads As The World It Described" green.
- [x] 10.4 **The fluid's picked constants say so.** In `src/core/sph_core.nim`, the comment on `SPH_STABILITY_COEFFICIENT` (0.0025) states that the value is picked by ear and that the native stability harness ("The Fluid Has A Measured Stability Boundary", "The Derived Stiffness Ceiling Holds Under The Measurement") checks it and does not set it; the law's linear form stays argued from the integrator beside it. The comment on `SPH_FORCE_SCALE` (3.0) states that it is a look choice picked by ear. Verify by reading both comments against `sph-scale`, "The stiffness ceiling derives from the fluid's configuration" and "The fluid's shipped character is a set of look choices".
- [ ] 10.5 **Remove the fluid calibration arms** (design N8). Delete the `calibrate-fluid` recipe and its comment from `justfile`; the `when defined(calibrateFluid)` block in `tests/test_balance_core.nim`, with suites "The Blend Arm", "The Pressure Arm" and "The Radius Fraction Arm" and the comment above the block; suite "Each Effect Is Read Alone"; and every helper only those read (`fluidArms` and its arm types among them). The fluid mirror and "The Fluid Mirror Steps As The Oracle Does" stay. Verify `grep -rn 'calibrate-fluid\|calibrateFluid\|fluidArms\|Each Effect Is Read Alone' justfile tests docs` is empty, `nim c {{native_flags}} -d:calibrateBalance tests/test_balance_core.nim` compiles, and `just happen` is green.

## 11. Remaining folded defects and the interaction docs

- [x] 11.1 **Red.** In `tests/test_dormancy.nim`, walk a new `paletteFixed` predicate's `paletteFields` against `PaletteEditorState`: true under `psOpenColor` and the default scheme (the `psOpenColor` enum doc and `generatePalette`'s fixed-swatch branch in `src/world/palette.nim`, `initPaletteEditorState` in `src/world/palette_state.nim`), false otherwise. Verify it fails while the predicate is unregistered. Then implement:
  - `DormancyPredicate.paletteFields` and `paletteFixed` in `src/control/dormancy.nim`
  - `dormantParams` reading `paletteEditorState` in `src/api/web_api.nim`
  - `dormantWhen` on `paletteSaturation` and `paletteLightness` in `src/control/param_descriptor.nim`
  - the inertness stated in `docs/help/53-palette.md`

  Verify green (N9.5).
  > 2026-10-03: corrected; replaced the path:line cites into `src/world/palette.nim`, `src/world/palette_state.nim` and `src/api/web_api.nim` with symbol names.
- [x] 11.2 Help-text defects:
  - The `particleCount` entry of `docs/help/10-simulation.md`: "rebuilds" becomes "resizes", as the code does (`triggerParticleResize` in `src/api/web_api.nim`, N9.1).
  - The `velocityGlowScale` entry of `docs/help/51-glow.md`: the Velocity Sweep line gains halo growth (`velocityBoost` and `glowRadius` in `web/shaders/src/glow.wgsl`, N9.6).

  Verify `tests/test_help_content.nim` passes.
  > 2026-10-03: corrected; replaced the path:line cites into the two help files, `src/api/web_api.nim` and `glow.wgsl` with entry and symbol names.
- [ ] 11.3 Update `docs/research/slider-interactions.md` to the finished graph:
  - Replace the "Planned rewiring" section with the edges as built.
  - Check that the edge table, per-slider adjacency, diagram, cost layer (every coupling slot and `coupled=`) and calibration inventory (each `F_c`, `x_on`, `θ` (`PRESSURE_STEP_BOUND`, in place of `ff_stable`) and the band floor) match the code.
  - Check that every `Interacts with:` line in `docs/help/*.md` names no removed control (Substeps, Field Opacity, Field Colormap) and no rewired edge in its old form.

  Verify `tests/test_help_content.nim` passes, and that `grep -n 'Substeps\|Field Opacity\|Colormap' docs/help/*.md` is empty.
- [ ] 11.4 Update `docs/enforcement.md` to the specs:
  - **Guarantees rows.**
    - the six coupling ceilings at exactly 1
    - gains derived from `F_c` (build-asserted)
    - the two velocity words (build-asserted)
    - the `x_on` and `F_c` records in `src/world/preset.nim` (build-asserted)
    - the profiler-slot pairing through `src/gpu/profiler_slots.nim` (derived)
    - "No Render Shader Reads The Field" (test-held, reading names only)
  - **Rewritten rows.** The tunnelling guarantee row of `docs/enforcement.md` now names the stated floor and `substepPlan`. Its coupling-floor row (every coupling strength reaches zero) also holds the ceilings.
  - **Recipe tier.** The tier of `just calibrate-balance`: suites run at change time on the three gate seeds at 128 000 particles and not by `just check`, with the rerun conditions (the fade law, the onset, `k`, the crowd density's dependence on particle count). That the recipe reruns is itself unenforced. The scent and body coupled costs are unmeasured.
  - **Reference oracles.** Add `balance_core`, the fade oracle (`crowdOnsetFade`), the step-limit oracle (`stepLimit`, `decodeStiffness`, C4b) and the two-word integrate decode in `physics_core`, and the `field_core` row without the frame-scaled force. Add the stiffness words (build-asserted, C8) and G1 (recipe tier, the stability gate's arms A and D, C15).
  - **Unenforced, with their raisers.** Each shader carries its oracle's convention; the `U(R)` factor in `lr-force.wgsl`; the range-constant lint; the size-conversion grep gate; GPU bit identity under relaxed math (C4); the hold with long range, scent and the mouse at 1 (C6). The recipe tier's rerun conditions (`crowd-onset`) add `θ` and the step limit itself.

  Update `docs/one-world.md` to the couplings model: the contract, the onset fade, the integrator's substeps and the field as force only. Update `tests/README.md`'s rows and oracle lists for `test_balance_core`. Verify by reading each spec's "Enforced by" against the entries.
- [x] 11.5 Rewrite the fresh-state test in `audio-interface` task 2.6, "a fresh state learns a louder room as zero". As written, it holds one state across both rooms, so it cannot catch a room level that survives reinitialisation. The rewrite learns a quiet room, re-initialises the state, then feeds a louder room and asserts it reads exactly zero with silent reported. Verify `openspec validate audio-interface --strict` passes.
  > 2026-10-03: corrected; replaced the path:line cite `openspec/changes/audio-interface/tasks.md:196-198` with the task and test name.
- [x] 11.6 Correct the `audio-input` spec, requirement "One pure Nim module computes every feature value", scenario "Time constants hold at any frame rate". "the same wall-clock time at any frame rate" holds only down to 20 fps, because the audio poll receives the delta capped at 0.05 s (`cappedDt` in `src/app.nim`, passed to `audio_input.pollAudioFrame`). The spec states that bound. Verify `openspec validate audio-interface --strict` passes.
  > 2026-10-03: corrected; replaced the path:line cites into the `audio-input` spec and `src/app.nim` with the requirement, scenario and symbol names.
- [x] 11.7 Rerun the frozen-room probe's gain-step arm on the chosen candidate: the held level at the chosen 1 s ceiling decay ("held 1 s, 1 s"), the frozen learned-room edge `audio-interface` design §5 describes. Replace the figures in that section's bullet "Input gain moved after learning" (a 20 dB up-step, and a 10 dB drop moving p50 from 0.57 to 0.49) with the rerun's, stating the run's conditions inline. Verify `openspec validate audio-interface --strict` passes.
  > 2026-10-03: corrected; replaced the scratchpad probe path, the cite of the rerun's scratchpad output file and the `design.md:188` line cites.
- [x] 11.9 **The shipped particle count is 32 000.** Set `particleCount` to 32 000 in the `particleCount` defaults of `src/world/simulation_state.nim` and `src/world/preset.nim`. Update every test and help line that reads 16 000 as the shipped default (`grep -rn '16000\|16 000' tests docs/help src/ui src/world/preset.nim`), leaving the measurement records that name 16 000 as their condition. Verify `tests/test_preset.nim`, `tests/test_config.nim` and `tests/test_help_content.nim` pass. 7.4 and 12.1 run at this default.
  > 2026-10-03: corrected; replaced the path:line cites into `src/world/simulation_state.nim` and `src/world/preset.nim` with the `particleCount` defaults.
- [ ] 11.10 **Dormancy reads the effective value.** `gardenapi-boundary`, "Dormancy evaluates where its state already lives", scenario "A modulated parameter wakes its dependants", is implemented by `audio-interface` task 4.7; this change adds no code for it. Verify that task is checked and its test passes before 12.2.

## 12. The final in-app pass and the check

- [ ] 12.1 **In-app, once.** Run the in-app procedure and report each part:
  - **Hold.** At 128 000 particles and 12 species: Long Range at its maximum for 10 s; bodies at Hold 10 for 10 s, then removed; friction 0 over a settled self-attracting world; and Time Scale 5 with frames held past the 0.05 s cap, reading whether the crowd stays calm and how it answers the mouse at that time scale (a dense crowd's species force acts more weakly per reference frame, C4b). Read whether far colonies keep their motion while the bodies hold, the held `physics=` (recorded, not gated: held crowds may exceed the allotment, C6), whether the population spreads back within 15 s (recorded, not gated: the native suite "Compression Is Not Remembered" decides relaxation, C13), and whether dense crowds shimmer or collapse at friction 0. `parametric-bodies` 9.2 and 9.3 take their measurements after this part.
  - **Field.** Field ignited, scent 0, bloom on then off: the space between particles is background and every particle draws its species colour; at scent 1 the pattern shows only as motion; bloom off dims the grade controls in the same tick, with no stats push between (gardenapi-boundary). A coloured layer under the particles, particles lit off their species colour, or trails bending where no particle moves fails the part.
  - **Strengths.** At the shipped count, each of the six couplings alone at 1: record what each reads as against the effect named beside its `F_c`. Each `F_c` is arithmetic (design N2), and this reading does not set or replace it. Long Range 1 at Force Strength 0 over 128 000: record the busiest clump's crowd density; nothing bounds it (C6).
  - **Long-range cost, gate G4.** At 128 000, Long Range 1 in the four Long Range × Force Strength corners, one run each: `coupled=` against 4.9's allotment, into `docs/records/perf-report.md` with each row cited from its declaration in `src/gpu/sim_registry.nim`. A corner past the allotment is returned to the caller with the numbers.
  - **Pattern Scale.** Field ignited, scent 1, Pattern Scale dragged from 1 to the floor: the spacing of the clusters scent gathers shrinks over the following seconds, and nothing diverges or blanks.
  - **Fluid.** Fluid 1 over a settled world at shipped species defaults: the species structure against fluid 0 reads as the look the chosen defaults intend (10.3).
- [ ] 12.2 `just happen` and `just check` green.

Note, outside the checkboxes, for the spec lifecycle that runs outside this change: a delta cannot change a
Purpose, so after archive the Purpose paragraphs of `openspec/specs/bounded-crowding/spec.md` (it still
owns "the density ceiling that factor implies") and `openspec/specs/field-scale/spec.md` (it still owns
"the single shrink knob" and how the field "reaches the eye") need hand edits to match the merged
requirements.
