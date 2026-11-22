## Context

The proposal holds the evidence for the change (`proposal.md`, Why). The specs hold the requirements;
this design says how to meet them and why, and does not restate them. It supersedes the
`coupling-balance` design. Decisions C1–C15 carry that design's D1–D15 in the same order, with their
measurements. N1–N10 are new.

**Proven** means a run, a solve or a build established it, and the evidence is cited. **Designed**
means nothing has exercised it yet. Every probe cited under C1–C15 is a native CPU model of the
shader's expressions and never the GPU.

### The code before this change

History: this section records the code this change started from, and its line cites point at that
code. The integrator on disk now packs `IntegrationParams` into 48 bytes, with `frameFactor`,
`forceGain`, `stepBound` and `densityCarry` in the former pad words, and updates
`newVel = friction·vel + forceGain·(delta + stepLimit·species)`, with friction acting per reference
frame as `retention^ff` (`damped` in `src/core/physics_core.nim`, mirrored in
`web/shaders/src/integrate.wgsl`). The substep count is `substepPlan` in `src/gpu/sim_registry.nim`
(N4). `BODY_BAND_FLOOR`, `BODY_LARGEST_SUBSTEP_DT` and `SPH_MAX_SUBSTEPS` are gone.

- **Time.** `dt = min(rawDt, 0.05) · timeScale` (`loop` in `src/app.nim`). The frame factor is
  `ff = dt / FRAME_DT_REFERENCE`, with the reference frame 1/120 s (`FRAME_DT_REFERENCE` and
  `frameFactor` in `src/core/physics_core.nim`). The shipped time scale is 0.5 (`defaultSettings` in
  `src/world/preset.nim`), so a 60 Hz display at shipped settings runs at
  `ff = 1`. `ff` runs from 0.2 (60 Hz at `TIME_SCALE_MIN` 0.1) to 30 (the 0.05 s cap at
  `TIME_SCALE_MAX` 5, both in `src/world/config_ranges.nim`).
- **Integrate.** `integrate` in `web/shaders/src/integrate.wgsl` decodes the velocity word at 2^16
  (`INV_FIXED_POINT_SCALE`). It
  then applies `newVel = (vel + delta) · friction` and a soft cap with threshold
  `maxVelocity · 0.5`, a log excess above it and a hard cap at `maxVelocity`. Last comes
  `pos += newVel`, with no `dt`. The velocity state is therefore distance per step, and
  both friction and the cap act per step. `IntegrationParams` has three pad words at offsets 20–28
  (`pad0..2`; Nim indices `INTEG_PAD1..3` in `src/gpu/gpu_types.nim`, written into
  `integrationParamsData` by `runPhysicsFrame` in `src/runtime/webgpu_compute.nim`).
- **Five velocity writers use three time conventions.**
  - `forces` multiplies by `params.dt` in seconds (`computeForces` in `web/shaders/src/forces.wgsl`,
    at both fixed-point delta writes).
  - `forcesSph` multiplies its pressure by `params.dt` and its velocity blend by the frame factor.
    `fluidStrength` multiplies both (`pairDeltaVelocityX/Y` in `web/shaders/src/forces-sph.wgsl`).
  - `fieldForce` takes the frame factor on the CPU (`FIELD_FORCE_SCALE` in `runPhysicsFrame`,
    `src/runtime/webgpu_compute.nim`, through `frameScaledFieldForce` in `src/core/field_core.nim`), and so does
    `lrForce` (`LR_FORCE_SCALE` in `runPhysicsFrame`).
  - `bodyForce` takes it in the shader, from `BODY_FRAMES` (written in `runPhysicsFrame`).
- **Substeps.** `substepCount = clamp(sphSubsteps, 1, SPH_MAX_SUBSTEPS)`, but only while the fluid
  acts (`substepCount` in `runPhysicsFrame`, `src/runtime/webgpu_compute.nim`). `SIM_DT` is the substep's
  `dt` (`substepDt`). `SPH_MAX_SUBSTEPS` is 3 (`src/core/sph_core.nim`). The executor repeats every
  per-substep node (the substep loop over `activeFrame` in `src/runtime/webgpu_compute.nim`).
- **The field clock.** It is the rendered frame scaled by Time Scale, not `dt`.
  `rdStepsForTimeScale` sets the field steps a frame runs, and `depositFrameScale` holds the deposit
  per field step fixed (both in `src/core/field_core.nim`; `setCouplings` in `src/runtime/webgpu_compute.nim`
  calls the first).
- **The frame description.** In `buildFrame` (`src/gpu/sim_registry.nim`), one "Physics" node dispatches
  `binScatter`, `forces` and, while the fluid acts, `forcesSph`. The "Long Range Solve" node runs
  once per frame. The field node (deposit, resolve, RD steps) runs once per frame. "Field
  Force" and "Long Range Force" carry `PROFILER_SLOT_NONE`. The bodies node and "Integrate"
  follow. The profiler has 9 passes (the `pass*` constants in `src/runtime/gpu_profiler.nim`), mirrored
  by the registry's `PROFILER_SLOT_*` constants in `src/gpu/sim_registry.nim`. The pairing between the
  two is untested, because `gpu_profiler` does not compile natively (the TODO on
  `PROFILER_SLOT_GRID_BUILD`).
- **The physics figure.** `physics=` is `passPhysics + passIntegrate` (`gpuPhysicsMs` in `loop`,
  `src/app.nim`).
- **Bodies.** `BODY_BAND_FLOOR = BODY_PARTICLE_SPEED_CEILING · BODY_LARGEST_SUBSTEP_DT = 100 · 0.25 =
  25` (those three constants in `src/core/body_core.nim`). That treats speed as distance per second. The
  integrator moves a particle up to `maxVelocity` per step, so at `MAX_VELOCITY_MAX` 100 a particle
  crosses 100 per step, four times the floor (N9, defect 16). The CPU knows how many body slots are
  live (`liveSlots` in `src/core/body_core.nim`).
- **Files this change adds that do not exist yet:** `src/core/balance_core.nim` and
  `tests/test_balance_core.nim`.

### Quantities carried in (coupling-balance, native CPU probes)

| Quantity | Value | Status |
|---|---|---|
| `u0` | `FRAME_DT_REFERENCE` = 1/120 velocity per reference frame, one touching neighbour's repulsion at pair gain 1 | definition |
| `x_on` | 6.3 | picked by ear; G1.1 records the settles it separates at 128 000 and radius 50 |
| `θ` (`PRESSURE_STEP_BOUND`) | 2 | the species step limit's bound (C4b); replaces `ff_stable`, whose provisional 16 000-particle value of 12 disproved at 128 000 under the per-reference-frame cap: the bisection there reads 1, since frame factor 2 was the first to settle warmer than frame factor 1 |
| `k`, `VELOCITY_FINE_ROOM` | 12; 24 102 fine quanta of room left for the writers that do not split | `src/world/config_ranges.nim` |
| `ρ̄` | `N·π·R²/(3A)`: 5.1 at 16 000 and R 50, 40.4 at 128 000 and R 50, 364 at 128 000 and R 150 | exact for a uniform world |
| Lattice floor | 3.80 at `repulsionEnd` 0.5 | lattice sum |
| `a`, `U(R)` | 647.4; `U(R) = u0·R²·(a+R)/a²` | derived from `x_on` |
| Headroom | 11.65 ms (`w1-128k`, 30 s) is the working figure and a lower bound; 3.75 ms (`w1-128k-150`, the same world after 150 s, still climbing) | `docs/records/perf-report.md`, "Per-frame figures and headroom" |
| Neighbour-sweep allotment | 10.57 ms | picked by ear; the in-app settled reading (G1.4) checks it and does not set it |
| Cost per extra substep at 128k | 1.56 ms (30 s run) or 7.95 ms (150 s run, a lower bound) | `docs/records/perf-report.md`, "Raw per-pass figures" (harness figures) |

The gates, labelled here and used throughout. Each checks constants that are arithmetic or picked by
ear, and none sets one:
- **G1.1–G1.5**, coupling-balance's five gates (proposal, "Gates", item 1):
  - G1.1: the settles the placed onset `x_on` separates
  - G1.2: moot, since the pressure's stiffness `K` and loop limit `B_L` it measured no longer exist
  - G1.3: the stacked hold
  - G1.4: the settled headroom; the pressure's in-app cost is moot
  - G1.5: the frame-factor stability gate, arms A and D (C15) under the species step limit (C4b), in
    place of the disproved `ff_stable` bisection
- **G2**: retired. Each coupling's full effect is arithmetic (N2), so no in-app reading sets it.
- **G3**: the chemistry-scale band, checked at each step (proposal, "Gates", item 3).
- **G4**: the long-range cost (proposal, "Gates", item 4).

## Goals / Non-Goals

**Goals:**

- One unit in which every velocity writer's largest push is written and compared (`coupling-contract`).
- One time convention, applied at one site.
- Six coupling strengths on 0–1, each 1 a recorded full effect.
- The crowd onset and the fade of attraction past it owned by the world and scaled by no strength
  (`crowd-onset`).
- Stepping owned by the integrator, with no substep slider and no integrator limit leaking into an
  unrelated range.
- A live Pattern Scale on the chemistry.
- The reaction-diffusion field reaching particles only as force.
- The interaction-trace defects fixed.

Carried from coupling-balance:
- A long-range pull independent of mesh size, with one full effect at every interaction radius.
- A local fade: a crowd's attraction thins by that crowd's own density alone.
- Below the onset, the species term's delta changes only in its low bits, and is bit-identical at
  frame factor 1 (C4, C10).

**Non-Goals:**

- Choosing new shipped defaults. Those belong to `calibrate-shipped-defaults`.
- The bodies' falloff and their per-particle push, which belong to `parametric-bodies`. The push stays
  uncapped (C6).
- Transient impulses. The blast is a one-frame impulse, not a compressor.
- Bounding the heat of a held world. That is a finding for `parametric-bodies` (C6).
- The field's clock. The chemistry advances per rendered frame at Time Scale
  (`rdStepsForTimeScale` and `depositFrameScale` in `src/core/field_core.nim`), so a faster display runs the pattern faster in wall time. This
  change keeps that clock (N3).
- A Field Detail selector, or any change to the field's 2048 × 1152 resolution (proposal, Decisions,
  "Field resolution stays at 2048 × 1152").
- Moving particle or halo sizes out of screen pixels (proposal, Decisions, "Particle and halo sizes
  stay in screen pixels").

## Decisions

### C1 (was D1). The shared unit is one touching neighbour over one reference frame

`u0 = FRAME_DT_REFERENCE`, the velocity per reference frame that one touching neighbour's repulsion
core hands a particle at **pair gain 1**. `src/core/balance_core.nim` owns it and one unit function per
velocity writer. Each function returns the largest per-particle impulse at a stated configuration, in
multiples of `u0` (`coupling-contract`, "Every velocity impulse is stated in one unit").

**What changed.** coupling-balance defined `u0` at force strength 1. The slider now runs 0–1 with a
pair gain of 5 behind it (N2), so the unit is anchored to the gain and not to any slider. The demand
functions become unit functions for every writer: the six couplings, the mouse and the blast.

| Writer | Unit function at the reference configuration | Mirrors |
|---|---|---|
| Species (pair) | `g_pair · MATRIX_MAX_VALUE · 4 ·` edge neighbour sum; the ×4.0 is the pair law's recorded shape (N2) | `physics_core.polynomialForce` / `exponentialForce`, `forces.wgsl` |
| Fluid | `g_fluid ·` (the pressure clamp `SPH_MAX_PRESSURE_ACCEL` plus the velocity blend bound) per reference frame; `SPH_FORCE_SCALE` is the fluid's recorded shape, picked by ear (N8) | `sph_core`, `forces-sph.wgsl` |
| Scent | `g_scent(s) · |TROPISM_MIN| ·` inhibitor-gradient bound · world units per cell, at pattern scale `s` | `field_core`, `field-force.wgsl` |
| Long range | `g_LR · MATRIX_MAX_VALUE · A · (U(R)/u0) · M/(2π(a+R))` at the reference colony (C2) | `long_range_core`, `lr-force.wgsl` |
| Bodies | `Σ bodies BODY_FORCE_CEILING · strength · envelope / u0`, up to `MAX_BODIES`; `BODY_FORCE_CEILING` is the bodies' recorded shape | `body_core`, `body-force.wgsl` |
| Mouse, blast | 300/120 and `3000 · blastStrength / 120` | `mouseForce` and `blastForce` in `forces.wgsl` |
| Deposit | concentration per cell per field step, not `u0` (N3) | `field_core`, `field-deposit.wgsl` |

`balance_core` imports the oracles and never `config_ranges`, so `config_ranges` can import it and
assert against it.

Rejected:
- A unit of one reference frame at max speed. The cap is a soft log curve, not a force.
- A unit per coupling with conversion tables. That is the status quo, which let the couplings drift
  26–112× apart (proposal, Why).

Evidence (**proven** for long range): a native static mesh solve agrees with the long-range formula
to 4% at 60 from the clump centre and reach 600 (55.4 by formula against 53.1 solved). At 240 and
reach 4000, over a clump placed by seeds 42/7/1001 on both mesh sizes, it read per direction
0.604–0.720% along +x (mean 0.675%) and 4.127–4.309% along +y (mean 4.223%). These are readings, not
bounds: the suite's tolerance is derived from the arithmetic of the comparison (the mesh cell width
against the sample distance, the clump's deposit footprint, the pair unit and f32 rounding over the
solve), and no run's spread sets it (task 6.4). The fluid, scent, mouse and blast functions are
**designed**, not exercised.

### C2 (was D2). The long-range pull is measured in a radius-scaled pair unit, not in cell area

Today the impulse is `s · A · cellArea · M/(2πr)` inside the reach. Around a 1 000-particle clump the
coarse mesh pulls 4.0061–4.0104× harder at 240 from the centre and 4.0039–4.0050× harder at 600,
over a clump placed by seeds 42/7/1001 and sampled along +x and +y at reach 600. Under the unit the
mesh-to-mesh gap read 0.153–0.198% along +x (mean 0.168%) and 0.251–0.261% along +y (mean 0.256%) at
240, and 0.098–0.106% along +x (mean 0.101%) and 0.104–0.126% along +y (mean 0.111%) at 600. At 60
the ratio is 3.19 (a native static mesh solve), so mesh independence holds only a few cell widths
out. These readings set no tolerance; the suite's tolerance is derived as C1 states (task 6.4). `cellArea` becomes `U(R) = u0 · R² · (a + R) / a²`, where `R` is the live interaction radius and
`a` the reference colony's radius. The kernel shape, `G(0) = 0`, the unit-charge deposit and the
fixed point stay. The one site is the value `src/runtime/webgpu_compute.nim` writes to `LR_FORCE_SCALE`. A `long_range_core` function that the test also calls computes
it.

| Option | Sacrifice | Verdict |
|---|---|---|
| Stand still | The slider pulls 4× harder on one mesh, and there is no unit to derive a full effect from | Rejected |
| Normalize by `N` (a contrast potential) | Long range against pair scales as `1/N` at fixed local structure, so small worlds collapse | Rejected |
| Unit-integral Yukawa kernel `κ²/(k² + κ²)` | The far pull falls to about `M/r³` and distant groups stop answering | Rejected |
| Normalize by mean particles per cell | The same `1/N` dependence | Rejected |
| `u0 · R` in place of cell area | The derived full effect moves 18.4× across the radius range | Rejected |
| **`U(R) = u0 · R² · (a + R) / a²`** | At a fixed strength the pull grows as `R²(a + R)`, 273× from radius 10 to 150 (`R²` times at most 1.21). Every saved long-range world changes unit (N7), and the unit carries `x_on` through `a` | **Chosen** |

**The reference colony.** `M = MAX_PARTICLES` gathered into one disc at the onset density, with radius
`a = √(A_world / (π · x_on))`, which is independent of `R`. The pull on a particle one interaction
radius past the edge is `s · g_LR · A · U(R) · M / (2π(a + R))`. The pair force's peak edge impulse at
the onset density grows as `x_on · ρ̄ ∝ R²` at `N = MAX_PARTICLES`. Under `U(R)` the ratio between the
two loses every `R`, so one full effect holds at every radius. At `x_on = 6.3` in the 3840 × 2160
world, `a = 647.4` and `U(50)` is 0.083 of `u0 · 50`. Under `u0 · R` the ratio went as `R(a + R)`:
with an illustrative `x_on = 7` (`a = 614`) that is 6 241 at radius 10, 33 207 at 50 and 114 621 at
150, an 18.4× spread. The `u0 · R² / (a + R)` form on the option list was an
algebra slip with the dimension of a velocity. The form above has the property the option described.

**What changed.** coupling-balance derived `LONG_RANGE_STRENGTH_MAX` from the reference colony. Here
the same derivation sets the full effect `F_LR`, at strength 1 (`coupling-contract`, "The long-range
pull is measured in the pair unit and not in mesh cells"), so the range is 0–1 and the gain is
`g_LR = F_LR / unit_LR(ref)`. The pair force's edge impulse in that derivation is taken at pair
strength 1 (gain 5), which is the old `FORCE_STRENGTH_MAX` the D2 derivation used. The number is
unchanged.

The diagnosis report's red test "scaling deposits leaves the gradient unchanged" stays rejected,
because it would hold a contrast potential. Mesh-size independence and the Green's-function formula
take its place (C10, tests 1 and 2).

**Open finding.** At reach 4000 and 240 from the clump, the Green's-function miss along +y
(4.127–4.309%) runs about 6× the miss along +x (0.604–0.720%) on both mesh sizes; the cause is
untested, and the candidates both sizes share are the grids' 2:1 aspect and the world's 16:9 torus.

### C3 (was D3). The density the fade reads is measured in the world's own mean

The fade reads `x = ρ/ρ̄`, with `ρ̄ = N·π·R²/(3A)` from the live count, radius and world area. A
`balance_core` function computes it once per frame, and the frame writes it as a uniform. The onset
is `ρ_on = max(x_on · ρ̄, ρ_floor)`, where `ρ_floor` is the crowd density of a hexagonal lattice at the
pair law's rest spacing for an attracting pair. `balance_core` computes that floor by lattice sum,
reading `CROWD_PACKING_CONSTANT` as it moves there from `physics_core` (`bounded-crowding`, REMOVED
"A density ceiling exists and is computed").

Evidence (**proven** on CPU):
- Batch A settled worlds with no coupling acting at 16 000 and 128 000 particles and radii 50 and 100.
  Their peaks spread 60× in `ρ` (11.6 to 721), yet in `x` they sit in one band: 2.2–6.6 for mixed
  matrices and 9.7–11.3 for a self-attracting species.
- Batch G covered 10 worlds from 100 to 128 000 particles and radius 10 to 150, 3 seeds, 600 frames.
  It showed the ratio alone fails at small `N · R²`: at 1 000 and radius 10 one pair reads `x = 40`.
- Lattice floors by rest spacing:

  | Spacing | 0.1 | 0.2 | 0.3 | 0.4 | 0.5 | 0.6 | 0.75 | 0.9 |
  |---|---|---|---|---|---|---|---|---|
  | Floor | 120.0 | 29.3 | 12.6 | 6.64 | 3.80 | 2.40 | 1.50 | 0.60 |

  At the preset `repulsionEnd` of 0.5 the floor is 3.80. That sits above every mixed peak at 16 000
  and radius 10 (3.2) and below every self-attracting peak there (5.4).
- The exponential model's floor is unprobed (coupling-balance design D3, "The density the pressure
  reads is measured in the world's own mean"). G1.1 runs the polynomial model only, so it stays unprobed.

Where the floor and the ratio do not separate the two kinds of world:
- Mixed peaks past the floor reach 9.1 (128 000 at radius 10), 8.0 (16 000 at 20) and 7.9 (1 000 at 50).
- Self-attracting settles read 6.3–7.9 at 1 000 and radius 150, and 8.9–13 at 1 000 and radius 50.

**Placement: `x_on = 6.3`, picked by ear.** History: the figures in this paragraph, and the verdicts
in the options table below, were taken with the removed pressure acting, so they do not describe the
fade; no reading of the fade at 6.3 is recorded.
Under the pressure, 6.3 trimmed the densest particles of dense mixed settles by about 20%. At 128 000
and radius 10 with `x_on = 6` the densest crowd fell from 14.7 to 11.8, while p99, weighted neighbours
and mean speed stayed unchanged to the printed digit (batch I-a). Mixed clumps that a hold merged
stayed merged after release.

G1.1 does not derive `x_on`; it checks what 6.3 separates. At 128 000 particles and radius 50, on
the gate seeds, with `ρ̄` 40.40 and the contact floor at `x` 0.094, the end-of-window p99.9 `x` reads
10.56–11.46 (mean 10.99) for one self-attracting species and 2.88–3.34 (mean 3.13) for four species
that each attract only themselves. So 6.3 spares the mixed-like worlds and engages in the
self-attracting ones. No run-derived margin is adopted.

| Option | Verdict |
|---|---|
| Onset and ceiling in `ρ` | Rejected by batch A |
| `x` in units of `n · R^k` with a fitted `k ≠ 2` | Not chosen: batch A's two radii cannot fix `k` better than the exact 2 |
| `x = ρ/ρ̄` alone | Rejected by batch G |
| `x_on` above every mixed peak (≈ 9.1) | Rejected: some self-attracting settles would get no fade |
| `x_on ≈ 3` | Rejected: ordinary mixed settles change; merged-clump memory halves (1.16–1.28 against 1.37–1.71, batch L) |
| **`ρ_on = max(x_on·ρ̄, ρ_floor)`, `x_on = 6.3`** | **Chosen**; 6.3 picked by ear |

**What changed.** Ownership: `ρ̄` and the floor are named in `crowd-onset` ("The onset ratio is
picked by ear and the floor derived"). The onset reaches the shader as the one uniform `crowdOnset`, produced by
`sim_registry.crowdOnset`.

### C4 (was D4). The fade lives per pair, inside the existing loop

The loop that sums the species term thins each particle's attraction by its own crowd density, per
receiving side:

```
fade(ρ) = min(1, ρ_on / ρ)              1 at and below the onset
```

Repulsion is untouched. No pair writes an impulse other than the species term, so only the species
term's repulsive core pushes a packed crowd apart, and Force Strength scales it: Force Strength 0
leaves the crowd packed (C11). The pair's restoring slope, which feeds
the step limit (C4b), is the species force's radial derivative; it is summed into the crowd buffer's
stiffness words 1 and 2, and the species force itself is accumulated apart from the velocity delta in
words 3 and 4 (stride 5). The species term keeps its grouping,
`forceMagnitudeOnThis *= params.forceMultiplier * invDistance` (`forces.wgsl`), so below the onset the
species term's integers are today's at every Force Strength.

The force on a pair is not exactly opposite where the two sides carry different densities, because each
receiving side fades by its own. GPU bit identity is **unenforced**. Dawn's Metal backend compiles
with relaxed math unless strict math is set
(google/dawn `src/dawn/native/metal/ShaderModuleMTL.mm`: `TranslateToMSL` picks the "relaxed" math
mode unless `useStrictMath`, and `ShaderModule::CreateFunction` sets `fastMathEnabled` to
`!GetStrictMath().value_or(false)`). Strict math is set only through the
`ShaderModuleCompilationOptions` chained struct (google/dawn `src/dawn/native/ShaderModule.cpp`, the
`ShaderModuleBase` constructor reads `compileOptions->strictMath` into `mStrictMath`), and `src/runtime/webgpu_init.nim` passes no such option, so this app's shaders compile relaxed on
Metal unless the browser chains that struct itself.

| Placement | Verdict and evidence |
|---|---|
| A pair push apart past the onset, saturated and split across the two words (the shipped design before 7933c07) | Replaced: it held a crowd against compression at the cost of a stiffness `K`, a loop limit `B_L`, a saturation `q_max`, a whole-delta step limit and a simmer at shipped friction |
| Stand still | Rejected: collapse under every compressor, with 1 499 of 1 500 neighbours stuck |
| Integrate pass, along `∇ρ` | Rejected on cost: it needs a second neighbour pass |
| Grid pressure | Rejected on cost: one cell is coarser than `R` on the shipped mesh |
| Implicit density projection | Rejected on performance, the top priority |
| **Attraction fades by `min(1, ρ_on/ρ)` per receiving side, on the smoothed crowd density** | **Chosen**: it adds no writer, no impulse words and no saturation |
| Explicit species force, no step limit (`ff_stable`, `n_ff`) | Rejected: at 128 000 the step is unstable from frame factor 2 (3.09×) up to 30 (7.97×), and jittered arms (uniform 8–16 and alternating 10/13, three seeds) read 5.42× and 5.47×; measured with the removed pressure acting, so unmeasured for the species force alone |
| Lumped stiffness step limit at integrate | **Chosen** for stability: `s` scales the species pair force at integrate; stable at every frame factor by construction, no new pass, no recorded stability limit (argued in C4b) |
| Pair-symmetric limit inside the loop, from last step's `D` | Rejected: `D` lags a whole step, and at ff 30 a particle can travel past its own neighbour set before the bound it rests on is re-read; it also spends the "only integrate reads the frame factor" invariant, since `forces.wgsl` would need `ff` as a uniform |

**What changed.** "Force strength" reads as Force Strength on the new 0–1 scale. The fade is named in
`crowd-onset`. The stability of the step at every frame factor is C4b, below.

### C4b. The lumped stiffness step limit removes the explicit scheme's stability bound

The explicit scheme (`v' = r·(v + ff·Δ)`, `x' = x + v'`) is stable only while `ff·λ < 2(1+r)/r`. A
restoring mode (`λ ≥ 0`) has its `λ` bounded by twice the particle's summed pair slope
`D = Σ_j slope_ij`. A sliding mode (`λ < 0`, the transverse pair term `-(f/r)(I - n̂n̂)` of a repulsive
central force) is the continuous dynamics' own growth — a squeezed particle sliding sideways off a
random, non-equilibrium neighbour set, not overshoot — and no `D` and no `θ` can hold its one-step
radius at 1. The limit's promise there is narrower: it never amplifies a sliding mode past the
unlimited map's own radius (`s ≤ 1` and the map's radius is increasing in `|ff·λ|`), and past frame
factor 1 it never grows the mode faster per reference frame than at ff 1 (`ff·s` is non-decreasing in
`ff`, and the map's log-radius is concave through zero, so a growing chord slope through the origin can
only shrink). Integrate decodes `D` from two stiffness words (fine at
`STIFFNESS_FIXED_POINT_SCALE = 2^16`, coarse at `STIFFNESS_COARSE_SHIFT`, split and decoded as the
velocity words are) and forms `s`, then multiplies the species pair force, and no other contribution,
by `s`. Carried velocity, the mouse, the blast, the fluid, bodies, long range and scent pass unscaled.
In the form the code uses, `s` reads `B`, `h` and `LONG_STEP_BOUND` from time-model-units, and at ff 1
it equals `θ/(2D)`; this section keeps the form `s = min(1, θ/(2·ff·D))`. `s = 1` exactly where
`2·ff·D ≤ θ`, so a below-onset particle's step is bit-identical to today's at every frame factor.
`θ = PRESSURE_STEP_BOUND = 2`, half the symplectic bound of 4 at retention 1, which is arithmetic: at
`r = 1` the stability condition above reads `ff·λ < 4`, and `λ ≤ 2D` with `s` applied gives
`ff·s·λ ≤ θ = 2`. The code sites are `stepLimit` and `longStepB` in `src/core/physics_core.nim`, mirrored in
`web/shaders/src/integrate.wgsl`; the tests are `test_physics` "The Step Limit" and "The Resized Limit
Keeps Every Contact Mode Decaying".

**What it keeps.** Carried velocity and every outside push act at full strength on a limited particle.

**What it gives up.** At time scale 2–5, a dense crowd's species force acts more weakly per reference
frame. Task 4.10's help line and 12.1's in-app reading state it.

### C5 (was D5). The onset and the step bound are fixed

The onset ratio `x_on` and the step bound `θ` are constants in `src/world/config_ranges.nim`
(`crowd-onset`). Neither is live: a live stiffness broke locality in the removed pressure's
measurements (a step from 54 to 1728 raised the first-frame mean speed from 1.47 to 9.61), and the fade
has no stiffness to ramp.

The stiffness `K`, the loop limit `B_L`, the settle statistic `L`, the simmer figures and every run
that read them belonged to the removed pressure and are deleted; the commit that removed the pressure
carries them.

**The margin, stated once.** Every gate runs the three gate seeds 42, 7 and 1001 at 128 000
particles. A gate passes when the three-seed mean is at most its bound. A gate's bound is arithmetic
on what it compares, or picked by ear and stated so beside itself; no bound derives from a run.

Stability at every frame factor rests on C4b's bound, which holds by construction for every frame
factor, radius and count.

**What changed.** `K` and `B_L` no longer exist. `x_on` and `θ` live in `src/world/config_ranges.nim`
(`crowd-onset`).

### C6 (was D6). What the fade holds: nothing bounds a held crowd

The fade thins attraction past the onset and pushes nothing. A strong hold from bodies, long range,
scent or the mouse compresses a crowd until the pair law's repulsion core resists; no mechanism bounds
the crowd density or the cost of a held world, and no absolute ceiling is imposed. The held-peak,
capacity and after-removal measurements this section carried were taken with the removed pressure
acting, so they do not describe the fade and are deleted. The held world's behaviour under the fade is
unmeasured.

**Finding for `parametric-bodies`.** Under 32 stacked bodies the small world ran at mean speed 16–17
(measured without the pressure) against a soft-cap threshold of 25 (`integrate.wgsl`, shipped
`maxVelocity` 50).

**What changed.** The compressors at their maxima are the couplings at strength 1. The same hold with
long range, scent and the mouse at 1 is stated in `crowd-onset` as a crowd that stays local; no suite measures the held crowd's size (inconsistency 12). Couplings are no longer compared by a capacity `x*`.

### C7 (was D7). Presets: a conversion, then the clamp decides

`CURRENT_SCHEMA_VERSION` goes from 4 to 5 with a `fromVersion < 5` branch. The factor
`cellArea(savedGridIndex) / U(savedRadius)` runs from 177.4 (512 × 256, radius 150) to 193 645
(256 × 128, radius 10), and is 1 825 at the shipped mesh and radius 50. The same conversion moves the
long-range strength. Zero stays zero. The clamp decides after conversion. No shipped preset carries a
non-zero long-range strength (the default in `src/world/preset.nim` is 0.0, and the repo ships no preset
files).

Two consequences reach the help text:
- After loading, moving the radius moves long range, about as `R²`.
- `x_on` is part of the long-range unit. `src/world/preset.nim` records the `x_on` of version 5, and a
  static assertion holds it equal to the live constant. A re-picked `x_on` then fails the build until
  a new branch converts.

**What changed.** The branch now converts every coupling strength, drops three fields, and restates
the Force Weather waypoints (N7). `long-range-mesh`'s "no schema version and no migration branch"
(`long-range-mesh`, `long-range-coupling` requirements "A long-range world serializes as its numbers"
and "The grid's live size is a uniform under an allocated ceiling") is amended in the same pass (N10).

Rejected: loading unconverted, which changes every saved long-range world by the factor.

### C8 (was D8). Every velocity impulse accumulates per reference frame, in a fine and a coarse word

WGSL `i32` arithmetic wraps, and float-to-int conversion clamps (https://www.w3.org/TR/WGSL/). The
bound is therefore on each conversion and on each final sum, over a full crowd of `MAX_PARTICLES`.

| Writer | Per-contribution maximum per reference frame | Full crowd × 2^16 at ff 1 |
|---|---|---|
| Species (pair) | `g_pair 5 · 1.66/120 = 0.0692` (exponential at contact; polynomial peaks at 1.32); held in its own words 3 and 4, outside the velocity words | 5.80 × 10⁸ |
| Mouse | 300/120 = 2.5 | 1.64 × 10⁵ |
| Blast | 3000/120 = 25 | 1.64 × 10⁶ |
| Fluid | pressure 5000/120 = 41.7 plus the blend (1 + 0.5) · 2 · 100 = 300, at `g_fluid` ≤ 1 | 2.87 × 10¹², 1 335× the span |
| Bodies | budget 32 · `BODY_MAX_FORCE_PER_PARTICLE` 20 = 640 (`BODIES_IMPULSE_MAX`); realized bound 32 · `BODY_FORCE_CEILING` 10 = 320, because the handoff keeps the summed force within one ceiling (`parametric-bodies` design D4, D16) | 4.19 × 10⁷ at the budget |
| Scent, long range | derived by their unit functions at strength 1 (N2) | must fit the 24 102 left at `k = 12` (`VELOCITY_FINE_ROOM`) |

Remedies rejected:
- Narrowing any range. That fixes the ceiling and not the mechanism.
- A neighbour cap in SPH, which would be order-dependent and anisotropic.
- One coarser scale for the whole word, a 1/32 quantum for every writer.
- A word per writer, since SPH alone is still 1 335× over.
- SPH as a gather, which doubles its pair evaluations.

**Chosen:** per reference frame, with SPH split across a fine word at 2^16 and a coarse word counting
`2^k` fine quanta. `q >> k` goes to the coarse word and `q & (2^k − 1)` to the
fine word. The arithmetic right shift makes the split exact. The "this" side splits its float register
once per particle. The coarse word is bound only where it is written or read, `forces-sph.wgsl` and
`integrate.wgsl`. `forces.wgsl` binds seven storage buffers (bindings 1–7), one under the WebGPU
default limit of 8, which the `requiredLimits` that `initWebGPU` requests in `src/runtime/webgpu_init.nim` do not raise.

**Derived constants.**
- `k = 12` (`VELOCITY_COARSE_SHIFT`). Only the fluid splits across the two words. The fine word's full
  crowd before scent and long range is the fluid's remainder below `2^k` per add plus the single-add
  writers (mouse, blast, bodies), and `VELOCITY_FINE_ROOM` is what that leaves for scent and long
  range together: 24 102 velocity per reference frame at the shipped ranges. A build assertion holds
  it positive. No assertion records that `k` is the largest value that fits.
- SPH takes `FLUID_COARSE_UNITS_PER_PAIR = ⌈FLUID_PAIR_IMPULSE_MAX · 2^16/2^k⌉ = 5 467` coarse units
  per pair, and a build assertion holds `MAX_PARTICLES ·` that within `high(int32)`.
- **The stiffness words' full crowd** (C4b): `STIFFNESS_COARSE_SHIFT = 12` is the largest shift whose
  fine word, `MAX_PARTICLES · (2^shift − 1)`, fits `high(int32)`; at 13 it overflows. The crowd buffer
  has stride 5 — crowd density, stiffness fine, stiffness coarse, species velocity x and y — and
  `forces.wgsl` stays at seven storage bindings, under its default limit of 8 (K7): the stiffness and
  species words reuse the crowd buffer's binding rather than adding one.

**What changed.**
- The pair row reads `g_pair` in place of `FORCE_STRENGTH_MAX`. The value is the same 5.
- **The fluid row is budgeted at `g_fluid = 1`, the fluid's gain ceiling.** A static assertion holds
  `g_fluid ≤ 1`, so `k` stays where it was derived when `F_fluid` moves below it.
- The body row loses `BODY_LARGEST_FRAME_FACTOR`, because the writer no longer multiplies by frames
  (N3). `BODY_MAX_FORCE_PER_PARTICLE` becomes `2 · BODY_FORCE_CEILING · BODY_STRENGTH_CEILING = 20`
  per reference frame, and the body accumulator's static assertion beside `BODY_MAX_FORCE_PER_PARTICLE`
  in `src/core/body_core.nim` follows.
- The `fixed_point.wgsl` header's "far more range than a per-frame impulse ever needs" is false. It is
  rewritten (N9).
- The five-writer conversion order is N3.

### C9 (was D9). The fade is part of the pair law; crowding is a texture control

| Classification | Verdict |
|---|---|
| A new coupling strength | Rejected: zero would be the collapsed world |
| An extension of crowding | Rejected: crowding ships at 0 |
| **Part of the pair law, world-intrinsic, no slider** | **Chosen** |

The onset is a zero of a continuous function, so it is not a mode, and `test_no_modes` gains nothing.
The step limit (C4b) is likewise a continuous function of `D` and the frame factor, `s = min(1,
θ/(2·ff·D))`, with no branch a mode could hide in: it reaches 1 exactly, not approximately, whenever
`2·ff·D ≤ θ`. Crowding stays a texture control, and `calibrate-shipped-defaults` records its ceiling as
a look choice picked by ear (C12).

**What changed.** The density-ceiling block (section "THE DENSITY CEILING" in
`src/core/physics_core.nim`) and suite "The Density Ceiling" are deleted, and `CROWD_PACKING_CONSTANT`
moves to `balance_core`'s floor. The comments on `FORCE_STRENGTH_MIN` and `CROWDING_STRENGTH_MAX` in
`src/world/config_ranges.nim` that cite the crowding ceiling are rewritten (N9).

### C10 (was D10). Red tests first, each able to fail

Seeds, recipes and oracles are carried. Every behavioural gate uses the three gate seeds at 128 000
particles with the C5 margin. No constant derives from a run: a gate checks the constants it covers.

Tests that check the code only, at change time, run under `-d:calibrateBalance` in
`just calibrate-balance`, at about 1.3 s per
step (batch M: 1 171–1 275 s per 900-step run). It does not run in `just check`. It runs on any change
to:
- the fade law
- the onset
- `k`
- how `ρ̄`, the floor or the smoothing depend on particle count
- `θ` (`PRESSURE_STEP_BOUND`) or the step limit itself (C4b)

Today-convention encode and decode oracles are written first (N3, step 1), so red steps fail on
values and not on compilation.

Tests, with coupling-balance's numbering kept and the new suite names from the specs:

1. `test_long_range_core` "The Pull Does Not Depend On Mesh Size". The mesh-to-mesh gap at 240 and
   600 stays within a tolerance derived from the comparison's arithmetic (C1, task 6.4). Catches
   `cellArea` left in (300%).
2. Same file, "The Pull Is The Pair Unit Spread By The Green's Function". At reach 4000 and 240 from
   the centre, within a tolerance derived the same way, at radii 10, 50 and 150. Catches `cellArea` (1 825×), `u0·R` (0.083 at
   radius 50), `a + R` dropped (1.21 at 150), and a `2π` slip.
   - 2b. **Changed:** "One Long-Range Full Effect Holds At Every Radius". `F_LR`'s derivation returns
     the same value at radii 10, 50 and 150. Catches 18.4× and the slipped form's 1.47×.
3. `test_physics` "Attraction Fades Past The Onset", as in `crowd-onset`.
4. **Renamed and re-armed:** `test_physics` "The Species Term Is Untouched Below The Onset". It runs
   at Force Strength **0.14, 0.2, 0.5 and 1** on the new scale, at ff 1. That is old 0.7, 1, 2.5 and 5.
   0.14 is kept beyond the spec's three because the measured falsifier (35 207 of 100 000) was taken
   at old 0.7.
   - 4b. "Today's Low Bits Move By Less Than The Frame Factor" at ff 1, 2 and 30.
5. `test_balance_core` "A Compressed Crowd Stays Local": the far world's speed under the stacked hold
   stays within the margin of a no-body world. The below-collapse claim and its 638 against 6 305
   figures belonged to the removed pressure.
6. "Compression Is Not Remembered" at 128 000 against 1. The 0.971–0.976 reading (batch M) was taken
   under the removed pressure; what relaxes the crowd without it is unverified, and the test stands as
   the check.
7. "Every Frame Factor Settles No Warmer", arms A and D (the friction-0 arm and the held-below-control
   claim went with the pressure): sustained ff 0.42, 2, 4.2, 10 and 30, uniform 8–16, alternating
   10/13, and held frames (ff 0.42 with single ff-30 steps), run through the step limit (C4b) rather
   than the substep rule — C15's `ff_stable`/`n_ff` path is disproved at 128 000 (below). Falsifier at
   128 000, against the explicit scheme with no limit: ff 2 read 3.09× and ff 4 read 8.32× with the
   removed pressure acting (stiffness 540), and 0.44× and 0.35× with it off, so that warmth needed
   the pressure.
8. **Widened:** `test_preset`, the version-5 suite `coupling-contract` names. Every coupling strength
   at each grid size and two radii (N7).
9. `test_response_probe` "Couplings Are Compared On One Scale". It asserts no bound on the crowd
   density a coupling at strength 1 can reach.
10. The two word assertions in `src/world/config_ranges.nim` (C8). On today's code the single-word
    assertion fails, because SPH is 1 335× the span.
11. `test_physics` "A Full Crowd Decodes To Its Impulse", for every writer, at ff 1, 2 and 30. **Gains
    a `D > 0` arm** (C4b): the decoded species delta at nonzero stiffness is `s_D · h · impulse` for the
    hand-computed `s_D`.
12. **Renamed:** `test_balance_core` "Every Writer Answers In The Pair Unit", over every unit
    function.

**T1–T4 and T6, the step limit (C4b).** Each fails for one reason, stub-first (a stub `stepLimit`
returning 1 and a stub slope returning 0, so they read red on values, not on a missing symbol). T5a–T5d
(the mode-sign split of the overshoot property, and the unlimited control) and T7 (the equal-peak gate)
belonged to the removed pressure and are gone; "The Resized Limit Keeps Every Contact Mode Decaying"
holds the overshoot property now.
T1, T2 and T4 are tests in `tests/test_physics.nim` suite "The Step Limit".
- T1, test "a calm particle's step is untouched at every frame factor": zero stiffness gives integrate
  output bit-identical to today's at every frame factor.
- T2, test "a limited step never carries 2 * ff * s * D past the bound": for random `(ff, D)`,
  `2·ff·s·D ≤ θ` and `s = 1` exactly where `2·ff·D ≤ θ`.
- T3 "A Species Pair's Restoring Slope Is Its Radial Derivative": the analytic slope equals the central
  finite difference of the species force in `r`, off the attraction-peak kink.
- T4, test "the stiffness words decode to the summed slope": a full crowd of `MAX_PARTICLES` pairs at the
  largest species slope encodes and decodes within `n · 2^-17` of the f64 sum; the static assertions
  (C8) hold.
- T6 "A Limited Step Leaves The Carried Velocity": with species, body and other words set on one
  particle, the decoded species delta is `s_D · h` times the species force, and the carried velocity
  and every other writer's delta pass unscaled.

The new suites the specs add are listed under N1–N9 where each lands.

### C11 (was D11). Force Strength 0 leaves a packed crowd packed

The fade (C4) thins attraction and writes no impulse, so the only term that can push a packed crowd
apart is the pair law's repulsive core (C13). Force Strength scales both zones of the pair law, so at
0 the core is off too: the species term adds exactly zero to the velocity delta, and a crowd that a
gesture packed stays packed until something else moves it. The step limit `s_D` (C4b) reads no Force Strength:
it is a function of the clock and a particle's summed species stiffness `D` alone, and it scales only
the species force, so at Force Strength 0 it scales zero.

This reverses the removed pressure's behaviour, where a held crowd at Force Strength 0 relaxed (618–658
held, 105 after the body went, measured with the pressure acting). The held crowd's behaviour under the
fade is unmeasured.

Reopen it on any of:
- a player need for packed crowds to spring apart at Force Strength 0
- a push bound in `parametric-bodies` that makes collapse impossible
- an in-app artefact at Force Strength 0

**What changed:** the spec wording (the species term adds exactly zero at 0, and nothing pushes a
packed crowd apart, `coupling-contract`).

### C12 (was D12). Interaction with `calibrate-shipped-defaults`

Nothing carries over. `calibrate-shipped-defaults` runs no fixtures and no calibration runs, and
states no Force Strength value. It derives one value, the SPH radius fraction floor of 0.21 from
`2 / INTERACTION_RADIUS_MIN` (its design, Decision 2), and records the crowding ceiling, the matrix
band, the weather waypoints and the weather speed as look choices picked by ear (its design,
Decision 1). Its crowding ceiling rests on this change: past the onset the fade thins attraction at
every crowding strength, so no compression bound sets it.

**What changed:** the fixture C and `c_hold` amendments this section carried are gone, with the
fixtures they amended.

### C13 (was D13). Relaxation is history independence, held by the repulsive core

A crowd compressed by a hold and released SHALL return to a fresh settle's neighbourhood
(`crowd-onset`, "A compressed crowd relaxes when the compressor goes"). The measurements this section
carried (a small world's 1 499 neighbours against a fresh 502; 235 against 277 with the pressure; 629
falling to 132–139 at app scale; the `K` arms and the 540-vs-1728 trade table) were taken with the
removed pressure pushing the crowd apart, and are deleted. Without the pressure, the pair law's
repulsive core is the only candidate mechanism: it pushes apart every pair inside the repulsion zone
at any Force Strength above 0, and the fade leaves it untouched.

`tests/test_balance_core.nim` suite "Compression Is Not Remembered" is the code check, kept under
`just calibrate-balance`. It has not run since 7933c07 removed the pressure. Its next run decides
whether the repulsive core relaxes the crowd; if it fails, the apply pass fixes the mechanism, not the
requirement.

Clumps of a mixed-matrix world that a hold merged below the onset MAY stay merged.

### C14 (was D14). Friction 0 and shipped friction

The cost figures this section carried (friction-0 settles about 17% warmer, a simmer of 0.028–0.115 at
shipped friction, neighbours about a third of today's) were `K = 540` readings of the removed pressure
and are deleted. The fade has no recorded cost at either friction.

Reopen it on any of:
- an in-app shimmer read as a bug
- dense crowds at friction 0 reaching the soft cap's threshold of 25
- a visible jitter at shipped friction

**What changed:** the removed pressure's costs are gone.

### C15 (was D15). Frames at any frame factor take one step

**The earlier choice, superseded.** This section originally chose substepping past a measured
`ff_stable`. That path is disproved at 128 000 particles: the bisection under the per-reference-frame
cap found `ff_stable = 1`, not the provisional 12 this section recorded: on three seeds, with the
removed pressure acting, frame factor 2 was the first to settle warmer than frame factor 1, at a mean
3.09×. The lumped
stiffness step limit (C4b) is chosen over substepping to a bisected `ff_stable` and over a recorded
stability limit of any kind, because a limit that holds by construction (C4b) leaves no constant to
record and no frame factor where it stops holding. **Frames at any frame
factor now take one step:** the step limit scales the species pair force so the step is stable by
construction (C4b), and no substep count exists for the species force's stability. `ff_stable` and `n_ff` are
deleted from `src/world/config_ranges.nim` and `src/gpu/sim_registry.nim`. The criterion that replaces
`ff_stable` is the stability gate (G1.5): a world settles no warmer per reference frame at any frame
factor the app produces than at frame factor 1, on 16 000 and 128 000 particles. Two arms hold it:
arm A, sustained schedules at shipped friction, and arm D, unsteady schedules (uniform and alternating
jitter, and held frames with single ff-30 steps). Two arms went with the pressure: B, sustained
`FRICTION_MIN` against the stiffness-zero world, and C, contact with the cap. Substeps
still exist for the travel bound and the fluid's own stiffness law (N4); a step advances `ff` reference
frames, friction acts per reference frame as `retention^ff` (`damped` in `src/core/physics_core.nim`), and
position advances once per step, so motion per reference frame (late speed over `ff`) remains the
reading that compares one world across frame rates.

**History, under the explicit push with the removed pressure acting (superseded by C4b).**
`ff_stable`, measured at 16 000, radius 50, one species, onset 6.3
(`ρ_on` 31.8), smoothing 0.7, retention 0.95, 900 steps, window 749–899, 8 seeds, `t` = 1.895:

| ff | Per reference frame | Over ff 1 | Lower bound of difference |
|---|---|---|---|
| 1 | 0.085–0.135 | 1 | |
| 10 | 0.089–0.117 | 0.91× | −0.021 |
| 11 | 0.080–0.126 | 0.94× | −0.022 |
| 12 | 0.085–0.130 | 1.04× | −0.016 |
| **13** | 0.114–0.140 | **1.10×, warmer** | 0.001 |
| 14 | 0.094–0.152 | 1.18× | 0.006 |
| 20 | 0.134–0.152 | 1.31× | 0.024 |
| 30 | 0.138–0.150 | 1.33× | 0.022 |

`ff_stable = 12`. Frame factors 2, 4 and 7 read 0.18–0.36× (3 seeds). Through 3 substeps of 10, ff 30
reads 0.91×.

Jittered frame factor, history under the explicit push (batch T, time scale 5, 8 seeds):

| Arm | Per reference frame | Over ff 1 | Lower bound | Substepped / toggles |
|---|---|---|---|---|
| fixed 10 | 0.089–0.114 | 0.89× | −0.022 | 0 / 0 |
| uniform 8–16, substeps | 0.045–0.097 | 0.59× | −0.064 | 432–490 / 424–478 |
| alternating 10/13, substeps | 0.033–0.061 | 0.40× | −0.076 | 450 / 899 |
| uniform 8–16, no substeps | 0.112–0.152 | 1.18×, warmer | 0.0035 | 0 / 0 |
| alternating, no substeps | 0.094–0.133 | 0.97× | −0.017 | 0 / 0 |

The trigger carries no hysteresis.

Rejected:
- Accept the warm frames.
- Substep only the pair pass and integrate, which needs a second substep path.
- The viscosity's exact decay, which overshot at 0.50–0.59.
- **Substeps to the bisected `ff_stable`** (rejected). At 128 000 the bisection reads
  `ff_stable = 1` under the per-reference-frame cap, so this path would substep from frame factor 2, and
  three substeps cannot hold above frame factor 3: `SUBSTEPS_MAX = ⌈30 / ff_stable⌉` is 3 only at
  `ff_stable` 12, and at `ff_stable` 1 each substep would still carry up to 10 reference frames.
- **A recorded stability limit of any kind** (rejected). The lumped stiffness step limit
  (C4b) is stable by construction at every frame factor, so no constant records where it stops holding.

**What changed.**
- `n`, the substep count, is the larger of two counts (N4): the frame-factor count `⌈ff/ff_stable⌉`
  is gone, because the species force's stability no longer needs a substep count, so only the travel
  bound and the fluid's declared need can ask for more than one substep.
- The cap moves from `SPH_MAX_SUBSTEPS` to `SUBSTEPS_MAX = 3` in `src/world/config_ranges.nim`, picked by
  ear. Beside it goes the per-extra-substep cost at 128k as a reading that sets nothing: 1.56 ms from
  the 30 s run and 7.95 ms from the 150 s run. The 150 s figure is a lower bound, and no in-app run has
  read it.
- At the 0.05 s cap, only travel or a fluid ask can add substeps: with neither acting, a held frame at
  time scale 5 (frame factor 30) now runs one step, scaled by the limit.
- The substep path no longer engages only with the fluid, so G1.4 can read the cost without adding
  SPH's passes.

### N1. The declaration table in `src/gpu/sim_registry.nim`

```nim
type
  Coupling* = enum cpSpecies, cpFluid, cpScent, cpDeposit, cpLongRange, cpBodies
  SizeSpace* = enum ssWorld, ssFieldCell, ssScreenPx
  CostScaling* = enum csPerParticle, csPerFieldCell, csPerMeshCell
  PassDecl* = object
    pipeline*: string          ## pipeline key, e.g. "forcesSph"
    cadence*: FrameNodeCadence ## fncEverySubstep / fncOncePerFrame
    slot*: int                 ## a PROFILER_SLOT_* constant
    cost*: CostScaling
  CouplingDecl* = object
    strengthParam*: string     ## descriptor id
    unit*: UnitFnId            ## balance_core enum
    passes*: seq[PassDecl]     ## the gate is acts(strength) over all of them
    dormancy*: string          ## dormancy predicate id
    boundsRead*: seq[string]   ## param ids its registered ceilings read
    ownParams*: seq[string]    ## descriptors that shape only this coupling
    sizes*: seq[(string, SizeSpace)]
    raisesCrowd*: bool
    substepNeed*: SubstepNeedId
const COUPLINGS*: array[Coupling, CouplingDecl] = [...]
```

`UnitFnId` is an enum in `balance_core` with one member per velocity writer and one for the deposit.
`unitImpulse(id, cfg)` evaluates it with an exhaustive `case`, following the pattern of `ParamCeilingId`
and `evaluateCeiling` (`src/control/param_descriptor.nim`). A missing arm fails to
compile. `SubstepNeedId` works the same way in `sim_registry` (N4).

| Coupling | Strength | Passes (slot) | Dormancy | Bounds read | Sizes | Raises crowd |
|---|---|---|---|---|---|---|
| Species | `forceStrength` | none: its term lives in the neighbour sweep | `forceOff` | — | `interactionRadius` world | yes |
| Fluid | `fluidStrength` | `forcesSph` (FLUID 9) | `fluidOff` | `interactionRadius`, `sphRadiusFraction`, `timeScale` | — | no: the pressure is floored at rest and purely repulsive (the symmetrized Tait pressure in `computeForces`, `forces-sph.wgsl`) |
| Scent | `rdFieldForce` | `fieldForce` (SCENT 10) | `tropismOff` | `rdPatternScale` | field pattern, field cells | yes |
| Deposit | `rdDeposit` | `fieldDeposit`, per frame (DEPOSIT 12) | `depositOff` | — | splat radius, field cells | no |
| Long range | `longRangeStrength` | the solve, per frame (LONG_RANGE 7); `lrForce` (LR_FORCE 11) | `longRangeOff` | `interactionRadius`, `longRangeGridIndex`, `longRangeReach` | `longRangeReach` world | yes |
| Bodies | `bodiesStrength` | `bodyForce` + `bodyIntegrate` (BODIES 8) | `bodiesOff` (new) | — | `bodyBand`, body radius, world | yes |

The neighbour sweep (`binScatter`, `forces`) keeps PHYSICS 1 and belongs to no declaration. Screen-pixel
lengths (Particle Size, the glow halo) belong to no coupling. They go in a sibling `RENDER_SIZES`
table with `ssScreenPx`, so the one-space suite covers every length descriptor. The world↔cell
conversion has one site, `worldUnitsPerCell()` in `field_core`. Both the scent unit function and
`patternDiameterWorld` call it.

**Frame shape.**
- `forcesSph` leaves the Physics node for its own "Fluid" node, per substep.
- `fieldDeposit` leaves the Field node for its own once-per-frame "Deposit" node ahead of it.
- "Field Force" and "Long Range Force" get slots 10 and 11.
- The Field node keeps resolve and the RD steps on slot 5.

**Profiler slots.** The slot constants move into a new pure module, `src/gpu/profiler_slots.nim`. Both
`gpu_profiler` (`numPasses = 13`) and `sim_registry` import it, which closes the unenforced pairing
that `gpu-frame-registry`, "Frame described as data", records (inconsistency 6).

**Two figures.** `physics=` keeps its meaning, sweep plus integrate (`gpu-frame-registry`, "Frame
described as data"). A new `coupled=` figure is physics plus every coupling slot. It is the "physics
time" that `coupling-contract`, "Every coupling's cost is declared and measured", and G4 read
(inconsistency 1).

**New suites** (`tests/test_sim_registry.nim`):
- "Every Writer Belongs To One Coupling"
- "Profiler Slot Constants" (extended)
- "Substeps Follow The Tightest Coupling"
- "Bounds Read Only Declared Parameters"
- the one-space check
- the check that the frame factor reaches only integrate's parameters, with `bodyIntegrate`'s clock
  exempt by name (inconsistency 5)

Rejected:
- Declarations as a `seq`: the enum index is what makes a missing entry a compile error.
- Unit functions as `proc` fields: `noSideEffect` closures in a `const` table are brittle, and the
  enum-and-case pattern is already the repo's.
- Profiler slots staying mirrored: that leaves the pairing unenforced.

### N2. Gains derive from each full effect

`g_c = F_c / unitImpulse(unit_c, referenceConfig)` at gain 1, so that `impulse = s · F_c · u0` at the
reference configuration. Each `g_c` is a `const` in `src/world/config_ranges.nim` beside `F_c`, and a static
assertion holds it equal to the derived value. The pair ×4.0, `SPH_FORCE_SCALE` and
`BODY_FORCE_CEILING` stay in their shaders. Each is recorded as its coupling's shape inside the unit
function, so no shader changes for them and no gain hides outside the declared one.

**The reference configuration.**
- 16 000 particles and radius 50 (the shipped values), onset density at `x_on`, one self-attracting
  species at `MATRIX_MAX_VALUE`.
- Pattern scale 1, the scent's base (`field-scale`).
- One live body at `bodyBand` 120.

**Full effects**, each set by arithmetic on code, with no in-app reading behind it:

| Coupling | `F_c` | Grounds |
|---|---|---|
| Species | `F_pair` = 5 in pair gain, so `g_pair = 5` | The old `FORCE_STRENGTH_MAX`. Every old value stays representable, new 0.2 = old default 1, and C8's word budget is unchanged |
| Fluid | `F_edge` | See the rule below |
| Scent | `F_edge` at pattern scale 1 | Same rule |
| Long range | `F_LR = F_edge` | Set by `coupling-contract`; C2 |
| Bodies | `BODY_FORCE_CEILING / u0` = 1 200 per body at the envelope peak, gain 1 | Unchanged: no bodies reduction is wanted, and `parametric-bodies` owns the push |
| Deposit | 0.08 concentration per cell per field step | Equal to `RD_DEPOSIT_MAX` (`src/world/config_ranges.nim`), so the deposit keeps its units |

**"Well below today's" (the aim is "down to a fraction of what they are").** `F_edge` is the
pair force's peak edge impulse on a particle of a clump at the onset density at pair strength 1. It is
the quantity `coupling-contract` already fixes `F_LR` to. At strength 1, no field or mesh coupling
pushes a clump's edge harder than the species force holds it. Today long range at 0.5 hands 26–112
units against the pair's about 1 (proposal, "Why"), so this is a fraction by construction for long
range. For fluid and scent, the test "Strength Is A Fraction Of The Full Effect" in
`tests/test_balance_core.nim` asserts that the ratio of today's impulse at the old maximum to `F_c` is
above 1. If it is not, the fraction aimed at is not delivered, and the task stops and returns
the numbers to the caller. It does not pick another constant. The test checks the derived value; it
is not its source.

**Order.** `F_edge` is computed in `src/core/balance_core.nim` from the pair law at the reference
configuration, after the onset fade lands, because the clump it is read on sits at the onset density.
The group that switches the ranges to 0–1 and lands schema v5 follows it. `src/world/preset.nim` records the `F_c` and
`g_c` set that version 5 converts against, with static assertions against the live constants, the way
it records `x_on`. A later change to any `F_c` then needs version 6.

Rejected:
- Today's strength-max impulse as `F_c`: that keeps every coupling as strong as it is, which the aim
  rules out.
- A single scalar fraction of today's impulse (for example 1/10): a hand-set number with no arithmetic
  behind it that relates the couplings.
- `F_c` per coupling from in-app taste alone: no relation between couplings survives.

### N3. One time site: integrate. Five writers, converted in one step

**The site.** `IntegrationParams`' pad word at offset 20 (`INTEG_PAD1`) becomes `frameFactor`, the
substep's `ff_sub = ff/n`. Integrate decodes both velocity words, the species force words and the two
stiffness words (C4b), forms the particle's step limit `s_D`, and multiplies the decoded delta by the
force gain `h` once (`h = ff_sub` at retention 1), with the species force also scaled by `s_D`.
`SIM_DT` becomes a pad. `forces` and `forcesSph` read no time: their per-reference-frame factor is the
constant `FRAME_DT_REFERENCE`, substituted by the bundler. The writer-time ban (no writer reads `ff`)
and its suite, "Only Integrate Reads The Frame Factor", stand unchanged: `s_D` is computed and applied
at integrate, the one time site, alongside the clock.

The deposit and the chemistry keep the field clock. The deposit is stated per field step through
`depositFrameScale`, and ignition was measured per field step. Moving the deposit alone onto `ff` would
shift the balance between deposit and reaction that the regime floors rest on.

**Order, keeping the tree green at each step.**
1. Write `balance_core` and today-convention encode and decode oracles for all five writers and for
   integrate. Test 4b and the today-convention arm of test 11 pass against them; test 11's
   per-reference-frame arms at ff 2 and 30 stay red until the switch. There is no behaviour change.
2. **The switch, in one commit.**
   - integrate: `× frameFactor`
   - `forces`: pair, mouse and blast use `FRAME_DT_REFERENCE` in place of `params.dt`
   - `forcesSph`: pressure `× FRAME_DT_REFERENCE`, and the blend drops its `frameFactor`
   - `fieldForce`: the CPU drops `frameScaledFieldForce`
   - `lrForce`: the CPU drops `frameFactor`
   - `bodyForce`: drops `frames`
   The oracles move to the new convention in the same commit. At `ff = 1` the pair's integers are
   unchanged (test 4 on the oracle).
3. The coarse word, the split in `forcesSph`, and the word assertions (test 10).
4. The substep plan (N4).
5. The species force's own words and the stiffness words (C4b, C8).

`bodyIntegrate` keeps its own clock (`dtSeconds`, `frames`, `integrateBodies` in `web/shaders/src/body-integrate.wgsl`).
It integrates the bodies, not particle velocity. Its reaction decode stays on the body accumulator,
which `bodyForce` now fills per reference frame. `bodyIntegrate` therefore multiplies the decoded
reaction by `frames`, one line at the decode. The ban on writers reading time is checked by reading
the writer shader sources for `dt`, `frameFactor` and `frames` in the registry suite, with
`bodyIntegrate` exempt.

Rejected:
- **Writer by writer, with a transitional per-step word beside a per-reference word.** It keeps each
  step small, but it costs a storage binding in `forces.wgsl`, which binds seven of its default limit
  of 8 (C8). It also means a double decode, and shipping frames with two
  conventions at once. The switch is small per writer, a single removed multiply, and the oracles
  gate it.
- **The frame factor in each writer's CPU parameters.** That is the status quo, with five sites.

Evidence: **designed**. Test 4b bounds the low-bit change at `ff ≠ 1` to fewer than `max(1, ff)`
quanta.

### N4. Substeps: the travel bound, the cap and the effect-time clamps

`func substepPlan*(ff: float; live: LiveValues): SubstepPlan` is pure, in `sim_registry`.
`LiveValues` holds:
- the six strengths
- `maxVelocity`, `interactionRadius`, `sphRadiusFraction`, `sphStiffness`, `timeScale`, `bodyBand`
- `bodyLive = liveSlots(state, now) > 0` (`liveSlots` in `src/core/body_core.nim`)

`SubstepPlan` holds `count`, `effMaxVelocity`, `effStiffness`, `effSmoothGain` and the requesting
source. The source, `SubstepCountSource`, is an enum over the two counts below (`scTravelBound`,
`scCouplingNeed`) and the case where neither asked for more than one (`scNone`), so only a count that
exists can be named. It is not `SubstepNeedId`, which says what one coupling declares, where this says
which count won.
`webgpu_compute` replaces the fluid-gated `substepCount` clamp with it and writes:
- integrate's `frameFactor = ff/count`
- the effective Max Velocity into the integrate params
- the effective stiffness into the SPH params

**The cap moves to per reference frame.** The stored velocity is travel per reference frame, so
integrate applies the curve to the stored speed directly, with no frame-factor rescale either side
(`web/shaders/src/integrate.wgsl`, mirrored by `physics_core.integrateVelocityFromDelta`). Position
advances by `ff_sub` times the capped velocity, so per-step travel is at most `maxVelocity · ff_sub`. The result is
bit-identical at `ff_sub = 1`. Without this change a per-step cap cannot bound a substep's travel in
the spec's terms (inconsistency 4). Friction acts per reference frame: a step of `ff_sub` reference
frames retains `retention^ff_sub` (`damped` in `src/core/physics_core.nim`, mirrored in
`web/shaders/src/integrate.wgsl`), so substepping does not change how much velocity a reference frame
keeps (see Risks).

**The three counts, now two.** `n = min(max(n_T, n_c), SUBSTEPS_MAX)`. `n_ff = ⌈ff / ff_stable⌉` is
gone: the species force's stability is the step limit's job now (C4b), not the substep count's, so no count reads
`ff_stable`.
- `n_T = ⌈maxVelocity · ff / T⌉`. Only if some coupling declares a length.
- `n_c` is each acting coupling's declared need. Only the fluid declares one:
  `⌈sphStiffness · ff / (0.3 · h)⌉`, with `h = interactionRadius · sphRadiusFraction`. This is the
  stiffness law `0.0025 · h · n / dt` (`SPH_STABILITY_COEFFICIENT` in `src/core/sph_core.nim`) at the delivered `dt`, since
  `0.0025 / FRAME_DT_REFERENCE = 0.3`.

**The travel bound `T`.** It is the length the bodies declare, `bodyBand`, and only while
`bodiesStrength > 0` and a body lives. No other coupling declares a length:
- The pair core would substep the shipped world: `repulsionEnd · R` = 25 against a per-step travel of
  up to 50.
- The fluid, scent and long range act smoothly over their ranges.
Bodies with no live body declare nothing, because there is no surface to tunnel through
(inconsistency 7).

**`SUBSTEPS_MAX = 3`.** Picked by ear, the value `SPH_MAX_SUBSTEPS` held: `⌈30 / ff_stable⌉` no
longer enters it, since the species force's stability holds by construction at every frame factor
(C4b) and asks for no substep count. The per-extra-substep cost sits beside it as a reading (C15). The
fluid's scenario in `coupling-contract`, "A stiff fluid substeps without a substep slider", reads a
declared count of 3 under this cap, and a count past it is the clamp scenario (inconsistency 15).

**Effect-time clamps, past the cap.** Neither clamp touches a stored value.
- Travel: `effMaxVelocity = T · 3 / ff`.
- Fluid: `effStiffness = min(stored, servedCeiling, 0.3 · h · 3 / ff)`. `servedCeiling` is the panel's
  `pcStableStiffness` at `SUBSTEPS_MAX` and the 60 Hz reference `dt`.

The ceiling function loses its substep input:
- `CeilingInputs` loses `sphSubsteps` (`src/control/param_descriptor.nim`).
- `ceilingInputBox` loses that axis.
- The reason text (`ceilingReason`, `pcStableStiffness`) becomes "…the current interaction radius, fluid radius and time scale".

**Worked values.**
- Shipped: band 120, Max Velocity 50, ff 1, fluid off gives `n = 1`.
- Stiffness 40 at h 50 and ff 1 gives `n_c = 3`.
- ff 10 at time scale 5 on 60 Hz, with a body alive, gives `n_T = 5`, so the frame runs 3 at
  `effMaxVelocity` 36.
- ff 30 with no travel or fluid ask gives `n = 1`; the step limit (C4b), not a substep count, holds it
  stable.

**The band floor.** `BODY_BAND_MIN = 25.0` is a stated literal and no longer derived. It is the value
every saved band was clamped against, so no preset moves. It is strictly positive, and the travel
count holds a particle inside a band at the floor. At the floor with ff 1 and Max Velocity 50 the frame runs 2 substeps. `BODY_BAND_FLOOR`,
`BODY_LARGEST_SUBSTEP_DT` and `BODY_LARGEST_FRAME_FACTOR` leave `body_core`, and the tests pinning them
go too. The tunnelling suite "An Enclosing Body Cannot Be Tunnelled"
(`runCrowdPush` in `tests/test_body_core.nim`) is rewritten to step at `substepPlan`'s count with the per-step
travel model.

**Removed:**
- the `sphSubsteps` descriptor (`buildParamDescriptors` in `src/control/param_descriptor.nim`), state
  field and preset field
- `SPH_SUBSTEPS_MIN` and `SPH_SUBSTEPS_MAX` (`src/world/config_ranges.nim`) and their assertion
  (`doAssert SPH_SUBSTEPS_MIN < SPH_SUBSTEPS_MAX`)
- `SPH_MAX_SUBSTEPS`, which becomes `SUBSTEPS_MAX`
- the Substeps line in `docs/help/30-fluid.md`

Rejected:
- `T` as the smallest length of any acting coupling. It would substep the shipped world.
- `SUBSTEPS_MAX = 4`. That goes past the stiffness-law range on file and adds 4.68 ms or 23.85 ms at
  the cap.
- Keeping the per-step cap. The travel count could not bound a substep at `ff > 1`.
- Hysteresis on the count. C15 measured none needed.

### N5. Pattern Scale

**The descriptor.** `rdPatternScale`, group `rd`, float, linear, step 0.01, precision 2, range
`[RD_PATTERN_SCALE_MIN, 1]`.
- It has no dormancy.
- It carries a closed-form probe over `patternDiameterWorld`, with `rhStructural`.
- Its help line goes in `docs/help/40-rd.md`.
- A pure `rdDiffusionRates(scale)` in `field_core` returns `(RD_DIFFUSION_A·s, RD_DIFFUSION_B·s)`.
  `webgpu_compute` writes them where it writes the rates today (`FIELD_DIFFUSION_A/B` in `runPhysicsFrame`).

**The floor.**
- `RD_PATTERN_SCALE_MIN` is 0.25, picked by ear. Its arithmetic floor is the resolved-diameter
  assertion below: the scale at which `patternDiameterCells` reaches `RD_MIN_RESOLVED_DIAMETER_CELLS`.
  That count, 4.0 cells, is itself picked by ear and states so beside itself in `src/core/field_core.nim`;
  the diameter table beside `patternDiameterCells` puts 4.0 cells near scale 0.19 and checks the
  count without setting it. 0.25 sits above it.
- G3 checks the band steps `[1, 0.5, 0.25]` against every criterion in `field-scale` ("Every field
  constant is checked across the pattern-scale band"). A step that fails raises the picked floor or
  adds a regime row; G3's readings do not set the floor. The
  single-cell and scattered negative controls are criteria at scale 1 only: below it a smaller
  diffusion lets a narrow deposit ignite inside the deposit range (0.0625 at 0.5, 0.0325 at 0.25),
  and `RD_DEPOSIT_MAX` stays one constant. Worms and Coral stay dark at the default deposit and
  ignite at 0.04.
- Static assertions: `patternDiameterCells(RD_DIFFUSION_A · floor) ≥ 4.0`, and the ceiling is 1.

**Regime rows.** `RD_REGIMES` keeps one row per regime, the scale-1 row. A sibling table,
`RD_REGIME_SCALE_ROWS` (id, scale, feed, kill, minDeposit), holds rows only for the steps where a
regime drifts: Coral at 0.5 and 0.25, Worms at 0.25. Each row's coordinates are picked by ear and
state so; the regime suite checks each row at its step and does not set it. A row restores its regime when its
shipped path settles nearer the regime's own unforced attractor, taken at the scale-1 coordinates and
that step, than any other regime's. `regimeRow(id, scale)` returns the row at the nearest step,
falling back to `RD_REGIMES`.
- `applyRegimeImpl` (`src/api/web_api.nim`) and the catalog it serves (`regimeArray`) read
  `regimeRow` at the live scale.
- `rdClimateTour` (`src/world/climate_core.nim`) takes a scale.
- The feed and kill notches stay the scale-1 map (Risks).
- The regime assertions (the static `for regime in RD_REGIMES` range checks in
  `src/world/config_ranges.nim`) extend over the sibling table.

**Scent follows the scale.** The inhibitor gradient per cell grows as the pattern shrinks, as
`1/diameter ∝ 1/√s`. So `scentUnit(s) = scentUnit(1)/√s` and `g_scent(s) = F_scent · √s / scentUnit(1)`.
The CPU writes it each frame. `√s` stays the closed form, and the gain is corrected by
`RD_SCENT_STEPPED_IMPULSE`, a per-step table interpolated in `s`, picked by ear at 1, 0.983 and 0.927
of the scale-1 impulse at 1, 0.5 and 0.25, and stating so beside itself. Those values sit where a
settled peak gradient on a 128x128 torus put the stepped impulse, which explains them and does not
set them. "Every Writer Answers In The Pair Unit" sweeps the scent oracle over the steps and checks
the corrected impulse; it does not set the table.

Group 7 has not landed `F_scent` or `scentUnit`. Until it does, 8.4 writes the correction directly
onto today's gain: `rdFieldForce · rdScentGainFactor(s)`, where `rdScentGainFactor(s) =
√s / interpolatedRatio(s)` (`src/world/config_ranges.nim`) is the `√s` closed form divided by
`RD_SCENT_STEPPED_IMPULSE`'s interpolated ratio, so the strength-1 impulse holds its scale-1 value
at every step. Once group 7 lands `F_scent` and `scentUnit`, `g_scent(1)` carries the same
correction: `g_scent(s) = g_scent(1) · rdScentGainFactor(s)`.

**Presets.** An absent `rdPatternScale` decodes to 1.

The default is the floor, `RD_PATTERN_SCALE_DEFAULT = RD_PATTERN_SCALE_MIN`. A static assertion
ties the two, so moving the floor moves the default. Presets
saved before the control decode at scale 1, the look they were saved with.

Rejected:
- Changing the field resolution, which is excluded.
- A ceiling above 1, which crosses the activator's Euler line (`RD_DIFFUSION_A · RD_DELTA_T == 1`).
- One regime row per step for every regime. It is noise where nothing drifts.

### N6. Reaction-diffusion reaches particles only as force

Bindings as they stand:
- `render.wgsl` binds `fieldTexture` at 3 and reads it in `vs_main` (`fieldHere`, `fieldPull`,
  `fieldTint`).
- `glow.wgsl` shares render's layout. Its camera sits at binding 4 because 3 is the field
  (the comment on its `cam` binding), and it never reads the field.
- `fade.wgsl` binds the field at 3 and drifts in `fs_main` (`fieldGradient`, `driftUv`).
- `tonemap.wgsl` binds it at 4 and reads it in `fs_main` under `params.fieldOpacity > 0`.
- `field-composite.wgsl` binds it at 0.

**Deleted:**
- `web/shaders/src/field-composite.wgsl` and its generated output
- `web/shaders/modules/colormap.wgsl`, `src/colormap_core.nim`, `tests/test_colormap_core.nim`
- `docs/help/41-rd-field.md`
- the `rd-field` group, the `fieldOpacity` descriptor (`buildParamDescriptors` in
  `src/control/param_descriptor.nim`) and the `fieldUnlit` predicate
- `FIELD_LIGHT_STRENGTH` (its placeholder in `getPlaceholderMap`, `src/gpu/shader_config.nim`) and
  `FIELD_DRIFT_SCALE`
- the field-composite pipeline, layout, bind group and present step in `src/runtime/webgpu_render.nim`:
  `fieldCompositePipeline`, `fieldCompositeBindGroup`, `fieldCompositeBindGroupLayout`,
  `FIELD_COMPOSITE_SHADER`, the field-composite setup in `initWebGPURender`,
  `ensureFieldCompositeBindGroup`, `currentFieldViewOrFallback`, and the backdrop step in
  `beginBloomPass`
- in `src/api/web_api.nim`: `setColormapImpl`, the preset capture and apply of both fields
  (`snapshotPreset`, `applyPresetImpl`), the colormap catalog (`colormapArray` and the static
  assertion above it), and the `colormaps` and `getColormap` accessors in `buildGardenApi`
- `fieldOpacityProbe` (`src/control/response_probe.nim`)
- the `colormap_core` entry in `PlaceholderSources`, `tools/wgsl_bundle.nim`
- the config fields `colormapIndex` and `fieldOpacity` (`ConfigObject` and `createConfig` in
  `src/world/config.nim`)
- the colormap and field-opacity uses in `web-ui/src/components/Panel.tsx`

**Struct members become pads, keeping every offset:**
- `RenderParams.fieldOpacity` and `colormapIndex` (52, 56)
- `FadeParams.fieldDriftScale` (4)
- `TonemapParams.colormapIndex` and `fieldOpacity` (20, 24)
(`RenderParamsLayout`, `FadeParamsLayout` and `TonemapParamsLayout` in `src/gpu/gpu_types.nim`)

**Layouts.**
- The render layout drops entry 3. Glow keeps its camera at 4, since WebGPU allows gaps.
- Fade drops binding 3.
- Tonemap drops binding 4.
- `ExpectedShaderBindings` loses those entries.

**Kept:** `webgpu_init`'s `fieldSampledViewA/B`, which the compute side's scent binds
(`fieldViewFront` and `fieldViewTrail` in `createBindGroups`, `src/runtime/webgpu_compute.nim`).

**Also removed, alongside `webgpu_render.nim`'s uses:** `webgpu_init`'s `activeFieldView`,
`fieldSampler`, `fieldGeneration` accessors and their backing `fieldLinearSampler`,
`fieldGenerationCounter` vars — `grep -rn "fieldGeneration\|activeFieldView\|fieldSampler\b"
src/*.nim` finds no reference left once `webgpu_render.nim`'s field-composite/render/tonemap
paths are gone.

Docs updates:
- `docs/help/52-bloom.md` already says the grade is dormant with bloom off, and this makes it true.
- `docs/one-world.md`, `docs/enforcement.md`, `docs/research/slider-interactions.md`, `tests/README.md` and
  the comments in `StaticFiles` (`src/main.nim`) lose their field-composite and colormap lines.

Rejected: keeping the backdrop behind a default of 0. The field is force only.

### N7. The version-5 migration

The branch reads the strengths the earlier branches left, then:

| Field | Version 5 value, before the clamp to 0–1 |
|---|---|
| `forceStrength` | `saved / 5` |
| `fluidStrength` | `saved · unit_fluid(ref) / F_fluid` (the old gain was 1) |
| `rdFieldForce` | `saved · scentUnitPerOldValue(1) / F_scent`, after the version-1 `V1_FIELD_FORCE_SCALE` |
| `longRangeStrength` | `saved · cellArea(savedGridIndex) / (U(savedRadius) · g_LR)` |
| `rdDeposit` | `saved / 0.08` |
| `bodiesStrength` | `saved` |
| `rdPatternScale` | 1 |
| `sphSubsteps`, `colormapIndex`, `fieldOpacity` | dropped without error |

Zero stays exactly zero, since every factor is finite.

Constants restated on the 0–1 scale:
- Force Weather waypoints (`FORCE_WEATHER_WAYPOINTS` in `src/world/config_ranges.nim`): 0.8, 1.6, 2.4,
  1.2, 0.5 become **0.16, 0.32, 0.48, 0.24, 0.10**. This change owns these numbers, because its 0–1
  rescale converts them; `calibrate-shipped-defaults` owns only their provenance, that the original
  waypoints were picked by ear.
- `FORCE_WEATHER_MAX_STEPS[fxStrength]` (`src/world/climate_core.nim`): 0.01 becomes **0.002**, still
  a fiftieth of the axis range.
- `RD_REGIME_HIGH_FEED_DEPOSIT`: 0.040 becomes strength **0.5**.
- `RD_DEPOSIT_MAX` splits in two. The deposit strength range is 0–1. The concentration ceiling of
  0.08 becomes `RD_DEPOSIT_CONCENTRATION_MAX`, the deposit's full effect, and every reading of it as a
  concentration reads that constant.

The default `rdDeposit` of 0.02 becomes 0.25. The default Force Strength of 1.0 becomes 0.2, and its
descriptor precision rises from 1 to 2 (N9).

MIDI and audio control rows map sources to strengths in travel units and carry over unchanged
(`coupling-contract`).

The branch runs after the version-1 and version-3/4 branches (`migrate` in `src/world/preset.nim`).
`V1_FIELD_FORCE_SCALE` composes with the scent factor, and the clamp applies once, last.

Rejected:
- Converting on save. Old files would still need a load path.
- Clamping before converting. That would change worlds that fit.

### N8. The fluid's shipped character is a set of look choices

`SPH_XSPH_EPSILON`, `SPH_FORCE_SCALE`, the radius-fraction default and the `sphStiffness` default are
picked by ear in play, and each states so beside itself. No run sets them, so the `just calibrate-fluid`
recipe, the structure-survival and evenness readings and the three one-term arms this decision carried
are removed (task 10.5). The shipped radius-fraction default stays 1.0, the version-1 preset pin stays exactly 1.0,
and the Viscosity help line states whether velocity smoothing acts at Viscosity 0.

Rejected:
- A GPU harness: no headless oracle, and no seeds.
- A single combined arm: it could not attribute the flattening.

### N9. Folded defects and where each fix lands

1. `docs/help/10-simulation.md`, the `particleCount` entry, says "rebuilds". It becomes "resizes",
   as the code does (`commitParamImpl` in `src/api/web_api.nim`).
2. `docs/one-world.md`, "Delta buffers have one reset owner": "Four passes" becomes five, listing the
   five writers.
3. The `sbVelocityDelta` doc (`src/gpu/sim_registry.nim`) lists five writers, adding `bodyForce`.
4. Bloom-off dimming is made true by N6. No descriptor edit.
5. Palette Saturation and Lightness get a new `paletteFixed` predicate. It is true when the scheme
   takes fixed swatches, which is `psOpenColor` (`PaletteScheme` and `hueAt` in `src/world/palette.nim`)
   and the default (`initPaletteEditorState` in `src/world/palette_state.nim`).
   - `DormancyPredicate` gains `paletteFields`, and `dormantParams` (`src/api/web_api.nim`)
     reads them from `paletteEditorState`.
   - `tests/test_dormancy.nim` walks them against `PaletteEditorState`.
6. `docs/help/51-glow.md`, the Glow entry's Interacts line: the Velocity Sweep description gains
   halo growth (`velocityBoost` in `vs_main`, `web/shaders/src/glow.wgsl`). The Interacts line
   already names it.
7. `docs/help/30-fluid.md`: the Substeps line is removed, and the stiffness-ceiling line names
   Interaction Radius, fluid radius and time scale.
8. `docs/help/12-species.md`, the `forceStrength` entry, says "particles drift through each other".
   It is corrected for the fade: below the onset they still pass through each other.
9. The crowding-ceiling comments on `FORCE_STRENGTH_MIN` and `CROWDING_STRENGTH_MAX` in
   `src/world/config_ranges.nim` are rewritten (C9).
10. `tests/test_field_core.nim`, the harness comment that opens "UNITS.": it states 1.875 units per
    cell and derives from `WORLD_W` (`field-scale`, scent requirement).
11. The comment on `V1_FIELD_FORCE_SCALE` in `src/world/preset.nim` claims a test that does not exist. The
    test is added: `V1_FIELD_FORCE_SCALE == 1 / FIELD_PATTERN_SHRINK` in `tests/test_preset.nim`.
12. `forceStrength` precision goes from 1 to 2 (`buildParamDescriptors` in
    `src/control/param_descriptor.nim`). On 0–1 a
    step of 0.1 is half the default. The record is the before (0.1 step against the 0.2 default) and
    the after, beside the precision.
13. The `gpu_profiler` pairing (N1).
14. A `bodiesOff` predicate. The body descriptors that shape only the bodies cite it.
15. The comment on `LONG_RANGE_GRID_INDEX_DEFAULT` in `src/world/config_ranges.nim` calls 3.75 ms "the settled 128k headroom". It is corrected to
    cite `w1-128k`'s 11.65 ms as the working figure, a lower bound, with 3.75 ms as the 150 s run still
    climbing, the correction coupling-balance task 1.5 named.
16. `BODY_BAND_FLOOR` models speed per second (N4).
17. The `web/shaders/modules/fixed_point.wgsl` header (C8).
18. The three `audio-interface` findings land in that change's artifacts, which this change does not
    edit:
    - `audio-interface` task 2.6, the fresh-state test "a fresh state learns a louder room as zero"
    - the `audio-input` spec, requirement "One pure Nim module computes every feature value", scenario
      "Time constants hold at any frame rate": "same wall-clock time". The audio poll receives
      `cappedDt` (`src/app.nim`, passed to `audio_input.pollAudioFrame`), capped at 0.05 s, so the
      claim fails below 20 fps.
    - `audio-interface` design §5, the bullet "Input gain moved after learning", holds the gain-step figures (a 20 dB up-step,
      and a 10 dB drop moving p50 from 0.57 to 0.49). The proposal calls them stale. No rerun on file
      confirms or refutes that, so the fix is a rerun of that probe.
    Found defects are folded into this change, so its tasks edit those artifacts.

### N10. How `coupling-balance` closes

Its decisions and measurements now live in C1–C15. One of its own errors is corrected here and not
there: coupling-balance task 6.2's "frame factor 2" at shipped defaults on 60 Hz, which is 1
(archived under `openspec/changes/archive/2026-09-18-coupling-balance/`). The in-app comparison that task describes runs at
frame factor 1.

It is archived with `openspec archive coupling-balance --skip-specs` once this change's
`tasks.md` lands: its history stays under `openspec/changes/archive/`, and its spec, which this change
replaces, never merges.

Its named amendments move with this change:
- **`long-range-mesh`**: the migration and the strength range (task 6.2, and the `long-range-coupling`
  requirements "A long-range world serializes as its numbers" and "The grid's live size is a uniform
  under an allocated ceiling").
- **`calibrate-shipped-defaults`**: none; it runs no fixtures, and its crowding ceiling is picked by
  ear (C12).
- **`parametric-bodies`**:
  - 9.2 and 9.3 wait on the onset fade.
  - The held-world heat is a finding (C6).
  - The band floor is no longer derived (N4).

## Risks / Trade-offs

Carried from coupling-balance:
- [The onset ratio is picked by ear, not derived; the exponential floor is unprobed] → G1.1 checks the
  settles 6.3 separates on the gate seeds at 128 000 and radius 50, polynomial model only. Other
  counts, radii, species counts and the exponential model stay unchecked.
- [Every probe is a CPU model; GPU bit identity is unenforced] → In-app comparison of the settled look.
- [Nothing bounds a held crowd's density, because the fade pushes nothing] → Stated (C6); the held
  world's behaviour under the fade is unmeasured. G1.3, the stacked hold, holds the far world against
  the control.
- [A held crowd costs more than the allotment] → Accepted: the fade bounds no density, so no ceiling
  holds a held crowd's cost. The held figure is recorded.
- [Mixed clumps a hold merged stay merged] → Accepted (C3).
- [Frames at the 0.05 s cap run up to 3 substeps, which lengthens a slow frame and may keep it capped]
  → Now applies only when travel or the fluid asks for more than one substep (C4b, N4): the species
  force's stability no longer asks. Unmeasured. G1.4 reads `physics=` and the frame time at the cap, and
  whether the frame recovers.
- [`docs/records/perf-report.md`, "Per-frame figures and headroom", multiplies the render passes by the substep count] → Outside this
  change. Only compute passes repeat.
- [A writer left on the old convention writes up to 30× too hard] → Tests 4b and 11, and N3's single
  switch.
- [`forces.wgsl` at 7 of 8 storage buffers] → One further binding reaches the default limit; a second
  needs a raised limit or a merged buffer.
- [Scent and long-range maxima may exceed 24 102] → `VELOCITY_FINE_ROOM` asserts it positive; `k` falls
  to 11 if they do (C8).
- [The coarse word's cost is unmeasured] → G1.4.
- [A full `calibrate-balance` run costs core-hours at 128 000; nothing detects a skipped rerun] → Recorded in
  `docs/enforcement.md` at the recipe tier.
- [The substep count toggles frame to frame] → It read cooler (batch T). Stutter is an in-app
  reading.
- [Force Strength 0 leaves a packed crowd packed] → C11.
- [The long-range pull grows as `R²` at a fixed strength] → Accepted. Stated in help, and converted
  per world (C7).
- [`x_on` inside the long-range unit] → The static `x_on` record in `src/world/preset.nim`.

New:
- [Every `F_c` but the bodies' and the deposit's waits on `F_edge`] → `F_edge` is arithmetic in
  `src/core/balance_core.nim` once the onset fade lands (N2). The schema-v5 group waits on it, and version 5
  records the `F_c` set.
- [`F_edge` may not lie below today's fluid or scent impulse] → The "fraction" assertion stops the
  task and returns the numbers to the caller (N2).
- [Friction stayed per step, a second time convention inside integrate: at `ff` 10 a particle lost
  `1 − retention` per step, so less per reference frame] → Decided: friction acts per reference frame.
  Retention is now `retention^ff`, so two schedules covering the same world time lose the same
  fraction of speed. At `ff` 1 nothing
  changes, so every ff-1 gate on file keeps its meaning. The shipped friction default moves from 0.05
  to 0.12 in the same decision, so a reference frame at shipped settings loses about the fraction the
  old per-step 0.05 lost at 143 Hz and ff 0.42.
- [The per-reference-frame cap lets a particle move up to `maxVelocity · ff` per step where today it
  moves `maxVelocity`] → The travel count bounds it where a body needs it. The stability gate's arms A and D (C15) run at the
  frame factors the app produces, under the step limit, in place of a `ff_stable` re-bisection.
- [A body's own motion is not in the travel count. Bodies move by `velocity · dtSeconds` per substep
  (`integrateBodies` in `web/shaders/src/body-integrate.wgsl`), and N4's `n_T` reads only particle Max Velocity, so a
  fast body can sweep its band across particles] → How far a body moves per substep is unmeasured. The travel count bounds particle travel only. This is a finding for
  `parametric-bodies`.
- [The effective Max Velocity drops at high `ff` while a body lives: 36 at ff 10 on the shipped
  band] → Visible only at time scale 5 with a body alive. The stored value is intact.
- [Pattern Scale's regime notches mark the scale-1 map] → The regime buttons apply the live-scale row,
  and a notch may sit off a drifted regime at small scales. This exists only where G3 records a
  drift row.
- [Deposit and chemistry stay on the field clock] → Non-goal, recorded.
- [Removing field-composite changes the bloom-off image for worlds with Field Opacity above 0] →
  Intended. The saved opacity is dropped.
- [A single commit converts five writers] → The oracles gate it. The in-app check at ff 1 is the
  visual confirmation.
- [Momentum in the species term is not conserved: the fade per receiving side and the step limit scale
  two particles' shares of one pair unequally] → C4, C4b. The world never conserved momentum in the
  species term either, since that matrix is asymmetric.
- [At time scale 2–5, a dense crowd's species force acts more weakly per reference frame] → Accepted.
  A help line (4.10) and an in-app reading (12.1) state it.
- [The species and stiffness words cost atomics per pair, and a crowd buffer at stride 5 rather than
  1] → G1.4 (task 4.9) reads the added GPU cost against the allotment.
- [Overestimated `D` from stiffness-word quantization over-damps crowd-edge particles at ff 30 by at
  most `n_pairs · 2^-17` in `D`] → Bounded by construction (C4b); unmeasured in play.

## Migration Plan

1. **No behaviour change:**
   - `balance_core`, the unit functions and the today-convention oracles
   - `profiler_slots` and the new nodes and slots
   - the declaration table
2. The time switch (N3). Then the coarse word and the split, with the assertions.
3. The substep plan, the per-reference-frame cap, and the removal of the Substeps slider (N4).
4. The onset fade (C3–C5), the stiffness words and the species step limit (C4b), and their gates:
   G1.1, G1.3 and G1.4 run here, and G1.5 is the stability gate's arms A and D (C15) rather than a
   `ff_stable` re-bisection.
5. `F_edge` computed in `src/core/balance_core.nim`, then the gains, the 0–1 ranges, the constants restated
   for the scale, and schema version 5 (N2, N7), in one group.
6. Pattern Scale and G3 (N5). G4 reads in the final in-app pass.
7. The long-range unit (C2), after step 4 and before step 5, because `F_LR = F_edge` is expressed in it.
8. RD visual removal (N6), which can land at any point after step 1.
9. The fluid's look choices (N8).
10. Defects, help and docs (N9), and the amendments to other changes (N10).

**Rollback.** Revert. A version-5 preset loaded by older code fails the version check as any newer
preset does (`validate` in `src/world/preset.nim`, `pekNewerSchemaVersion`). Presets saved while version 5 was live
do not load on the reverted build.
