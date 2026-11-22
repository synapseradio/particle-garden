## Purpose

Owns the world's answer to a crowd past its onset, a fade of attraction that no coupling strength
scales. It covers the onset measured in the world's own mean crowd density, the step limit that keeps
the species force stable at every frame factor, the locality of a packed crowd, and its relaxation once
the compressor goes. Nothing in it pushes a packed crowd apart.

## ADDED Requirements

### Requirement: Attraction fades past the crowd onset

Inside the neighbour sweep, a particle whose smoothed crowd density `ρ` exceeds the onset `ρ_on` SHALL
keep `min(1, ρ_on / ρ)` of its attraction. The fade SHALL multiply the crowding attenuation, so a
particle's attraction is scaled by the product of the two. It SHALL read the crowd density of the
particle receiving each half of a pair, as crowding does. It SHALL leave repulsion untouched at every
density, SHALL NOT read velocities, and SHALL add no pass. It SHALL NOT be scaled by the crowding
strength, the friction or any coupling's strength, and it SHALL have no slider. Force Strength scales
the whole species force, the faded attraction with it.

The onset `ρ_on` SHALL be the larger of two densities:
- `x_on` times the live world's uniform crowd density `N · π · R² / (3 · A)`
- the discrete-contact floor

Nothing SHALL push a packed crowd apart. At Force Strength 0 the species term adds exactly zero to the
velocity delta, and a crowd that a gesture packed stays packed until something moves it.

Enforced by: `tests/test_physics.nim` suite "Attraction Fades Past The Onset", over `crowdOnsetFade` in
`src/core/physics_core.nim`, which holds (test-held):
- the fade is exactly 1 at and below the onset
- past the onset the fade is `ρ_on / ρ`
- the fade leaves the polynomial force's repulsion untouched and scales its attraction

Suite "The Species Term Is Untouched Below The Onset" holds that the velocity delta is bit-identical
with and without the fade at and below the onset, at the species multipliers behind Force Strengths
0.14, 0.2, 0.5 and 1 on the new scale and frame factor 1, over both force models and a sweep of
crowding strengths (test-held on the native oracle). Suite "The Species Term Is Zero At Strength Zero"
holds that the species term is exactly zero at Force Strength 0 (test-held). That `forces.wgsl` carries
the oracle's expression is **unenforced**, the standing condition of `physics_core`'s mirror. GPU bit
identity is **unenforced**, because the shader compiler may regroup under relaxed math.

#### Scenario: A world below the onset keeps its species term exactly

- **WHEN** both particles of a pair sit at or below the onset, at any Force Strength
- **THEN** the pair's velocity delta on the native oracle is bit-for-bit the delta the species term
  alone produces, because the fade is exactly 1

#### Scenario: A crowd past the onset keeps its repulsion

- **WHEN** a particle sits at four times the onset density
- **THEN** its attraction is a quarter of the unfaded value and its repulsion is unchanged

#### Scenario: A packed crowd stays packed with the species force off

- **WHEN** Force Strength is 0 and a crowd sits above the onset
- **THEN** the crowd receives no species impulse and nothing pushes it apart

#### Scenario: Crowding does not change the fade

- **WHEN** crowding strength moves across its range with a crowd above the onset
- **THEN** the fade `ρ_on / ρ` on each particle is unchanged, and the attraction it multiplies is
  attenuated by crowding as before

#### Scenario: The onset follows the world's size and keeps a contact floor

- **WHEN** the particle count or the interaction radius changes and a world settles
- **THEN** the onset is the larger of `x_on` times the uniform crowd density and the crowd density of
  a hexagonal lattice at the pair law's rest spacing, so a single contact in a sparse world does not
  pass it

### Requirement: The onset ratio is picked by ear and the floor derived

`src/world/config_ranges.nim` SHALL hold the onset ratio `x_on` and the step limit's bound `θ`. Neither SHALL
change with any live value.
- `x_on` SHALL be 6.3 (`CROWD_ONSET_RATIO`), picked by ear, in units of the uniform crowd density, and
  SHALL state so beside itself. No run sets it. The onset reporting arm checks it: it prints whether
  6.3 lies below every one-species self-attracting settle and above every four-species settle whose
  species each attract only themselves, on the native binned oracle at `MAX_PARTICLES`, radius 50 and
  the polynomial force model, with no coupling but the species force, and states that other particle
  counts, radii, species counts and the exponential model are unchecked. The densest particles of
  dense mixed-matrix settles MAY lie above it and be faded.
- The floor SHALL be the crowd density of a hexagonal lattice at the pair law's rest spacing for an
  attracting pair at `MATRIX_MAX_VALUE`. A pure function in `src/core/balance_core.nim`
  (`contactFloorDensity`) SHALL compute it from the live pair-law shape.
- The step limit's bound `θ` (`PRESSURE_STEP_BOUND`) SHALL be 2: half the symplectic bound of 4 at
  retention 1, leaving a factor of 2 of margin.
- Pure functions in `src/core/balance_core.nim` SHALL compute the uniform crowd density and the floor each
  frame, and the frame SHALL write their maximum as one uniform, `crowdOnset`. `x_on` does not cross to
  the shader: `max(x_on · ρ̄, ρ_floor)` is the shape the fade reads an onset in, and one value carries
  it.

Enforced by: `tests/test_balance_core.nim` suite "The Onset Follows The World And Keeps A Contact
Floor" holds the floor and the onset functions (test-held). `tests/test_sim_registry.nim` suite "The
Crowd Onset Comes From The Density Functions" checks `sim_registry.crowdOnset` against the two
`balance_core` functions on a world where the mean dominates and one where the floor does, and reads
`src/runtime/webgpu_compute.nim`'s assignment to the onset slot for a call to that producer (test-held). The
reporting arm "The Onset Arm's Calibration Readings", run by `just calibrate-balance` and asserting
nothing, prints the settles `x_on` separates. That `CROWD_ONSET_RATIO` states beside itself that it is
picked by ear is **agent-checkable**: read its comment. That the recipe reruns when the onset or the pair law
changes is **unenforced**, the standing condition of the recipe's tier.

#### Scenario: A dense world takes the mean, a sparse world the floor

- **WHEN** the onset is composed for a world where `x_on · ρ̄` exceeds the contact floor, and for one
  where it does not
- **THEN** the first reads `x_on · ρ̄` and the second reads the floor, and the onset stays positive in
  the sparsest world the ranges allow

### Requirement: The step cannot overshoot at any frame factor

For every frame-factor schedule the app produces — sustained, jittered, and held frames past the 0.05 s
cap — a world at 16 000 and 128 000 particles at shipped friction SHALL settle no warmer per reference
frame than at frame factor 1. The step limit (`coupling-contract`) SHALL hold this by construction: it
scales the species pair force alone by `s_D`, a function of the substep's clock and the particle's
summed species pair stiffness `D`: `s_D = 1` unless `2 · ff · h · D > B`, and `B / (2 · ff · h · D)`
otherwise, with `h` the force gain, `B = θ · ρ + B∞ · (1 − ρ / r)` (`stepLimit` and `longStepB` in
`src/core/physics_core.nim`, mirrored in `web/shaders/src/integrate.wgsl`), `ρ` the substep's retention and `r`
its per-reference-frame retention, and `B∞` = `LONG_STEP_BOUND`. At frame factor 1 and no friction, `s_D`
is `θ / (2D)` past the bound. The limit holds the characteristic of a contact mode of relative
stiffness `2D` with both roots inside the unit circle at every frame factor, retention and `D`, and
strictly inside it under friction. No substep count and no recorded stability limit SHALL be needed for it.

**Open finding: friction 0 above frame factor 1 is held to no criterion.** The arm that held it against
the stiffness-zero world went with the world pressure. The 6–7× hot tail it last read at ff 30 (p50
0.00015, p99 0.20–0.24) was taken with the pressure acting, and the species-only world at `FRICTION_MIN`
has no reading. The untested hypothesis is that particles free of every crowd run as a species-only gas does at
friction 0 and ff 30, which no suite reads.

Enforced by: `tests/test_balance_core.nim` suite "Every Frame Factor Settles No Warmer" (G1), under the
`just calibrate-balance` recipe, on 16 000 and 128 000 particles, radius 50 and 150. Two arms hold: A,
sustained schedules at shipped friction; D, unsteady schedules (uniform and alternating jitter, and
held frames with single ff-30 steps). `tests/test_physics.nim` suite "The Resized Limit Keeps Every
Contact Mode Decaying" holds the characteristic's roots inside the unit circle over a grid of frame
factors, retentions and `D`, and suite "The Step Limit" holds that `2·ff·s·D` never passes the bound
(test-held). Suite "The Step Limit At Frame Factor 1 Is The Landed Bound" holds the limit at frame
factor 1, suite "A Species Pair's Restoring Slope Is Its Radial Derivative" holds `D`'s per-pair slope
against a central difference, and suite "A Limited Step Leaves The Carried Velocity" holds that carried
velocity passes unscaled (test-held). `tests/test_balance_core.nim` suites "The Species-Only World Stays Settled At Every Frame
Factor" and "The Fluid Stays Settled At Every Frame Factor" hold the speed per reference frame at large
frame factors (mean speed at ff 10 and 30; p99.9 speed at ff 12 and 30, at the fluid's ceilings) within
a bound of ff 1's at matched world time (held by the `just calibrate-balance` recipe). The bound is a
test tolerance. It SHALL be derived from the arithmetic of what each suite compares, written beside
it in each suite: friction per reference frame, the step limit, the statistic's sampling at the
suite's particle count, and f32 rounding. Neither a run's spread nor a value picked by ear sets it.
The factor 3 on disk is not yet derived.

#### Scenario: A species-only world at a large frame factor

- **WHEN** a species-only world of 2 000 particles runs at shipped friction to reference frame 8 250 at
  frame factors 1, 10 and 30
- **THEN** the mean speed per reference frame at 10 and 30 is within the derived bound of that at 1

#### Scenario: A stiff contact at every frame factor

- **WHEN** a particle's summed species restoring slope is anywhere from 1e-4 to 100, at retention 0.5
  to 1 and frame factor 0.05 to 30
- **THEN** the limited step's contact mode decays

#### Scenario: A sustained frame factor of 30 settles no warmer than frame factor 1

- **WHEN** a self-attracting world at 128 000 particles runs at a fixed frame factor of 30 for 900
  steps at shipped friction
- **THEN** its late-window motion per reference frame is at most that of the same world at frame
  factor 1

#### Scenario: A jittered frame factor settles no warmer than frame factor 1

- **WHEN** the frame factor is drawn per step from 8 to 16, or alternates 10 and 13
- **THEN** the world's late-window motion per reference frame is at most that of frame factor 1

#### Scenario: A held frame past the 0.05 s cap settles no warmer than the shipped schedule

- **WHEN** a world runs frame factor 0.42 with single frame-factor-30 steps at frames 300, 500 and 700
- **THEN** its late-window motion per reference frame is at most that of the fixed 0.42 schedule

### Requirement: A compressed crowd stays local

Under a hold by the bodies stacked up to `MAX_BODIES` aligned shells at the bound `parametric-bodies`
states, crowds beyond the bodies' reach SHALL keep the motion they have with no body acting. The same
SHALL hold with long range, scent and the mouse also at strength 1. A held crowd MAY compress past the
onset while held, and MAY cost the neighbour sweep more while held. No crowd-density or cost ceiling
SHALL be imposed: the fade thins attraction and bounds no density. The neighbour sweep's allotment SHALL bound
the cost of a settled world at `MAX_PARTICLES`. That allotment is picked by ear and states so beside
itself. The settled 128 000-particle headroom at the shipped radius checks it; held and dense
configurations do not.

Enforced by: `tests/test_balance_core.nim` suite "A Compressed Crowd Stays Local" (held by the `just
calibrate-balance` recipe, run at change time). It steps a binned oracle world at 128 000 particles and
radius 50 on the gate seeds against a no-body control, and compares three-seed means. The oracle world
models bodies alone. So no suite enforces the hold with long range, scent and the mouse at strength 1 as
well; that hold is **unenforced**. The 128 000-particle hold with long range at 1 is **agent-checkable**
in-app. An agent raises Long Range to 1 over a settled world at 128 000 particles with Force Strength at
0, and reads that the frame time stays under the allotment. Nothing bounds that crowd's density.

#### Scenario: A hold does not heat the far world

- **WHEN** the stacked bodies hold
- **THEN** the mean speed of particles beyond the bodies' reach exceeds a run with no body by no more
  than `FAR_SPEED_MARGIN`, a test tolerance that SHALL be derived from what the suite compares: the
  body force ending at twice the band, the far crowd's sampling, and f32 rounding. The 0.0734 on disk
  is not yet derived

#### Scenario: A dense configuration keeps its settle

- **WHEN** a world at `MAX_PARTICLES` and the largest interaction radius settles with no coupling but
  the species force acting
- **THEN** the fade changes its settle only where a particle's crowd density passes the onset, and
  repulsion is unchanged

### Requirement: A compressed crowd relaxes when the compressor goes

Take a world of one self-attracting species at the matrix maximum, at 128 000 particles and the shipped
Force Strength, compressed by the stacked bodies at their ceilings. Within 900 frames of the bodies'
removal, its neighbourhood SHALL return to at most that of a fresh settle of the same seed: the ratio
`B` is 1. At Force Strength 0 nothing in the species force acts on the crowd, so it stays packed until
something else moves it.

Clumps of a mixed-matrix world that a hold merged below the onset MAY stay merged.

Enforced by: `tests/test_balance_core.nim` suite "Compression Is Not Remembered", under the `just
calibrate-balance` recipe. Per gate seed, it compares the weighted neighbour count 900 frames after
removal with a fresh settle's at the same frame count, and holds the mean ratio at most 1. The suite
has not run since 7933c07 removed the pressure. The pair law's repulsive core is the only candidate
mechanism, and the suite's next run decides whether it holds; a failure is fixed in the mechanism. That
the recipe reruns on a change to the fade, the onset or the step limit is **unenforced**.

#### Scenario: A self-attracting clump spreads back

- **WHEN** a one-species world at the matrix maximum is compressed by the stacked bodies at their
  ceilings, and the bodies are removed
- **THEN** its mean after-over-fresh neighbour ratio 900 frames later is at most 1

#### Scenario: A packed crowd at Force Strength 0 stays packed

- **WHEN** Force Strength is 0 and the bodies that packed a crowd are removed
- **THEN** the crowd keeps its density until something else moves it
