# One world

There is one world. Species forces, fluid pressure, and chemistry all run in it,
at once and in any proportion, so each arrives as a continuous **strength**
rather than a switch. Zero counts as an ordinary value of a strength. A world
with no fluid runs its fluid strength at zero, reached by moving a slider, and
differs in no kind from a world running a little fluid.

This page holds the model. The frame itself is data in `src/gpu/sim_registry.nim`
(`NODES`, `FRAME`, `buildFrame`), and the compiler and the native tests there
hold its order, its owners and its resets.

## The six strengths

`WorldCouplings` in `src/gpu/sim_registry.nim` holds six floats. Each names a live
simulation parameter the panel writes through the ordinary descriptor path, and
`couplingsOf` in `src/control/sim_config.nim` reads all six off
`SimulationState` on demand, so nothing keeps a second copy that could disagree.

| Strength | Parameter | What it scales |
|---|---|---|
| `forces` | `forceStrength` | species attraction and repulsion, reaching the shader as `params.forceMultiplier` |
| `fluid` | `fluidStrength` | the SPH pass's whole per-pair velocity contribution, pressure and smoothing together |
| `deposit` | `rdDeposit` | how much each particle secretes into the chemical field |
| `fieldForce` | `rdFieldForce` | how hard the field's gradient steers particles |
| `bodies` | `bodiesStrength` | everything a body says to the particles, proximity and enclosure together, and so, through the reaction, everything the particles say back |
| `longRange` | `longRangeStrength` | the impulse the mesh's solved potential gives each particle, and so everything the chain that ends in that impulse produces |

Every one of those six ranges reaches zero. A static loop at the bottom of
`src/world/config_ranges.nim` fails the build if a coupling strength's floor sits
anywhere else, so each coupling can be switched off through its own slider.

`webgpu_compute.setCouplings` adopts the derived value and rebuilds the frame
description when a strength crosses zero (`sameFrameShape`), and does nothing
when a slider moves within its range. Every pipeline is compiled once at
startup, so a strength leaving zero never waits on a shader fetch.

## The frame asks exactly one question of a strength: is it zero

`acts` in `sim_registry.nim` holds the only comparison in the frame path.
Nothing reads a magnitude, tests a threshold, or branches on a combination. A
strength one part in a billion above zero dispatches exactly what a strength of
one dispatches, and `tests/test_sim_registry.nim` asserts that directly, so a
`> 0.001` cannot slip back in as a mode with a floating-point door.

Read the frame as a union over independent strengths, never as a table of
worlds: strip the coupling-owned nodes from any frame and exactly the
world-owned sequence remains.

## Which passes a strength may skip

A strength may skip a pass only when it multiplies **everything** that pass
produces. Where a pass also produces something no strength scales, skipping it
removes an output the strength never owned and the world jumps at zero. Passes
therefore divide in two.

**World-owned passes run at every setting of every strength.** The grid build
with `binScatter`, the neighbour sweep in `forces.wgsl`, `fieldResolve`, the
field clock's Gray-Scott substeps, and `integrate`. These make up what the world
is.

**Coupling-owned passes drop out at exactly zero.** `forcesSph` under `fluid`,
`fieldDeposit` under `deposit`, `fieldForce` under `fieldForce`, `bodyForce` and
`bodyIntegrate` under `bodies`, and the long-range chain under `longRange`. Each
strength multiplies its pass's entire output.

**A coupling may own a chain rather than a pass, and the same rule decides it.**
A chain is skippable when nothing outside it reads any intermediate product:
then its only output is the one the strength multiplies, and the whole chain
answers the question as a unit. The long-range chain's solve and `lrForce` pass
this test. Give one pass of a chain a reader outside it, such as a renderer
sampling the mesh density or a probe reading a spectrum, and the chain divides.
Everything up to that reader becomes world-owned, and the jump at zero arrives
by the back door.

### Forces are the asymmetric case

`forces.wgsl` carries three things: the species force, scaled inside the shader
by `params.forceMultiplier`; the per-particle colony density the renderer reads
for dot size, brightness and glow radius; and the mouse and blast input. Only
the species force belongs to a coupling. So the pass is world-owned, no force
strength may skip it, and the neighbour sweep runs even in a world where no
forces act. The frame pays that price rather than a discontinuity.

Past the crowd onset a particle keeps `onset / density` of its attraction, on
top of the crowding attenuation. The fade is part of the pair law rather than a
coupling: one onset for the whole world, read in the world's own mean crowd
density, and local in that it depends only on the particle's own density.
Repulsion is untouched, and nothing pushes a packed crowd apart: at force
strength zero a crowd a gesture packed stays packed until something moves it.

Three densities keep the split clean: `density` (particle offset 20) is
same-species proximity and leaves the physics through the world-owned sweep
alone; `sphDensity` (offset 24) is the fluid's species-blind reading, private to
its equation of state; `crowdDensity` (offset 28) counts every neighbour the
spatial hash counts, and the onset fade and the crowding attenuation both read
it. Sharing one field between the first two would make zeroing the fluid drop
the density the renderer needs. The crowd channel splits off the colony one
because a cell filled by a mixed blob costs what a cell filled by one species
costs, so that cost cannot come from a species-gated signal.

The onset fade asks whether the crowd is past its onset, and no coupling
strength scales that answer. Crowding asks how much attraction a particle keeps
at this density, and a slider scales that one.

### The field belongs to the world

`fieldResolve` and the Gray-Scott substeps run unguarded. A field frozen
mid-pattern at zero deposit and breathing again one epsilon above it would be a
mode, and a visible one. What chemistry's strengths own is the two couplings
*between* particles and field: the deposit going in, the gradient force coming
out.

The ping-pong parity sharpens this. `fieldResolve` is itself one stage of the
field's texture swap, so a frame performs `1 + steps` swaps, where `steps` is
the field clock's count (`field_core.advanceFieldClock`). The `FieldSteps` type
admits only odd counts, so the total is even by construction and the live field
lands back on the texture the renderer, `fieldForce`, and the next frame's
resolve all read. Skipping `fieldResolve` at zero deposit would remove one swap
and strand the field on the texture nothing looks at.

## Delta buffers have one reset owner

Velocity impulses accumulate per particle as fixed-point integers in a fine
`velocityDelta` word and a coarse `velocityCoarse` word. Five writers
contribute: `forces`, `forcesSph`, `fieldForce`, `bodyForce` and `lrForce`. All
add to the fine word, except that `forces` writes its species pair force to two
words of its own in the crowd delta buffer, so `integrate` can apply the step
limit to that force alone. `forcesSph` also adds its high bits to the coarse
word, since a full crowd of fluid pairs exceeds one `i32` 1 335 times over.
`integrate` rejoins the words and applies the frame factor once, and
`src/world/config_ranges.nim` asserts that every word holds a full crowd at the range
maxima.

The frame clears every delta buffer once, at its reset's cadence, and every
contributor accumulates only. The rule for any new pass that writes a delta
buffer:

> Use `atomicAdd`. Never `atomicStore`, never a plain store. The frame has
> already cleared the buffer; a store erases whatever ran before you.

A pass that self-resets in its own prologue works while one contributor runs
per frame, and breaks when two do, because whichever runs second erases the
first. That is why the reset lives in the frame.

Three buffers differ:

- `sbFieldDeposit` resets itself: `fieldResolve` zeroes each cell as it consumes
  it, so skipping the deposit at zero is exact, because the buffer a skipped
  deposit leaves behind already holds zero.
- `sbBodyAccum` takes the frame's clear. Its fixed-point scales are its own, since
  one body's word can take a contribution from every particle in one dispatch;
  a static assertion in `src/core/body_core.nim` fails the compile if the particle
  budget, the largest contribution and the scale overflow `int32`.
- `sbLrDensity` clears once per frame, like the solve it feeds, because a
  per-substep clear would empty the grid under a solve that had already read it.
  The spectra and the potential take no clear: every cell is written before it
  is read in the same frame.

## Adding a coupling

Settle the multiplier question from "Which passes a strength may skip" first:
it decides whether the pass is coupling-owned or the strength acts inside the
shader and the frame never changes shape.

Then add the strength to `WorldCouplings` and `sameFrameShape`, a `Node` member
with a `NODES` row and a `FRAME` step before `integrate`, and a range floor at
zero; the compiler and `tests/test_sim_registry.nim` report what is missing.
Outside the registry, the descriptor entry needs a group `Panel.tsx` places
(`tests/test_panel_reachability.nim` fails otherwise), `couplingsOf` reads the
strength, and `src/world/preset.nim` carries the field. `LEGACY_MODE_COUPLINGS` gains
no row, because a mode that never existed cannot have written a preset.

`tests/coupling_space.nim` builds every world from the strengths, so a new
level widens each "for every world" invariant to cover the coupling; pin it with
a skip test in "A Strength At Zero Skips Its Own Pass And Nothing Else".

## The world lights its own bodies on a cadence

Bodies light on a wall-clock phase, never the `timeScale`-scaled dt, so a stalled
frame neither ages a body nobody watched nor bursts to catch up. Two properties
are easy to break:

- The cadence reads its own rate and the clock, never the `bodies` strength.
  `acts` stays the one place a strength is compared, and a body lit into a world
  at zero strength costs a slot and moves nothing.
- Every ignition restarts the cadence, whoever made it, so the world does not
  fire on top of a gesture.

## Facts about the field that are easy to get wrong

Measured in `tests/test_field_core.nim`; each is the opposite of what
first-principles reasoning suggests.

- **Chemotactic collapse lives in the product of tropism and deposit.** No
  collapse appears sweeping tropism at the deposit ceiling; widening the deposit
  axis finds it at once. Raising `RD_DEPOSIT_MAX` spends the `TROPISM_MAX` margin
  and must re-run the collapse suite.
- **Gray-Scott saturates against deposit amplitude, not concentration.** A
  tenfold uniform deposit barely moves the peak, but the same deposit
  concentrated raises the rate per cell until `A*B^2` outruns the sink.
- **Coherence, not magnitude, ignites the field.** A single-cell deposit fails at
  any amplitude; the same total over a normalized splat kernel succeeds, since
  widening the kernel redistributes and never amplifies.
