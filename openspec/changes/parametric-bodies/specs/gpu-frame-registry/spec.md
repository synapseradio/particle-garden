## ADDED Requirements

### Requirement: A coupling may dispatch over something that is neither particles nor field cells

A frame's dispatch sizes stay symbolic and the executor resolves each against the live world, and
that set SHALL be open to a coupling whose work is sized by neither the particle count nor the field
dimensions. A coupling owning a fixed-ceiling population of its own MAY dispatch a single workgroup
(`dsOne`) over it, and SHALL hold a static assertion that its ceiling does not exceed that pass's
workgroup size, since a single-workgroup dispatch silently drops everything past the workgroup's
width. The ceiling is a Nim constant and the buffer sized from it appears in `byteLengthFor`'s
exhaustive `case` (`src/webgpu_compute.nim`), so a buffer without a byte length is a compile
error.

Such a coupling composes exactly like every other: one strength on `WorldCouplings`, `acts` as the
only comparison (`acts` in `src/sim_registry.nim`), its passes coupling-owned and skipped at exactly
zero, and no combination named anywhere. Where a coupling contributes two passes that must run in
order — one filling an accumulator, one consuming it — they MAY share one compute pass node, whose
dispatches the executor encodes in sequence.

A coupling-owned pass that advances state of its own across frames is skippable at zero only while
that state is unobservable at zero. Where a later change makes such state observable by any route the
strength does not scale, the pass becomes world-intrinsic and the skip becomes a discontinuity.

Enforced by: `tests/test_sim_registry.nim`, which strips coupling-owned keys from every frame in
`tests/coupling_space.nim`'s `ALL_COUPLINGS` and asserts the intrinsic sequence remains, and
`tests/test_shader_manifest.nim`, which sweeps every world in `ALL_COUPLINGS` and checks the space's
size as a written count, `ALL_COUPLINGS.len == 64`. Build-asserted: the workgroup-ceiling assertion and
`byteLengthFor`'s exhaustive case.

#### Scenario: A per-body pass skips at exactly zero like any other

- **WHEN** a coupling dispatching over its own population has strength exactly zero
- **THEN** neither of its passes is dispatched and the rest of the frame is unchanged

#### Scenario: A ceiling past the workgroup width fails the build

- **WHEN** a coupling's population ceiling is raised above its single-workgroup pass's workgroup size
- **THEN** `just happen` fails at the Nim compile

#### Scenario: A further coupling widens every world sweep

- **WHEN** a coupling is added to `tests/coupling_space.nim`
- **THEN** the written world count in `tests/test_shader_manifest.nim` goes red until it is updated
  to the doubled space
- **AND** every "for every world" invariant in the registry and manifest suites runs over the wider
  space without any of them naming a combination
