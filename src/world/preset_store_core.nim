# Pure module: no FFI, no DOM, std/strutils only; compiles on native and JS backends.

import std/strutils

const PRESET_KEY_PREFIX* = "pg.presets."

const PRESET_INDEX_KEY* = "pg.presets.index"
  ## The localStorage key holding the JSON array of saved preset names.

func normalizePresetName*(raw: string): string =
  ## Idempotent. An all-whitespace input yields "", which the caller rejects.
  let trimmed = raw.strip()
  if trimmed.len == 0:
    return ""
  result = newStringOfCap(trimmed.len)
  var previousWasSpace = false
  for character in trimmed:
    if character in Whitespace:
      if not previousWasSpace:
        result.add(' ')
      previousWasSpace = true
    else:
      result.add(character)
      previousWasSpace = false

# ORDER IS THE CONTRACT: speciesCount applies before the per-species arrays
# (sized by it) and before particleCount, the one step that re-inits; the matrix
# must already be sized for the target species count then, or newly exposed cells
# render against stale species indices for one frame.

type
  PresetApplyStep* = enum
    pasSpeciesCount   ## setSpeciesCount(n, randomizeNew = false), no re-init.
    pasParticleCount  ## Write particleCount, then trigger the one re-init.
    pasMatrix
    pasChemistry
    pasPalette
    pasScalars
    pasUiRefresh

func presetApplySteps*(): seq[PresetApplyStep] =
  ## No step selects a world, because there is one: a preset's coupling
  ## strengths are ordinary scalars and land with the rest under `pasScalars`.
  @[pasSpeciesCount, pasParticleCount, pasMatrix, pasChemistry, pasPalette,
    pasScalars, pasUiRefresh]
