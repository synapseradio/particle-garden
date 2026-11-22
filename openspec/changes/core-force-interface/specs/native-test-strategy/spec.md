## MODIFIED Requirements

### Requirement: The reference-oracle family covers the render-side sliders

Pure mirrors of the glow and trail shader math SHALL sit in the reference-oracle family, so the glow
and trail sliders carry measured response probes and take no exemption. `glow_core.nim` mirrors the
halo radius composition, the density and velocity factors, the Gaussian falloff, and the warm shift
(the header of `src/core/glow_core.nim`); `trail_core.nim` mirrors the per-frame decay and the trail-length mapping
that drives it (the header of `src/core/trail_core.nim`). Six render descriptors name probes that read those mirrors:
`glow.clampedIntegral`, `glow.velocityIntegral`, `glow.radiusIntegral`, `glow.falloffIntegral`,
`glow.warmth`, and `render.trailPersistence` (`src/control/param_descriptor.nim`, probe functions at
`src/control/response_probe.nim`, both mirrors imported there).

Enforcement: `tests/test_response_probe.nim`, suite `Every Descriptor Is Probed Or Exempted`, holds
the exempt set to exactly `particleCount`, `speciesCount`, and `longRangeGridIndex`, so no glow or
trail parameter can carry an exemption at all, and `tests/test_glow_core.nim` and
`tests/test_trail_core.nim` run under `just test`. Divergence between either mirror and its shader
falls under the divergence requirement above.

`sphSubsteps` leaves that set here, because the integrator now derives the substep count and the
slider is gone. The set is no longer three structural counts: two are counts, and
`longRangeGridIndex` is a selector whose positions name a solve resolution.

#### Scenario: The glow oracle mirrors its shader
- **WHEN** the glow falloff, radius, alpha, or warmth expression changes in the shader
- **THEN** the mirror is updated alongside it, as for every other oracle in the family

#### Scenario: No render slider is exempt for want of an oracle
- **WHEN** the exempt set is read
- **THEN** it holds the two structural counts and the mesh selector, and names no glow or trail
  parameter

## ADDED Requirements

### Requirement: Pure Nim reference oracles hold WGSL math to account

Math that runs in WGSL SHALL be held to account by a pure Nim mirror the native suite tests, because
physics runs entirely in compute shaders and no native test can execute one. Each oracle mirrors a named
shader: `physics_core.nim` mirrors `forces.wgsl`, `grid_core.nim` the bin-count / prefix-sum /
bin-scatter arithmetic, `sph_core.nim` mirrors `forces-sph.wgsl`, `field_core.nim` mirrors
`rd-step.wgsl` and the 9-point Laplacian plus the `field-seed.wgsl` seed, `bloom_core.nim` mirrors
`blur.wgsl`, `camera_core.nim` mirrors
`camera_transform.wgsl`, `glow_core.nim` mirrors `glow.wgsl`, and `trail_core.nim` mirrors
`fade.wgsl`'s per-frame decay. Each has a test module (`tests/test_physics.nim`, `test_grid.nim`,
`test_sph_core.nim`, `test_field_core.nim`, `test_bloom_core.nim`, `test_camera_core.nim`, `test_glow_core.nim`, `test_trail_core.nim`), and every one of them is
exercised (`tests/README.md`, the reference-oracle paragraph under "Test Organization").

No `src/` module SHALL recompute a mirrored expression a second time. Two mirrors also own a
number the running app writes into a uniform, and there the app reads the mirror as the source:
`camera_core` and `trail_core` are imported by `webgpu_render.nim`, and the camera
additionally by `app.nim`, `canvas_input.nim`, `web_api.nim`, and the `ui/input/` handlers
(`tests/README.md`, the reference-oracle paragraph). `camera_core.nearestImageDelta` calls `physics_core.wrapDelta` for the same
reason, one wrap correction with one home (`camera_core`'s `import physics_core` and the call in `nearestImageDelta`). Every other `src/` import
of an oracle SHALL be for the module's constants, never for the mirrored math: `sph_core`,
`field_core`, and `bloom_core` reach `config_ranges.nim`, `shader_config.nim`, `sim_registry.nim`,
`webgpu_compute.nim`, `web_api.nim`, and the `ui/state/` modules that way. `grid.nim` imports
`grid_core` for `computeGridDims`, which sizes the grid the frame dispatches. The bin-count,
prefix-sum and bin-scatter mirrors past it have no `src/` caller, and that absence is the designed
state, not evidence of dead code (the header of `src/core/grid_core.nim`).

Enforcement: `tests/test_all.nim`'s module list links every oracle's test module, and
`tests/README.md`'s reference-oracle paragraph records which mirrors the app reads as its source. That no `src/` module
re-derives a mirrored expression beside its mirror is **agent-checkable**: search `src/` for calls
to each oracle's exported functions and confirm every hit reads the mirror as the source.

#### Scenario: An oracle's mirrors have no caller
- **WHEN** `src/` is searched for calls into `grid_core`
- **THEN** the only one is `grid.nim`'s call to `computeGridDims`, no `src/` module calls the
  bin-count, prefix-sum or bin-scatter mirrors, and this satisfies the requirement rather than
  violating it

#### Scenario: An oracle's math is exercised
- **WHEN** `just test` runs
- **THEN** each named oracle module is linked by its test module and its functions are evaluated

## MODIFIED Requirements

### Requirement: A shader value the bundler can substitute MUST NOT be duplicated in WGSL

Where a constant can be computed in Nim and substituted into the shader at bundle time, it SHALL be
single-sourced that way rather than mirrored. `shader_config.getPlaceholderMap`
emits the substitutions, and `tools/wgsl_bundle.nim` inlines them; an
unresolved `{{...}}` aborts the bundle rather than reaching the GPU (`substitutePlaceholders`).
`PlaceholderSources` in `tools/wgsl_bundle.nim` lists the Nim modules whose edits must trigger a
shader rebuild, so a tuning change cannot ship stale bundled output.

This is the strongest rung of the strategy: for a substituted value there is no second copy to diverge.
It covers the bloom kernel weights and their count, the field dimensions
and RD seed geometry, the glow curve constants, the SPH XSPH epsilon and the SPH pressure-density ceiling (`SPH_MAX_DENSITY_RATIO`), the fixed-point
scale and its derived reciprocal, the blast radius and its derived square, and every workgroup size.

Coverage runs in both directions. Every key the map emits SHALL be consumed by a shader source
under `web/shaders/src/` or `web/shaders/modules/`, so a placeholder cannot be emitted against a
shader that spells the value by hand instead. A key of the workgroup family counts as consumed when
the shader it names exists under `web/shaders/src/` and contains `{{WORKGROUP_SIZE}}`, which is the
per-shader rewrite in `substitutePlaceholders` (`tools/wgsl_bundle.nim`). Every other key is consumed by a literal
`{{KEY}}` occurrence. `tests/test_agreements.nim` enumerates both sets and fails on a key no shader
reads. The check needs no inventory entry, because it derives its subject from the map and the
shader sources.

The key-naming rule that pairs a shader with its workgroup key SHALL have one home,
`shader_config.workgroupKeyFor`, called by both `tools/wgsl_bundle.nim` and the consumption check,
so the check cannot model a rewrite the bundler no longer performs.

Where a value has two homes by necessity, a native test SHALL relate them: `tests/test_shader_config.nim`
checks the emitted reciprocal inverts the emitted scale (test "the emitted fixed-point reciprocal
inverts the emitted scale"), the glow placeholders against their appearance-preserving defaults (suite
"Glow Tunables Feed The Bundler"), `SPH_XSPH_EPSILON` against `sph_core`'s constant (suite "SPH
Tunables Mirror sph_core's Authoritative Constants"), the emitted bloom weight list against
`bloomWeightCount()` (suite "HDR-Bloom Blur Kernel Feeds The Bundler"), and the emitted
`FIELD_W`/`FIELD_H` against `field_core`'s (suite "Reaction-Diffusion Field Dispatch Divides The Field
Evenly"). Each also checks the emitted text is a WGSL float literal, because a
bare integer where `f32` is expected fails shader type-checking.

#### Scenario: An unresolved placeholder stops the build
- **WHEN** a shader references a `{{PLACEHOLDER}}` the map does not emit
- **THEN** `just happen` fails at the shader step with the shader name and the placeholder

#### Scenario: An emitted placeholder no shader consumes fails the suite
- **WHEN** `getPlaceholderMap` emits a key and no shader source under `web/shaders/src/` or
  `web/shaders/modules/` reads it, literally or through the workgroup rewrite
- **THEN** `just test` fails, naming the key

#### Scenario: A duplicated constant is related by test
- **WHEN** a constant necessarily exists in both a pure module and the placeholder map
- **THEN** a test in `tests/test_shader_config.nim` asserts the two are equal

### Requirement: Oracle tests assert properties of the math, not only pinned outputs

Because a pinned scalar can be transcribed wrong in both the mirror and the shader, oracle tests SHALL
assert properties that a wrong implementation cannot satisfy by coincidence. The suite demonstrates the
form: linearity and the zero-on-a-constant-field property of the Laplacian, and the per-tap stencil
weights (`tests/test_field_core.nim` suite "9-Point Laplacian Stencil"); the Gray-Scott trivial fixed point mapping to itself for
every feed/kill, reaction direction, and finite bounds over in-range inputs (suites "Gray-Scott Reaction Fixed Point",
"Gray-Scott Reaction Direction Properties" and "Gray-Scott Step Stays Finite And Bounded"); ignition — that a
flat seed plus deposits never leaves the fixed point while a coherent blob develops structure (suites
"Reaction-Diffusion Ignition" and "Ignition From Coherent Deposits");
kernel normalization, symmetry, monotone falloff, and the separable half-kernel brightness invariant
(`tests/test_bloom_core.nim` suites "Gaussian Kernel Is Normalized, Symmetric, And Falls Off From The Centre"
and "Half Kernel Feeds The Separable Shader"); 2D kernel normalization, monotone repulsion, and the XSPH bound
(`tests/test_sph_core.nim` suites "Poly6 Kernel Is 2D-Normalized", "Spiky Gradient Produces A Monotone
Repulsive Magnitude" and "XSPH Velocity Correction Is Bounded By Epsilon Times The Velocity Gap"); seed
determinism in the nonce and blob non-stacking (`tests/test_field_core.nim` suite "Reaction-Diffusion Seed Field").

Whether a newly added oracle test takes this form is **review-enforced**; no mechanism rejects a test
that merely pins a number.

#### Scenario: A property test rejects a plausible wrong implementation
- **WHEN** an oracle's expression is changed in a way that preserves a pinned sample point but breaks
  linearity, normalization, symmetry, or a fixed point
- **THEN** the corresponding property assertion fails

## REMOVED Requirements

### Requirement: WGSL math is tested through pure Nim reference oracles

**Reason**: Its scenario "An oracle has no importer" states that `src/` holds no importer of
`grid_core`. `src/world/grid.nim` imports `grid_core` and calls `grid_core.computeGridDims`, and every
other oracle has a `src/` importer too.

**Migration**: The requirement is added back in this delta as "Pure Nim reference oracles hold WGSL
math to account". The false scenario
becomes "An oracle's mirrors have no caller". Every other scenario keeps its text.
