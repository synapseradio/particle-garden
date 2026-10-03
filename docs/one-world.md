# One world

There is one world. Species forces, fluid pressure, and chemistry all run in it,
at once and in any proportion, so each arrives as a continuous **strength**
rather than a switch. Zero counts as an ordinary value of a strength. A world
with no fluid runs its fluid strength at zero, reached by moving a slider, and
differs in no kind from a world running a little fluid.

This document guides adding a coupling. Read `src/sim_registry.nim` alongside it
— that file holds the authority, this holds the map.

## The six strengths

`WorldCouplings` in `src/sim_registry.nim` holds six floats. Each names a live
simulation parameter the panel writes through the ordinary descriptor path, and
`couplingsOf` in `src/ui/state/sim_config.nim` reads all six off
`SimulationState` on demand, so nothing keeps a second copy that could disagree.

| Strength | Parameter | What it scales | Shader |
|---|---|---|---|
| `forces` | `forceStrength` | species attraction and repulsion, reaching the shader as `params.forceMultiplier` | `forces.wgsl` |
| `fluid` | `fluidStrength` | the SPH pass's whole per-pair velocity contribution, pressure and smoothing together | `forces-sph.wgsl` |
| `deposit` | `rdDeposit` | how much each particle secretes into the chemical field | `field-deposit.wgsl` |
| `fieldForce` | `rdFieldForce` | how hard the field's gradient steers particles | `field-force.wgsl` |
| `bodies` | `bodiesStrength` | everything a body says to the particles, proximity and enclosure together — and so, through the reaction, everything the particles say back | `body-force.wgsl`, `body-integrate.wgsl` |
| `longRange` | `longRangeStrength` | the impulse the mesh's solved potential gives each particle, and so everything the seven-dispatch chain that ends in that impulse produces | `lr-deposit.wgsl`, `lr-fft-rows.wgsl`, `lr-fft-cols.wgsl`, `lr-kernel.wgsl`, `lr-force.wgsl` |

Every one of those six ranges reaches zero. A static loop at the bottom of
`src/config_ranges.nim` fails the build if a coupling strength's floor sits
anywhere else, so each coupling can be switched off through its own slider.

`sim_config.worldCouplings` carries the derived value to the executor, and
`webgpu_compute.setCouplings` adopts it: it rebuilds the frame description when a
strength crosses zero, and does nothing when a slider moves within its range.

## The frame asks exactly one question of a strength: is it zero

`acts` in `sim_registry.nim` holds the only comparison in the frame path.
Nothing reads a magnitude, tests a threshold, or branches on a combination. A
strength one part in a billion above zero dispatches exactly what a strength of
one dispatches, and `tests/test_sim_registry.nim` asserts that directly, so a
`> 0.001` cannot slip back in as a mode with a floating-point door.

## Which passes a strength may skip

A strength may skip a pass only when it multiplies **everything** that pass
produces. Where a pass also produces something no strength scales, skipping it
removes an output the strength never owned and the world jumps at zero. Passes
therefore divide in two.

**World-intrinsic passes run at every setting of every strength.** The grid
triad (`binCount` and the three prefix-sum stages) with `binScatter`, the
neighbour sweep in `forces.wgsl`, `fieldResolve`, the field clock's Gray-Scott
substeps, and `integrate`. These make up what the world is.

**Coupling-owned passes drop out at exactly zero.** `forcesSph` under `fluid`,
`fieldDeposit` under `deposit`, `fieldForce` under `fieldForce`, `bodyForce`
and `bodyIntegrate` under `bodies`, and the long-range chain's seven dispatches
(the "Long Range Solve" node's six, then `lrForce`) under `longRange`. Each strength multiplies
its pass's entire output.

### Forces are the asymmetric case

`forces.wgsl` carries three things: the species force, scaled inside the shader
by `params.forceMultiplier`; the per-particle colony density the renderer reads
for dot size, brightness and glow radius; and the mouse and blast input. Only
the species force belongs to a coupling. So the
pass runs world-intrinsic, no force strength may skip it, and the neighbour
sweep runs even in a world where no forces act. The frame pays that price
rather than paying a discontinuity, and the test suite asserts the arrangement
instead of leaving it assumed.

Past the crowd onset a particle keeps `onset / density` of its attraction, on
top of the crowding attenuation. The fade is part of the pair law rather than a
coupling: one onset for the whole world, read in the world's own mean crowd
density, and local in that it depends only on the particle's own density.
Repulsion is untouched, and nothing pushes a packed crowd apart: at force
strength zero a crowd a gesture packed stays packed until something moves it.

Three densities keep that split clean. `density` at particle offset 20 measures
same-species proximity and leaves the physics through the intrinsic sweep alone;
`sphDensity` at offset 24 is the fluid's kernel-weighted, species-blind reading,
private to its equation of state; `crowdDensity` at offset 28 counts every
neighbour the spatial hash counts, and both the onset fade and the crowding
attenuation read it. One field carrying two of them would make the glow track the
fluid, and zeroing the fluid would then drop the density the renderer needs — the
jump-at-zero reappearing in the density channel. The crowd channel splits off the
colony one for a different reason: a cell filled by a mixed blob costs exactly what
a cell filled by one species costs, so a reading of that cost cannot come from a
species-gated signal.

The two readers answer different questions of the same number. The onset fade
asks whether the crowd is past its onset, and thins attraction if it is; no
coupling strength scales that answer. Crowding asks how much of its attraction a
particle keeps at this density, and a slider scales that one.

### The field belongs to the world

`fieldResolve` and the Gray-Scott substeps run unguarded. A field frozen
mid-pattern at zero deposit and breathing again one epsilon above it would be a
mode, and a visible one. What chemistry's strengths own is the two couplings
*between* particles and field: the deposit going in, the gradient force coming
out.

The ping-pong parity sharpens this. `fieldResolve` is itself one stage of the
field's texture swap, so a frame performs `1 + steps` swaps in total, where
`steps` is the field clock's count for that frame
(`field_core.advanceFieldClock`). `field_core.nim`'s `FieldSteps` type admits
only odd counts, so that total comes out even by construction — the live
field always lands back on the texture the renderer, `fieldForce`, and the
next frame's resolve all read.
Skipping `fieldResolve` at zero deposit would remove one swap and strand the
field on the texture nothing looks at.

## The frame is data

`buildFrame(couplings)` returns a `FrameDescription` — a `seq[FrameNode]`, where
a node takes one of three shapes:

- `fnkClearBuffer` — zero a `SimBuffer` at the encoder level.
- `fnkCopyBuffer` — copy one `SimBuffer` into another.
- `fnkComputePass` — a labelled, profiler-slotted group of dispatches.

`webgpu_compute.nim` walks that sequence and encodes it. The description carries
no GPU handles, which lets the whole pass list be asserted in a native test with
no GPU present.

Read it as a union over independent strengths, never as a table of worlds. The
intrinsic sequence always appears and always in the same order; each `acts(...)`
guard inserts one coupling's pass into it. Strip the coupling-owned keys from any
frame and exactly the intrinsic sequence remains, and
`tests/test_sim_registry.nim` states it that way — as a derivation rather than a
list — so a further coupling cannot reintroduce enumeration by accident.

Dispatch sizes stay symbolic (`DispatchSize`), resolved by the executor each
frame, so particle-count and grid-size changes never rebuild the description.

**Substepping is an executor loop, not frame nodes.** The executor encodes the
same description N times into one command encoder, and only a world running fluid
asks for more than one pass. A frame description always holds one substep's worth
of work.

### The order a frame composes in

1. Clear `sbVelocityDelta`, `sbVelocityCoarse`, `sbDensityDelta`,
   `sbSphDensityDelta`, `sbCrowdDensityDelta`, `sbFieldAlive`, `sbBodyAccum`,
   `sbLrDensity` and `sbGridCounts`.
2. **Grid Build** — `binCount`, then `prefixLocal`, `prefixBlocks`,
   `prefixFinal`.
3. Copy `sbGridOffsets` into `sbFillPointers`, which `binScatter` consumes as
   its running write cursors.
4. **Physics** — `binScatter`, then `forces`.
5. **Fluid** where `fluid` acts — `forcesSph`.
6. **Long Range Solve** where `longRange` acts — `lrDeposit`, the forward
   transforms, `lrKernel`, the inverse transforms.
7. **Deposit** where `deposit` acts — `fieldDeposit`.
8. **Field (RD)** — `fieldResolve`, then the field clock's step count of
   substeps alternating `rdStepToFront` and `rdStepToTrail`.
9. **Field Force** where `fieldForce` acts — `fieldForce`.
10. **Long Range Force** where `longRange` acts — `lrForce`.
11. **Bodies** where `bodies` acts — `bodyForce`, then `bodyIntegrate`.
12. **Integrate** — `integrate`.

`integrate` closes every frame because it reads the summed deltas and moves
particles, so every contributor must already have run. It sits in its own compute
pass because the field passes have to come between it and the force pass, and one
pass cannot be in two places.

## One pipeline set

`allShaderSpecs()` in `src/shader_manifest.nim` registers every compute shader at
init, with no per-world subset. Timing decides this rather than tidiness.
Rebuilding the frame description is pure sequence construction and costs nothing;
creating a pipeline means fetching WGSL over HTTP and compiling it. Registering
only the couplings currently acting would turn a slider leaving zero into an
asynchronous operation, and the frames between the slider moving and the pipeline
arriving would dispatch against a missing dictionary entry. One compile per
shader at startup buys every strength change synchronously.

It also keeps the manifest free of enumeration. No per-world list exists to fall
out of step with `buildFrame`, and `tests/test_shader_manifest.nim` asserts the
relation that remains: every key any frame dispatches is registered, and no key
is registered twice.

## Delta buffers have one reset owner

The velocity impulses accumulate per particle and per reference frame as
fixed-point integers in two words, a fine `velocityDelta` and a coarse
`velocityCoarse`, each two `i32` per particle. Five writers contribute:
`forces`, `forcesSph`, `fieldForce`, `bodyForce` and `lrForce`. All five add to
the fine word, except that `forces` writes its species pair force to two words
of its own in the crowd delta buffer, so `integrate` can apply the step limit to
that force and to nothing else. `forcesSph` also splits an integer and adds its
high bits to the coarse word, since a full crowd of fluid pairs exceeds one
`i32` 1 335 times over. `integrate` rejoins the words and applies the frame
factor once (`web/shaders/src/integrate.wgsl`), and `src/config_ranges.nim`
asserts that every word holds a full crowd at the range maxima.

`buildFrame` clears every delta buffer once at the top of the frame, and every
contributor accumulates only. The rule for any new pass that writes a delta
buffer:

> Use `atomicAdd`. Never `atomicStore`, never a plain store. The frame has
> already cleared the buffer; a store erases whatever ran before you.

A pass that self-resets in its own prologue works while exactly one contributor
runs per frame, and breaks the moment two do — whichever runs second erases the
first. That is why the reset lives in the frame.

The clears are encoder-level operations interleaved into the same ordered command
stream as the compute passes, so a clear preceding a dispatch is ordered before
it rather than racing it.

Both delta buffers get cleared every frame even when nothing writes them. One
encoder operation removes a whole class of question about what the previous frame
left behind.

`sbFieldDeposit` stays self-resetting: `fieldResolve` zeroes each cell as it
consumes it. That is also what makes skipping the deposit at zero exact rather
than merely cheap — the buffer a skipped deposit leaves behind already holds
zero.

`sbBodyAccum` follows the same rule from the other side. `bodyForce` folds the
negation of every impulse it hands a particle, and the torque that impulse
carries about the body's centre, into three atomic `i32` per body; `bodyIntegrate`
reads that sum and resets nothing, so the frame clears it with the other delta
buffers. Its two fixed-point scales are its own rather than `velocityDelta`'s:
one body's word can take a contribution from every particle in the world in one
dispatch, where a particle's word only ever takes its own, and a static
assertion in `src/body_core.nim` relates the particle budget, the largest
contribution the ranges admit and the scale, failing the compile if their
product leaves `int32`.

`sbLrDensity` is the long-range mesh's charge accumulator, one `i32` per cell
per species, filled by four `atomicAdd`s per particle in `lr-deposit.wgsl`. It
clears on the cadence of the pass that fills it — `fncOncePerFrame`, like the
solve — because the executor encodes the description once per substep, and a
per-substep clear would empty the grid under a solve that had already read it.
Its fixed point is its own (`LR_DENSITY_SCALE` in `src/long_range_core.nim`),
coarser than the velocity deltas' so that the whole particle budget can land in
one cell without wrapping an `i32` negative. The two spectra and the potential
take no clear at all: every cell of each is written before it is read on the
same frame.

## Adding a coupling

Every step below has an existing example to copy. `bodiesStrength` and
`longRangeStrength` are the most recent couplings to arrive and touch all of
them.

Settle the multiplier question before writing any guard. Does your strength scale
everything its pass produces? If it does, the pass is coupling-owned and may be
skipped at zero. If the pass also writes something no strength scales — a
measurement, a user input, a texture the renderer samples — the pass is
world-intrinsic, the strength acts inside the shader, and the frame never changes
shape.

**A coupling may own a chain rather than a pass, and the same rule decides it.**
`longRange` guards seven dispatches and four buffers (`sbLrDensity`, the two
spectra and `sbLrPotential`) between the particles and the impulse it finally
writes: six dispatches solve the potential, and `lrForce` turns it into the
impulse. A chain is skippable when nothing outside it
reads any intermediate product: then its only output is the one the strength
multiplies, and the whole chain answers the single-pass question as a unit.
Give one pass of that chain a reader outside it — a renderer sampling the mesh
density, a probe reading a spectrum — and the chain divides. Everything up to
that reader becomes world-intrinsic, and the strength stops multiplying
everything the chain produces, which is the jump at zero arriving by the back
door.

**1. `src/config_ranges.nim` — give the strength a range whose floor is zero.**
The static loop at the bottom of that file fails the build otherwise.

**2. `src/ui/state/simulation_state.nim` — add the field and its default** to
`SimulationState` and `initSimulationState`.

**3. `src/ui/api/param_descriptor.nim` — add a `floatParam` in the right group.**
That table is the whole panel surface: `gardenAPI.descriptor()` serves it and the
panel builds the slider from it. Lead the section with the strength and put the
parameters describing the coupling's character below it, the way `fluidStrength`
leads the `fluid` group.

A descriptor promises a control; `web-ui/src/components/Panel.tsx` decides where
it sits. A new group needs a `groupIds("<your-group>")` loop there, or its
sliders never reach the screen. `tests/test_panel_reachability.nim` reads that
file and fails the native suite for any descriptor the panel places by neither
its id nor its group, so forgetting this is a red build rather than a control
nobody can find.

**4. `src/ui/state/sim_config.nim` — read it in `couplingsOf`.** The couplings
are derived on demand, never stored.

**5. `src/sim_registry.nim` — declare it and dispatch it.** Add the float to
`WorldCouplings`, then guard its dispatch in `buildFrame` with `acts(...)`. Place
it before `integrate`, and relative to the force and field passes according to
what it reads. Add a `PROFILER_SLOT_*` constant mirroring `gpu_profiler.nim` if
it needs a compute pass of its own.

**6. `src/sim_registry.nim` — add it to `sameFrameShape`.** That function
decides whether a write to the simulation state rebuilds the frame; it sits
beside `buildFrame` so a native test can hold the two together. A strength
missing from it crosses zero without the frame noticing.

**7. `src/shader_manifest.nim` — name its shaders.** Add a `ShaderSpec` array and
append it in `allShaderSpecs`. Every key any frame dispatches must appear exactly
once, and `tests/test_shader_manifest.nim` checks both halves of that.

**8. `src/main.nim` — serve them.** Every compute shader is fetched over HTTP at
pipeline-init time and must be registered in the `StaticFiles` table.
Unregistered means unserved means a failed fetch. Render shaders take a different
route and are deliberately absent from that table, as `web/shaders/README.md`
explains.

**9. `src/webgpu_compute.nim` — bind it.** For each new pipeline add an
`EXPECTED_BIND_GROUP_ENTRIES_*` constant, a case for its pipeline key in
`getExpectedEntryCount`, and bind-group creation in `createBindGroups` ending in
a `validateBindGroupEntryCount` call. The entry-count constant is not decoration:
a bind group whose count disagrees with its shader's bindings fails GPU
validation at runtime in the browser, and nothing earlier catches it.
`getExpectedEntryCount` returns `-1` for an unregistered key, which is how a
pipeline nobody gave a count announces itself.

**10. Uniforms, if it needs any.** The cheap route spends a pad word in an
existing layout: `fluidStrength` sits at offset 60 of `SimParamsLayout` in
`src/gpu_types.nim` and gets written beside the other per-frame uniforms. A
coupling needing its own block adds a layout table with the standard compile-time
offset validation, a `generateStructModule` call in `tools/wgsl_bundle.nim`,
buffer creation in `initPipelines`, and a per-frame write.
`SpeciesChemistryLayout` is a complete worked example of the second route.

**11. New buffers, if it needs any.** Add the enum value to `SimBuffer` and a
case to `byteLengthFor` in `webgpu_compute.nim`. That function is what the
executor consults to size a clear or a copy, and its `case` is exhaustive — a
missing entry is a compile error rather than a silently uncleared buffer. Get the
element size right: `sbVelocityDelta` is `particleCount * 8`, not `* 4`, because
it holds two `i32` per particle.

**12. Accumulate, never store.** See the rule above.

**13. `src/preset.nim` — carry it.** Add the field to `PresetSettings`, its
default to `defaultSettings`, its clamp to `validateSettings`, and its line to
`toJson`. `LEGACY_MODE_COUPLINGS` gains no row: a mode that never existed cannot
have written a preset.

**14. Tests.** `tests/coupling_space.nim` builds `ALL_COUPLINGS` from nested
loops over `COUPLING_OFF` and `COUPLING_ON`; add a level and every "for every
world" invariant in `tests/test_sim_registry.nim` and
`tests/test_shader_manifest.nim` widens to cover your coupling. Then pin the
coupling itself: add its pipeline key to the `KNOWN` list, and either to
`WORLD_INTRINSIC_SEQUENCE` if the pass is intrinsic, or — if it is
coupling-owned — to the strip list in "no world enumerates" plus a skip test in
"A Strength At Zero Skips Its Own Pass And Nothing Else". The range floor is
covered for free by `config_ranges`'s loop.

Nothing in that list opens a mode. The panel gains a slider at step 3 and the
world gains a pass at step 5, and no code anywhere names the combination.

## Presets are points in this world

A preset records a point in the one world's parameter space. The current schema
— v4, `CURRENT_SCHEMA_VERSION` in `src/preset.nim` — carries the six strengths
among its ordinary settings and names no mode.

`LEGACY_MODE_COUPLINGS` in `src/preset.nim` is the only table in the codebase
that names a mode, and it describes files rather than the model: the v1 branch of
`migrate` reads it to translate a pre-2.0 preset's mode into the strengths that
mode meant. Translation rather than subtraction, because v1 serialized every
scalar unconditionally — a v1 "particle-life" preset carries a nonzero
`rdDeposit` from a slider that sat at its default while the mode hid it, so
loading it untranslated would switch chemistry on in a world that never ran any.

The starter presets are the six named Gray-Scott regimes, built in `web_api.nim`
from `config_ranges.RD_REGIMES` so a starter lands exactly on a notch the feed
and kill sliders already draw. Each runs forces and chemistry together at the
default force strength, carrying the deposit its own morphology needs — Worms and
Coral do not ignite at the default deposit at all.

## The climate drifts as a tour of the named regimes

`climate_core.nim` advances a weather: a closed tour of waypoints. Each weather
runs as a Tour row of the control matrix (`CLIMATE_TOUR_ID` and
`FORCE_WEATHER_TOUR_ID` in `src/ui/input/shipped_mapping.nim`). Every frame
`flushMatrix` advances each running tour's phase and writes every toured
parameter, and `applyMatrixWrites` in `src/web_api.nim` applies the writes
through the same clamp a slider drag takes. The sliders move where a player can
watch them, so the drift stays legible as weather rather than reading as the
simulation changing on its own.

Most of the feed/kill rectangle produces nothing worth looking at; the named
regimes exist precisely because interesting parameter space is sparse. A drift
that wandered the box at random would spend most of its time in dead or flooded
parameter space and read as a broken feature. The climate path instead loops
through the regime coordinates in `RD_REGIMES` order, so the weather visits
every regime the panel names and nothing else.

One tour serves many tables. `tourAt` interpolates any table whose waypoints
are float coordinates indexed by that weather's own axis enum, so a weather
over different parameters — four force parameters, say — supplies a table and
four axis names and reuses the same advance, easing and wrapping. The proofs
that any such table stays in range (convexity of the parameter box) and moves
without velocity corners (smoothstep easing) live beside the code in
`climate_core.nim`, and `tests/test_climate_core.nim` exercises both over
tables of different arities.

## The world lights its own bodies on a cadence

`body_core.nim` carries a second self-mover, and it runs on the same clock as the
weathers: a phase advanced from the frame loop on capped wall-clock delta, never
the `timeScale`-scaled dt, so a rate of one body a second means a second at any
speed and a stalled frame neither ages a body nobody watched nor fires a burst to
catch up.

Where the climate walks parameters a user can watch move, the generator makes
events: `bodyIgnitionRate` says how often, and a seeded `uint64` sequence says
where each body goes and what shape it takes. Seeded rather than sampled from a
runtime source, so `tests/test_body_core.nim` can assert the bodies the world
lights rather than merely that it lit one.

Two properties are worth stating because both are easy to break:

- The cadence reads its own rate and the clock, and never the `bodies` strength.
  `acts` stays the one place a strength is compared to anything, and a body lit
  into a world at zero strength costs a slot and moves nothing.
- Every ignition restarts the cadence, whoever made it. A player's gesture takes
  the sequence's next shape and keeps its own point, so the world does not fire
  on top of a gesture and the two kinds of body look alike.

## Facts about the field that are easy to get wrong

These are measured, and each is the opposite of what first-principles reasoning
suggests. The measurements live in `tests/test_field_core.nim`.

**Chemotactic collapse lives in the product of tropism and deposit, not in either
alone.** Sweeping tropism with the deposit at its ceiling finds no collapse at a
thousand times the shipped bound. Widening the deposit axis finds the boundary
immediately. `RD_DEPOSIT_MAX` is what keeps the reachable range safe;
`TROPISM_MAX` is the second line. Because the two multiply, anything that raises
the deposit ceiling spends the tropism margin too and must re-run the collapse
suite.

**Gray-Scott saturates against deposit amplitude but not against concentration.**
Its `(feed+kill)*B` sink grows linearly in B, so raising a *uniform* deposit
tenfold barely moves the field's peak. Concentrating the same deposit is a
different matter: that raises the rate per cell, and past a threshold the
autocatalytic `A*B^2` term outruns the sink and the peak runs away. Reasoning
from "Gray-Scott bounds its own inhibitor" to "no collapse is possible" is the
specific mistake this sentence exists to prevent.

**Three of the six named regimes are deposit-sustained by nature.** Spots,
Mitosis and Waves have no unforced attractor at all — at their low feed a nucleus
cannot sustain itself without continuous deposit, so those patterns exist
*because* particles feed them. Worms and Coral do have unforced attractors, but
their basin is narrow enough that a weak nucleus dies at those coordinates and
the deposit's strength, not the reaction, decides whether they appear.

**Coherence, not magnitude, ignites the field.** A single-cell deposit fails to
ignite at any amplitude the slider offers; the same total deposit spread over a
splat radius succeeds at the default. That is why the deposit splats over a
kernel and why the kernel is normalized — widening it redistributes, it never
amplifies.
