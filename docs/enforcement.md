# Enforcement status

Each guarantee this repository makes rests on one of five tiers, and `src/guarantees.nim` and
`src/agreements.nim` record which. Read the entry before crediting a "cannot" in a comment, a
commit message, or a spec. Credit a guarantee at the tier its entry records, and credit none
the inventories do not record.

## Tiers

| Tier | Meaning |
|---|---|
| Derived | One side is computed from the other, so nothing can disagree |
| BuildAsserted | A static check fails the compile on disagreement |
| TestHeld | A native test fails on disagreement, and `just check` runs it |
| AgentCheckable | An agent launches the app, drives it, and observes; nothing automated |
| Unenforced | Nothing detects a violation |

Tiers are spelled as the `AgreementTier` enum spells them.

## What the inventories record

`GUARANTEES` in `src/guarantees.nim` holds one entry per guarantee and tier. A guarantee that
holds at two tiers, such as a build assertion over the ranges and a test over the mirror, is two
entries. Each entry names its holder as a file and an anchor, the test name or assertion text
that holds it, and `tests/test_agreements.nim` fails when an anchor leaves its file. An entry
says what its holder leaves unread (`gap`) and, at `AgentCheckable` and `Unenforced`, what would
close it (`wouldClose`).

`HOMES` in the same file names the one file that owns each kind of fact: a range, a layout, a
registry, a schema. Change the fact there and nowhere else. `AGREEMENTS` in `src/agreements.nim`
records the facts that still sit at two sites, and [agreements.md](agreements.md) explains how
to read and extend it.

An `AgentCheckable` entry is a landmine: nothing automated detects its violation, so verify it
in a running app whenever its code changes. An `Unenforced` entry includes each gate that
passes vacuously, since a gate that cannot fail holds nothing.

## Reference oracles

GPU math the native suite cannot execute keeps a pure Nim mirror, a `*_core` module whose header
comment names the shader it mirrors. Constants that reach the shader by placeholder agree by
construction. The expressions are held by review, which is unenforced: change a shader and its
mirror in the same diff, or the pair drifts. Shader math with no native function computing it
is recorded in `GUARANTEES` at `Unenforced`, one entry per shader, until a mirror and a test
against it exist.

**Known drift in `sph_core` against `forces-sph.wgsl`.** The shader clamps the Tait density to
`restDensity * SPH_MAX_DENSITY_RATIO`; `flooredTaitPressure` applies only the floor.
`xsphVelocityCorrection` bounds a coefficient of its own, where the shader fuses viscosity into
the smoothing coefficient and divides by the larger density. `sphPairVelocityDelta` mirrors the
pair term, fused coefficient included, and takes densities already clamped;
`balance_core.sweepFluid` clamps them at both ends through its own `maxDensityRatio`. The
response probe (`fluidStrengthProbe`, `sphStiffnessProbe` and `sphViscosityProbe` in `src/control/response_probe.nim`) reads the two drifting functions. The
cause is structural: `SPH_MAX_DENSITY_RATIO` lives in `src/gpu/shader_config.nim` as a tuning value,
downstream of `sph_core`, so the oracle cannot import it. Raised by passing the ratio into
`flooredTaitPressure`, as `sweepFluid` does.

## Related

[engineering-principles.md](engineering-principles.md) holds the nine principles this status
answers to. [one-world.md](one-world.md) holds the couplings model, [tests/README.md](../tests/README.md)
the test layout, and [gpu_passes.nim](../src/gpu/gpu_passes.nim) the GPU pipeline.
