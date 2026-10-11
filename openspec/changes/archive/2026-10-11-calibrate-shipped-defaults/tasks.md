## 1. Correct the two false comments

- [x] 1.1 Read the `sphRadiusFraction` default in `src/preset.nim`'s defaults record and confirm it is
      `1.0`, matching `sphRadiusFraction` in `src/ui/state/simulation_state.nim`'s defaults; the check
      is that both literals read `1.0`
      > 2026-10-03: corrected; replaced the path:line citations of `src/preset.nim` and `simulation_state.nim`.
- [x] 1.2 Rewrite the comment on that default in `src/preset.nim` so it states what the code does: the
      shipped default is the whole interaction radius, and the v1 branch pins `1.0` because that is
      the kernel a v1 fluid ran. Remove the claim that the default sits below 1 and the reference to
      a superseded change. Verify no sentence beside the field contradicts its value
      > 2026-10-03: corrected; replaced the path:line citations of `src/preset.nim`.
- [x] 1.3 Rewrite the comment on the v1 decode branch's `sphRadiusFraction` pin in `src/preset.nim`
      the same way: drop "not the shipped default, which sits below 1", keep the pinning rationale,
      which stands on its own. Verify by reading the pinned value against the new comment
      > 2026-10-03: corrected; replaced the path:line citations of `src/preset.nim`.
- [x] 1.4 `just happen` builds and `just check` is green; `grep -n 'below 1' src/preset.nim` returns
      nothing

## 2. Derive the SPH radius fraction floor

- [x] 2.1 **The red step.** In `src/shader_config.nim`, add `SPH_RADIUS_FRACTION_MIN` and
      `INTERACTION_RADIUS_MIN` to the existing `from config_ranges import` line, and after that import
      add the static assertion `SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN.float >
      sqrt(activeConfig.tuning.minDistanceSq)` with a message naming the pair distance floor. Confirm
      `nim c src/shader_config.nim` fails at it against today's 0.1
- [x] 2.2 Set `SPH_RADIUS_FRACTION_MIN` in `src/config_ranges.nim` to `0.21` (it still reads
      `0.1`). The comment already carries the strictly-positive reason, the 2 px pair floor,
      `r >= h` returning 0 and the 0.2 edge at `INTERACTION_RADIUS_MIN`. What remains: replace its
      sentence that 0.1 is 1 px with the shipped value 0.21, add the control's precision 2 and why
      0.2 itself is inert, and name the assertion's home in `src/shader_config.nim`. Confirm the
      build passes the assertion
- [x] 2.3 Run `nim c -r tests/test_param_descriptor.nim` and `nim c -r tests/test_preset.nim` with the
      `quality_flags` from the `justfile`: the notch sweep re-scopes from the new floor and every
      labelled stiffness notch stays live; the decode tests that write `SPH_RADIUS_FRACTION_MIN`
      read it back
- [x] 2.4 The `sphRadiusFraction min` row in `docs/slider-interactions.md` § 7 already carries the
      arithmetic (the 2 px floor, `r >= h`, the 0.2 edge) and cites no calibration task. It still
      reads "min 0.1" with status "B (the value 0.1); D (the inert edge 0.2)". When 2.2 lands,
      retitle it "min 0.21", set status D, and cite the static assertion in `src/shader_config.nim`
- [x] 2.5 Add a Build-asserted row to `docs/enforcement.md` for the SPH radius fraction floor: the
      static assertion in `src/shader_config.nim` fails the compile when
      `SPH_RADIUS_FRACTION_MIN × INTERACTION_RADIUS_MIN` no longer exceeds `sqrt(minDistanceSq)`

## 3. Record the look choices

- [x] 3.1 Rewrite the comments on `CROWDING_STRENGTH_MAX` and `MATRIX_MAX_VALUE` in
      `src/config_ranges.nim`, `FORCE_WEATHER_WAYPOINTS` in the same file, and
      `FORCE_WEATHER_DEFAULT_SPEED` in `src/climate_core.nim`, so each states its value as picked by
      ear in play and keeps its present fact and its § 7 link. Verify by reading each comment against
      `specs/parameter-range-authority/spec.md` and `specs/weather/spec.md`
- [x] 3.2 Set the four rows in `docs/slider-interactions.md` § 7 (`crowdingStrength max`, `matrix
      spread ±0.33`, `Force Weather waypoints`, `forceWeatherSpeed default 0.5`) to status B, with
      the "What sets it" cell empty (`—`) because status B (picked by ear, with any run kept as
      explanation only) is the look-choice record, and no
      citation of a `calibrate-shipped-defaults` task or of the main weather spec's **unenforced**
      line. Verified: the four rows read B, and `grep -n 'calibrate-shipped-defaults'
      docs/slider-interactions.md` returns nothing
      > 2026-10-03: corrected; replaced an open instruction to write a look-choice record into the "What calibrates it" column, and quoted that column's renamed header "What sets it".
- [x] 3.3 Read `docs/help/10-simulation.md`, `docs/help/12-species.md` and `docs/help/30-fluid.md` and
      confirm each still states what the code does; edit only a sentence the new floor made false

## 4. Close

- [x] 4.1 `openspec validate calibrate-shipped-defaults --strict` reports the change valid
- [x] 4.2 `just happen` builds and `just check` is green on a clean tree
