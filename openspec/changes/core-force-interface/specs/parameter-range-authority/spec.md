## ADDED Requirements

### Requirement: A bound is arithmetic or picked by ear, and says which

Every bound not set by a natural unit SHALL be set either by arithmetic on other constants in code or
by ear in play, and the comment beside it SHALL state which. A derived bound names the arithmetic, and
where the arithmetic can be written as a static assertion, the build holds it. A picked bound states
that it is picked by ear. No bound takes its value from a calibration run or an in-app reading. A
native test MAY check a bound, and a failing check is fixed in the mechanism or the picked value, never
by adopting the test's reading as the bound. This holds for each coupling's full effect `F_c`
(`coupling-contract`), the deposit's full effect `RD_DEPOSIT_MAX`, and the stiffness ceiling's
coefficient (`sph-scale`).

The deposit's full effect has such a check: `tests/test_field_core.nim` suite "Reaction-Diffusion
Ignition" sweeps all four feed/kill corners at deposit strength 1 and asserts the field stays finite
and bounded.

Enforced by: the deposit check is test-held. That each bound's comment states its arithmetic or that it
is picked by ear is **agent-checkable**: read the diff for every bound in `src/world/config_ranges.nim` and
its `*_core.nim` sources. No mechanism rejects a bound that arrives without that statement.

#### Scenario: A checked bound is raised past its check

- **WHEN** the deposit's gain at strength 1 is raised past the point where the weakest feed/kill
  corner floods
- **THEN** `just test` fails at the deposit sweep

#### Scenario: A new bound states its source

- **WHEN** a bound is introduced
- **THEN** review requires its comment to name the arithmetic that sets it, or to state that it is
  picked by ear

### Requirement: Every coupling strength ranges from 0 to 1

The six coupling strengths SHALL each have the range `[0, 1]` in `src/world/config_ranges.nim`: Force
Strength, Fluid, Secretion Rate (`rdDeposit`), Scent-following (`rdFieldForce`), Bodies and Long
Range. What a strength of 1 means, and how the gain behind it is set, belongs to `coupling-contract`
("A strength of 1 is a coupling's full effect"). This requirement holds only the range.
No coupling SHALL widen its range to reach a stronger effect: a stronger full effect is a change to the
arithmetic that sets `F_c`, never a maximum above 1. Crowding strength is not a coupling strength and is
outside this rule (`bounded-crowding`).

Enforced by: the coupling loop in the static block of `src/world/config_ranges.nim`
(the `strengthFloor` loop). It already holds each coupling strength's floor at exactly 0, and
it SHALL hold each ceiling at exactly 1 (build-asserted). `tests/test_param_descriptor.nim` suite
"Descriptors Agree With The Range Authority" holds each strength descriptor's bounds to those
constants (test-held).

#### Scenario: A coupling ceiling is raised past one

- **WHEN** any of the six coupling strength maxima is set to a value other than 1
- **THEN** the build fails at the coupling loop in `src/world/config_ranges.nim`

#### Scenario: Every coupling strength reads on one scale

- **WHEN** the panel is served the six coupling strength descriptors
- **THEN** each runs from 0 to 1

## MODIFIED Requirements

### Requirement: One definition site for every player-facing bound

`src/world/config_ranges.nim` SHALL be the sole definition site for the bounds of every player-facing
tunable. No consumer SHALL restate a bound as a literal. The descriptor table
(`src/control/param_descriptor.nim`) reads the constants, and the preset schema imports and re-exports
the same module (`import config_ranges` and `export config_ranges` in `src/world/preset.nim`) so that preset clamping and slider travel cannot
diverge. Bounds with no slider behind them, the force-model index and palette RGB channels, are
defined in `src/world/preset.nim` (`FORCE_MODEL_MIN`/`MAX`, `PALETTE_CHANNEL_MIN`/`MAX`) rather than in the range authority, because nothing in the
descriptor table presents them.

The tunable inventory SHALL be closed: exactly one descriptor per id, over a fixed id set. Bounds
that originate in another module are aliased rather than copied. The particle and species ceilings
come from `memory_layout` (`PARTICLE_COUNT_MAX`, `SPECIES_COUNT_MAX`), and the bodies bounds from `body_core`
(the `BODY_*_MIN`/`MAX` aliases of `body_core`'s floors and ceilings). The substep count has no descriptor and no player-facing bound: the
integrator derives it (`coupling-contract`, "The integrator owns the substep count"). The field has
no visual control and so no colormap or field-opacity bound.

Enforced by: `tests/test_param_descriptor.nim` suite "Descriptors Agree With The Range Authority",
which pins each descriptor bound to its `config_ranges` constant, and suite "Descriptor Table Covers
The Full Tunable Inventory", which pins the id set, without `sphSubsteps` or `fieldOpacity`, and
rejects duplicates (test-held). The static block in `src/world/preset.nim` (`MAX_SPECIES == SPECIES_COUNT_MAX`) asserts statically that the preset array
sizing and the species ceiling agree (build-asserted).

#### Scenario: A bound changes in the authority

- **WHEN** a constant in `config_ranges.nim` changes
- **THEN** the slider range, the preset clamp bound, and the value the control panel is served all
  change with it, because each reads that constant rather than a copy

#### Scenario: A descriptor bound stops matching its constant

- **WHEN** a descriptor is edited to carry a literal bound instead of its `config_ranges` constant
- **THEN** `just test` fails at the descriptor-to-authority comparison naming that parameter

#### Scenario: A substep slider returns

- **WHEN** a descriptor with the id `sphSubsteps` is added
- **THEN** `just test` fails at the id-set check

### Requirement: Ranges are non-empty and defaults lie inside them

Every range MUST satisfy `MIN < MAX`, and every default MUST lie within the range it is the default
of. An inverted range makes clamping invert; an out-of-range default ships a control whose opening
position it cannot reach.

Both properties are enforced twice, at different strengths. Static assertions in the static block of
`src/world/config_ranges.nim` reject an inverted range at compile time for every range that block names.
They also reject an out-of-range default for every default that originates in a reference-oracle
module (`field_core`, `bloom_core`), and for the bodies defaults. Every range, statically asserted or not, is also covered natively by
`tests/test_param_descriptor.nim` suite "Every Descriptor Is Internally Coherent", which checks
non-emptiness and default-in-range for every descriptor.

#### Scenario: A range is edited into an inverted state

- **WHEN** a statically asserted range is edited so that its minimum exceeds its maximum
- **THEN** `just happen` fails at the `config_ranges.nim` static block rather than producing a build

#### Scenario: A default is moved outside its range

- **WHEN** a default in a reference-oracle module moves outside the range it is the default of
- **THEN** the compile fails at the default-in-range assertion in `config_ranges.nim`

#### Scenario: A range with no static assertion inverts

- **WHEN** a range carrying no static assertion is edited into an inverted state
- **THEN** `just test` fails at the descriptor coherence check


### Requirement: Defaults come from the typed state records

The descriptor table SHALL take every default from the authority that already holds it, never from a
literal: simulation defaults from `initSimulationState()`, render defaults from `initRenderState()`,
and the two palette defaults from `palette.nim`'s `DEFAULT_SATURATION` / `DEFAULT_LIGHTNESS`
(the palette saturation and lightness descriptors in `src/control/param_descriptor.nim`). Those state records in turn draw the
reaction-diffusion and bloom defaults from the reference-oracle modules
(`initSimulationState` reads `field_core`'s `RD_DEFAULT_*`, `initRenderState` reads `bloom_core`'s `BLOOM_DEFAULT_*`), so one value
serves as the simulation's starting state, the slider's reset target, and the preset schema's
fallback. The render state carries no field-visualization default, because the field has no visual
control.

Enforced by: `tests/test_param_descriptor.nim` suite "Descriptors Agree With The Default Authority",
which compares every descriptor default against the state record field it must equal (test-held).

#### Scenario: A default changes in the state record

- **WHEN** a field default in `initSimulationState` or `initRenderState` changes
- **THEN** the descriptor default the control panel is served changes with it, with no second edit

#### Scenario: A descriptor default is hardcoded

- **WHEN** a descriptor is given a literal default that differs from its state record
- **THEN** `just test` fails at the default-authority comparison

### Requirement: A bound may derive from other parameters

A derived bound SHALL be represented as three separated parts — envelope, ceiling, and effect-time
clamp — and which bounds may derive at all follows one rule, stated here so the next derived bound
does not relitigate it: a bound that is an exact structural fact of the discretisation folds into
the parameterisation and becomes unrepresentable (the SPH radius fraction is that kind); a bound
that rests on a value picked by ear stays a named clamp and never redefines the value it bounds
(the stiffness ceiling is that kind — re-parameterising stiffness as a fraction of a ceiling built on
a picked coefficient would silently rescale every saved preset each time the coefficient is re-picked).

- **Envelope.** The `config_ranges.nim` constants own everything static: the declared descriptor
  range, the preset schema clamps, curve domains, and the build-time assertions. Derivation changes
  none of it.
- **Ceiling.** A pure function registered under a `ParamCeilingId`, cited by the descriptor through a
  bound variant — `bConstant` or `bDerived(ceilingId)`. `evaluateCeiling` covers the enum exhaustively,
  so an unregistered ceiling does not compile.
- **Effect-time clamp.** The effective value is `min(stored, ceiling(live config))`, applied at the
  CONFIG-mirror write and never at store time. The stored value is never destroyed: shrink a
  ceiling input and the effective value drops; restore it and the stored value returns, with no
  hysteresis — the same non-destructive clamp the particle budget already codified.

Presets clamp against the envelope at load, and the ceiling applies when the value takes effect, which
honours a preset as intent whatever fluid it lands in. The labelled notches of a `bDerived` parameter
MUST sit below the minimum ceiling over the deriving inputs' whole box. The live ceiling reaches the
panel on the existing stats push in `src/api/web_api.nim`, never a second channel; the slider renders the
envelope with the region above the live ceiling drawn dormant, carrying the reason, and that region is
inert by construction.

The stiffness ceiling is the one shipped derived bound: `sphStiffness` cites `pcStableStiffness`,
whose function and picked coefficient belong to the SPH capability. No ceiling SHALL take the substep count
as an input. The integrator derives that count, and the fluid declares the count its live stiffness
needs (`coupling-contract`, "The integrator owns the substep count"). The stiffness ceiling is
therefore the stiffness the fluid holds at `SUBSTEPS_MAX`, and its deriving inputs are the
interaction radius, the radius fraction and the time scale. The effect-time clamp above is the one
the integrator applies when the fluid's request passes `SUBSTEPS_MAX`.

A limit of the integrator SHALL NOT enter a range as a derived floor. The body band's floor SHALL NOT
read `MAX_VELOCITY_MAX`, its mirror `BODY_PARTICLE_SPEED_CEILING`, the frame cap or the time-scale
ceiling (as the removed `BODY_LARGEST_SUBSTEP_DT`, `BODY_LARGEST_FRAME_FACTOR` and `BODY_BAND_FLOOR` in `body_core` did). The band is a length the bodies' declaration
states it resolves, and the integrator's travel bound holds a particle inside it by raising the
substep count (`coupling-contract`, "No coupling's range reads another coupling's ceiling"). The
floor SHALL stay strictly positive (`BODY_BAND_MIN` in `src/world/config_ranges.nim`); its value SHALL be the stated
25.0 every saved band was clamped against, so no preset moves. When the travel count passes `SUBSTEPS_MAX`, the effect-time clamp SHALL lower the effective Max
Velocity to the speed that `SUBSTEPS_MAX` substeps hold inside the travel bound; the stored Max
Velocity and its handle stay where the player set them (`coupling-contract`, "The integrator owns the
substep count").

Enforced by: `tests/test_param_descriptor.nim`, suite `A Derived Bound Cites A Registered Ceiling`.
Every `bDerived` descriptor evaluates to a positive ceiling at or below its declared maximum over every
corner of the input box, which has no substep axis, and carries a written reason. `minimumCeiling` is
checked to be the corner it claims. Every notch of a `bDerived` parameter sits below that minimum. A
fluid that cannot hold the stored stiffness is asserted to run at the ceiling with the stored value
intact (test-held). `tests/test_body_core.nim` suite "An Enclosing Body Cannot Be Tunnelled" holds
that a particle at the live Max Velocity lands inside a band at its floor on the substep that carries
it across, at the substep count the integrator's function returns (test-held). That the band floor's
expression names no velocity, frame or time-scale constant is **unenforced**, closed by the lint
`coupling-contract` names.

#### Scenario: An input to the ceiling moves

- **WHEN** a parameter that a derived ceiling reads changes
- **THEN** the effective value recomputes at the CONFIG mirror in the same tick, the stored value is
  untouched, and restoring the input restores the stored value's full effect

#### Scenario: The stored value outlives the ceiling

- **WHEN** a stored value sits above the live ceiling
- **THEN** the simulation runs at the ceiling, the slider shows the excess as dormant with the
  reason, and no write path rewrites the stored value

#### Scenario: A preset lands in a weak fluid

- **WHEN** a preset carries a stiffness above what its own interaction radius, radius fraction and
  time scale support at `SUBSTEPS_MAX`
- **THEN** the stored stiffness applies intact and the effective stiffness is the derived ceiling —
  the preset round-trips unchanged

#### Scenario: A notch strands in the dormant region

- **WHEN** a `bDerived` parameter's notch value exceeds the minimum ceiling over its input box
- **THEN** the notch sweep fails natively rather than shipping a label the fluid cannot honour

#### Scenario: Raising the speed ceiling leaves the band floor alone

- **WHEN** `MAX_VELOCITY_MAX` rises
- **THEN** `BODY_BAND_MIN` is unchanged, and the substep count at the live Max Velocity rises instead

### Requirement: A range or step changed for legibility records the measurement that justified it

Every range bound or precision changed in response to a legibility metric SHALL carry, beside the
constant, the metric that failed and the measured values before and after.

The bound itself stays arithmetic or picked by ear ("A bound is arithmetic or picked by ear, and says
which"). The metric's readings record why the bound moved, not what sets it.

**agent-checkable.** No mechanism rejects a bound or precision change arriving without its
measurement. The procedure that detects a violation: read the diff for every changed constant in
`src/world/config_ranges.nim` and every changed `precision` in `src/control/param_descriptor.nim`, and for
each one confirm the comment beside it names the metric, the value before, and the value after; a
changed constant whose comment is unchanged or absent is the violation. An automated gate would need
the failing metric recorded in machine-readable form beside the constant, checked against the sweep's
own output.

#### Scenario: A bound moves with its evidence
- **WHEN** a range bound changes to remove dead travel
- **THEN** the comment beside it names the metric, the parameter's value before, and its value after

#### Scenario: A precision change records its cliff
- **WHEN** a precision rises to shrink a step
- **THEN** the comment beside it records the cliff measurement that required it

## REMOVED Requirements

### Requirement: A bound derived from a measurement records that measurement beside it

**Reason**: No bound takes its value from a measurement. Each is arithmetic on code or picked by ear,
and a native test checks a bound without setting it.

**Migration**: "A bound is arithmetic or picked by ear, and says which" replaces it. Comments that
record a measured value, its conditions and a margin beside a bound are rewritten to state the
arithmetic or that the value is picked by ear. The deposit sweep in `tests/test_field_core.nim` stays
as a check.
