## MODIFIED Requirements

### Requirement: Dormancy evaluates where its state already lives

The boundary SHALL evaluate a dormancy predicate over panel-visible state (a strength, a toggle,
another parameter's value) synchronously against the state the panel already mirrors, and SHALL
evaluate a predicate over world state against the pushed stats it already streams. It SHALL add
neither a new subscription nor a per-frame call for either. `dormantParams()` answers id to verdict
in one synchronous call, reading parameter fields field by field and the world signals from the last
stats push (the `dormantParams` export in `src/api/web_api.nim`), and the panel calls it on its own writes
and on each stats push (`refreshDormancy` in `createPanelController`, `web-ui/src/state.ts`).

A predicate over a parameter SHALL read that parameter's effective value: the last flush's effective
table where a modulation has lifted the parameter (`mirrorModulated` in `src/api/web_api.nim`), and the
stored simulation or render record otherwise. The stored records and the preset export stay the
player's own; a modulation moves what dormancy reads and never what is stored or saved.

The stats stream already runs on a loop-side cadence and the panel already holds every value it
sets; a second push path for either would duplicate a channel that exists.

Enforcement: `tests/test_dormancy.nim` suite "Dormancy Predicates Name Real State" holds every carried `dormantWhen` to a registered
predicate and every registered predicate to a carrier, and the suite walks each predicate's named
fields against the state records, so a renamed field breaks loudly. What a predicate means, and the
promise of no new subscription and no per-frame call, are **agent-checkable**: launch the app,
toggle bloom off, and confirm the grade controls dim in the same tick as the toggle with no stats
push in between; then, with feed and kill at a named regime, let the field ignite and confirm the
feed and kill controls (`rdFeed`, `rdKill`, dormant under `fieldSubcritical`,
`src/control/dormancy.nim`) wake on the next stats push and no sooner. That a predicate reads the
effective value is **agent-checkable** the same way: with Fluid stored at 0, route a modulation that
lifts it, and confirm the fluid's dependants wake while the stored Fluid and the exported preset still
read 0.

#### Scenario: A modulated parameter wakes its dependants
- **WHEN** Fluid is stored at 0 and a modulation lifts its effective value above 0
- **THEN** the controls that dim with the fluid read awake on the next dormancy evaluation, and the
  stored Fluid and the preset export still read 0

#### Scenario: A config-conditioned control wakes in the same tick
- **WHEN** the player enables bloom
- **THEN** the grade controls leave dormancy in the same tick as the toggle, with no stats push in
  between

#### Scenario: A world-conditioned control follows the stats cadence
- **WHEN** the field ignites while the panel is open, with feed and kill at a named regime
- **THEN** the feed and kill controls leave dormancy on the next stats push

## ADDED Requirements

### Requirement: Every number and catalog the panel displays comes from Nim

The boundary SHALL serve, from Nim, every value the panel renders: the descriptor payload built once
at module-eval time (`descriptorArray` in `src/api/web_api.nim`, exposed as `descriptor`), the named reaction-diffusion
regime catalog carrying each regime's id, label, coordinates, and deposit floor, with one row per
pattern-scale step where a regime's coordinates drift across the band (`regimeArrayImpl` in `src/api/web_api.nim`,
served as `rdRegimes`, the table itself in `config_ranges.nim`), the palette-scheme catalog
(`paletteSchemeArray` in `src/api/web_api.nim`), the preset storage keys (`presetKeys` in `src/api/web_api.nim`), and the
species and matrix-cell colors computed by Nim color math (`speciesColor` and `matrixCellColor` in `src/api/web_api.nim`). TypeScript
SHALL restate none of them: `web-ui/src/garden-api.ts` declares types and no values.

Enforcement: the palette-scheme labels come from an exhaustive `case` over `PaletteScheme`
(`paletteSchemeLabel` in `src/api/web_api.nim`), so a scheme with no label fails the Nim build. The served scheme list
is written out by hand (the scheme array literal in `paletteSchemeArray`, `src/api/web_api.nim`), so a scheme left off it would be absent from the panel
with nothing failing; that is **unenforced**, closed by iterating `PaletteScheme`'s range. The
descriptor table's agreement with the range and default authorities is pinned by
`tests/test_param_descriptor.nim`. That TypeScript restates none of the served numbers is
**agent-checkable**: search `web-ui/src/` for a numeric or string literal standing in for a served
range, default, coordinate, label, or storage key, and confirm each candidate arrives from the
boundary instead.

#### Scenario: A slider is drawn entirely from served numbers
- **WHEN** the panel renders a parameter control
- **THEN** its range, step, precision, default, label, group, and hint all come from `descriptor()`

#### Scenario: An unlabelled palette scheme fails the build
- **WHEN** a palette scheme is added to `PaletteScheme` without a label branch
- **THEN** `just happen` fails at the Nim compile step

## REMOVED Requirements

### Requirement: The boundary serves every number and catalog the panel displays

**Reason**: The colormap catalog and the build assertion that guarded its labels leave with the colormap, because the reaction-diffusion field is no longer drawn. A MODIFIED block cannot drop the requirement's colormap scenario, so the requirement is restated under a new name.

**Migration**: "Every number and catalog the panel displays comes from Nim" carries every other clause unchanged. The regime catalog gains its per-scale rows. The palette-scheme label `case` takes over the build-time guard.
