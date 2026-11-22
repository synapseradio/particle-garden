# Engineering principles

An emergent-life engine grows by composition: an open-ended vision, three languages that cannot
type-check each other, and behavior that lives partly in a GPU runtime the test suite cannot
execute. These nine principles keep that openness from becoming entropy. Each is stated as a
principle, general and short, followed by a **Here:** line naming how this repo enforces it.

Amendment is a PR that states the failure or measurement motivating the change.

## 1. Boundaries are few, one-way and validated

Check data where it crosses an ownership line, such as user input, serialized state,
foreign-runtime structs and API surfaces, and let code inside the boundary trust what reaches it.
Keep those lines few, and let each depend in one direction only. A boundary without validation
exports its callers' mistakes as its own undefined behavior.

**Here:** `gardenAPI` clamps every parameter write against the descriptor table; preset JSON is
validated and clamped at decode; GPU uniforms cross through generated layouts with compile-time
offset checks. No test holds import direction; review does.

## 2. One home; a forced second copy is generated or gated

State each number, name, table, and contract in exactly one owning module; every other site
references the owner. Where two representations must exist, one generates the other or an
automated check fails the build on divergence. Comments and discipline hold nothing together.

**Here:** `config_ranges` owns ranges, `memory_layout` owns buffer shape, `param_descriptor` owns
the parameter contract. WGSL struct modules are generated from the Nim layouts; the bundler,
`tools/wgsl_bundle.nim`, writes each shader's binding declarations from its `SHADERS` row, and
static checks in `src/gpu/gpu_passes.nim` guard the shader sources against those rows; the facts
stated at two sites are listed in `src/agreements.nim` and held by `tests/test_agreements.nim`.

## 3. A check counts once it has been seen red

A check that passes vacuously, a tool that exits zero on failure, or a surface no test executes
is not coverage. Change behavior by first writing the test that fails for the stated reason, then
the code that turns it green; the observed failure proves the test can see the defect.

**Here:** `tests/test_meta_vacuity.nim` fails a sweep whose subject went empty; just recipes call
the compilers directly because nimble swallows task failures; task records state the expected
failure before the fix.

## 4. Mirror what you cannot test

When shipping logic runs where the suite cannot reach, keep a pure, testable mirror of it, hold
both to the same arithmetic in the same order, and name the lockstep where an editor will meet it.

**Here:** the reference oracles (`physics_core`, `sph_core`, `field_core`, `camera_core`, …)
mirror the shaders; a shader change without its mirror change in the same diff is the review flag.

## 5. Build nothing without a consumer

Ship a mechanism only alongside the code that uses it. A genuine reservation is prose naming what
a future consumer must touch, never dead fields, dead branches, or machinery kept dormant. What
is proven dead is deleted in the same change that proves it; deferring the deletion, to a later
pass or to someone else's authority, is how dead machinery survives.

**Here:** the build fails on unused imports and variables; for everything larger the review
question is "who reads this?", and "nothing yet" ends the discussion. Deleting proven-dead code
carries standing authorization and is never parked as a question.

## 6. Compose; never enumerate

Model capabilities as orthogonal, continuous quantities that combine by running together, with
zero as an ordinary value. A list of valid combinations is a defect: it grows multiplicatively
and hides every world nobody thought to list.

**Here:** couplings are strengths; `sim_registry.acts` is the one site allowed to compare a
strength with zero; `tests/test_no_modes.nim` sweeps the tree for enumeration vocabulary.

## 7. Derive limits from capability

Bound a value at what the mechanism can actually do, derived from the code and its arithmetic
rather than from a calibration run. When a limit chafes, fix the mechanism rather than lowering
the ceiling.

**Here:** `config_ranges.nim` asserts its bounds at compile time; the particle bound is the
allocation bound; the step limit's bound follows from the contact characteristic, which
`tests/test_physics.nim` checks.

## 8. Inherit no defaults unchosen

Every behavior a platform or dependency supplies is a decision someone else made; adopt it
deliberately or override it. Pin what you depend on; suppress what you replace.

**Here:** libraries are exact-pinned with committed locks; the browser is a portability runtime,
not a website: input handlers `preventDefault` the page gestures they replace, and the binary
serves everything it needs.

## 9. Prose states only what code cannot

A doc or comment carries what the code cannot show: a measured condition, a landmine, a reason.
Prose that restates the code drifts from it, and the reader cannot tell which copy is true.

**Here:** `CLAUDE.md`'s Comments section bounds every comment; review holds docs to it.
