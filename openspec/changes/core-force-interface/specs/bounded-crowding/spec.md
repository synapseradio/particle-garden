## MODIFIED Requirements

### Requirement: Local density attenuates attraction

Every attractive force contribution SHALL be scaled by `1 / (1 + strength * log(1 + density))`,
where `density` is the receiving particle's smoothed, species-blind crowd density — a dedicated
channel that counts every neighbour, accumulated beside the same-species colony density
(`web/shaders/src/forces.wgsl`, the crowd word of the five-word crowd buffer — crowd density,
stiffness fine, stiffness coarse, species velocity x and y (`coupling-contract`) — in the neighbour
loop) and smoothed onto the
particle exactly as the colony channel is (`web/shaders/src/integrate.wgsl`,
`p.crowdDensity`) — and `strength` is the crowding strength parameter. The colony channel stays
same-species and feeds the renderer; the two signals are not interchangeable.

The term applies to attractive contributions only, in both force models: the polynomial attraction
envelope (`polynomialForce`, `src/core/physics_core.nim`, and the attraction bump in
`polynomialPairLaw`, `web/shaders/src/forces.wgsl`) and the exponential attraction term (`exponentialForce`,
`src/core/physics_core.nim`, mirroring the same-named function in `web/shaders/src/forces.wgsl`).
Repulsive contributions are untouched at every density — the short-range zone, and attraction-zone
contributions whose matrix entry is negative. Attenuating a repulsive term would partly cancel the
repulsion that keeps particles apart.

Crowding is a texture control. It shapes how tightly colonies pack and bounds no compression. Past the
crowd onset a particle's attraction also fades by `min(1, ρ_on / ρ)`, which multiplies this factor and
ignores the crowding strength (`crowd-onset`, "Attraction fades past the crowd onset"). Crowding
shapes only the species force, so its slider dims
while Force Strength is 0 (`dormantWhen = "forceOff"` on the `crowdingStrength` descriptor, `src/control/param_descriptor.nim`), under
`coupling-contract`, "A coupling's controls dim with its strength".

The oracle for the term lives in `src/core/physics_core.nim` (`crowdingAttenuation` and
`calculateAttenuatedForce`) and the WGSL mirrors it. The properties below are native
tests in `tests/test_physics.nim`, suite "Crowding Attenuation" (test-held). That the
onset fade is a function of density and onset alone, with no crowding strength in it, is held by
`tests/test_physics.nim` suite "Attraction Fades Past The Onset" (test-held). That moving the
crowding strength across its range leaves the fade on a crowd above the onset unchanged is held by
`tests/test_physics.nim` suite "Crowding Leaves The Onset Fade Alone" (test-held once written; it
goes red against a fade that multiplies by `1 + crowding`). That `forces.wgsl` carries the oracle's expression is **unenforced**, the
standing condition of `physics_core`'s mirror.

#### Scenario: An isolated particle feels the unattenuated force

- **WHEN** a particle's local density is zero
- **THEN** its forces are identical to the unattenuated force at every crowding strength, because
  `log(1 + 0) = 0`

#### Scenario: Strength zero is exactly the unattenuated force law

- **WHEN** crowding strength is zero
- **THEN** every force at every density equals the unattenuated oracle, so any regression is
  bisectable to one number

#### Scenario: A schema-version-1 preset keeps the unattenuated force law

- **WHEN** a preset written under schema version 1 is applied
- **THEN** its crowding strength decodes to exactly zero through the v1 branch of the versioned
  decode (`migrate` in `src/world/preset.nim`), never to the shipped default, so no saved world gains a term
  it was not saved with (`tests/test_preset.nim`, "a preset saved before this change applies with
  crowding strength zero")

#### Scenario: Crowding is never rewarded

- **WHEN** density rises with everything else held fixed
- **THEN** attenuated attraction never rises

#### Scenario: Repulsion survives the crowd

- **WHEN** a pair sits in the repulsion zone, or its matrix entry is negative, at any density
- **THEN** the force contribution is unattenuated

#### Scenario: The term commutes with force strength

- **WHEN** the attenuated attraction is evaluated at force strength `k`
- **THEN** it equals `k` times the attenuated attraction at force strength 1 — the attenuation is a
  fraction of whatever attraction survives the species coupling's strength and gain, never an
  absolute force, so its meaning does not drift across the force-strength range

#### Scenario: Crowding leaves the onset fade alone

- **WHEN** crowding strength moves across its range with a crowd above the onset
- **THEN** the fade `ρ_on / ρ` on each particle is unchanged

## ADDED Requirements

### Requirement: Crowding ships off, and its ceiling is a look choice

The shipped crowding strength default SHALL be `0.0` (`initSimulationState` in `src/world/simulation_state.nim`,
mirrored in `defaultSettings` in `src/world/preset.nim`), so a fresh world runs the force law that every other default
was chosen against. `CROWDING_STRENGTH_MIN` SHALL be exactly zero, so that force law stays reachable
from the slider (`src/world/config_ranges.nim`, with the static assertion `CROWDING_STRENGTH_MIN == 0.0`).

`CROWDING_STRENGTH_MAX = 2.0` is a look choice, picked by ear in play, and states so beside itself
(the comment on `CROWDING_STRENGTH_MAX` in `src/world/config_ranges.nim`). Crowding bounds no compression, so no stability or collapse bound sets
it and no calibration run measures it.

That the ceiling reads as intended is **agent-checkable**: an agent runs `./main --serve`, sets crowding
strength to the ceiling in a single-species world, and reads whether colonies still hold form.

#### Scenario: A fresh world carries no crowding

- **WHEN** the app starts with no preset applied
- **THEN** crowding strength is zero and every force equals the unattenuated oracle

#### Scenario: The unattenuated force law stays reachable

- **WHEN** the crowding range is narrowed
- **THEN** the static assertion in `src/world/config_ranges.nim` fails the build unless the floor stays
  exactly zero

## REMOVED Requirements

### Requirement: Crowding ships off, and its ceiling is a working bound

**Reason**: The ceiling is a look choice, not a bound derived from a calibration run. Crowding bounds no compression, so no stability or collapse bound sets it.

**Migration**: The default 0.0, the exact-zero floor and the ceiling's look-choice record move to "Crowding ships off, and its ceiling is a look choice". The scenario "The attraction bounds move after a calibration" is deleted with it.

### Requirement: A density ceiling exists and is computed

**Reason**: The ceiling was crowding's claim to bound collapse, and crowding no longer bounds
collapse. Nothing does: past the crowd onset attraction fades, and only the pair law's repulsive
core pushes a packed crowd apart. The ceiling also covered only what attraction concentrates, leaving out the long range, the
bodies, the mouse and the blast, the compressors that collapse the world. A finite ceiling that exists
only at non-zero crowding and only against one compressor bounds nothing the world relies on.

**Migration**: Crowding's texture role stays here. The fade past the onset moves to `crowd-onset`:
"Attraction fades past the crowd onset" and "A compressed crowd stays local". The neighbour sweep's
cost under compression is stated there, with no ceiling on it. `densityCeiling`,
`crowdingBalance` and `packingSeparation` (`src/core/physics_core.nim`), the scope block above
them, and `tests/test_physics.nim` suite "The Density Ceiling" are deleted
with this requirement. `CROWD_PACKING_CONSTANT` (`src/core/physics_core.nim`) is the hexagonal-lattice
conversion from a separation to the crowd-density signal. That is the relation the crowd onset's
contact floor computes (`crowd-onset`, "The onset ratio is picked by ear and the floor derived"), so it
moves to that floor's function in `src/core/balance_core.nim` rather than being deleted. The floor SHALL read it as it stands.
