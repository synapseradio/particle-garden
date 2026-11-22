## RENAMED Requirements

- FROM: `### Requirement: The fraction ships at the whole interaction radius`
- TO: `### Requirement: The fluid's shipped character is a set of look choices`

## MODIFIED Requirements

### Requirement: The stiffness ceiling derives from the fluid's configuration

The stiffness the fluid honours SHALL be bounded by a pure function in `src/core/sph_core.nim`
(`stableStiffnessCeiling`). Its inputs are the smoothing radius in pixels (the fraction
times the interaction radius, multiplied by the caller the way `smoothingRadius` in `forces-sph.wgsl` is), a substep
count, and the effective timestep. The law is `SPH_STABILITY_COEFFICIENT * h * substeps / dt`,
linear in each factor and not the Courant square; the comment on `SPH_STABILITY_COEFFICIENT` records why this
integrator sheds both of the textbook's `1/h` factors. The ceiling is clamped against
`SPH_STIFFNESS_MAX`, which survives only as the absolute envelope and reaches the function as an
argument, because the range authority imports this module and hands its own constant to the function
it bounds. The ceiling bounds the value's effect and never redefines the stored value, which stays
absolute stiffness — the pressure gain (`taitPressure` and `flooredTaitPressure` in
`src/core/sph_core.nim`).

The substep count is not a player input. The integrator owns it (`coupling-contract`, "The integrator
owns the substep count"). The fluid's declaration SHALL state the substep count its live stiffness
needs: the smallest count at which the law holds the effective stored stiffness at the live smoothing
radius and the frame's timestep. That count SHALL read the delivered frame's timestep, which stability
answers to, so a long frame raises the count for that frame only. The served ceiling SHALL be the
law evaluated at `SUBSTEPS_MAX`, so its deriving inputs are the interaction radius, the radius
fraction and the time scale. When the stored stiffness asks for more than `SUBSTEPS_MAX`, the frame
runs `SUBSTEPS_MAX` and the effect-time clamp lowers the effective stiffness to that ceiling
(`parameter-range-authority`, "A bound may derive from other parameters"). The stored value, the
slider handle and the preset keep the stiffness the player set.

The served ceiling reads its timestep against a fixed reference frame
(`SPH_CEILING_REFERENCE_FRAME_SECONDS` in `src/core/sph_core.nim`), because a ceiling built from the
delivered frame would move every frame and shrink during a hitch.

The law's form, linear in `h`, substeps and `1/dt`, is argued from the integrator beside the
coefficient (`src/core/sph_core.nim`). No arithmetic sets the coefficient's value: `SPH_STABILITY_COEFFICIENT`
is picked by ear and SHALL state so beside itself. The native stability harness checks the ceiling it
gives and is not its source. The harness keeps its substep axis from 1 to `SUBSTEPS_MAX`, because the
integrator runs any count in that span for reasons of its own. The ceiling's dormant-region reason,
the Stiffness hint and the fluid help line SHALL name the ceiling's inputs, the interaction radius, the
radius fraction and the time scale, and SHALL NOT name a substep control.

Enforced by: `tests/test_sph_core.nim` suites "The Fluid Has A Measured Stability Boundary" and "The
Derived Stiffness Ceiling Holds Under The Measurement". They hold the derived ceiling
below the stability boundary the harness steps to, across the reachable input box, substeps included, so
re-running the suite re-checks the picked coefficient (test-held). A suite in `tests/test_sph_core.nim` holds the fluid's
declared count at every corner of the box: it is the smallest count whose ceiling holds the stiffness,
and at that count the harness comes to rest (test-held). `tests/test_sim_registry.nim` suite
"Substeps Follow The Tightest Coupling" holds the cap and the effect-time clamp (test-held). That
the reason, the hint and `docs/help/30-fluid.md` name the three inputs and no substep control is
**agent-checkable**: read the three strings against the ceiling's input list.

#### Scenario: Shrinking the radius lowers the ceiling

- **WHEN** the radius fraction falls with the time scale held fixed
- **THEN** the served stiffness ceiling falls, linearly in the fraction — the law
  recorded beside `SPH_STABILITY_COEFFICIENT` in `src/core/sph_core.nim`

#### Scenario: More substeps buy more stiffness

- **WHEN** the integrator runs more substeps with the fraction and the timestep held fixed
- **THEN** the law's ceiling rises, linearly in the substep count, under the same law, which
  is what the fluid's declared count spends

#### Scenario: A stiffer fluid asks for more substeps

- **WHEN** the stored stiffness rises with the fraction, the interaction radius and the timestep held
  fixed
- **THEN** the fluid's declared substep count never falls, and it rises at each stiffness the law at
  the current count can no longer hold

#### Scenario: A stiffness past the cap lowers the effect, not the stored value

- **WHEN** the stored stiffness needs more than `SUBSTEPS_MAX` substeps at the live radius and
  timestep
- **THEN** the frame runs `SUBSTEPS_MAX` substeps, the fluid runs at the ceiling the law gives at
  `SUBSTEPS_MAX`, and the stored stiffness is unchanged

#### Scenario: The ceiling cannot exceed the envelope

- **WHEN** the deriving inputs take any reachable combination
- **THEN** the derived ceiling is at most `SPH_STIFFNESS_MAX`, asserted by a native sweep over the
  whole input box, and the worst-case ceiling is recorded beside the radius-fraction floor that
  decides it (`SPH_RADIUS_FRACTION_MIN` in `src/world/config_ranges.nim`) — the floor every labelled stiffness notch must sit
  below, held by the notch sweep in `tests/test_param_descriptor.nim` (suite "Notches Mark Only
  Reachable Positions"), which goes red on the first notch that strands

### Requirement: The fluid's shipped character is a set of look choices

`SPH_XSPH_EPSILON`, `SPH_FORCE_SCALE`, the radius-fraction default and the `sphStiffness` default are
look choices, picked by ear in play, and each SHALL state so beside itself. No run sets them. The velocity
blend carries `SPH_XSPH_EPSILON` (`src/core/sph_core.nim`) beside the viscosity
(`velocitySmoothCoeff` in `web/shaders/src/forces-sph.wgsl`), so neighbours' velocities are averaged at every viscosity
setting, 0 included; the Viscosity help line SHALL state whether velocity smoothing acts at Viscosity 0.
The radius-fraction default stays 1.0.

The bound on the radius fraction's minimum is stated in `parameter-range-authority`, "The crowding
and scale ranges".

No saved world is rescaled by a change to the default. The fraction is carried in the preset schema
and clamped on decode like every schema field (`validateSettings` in `src/world/preset.nim`), and the v1 branch of
the versioned decode pins it to exactly `1.0` (`migrate` in `src/world/preset.nim`), because 1.0 is the kernel those
worlds ran when they were saved.

Enforced by: that each constant states beside itself that it is a look choice is **agent-checkable**:
read the comments beside `SPH_XSPH_EPSILON`, `SPH_FORCE_SCALE` and the fraction default. That a default
reads as intended in play is **agent-checkable**. An agent runs `./main --serve`, sets the fluid to 1
over a settled world at the shipped species defaults, and reads whether the species structure holds
against the fluid at 0. The preset parts are held by
`tests/test_preset.nim` suites "Preset Clamp Behavior Contract" and "A Legacy Preset Loads As The
World It Described" (test-held).

#### Scenario: A saved fluid world is reproducible

- **WHEN** a preset carrying a fraction is applied
- **THEN** the fraction it carries is restored and clamped like every schema field, so the world's
  fluid scale survives the round trip

#### Scenario: A schema-version-1 fluid world keeps its kernel

- **WHEN** a preset written under schema version 1 is applied
- **THEN** the fraction decodes to exactly `1.0`, never to the shipped default, so the world looks
  as it did when it was saved
