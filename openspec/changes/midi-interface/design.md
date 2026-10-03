# midi-interface design

## Context

See proposal.md for motivation and scope. The mechanics this design builds on, each proven in the running code and its suites:

- One write path clamps every mutation against the descriptor table (`clampParamValue`, `src/ui/api/param_descriptor.nim`) and mirrors typed state into `CONFIG` synchronously (`updateSimulation` and `updateRender`, `src/web_api.nim`). The effect-time clamp lives at exactly one site: `applySimulationToConfig` mirrors `effectiveSimulation(storedState)` while `currentSimulation`, `getParam`, and presets keep the stored value (`src/web_api.nim`, `effectiveSimulation` in `src/ui/api/param_descriptor.nim`). Correction, 2026-09-12: `getParam` kept the stored value for four ids only. Every other id fell through to `readParamField(CONFIG[], ...)`, which is the mirror carrying the previous frame's modulated value, so the Modulate base integrated instead of offsetting; `getParamImpl` and the base read the stored records through `storedParamValue`/`storedContext` from now on.
- The weathers were the outside-writer precedent: the frame loop wrote whole tour points through the clamped path, one batched `updateSimulation` per weather per frame, with descriptors resolved once at module scope. Both are Tour rows now, and `flushMatrix` in `src/web_api.nim` is the only per-frame parameter writer.
- `slider_curve.valueAt` and `positionOf` map travel in [0, 1] to lattice values and back, honoring curve, envelope, and any served ceiling (`src/ui/api/slider_curve.nim`, held inverse by `tests/test_slider_curve.nim`).
- The stats push runs on the loop's FPS-refresh cadence, roughly twice a second (the `lastFpsTime` gate in `src/app.nim`'s loop). It sends the current values of the parameters the mapping writes and the live ceilings beside them (`pushStats`, `src/web_api.nim`), and the panel applies whatever ids arrive by comparison (`web-ui/src/state.ts`).
- The preset schema is the versioned-persistence precedent: pure module, validate-first decode, fall-through `migrate`, one rejection for a newer version (`CURRENT_SCHEMA_VERSION`, `migrate` and `parsePreset` in `src/preset.nim`), with the panel owning localStorage under keys Nim serves (`presetKeys`, `src/web_api.nim`).
- Input follows the pure-core-plus-wiring pattern: bindings declared as data (`src/ui/input/binding_table.nim`, header comment), pure handlers natively tested (`tests/test_input.nim`), JS listeners in `canvas_input`. A blast converts to world space at capture (`pointerWorld`, `src/canvas_input.nim`), decays per frame (`BLAST_DECAY_FACTOR`, `src/canvas_input.nim`), and `withBlast` takes its strength as an argument (`src/ui/state/input_state.nim`).
- `commitParamImpl` gives exactly two parameters a release side effect: `particleCount` resizes and `speciesCount` reinitializes (`src/web_api.nim`).

Everything below the Decisions heading is designed and unexercised until its tests and the transport spike run. The proposal's measurement gate (Web MIDI in a Chrome tab at `./main --serve`) gates only the connect affordance's unavailable state, and no transport work waits on it.

## Goals / Non-Goals

**Goals:**

- Define the control matrix precisely enough that the audio-interface designer builds against the Matrix interface contract section without reading the rest.
- Keep every matrix decision family-blind, so a second source family registers without touching matrix code.
- Reuse the proven mechanics above rather than adding parallel paths: one clamp authority, one mirror, one travel mapping, one push channel.

**Non-Goals:**

- Audio capture and feature derivation (the sibling change designs them).
- The outbound half of any mapping. Rows name no direction, and nothing here builds a sender.
- A mapping library with named saved matrices. One stored player matrix ships. The schema leaves room (a later version wraps the matrix in a named list), and building the library waits for a consumer.

## Decisions

### D1. Module layout

Four new homes, split on the tested pattern of pure core beside JS wiring:

- `src/ui/input/midi_core.nim`: pure. Parses raw MIDI messages, three-byte channel messages and one-byte system real-time messages, into typed events (control change, note on, note off, program change, clock, start, continue, stop), rejecting malformed input at the boundary. Natively tested.
- `src/ui/input/control_matrix.nim`: pure. The row model, validation, arbitration, takeover state, excursion computation, schema serialization. Compiles on both backends like `preset.nim`. Natively tested.
- `src/bindings/web_midi.nim`: FFI to `navigator.requestMIDIAccess`, input port enumeration, `onmidimessage`, `onstatechange`. Verified by the build, never mocked.
- `src/midi_input.nim`: JS wiring beside `canvas_input`. Subscribes ports, feeds `midi_core`, stages normalized values and events for the per-frame flush.

`web_api.nim` gains the matrix surface (rows read, row edit, rank edit, learn), the flush entry the frame loop calls, and the widened push. `src/app.nim` adds one import in layer 3, one `midi_input.wireMidiControl()` call at the head of `init`, and the `flushMatrix` call in the loop.

Rejected: a single MIDI module holding parse, matrix, and wiring together. The pure halves would then import FFI transitively and lose native testability, the property the `key_handler` pattern exists to keep.

Rejected: the matrix model inside `web_api.nim`. That file is the boundary, compiled only for JS. Arbitration and takeover need native tests.

### D2. The row model

Row-kind legality is typed. Source legality is validated against a registry.

```nim
type
  RowKind* = enum rkModulate, rkWrite, rkFire, rkTouch, rkTour
  ControlRow* = object
    sourceId*: string          ## resolved against the source registry
    case kind*: RowKind
    of rkModulate:
      modParamId*: string
      depth*: float            ## [-1, 1]; 0 is ordinary and inert
      attackMs*: float         ## time constant while the source rises; 0 passes the raw value
      releaseMs*: float        ## time constant while the source falls; 0 passes the raw value
    of rkWrite:
      writeParamId*: string
      jump*: bool              ## false = soft takeover
      rank*: int               ## collision order among Write rows on one id
    of rkFire:
      actionId*: string        ## one of the served action ids
      ordinal*: int            ## which event in the source's ordinal space fires it
    of rkTouch:
      gridCols*, gridRows*: int  ## pad grid laid over the visible view
      baseNote*: int
    of rkTour:
      tourId*: string          ## resolved against the tour registry
      runningParamId*: string  ## the declared gate id whose state gates the advance; no boolean descriptor exists on the tree (ParamKind is int or float), so the gate set is declared beside the tours
      tourSpeedParamId*: string  ## the descriptor scaling the advance
      tourRank*: int           ## collision order against Write rows on one id
```

Nim forbids one field name in two branches of an object variant, so the tour's precedence
field is `tourRank` and the write's stays `rank`. Arbitration reads whichever the row's kind
carries.

A source id is an opaque string a family mints and prefixes with its family id, for example `midi:cc:1:74` or `midi:notes:1`. Each family registers its sources with a declared kind, continuous or event. Validation holds five relations: a Modulate or Write row names a continuous source and a served descriptor id, a Fire or Touch row names an event source, an action id is one the boundary serves, `particleCount` and `speciesCount` are rejected as Modulate and Write targets because their effects ride the release side effect a matrix write never produces (`commitParamImpl`, `src/web_api.nim`), and a Tour row names a registered tour id, a declared gate id, and a descriptor whose range excludes negative speed. Modulate targets are further restricted to the two record stores, `psSimulation` and `psRender`, whose field walks the overlay in D4 reuses. Write targets may name anything `setParam` serves.

Validation separates malformed from unresolved. A structurally malformed row drops at decode (D8). A well-formed row whose source id matches no current declaration keeps its place, sits inert at flush, and shows as unresolved in the editor, since families may declare sources lazily and a stored mapping must survive a session where its device or sibling family is absent. For a continuous row this inertness equals its behavior before first delivery, so nothing downstream branches on it.

Rejected: a typed source variant enumerating families (`MidiCC(channel, cc) | Feature(id)`). It makes source legality compile-checked, and it makes the audio family a matrix edit, which the sibling proposal promises not to need. The registry is the smart constructor guarding what the type no longer can: rows only exist validated, and a source id no declaration covers surfaces as an unresolved row rather than a silent drop.

Rejected: separate row lists per kind (five arrays). The editor, persistence, rank, and learn all speak in one ordered list of rows. Five lists move the invariant into every consumer.

Rejected: expressing a tour as N Modulate rows, one per axis. A waypoint table names settled
configurations, so the axes advance together and the correlation between them is the content. N
independent rows sharing a source would reproduce the correlation only while every depth and curve
stayed in agreement, and nothing would hold them in agreement. The tour registry keeps the whole
point in one place, which is where `climate_core` already keeps it (`RD_CLIMATE_TOUR`,
`FORCE_WEATHER_TOUR` and `tourAt` in `src/climate_core.nim`).

### D2a. The tour registry and the clock family

A tour is a phase-to-point function plus the parameter ids its axes write. `climate_core` already
holds both halves for the two shipped weathers: `CLIMATE_PARAM_IDS` and `FORCE_WEATHER_PARAM_IDS`
name the axes (`src/climate_core.nim`), and `tourAt` maps a phase to a whole point over
`RD_CLIMATE_TOUR` and `FORCE_WEATHER_TOUR`. Registration hands the matrix `(tourId, axisParamIds,
pointAt(phase), maxStepPerAxis)`, where the per-axis step ceilings are the ones
`CLIMATE_MAX_STEPS` and `FORCE_WEATHER_MAX_STEPS` already declare.

A tour advances on wall-clock seconds, so the clock is its source. A Tour row names `clock:frame`,
the one continuous source the `clock` family declares (`SHIPPED_CLOCK_SOURCES` in
`src/ui/input/shipped_mapping.nim`, registered by `web_api` at module scope), so the row resolves
through the same declaration check as every other row. No value is delivered on `clock:frame`: the
frame's capped wall-clock delta (`cappedDt`, `src/app.nim`) travels in the flush context, where the
envelopes read it too. Both shipped weathers are Tour rows in `DEFAULT_MAPPING`, ranked below its
Write rows, so the mapping document is the one place a weather's presence and precedence are
decided. A tour axis whose descriptor is `pkInt` writes the rounded point, as
the removed `setForceWeatherFromSimulation` rounded `interactionRadius`. Wall-clock advance is what
the weathers do, and the comment above the `flushMatrix` call in `src/app.nim` states why: a tour
named in minutes takes that many minutes, whatever `timeScale` is doing to the simulation.

Phase is row state, not row data. Each Tour row owns its phase, which is what keeps one weather's
position independent of the other's.

A tour whose point is not a waypoint table registers the same way. Registration needs `pointAt` as
a pure function of phase over the declared axes, plus a per-axis step ceiling, and the matrix reads
nothing else about how the point gets computed.

### D3. Source normalization

A family delivers continuous sources as the latest value in [0, 1] per source id, and event sources as (source id, magnitude in [0, 1], ordinal) in arrival order, where the ordinal locates the event inside the source's own space and a source with no such space sends zero. For MIDI: CC value divides by 127 on `midi:cc:<channel>:<number>`, note-on delivers on `midi:notes:<channel>` with the note number as ordinal and velocity over 127 as magnitude, note-off is dropped unless a future row kind consumes it, a note-on carrying velocity 0 is a note-off under the MIDI 1.0 specification (https://musicproductionwiki.com/bible/velocity) and drops with it, and program change delivers on `midi:pc:<channel>` with the program number as ordinal and magnitude 1.0. All channels are listened to, and the channel lives inside the source id, so channel filtering is a mapping choice rather than a device setting.

Beat clock delivers on `midi:clock` as an event with magnitude 1.0 and the pulse's position inside the beat as ordinal. MIDI beat clock runs at 24 pulses per quarter note, sent as one-byte real-time messages, clock 0xF8 with start 0xFA, continue 0xFB, and stop 0xFC (https://en.wikipedia.org/wiki/MIDI_beat_clock, a summary of the MIDI 1.0 specification), and Web MIDI hands each to the port handler as "a Uint8Array containing the MIDI data bytes of a single MIDI message" (https://www.w3.org/TR/webmidi/), so a one-byte message reaches the core as a one-element array. The family counts pulses: start resets the count so the next clock is ordinal 0, the downbeat, continue leaves it, stop holds delivery until continue or start, and a stream that sends clock with no start counts from its first pulse, phase unknown. A Fire row selecting ordinal 0 therefore runs once per beat, and any clock-sending sequencer or drum machine supplies the beat the audio family leaves out of scope. Bars stay out, since the wire carries no time signature.

Rejected: a continuous `midi:beat` phase source. A phase needs a tempo estimate to interpolate between pulses, and the ordinal already gives a Fire row the pulse grid at 24 per beat.

MIDI declares in two moments. The shipped mapping's source ids and `midi:clock` are compile-time constants declared at wiring time, which is the declaration set D8's static gate validates the shipped rows against, and which keeps a shipped row resolved before any hardware has spoken. Every other control declares the first time it sends, re-registering the family with the grown set under the contract's replace-on-re-registration rule. The editor's source list therefore carries the shipped ids plus the vocabulary the connected hardware has actually used, and a stored row naming neither stays unresolved and visible.

Rejected: normalization inside the matrix. The matrix would then know each family's wire format, and a second family would touch matrix code.

Rejected: one source id per note. A Touch grid would then span a range of opaque ids the matrix cannot enumerate without learning the family's id grammar, and the ordinal keeps ids opaque while giving Fire and Touch rows a number to select on.

### D4. The Modulate arm

An excursion moves the handle, in travel space, through the same curve a hand moves it.

Per mapped parameter each frame: base travel = `positionOf(descriptor, storedValue)`, offset = sum over that parameter's Modulate rows of `depth * envelopedSourceValue`, effective value = `valueAt(descriptor, clamp(base + offset, 0, 1), boundMax = live ceiling where derived)`. Summing in travel space makes collisions add like hands on one handle, and `valueAt` lands the result on the lattice and under the ceiling with no second clamp path (`valueAt`, `src/ui/api/slider_curve.nim`).

Application reuses the one clamp site. The flush builds a modulated copy of the stored state, assigns each effective value through the same compile-checked field walk `setParam` uses, and hands the copy to the existing mirror: `mirrorInto(effectiveSimulation(modulatedCopy), CONFIG[])` for simulation targets, the render mirror for render targets. `currentSimulation` is never written, so `getParam`, presets, and the slider base stay the player's own, the property the ceiling machinery already proves at this site (`applySimulationToConfig`, `src/web_api.nim`).

The preset snapshot reads the stored record for every modulated field. `snapshotPreset` read CONFIG for all of them but `sphStiffness`, which already read `currentSimulation` for the stored-versus-effective reason its own comment gave. A modulated copy in CONFIG would otherwise export as though the player had written it, so keeping presets the player's own obliges that exception to generalize to every field a Modulate row can reach. As built: the snapshot mirrors `currentSimulation` and `currentRender` over a copy of CONFIG's shape and reads every settings line from that copy, so the exception is the rule and no field is named twice.

The couplings publish from the effective state. `couplingsOf` reads the six coupling strengths off the simulation state, and `webgpu_compute` rebuilds the frame description when a strength's zero-ness changes, dropping the pass whose strength is zero (`src/ui/state/sim_config.nim`, `src/webgpu_compute.nim`). Publishing only from `updateSimulation`, off the stored state, would leave a Modulate row that lifts a coupling resting at zero moving CONFIG while the executor kept that pass out of the frame. The publish therefore sits in the one mirror site, `applySimulationToConfig`, reading the effective state it mirrors, so a stored write and a modulated copy reach the executor by the same door. A modulated coupling crossing zero rebuilds the frame at each crossing; the envelope floor snaps a release to zero rather than letting it hover, so the crossings are the source's own on-and-off and not a flutter.

Rejected: refusing the coupling ids as Modulate targets. Playing the room's bass into the fluid's own strength is the instrument's first move, and the shipped audio rows in the sibling change target two of them (`forceStrength` and `fluidStrength` in `buildDefaultMapping`, `src/ui/input/shipped_mapping.nim`).

Refresh cadence: the flush recomputes and re-mirrors only when some excursion is live or was live the frame before (the return to base must land). Idle cost is one boolean check per frame. Active cost is the weathers' proven cost, one state copy and mirror per frame.

Envelope: an exponential approach toward the latest source value, computed in the pure matrix from the frame's wall-clock delta, with `attackMs` as the time constant while the source sits above the enveloped value and `releaseMs` while it sits below. Zero on either side passes the raw value on that side. An enveloped value whose magnitude falls under `ENVELOPE_FLOOR` in travel snaps to zero, so an exponential release reaches the base the spec names instead of approaching it forever; the floor, 1e-4, sits under a seventh of the finest position step any targetable descriptor serves (`expRepulsionAlpha`, 0.01/14 ≈ 7.1e-4; the count parameters are refused as targets), so the snap moves no lattice value (`ENVELOPE_FLOOR`, `src/ui/input/control_matrix.nim`). When a family withdraws (the contract's Withdrawal paragraph), its sources read zero and every envelope on them releases to base by the same path. The pair is asymmetric because a musical transient wants the rise kept and the fall lengthened: audio-reactive practice starts near a 1 ms attack and a 20 to 100 ms release (https://kferg.dev/posts/2020/audio-reactive-programming-envelope-followers), and Resolume exposes the same shape as a Gain plus a Fall control that "sets how quickly the value falls back from a peak" (https://resolume.com/support/en/7.12/parameter-animation).

Rejected: one symmetric time constant. It blunts the attack by exactly the amount it lengthens the release, so a row driven by an onset-shaped source loses the hit at any setting that also smooths the decay.

Rejected: excursions in value space (offset = depth times span). On the log and power curves the same knob motion would move the world by wildly different amounts across the track, and the panel's shading could no longer reuse travel arithmetic.

Rejected: a second CONFIG overlay pass after the mirror. It would be a new effect-time site, and the comment at the existing one says why there is exactly one (`applySimulationToConfig`, `src/web_api.nim`).

### D5. Write rows and takeover

A Write row turns its source value into a value via `valueAt(descriptor, sourceValue)`, no bound argument, which is exactly the call the panel's slider makes through the served travel pair (`paramValueAt` and `paramPositionOf`, `src/web_api.nim`). The stored record therefore takes the envelope value the handle names, and the effect-time clamp keeps the world under the live ceiling, so a knob resting above a ceiling means what a slider resting in the shaded region means and above-ceiling intent survives in the stored value (`web-ui/src/components/ParamSlider.tsx`). Takeover then compares travel in the slider's own coordinates. Writes batch like the climate: all simulation-store targets land in one `updateSimulation` per frame, render-store targets in one `updateRender`, and the rare palette or camera target routes through the ordinary `setParam` arm (`setParamImpl`, `src/web_api.nim`).

Soft takeover engages per row. The row tracks its previous source travel against the parameter's current travel, `positionOf(descriptor, storedValue)`. It engages when the incoming travel crosses the current travel or lands within one `positionStep` of it, and it disengages when the parameter moves by more than one `positionStep` from the row's last written travel, which covers the slider, a preset, and another row. `jump: true` is permanently engaged.

Rank: within a frame, every writer with a fresh value for one parameter applies in ascending rank,
so the highest rank lands last and owns the frame. Tour rows and engaged Write rows rank in one
order, because a Tour row is a writer and carries `tourRank` for exactly this. No winner state is
kept.

Tour rows ship below Write rows in rank, so a hand on a knob lands after ambient drift on the same
parameter, which is the ordering the frame loop gave the weathers before they became rows. A Tour row keeps
writing its other axes whatever happens on this one, because rank is settled per parameter and an
axis nobody contests has one writer. When the Write row disengages, the tour's next frame writes
that axis from its own phase, which advanced throughout.

Rejected: suspending a tour on a parameter a Write row holds. That was a second arbitration
mechanism beside rank, with its own engagement state and its own restore behavior, and it existed
because tours sat outside the matrix. One writer list settled by rank produces the same observable
result: while the Write row is engaged and outranks the tour, the parameter answers the row.

Rejected: mapping the row's travel with the live ceiling as `boundMax`. A knob at full travel would then store the ceiling value, so raising the ceiling input later would leave the parameter low where a slider at full travel rises with it, and takeover would compare travel in a coordinate the panel never uses.

Rejected: takeover in value units. An epsilon in value units means a different fraction of the track per curve, and travel is already the shared coordinate.

Rejected: electing a single winning row and masking the rest. It adds an ownership state machine whose only observable difference from apply-in-rank-order is which value a lower row would have written in a frame both moved, and last-write-wins per frame is the ordering the loop already gives the weathers.

### D6. Flush order and coalescing

`midi_input` stages between frames: a latest-value table for continuous sources, an ordered queue for events. `web_api.flushMatrix(dtSeconds)` drains both, once per frame, called from the loop after `audio_input.pollAudioFrame` and before `physics`. It is the only per-frame parameter writer, so the two weather `if` branches went, and the flush sits directly after `audio_input.pollAudioFrame(cappedDt)`, so audio's delivery lands in the same frame (`src/app.nim`). Ordering within a frame is rank, not call order, so a hand on hardware lands after ambient drift because a Write row outranks a Tour row on the same parameter.

Continuous coalescing is the staging table itself: a sweep collapses to the latest value per source. Events preserve arrival order, with one exception: multiple program changes for the same regime target in one frame collapse to the latest. Touch events funnel into the one blast slot `InputState` holds, latest wins, matching a second tap replacing the first.

### D7. Touch rows and the pad grid

A Touch row lays `gridCols x gridRows` cells over the visible view. The event's ordinal minus `baseNote` indexes the cell, row-major from the bottom left, and an event landing outside the grid is discarded. The cell center converts to world coordinates through the live camera at capture, the same conversion and the same reason as the pointer blast (`pointerWorld`, `src/canvas_input.nim`, `placeBlastAtViewFraction`). Magnitude scales strength: `withBlast` takes a strength argument, callers passing 1.0 keep the pointer blast's behavior (`src/ui/state/input_state.nim`), and the blast then decays on the existing path (`BLAST_DECAY_FACTOR`, `src/canvas_input.nim`).

Rejected: world-fixed pad cells. A pad you cannot see landing a blast you cannot see fails the legibility contract, and the tap precedent is view-relative.

### D8. Matrix schema and persistence

`control_matrix.nim` owns a versioned JSON schema in `preset.nim`'s image: its own `MATRIX_SCHEMA_VERSION` starting at 1, validate-first decode where every malformed row is dropped and every out-of-range field clamps, one rejection for a newer version, and a fall-through `migrate` awaiting its first branch (`migrate` in `src/preset.nim` is the precedent, and `MATRIX_SCHEMA_VERSION`, `migrate` and the decode in `src/ui/input/control_matrix.nim` follow it). One player matrix persists. The boundary serves `matrixKeys()` with the storage key, the panel does localStorage I/O, exactly the preset split (`matrixKeys` and `presetKeys`, `src/web_api.nim`).

The shipped default matrix is a `const` in `src/ui/input/shipped_mapping.nim` (corrected at tasking, 2026-09-12: it names MIDI ids, which the family-blind matrix module must not, and its static gate needs the descriptor table, the MIDI declarations and the tour declarations in one place), loaded when storage is empty or invalid. Its rows by kind: six Write, six Fire, one Touch and two Tour from this change, fifteen in all, plus the four audio Modulate rows the sibling change adds, nineteen in `DEFAULT_MAPPING`.

> History: this change first shipped thirteen rows (four Write, six Fire, one Touch, two Tour); with the four audio rows `DEFAULT_MAPPING` held seventeen. The bodies and long-range Write rows bring it to nineteen, planned in tasks group 10 and not yet in `buildDefaultMapping`.

Six Write rows with soft takeover put all six coupling strengths `couplingsOf` reads on channel 1: `midi:cc:1:7` (volume) to `forceStrength`, `midi:cc:1:1` (mod wheel) to `fluidStrength`, `midi:cc:1:74` (cutoff) to `rdFieldForce`, `midi:cc:1:71` (resonance) to `rdDeposit`, `midi:cc:1:73` (attack) to `bodiesStrength`, and `midi:cc:1:72` (release) to `longRangeStrength`. Stock controllers emit the first four without configuration, and the garden's silence leaves their audio meanings colliding with nothing; 72 and 73 sit in the same sound-controller block as 71 and 74. Volume lands on the same target as `audio:loudness` (`forceStrength`), so level means the dance's energy whether it arrives from a knob or from the room, a pairing that reads unexplained because both sides measure the same kind of thing (Fels et al. on transparency, via https://www.seeingsound.co.uk/docs/Audiovisual_Particles.pdf, section 2.3). The shipped audio rows map no source to `rdFieldForce`, so cutoff has no audio counterpart (`buildDefaultMapping`, `src/ui/input/shipped_mapping.nim`). Six Fire rows put the regimes on `midi:pc:1`, ordinals 0 through 5. One Touch row lays a 4 x 4 grid on `midi:notes:1` from `baseNote` 36, the range common pad controllers start at. Toggles ship unmapped and arrive through learn, so a stray note never flips the picture. A static gate asserts every shipped row survives validation against the live descriptor table and the compile-time source declarations D3 gives the shipped ids, in the style of the descriptor table's own compile-time gates.

The matrix stays out of world presets: a preset is a point in the world's parameter space, and the matrix configures the instrument, the reasoning that keeps the camera out (`psCamera` in `src/ui/api/param_descriptor.nim`).

The one stored mapping travels as a document. The boundary serves `exportMappingJson()` and `applyMappingJson(text)` beside the preset pair it mirrors (`exportPresetJson`, `applyPresetJson`, `src/web_api.nim`), the apply arm running the same validate-first decode as a load from storage and answering the same `{ok, error}` shape. The panel offers the text for download and accepts a file, then persists what the boundary answered through the ordinary edit path. MilkDrop's author credits the community authoring and trading presets for the visualizer's survival (https://www.geisswerks.com/about_milkdrop.html), and a mapping handed between two players is the same trade for this instrument. A named mapping library stays a non-goal; a document is enough to hand over.

### D9. Learn

The boundary serves `armLearn(rowSpec)`, `cancelLearn()`, and a learn-state read the panel renders. While armed, the next qualifying delivery binds: a continuous source movement for a Modulate or Write slot, an event for a Fire or Touch slot, where a Fire slot takes the event's source id and ordinal and a Touch slot takes the source id and offers the delivered ordinal as `baseNote`. The binding gesture itself is suppressed from normal matrix effect, so learning a knob does not also drive whatever it was mapped to. The panel then receives the completed row, and persistence follows the ordinary edit path. No timeout: learn stays armed until a source arrives or the player cancels.

Arming captures the set of continuous sources that delivered in the frame before the arm, and those sources never qualify for that arming. The audio family delivers five continuous values every frame while listening (openspec/changes/audio-interface/specs/audio-input/spec.md, the registration requirement), so without the capture an arm made with the microphone on binds `audio:loudness` before the player touches anything, and a controller streaming aftertouch or a stuck knob does the same. Audio sources are picked from the editor's source list instead. The capture is matrix-side and needs nothing from any family, so the contract line that a family needs no learn awareness holds.

Rejected: a learnable flag on the family declaration. It changes the registration contract both changes build on, and it misses the stuck-knob case that the capture covers for free.

Identifiers avoid the word mode (`learnArmed`, `armLearn`). The forbidden-vocabulary sweep names only the SimKind family (the forbidden-name list in `tests/test_no_modes.nim`), so no gate trips either way, and the vocabulary stays clean by choice.

### D10. The widened push

The push keeps its semantics, current values on every push so the panel never tracks which feature writes which id (`pushStats`, `src/web_api.nim`), and derives its id set from the matrix: `params` carries every parameter a Write row or a Tour row targets in the active matrix, rebuilt on matrix edit. The two enumerated weather loops went, because the tours that fed them are rows and their axes arrive through the same derivation. The panel side already applies arbitrary ids by comparison (the `sample.params` loop in `web-ui/src/state.ts`).

This is what the proposal means by the id set becoming the parameters written outside the panel. The set is derived from row targets, so it stays truthful under a player-editable matrix without anyone maintaining a second list.

A new `excursions` record rides beside `ceilings`: signed travel offset per parameter id under a live excursion, empty when none. The panel shades the span from the handle's base by the offset, through the pattern the derived ceilings use (`web-ui/src/components/ParamSlider.tsx`, the `excursions` store in `web-ui/src/state.ts`).

The push cadence is the loop's FPS-refresh gate, roughly 500 ms (the `lastFpsTime` gate, `src/app.nim`). MIDI excursions are quasi-static under a held knob, so the shading lag is acceptable here. The world itself modulates at frame rate regardless: the cadence bounds the meter, never the sound of the instrument. The audio designer inherits this as a stated limit: feature-rate breathing aliases in the shading at this cadence, and raising the push rate or adding a faster excursion channel is a measured decision deferred to that change (article 6, Build nothing without a consumer).

Rejected: pushing excursions per frame on a channel of their own. No consumer needs frame-rate shading yet, and the panel keeps one subscription for everything the frame loop reports (`pushStats`, `src/web_api.nim`).

### D11. Player-facing vocabulary

Player-facing copy says **mapping**: the panel section is "MIDI mappings", a row is a mapping, learn is "map this control". The word matrix stays exclusively the species force matrix everywhere a player reads, and the `control-matrix` capability name lives only in the spec namespace.

Rejected: "mod matrix". Synth-familiar, and it collides with the species matrix in help, panel, and the `randomizeMatrix` action the same screen exposes.

Rejected: "routing". Accurate but colder than the learn gesture it labels, and "map this knob" is the sentence players already say.

### D12. Help

A MIDI help file joins `docs/help/` in the numbered sequence (for example `70-midi.md`), its front-matter key added to `ReservedHelpKeys`, the existing home for keys naming no descriptor group (`ReservedHelpKeys`, `src/ui/api/help_content.nim`), covering the connect affordance, mappings, learn, takeover, and the pad grid. The shipped default mapping is served through the boundary so help and panel render it from the one home, the binding-table relation extended (header comment of `src/ui/input/binding_table.nim`). `tests/test_help_content.nim` gains the relation: every shipped mapping row's target appears in the MIDI help file, and the file exists.

### D13. Test plan

- `tests/test_midi_core.nim`: three-byte and one-byte parsing, malformed input rejected at the boundary, normalization to [0, 1], channel extraction into source ids, and the clock count across start, continue, and stop.
- `tests/test_control_matrix.nim`: the five validation relations of D2, arbitration summing and clamping in travel space against real descriptors, rank ordering across Write and Tour rows on one parameter, takeover engagement and disengagement across crossing, preset apply, and tour movement, attack and release convergence on a rising and a falling source, Tour phase independence and the gate's effect on advance, schema round-trip, the drop-and-clamp decode stance, and the shipped defaults surviving validation.
- `tests/test_climate_core.nim`: unchanged in what it asserts, and the gate that the two weathers kept their behaviour across the absorption.
- Static gates: the shipped matrix validates at compile time against the descriptor table and the MIDI source declarations, alongside the existing curve-floor and mirror gates.
- `tests/test_help_content.nim`: the D12 relation.
- The suite watches each new gate fail once before its green counts (principle 4).
- Browser-side transport and wiring are verified by the build, never mocked; the proposal's measurement gate observes only the connect affordance's unavailable state.

## Matrix interface contract

What a source family provides to exist. This section is self-standing for the audio-interface design.

**Registration.** At wiring time the family calls `web_api.registerSourceFamily(familyId, declarations)` once, where `familyId` is a unique prefix (`midi`, `audio`) and each declaration is `(sourceId, kind, label)` with `kind` one of `continuous | event`. Source ids are opaque strings the family mints and prefixes with its `familyId` and a colon. Declarations feed row validation, the mapping editor, and help. Registering twice replaces the family's declarations, which covers hot-plug growth and lazy declaration. A stored row naming a source no current declaration covers stays inert and visible rather than dropping, so a family's absence never destroys a mapping.

**Continuous delivery.** The family writes `setSourceValue(sourceId, value)` with `value` in [0, 1], as often as it likes. The matrix keeps only the latest value per source id. Values outside [0, 1] are clamped at this boundary.

**Event delivery.** The family calls `emitSourceEvent(sourceId, magnitude, ordinal)` with `magnitude` in [0, 1] and `ordinal` locating the event inside the source's own space, zero where the source has no such space. Events queue in arrival order and drain at the next flush. Fire rows select on the ordinal, and Touch rows index their grid with it.

**Flush.** `web_api.flushMatrix(dtSeconds)` runs once per frame from the frame loop with the frame's capped wall-clock delta (the tour advance and the row envelopes consume it), after every family's delivery for the frame and before physics, and is the frame's only parameter writer. Families never call it and never observe it. Everything downstream of delivery, arbitration, takeover, excursions, writes, gestures, shading, and the widened push, is matrix-side.

**Withdrawal.** When a family stops delivering, it calls `web_api.withdrawSourceFamily(familyId)`. Every source the family declared then reads zero, so its Modulate rows release toward base, and no delivery is recorded, so its Write rows write nothing at the next flush. An unknown family id is a no-op. `disconnectMidi` in `src/midi_input.nim` and the stop paths in `src/audio_input.nim` call it (`withdrawSourceFamily`, `src/web_api.nim` and `src/ui/input/control_matrix.nim`).

**Learn.** Armed learn binds on the first qualifying delivery through the same two entry points. A family needs no learn awareness.

**Cadence limit.** Excursion shading refreshes on the stats push cadence, roughly 500 ms. A family whose sources move faster than that sees faithful world response at frame rate and a coarsely sampled meter.

## Risks / Trade-offs

- [Web MIDI absent or denied in the browser] → the affordance reports unavailability while the core stays buildable and tested; the proposal's measurement gate records which state this machine's Chrome reaches and blocks nothing.
- [Registry-validated sources are checked later than a typed variant would be] → the static gate on the shipped matrix and the validation tests hold the seam, and an id no declaration covers shows as an unresolved row in the editor rather than failing silently at dispatch.
- [Per-frame modulated mirror cost] → bounded by the weathers' proven per-frame write, and zero when no excursion is live.
- [Shading lag at the push cadence] → informational only, stated in the contract, revisited with a measurement when audio arrives.
- [A Write row and a Tour row sharing a parameter would fight across frames] → both are writers in one list settled by rank (D5), and the shipped matrix ranks tours below writes, so the hand lands last while it is engaged.
- [Absorbing the two weathers changes a mechanism the app already ships] → behaviour is held fixed by `tests/test_climate_core.nim`, which asserts the tour advance and the per-axis step ceilings without reference to how the frame loop calls it.

## Migration Plan

This design introduces the matrix, and the audio change registers its family through the entry points task group 5 defines. The task groups land in order:
- Groups 1 through 8 build the rig, the pure row model, the flush, the mapping document and the shipped default, the boundary, the weathers as tours, the MIDI family, and the panel's mapping editor, shading and help. They are on `main`, save the live MIDI gate (task 1.2).
- Group 9 verifies the change live in a Chrome tab; its first task is done and the rest are open.
- Group 10 maps the two remaining coupling strengths, `bodiesStrength` and `longRangeStrength`, so the shipped `Write` rows cover all six `couplingsOf` reads.
- Group 11 adds the mapping editor's source picker over every registered family, which the audio change's "The sources are mappable before first use" scenario also waits on.

Deployment is additive behind the connect affordance. No stored format changes: presets are untouched, and the matrix storage key is new. Rollback is removal of the new modules and surface, orphaning at most the localStorage key, which the next build ignores.

## Open Questions

1. **Multiple MIDI inputs.** All connected inputs merge into one stream, distinguished only by channel. Whether a device filter or per-device source ids matter is deferrable: source ids are opaque strings, so a later `midi:<device>:cc:1:74` grammar extends without schema change.
2. **A row kind for a self-mover that integrates from live state.** No row kind carries one. A Tour row writes `pointAt(phase)`, a pure function of phase, so it expresses no read-modify-write. No runtime clamp applies `maxStepPerAxis`: the shipped tours stay under their per-axis ceilings by construction, and `checkNoStepExceeds` in `tests/test_climate_core.nim` sweeps each shipped tour at its maximum speed and holds that bound (tasks item 7). Camera drift is the known instance: it reads the camera each frame and adds a displacement, holding no absolute path, and a per-axis step ceiling applied to it would clamp the seam crossing the toroidal camera depends on (`openspec/changes/archive/2026-09-06-camera-drift/design.md`, D1). It therefore stays outside the matrix, advancing from a branch in the frame loop. Whether a fifth row kind carrying an integrator earns its place stays open.
3. **A Fire row that waits for the next onset.** Every Fire action lands on the frame its event arrives. Geiss built its next warp map in the background and then "would wait for a good beat, and then it would suddenly switch" (https://www.geisswerks.com/geiss/secrets.html), so a structural change landed on the music. A Fire row option that holds a fired action until the next event on a named event source (a regime change or a reseed landing on `midi:clock` ordinal 0, or on `audio:onset`) would carry that. `midi:clock` is the exact grid such an option wants. Whether it is a row field or a second row kind stays open.
