# GPU frame performance record

Every row below names a world reachable through the shipped controls. The frame is a union of
world-intrinsic passes plus one node per non-zero coupling strength, composed by `buildFrame`
(`src/sim_registry.nim:222-351`), so a configuration is named by its four coupling strengths and
its particle count.

## Machine and build

| | |
|---|---|
| Machine | Apple M5 Max, 128 GB, macOS 26.5.2, arm64 |
| Browser | Chromium 150.0.7871.46, protocol 1.3 |
| Nim | 2.2.10 |
| Commit | `c1e0934` |

## How the runs were driven

The app exposes no way to select a world from outside itself. `src/app.nim:327-338` reads `n` and
`seed` and nothing else, so every coupling strength is reached through `window.gardenAPI.setParam`
once the page is live.

Serve, from the repository root:

```
python3 scratchpad/main/perf-harness/coop_server.py 8891 web
```

The particle buffers are backed by a `SharedArrayBuffer` (`src/buffers.nim:41`), so the page needs
`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp`. The
harness server supplies both, and it stands apart from the app's own server on 8089, which also
opens a window running a second simulation on the same GPU.

Launch and drive:

```
bun scratchpad/main/perf-harness/run.ts --run <id> --n <count> --seed 42 --duration <seconds> \
  [--set <paramId>=<value> ...] [--set-max <paramId>] [--bloom]
```

which starts

```
/Applications/Chromium.app/Contents/MacOS/Chromium --headless=new --enable-unsafe-webgpu \
  --use-angle=metal --enable-logging=stderr --remote-debugging-port=<free port> \
  --user-data-dir=scratchpad/main/perf-harness/profiles/<id>
```

at `http://127.0.0.1:8891/index.html?n=<count>&seed=42`.

The client waits for `gardenAPI.isReady()`, applies each setting, reads every applied id back
through `getParam`, and exits nonzero on a mismatch, so no number comes from a world that did not
take. Bounds come from `gardenAPI.descriptor()` through `--set-max`, so the harness restates no
range of its own. Both profiler channels are collected, because neither is complete on its own.

## Settling, and what these numbers therefore are

Physics cost tracks clustering. A dispersed world is cheap and a clustered one is not, so a run
reports the state its window happened to reach.

**No run below reached a settled state.** The two 150-second runs make this concrete. At n=128000
the physics trace climbs through the entire window:

```
w1-128k-150          1.08 1.14 0.96 1.39 ... 2.48 2.42 2.83 4.00 6.24 6.53 7.93 7.07 6.59
w1-nocrowd-128k-150  1.03 1.08 0.88 1.04 ... 3.27 4.81 5.69 5.54 6.47 6.34 6.98 6.25 6.48
```

The steepest rise falls in the last third of a 150-second window. Physics at n=128000 measures
0.851-1.471 ms after 30 seconds and 6.529-7.929 ms after 150, so a 30-second figure sits roughly
five times below the same world's 150-second figure, and the 150-second figure is itself still
rising.

Every row states its window length. Read each physics figure as a lower bound on the settled cost
of that configuration, not as the cost.

The settled sample of each run is the last four `[gpu-profile]` entries, reported as an observed
min-max across those four and never as an average. The line emits about every five seconds, so a
30-second window holds six entries and a 150-second window holds twenty-nine.

## Raw per-pass figures

Timestamps attach on the first substep only, so each figure below covers one substep of the frame
it belongs to. The per-frame arithmetic follows in the next table.

| run | window | `particleCount` | `forceStrength` | `fluidStrength` | `rdDeposit` | `rdFieldForce` | `sphSubsteps` | grid | physics | draw | present | field | bloom |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `w0-16k` | 30 s | 16 000 | 0 | 0 | 0 | 0 | 1 | 0.046-0.047 | 0.125-0.128 | 0.238-0.241 | 0.652-0.658 | 1.572-1.680 | 0 |
| `w0-128k` | 30 s | 128 000 | 0 | 0 | 0 | 0 | 1 | 0.054-0.083 | 0.826-1.104 | 0.505-0.728 | 1.650-2.276 | 0.424-0.789 | 0 |
| `w1-16k` | 30 s | 16 000 | 1.0 | 0 | 0.02 | 7.5 | 1 | 0.046-0.047 | 0.143-0.173 | 0.222-0.232 | 0.664-0.694 | 1.671-1.788 | 0 |
| `w1-128k` | 30 s | 128 000 | 1.0 | 0 | 0.02 | 7.5 | 1 | 0.079-0.089 | 0.851-1.471 | 0.361-0.668 | 1.155-1.977 | 0.515-0.842 | 0 |
| `w1-128k-150` | 150 s | 128 000 | 1.0 | 0 | 0.02 | 7.5 | 1 | 0.018-0.019 | 6.529-7.929 | 0.497-0.512 | 2.901-3.291 | 0.438-1.202 | 0 |
| `w2-16k` | 30 s | 16 000 | 1.0 | 1.0 | 0.02 | 7.5 | 2 | 0.046-0.047 | 0.175-0.177 | 0.219-0.221 | 0.640-0.643 | 1.678-1.791 | 0 |
| `w2-128k` | 30 s | 128 000 | 1.0 | 1.0 | 0.02 | 7.5 | 2 | 0.045-0.078 | 0.813-1.053 | 0.341-0.421 | 1.004-1.303 | 0.449-0.672 | 0 |
| `w3-128k` | 30 s | 128 000 | 1.0 | 1.0 | 0.02 | 7.5 | 3 | 0.047-0.068 | 0.805-0.975 | 0.334-0.384 | 0.986-1.183 | 0.446-0.513 | 0 |
| `w1-bloom-128k` | 30 s | 128 000 | 1.0 | 0 | 0.02 | 7.5 | 1 | 0.068-0.097 | 0.933-1.544 | 0.400-0.730 | 0.737-1.543 | 0.487-0.948 | 0.886-1.779 |
| `w1-nocrowd-128k-150` | 150 s | 128 000 | 1.0 | 0 | 0.02 | 7.5 | 1 | 0.018-0.027 | 6.245-6.984 | 0.479-0.482 | 2.981-3.140 | 0.439-1.318 | 0 |

Every column above is the value read back through `getParam` after the run's settings were applied,
not the value requested.

The `w1-*` rows applied nothing at all. They are the shipped defaults
(`src/ui/state/simulation_state.nim:90-122`), so the shipped world runs the species force, the
Gray-Scott chemistry and its force, and no fluid. The `w0-*` rows set all four coupling strengths
to 0 and so measure the intrinsic floor. The Field pass still runs in those rows, because the
chemistry is world-intrinsic and only its two couplings to the particles are switched off
(`src/sim_registry.nim:307-319`).

`fluidStrength` at 1.0 is the descriptor maximum, read from `gardenAPI.descriptor()` at run time.
`sphSubsteps` is 3 in `w3-128k`, which is the substep ceiling `SUBSTEPS_MAX`
(`src/config_ranges.nim:182`), and 2 elsewhere, which is the shipped value. `crowdingStrength` is 0 in every run, which is what it ships
at.

## The field bucket runs backwards against particle count

The chemistry grid is `FIELD_W` by `FIELD_H`, both compile-time constants
(`src/field_core.nim:42-45`), so the Field pass does the same work whatever `particleCount` is. It
does not measure that way. At n=16000 the field bucket reads 1.572-1.791 ms across all three
16k rows, and at n=128000 it reads 0.424-1.318 ms across all seven 128k rows, so the pass measures
two to four times slower on the world with eight times fewer particles.

A fixed-size dispatch taking longer in a cheaper frame points at the device and not at the pass.
The likeliest reading is that a 2.75 ms frame leaves the GPU idle enough to drop its clock, so a
constant amount of work takes more wall-clock time to retire. That reading is untested here. Until
it is settled, read the field figure as a property of the frame it sits in and never as a per-pass
constant, and do not carry a 16k field figure into a 128k budget.

## Per-frame figures and headroom

Grid Build, Physics, Field Force, Long Range Force, Bodies and Integrate are the compute passes the
substep loop (`src/webgpu_compute.nim:1266-1276`) re-encodes every substep, so their per-frame cost
is the raw figure times `substepCount`. Long Range Solve and Field carry `fncOncePerFrame`
(`src/sim_registry.nim:417,460`) and run once per frame; draw, present and bloom are render passes
timed outside that loop (`src/webgpu_render.nim:1795,1905,1946,1857-1859`) and also run once per
rendered frame whatever the substep count. Totals use the top of each range.

| run | window | substeps | grid | physics | draw | present | field | bloom | per-frame total | headroom to 16.7 ms |
|---|---|---|---|---|---|---|---|---|---|---|
| `w0-16k` | 30 s | 1 | 0.047 | 0.128 | 0.241 | 0.658 | 1.680 | 0 | 2.75 | 13.95 |
| `w0-128k` | 30 s | 1 | 0.083 | 1.104 | 0.728 | 2.276 | 0.789 | 0 | 4.98 | 11.72 |
| `w1-16k` | 30 s | 1 | 0.047 | 0.173 | 0.232 | 0.694 | 1.788 | 0 | 2.93 | 13.77 |
| `w1-128k` | 30 s | 1 | 0.089 | 1.471 | 0.668 | 1.977 | 0.842 | 0 | 5.05 | 11.65 |
| `w1-128k-150` | 150 s | 1 | 0.019 | 7.929 | 0.512 | 3.291 | 1.202 | 0 | **12.95** | **3.75** |
| `w2-16k` | 30 s | 2 | 0.094 | 0.354 | 0.221 | 0.643 | 1.791 | 0 | 3.10 | 13.60 |
| `w2-128k` | 30 s | 2 | 0.156 | 2.106 | 0.421 | 1.303 | 0.672 | 0 | 4.66 | 12.04 |
| `w3-128k` | 30 s | 3 | 0.204 | 2.925 | 0.384 | 1.183 | 0.513 | 0 | 5.21 | 11.49 |
| `w1-bloom-128k` | 30 s | 1 | 0.097 | 1.544 | 0.730 | 1.543 | 0.948 | 1.779 | 6.64 | 10.06 |

No measured configuration exceeds the 16.7 ms interactive budget. The closest is `w1-128k-150` at
12.95 ms, leaving 3.75 ms, and its physics trace was still climbing when the window closed. Whether
a longer window carries that configuration past the budget is unmeasured. Remediation of any pass
belongs to whoever owns it.

### The long-range solve

The `passLongRange` slot (`lr=` in the `[gpu-profile]` record) read **0.459 ms** at n=128000, 12
species, a 512 x 256 mesh (index 1 of `LR_GRID_SIZES` in `src/config_ranges.nim`, the shipped
default), Long Range 0.50, Reach 600,
in Chromium 152.0.7977.82 (arm64, macOS 26.5.2), the build the spike measured its 0.417-0.450 ms
solve on. The slot spans the deposit, the four transform dispatches and the kernel mix. The force
pass it feeds, `lrForce`, has its own slot (`passLrForce`, `lrforce=`), and this reading does not
include it. The reading is recorded and sets no grid size. The solve runs once per frame, so no
substep multiplier applies. The reading was taken while the population was collapsing under the
long-range pull (FPS 32, physics 17.01 ms). Its dispatch counts do not depend on
where particles sit: the deposit dispatches per particle workgroup and the transforms and kernel per
mesh row, column and bin (the "Long Range Solve" node in `buildFrame`, `src/sim_registry.nim`). Whether the deposit's atomic adds cost
more when many particles share a cell is unmeasured.

## What the substep multiplier costs

`w3-128k` raises `sphSubsteps` to 3 against `w2-128k`'s 2 with nothing else changed. Its raw
per-pass physics figure, 0.805-0.975 ms, sits inside `w2-128k`'s 0.813-1.053 ms, which is what
timestamps attaching on substep 0 only predicts. The per-frame total moves from 4.66 ms to 5.21 ms.
Grid and physics, the two passes the substep loop scales, rise by 0.87 ms together; draw, present
and field, which don't scale with substep count, fall by 0.32 ms over the same two runs, so the
multiplier's effect is offset rather than the whole movement.

## Bloom

The `passBloom` span covers glow-HDR through blur-V (`src/gpu_profiler.nim:24-29`,
`src/webgpu_render.nim:1850-1891`), and it is written only when bloom is enabled.

| | bloom off (`w1-128k`) | bloom on (`w1-bloom-128k`) |
|---|---|---|
| bloom bucket | 0.000 | 0.886-1.779 |
| present bucket | 1.155-1.977 | 0.737-1.543 |

The bloom bucket reads exactly zero with bloom off and a real figure with it on, so the span closes
and bloom's cost is 0.886-1.779 ms at n=128000. The present bucket falls when bloom is enabled. The
earlier record saw the same direction and could not account for it, and these two runs reproduce it
without explaining it. Both runs sit inside the settling caveat above.

## Crowd-density atomic traffic: unmeasured

`crowdDensity` is accumulated with two unconditional `atomicAdd` calls inside and after the
neighbour loop of `web/shaders/src/forces.wgsl`, and no runtime control removes that traffic:
`crowdingStrength` scales what the value is used for and not whether it is computed. Isolating it
needs a shader variant.

The variant deletes the accumulator and both `atomicAdd` calls and keeps one `atomicLoad`. Dawn
derives the bind group layout from static usage, so a binding declared and never referenced leaves
the layout and bind group creation fails with "In entries[7], binding index 7 not present in the
bind group layout", which stops the Forces pass and yields a run with no timing at all. The static
gates do not reach this: `wgsl_lint` reads declarations, and `just happen` succeeds either way.

Differencing the variant against the unmodified build did not produce a cost.

| | physics, settled tail |
|---|---|
| `w1-128k-150`, atomics present | 6.529-7.929 ms |
| `w1-nocrowd-128k-150`, atomics removed | 6.245-6.984 ms |
| difference of tail means | -0.696 ms, standard error 0.830 ms |

The difference sits within one standard error of zero and carries the wrong sign, since the build
doing less work measured higher. Both traces climb through their whole window, so the two runs were
sampled at different points on their own climbs, and the subtraction reports the gap between those
two points. A comparison of this kind needs both sides settled, and n=128000 does not settle inside
150 seconds. The cost stays open.

The variant was reverted with `git checkout web/shaders/src/forces.wgsl`, rebuilt, and confirmed by
`git status --porcelain` naming nothing under `web/` with both suites green.

## What the instrumentation cannot see

These are properties of the profiler as it stands. Each qualifies every number above.

- **Timestamps attach on the first substep only.** The executor encodes the frame description
  `substepCount` times per rendered frame and attaches the query set only when `substep == 0`
  (`src/webgpu_compute.nim:1266-1269`). `substepCount` is what `sim_registry.substepPlan` asks for
  at this frame's couplings and frame factor, capped at `SUBSTEPS_MAX`
  (`src/webgpu_compute.nim:988-1002`). The runs below were measured while it read
  `clamp(sphSubsteps, 1, SPH_MAX_SUBSTEPS)` instead, so each row's substep column is the count that
  ran.
- **The Field Force node reports under the `scent` bucket.** It is built with
  `PROFILER_SLOT_SCENT` in `buildFrame` (`src/sim_registry.nim`), which the console line reports as
  `scent=` (`gpu_profiler.passScent`).
- **`gardenAPI.onStats` is missing what the console line now carries.** The console line
  (`src/app.nim:64-68`) carries n, grid, physics, draw, present, bloom, field, fluid, scent, lr,
  lrforce, deposit, bodies and coupled. `gardenAPI.onStats` (`src/web_api.nim:966-969`) carries grid,
  physics, draw, present, field, lr and bodies, and omits bloom, fluid, scent, lrforce, deposit and
  coupled. Every row above draws the field column from the stats channel and every other column from
  the console line.
- **Physics is the sum of two slots.** The reported figure is `passPhysics` plus `passIntegrate`
  (`src/app.nim:303-304`).

## Caveats

- **Headless present-path timing differs from the window a user sees.** The compute buckets, which
  are what the couplings move, are unaffected by the compositor. The present bucket is not.
- **`getParam("particleCount")` disagrees with the running simulation after any `setParam` call.**
  The `?n=` override writes `CONFIG` directly (`src/app.nim:328-329`) and any later parameter write
  re-mirrors the stored record over it (`src/web_api.nim:160`). Every run above was checked against
  the live count in the stats channel, which reports the count the simulation actually ran. The
  defect has its own change, `sync-particle-count-url-override`.
- **A zero-error sweep was run over every Chromium log**, excluding infrastructure noise. One run
  reported the bind group failure quoted above, and that run was discarded and repeated.

## Two Web API gates, answered while the client was in hand

`midi-interface` and `audio-interface` each assume a permission-prompting Web API resolves inside
the browser the app launches. `webui` selects Chromium 150.0.7871.46 and passes no debugging port,
so both were answered in a Chromium carrying webui's own flag set with a port added.

| question | answer |
|---|---|
| `typeof navigator.requestMIDIAccess === 'function'` | true |
| `navigator.requestMIDIAccess()` | resolves with a `MIDIAccess` |
| `typeof navigator.mediaDevices?.getUserMedia === 'function'` | true |
| `navigator.mediaDevices.getUserMedia({audio:true})` | resolves with a `MediaStream` |

The page reports `isSecureContext` and `crossOriginIsolated` both true. Whether a permission prompt
appeared and was answered is unobserved, and the launch differs from webui's own window in the
debugging port, the profile directory, the serving port, and four flags webui passes that the
harness did not: `--app`, `--allow-insecure-localhost`, `--disable-component-update`, and
`--window-size`. Neither sibling change opens by reporting unavailability.

## The bodies feedback loop: a crowd cannot drive a body unstable

Not a GPU measurement. This is a native sweep over `src/body_core.nim`, the pure mirror the two
bodies shaders are written against, and it is recorded here because it checks five shipped
constants and because the premises that re-run it are the same premises the rows above rest on.
Re-run it with `nim c -r tests/test_body_core.nim`, suite "A Crowd Cannot Drive A Body Unstable".

| | |
|---|---|
| Machine | Apple M5 Max, 128 GB, macOS 26.5.2, arm64 |
| Nim | 2.2.12 |
| Whole file | 4.2 s, 44 tests |
| Coordinates | 864 |
| Frames per run | 480 rendered frames, each at the longest frame the app can produce |

Every run places a coherent one-sided crowd across an enclosing body's surface, hands each particle
the impulse the body gives it, hands the body back the negation, and advances both. The crowd is
carried by 24 weighted samples rather than by 128 000 individuals: the body reads only the sum of
the reactions, and samples standing together contribute exactly what the particles they stand for
would if they were together — which is the worst case, since spread out they cancel.

| axis | values swept |
|---|---|
| crowd size | 1 000, 32 000, 128 000 (`MAX_PARTICLES`) |
| `bodiesStrength` | half the ceiling, the ceiling |
| `bodyProximity` | `-BODY_FORCE_CEILING`, 0, `+BODY_FORCE_CEILING` |
| `bodyEnclosure` | `-BODY_FORCE_CEILING`, 0, `+BODY_FORCE_CEILING` |
| `bodyBand` | the floor, the ceiling |
| `bodyRadius` | floor, ceiling |
| anisotropy | 1, the ceiling |
| substeps | 1 and `SUBSTEPS_MAX` |

**Result.** No coordinate diverges. At every one of the 864 the body's speed and angular speed stay
under the closed-form ceiling `cap * frames * damping^frames / (1 - damping^frames)`, the geometric
sum of a capped impulse under exponential damping. At the longest frame the sweep runs (0.05 s
times `TIME_SCALE_MAX` 5, over `FRAME_DT_REFERENCE` 1/120 s, so 30 reference frames) the speed
ceiling is 499 world units a second with one substep, 710 with two and 793 with `SUBSTEPS_MAX` 3,
from `BODY_MAX_SPEED_CHANGE` 40 and `BODY_LINEAR_DAMPING` 0.96 (`frames` = 30, 15, 10). At time
scale 1 with 3 substeps (2 reference frames each) it is 940, and it approaches
`BODY_MAX_SPEED_CHANGE / -ln(BODY_LINEAR_DAMPING)`, about 980, as the substep shortens. The runs that are still gaining when the window closes are
transients: run four times as long, their half-to-half growth shrinks, which a divergence's would
not.

**What it checks.** `BODY_DENSITY` 0.05, `BODY_LINEAR_DAMPING` and `BODY_ANGULAR_DAMPING` 0.96,
`BODY_MAX_SPEED_CHANGE` 40.0, `BODY_MAX_SPIN_CHANGE` 0.03, all picked by ear in `src/body_core.nim`.
The bound they meet is the closed-form ceiling above; the sweep holds it and sets none of them. No
player-facing ceiling was lowered; the mechanism carries the bound.

**What it found.** The first run measured the peak body speed moving by a factor of 900 between one
substep and three at the same coordinate. The cause was reading the accumulated reaction as a force
rather than as the impulse it is — `body-force.wgsl` has `field-force.wgsl`'s shape, and that pass
folds the substep's frame into the scale it receives, so a second multiplication by the timestep
made a frame's effect scale as the square of its length over the substep count.

**Four premises re-run this sweep**, and `tests/test_body_core.nim` holds each against its source
rather than restating it: the particle budget (`MAX_PARTICLES`), the strength and force ceilings
(`BODY_STRENGTH_CEILING`, `BODY_FORCE_CEILING`), the force law (`bodyForceAt` and `bodyRigidStep`),
and the substep count with the longest frame (`SUBSTEPS_MAX`, `src/app.nim`'s frame-delta cap,
`TIME_SCALE_MAX`, `FRAME_DT_REFERENCE`).

The bodies passes' GPU cost is measured only with no live body so far: the `passBodies` slot
(`bodies=` in `[gpu-profile]`) read 0.066-0.076 ms at n=128000, Bodies 1.00, in Chromium
152.0.7977.82. With no live body, every one of the 32 slots takes the zero-envelope early-out. The
figure with live bodies is pending the in-app run.

**Re-run, 2026-09-18: enclosure's finite reach and the widened wedge.** Premise 3 moved. The hold
now rises over the band, peaks at its edge and falls to exactly zero at twice it, where it once
held at full strength out to the whole world. The crowd's wedge was widened from ±0.9 of a band
about the surface to 0.9 inside through 1.9 outside, so the falloff lies inside the measured space.
Same machine, Nim 2.2.12.

| | |
|---|---|
| Whole file | 3.56 s wall for the built test binary, 62 tests, all passing |
| Coordinates | 864, unchanged |
| Still gaining at 480 frames | 22 of 864, each settled when run four times as long |
| Peak body speed | 776.56, against the 3-substep ceiling of 793.43 (crowd 128 000, strength 0.5, proximity −10, enclosure 0, band 600, radius 40, round, 3 substeps) |
| Peak angular speed | 0.5950724, against the 3-substep ceiling of 0.5950752 (crowd 1 000, strength 1, proximity 0, enclosure +10, band 600, radius 40, anisotropy 4, 3 substeps) |

**Result.** No coordinate diverges, and the ceilings hold at the shipped range. The spin ceiling is
reached to within 5 parts in a million. That is the geometric sum attained, not passed.

**What the widening found under the old law.** With the wedge widened and the force law not yet
changed, the settling test failed at one coordinate: crowd 1 000, strength 1, proximity −10,
enclosure −10, band 25, radius 40, anisotropy 4, 1 substep. Run four times as long, its spin's
half-window peaks went 0.034737 then 0.078191. The speed and spin ceilings still held there, so it
was a wander that did not settle inside the window, not a divergence. The finite reach clears it.

The peak and gaining figures come from a throwaway copy of the suite that printed them. The suite
itself asserts only the bounds. The GPU cost with live bodies is still outstanding, and it waits
on the in-app run.

## Evidence

Every run's full trace and stderr log is retained under `scratchpad/main/perf-harness/runs/`, one
`<id>.json` and one `<id>.log` per row. The bodies sweep keeps no artifact: it is a test, and
re-running it is cheaper than storing it.

## Neighbour sweep baseline at n=128000, 2026-09-26

This is the reference the neighbour-sweep changes measure against: one run of the shipped world
at n=128000, before any of them.

| | |
|---|---|
| Run | `ps-p0-128k-r1`, 60 s window, seed 42 |
| World | shipped defaults, read back: `forceStrength` 1, `fluidStrength` 0, `rdDeposit` 0.02, `rdFieldForce` 7.5, `crowdingStrength` 0 |
| Commit | `ee6c959`, plus uncommitted scratch instrumentation |
| Machine | Apple M5 Max, 128 GB, macOS 26.5.2 |
| Browser | Chromium 152.0.7977.82, headless |
| Nim | 2.2.12 |
| Cadence | 60 fps on all 117 stats samples, 1 substep per frame in every window |

The headless page ran at 60 fps, and the display it ships to runs at 143 Hz. Per-frame costs
carry over, and per-second totals do not.

### What the instrumentation changed

The instrumentation encoded the Physics node's two dispatches, bin-scatter and forces, as two
compute passes, each with its own timestamp slot. It also added three things:

- a `[ps]` console line every ~5 s, holding the raw mean of every frame's timestamp deltas per slot
  over that window, not the profiler's moving average;
- a readback of the grid's cell counts every 500 ms, reduced to the sum of squared occupancies Σc²;
- a `performance.now()` bracket around `sim_registry.integrationUniforms` in `runPhysicsFrame`.

Every frame was timed (310 of 310 per window). The figures below cover the ten windows after the
first.

### Per-pass GPU time

| pass | mean ± SE over windows, ms | first window, ms | last four windows, ms |
|---|---|---|---|
| grid build | 0.0898 ± 0.0010 | 0.0941 | 0.0911 |
| bin-scatter | 0.0713 ± 0.0005 | 0.0727 | 0.0718 |
| forces | 2.378 ± 0.069 | 2.070 | 2.595 |
| integrate | 0.0112 ± 0.0002 | 0.0124 | 0.0104 |
| field | 0.500 ± 0.014 | 0.556 | 0.455 |
| scent | 0.0256 ± 0.0006 | 0.0284 | 0.0236 |

Forces takes 97% of the time spent in bin-scatter, forces and integrate together. Its cost rose in every window as the world
clustered, so the SE above measures that drift rather than noise:

```
forces ms   2.070 2.089 2.234 2.279 2.314 2.416 2.474 2.598 2.631 2.675
Σc² (M)      5.57  6.16  6.54  6.81  7.09  7.48  7.84  8.31  8.72  9.07
```

The fullest cell held 155 particles in the first window and 330 in the last. About 3 268 cells
were occupied throughout.

The `[gpu-profile]` line's last four entries, on the scale of the rows above, were:

| grid | physics | draw | present | field | deposit | bodies | scent |
|---|---|---|---|---|---|---|---|
| 0.075-0.109 | 2.554-2.789 | 0.406-0.436 | 1.388-1.440 | 0.445-0.486 | 0.134-0.154 | 0.022-0.024 | 0.023-0.025 |

### CPU time of the integration uniforms

`integrationUniforms` took 1.174 ± 0.024 ms per call, the mean over windows, and at most 1.97 ms.
`runPhysicsFrame` calls it once per frame, ahead of the substep loop. In the measured build it
called `physics_core.loopGainBound`, which bisected for up to 60 steps, each a Durand-Kerner root
solve of up to 500 rounds. The run timed the whole call and did not split its parts. At the
display's 7.0 ms frame, the mean call took 17% of the frame on the CPU. `loopGainBound` no longer
exists, so these figures overstate what `integrationUniforms` costs now.

Its inputs, the substep's frame factor and the retention, matched the previous frame's in 75.7 of
310 frames per window, about 24%. A cache keyed on unchanged inputs would therefore skip at most
about a quarter of the calls at this cadence.
