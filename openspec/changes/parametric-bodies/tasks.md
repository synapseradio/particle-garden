These tasks build the fifth coupling (the world held four when they were written; `longRange` joined after it as the sixth) by the steps of "Adding a coupling" in `docs/one-world.md`, in an
order that keeps every group's end state playable rather than half-wired. Group 2 holds the
stability bound the proposal states and it precedes group 6, the only group that writes feedback. Group 8, the
world's own generator, touches `src/app.nim`, one section of `src/core/body_core.nim` and one range, and
nothing in groups 1 through 7 depends on it — cut it to a follow-up change by deleting the group.

Group 10, enclosure's finite reach, was added after the first in-app run of 9.2 collapsed the whole
population into one mass (13-09-26: Wild Bodies 1/s at Hold 10 gathered all 128 000 particles
within six seconds at 7 FPS; the run record is not kept in the repository). Its number is new
so no existing identifier renumbers, and it sits in the file ahead of group 9. The order of work is
1–8, then 10, then 9. Tasks 9.2 and 9.3 wait on it.

Every decision the design opened is settled (design, Settled decisions). Three of them shape what
appears below and what does not: bodies are not drawn, so no render work appears; a body's lifetime is
fixed at ignition, so no release-on-gesture write path appears; and the panel carries seven
descriptors, with anisotropy, envelope skew and sustain travelling on the ignition call under
Nim-owned bounds instead of drawing sliders.

Every group ends green on both suites. Where a task says "red first", run it and watch it fail for
the stated reason before writing the code — the observed failure is the proof the test can see the
defect (`docs/engineering-principles.md`, article 9, "Lead with the failing test"). Run the narrow target while working
(`nim c -r tests/test_body_core.nim`) and the full suite at each group's end.

Four things hold for every test below. Name it `<subject> <verb> <behavior> [when <condition>]`, the
form the existing suites already use. Let it fail for one reason and say which — a sweep reports the
axis and the value that broke it, not merely that something did. Take the expected result from
somewhere other than the code under test: this suite is the oracle the two shaders are written
against, so an assertion that calls the function under test to compute its own expectation proves
nothing. The independent oracles available here are the isotropic circle (`length(p - c) - r` in
closed form), Newton's third law (action and reaction summing to zero), the lifetime argument itself,
and symmetry (a symmetric arrangement yielding zero). Use `unittest`'s own `check` and `require`
throughout.

## 1. The pure body core

Everything in this group is native Nim. No shader, no buffer, no panel.

- [x] 1.1 **Red first.** Write `tests/test_body_core.nim` against a module that does not exist yet,
      asserting properties rather than pinned scalars: the signed distance is negative strictly
      inside and positive strictly outside for isotropic and anisotropic bodies; it is zero on the
      surface within tolerance; rotating body and sample point together leaves it unchanged; the
      isotropic case equals `length(p - c) - r` exactly; displacement is toroidal minimum image, so a
      body one unit from a world edge acts on a particle one unit past it exactly as on a particle
      two units away inside. Register the module in `tests/test_all.nim` and in `tests/README.md`.
      Verify: `nim c -r tests/test_body_core.nim` fails to compile on the missing import
- [x] 1.2 Write `src/core/body_core.nim` with the SDF of design D3 and the toroidal helper, pure, no FFI,
      no import from GPU-facing code. Verify: the 1.1 assertions pass
- [x] 1.3 **Red first.** Extend `tests/test_body_core.nim` with the envelope: continuity at each of
      the four phase boundaries, zero before attack and zero after release, monotone within attack
      and within decay, realized lifetime equal to the `bodyLifetime` argument at every admissible
      envelope skew, and the sustain level reached at the end of decay. Verify: the new tests fail
- [x] 1.4 Add the envelope to `src/core/body_core.nim` per design D10: one lifetime, the four
      `ENVELOPE_PROPORTIONS` constants with the static assertion that they sum to one, and the skew
      that redistributes them without changing the total. Verify: 1.3 passes, and changing one
      proportion without changing another turns the compile red
- [x] 1.5 **Red first.** Extend the suite with the force laws: proximity is exactly zero at and
      beyond the band edge and its derivative is zero there; proximity points toward the surface from
      both sides; enclosure at zero strength is zero at every distance; negating enclosure negates the
      force and changes nothing else; both scale linearly in the envelope. Verify: the new tests fail
- [x] 1.6 Add the force laws to `src/core/body_core.nim` per design D4. Verify: 1.5 passes
- [x] 1.7 **Red first.** Extend the suite with the slot allocator and the rigid step: a slot is reused
      only after its full lifetime elapses; a full table refuses ignition and says so; free count is
      the ceiling minus live count at every clock value; the summed particle impulse plus the
      accumulated body impulse is zero to fixed-point resolution; a symmetrically surrounded body
      receives zero net force and zero net torque; exponential damping settles a body in the same
      wall-clock time at one substep and at eight. Verify: the new tests fail
- [x] 1.8 Add the allocator and the semi-implicit step to `src/core/body_core.nim` per design D5, D9 and
      D11, with `MAX_BODIES` added to `src/core/memory_layout.nim` beside `MAX_PARTICLES` and
      `MAX_SPECIES`. Verify: 1.7 passes
- [x] 1.9 `just happen` builds and `just check` is green

## 2. Stability bound: a crowd cannot drive a body unstable

The proposal's stability bound. Its test runs entirely in the native suite over the group 1 mirror,
needs no GPU and no person, and it precedes group 6 alone — groups 3, 4, 5 and 7 wait on nothing here.

- [x] 2.1 Write the sweep in `tests/test_body_core.nim` as suite "A Crowd Cannot Drive A Body
      Unstable": crowd size up to `MAX_PARTICLES`, `bodiesStrength` across its range, proximity and
      enclosure across theirs, band width, body area across its range, and substep count from one to
      `SUBSTEPS_MAX`, at the largest frame factor. Hold every run's speed and angular speed under
      `reachableCeiling`, the closed-form geometric sum `cap · frames · d / (1 − d)` with
      `d = damping^frames`, written out rather than taken from the step under test. A failure names
      the run's coordinate and the ceiling it passed. Verify: the sweep holds every run under the bound
      > 2026-10-03: corrected; replaced a sweep that measured whether speed settles and reported a stability boundary.
- [x] 2.2 Write the mass, damping and per-substep change-cap constants into `src/core/body_core.nim`:
      `BODY_DENSITY`, `BODY_LINEAR_DAMPING`, `BODY_ANGULAR_DAMPING`, `BODY_MAX_SPEED_CHANGE` and
      `BODY_MAX_SPIN_CHANGE`. Their values are picked by ear; the stability bound is the geometric sum
      over the caps and the damping, finite for every damping below one, and no measurement sets any
      of them. **Do not lower a player-facing ceiling to fit an implementation limit**
      (`docs/engineering-principles.md`, article 8). Verify: the 2.1 sweep holds the bound at the
      shipped range
      > 2026-10-03: corrected; replaced constants chosen from the 2.1 sweep with measured conditions beside each.
- [x] 2.3 State the band-width floor, `BODY_BAND_MIN = 25.0`, as a literal in `src/world/config_ranges.nim`
      with the reason it is strictly positive beside it; nothing derives it. Containment comes from
      `substepPlan` in `src/gpu/sim_registry.nim`: a live body's band sets the travel bound, the plan raises
      the substep count to fit it, and past `SUBSTEPS_MAX` the effective Max Velocity drops to
      `T · SUBSTEPS_MAX / ff`. Add suite "An Enclosing Body Cannot Be Tunnelled". Verify: it holds
      `crossingDepth(BODY_BAND_MIN, 50.0, 1.0) < 1.0` and, where the substep count clamps,
      `crossingDepth(BODY_BAND_MIN * 0.5, 50.0, 1.0) < 1.0`
      > 2026-10-03: corrected; replaced a band floor derived from the speed cap and timestep that failed at half its value.
- [x] 2.4 Add the static assertions of design D7 to `src/core/body_core.nim`: the particle budget times the
      largest admissible per-particle force times `BODY_FIXED_POINT_SCALE` fits `int32`, and the same
      for torque with the world's half-diagonal as the lever arm. Verify: `just happen` is green, and
      temporarily raising a bodies range past the bound turns the compile red
- [x] 2.5 Record the sweep's run in `docs/records/perf-report.md` ("The bodies feedback loop: a crowd cannot
      drive a body unstable") as a reading, with the ranges swept and the command that re-runs it.
      The reading sets no constant. Verify: the entry names the machine, the ranges swept, and the
      bound the sweep holds
      > 2026-10-03: corrected; replaced a sweep record naming four premises that re-run it as the constants' source.
- [x] 2.6 `just happen` builds and `just check` is green

## 3. The numbers and the panel surface

- [x] 3.1 **Red first.** Add `bodiesStrength` to the coupling-floor loop
      (`for strengthFloor in` at the bottom of `src/world/config_ranges.nim`) before the constant exists. Verify: `just happen` fails at the
      Nim compile on the unknown identifier
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 3.2 Add the bodies bounds to `src/world/config_ranges.nim` following that file's `<NAME>_MIN` /
      `<NAME>_MAX` convention. Seven back a descriptor: strength with a
      floor of zero, radius, band, proximity, enclosure, lifetime, and ignition rate with a floor of
      zero. Three back no descriptor and bound an ignition parameter instead: anisotropy, envelope
      skew, and sustain. Note beside the second group that they are clamped at the ignition entry
      rather than by a slider. Verify: `just happen` is green and the floor loop passes
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 3.3 Add the fields and their defaults to `src/world/simulation_state.nim` beside
      `forceStrength`, `fluidStrength`, `rdDeposit` and `rdFieldForce`. Verify: `just happen` is green
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 3.4 **Red first.** Add exactly seven `bodies` descriptors to
      `src/control/param_descriptor.nim` as `floatParam` entries in one `bodies` group —
      `bodiesStrength` first, then `bodyRadius`, `bodyBand`, `bodyProximity`, `bodyEnclosure`,
      `bodyLifetime`, `bodyIgnitionRate` — modelled on the `fluid` group, without
      touching `web-ui/src/components/Panel.tsx`. Add no descriptor for anisotropy, envelope skew or
      sustain. Verify: `tests/test_panel_reachability.nim` fails for every new descriptor
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 3.5 Add the `groupIds("bodies")` loop to `web-ui/src/components/Panel.tsx`. Verify:
      `tests/test_panel_reachability.nim` passes
- [x] 3.6 **Red first.** Write `docs/help/35-bodies.md` with the frontmatter and flat bullet shape of
      `docs/help/30-fluid.md`, one bullet per descriptor, deliberately omitting one. Verify:
      `tests/test_help_content.nim` fails naming the missing id. Then add the line, and a closing
      paragraph naming **anisotropy**, **envelope skew** and **sustain** in bold as the three a body
      is born with, the convention a help file uses for an id no descriptor resolves. Verify: the
      suite passes and does not treat the bold names as missing descriptors
- [x] 3.7 Carry the seven descriptor-backed settings through `src/world/preset.nim`: the
      `PresetSettings` record, `defaultSettings`, `validateSettings` and `toJson`. Serialize none of the three ignition parameters — they have no stored value — and
      add no `LEGACY_MODE_COUPLINGS` row. Extend `tests/test_preset.nim` with the round trip and with
      the assertion that neither a body nor an ignition parameter appears in the serialized form.
      Verify: `tests/test_preset.nim` passes
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 3.8 Read the strength in `couplingsOf` (`src/control/sim_config.nim`) and add `bodies`
      to `WorldCouplings` (`src/gpu/sim_registry.nim`). Verify: `just happen` is green
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 3.9 `just happen` builds and `just check` is green

## 4. Layouts, buffers, and the generated WGSL structs

- [x] 4.1 **Red first.** Add `BodyLayout` and `BodyParamsLayout` to `src/gpu/gpu_types.nim` with one
      offset deliberately wrong, and add both to the static offset sweep at the bottom of that file. Verify:
      `just happen` fails at the Nim compile naming the field. Then correct the offset. Verify: green
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 4.2 Add the static assertion that `MAX_BODIES` does not exceed the `bodyIntegrate` workgroup
      size, with the `bodyIntegrate` entry added to `WorkgroupConfig` and `PRODUCTION_WORKGROUPS`
      (`src/gpu/shader_config.nim`). Verify: `just happen` is green, and temporarily
      raising `MAX_BODIES` above that width turns the compile red
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 4.3 Generate the WGSL struct modules from both layout tables through
      `generateStructModule` (`tools/wgsl_bundle.nim`), the way `SpeciesChemistryLayout` is
      generated. Verify: `just shaders` emits the modules and `just happen` is green with no
      hand-written struct in `web/shaders/modules/`
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 4.4 **Red first.** Add `sbBodies`, `sbBodyEnvelope` and `sbBodyAccum` to `SimBuffer`
      (`src/gpu/sim_registry.nim`) without touching `byteLengthFor`. Verify: `just happen` fails
      on the non-exhaustive `case` in `byteLengthFor` (`src/runtime/webgpu_compute.nim`). Then add the three arms and
      the buffer creation. Verify: green
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 4.5 `just happen` builds and `just check` is green

## 5. The particle-side pass, end to end

At the end of this group a body ignited from the console pulls particles. Bodies do not yet move.

- [x] 5.1 **Red first.** Extend `tests/coupling_space.nim` with a `bodies` level over
      `COUPLING_OFF` / `COUPLING_ON` and update the world-count assertion in
      `tests/test_shader_manifest.nim`, at the time from 16 to 32; with `longRange` the space now holds
      six levels and 64 worlds. Verify: the suites fail on the unregistered `bodyForce` key
      > 2026-10-03: corrected; replaced a fifth level and a world count of 32 stated as current.
- [x] 5.2 Write `web/shaders/src/body-force.wgsl` as one thread per particle, in the shape of
      `web/shaders/src/field-force.wgsl`: read `particles[]` in original index space, loop over
      `MAX_BODIES` with an early-out on zero envelope, evaluate the SDF of design D3, apply the two
      forces of design D4 scaled by envelope and `bodiesStrength`, and `atomicAdd` into
      `velocityDeltaFixed`. Accumulate, never store. Verify: `just shaders` bundles it and
      `tests/test_wgsl_lint.nim` passes
- [x] 5.3 Register the shader in `src/shader_manifest.nim` (a `ShaderSpec`, appended in
      `allShaderSpecs`) and serve it from the `StaticFiles` table in `src/main.nim`. Verify: `tests/test_shader_manifest.nim` passes — every dispatched key registered
      exactly once
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 5.4 Add the bind group: the binding declaration in `src/gpu/wgsl_lint.nim`'s
      `ExpectedShaderBindings`, an `EXPECTED_BIND_GROUP_ENTRIES_BODY_FORCE` constant in
      `src/runtime/webgpu_compute.nim` that reads `ExpectedShaderBindings["body-force"].len`, its arm in
      `getExpectedEntryCount`, and creation in `createBindGroups` ending in
      `validateBindGroupEntryCount`. Verify:
      `tests/test_wgsl_lint.nim` passes and `getExpectedEntryCount` no longer returns -1 for the key
      > 2026-10-03: corrected; replaced an entry-count constant written as its own literal rather than read from `ExpectedShaderBindings`.
- [x] 5.5 **Red first.** Add the `acts(couplings.bodies)` guard and the `Bodies` node with the
      `bodyForce` dispatch to `buildFrame` (`src/gpu/sim_registry.nim`), plus `sbBodyAccum`'s
      clear among the per-substep clears, and add `bodies` to the strip list and to suite "A Strength
      At Zero Skips Its Own Pass And Nothing Else" in `tests/test_sim_registry.nim`. Verify: the registry suite passes and
      stripping the coupling-owned keys from every world in `ALL_COUPLINGS` (then 32, now 64) still
      leaves the intrinsic sequence
      > 2026-10-03: corrected; replaced "all 32 worlds" stated as the current space.
- [x] 5.6 Add `bodies` to `sameFrameShape` (defined in `src/gpu/sim_registry.nim`, called from
      `setCouplings` in `src/runtime/webgpu_compute.nim`). Verify: writing the
      strength from zero to non-zero rebuilds the frame description; the native suite covers the
      zero-crossing relation
      > 2026-10-03: corrected; replaced `sameFrameShape` located in `src/runtime/webgpu_compute.nim`.
- [x] 5.7 Wire the executor: create the three buffers, write `BodyParams` per frame beside the other
      uniform writes in `runPhysicsFrame` (`src/runtime/webgpu_compute.nim`), and upload the envelope
      array every frame regardless of strength (design D5). Verify: `just happen` is green
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 5.8 **Red first.** Extend `tests/test_body_core.nim`: an ignition carrying an anisotropy,
      envelope skew or sustain outside its `config_ranges` bound produces a body holding the nearest
      admissible value, and the clamp lives in the entry point so no caller repeats it. Verify: the
      tests fail. Then add `igniteBody` — the single Nim entry of design D11 in `src/core/body_core.nim`
      taking a world point and a `BodyShaping`, the method on `gardenAPI` (`src/api/web_api.nim`,
      installed by `buildGardenApi`), the declaration in `web-ui/src/garden-api.ts`, and the slot write into
      `sbBodies`. Verify: the tests pass and `just build-ui` typechecks. No TS file calls
      `igniteBody`, so `tsc` cannot go red on its removal; the declaration's agreement with the
      installed `gardenAPI` is recorded as unenforced in `docs/enforcement.md` with the test that
      would raise it
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 5.9 `just happen` builds and `just check` is green

## 6. Feedback: the body is pushed and moves

Follows group 2, whose sweep holds the stability bound.

- [x] 6.1 **Red first.** Extend `tests/test_sim_registry.nim` to assert the `Bodies` node carries two
      dispatches, `bodyForce` then `bodyIntegrate` at `dsOne`, and that `sbBodyAccum` is cleared by a
      frame node ahead of the pass that writes it and never cleared twice (suite "Delta Buffers Have One Reset Owner").
      Verify: the tests fail
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 6.2 Extend `web/shaders/src/body-force.wgsl` to accumulate the equal and opposite impulse and
      its torque, about the body's center over the toroidal minimum-image displacement, into
      `sbBodyAccum` with `atomicAdd` at the body scales of design D7. Verify: `just shaders` bundles
      and `tests/test_wgsl_lint.nim` passes
- [x] 6.3 Write `web/shaders/src/body-integrate.wgsl` as one thread per body, applying the
      semi-implicit step of design D9 with the group 2 constants, the per-substep impulse cap, and
      the torus wrap. It reads and does not reset the accumulator. Verify: `just shaders` bundles it
- [x] 6.4 Register and bind `bodyIntegrate` by the same four steps as 5.3 and 5.4, and add its
      dispatch to the `Bodies` node. Verify: 6.1 passes and `tests/test_shader_manifest.nim` still
      finds every dispatched key registered exactly once
- [x] 6.5 `just happen` builds and `just check` is green

## 7. The canvas gesture

- [x] 7.1 **Red first.** Add the modifier-held primary press to `src/control/binding_table.nim` and
      its pure handler beside the existing ones in `src/control/mouse_handler.nim`, with tests in
      `tests/test_input.nim`: the gesture resolves to an ignition at the converted world point, an
      unmodified press still reaches the live cursor, and the existing double-click and
      two-finger-tap blast bindings are untouched. Verify: the new tests fail, then pass
- [x] 7.2 Wire the listener in `src/runtime/canvas_input.nim` beside the double-click handler,
      converting to world space at capture through `pointerWorld`. Verify: `just happen` is green and
      the binding appears in the generated gesture reference the help panel serves
      (`openspec/specs/in-app-help/spec.md`, "The gesture and key reference is generated from the
      binding table")
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 7.3 `just happen` builds and `just check` is green

## 8. The world's own generator

Cuttable. Delete this group and groups 1 through 7 stand unchanged; the boundary and the gesture
remain the only ignition sources, `bodyIgnitionRate` leaves `src/world/config_ranges.nim`,
`src/control/param_descriptor.nim`, `src/world/preset.nim` and the help file with it, leaving six
descriptors, and `igniteBody`'s callers supply their own shaping.

- [x] 8.1 **Red first.** Extend `tests/test_body_core.nim` with the cadence and the draw: a rate of
      zero ignites nothing however long the clock runs; a non-zero rate ignites on schedule regardless
      of the `bodies` strength; a player's ignition restarts the phase rather than letting the next
      one fire immediately; and one seed replays the same sequence of positions and shapings twice,
      while two seeds differ. Verify: the tests fail
- [x] 8.2 Add the cadence and the seeded sequence to `src/core/body_core.nim` per design D11 — one pure
      `uint64` state advanced per ignition, mapped onto the world rectangle and onto the shaping
      bounds, reading only its own rate and never the coupling strength. Verify: 8.1 passes, and
      `tests/test_no_modes.nim` stays green
- [x] 8.3 Advance the phase from the frame loop in `src/app.nim` on capped wall-clock delta, beside
      the climate branch, honoring that file's import-order landmine
      (`docs/enforcement.md`, Landmines). Verify: `just happen` is green
      > 2026-10-03: corrected; replaced line-number cites with symbols.
- [x] 8.4 `just happen` builds and `just check` is green

## 10. Enclosure's finite reach and the bound on a body's pull

Runs before group 9 (see the note at the top). Design D4 (the reach, its profile and the options),
D13 (what the stability sweep did not cover under the old law) and D16 (the bound as an interface). Every red test below is run and
watched failing for its stated reason before 10.5 touches the law. The shader and the mirror change
in one diff (`docs/engineering-principles.md`, article 5).

- [x] 10.1 **Red first.** In `tests/test_body_core.nim`, suite "One Evaluation Yields Both Proximity
      And Enclosure", add "a positive hold moves no particle beyond twice its band". The force from a
      body with proximity and enclosure both at `BODY_FORCE_CEILING` is exactly zero, in both axes, at
      offsets `2·BAND`, `2·BAND + 1`, `5·BAND`, and half the world away. Hold the mirror too: a
      negative hold moves nothing at inside depths of `2·BAND` or more, on a body whose radius exceeds
      that depth. Hold the torus: a body one band from a world edge gives zero to a particle whose
      minimum-image offset is past twice the band. Hold anisotropy: on a body at
      `BODY_ANISOTROPY_CEILING` with radius 100 and band 50, the force is zero along the long axis past
      `2·band·anisotropy` in true distance and non-zero just inside `2·band` in evaluated distance.
      Those parameters are local to this sub-test rather than the suite fixture. At the fixture's
      radius 400 the long semi-axis is 1600, past half the world height of 1080, so the minimum image
      wraps the body. A review probe at that radius read the force along the long axis as non-zero,
      then zero, then non-zero again as the wrapped image re-entered, so no reach is defined there. At radius 100 the semi-axis plus reach is 800, which stays
      inside the half-height.
      The oracle is the stated reach, not `bodyForceAt`. Verify: fails today at every outside offset,
      with the force at `-enclosure` (a diagnosis probe of the old law on 13-09-26 read 10.000 at
      1800 from the centre at Hold 10)
      > 2026-10-03: corrected; replaced citations of a critic's measurement and a scratchpad diagnosis report for the probe readings.
- [x] 10.2 **Red first.** Beside 10.1, add the profile's shape as relations:
      - "enclosure peaks at the band edge": the force there is `-enclosure` at strength and envelope
        one, and smaller at `0.9·BAND` and at `1.1·BAND`.
      - "enclosure meets the surface, the band edge and the reach end without a corner": at 1% of a
        band from each of the three points, on the side where the force is non-zero, the force is
        below `0.001·enclosure` away from its value at that point. This is the ratio the proximity
        edge test already uses.
      - "proximity and enclosure at the ceiling never sum past one ceiling": sweep offsets across
        `[-2·BAND, 2·BAND]` for all four sign pairs, and check `|force| ≤ BODY_FORCE_CEILING` to
        `EPSILON_LOOSE`.
      Verify all three fail today:
      - The peak test fails because the force at `1.1·BAND` equals the edge's.
      - The corner test fails at the surface and the band edge, where the linear ramp moves 1% of
        enclosure over 1% of a band. At the reach end it passes vacuously today, and 10.1 is its red.
      - The ceiling test fails near the surface, where `smoothstep(1 - u) + u` exceeds one for
        `u < 0.5` (at `u = 0.25`, a sum of about 1.09 ceilings).
- [x] 10.3 **Red first.** Add a suite "A Body Is Blind Past Its Reach" with the test "two holding
      bodies stay put when the crowd lies beyond both reaches". Two bodies sit at the enclosure and
      strength ceilings, default radius and band, far enough apart that their shells do not overlap.
      A weighted-sample clump sits on the line between them, beyond both shells. Close the loop with
      `bodyForceAt`, `addBodyReaction` and `bodyRigidStep` over `SWEEP_FRAMES` at the largest frame,
      in the shape of `runCrowdPush`. Assert:
      - both bodies' velocities are exactly zero every frame;
      - their separation is unchanged;
      - the clump's samples received zero impulse.
      Then a control in the same suite: with the clump moved inside one body's shell, that body moves
      toward it, so the rig can see motion (article 4). Verify: the first test fails today with both
      bodies accelerating toward the clump. The control passes today and after.

      In the same suite, add "overlapping bodies add and a body out of reach adds nothing".
      - Two holding bodies at the enclosure ceiling sit with overlapping shells, and a particle lies
        inside both.
      - A third body at the enclosure ceiling sits more than twice its band from that particle.
      - Assert that the third body's `bodyForceAt` is exactly zero in both axes.
      - Assert that the particle's total over the three slots, summed in slot order as
        `body-force.wgsl`'s loop sums, equals the two overlapping bodies' forces added. The oracle is
        each body's force taken alone.
      - Assert that each of the two in-shell forces is non-zero, so the sum is not vacuous.

      The addition itself is the shader's loop. The mirror has no multi-body entry, so the pair
      holds the summing by review like every shader expression (`docs/enforcement.md`, Reference
      oracles). The test holds the part the mirror owns: nothing out of reach enters the sum. Verify:
      the test fails today on the third body, which the world-wide hold gives `-enclosure`
- [x] 10.4 **Red first where it can be.** Correct the tests that assert the old law:
      - Replace "enclosure reaches beyond the band at the strength it ramped to" in
        `tests/test_body_core.nim` with "enclosure fades to zero over a second band past
        the band edge". The force at `1.5·BAND` has half the peak's magnitude, from
        `smoothstep(0.5) = 0.5`, and the force at `2·BAND` is zero.
      - In "An Enclosing Body Cannot Be Tunnelled", correct the suite note that says enclosure
        saturates and an escaped particle is always brought back.
      - Replace "at half the derived floor the same particle skips the ramp" with "containment holds
        below the band floor when the substep count clamps and Max Velocity drops to compensate",
        asserting `crossingDepth(BODY_BAND_MIN * 0.5, 50.0, 1.0) < 1.0`: at half the floor the count
        clamps at `SUBSTEPS_MAX`, the effective Max Velocity drops to `T · SUBSTEPS_MAX / ff`, and the
        crossing lands inside the band.
      - At the floor, "the fastest particle crossing an enclosing surface at the band floor lands on
        the ramp" travels 50 · ½ = 25, the band exactly, and passes only because `wallLandedX` starts
        the particle `1e-6` inside the surface: its margin is one epsilon.
      - In the stability sweep, widen `runCrowdPush`'s wedge from `±0.9` of a band to span
        `[-0.9, +1.9]` bands so the falloff is measured.
      Verify: the replaced test fails today for the stated reason. The widened
      sweep's ceiling test passes under the old law, which is bounded in speed. Its settling test
      failed under the old law on 18-09-26 at one coordinate (crowd 1000, strength 1.00, proximity
      -10, enclosure -10, band 25, radius 40, anisotropy 4, 1 substep: the fourfold run's spin rose
      from 0.0347 to 0.0782), and passes after 10.5 (`docs/records/perf-report.md`, the group 2 re-run)
      > 2026-10-03: corrected; replaced a half-floor test asserting the crossing lands at the reach's end against a derived floor.
- [x] 10.5 Change the law in one diff:
      - In `src/core/body_core.nim`'s `bodyForceAt`, `holding` becomes
        `-enclosure * actingSide * smoothstepUnit(1.0 - abs(spanned - 1.0))`, and its doc comment is
        corrected to the finite reach.
      - In `web/shaders/src/body-force.wgsl`, the same expression becomes
        `smoothstep(0.0, 1.0, 1.0 - abs(spanned - 1.0))`, with the comment corrected.
      - Correct the `bandWidth` field comment on `Body` to name both reaches.
      `BODY_MAX_FORCE_PER_PARTICLE` stays at two ceilings, `2.0 * BODY_FORCE_CEILING *
      BODY_STRENGTH_CEILING`, the value `core-force-interface` C8 sets (design D7, D16).
      No range in `src/world/config_ranges.nim` moves.
      Verify: 10.1–10.4 pass, the stability sweep passes at the shipped range with its premise 3
      re-run, `just shaders` bundles and `tests/test_wgsl_lint.nim` passes
      > 2026-10-03: corrected; replaced a part restating `BODY_MAX_FORCE_PER_PARTICLE` at one ceiling.
- [x] 10.6 In `src/control/response_probe.nim`:
      - `bodyEnclosureProbe` (`bodies.netHold`) integrates the outward-signed force over a window
        symmetric about the surface, `min(2·bandWidth, radius)` each side, at `RefBodySamples`.
      - `bodyBandProbe`'s path lengthens to `2·BODY_BAND_MAX`.
      Both docstrings say what the window reads (design D16). Verify: `tests/test_response_probe.nim`
      passes with both controls still legible, and the rewritten
      `docs/records/control-legibility-report.md` shows the two rows' verdicts
- [x] 10.7 In `docs/help/35-bodies.md`, rewrite the `bodyBand` line to state both reaches: the pull
      toward the surface carries this far, and the hold is strongest this far out and gone at twice
      it. The `bodyEnclosure` line stops saying "keeps particles in" and says the hold resists
      crossing. Positive pushes back what has got out and does nothing inside. Negative pushes back
      what has got in. A particle carried past twice the band is let go. Verify:
      `tests/test_help_content.nim` passes
- [x] 10.8 In `docs/enforcement.md`, add the guarantee "a body's pull on a particle is bounded in size
      and in region" as Test-held by the 10.1–10.2 relations and 10.3's overlap test, with the summing
      loop recorded as unenforced across the shader and mirror pair. The accumulator overflow row
      states the two-ceiling contribution, `BODY_MAX_FORCE_PER_PARTICLE = 2.0 * BODY_FORCE_CEILING *
      BODY_STRENGTH_CEILING`, proximity and enclosure, each at its ceiling, and the tunnelling row
      states `BODY_BAND_MIN` as a literal 25.0 with containment by `substepPlan`; both rows are in
      `docs/enforcement.md`. Annotate the group 2 entry in `docs/records/perf-report.md` with the
      re-run under the changed force law and the widened wedge, appended under the original rather
      than rewriting it (`docs/engineering-principles.md`, article 11). Verify: every new row names
      its tier
      > 2026-10-03: corrected; replaced an overflow row at the single-ceiling contribution and a citation of article 12.
- [x] 10.9 `just happen` builds and `just check` is green

## 9. In-app verification and the records

9.1 needs a person only for the browser connection; every observation after it is the agent's.

- [x] 9.1 Confirm the Claude in Chrome tools are present and connected. If they are not, ask for
      Chrome to be opened and Claude in Chrome connected, and start nothing until that is confirmed
      (CLAUDE.md, Build and test). Touches no file
      > 2026-10-03: corrected; replaced the Browser MCP tools as the in-app driver.
- [ ] 9.2 **Waits on group 10, and runs with `core-force-interface` 12.1's Hold part**, which holds bodies at Hold 10 for 10 s at 128 000 particles. No pressure term exists to bound held-crowd density: `core-force-interface` removed world pressure, and the falloff alone still lets a body gather its reach. The 13-09-26 16:16 run stopped at observation 3, when Hold 10
      collapsed the population through enclosure's world reach. Re-run the whole procedure after 10.9
      is green, and add one observation: at Hold 10 under Wild Bodies 1/s, particles farther than
      twice the band from every body are not drawn in. **Agent procedure.** `just happen`, run `./main --serve` as a persistent background shell, poll
      `http://127.0.0.1:8089` for 200, navigate the connected tab there, and settle a population.
      Then: call `gardenAPI.igniteBody` at a point inside the crowd and observe particles gathering
      along a surface that is itself never drawn; raise enclosure and observe a crowd held; drive the
      gesture from group 7 and observe the same; watch one body fade in and out over its envelope.
      The observation that settles each is a screenshot pair before and after. A GPU validation error
      in the console from either new bind group fails this task — that pair is unenforced across the
      two sides (`docs/enforcement.md`, Two-sided agreements). Kill the port 8089 listener
- [ ] 9.3 **Waits on group 10 and `core-force-interface` 12.1**, because its cost reading is taken
      during 9.2. Done: the Bodies node carries the slot `slot(ndBodies)` (`src/gpu/profiler_slots.nim`,
      read by `gpu_profiler.passBodies`; design D8), surfaced as `bodies=` in the `[gpu-profile]`
      console record and as `gpuBodiesMs` on the stats push (`src/app.nim`), and the no-live-body
      reading, 0.066–0.076 ms at 128 000 particles, is in `docs/records/perf-report.md` under "The bodies
      feedback loop: a crowd cannot drive a body unstable". Remaining: the live-body reading. Read
      the bodies pass's cost from `bodies=` during 9.2 at the full particle budget with live bodies
      and record it beside the no-live-body figure, against the 16.7 ms budget that file uses
      ("Per-frame figures and headroom"). Verify: the entry states the particle count, the live body
      count, and the measured per-frame cost
- [x] 9.4 Update `docs/one-world.md`: `bodies` in the strengths table ("The six strengths", which
      named four before this change and five after it; `longRange` made six), the body accumulator in
      "Delta buffers have one reset owner", and the generator beside the climate. Correct the
      sentence naming schema v2 — `CURRENT_SCHEMA_VERSION` is 4 (`src/world/preset.nim`). Verify: the
      document names six strengths and no stale schema version
      > 2026-10-03: corrected; replaced a strengths table named as four, now five.
- [x] 9.5 Update `docs/enforcement.md`: the coupling-floor row to count the bodies floor (four
      floors before this change, five after it; `longRange` made six), `body_core.nim` in the
      reference-oracle table naming both shaders, the new
      build-asserted guarantees (offsets, the workgroup ceiling, the accumulator's overflow bound),
      the test-held ones (the stability sweep, the tunnelling bound, help coverage), and one landmine:
      **the bodies skip at zero is exact only while bodies are invisible** — making a body observable
      by any route the strength does not scale makes the body-side integrate world-intrinsic. Verify:
      every new guarantee names its tier and every tier below test-held names what would raise it
      > 2026-10-03: corrected; replaced a coupling-floor row counted from four floors to five as current.
- [ ] 9.6 `just happen` builds and `just check` is green
