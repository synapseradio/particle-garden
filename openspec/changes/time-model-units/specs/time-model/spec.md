# Spec Delta

## Purpose

How one step advances the world: which units the particle velocity carries, how a force, friction and
density smoothing act over a step of any length, how the field keeps world time,
what a streak measures, and how fast a trail fades. The goal is that the same world played for the same world time reaches the
same state on any display, at any Time Scale, and through held frames.

## ADDED Requirements

### Requirement: Velocity is travel per reference frame

A particle's stored velocity SHALL be its travel per reference frame (1/120 s of world time). A step
spanning frame factor `ff` SHALL move the particle by `ff` times its new velocity. Every writer's delta
SHALL enter the velocity through one force gain `h = r·(1 − r^ff)/(1 − r)` (`h = ff` at `r = 1`) applied to
the delta per reference frame, and friction SHALL retain `r^ff` of the carried velocity. The step limit
`s_D` scales the species pair force alone (`core-force-interface`, `crowd-onset`, "The step cannot
overshoot at any frame factor"), so at frame factor 1 the step SHALL equal `r·(v + Δ + s_D·Δ_species)` up
to f32 rounding (`web/shaders/src/integrate.wgsl`, `newVelX`).

**agent-checkable** at the unit grain. Enforced by `tests/test_physics.nim`: "A Damped Clock At Frame
Factor 1 Is The Landed Step", "A Constant Force Moves A Frictionless Particle The Same Distance At Every
Frame Factor", "Terminal Speed Per Reference Frame Is r/(1−r) Times The Force At Every Frame Factor" and
"A Held Frame Carries Speed Unchanged". The shader's mirror is `web/shaders/src/integrate.wgsl`. No native
test runs WGSL, so the shader is held by `tests/test_sim_registry.nim` "The Integration Uniforms Come From
One Clock" for its inputs, and by the in-app procedure for its effect.

#### Scenario: A constant force at two frame factors

- **WHEN** a frictionless particle takes a constant force for 60 reference frames, once in steps of frame
  factor 1 and once in steps of frame factor 10
- **THEN** each travels `Δ·T·(T + ff)/2` for its own `ff`, which is 1 830Δ and 2 100Δ

#### Scenario: Terminal speed under friction

- **WHEN** a constant force acts under retention `r` until the speed stops changing, at any frame factor
  from 0.05 to 30
- **THEN** the speed per reference frame is `r/(1 − r)` times the force

#### Scenario: A held frame

- **WHEN** a particle moving with no force and no friction takes a step at frame factor 0.42 and then one at
  frame factor 3
- **THEN** its velocity is unchanged, and the second step moves it 3/0.42 times as far as the first

### Requirement: The speed cap bounds speed per reference frame

The soft cap SHALL act on the velocity per reference frame and hold it at or below `maxVelocity`, whatever
the frame factor, the stopped clock (frame factor 0) included.

**agent-checkable.** Enforced by `tests/test_physics.nim` "The Cap Bounds Speed Per Reference Frame At
Every Frame Factor".

#### Scenario: A capped particle on a long step

- **WHEN** a particle beyond the cap steps at frame factor 30
- **THEN** its stored speed is at most `maxVelocity` and its travel that step at most `30 · maxVelocity`

### Requirement: Density smoothing is per reference frame

The smoothed colony and crowd densities SHALL carry `0.7^ff` of their previous value per step, so the
smoothing's time constant is fixed in world time. The 0.7 is `densitySmoothFactor`.

**agent-checkable.** Enforced by `tests/test_physics.nim` "Density Smoothing Is Per Reference Frame".

#### Scenario: Two half steps and one whole step

- **WHEN** a density is smoothed toward the same target by two steps at frame factor 0.5, and separately by
  one step at frame factor 1
- **THEN** both results are equal to f32 rounding

### Requirement: The field keeps world time

The reaction-diffusion field SHALL run 7 steps per reference frame of world time, carried across rendered
frames. Each frame SHALL run an odd count of at least 1 and at most 71. Steps owed past 71 in one frame
SHALL be dropped, and below one owed step per frame the field SHALL run 1 step.

**agent-checkable.** Enforced by `tests/test_field_core.nim`: "The Field Runs Seven Steps Per Reference
Frame On Any Display", "Every Field Step Count Is Odd And Within Its Bounds" and "A Held Frame Drops The
Field Steps Past The Ceiling".

#### Scenario: Two displays

- **WHEN** 600 reference frames of world time pass at Time Scale 0.5, once on a 60 Hz display and once on a
  143 Hz display
- **THEN** the field runs 4 200 steps on each, within 2

#### Scenario: A held frame at Time Scale 5

- **WHEN** one frame spans 30 reference frames
- **THEN** the field runs 71 steps that frame and carries fewer than 2 into the next

### Requirement: Streaks and velocity glow read travel per reference frame

Streak length and velocity glow SHALL read the particle's speed per reference frame against
`maxVelocity`, so a particle moving at the same world speed draws the same streak on any display and
through held frames.

**agent-checkable.** The render passes carry no native test. The procedure runs the app with
`./main --serve` at 143 Hz, per the in-app order in `CLAUDE.md`. It reads through `window.gardenAPI` a
settled world at Time Scale 0.5, then at Time Scale 5, then with a frame held past 0.05 s. A streak that
lengthens with the held frame fails the check.

#### Scenario: A held frame

- **WHEN** a frame is held past 0.05 s at Time Scale 5
- **THEN** streak lengths stay those of the frames around it

### Requirement: Trails fade per reference frame

A trail of length `L > 0` particle diameters SHALL keep `TRAIL_RESIDUAL_FRACTION^(1 / (L ·
TRAIL_FRAMES_PER_DIAMETER))` of itself per reference frame of world time. A rendered frame spanning frame
factor `ff` SHALL keep that share raised to `ff`, with `ff` the whole frame's, not a substep's. A trail of
length 0 SHALL clear on every frame, whatever its frame factor, 0 included.

**agent-checkable** at the unit grain. Enforced by `tests/test_trail_core.nim`: "A Trail Keeps The Same
Share Over The Same World Time At Every Frame Factor", "A Zero-Length Trail Clears At Every Frame Factor"
and "A Frame That Advances No World Time Keeps The Trail Whole". The frame factor's path from the run loop
to the fade uniform (`src/app.nim`, `src/webgpu_render.nim`) carries no native test, and the in-app
procedure reads its effect.

#### Scenario: Two displays

- **WHEN** a trail of length 25 fades over 120 reference frames at Time Scale 0.5, once on a 60 Hz display
  (120 frames at frame factor 1) and once on a 143 Hz display (frames at frame factor 60/143)
- **THEN** both keep `0.05^(120/50)` of the trail, to f64 rounding

#### Scenario: A held frame

- **WHEN** one frame spans 30 reference frames with a trail of length 25
- **THEN** the frame keeps `0.05^(30/50)` of the trail, the share 30 frames at frame factor 1 keep

#### Scenario: A zero-length trail

- **WHEN** the trail length is 0, at frame factor 0, 0.42, 1 or 30
- **THEN** the frame keeps none of the trail
