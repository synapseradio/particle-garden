## Why

Every system that moves particles was built as its own pass. Each strength is a gain in that pass's units and time convention, and the systems meet only when their outputs are summed into one velocity buffer. The consequences:
- No strength means the same thing in two systems.
- A value tuned in one system does not carry to another.
- The species force secretly owns the world's resistance to compression.

**Observed:**
- **Reported need, 2026-09-18.** Long range "runs expensive when particle force is also on". Reaction-diffusion "doesn't have enough interaction". There "are forces on particles that don't seem to relate to each other". The effect of fluid, reaction-diffusion and long range on particles needs to be "taken down to a fraction of what they are". SPH "seems like a 2D tape-over". Particle colour should not come from reaction-diffusion. RD dots and worms are too large.
- **Three time conventions across five velocity writers.**
  - The species force multiplies by `dt` in seconds (`forces.wgsl`, where the pair and mouse/blast deltas are scaled by `params.dt` before the atomic add).
  - SPH multiplies pressure by `dt` and viscosity by the frame factor (`forces-sph.wgsl`, `pairDeltaVelocityX/Y`).
  - The field force and long range take the frame factor on the CPU (`webgpu_compute`, `frameScaledFieldForce` into `FIELD_FORCE_SCALE` and `frameFactor(substepDt)` into `LR_FORCE_SCALE`).
  - Bodies take it in the shader (`body-force.wgsl`, `params.strength * params.frames`; `webgpu_compute` writes `BODY_FRAMES`).
- **No shared strength scale.**
  - Force Strength runs 0–5 (`FORCE_STRENGTH_MIN`/`FORCE_STRENGTH_MAX` in `src/world/config_ranges.nim`).
  - Fluid, Long Range and Bodies run 0–1 (`FLUID_STRENGTH_MAX`, `LONG_RANGE_STRENGTH_MAX`, `BODIES_STRENGTH_MAX` in `src/world/config_ranges.nim`).
  - Scent-following runs 0–37.5 (`RD_FIELD_FORCE_MAX` in `src/world/config_ranges.nim`, five times `RD_DEFAULT_FIELD_FORCE` in `src/core/field_core.nim`).
  - Deposit runs 0–0.08 (`RD_DEPOSIT_MAX` in `src/world/config_ranges.nim`).
  - Behind them sit unmeasured gains: the pair bump ×4.0 (the attraction branch of `forces.wgsl`), `SPH_FORCE_SCALE` 3.0 (`src/core/sph_core.nim`) and `BODY_FORCE_CEILING` 10 (`src/core/body_core.nim`).
  - At a clump edge, the pair force hands a particle about 1 unit of velocity per reference frame, while Long Range 0.50 hands it 26–112 (`openspec/changes/archive/2026-09-18-coupling-balance/proposal.md`, "No shared unit").
- **Incompressibility is the species force's repulsion.** The only short-range push is the pair law's core, and Force Strength multiplies push and pull together (`forces.wgsl`, the repulsion branch and `params.forceMultiplier` applied to both). Crowding is a factor inside the attraction branch only (`forces.wgsl`, `crowdingOnThis`/`crowdingOnOther`).
- **Measured cost of compression.** Headless (Chromium 152, Apple M5 Max), Long Range 0.5 raised the physics time 25× at 16 000 particles and 35–80× at 128 000, with Force Strength on or off. At 128 000 one run climbed to 162 ms and stalled. The cause is the always-on neighbour sweep, whose inner loop runs over cell occupancy (`forces.wgsl`, the five-cell neighbour loop and its `otherSortedIdx` loop to `cellEnd`). The long-range solve itself took 0.14–0.32 ms.
- **Integrator limits leak into unrelated ranges.**
  - Substeps belong to the fluid but replay every per-substep pass (`substepCount` in `src/runtime/webgpu_compute.nim`, and the per-substep nodes `src/gpu/sim_registry.nim` builds).
  - Body Reach's floor is Max Velocity's ceiling × the longest substep (`BODY_BAND_FLOOR`, from `BODY_PARTICLE_SPEED_CEILING` and `BODY_LARGEST_SUBSTEP_DT`, in `src/core/body_core.nim`).
  - Long Range Force and Field Force have no profiler slot (`src/gpu/sim_registry.nim`, both nodes built with `PROFILER_SLOT_NONE`).
- **Sizes live in three spaces.**
  - The field pattern is measured in field cells: 9.3 cells per spot (`RD_DIAMETER_CELLS_AT_UNIT_DIFFUSION` in `src/core/field_core.nim`).
  - Particles and halos are measured in canvas pixels (`web/shaders/modules/camera_transform.wgsl`, the quad corner built in pixels, and `web/shaders/src/glow.wgsl`, `glowRadius`).
  - The world is a fixed 3840 × 2160 units (`WORLD_W`, `WORLD_H` in `src/world/config.nim`), which was meant to be pixels.

**Stake:** the instrument is being tuned for live play. While these hold, every system is tuned alone in its own units. A change to one (substeps, the time convention, the grid) silently moves the others. The long-range cost can stall the frame at the particle counts the app offers.

This change supersedes `coupling-balance`. Its unit, velocity words, substep rule and measurements become part of the contract below. Its pressure term does not: past the crowd onset a fade of attraction took its place.

## What Changes

- **A coupling contract.** Every link between matter and fields runs through one declared interface. That covers the species force, fluid, scent (field → particles), deposit (particles → field), long range (particles → mesh → particles) and bodies (body ↔ particles). Each coupling declares:
  - its impulse in `u0`: one touching neighbour's repulsion at unit strength over the reference frame, `FRAME_DT_REFERENCE` (`src/core/physics_core.nim`)
  - one time convention, applied at one site
  - a strength from 0 to 1, where 1 is that coupling's full effect
  - its gate (skipped at exactly 0, as `acts()` in `src/gpu/sim_registry.nim` does)
  - its cadence, per frame or per substep
  - its cost, including the density it can induce
  - a profiler slot
  - its dimming predicate
  - the cross-coupling bounds it reads
  - the space each of its sizes is measured in: world units, field cells or screen pixels
- **The species force is a coupling like the others.** Its neighbour sweep, which also measures density and carries mouse and blast input, becomes a world-intrinsic pass the couplings read. **BREAKING:** Force Strength moves from 0–5 to the 0–1 contract. Saved worlds convert through a preset schema migration.
- **The crowd onset belongs to the world.** Past an onset in the world's own mean crowd density, a particle keeps `min(1, onset / density)` of its attraction, on top of crowding. Only the pair law's repulsive core pushes a packed crowd apart, and Force Strength scales it, so at Force Strength 0 a crowd stays packed until something moves it. This replaces coupling-balance's pressure term (D3–D6, D11 and D13–D14, `K = 540`), whose density-lag loop forced a limit that multiplied every particle's whole velocity, the mouse's included. Crowding becomes a texture control only. **BREAKING** for worlds that settle above the onset.
- **Strengths rescale to a fraction of a full effect.** Each coupling's internal gain is set so that 1.0 means a full effect set by arithmetic on the pair law, well below today's. Scent-following moves from 0–37.5 to 0–1. **BREAKING** for saved strengths; the migration converts them.
- **The integrator owns stepping.**
  - Substeps are set by the integrator, not by the fluid. The count is the larger of two: the travel bound, and each active coupling's declared need. The step limit holds every frame factor stable, so no count reads the frame factor alone. **BREAKING:** the Substeps slider goes. A stiff fluid asks for its substeps through its declaration.
  - One per-substep travel bound replaces the limits that leak today, such as Body Reach's velocity floor and the fluid's substep term in the stiffness ceiling.
  - Every velocity writer accumulates per reference frame into the fine and coarse words (coupling-balance D8).
- **Long range in a radius-scaled unit** (coupling-balance D2): its pull stops depending on mesh size. **BREAKING**, converted by migration.
- **Pattern scale moves to the chemistry.** A live Pattern Scale control sets both diffusion rates together, at their fixed ratio; they are already a per-frame uniform (`FIELD_DIFFUSION_A` and `FIELD_DIFFUSION_B`, written by `src/runtime/webgpu_compute.nim`). Its floor, `RD_PATTERN_SCALE_MIN`, is picked by ear at or above the scale where the spot diameter reaches 4 cells (`RD_MIN_RESOLVED_DIAMETER_CELLS`, itself picked by ear). The diameter sweep beside `patternDiameterCells` in `src/core/field_core.nim`, where diameter follows √D down to 0.16 and the pattern dies below it, checks that the floor sits above that cliff. The regime coordinates, the Worms/Coral deposit floor, the splat radius, the per-cell deposit cap, the tropism collapse bound and the scent gain are checked across that band. The regime table becomes a table per scale where the coordinates drift.
- **The fluid's character is re-examined against three effects:**
  - velocity smoothing that stays on at Viscosity 0 (`SPH_XSPH_EPSILON` in `src/core/sph_core.nim`, `velocitySmoothCoeff` in `forces-sph.wgsl`)
  - pressure evening out density
  - a kernel spanning the whole interaction radius, which overwrites species structure
- **Reaction-diffusion acts on particles as a force only.** Every visual path from the field is removed, so the field shows only through the motion it causes. **BREAKING.** The paths are:
  - the particle tint (`fieldTint` and `fieldPull` in `web/shaders/src/render.wgsl`) and `FIELD_LIGHT_STRENGTH`, which its comment calls a "blind visual pick" (`src/colormap_core.nim`)
  - the trail drift along the field gradient (`fieldGradient` in `web/shaders/src/fade.wgsl`, `FIELD_DRIFT_SCALE`)
  - the colormap backdrop, with bloom on (`fieldLight` in `web/shaders/src/tonemap.wgsl`) and with bloom off (`web/shaders/src/field-composite.wgsl`)
  - the colormap selector (`setColormapImpl` in `src/api/web_api.nim`) and its ramps (`web/shaders/modules/colormap.wgsl`, `src/colormap_core.nim`)
  - Field Opacity, its `fieldUnlit` dimming, and both fields in the preset schema
- **Defects the interaction trace found are fixed here.** Several of them touch dimming and help lines this change rewrites anyway:
  - `docs/help/10-simulation.md`, the `particleCount` entry, says a particle-count commit rebuilds; the code resizes (`triggerParticleResize` in `src/api/web_api.nim`).
  - `docs/one-world.md`, section "Delta buffers have one reset owner", says "Four passes" and lists five, and the `sbVelocityDelta` doc in `src/gpu/sim_registry.nim` leaves out `bodyForce`.
  - The bloom-off dimming greys out Exposure, Saturation, Contrast and Temperature (their `dormantWhen = "bloomOff"` descriptors in `src/control/param_descriptor.nim`, and `docs/help/52-bloom.md`), though `field-composite.wgsl` still grades with them (`tonemapGrade`). Removing the backdrop makes the dimming true.
  - Palette Saturation and Lightness have no effect under the default scheme (`psOpenColor`, whose fixed swatches `generatePalette` in `src/world/palette.nim` returns without them), and nothing dims them.
  - The Velocity Sweep help leaves out halo growth (`docs/help/51-glow.md`, the `velocityGlowScale` entry; `velocityBoost` in `web/shaders/src/glow.wgsl`).
  - `docs/help/30-fluid.md`, the `sphRadiusFraction` entry, leaves out Interaction Radius as a stiffness-ceiling input.
  - The three `audio-interface` artifact findings: its fresh-state test cannot catch a room level that survives reinitialisation (`audio-interface` task 2.6, test "a fresh state learns a louder room as zero"). Its "same wall-clock time at any frame rate" claim is false below 20 fps, where the 0.05 s frame cap (`cappedDt` in `src/app.nim`) starts clipping the delta (`audio-input` spec, requirement "One pure Nim module computes every feature value", scenario "Time constants hold at any frame rate"). Its gain cost quotes stale figures (`audio-interface` design §5, "Input gain moved after learning").

## Capabilities

### New Capabilities

- `coupling-contract`: the declared interface every coupling satisfies. It covers the unit, time convention, strength meaning, gate, cadence, cost and induced density, profiler slot, dimming, cross bounds and size spaces. It also holds the probe relation that compares couplings with one another in `u0`.
- `crowd-onset`: the fade of attraction past the crowd onset, a world-intrinsic term independent of any strength, and the step limit that holds the species force stable. It covers the onset in the world's mean crowd density, the step limit's bound, the locality of a packed crowd, and relaxation after release.
### Modified Capabilities

- `field-scale`:
  - "Pattern scale changes the cell, never the chemistry" and "One knob sets how big the pattern draws" are replaced by a chemistry-scale control.
  - "The field shows itself through the particles by default" is removed, and so is every visual path from the field.
  - "The field force divides by the knob the grid multiplies by" moves to the contract's gain.
- `gpu-frame-registry`:
  - "A world serializes as its strengths" gains the migration.
  - "Delta buffers have one reset owner" gains the two-word accumulator.
  - Every contributor carries a profiler slot and the contract's declaration.
- `parameter-range-authority`:
  - Coupling strength ranges become 0–1.
  - "A bound may derive from other parameters" gains the integrator's travel bound in place of per-system floors.
- `bounded-crowding`: crowding becomes a texture control, and the fade of attraction past the crowd onset sits in `crowd-onset`.
- `sph-scale`: the fluid's smoothing and kernel defaults follow the re-examination.
- `species-chemistry`: "Up-gradient feedback stays bounded" is checked across the chemistry-scale band.
- `build-pipeline` and `gpu-buffer-layout`: `field-composite` leaves the requirements that name it.
- `control-legibility`, `gardenapi-boundary`, `shader-pipeline` and `native-test-strategy`: `fieldOpacity`, the colormap catalog, the colormap module and its oracle leave the requirements that name them.

## Impact

- **Shaders:**
  - `forces.wgsl`, `forces-sph.wgsl`, `field-force.wgsl`, `field-deposit.wgsl`, `rd-step.wgsl`, `body-force.wgsl`, `lr-force.wgsl` and `integrate.wgsl`.
  - `render.wgsl`, `fade.wgsl` and `tonemap.wgsl` lose their field reads.
  - `field-composite.wgsl` and `modules/colormap.wgsl` are deleted.
  - The render bind-group layouts lose the field texture.
- **Nim:**
  - `src/gpu/sim_registry.nim`: the contract, profiler slots and substep ownership.
  - `src/runtime/webgpu_compute.nim`: scale sites and substeps.
  - `src/world/config_ranges.nim`, `src/core/field_core.nim`, `src/core/sph_core.nim`, `src/core/body_core.nim`, `src/core/long_range_core.nim` and `src/core/physics_core.nim`.
  - New: `src/core/balance_core.nim`.
  - `src/control/param_descriptor.nim`, `src/control/dormancy.nim`, `src/control/response_probe.nim`.
  - `src/world/preset.nim`: a new schema version.
- **Tests:** `tests/test_field_core.nim` (checked across the band), `tests/test_physics.nim`, `tests/test_sph_core.nim`, `tests/test_body_core.nim` and `tests/test_preset.nim`. New: `tests/test_balance_core.nim` and a contract test.
- **Docs:** `docs/one-world.md`, `docs/enforcement.md`, `docs/help/` for every coupling group, and `docs/research/slider-interactions.md` (the interaction graph this change was framed from).
- **Other changes:**
  - `coupling-balance` is superseded. Its design decisions and measurements move into this change's design, and it closes once they have moved.
  - `long-range-mesh`, `calibrate-shipped-defaults` and `parametric-bodies` are amended where coupling-balance named them.

## Gates

Every constant is arithmetic on code or picked by ear. Each gate checks the constants it covers and sets none:

1. **coupling-balance's gates that survive the pressure's removal,** each native gate run on three gate seeds at 128 000 particles: the onset, the stacked hold, and the frame-factor stability gate. The stiffness trade and the pressure's in-app cost went with the pressure.
2. **Retired.** Each coupling's full effect in `u0` is arithmetic on the pair law (design N2), so no in-app reading sets a gain.
3. **The chemistry-scale band.** At each scale step: the regimes' distance to their own attractor, deposit ignition, the splat radius, and the collapse bracket. This runs in the existing `tests/test_field_core.nim` harness. The floor is picked by ear above the resolved-diameter floor, and at it every regime still settles nearer its own attractor than any other.
4. **The long-range cost.** Coupled time (the `physics=` figure plus every coupling's slot) at 128 000 particles and Long Range 1 in the four Long Range × Force Strength corners, one run each, read in-app. Scent and bodies are declared and unmeasured. The frame must stay under the pair pass's allotment (coupling-balance gate 4).

## Falsifier

Running a native contract test over every coupling answers true while the problem holds and false once it is gone: "some coupling's strength-1 impulse is not returned in `u0` by the one scale function the frame uses". Today it answers true for all six, because no such function exists and the five velocity writers scale at five sites.
## Doing nothing

**Case for doing nothing:** coupling-balance alone already supplies the unit, the pressure and the substep rule. The rest could be tuned system by system, each value set alone in its own units. That case fails against three measured facts:
- Tuning system by system keeps three time conventions and six strength scales, so no value tuned in one system carries to another. The need is stated in the evidence above.
- The chemistry-scale, colour and fluid-character decisions are outside coupling-balance.
- The 162 ms stall is reachable today at the offered particle count.

**Case for deleting the fluid:** the fluid reads as flat. That case doesn't win yet. With the world pressure gone, the fluid's pressure term is the only resistance to compression beyond the pair law's core, and its viscosity and flow have no replacement. The fluid's shipped constants are look choices picked by ear in play; no run sets them.

## Decisions

- **Reaction-diffusion is a force only.** No tint, drift, backdrop, colormap or Field Opacity. The field is seen only through the motion it causes.
- **Particle and halo sizes stay in screen pixels.** The contract declares each size's space, and no size moves between spaces.
- **Field resolution stays at 2048 × 1152.** A Field Detail selector is outside this change. If the chemistry band (gate 3) shows the regimes distorting at the scales wanted, it becomes its own change.
- **The defects the trace found are fixed in this change.**
- **The shipped particle count is 32 000.** 16 000 is too few for a default.
