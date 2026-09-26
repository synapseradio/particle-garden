# WebGPU Shaders

This guide is for developers modifying GPU physics. For running the app, see the [main README](../../README.md). For building from source, see the [Developer Guide](../../src/README.md).

---

This directory contains the GPU code that makes particles move.

## Before You Start

If you've never worked with GPU programming, work through [Your First WebGPU App](https://codelabs.developers.google.com/your-first-webgpu-app) (Google Codelabs). It covers GPU vs CPU fundamentals, parallel processing, shaders, and buffers — all using JavaScript with no prior graphics experience required.

For reference material: [WebGPU Fundamentals](https://webgpufundamentals.org) and [MDN WebGPU API](https://developer.mozilla.org/en-US/docs/Web/API/WebGPU_API).

## Overview

**What this does:** Every frame, the GPU calculates forces between thousands of particles in parallel. Doing this efficiently requires organizing particles by location so each one only checks nearby neighbors instead of all 16,000+ others.

**GPU Terms for JS Developers:**
| Term | Meaning |
|------|---------|
| **Pass** | Sequential step (like `Promise.then()` — each must complete before the next starts) |
| **Buffer** | GPU memory array (like typed array, but lives on GPU — can't console.log it) |
| **Atomic** | Thread-safe operation (like mutex for `++` — prevents race conditions) |
| **Workgroup** | Batch of 64 threads processed together |

A frame runs many more passes than this guide walks through (the [Files](#files) section lists them all). The walkthrough follows the species force path, the five passes every frame runs whatever the sliders say:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                     SPECIES FORCE PATH THROUGH A FRAME                      │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  ┌─────────────────┐                                                        │
│  │  particlesA[]   │ ← 32-byte Particle structs (Array-of-Structs layout)    │
│  └────────┬────────┘                                                        │
│           │                                                                 │
│           ▼                                                                 │
│  ┌─────────────────────────────────────────────────────┐                    │
│  │ PASS 1: bin-count.wgsl                              │                    │
│  │ Count particles per grid cell (thread-safe counting)│                    │
│  └────────┬────────────────────────────────────────────┘                    │
│           │ cellCounts[] (scratch)                                              │
│           ▼                                                                 │
│  ┌─────────────────────────────────────────────────────┐                    │
│  │ PASS 2: prefix-sum (3 shaders)                      │                    │
│  │ Running total: [3,5,2] → [0,3,8]                    │                    │
│  │ (where each cell starts in the sorted array)        │                    │
│  └────────┬────────────────────────────────────────────┘                    │
│           │ cellOffsets[] (scratch)                                             │
│           ▼                                                                 │
│  ┌─────────────────────────────────────────────────────┐                    │
│  │ PASS 3: bin-scatter.wgsl                            │                    │
│  │ Scatter particles into sorted order by grid cell    │                    │
│  └────────┬────────────────────────────────────────────┘                    │
│           │ particlesSorted[] (scratch, sorted by grid cell for GPU cache)      │
│           ▼                                                                 │
│  ┌─────────────────────────────────────────────────────┐                    │
│  │ PASS 4: forces.wgsl                                 │                    │
│  │ Calculate attraction/repulsion between particles    │                    │
│  │   • Checks only half the neighbor pairs (A→B also   │                    │
│  │     applies B→A via Newton's 3rd law)               │                    │
│  │   • Species-based attraction matrix lookup          │                    │
│  └────────┬────────────────────────────────────────────┘                    │
│           │ velocityDeltaFixed[] (scratch, integers → floats in pass 5)       │
│           ▼                                                                 │
│  ┌─────────────────────────────────────────────────────┐                    │
│  │ PASS 5: integrate.wgsl                              │                    │
│  │ Apply velocity deltas, friction, toroidal wrap      │                    │
│  └────────┬────────────────────────────────────────────┘                    │
│           │                                                                 │
│           ▼                                                                 │
│  ┌─────────────────┐                                                        │
│  │  particlesA[]   │ ← Updated in-place (no buffer swap)                    │
│  └─────────────────┘                                                        │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Data Flow Summary

| Pass | Reads | Writes | Role |
|------|-------|--------|------|
| 1: bin-count | particlesA | cellCounts | Count particles per grid cell |
| 2: prefix-sum | cellCounts | cellOffsets | Compute where each cell starts |
| 3: bin-scatter | particlesA, cellOffsets | particlesSorted | Reorder by grid cell |
| 4: forces | particlesSorted, cellOffsets | velocityDeltaFixed | Calculate forces |
| 5: integrate | velocityDeltaFixed, particlesA | particlesA | Apply forces, update positions |

**particlesA** is both input and output and persists between frames. The other buffers named here are scratch space, overwritten every frame. Between forces and integrate a frame also runs the fluid pass and the field passes, described under [Files](#files).

## Files

Sources live in `src/`, shared code in `modules/`, and the bundled output at the top level is generated — never edit it. `tools/wgsl_bundle.nim` resolves `//! import` directives and substitutes `{{PLACEHOLDER}}` values from `src/shader_config.nim`.

The walkthrough below covers the species force pass in depth. The full frame is wider than that, and every pass runs in the one world — passes divide into world-intrinsic (never skipped) and coupling-owned (skipped only at that coupling's strength of exactly zero):

**Grid build**, world-intrinsic: `bin-count`, `prefix-sum-local`, `prefix-sum-blocks`, `prefix-sum-final`, `bin-scatter`.

**Physics**: `forces` (world-intrinsic — beyond the species force it accumulates colony density and carries mouse and blast input), `forces-sph` (coupling-owned by the fluid strength), and `integrate` (world-intrinsic, always last). The field adds `field-deposit` and `field-force` (coupling-owned by deposit and field-force strengths) plus `field-resolve` and the `rd-step` substeps (world-intrinsic).

**Rendering**: `render`, `glow`, `fade`, `composite`, `blur`, `tonemap`.

`src/shader_manifest.nim` is the authority on the compute shaders the world can dispatch — all are registered at init — and `src/sim_registry.nim` decides which are encoded each frame; consult those rather than this list if they ever disagree. Note that render shaders take a different route to the GPU — `webgpu_render.nim` `staticRead`s them into `app.js`, so they are not served over HTTP and are absent from `main.nim`'s `StaticFiles`.

## camera_transform.wgsl

The toroidal camera, mirrored by hand against `src/camera_core.nim`
(`tests/test_camera_core.nim` is what catches drift between the two, the
same hand-maintained contract `grayScottStep` and `rd-step.wgsl` share).

`render.wgsl` and `glow.wgsl` both import it, and both must agree on where a
particle lands and how big it looks — two shaders drawing the same particle
through different transforms is the bug this module exists to make
impossible.

World size stays a function argument rather than a module-level constant:
every function here takes it live, matching `camera_core.nim`'s mirror line
for line and taking it the same way, so the two stay provably in step.

## fixed_point.wgsl

Fixed-point constants for atomic float accumulation: GPUs lack float atomics,
so each writer scales by 2^16, accumulates as an atomic i32, and a reader
rescales.

Two scales exist because velocity deltas and kernel density want opposite
things. Velocity deltas are signed and want resolution near zero; one word at
2^16 spans only ±32768, and a full crowd of fluid pairs exceeds that 1335
times over, so `forces-sph.wgsl` splits each integer into a fine word and a
coarse word counting `2^VELOCITY_COARSE_SHIFT` fine quanta
(`src/config_ranges.nim` asserts both words hold a full crowd at the range
maxima). Kernel density is a large positive count with no bound on how many
particles can share a smoothing radius, so it takes a coarser scale sized in
`src/sph_core.nim` from the particle budget, with headroom to spare — an i32
wrapping past its maximum there would go negative, which the equation of
state reads as maximal expansion and answers with force in the wrong
direction.

Each scale has exactly one decoder: the five velocity writers and
`integrate.wgsl` share the velocity scale; `forces-sph.wgsl` and
`integrate.wgsl` share the density one. Encoding at one scale and decoding at
the other is silent — the numbers still arrive, wrong by the ratio.

## lr_grid.wgsl

The long-range mesh's grid contract, decided once: toroidal wrap, the
row-major cell index over the live width, the species stride, and the
cloud-in-cell assignment the deposit writes with and the force reads with.
Every shader in the chain (`lr-deposit`, `lr-fft-rows`, `lr-fft-cols`,
`lr-kernel`, `lr-force`) imports this rather than spelling its own, so the
mesh's addressing is one decision.

Nothing here is a compile-time size. Unlike `field_grid`, which can bake its
dimensions in because the chemical field has one, this mesh's size is a
control: every function takes the live dimensions from the `LrParams`
uniform its caller binds, over an allocation sized to the ceiling in
`memory_layout`, whose tail past the live region is never read.

Mirrors `src/long_range_core.nim` (`lrWrapCell`, `lrAssign`,
`lrSamplePotential`), which `tests/test_long_range_core.nim` measures.

## field-deposit.wgsl

Particles splat inhibitor into the reaction-diffusion field: a uniform
(activator=1, inhibitor=0) field never reacts on its own, so this pass
injects the perturbation that ignites the pattern, tracking wherever the
particles happen to be.

Many particles can land in the same field cell in one frame, so the deposit
accumulates as `depositAmount * FIXED_POINT_SCALE` in an atomic i32 (see
[fixed_point.wgsl](#fixed_pointwgsl)); `field-resolve.wgsl` decodes the sum
back to f32, folds it into the field texture, then zeroes this buffer. One
channel carries the inhibitor deposit only: signed secretion already gives
both roles the ecology needs — positive builds structure, negative erodes
it. A second (activator) deposit channel would double this buffer and
require synchronized changes to `webgpu_init.createFieldResources`,
`webgpu_compute.byteLengthFor`, and `field-resolve.wgsl`.

Reads `particles[]` in original index space (`globalId.x`), the same space
`integrate.wgsl` and `field-force.wgsl` use — a splat needs no neighbours, so
this pass never touches the sorted buffer `bin-scatter` fills.

The deposit is scaled by the depositing species' signed secretion, so
`speciesCount` changes what the chemistry does and not merely how the
particles are coloured: positive secretion builds inhibitor structure,
negative erodes it, zero leaves the field unmarked. The scale multiplies the
amplitude only — the splat kernel's normalization is untouched, so a
particle's total contribution stays conserved whatever its species.

## field-force.wgsl

Closes the feedback loop: particles deposit inhibitor
([field-deposit.wgsl](#field-depositwgsl)), the field reacts
([rd-step.wgsl](#rd-stepwgsl)), and here the field pushes back on the
particles. Each particle samples the central-difference gradient of the
inhibitor channel (`.g`) at its cell and gets a velocity impulse, so it
drifts along the evolving pattern instead of ignoring it. `fieldForceScale`
sets the magnitude and the species' signed tropism sets the direction:
negative descends the gradient (away from its own deposits, spreading the
species across the pattern), positive climbs it. The impulse is per
reference frame; `integrate` applies the substep's frame factor to the
summed delta.

The two signs are not symmetric. Climbing a self-deposited gradient closes a
positive feedback loop — the deposit raises the peak, the peak steepens the
gradient, the gradient pulls harder — which is the Keller-Segel chemotactic
collapse mechanism; descending one does not. `config_ranges` bounds tropism
asymmetrically for that reason (`TROPISM_MAX` is half of `|TROPISM_MIN|`),
and `tests/test_field_core.nim` measures the collapse point the bound sits
below. The shipped default is -1.0: full down-gradient.

Reads `particles[]` and writes `velocityDeltaFixed[]` in original index
space (`globalId.x`) — the same space `integrate.wgsl` reads back.
Contributions accumulate atomically: a world can couple the field alongside
forces or SPH, and integrate has to see the sum of every contributor rather
than whichever pass happened to run last; the frame clears the buffer once
before any of them (`sim_registry.buildFrame`). This mirrors the fixed-point
contract `forces.wgsl` and `integrate.wgsl` share. A field-only world runs no
bin-scatter, so the sorted buffer is stale and never referenced.

## field-resolve.wgsl

Folds the particle deposits into the field texture: `field-deposit.wgsl`
accumulates each particle's inhibitor contribution into an integer atomic
buffer, and this per-cell pass decodes that buffer back to f32, adds it onto
the field's inhibitor channel, and zeroes the buffer for the next frame — the
bridge between the particle world (a buffer indexed by cell) and the field
world (a storage texture).

The field lives in two rgba16float textures. `fieldA` is the fixed front the
render and force passes always sample; `fieldB` trails it. A half-float
texture cannot be a read_write storage texture (only r32* formats can), so
resolve reads one and writes the other.

Resolve is the frame's first ping-pong swap: it reads the front (`srcField`
= `fieldA`, holding last frame's final substep) and writes the trail
(`dstField` = `fieldB`). The `rd-step` substeps that follow write back to
`fieldA` first and alternate from there, so an odd substep count is what
lands the live field back on `fieldA` at frame end — `src/field_core.nim`
asserts that parity statically; an even count would end on `fieldB`, where
nothing reads it, throwing away one full substep every frame.

Field texture channels: `.r` = activator (A), `.g` = inhibitor (B). The
per-particle deposit amount was already applied (fixed-point) in
`field-deposit.wgsl`, so resolve needs no `FieldParams` uniform — it just
decodes and adds.

## field-seed.wgsl

Writes the initial reaction-diffusion state into the field texture.
Gray-Scott's (activator=1, inhibitor=0) state is a fixed point for any
feed/kill/dt — `webgpu_init`'s render-pass clear leaves the field exactly
there, and it stays there forever; per-particle deposits cannot lift it off
either, since an isolated cell loses `diffusionB * B` to the Laplacian every
substep with no neighbors to replenish it. Only a spatially coherent
perturbation ignites the system, and this one-shot pass writes that
perturbation.

It is not a frame node: `webgpu_compute` encodes it on demand — on a
particle reset and on the deliberate "scatter spores" action — ahead of that
frame's substeps. Nothing seeds the field automatically, which is what makes
an unseeded pattern a record of where colonies lived.

Mirrors `src/field_core.nim`'s `rdSeedCell` exactly, the same
hand-maintained contract `rd-step.wgsl` has with `grayScottStep`, so the
native test suite can make claims about a seed the GPU actually writes. Two
properties keep the mirror honest across the f32/float64 divide: the hash is
pure 32-bit integer arithmetic, and blob centers are integer cell
coordinates — neither side can round differently.

Only the front texture is seeded: each frame opens with `field-resolve`
reading the front and writing the trail, so the trail is overwritten before
any pass reads it, and seeding both would be wasted work.

Channels: `.r` = activator (A), `.g` = inhibitor (B).

## forces-sph.wgsl

The fluid coupling's force pass (lagged-density, half-neighbor with Newton's
third law), dispatched wherever `fluidStrength` is not zero. It clones
`forces.wgsl`'s binding layout and sorted-buffer neighbor traversal, and
carries smoothed-particle hydrodynamics instead of the species force: a Tait
pressure force through the spiky gradient, a symmetric velocity-diffusion
term (physical viscosity plus XSPH smoothing, Monaghan 1989:
https://www.sciencedirect.com/science/article/pii/0021999189900326), and a
fresh kernel density written back for the next frame. It runs alongside
`forces.wgsl` rather than in place of it — both accumulate into
`velocityDelta`, and integrate reads their sum.

True SPH needs two passes (compute density, then pressure). This pipeline
has one force pass, so pressure reads the lagged density carried in each
particle's `density` field (`bin-scatter` copies the whole struct, so the
sorted buffer holds last frame's smoothed density), while this pass computes
the fresh density for next frame. Lagging one frame is what damps the
pressure feedback loop into stability at gamma = 7; `integrate.wgsl` stores
the fresh density unsmoothed.

Stability choices: density used for pressure is floored at rest density, so
pressure is purely repulsive (P >= 0), dodging the tensile instability of
negative pressure and the init blowup when the lagged density is still 0.
Every pairwise term is equal-and-opposite, so the half-neighbor atomic
scatter conserves momentum exactly (same pattern as `forces.wgsl`). The
velocity-diffusion coefficient is density-normalized and the pressure
acceleration is clamped, bounding each pair's delta; a full crowd of pairs
still exceeds one i32, so each integer splits across the fine and coarse
velocity words ([fixed_point.wgsl](#fixed_pointwgsl)). The integrate pass's
velocity soft-cap is the final backstop against NaN.

Normalization: density is normalized by the self-weight W(0, h), so an
isolated particle reads exactly rest density 1.0 and the numbers stay O(1)
at any radius. The spiky gradient is normalized by its value at r=0, so the
pressure magnitude is radius-independent and `SPH_FORCE_SCALE` reads in
px/frame². The stored density is the physical one Tait consumes, private to
this pass.

Thread mapping: one particle per thread (sorted index space).

This pass is coupling-owned: it runs only while `fluidStrength` is nonzero,
and that strength multiplies its entire velocity contribution at one site,
so a term that escapes the multiplier makes the frame's zero-strength skip
observable. It writes nothing the world reads — kernel density goes to its
own buffer, and the `density` the renderer reads belongs to `forces.wgsl`.
It applies no mouse and no blast; `forces.wgsl` runs in every world and
applies both once.

## body-force.wgsl

A body is an invisible shape with a surface. This pass gives every particle
a velocity impulse from every living body: a pull toward the surface inside
a band around it, and a hold across it. Nothing here draws anything — the
crowd moving around a shape is the whole of what a body looks like.

One evaluation, two forces: the signed distance and the surface normal come
out of one evaluation per body per particle, and both force laws read that
one result. `src/body_core.nim` is the oracle this mirrors;
`tests/test_body_core.nim` holds the sign, the symmetry and the isotropic
closed form it must agree with.

The distance is anisotropic and Lipschitz-corrected: dividing by the two
semi-axes maps the ellipse to a unit circle, and multiplying the unit
circle's distance by the smaller semi-axis brings it back as a lower bound
on the true distance rather than an overestimate. Nothing here reads an
absolute distance — the laws read the sign, the direction and the ordering,
all of which that scaling leaves exact.

Both impulses are per reference frame with no clock of their own: integrate
multiplies the particle's by its frame factor and `body-integrate` the
body's reaction by `params.frames`. One evaluation feeds two accumulators:
the impulse goes to the particle, and its negation, with the torque it
carries about the body's centre, goes to the body's own words in
`sbBodyAccum`; `body-integrate` reads those without resetting them, since
the frame owns the clear.

Reads `particles[]` and writes `velocityDeltaFixed[]` in original index
space (`globalId.x`) — the space `integrate.wgsl` reads back. Contributions
accumulate atomically, because forces, the fluid, the field and the mesh
write the same buffer and integrate must see the sum; the frame clears it
once before any of them (`sim_registry.buildFrame`). A bodies-only world
runs no bin-scatter, so the sorted buffer is stale and never referenced
here.

## body-integrate.wgsl

`body-force.wgsl` gives every particle an impulse and folds the negation of
each one into the body's own words; this pass turns that sum into motion —
one thread per body, semi-implicit Euler, the same step `integrate.wgsl`
takes for a particle. Without it a body is a fixed obstacle; with it a crowd
can carry one, which is the whole of the feedback.

`src/body_core.nim`'s `bodyRigidStep` is the oracle this mirrors, and
`tests/test_body_core.nim`'s stability sweep is what warrants three
mechanisms: the mass from the body's own area, the exponential damping, and
the per-substep change caps.

Two clocks, not one: position advances over `params.dtSeconds`, the
substep's own timestep, while damping and the change caps run on
`params.frames`, the substep as a multiple of the reference frame every
force constant in this repository was measured in — so a body settles over
the same wall clock at any frame rate and any substep count.

The accumulated reaction is an impulse per reference frame: `body-force`
accumulates the negation of each particle's impulse before any clock touches
it, so `params.frames` multiplies it once at the decode, as
`integrate.wgsl`'s frame factor multiplies a particle's delta. The
accumulator is read, never reset — the frame clears it, exactly as it clears
`velocityDelta`, because one buffer with two reset owners loses whichever
contribution ran first.

## lr-deposit.wgsl

The long-range force is solved on a grid, so the particles have to become a
grid first: each particle lays down one unit of charge into its species'
slice of the mesh, spread over the four cells whose centres bracket it.

Unit charge: the strength does not multiply here.
[lr-force.wgsl](#lr-forcewgsl) applies the strength, once, at the end of the
chain, which keeps this accumulator's overflow bound a function of
`MAX_PARTICLES` alone — statically assertable beside `LR_DENSITY_SCALE` in
`src/long_range_core.nim` — rather than a function of where a slider's
ceiling happens to sit. The species' secretion is not read here either,
unlike `field-deposit`: the relationship between species lives in the
attraction matrix the kernel pass applies, and applying a sign here as well
would give one relationship two controls.

Its own fixed-point scale, not the velocity deltas' 65536, which would
saturate at 32768 particles in one cell — under the count the slider offers,
and an i32 past its maximum wraps negative, which the kernel would read as a
hole where the densest clump is.

Mirrors `src/long_range_core.nim`'s `lrAssign` and `lrEncodeDensity`, which
`tests/test_long_range_core.nim` measures.

## lr-fft-cols.wgsl

The second axis of the two-dimensional transform: the row pass leaves each
row transformed, this carries the same lines down the columns, after which
the grid is in k-space and the kernel pass can multiply.

Separate from the row pass because the stride differs: a row is contiguous
and a column steps by the live width. Running one file over both axes would
mean a stride in a uniform and a transpose or an indirection on the hot
path; two files keep each addressing visible where it is used. Forward and
inverse share this file because they differ only in the twiddle's sign.

No transpose pass: the strided reads cost coalescing on the column pass and
buy back a full read and write of both spectra, measured as the cheaper
arrangement at these sizes.

One line per workgroup, 2N complex values in workgroup storage, one barrier
per stage, species on the dispatch's z extent at the live species count.
Mirrors `src/long_range_core.nim`'s `lrTransformLine`.

Neither direction normalizes: the round trip's 1/(W*H) rides in the kernel.

## lr-fft-rows.wgsl

The mesh solve is a convolution, and a convolution on a torus is a multiply
in k-space. This is the first and the last pass of that round trip: forward
along x on the way in, inverse along x on the way out.

The two entry points differ in three things and nothing else: the twiddle's
sign, where the line comes from, and where it goes. The forward pass reads
the deposit's fixed-point charge and writes a spectrum; the inverse reads a
spectrum and writes the real potential, discarding an imaginary part that is
zero up to rounding because the input spectrum is conjugate-symmetric.

One line per workgroup, one dispatch per pass rather than one per stage: the
whole line lives in workgroup storage for the duration, so the log2(N)
stages cost one barrier each instead of a global round trip each. A
512-point line is 2 * 512 * 8 = 8192 bytes, inside WebGPU's
[16384-byte workgroup storage guarantee](https://www.w3.org/TR/webgpu/#dom-supported-limits-maxcomputeworkgroupstoragesize).
The workgroup stays at 256 invocations whatever the line length; each
invocation strides over as many butterflies as the line has.

Ping-pong in one array of 2N entries: a stage reads the half at `readBase`
and writes the half at `writeBase`, so the two halves never alias inside a
stage and one barrier per stage is enough. Species ride the dispatch's z
extent at the live species count, so a world running four species pays for
four.

Structure after the standard GPU Stockham autosort formulation (Govindaraju
et al., "High performance discrete Fourier transforms on graphics
processors", https://doi.org/10.1109/SC.2008.5213922). Mirrors
`src/long_range_core.nim`'s `lrTransformLine`, which
`tests/test_long_range_core.nim` measures against a direct DFT.

Neither direction normalizes. The 1/(W*H) a round trip owes is folded into
the kernel pass, where a multiply already happens; normalizing here too
would apply it twice.

## lr-force.wgsl

Closes the chain the deposit opened: each particle reads the gradient of its
own species' solved potential and takes a velocity impulse along it, so one
clump can pull on another across the whole world — a distance the neighbour
sweep's radius cannot reach at any setting.

The gradient is a central difference of the interpolated potential, one cell
apart: four bilinear samples, sixteen loads. The step is exactly one cell,
and that exactness carries weight — shifting the sample point by a whole
cell is the same as shifting the cell index by one, so summed over a
population the sampled gradients equal the grid's own difference contracted
with the deposited density, the step in the momentum argument. Half a cell,
or a fixed number of world units, loses it.

The sign is positive: the kernel is positive, so a positive matrix entry
raises the potential where the source species is dense, and a receiver
following +grad(Phi) accelerates toward it. Attraction is a positive entry
at both ranges. The impulse is per reference frame; integrate applies the
substep's frame factor to the summed delta.

Writes two atomicAdds into `velocityDeltaFixed` in original index space, the
space `integrate.wgsl` reads back — never a store, since the frame cleared
the buffer once at the top and `forces`, `forces-sph` and `field-force` all
write it too, so integrate has to see the sum rather than whichever pass ran
last.

Mirrors `src/long_range_core.nim`'s `lrSamplePotential` and `lrGradient`.

## lr-kernel.wgsl

The species mix, in k-space — everything around it is transform, this is
the solve. One bin at a time:

    Phi_r(k) = G(k) * sum over s of A[r][s] * rho_s(k)

where A is the same attraction matrix the neighbour sweep reads, so one
matrix entry names one relationship acting at two ranges. The receiver
indexes the row, the source the column — the convention `forces.wgsl`
already reads (`thisSpecies * MAX_SPECIES + otherSpecies`); reading the
column instead swaps who is pulled toward whom, silently.

Because the matrix is asymmetric there is no single potential every species
reads, and the long-range term therefore does not conserve momentum. That is
a stated property of this coupling, not a defect to patch: symmetrizing the
matrix here would make Red attracting Blue mean Blue attracting Red, which
is the one thing the matrix exists to distinguish.

One thread per bin, out of place: the thread holds every source species in
registers and writes every receiver from them, so the S x S matvec costs S
reads and S writes per bin rather than S reads per receiver. Out of place
because its output cannot alias its input — every receiver reads every
source. The kernel multiplies the mixed sum, not each source before it: both
orders give the same answer, since the kernel is a scalar and the mix is
linear, and this one costs one multiply per receiver instead of one per
source.

The 1/(W*H) the round trip owes rides inside G, where a multiply already
happens. Mirrors `src/long_range_core.nim`'s `lrMixBin` and `lrKernel`.

## rd-step.wgsl

Advances the two-channel field one explicit-Euler Gray-Scott step. The frame
runs the field clock's step count of these per rendered frame, alternating
orientation because a shader cannot read and write the same storage texture
in one dispatch. The two orientations are named for their destination:
ToFront reads `fieldB` and writes `fieldA`, ToTrail reads `fieldA` and
writes `fieldB` — the same pipeline (this file, entry `rdStep`), with the
executor giving each its own bind group with the source/destination textures
swapped.

The sequence starts ToFront, because `field-resolve.wgsl` has already
performed the frame's first swap (front -> trail), and must end ToFront,
because `fieldA` is what `field-force.wgsl`, the renderer, and the next
frame's resolve all read — which is why `src/field_core.nim`'s `fieldSteps`
accepts only an odd count.

Gray-Scott model: Pearson 1993,
https://www.science.org/doi/10.1126/science.261.5118.189.

The math mirrors `field_core.grayScottStep` exactly (the natively-tested
authority):

    reaction = A * B^2
    A' = A + dt*(Da*lapA - reaction + feed*(1 - A))
    B' = B + dt*(Db*lapB + reaction - (feed + kill)*B)

with the normalized 9-point Laplacian from `field_core.laplacian9`:

    lap = 0.2*(north + south + east + west) + 0.05*(ne + nw + se + sw) - center

The -1 center weight keeps explicit Euler stable at Da=1, dt=1; the -4-center
5-point form diverges at these rates. Neighbor reads wrap toroidally,
matching the wrapping particle world.

Which reaction runs is read from the `ReactionParams` uniform, as a value
from a named constant set: reading it from a uniform makes a second reaction
a new branch in this file rather than a second pipeline. `REACTION_GRAY_SCOTT`
is the only value any code writes; a second reaction's parameters grow
`ReactionParams` in the change that reads them.

Channels: `.r` = activator (A), `.g` = inhibitor (B). The `.b` and `.a`
channels are reserved for a multi-channel reaction and are carried through
untouched — see [field-resolve.wgsl](#field-resolvewgsl) for why they cost
nothing.

## forces.wgsl - Force Computation Shader

### What It Does

Computes inter-particle forces using spatial grid acceleration. For each particle:

1. **Find grid cell** - Determine which cell the particle occupies
2. **Iterate 5 half-neighbor cells** - Same cell + 4 neighbors below/right (avoids double-counting pairs)
3. **Compute forces** - For each nearby particle:
   - Calculate toroidal distance
   - Apply species-based attraction/repulsion
   - Accumulate force into velocity delta
4. **Mouse attraction** - Add force toward mouse cursor (if mouse is down)
5. **Write output** - Store velocity deltas and density

### Algorithm Parity

This shader implements particle life force computation in WGSL. Every force calculation, distance clamp, and toroidal wrap follows the standard particle life algorithm.

### Buffer Layout

Each particle is stored as a single 32-byte block containing all its data. This "Array-of-Structs" layout keeps each particle's position, velocity, and species together in memory, which is faster than scattering the data across separate arrays:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                         Particle Struct (32 bytes)                          │
├──────────┬──────────┬───────┬───────────────────────────────────────────────┤
│  Offset  │  Field   │ Size  │ Description                                   │
├──────────┼──────────┼───────┼───────────────────────────────────────────────┤
│    0     │  pos.x   │  4    │ X position (f32)                              │
│    4     │  pos.y   │  4    │ Y position (f32)                              │
│    8     │  vel.x   │  4    │ X velocity (f32)                              │
│   12     │  vel.y   │  4    │ Y velocity (f32)                              │
│   16     │  species │  4    │ Species ID (u32, below MAX_SPECIES)           │
│   20     │  density │  4    │ Colony density: same-species, smoothed (f32)  │
│   24     │sphDensity│  4    │ SPH kernel density, fluid-private (f32)       │
│   28     │crowdDens.│  4    │ Crowd density: species-blind, smoothed (f32)  │
└──────────┴──────────┴───────┴───────────────────────────────────────────────┘

Why 32 bytes:
  • Two particles fit in one 64-byte CPU cache line
  • Four particles fit in one 128-byte GPU cache line
  • All fields naturally aligned (f32/u32 at 4-byte boundaries)
  • Reading one particle brings all its data into cache at once

Buffer Bindings (forces.wgsl):
┌───────┬──────────────────────────┬──────────────────────────────────────────┐
│ Bind  │ Type                     │ Purpose                                  │
├───────┼──────────────────────────┼──────────────────────────────────────────┤
│   0   │ uniform SimParams        │ world size, mouse, attraction matrix     │
│   1   │ storage Particle[]       │ particlesSorted (read)                   │
│   2   │ storage u32[]            │ sortedToOriginal (read)                  │
│   3   │ storage u32[]            │ cellStartOffsets (read)                  │
│   4   │ storage u32[]            │ cellParticleCounts (read)                │
│   5   │ storage atomic<i32>[]    │ velocityDeltaFixed (read/write)          │
│   6   │ storage atomic<i32>[]    │ densityDeltaFixed (read/write)           │
│   7   │ storage atomic<i32>[]    │ crowdDensityDeltaFixed (read/write)      │
│   8   │ storage atomic<i32>[]    │ velocityCoarseFixed (layout only)        │
└───────┴──────────────────────────┴──────────────────────────────────────────┘

Fixed-Point Atomics (why integers instead of floats?):
  When multiple GPU threads update the same particle's velocity simultaneously,
  we need "atomic" operations that don't corrupt data. GPUs only support atomic
  integers, so we store velocities as integers (×65536), then convert back to
  floats in the integrate pass. This is a common GPU programming pattern. The
  fluid splits each integer across this fine word and a coarse word, since a
  full crowd of fluid pairs exceeds one i32 (modules/fixed_point.wgsl).
```

### Performance

**Expected:** < 1ms for 64K particles on modern GPU

**Workgroup size:** 64 threads per workgroup (configurable)

**Memory bandwidth:** ~50-200 reads per particle (depends on density)

Profile with:
```javascript
const querySet = device.createQuerySet({
  type: 'timestamp',
  count: 2,
});
```

## Integration

### Prerequisites

Before running force computation:

1. **Pass 1** — `bin-count.wgsl` populates `cellCounts[]`
2. **Pass 2** — `prefix-sum*.wgsl` computes `cellOffsets[]` via parallel scan
3. **Pass 3** — `bin-scatter.wgsl` copies particles into `particlesSorted[]`

### After Force Computation

**Pass 5** — See `integrate.wgsl`

Key operations:
- Rejoin the fine and coarse velocity words, convert to floats (scale factor
  65536), and multiply by the substep's frame factor
- Apply velocity deltas and friction
- Euler integration for position update
- Toroidal wrap at world boundaries

## Constants

A shader constant reaches WGSL one of two ways, and neither lets this file
restate its value.

`MAX_SPECIES` is generated: `tools/wgsl_bundle.nim` writes it into
`modules/particle.wgsl` from `memory_layout.MAX_SPECIES`, so the species
ceiling has one home and every shader indexing by species imports it.

Every tuned constant arrives as a `{{TUNABLE_*}}` placeholder the bundler
substitutes from `src/shader_config.nim` — `MIN_DISTANCE_SQ` in
`forces.wgsl`, the SPH pressure scales in `forces-sph.wgsl`, the glow curve
in `glow.wgsl`. Read the value in `shader_config.nim`, where it sits beside
the conditions it was measured under.

## Toroidal Topology

The simulation world wraps around like Pac-Man — particles leaving the right edge reappear on the left:

- Particles near the right edge see neighbors on the left edge
- No boundary artifacts or edge repulsion
- Maintains energy conservation

Implementation:
- Grid cells wrap: if `cellY < 0`, wrap to `cellY + gridH`
- Position offset applied: `wrapY = -H` when wrapping top→bottom
- Distance calculation uses wrapped coordinates

## Debugging

### Common Issues

**1. No forces computed**
- Check `cellCounts[]` is non-zero after Pass 1
- Verify `cellOffsets[]` and `particlesSorted[]` from Pass 2/3
- Ensure the grid build, forces, and integrate dispatch in sequence each frame (`src/sim_registry.nim` holds the order)

**2. Particles explode**
- Check `dt` is reasonable (0.001 - 0.05)
- Verify `fMul` isn't too large (typically 0.1 - 2.0)
- Ensure `MIN_DIST_SQ` clamps minimum distance

**3. Uniform density / no attraction**
- Check attraction matrix has non-zero values
- Verify species indices are below the active species count
- Ensure `rMax` matches expected interaction radius

### Validation

Verify GPU output against expected physics behavior:

```javascript
const tolerance = 1e-4;

for (let i = 0; i < particleCount; i++) {
  const vx = vxDeltaGPU[i];

  if (!Number.isFinite(vx)) {
    console.error(`NaN/Inf at particle ${i}: vx=${vx}`);
  }
}
```

Check for NaN/Inf propagation and energy conservation.

## Future Optimizations

### Shared Memory Caching
Load grid cells into workgroup shared memory to reduce global memory bandwidth:

```wgsl
var<workgroup> sharedParticles: array<vec2<f32>, 256>;
```

**Expected speedup:** 1.5-2× for dense particle distributions

### Adaptive Grid Resolution
Switch to finer grid when particles cluster:

```wgsl
if (density > threshold) {
  gridSize *= 2;
}
```

### Multi-Scale Grid (Quadtree)
Use hierarchical grid for variable-density simulations.

## References

- **Memory Layout:** `src/memory_layout.nim` (single source of truth for buffer offsets)
- **Particle Struct:** `web/shaders/modules/particle.wgsl`, generated from `src/gpu_types.nim`
- **WebGPU Spec:** https://www.w3.org/TR/webgpu/
- **WGSL Spec:** https://www.w3.org/TR/WGSL/

## Learn More

### WebGPU Fundamentals

- [GPUComputePassEncoder (MDN)](https://developer.mozilla.org/en-US/docs/Web/API/GPUComputePassEncoder) — Interface for encoding compute pass commands; explains passes as sequential GPU execution steps
- [GPUBuffer (MDN)](https://developer.mozilla.org/en-US/docs/Web/API/GPUBuffer) — GPU memory blocks for storing data; covers mapping, usage flags, and lifecycle
- [dispatchWorkgroups (MDN)](https://developer.mozilla.org/en-US/docs/Web/API/GPUComputePassEncoder/dispatchWorkgroups) — How workgroup counts and sizes determine total thread invocations
- [WebGPU Compute Shader Basics](https://webgpufundamentals.org/webgpu/lessons/webgpu-compute-shaders.html) — Comprehensive tutorial covering workgroups, thread IDs, and parallel execution

### WGSL Reference

- [Atomic Types (Tour of WGSL)](https://google.github.io/tour-of-wgsl/types/atomics/atomic-types/) — Thread-safe integer operations; explains `atomic<i32>` and `atomic<u32>` usage restrictions
- [Atomic Functions (WebGPU.rocks)](https://webgpu.rocks/wgsl/functions/synchronization-atomic/) — Quick reference for `atomicAdd`, `atomicLoad`, barriers, and other synchronization primitives

### GPU Programming Concepts

- [Parallel Prefix Sum (GPU Gems 3)](https://developer.nvidia.com/gpugems/gpugems3/part-vi-gpu-computing/chapter-39-parallel-prefix-sum-scan-cuda) — Canonical reference for scan algorithms; covers work-efficient implementation and bank conflict avoidance
- [AoS and SoA Memory Layouts (NVIDIA Forums)](https://forums.developer.nvidia.com/t/structures-of-arrays-vs-arrays-of-structures/13581) — Trade-offs between Array-of-Structs and Struct-of-Arrays for GPU memory coalescing
- [Atomic Float Workarounds](https://unlimited3d.wordpress.com/2020/01/06/atomic-float-arithmetic-on-gpu/) — Why GPUs lack native float atomics and common workarounds including fixed-point scaling
- [Periodic Boundary Conditions (Oregon State)](http://sites.science.oregonstate.edu/~landaur/CPUG/CPlab/MoleDynam/periodic.html) — Toroidal wrap-around for particle simulations; explains the torus topology used in molecular dynamics

## License

Same as parent project (see root LICENSE file).
