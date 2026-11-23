# Not part of SimConfig or the preset store: scheme, saturation and lightness
# are local UI state, not a saved-preset field.

import palette
import ../core/memory_layout

export palette, memory_layout

type
  PaletteEditorState* = object
    scheme*: PaletteScheme
    saturation*: float
    lightness*: float
    isCustom*: bool
      ## True when config.COLORS was set externally (a preset load). The
      ## generated palette is suspended until withScheme picks a scheme, the
      ## intended overwrite.

func initPaletteEditorState*(): PaletteEditorState =
  PaletteEditorState(
    scheme: psOpenColor,
    saturation: DEFAULT_SATURATION,
    lightness: DEFAULT_LIGHTNESS,
    isCustom: false
  )

func withCustom*(state: PaletteEditorState): PaletteEditorState =
  result = state
  result.isCustom = true

func withScheme*(state: PaletteEditorState,
    scheme: PaletteScheme): PaletteEditorState =
  result = state
  result.scheme = scheme
  result.isCustom = false

func schemeId*(scheme: PaletteScheme): string =
  case scheme
  of psOpenColor: "open-color"
  of psGolden: "golden"
  of psSpectrum: "spectrum"
  of psWarm: "warm"
  of psCool: "cool"

func parsePaletteScheme*(id: string): PaletteScheme =
  ## Inverse of schemeId. Raises ValueError for an unknown id — callers
  ## dealing with untrusted input catch and fall back explicitly.
  for scheme in PaletteScheme:
    if schemeId(scheme) == id:
      return scheme
  raise newException(ValueError, "unknown palette scheme id: " & id)


func paletteFor*(state: PaletteEditorState): seq[RgbColor] =
  generatePalette(MAX_SPECIES, state.scheme, state.saturation, state.lightness)

func flatPaletteFor*(state: PaletteEditorState): seq[float] =
  flattenPalette(paletteFor(state))
