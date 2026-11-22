## RENAMED Requirements

- FROM: `### Requirement: Thresholds are calibrated against named controls`
- TO: `### Requirement: Thresholds are picked against named controls`

## MODIFIED Requirements

### Requirement: Every visible control is probed or exempted, with nothing in between

Every parameter descriptor SHALL name either a response probe — a pure function returning a scalar
observable the parameter moves — or a written exemption, and a native test SHALL assert the union of
the two covers the descriptor table exactly.

Probes are drawn from the reference-oracle family, which mirrors WGSL math in pure Nim for the native
suite. A probe therefore measures the mirror, not the pixels; that limit is inherent to the family and
is not claimed away.

Enforced by `tests/test_response_probe.nim`, suite `Every Descriptor Is Probed Or Exempted`: every
descriptor carries one of the two and never both, every carried probe id resolves in
`probeRegistry()`, every registered probe is carried by some descriptor, and the exempt set is pinned
to exactly `particleCount`, `speciesCount`, and `longRangeGridIndex`, each with the reason it carries
in `src/control/param_descriptor.nim`.

`sphSubsteps` leaves that set here, because the control it named is gone: the integrator derives the
substep count per frame from the couplings that act, so there is no descriptor left to exempt. The
`longRangeGridIndex` exemption was already in force and went unrecorded; its two positions name a
solve resolution rather than a quantity a sweep can travel.

#### Scenario: A new control cannot arrive unprobed
- **WHEN** a descriptor is added with neither a probe id nor an exemption
- **THEN** `just test` fails naming that descriptor

#### Scenario: An exemption states its reason
- **WHEN** a descriptor is exempted
- **THEN** the exemption carries a written reason, and the pinned exempt set turns a fourth exemption
  into a red test rather than a default anyone drifts into

### Requirement: Thresholds are picked against named controls

The four thresholds — `RESPONSE_EPSILON`, `SPAN_MIN`, `LIVE_FRACTION_MIN`, and `CLIFF_MAX` — SHALL be
picked by ear inside the gap between a named must-pass set and a named must-fail set, and SHALL state
so beside the constants in `src/control/response_probe.nim`. A sweep of the whole descriptor table
checks where each sits and sets none of them. Three of the four sit inside that gap;
`RESPONSE_EPSILON` stands at its provisional value because neither anchor set separates on it, so the
sweep shows no edge for it to sit against.

The must-pass set is `friction`, `rdFieldForce`, `exposure`, `contrast`, and `sphViscosity`, declared
as `MustPass` in `tests/test_response_probe.nim`. `rdFieldForce`, the scent strength, is live across
its whole range by the math it feeds: under `coupling-contract`, "A strength of 1 is a coupling's
full effect", its impulse is linear in the slider from 0 to its full effect. It measured
span 1.0000, live 1.000 and cliff 0.004 on the default slice in the pre-calibration table
(the `rdFieldForce` row of `PreCalibrationTable` in `tests/test_response_probe.nim`),
and it sits at neither edge of any threshold, so no threshold moves with it. The must-fail anchor is
`rdFeed` and `rdKill`, which must fail on the default slice and pass on their joint group's slices,
pinning both that their deadness is two-dimensional geometry and that the joint remedy repairs it.
`trailLength` and `glowIntensity` belong to neither set: the sweep measured both live end to end —
trail persistence is linear in the slider by construction of the shipped mapping
(`trail_core.persistenceReferenceFrames` records the collapse to a straight line), and glow keeps growing at
every step under its display clamp — so their predicted remedies never fired, and the anchor set holds
two-dimensional deadness without them.

The measured table before the remedies is frozen as `PreCalibrationTable` in
`tests/test_response_probe.nim`, and `legibilityReportMarkdown` emits the table under the shipped thresholds beside it
into `docs/records/control-legibility-report.md`.

Where no gap separates the sets, the probe is defective and is fixed. The thresholds are never
loosened to turn the table green.

#### Scenario: A control known to be live passes
- **WHEN** the sweep runs against the shipped thresholds
- **THEN** every must-pass control satisfies span, live fraction, and cliff

#### Scenario: A control known to be dead over most of its default slice fails
- **WHEN** the sweep runs before any remedy is applied
- **THEN** every must-fail control violates at least one metric on its default slice, and the frozen
  pre-calibration table records which

#### Scenario: The joint remedy is pinned by the same anchor
- **WHEN** the sweep runs with the feed/kill joint group declared
- **THEN** `rdFeed` and `rdKill` satisfy slice liveness on the slices through every named point
