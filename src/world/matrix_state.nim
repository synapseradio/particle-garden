
import std/math

import config_ranges


func matrixIndex*(row, col: int): int =
  ## Row = species feeling the force
  ## Col = species exerting the force
  row * SPECIES_COUNT_MAX + col

func matrixCoords*(index: int): tuple[row, col: int] =
  (row: index div SPECIES_COUNT_MAX, col: index mod SPECIES_COUNT_MAX)

func isValidIndex*(row, col, speciesCount: int): bool =
  row >= 0 and row < speciesCount and
  col >= 0 and col < speciesCount and
  speciesCount <= SPECIES_COUNT_MAX

func clampMatrixValue*(value: float): float =
  max(MATRIX_MIN_VALUE, min(MATRIX_MAX_VALUE, value))

func isAttraction*(value: float): bool =
  value > 0.0

func isRepulsion*(value: float): bool =
  value < 0.0

func isNeutral*(value: float): bool =
  abs(value) < 0.001

type
  CellColor* = object
    hue*: int          ## 0=red (repulsion), 120=green (attraction)
    saturation*: int
    lightness*: int
    alpha*: float

func cellColorFromValue*(value: float): CellColor =
  ## Saturation reads strength as a fraction of the served bound, so a full-strength cell saturates whatever the band; an absolute scale goes grey when the range narrows.
  let hue = if value > 0: 120 else: 0
  let saturation = int(round(abs(value) / MATRIX_MAX_VALUE * 100.0))
  CellColor(
    hue: hue,
    saturation: min(100, saturation),
    lightness: 40,
    alpha: 0.7
  )

func toHslaString*(color: CellColor): string =
  "hsla(" & $color.hue & "," & $color.saturation & "%," & $color.lightness & "%," & $color.alpha & ")"

type
  SpeciesColor* = object
    red*, green*, blue*: int
    alpha*: float

func speciesColorFromIndex*(index: int, colors: openArray[float]): SpeciesColor =
  ## Colors array is interleaved RGB (3 floats per species).
  let offset = index * 3
  if offset + 2 < colors.len:
    SpeciesColor(
      red: int(colors[offset] * 255.0),
      green: int(colors[offset + 1] * 255.0),
      blue: int(colors[offset + 2] * 255.0),
      alpha: 0.5
    )
  else:
    SpeciesColor(red: 128, green: 128, blue: 128, alpha: 0.5)

func toRgbaString*(color: SpeciesColor): string =
  "rgba(" & $color.red & "," & $color.green & "," & $color.blue & "," & $color.alpha & ")"

type
  MatrixCell* = tuple[row, col: int]

func newlyExposedCells*(oldCount, newCount: int): seq[MatrixCell] =
  ## The L-shaped band a species-count grow exposes. Shrinks expose nothing: hidden values persist in the buffer.
  if newCount <= oldCount:
    return @[]
  for row in 0 ..< newCount:
    for col in 0 ..< newCount:
      if row >= oldCount or col >= oldCount:
        result.add((row: row, col: col))

func sampleRuleValue*(sigma: float, nextGaussian: proc(): float): float
    {.effectsOf: nextGaussian.} =
  ## Standard-normal draws scaled by sigma times the served bound, rejecting products outside the bounds. Sigma is a fraction of the bound so a re-ranged matrix keeps its character; rejection keeps the bell shape that clamping would pile onto the boundaries.
  result = nextGaussian() * sigma * MATRIX_MAX_VALUE
  while result < MATRIX_MIN_VALUE or result > MATRIX_MAX_VALUE:
    result = nextGaussian() * sigma * MATRIX_MAX_VALUE
