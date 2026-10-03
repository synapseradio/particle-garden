# Proposal

## Why

The same world, played for the same world time, reaches a different state depending on the display's
rate, the Time Scale and held frames. The stored particle velocity is travel per step:
`integrate.wgsl` moves a particle by it with no frame factor, and the speed cap divides it by
`frameFactor` to read it per reference frame (`web/shaders/src/integrate.wgsl`, the position write and the cap, on
`cfi-crowding-gpu` at `c09b105`). The decoded force delta adds `ff·Δ` in the same shader, where a per-step
velocity needs `ff²·Δ`, so a force accelerates a particle by `Δ/ff` per reference frame.
- Frictionless from rest at world time 60, a constant unit force carries a particle 4 324 at ff 0.42,
  1 830 at ff 1, 210 at ff 10 and 90 at ff 30. The exact value is 1 800.
- At friction 0.12 per reference frame, a unit force's terminal travel per reference frame is 18.1, 7.33,
  0.386 and 0.022 at the same four frame factors. It is 7.33 at every ff under a consistent model.
- The species-only world at ff 10 settles 44× warmer than at ff 1 at matched world time
  (spike S7's run). The world is still settling there, not unstable: it reverses direction on 0.01% of
  steps against ff 1's 0.18%.

The measurements are spikes S9, S10 and S11, stated inline here and in design.md. The units are fixed
(approach A of the design report), with ff 1 as the reference look.

Two more couplings follow the display:
- The chemistry runs `RD_STEPS_PER_FRAME` (7) steps per rendered frame whatever the frame's length
  (`RD_STEPS_PER_FRAME` and `rdStepsForTimeScale` in `src/field_core.nim`). At 143 Hz it runs 2.4× faster against the particles than at
  60 Hz.
- Streaks and glow read the per-step speed (`web/shaders/src/render.wgsl`,
  `web/shaders/src/glow.wgsl`).
- The trail fades by a fixed share per rendered frame (`fadeAmountFor` in `src/trail_core.nim`,
  `render` in `src/webgpu_render.nim`). At 143 Hz a trail lasts 0.42× the world time it lasts at 60 Hz.

This change builds on the time model of `core-force-interface`: friction per reference frame, the 0.12
default, and the step limit, on the CPU oracle and the GPU alike.

## What Changes

- **BREAKING (look):** the particle velocity is stored as travel per reference frame. The position update
  carries the frame factor, and a force's delta enters through a gain `h(ff, r)` that makes terminal speed
  and frictionless acceleration exact at every frame factor. At ff 1 the step equals today's up to f32
  rounding.
  - At 143 Hz (ff 0.42), a unit force's terminal speed falls from 18.1 to 7.33 per reference frame, the
    ff-1 value every constant was measured at. Constants stay open to retuning by ear.
- The step limit reads the species force's summed restoring slope `D` and scales the species pair force
  alone. Its bound is `B = θ·ρ + B∞·(1 − ρ/r)` (θ = `PRESSURE_STEP_BOUND` 2, B∞ = `LONG_STEP_BOUND`
  1.2): `θ·r` at ff 1, the landed limit, loosening toward B∞ as ff grows (`longStepB`). The requirement
  lives in `core-force-interface` (`crowd-onset`, "The step cannot overshoot at any frame factor");
  this change supplies the clock it reads (`stepLimit` and `longStepB`, `src/physics_core.nim`).
- Colony and crowd density smoothing retain `0.7^ff` per step, so the smoothing is per reference frame.
- **BREAKING (look):** the field owes steps from world time: 7 per reference frame, run as an odd count
  per frame under a per-frame ceiling.
  - At 143 Hz and Time Scale 0.5 it runs 2.94 steps a frame on average, where it runs 7 today.
  - A frame past the ceiling drops the rest, the way the 0.05 s cap drops wall time.
- **BREAKING (look):** streak length and velocity glow read travel per reference frame, the same on every
  display. At 143 Hz streaks lengthen 2.4×.
- **BREAKING (look):** the trail fades per reference frame of world time. At 60 Hz and Time Scale 0.5
  every trail reads as today. At 143 Hz trails last 2.4× longer in wall time than today, the 60 Hz length.
  A trail now covers the same world travel at any Time Scale, so at Time Scale 5 it lasts a tenth of its
  Time Scale 0.5 wall time.
- Help lines for `timeScale`, `maxVelocity`, `trailLength`, `velocityGlowScale` and the field's Time
  Scale note state the per-reference-frame meaning.

## Capabilities

### New Capabilities

- `time-model`: how one step advances the world. It covers velocity and position units, the force and
  friction gains, density smoothing, the field's clock, what a streak measures, and the trail fade.

### Modified Capabilities

- `gpu-frame-registry`: "The field ping-pong chain closes every frame" changes from a fixed
  `RD_STEPS_PER_FRAME` per frame to a per-frame odd step count owed from world time.

## Impact

- `src/physics_core.nim` (the step clock, `integrateVelocity`, `stepLimit`, the species slope),
  `src/balance_core.nim` (`integrateParticles`, `sweepPairs`), `src/config_ranges.nim`,
  `src/shader_config.nim`, `src/gpu_types.nim` (IntegrationParams is 48 bytes: frameFactor, forceGain,
  stepBound and densityCarry sit at 20-32 beside the friction retention, and three pads close it), `src/sim_registry.nim`, `src/webgpu_init.nim`
  (crowd buffer stride 3 to 5: crowd density, stiffness fine and coarse, species velocity x and y), and
  `src/webgpu_compute.nim`.
- `web/shaders/src/integrate.wgsl` and `web/shaders/src/forces.wgsl`. `web/shaders/src/render.wgsl` and
  `glow.wgsl` keep their code: the velocity they read changes unit.
- `src/field_core.nim` (the field clock) and `src/ui/api/response_probe.nim` (two doc comments and
  one call's rename).
- `src/trail_core.nim` (`frameFadeFor`, the persistence rename, `TRAIL_FRAMES_PER_DIAMETER`'s doc),
  `src/webgpu_render.nim` (`render` takes the frame factor) and `src/app.nim` (passes it).
- `tests/README.md`, the trail rows' persistence unit.
- `docs/help/10-simulation.md`, `40-rd.md`, `50-render.md`, `51-glow.md`.
- Tests: `tests/test_physics.nim`, `test_balance_core.nim`, `test_field_core.nim`,
  `test_sim_registry.nim`, `test_gpu_types.nim`, `test_trail_core.nim`.
- `core-force-interface` tasks that wait on this change: 4.5 (the G1 arms at 128 000), 4.6 (the 128 000 stacked hold), 4.7 (the recorded constants), 4.9 (the in-app
  cost), and 12.1's Time Scale 5 hold.
- **Measurement gates** (specified in design.md, Spikes):
  - S15: the shipped map across frame factors, run with the world pressure on at K 540 and K 0, before
    7933c07 removed the pressure (a record, not a reading of today's map).
  - S14: why ff 0.42 reads 1.78× ff 1 under correct units.
  - S16: the fluid under the new gain.
  - S13: whether the field pattern depends on how its steps split across frames.
  - S12: the GPU cost in-app.
