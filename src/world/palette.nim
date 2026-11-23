# Pure: compiles on native and JS identically. Presets store a palette by its
# RGB tuples, so the shape returned here is load-bearing beyond config.nim.

import std/math

type
  PaletteScheme* = enum
    psGolden    ## Default. Hues advance by the golden-ratio conjugate, so a changing count never repeats a hue.
    psSpectrum
    psWarm      ## Magenta-red-orange-yellow.
    psCool      ## Green-cyan-blue-violet.
    psOpenColor ## Fixed swatches (https://yeun.github.io/open-color/); saturation and lightness are inert.

  RgbColor* = tuple[red, green, blue: float]
    ## One color as RGB channels, each in [0, 1]; presets store palettes in this shape.

const
  GOLDEN_RATIO_CONJUGATE* = 0.6180339887498949
    ## 1/phi. Successive hue steps of this fraction, taken mod 1, land maximally
    ## far from every hue already placed.

  DEFAULT_SATURATION* = 0.70
  DEFAULT_LIGHTNESS* = 0.55
    ## Vivid against the dark background without clipping to primaries at extreme hues the way S=1.0 would.

  WARM_HUE_START* = -1.0 / 12.0   # -30 deg
  WARM_HUE_SPREAD* = 1.0 / 3.0    # 120 deg
  COOL_HUE_START* = 5.0 / 12.0    # 150 deg
  COOL_HUE_SPREAD* = 1.0 / 3.0    # 120 deg

func rgbFrom8Bit(red8, green8, blue8: int): RgbColor =
  (red: red8.float / 255.0, green: green8.float / 255.0, blue: blue8.float / 255.0)

const OPEN_COLOR_SWATCHES*: array[12, RgbColor] = [
  ## Bright picks from Open Color (https://yeun.github.io/open-color/), ordered
  ## to keep the classic species identities, then filling the widest hue gaps.
  ## Closest pair is violet/indigo at CIE76 dE 24.8, an order of magnitude above
  ## the ~2.3 just-noticeable difference.
  rgbFrom8Bit(0xff, 0x6b, 0x6b),  # red-5
  rgbFrom8Bit(0x51, 0xcf, 0x66),  # green-5
  rgbFrom8Bit(0x33, 0x9a, 0xf0),  # blue-5
  rgbFrom8Bit(0xff, 0xd4, 0x3b),  # yellow-4
  rgbFrom8Bit(0xcc, 0x5d, 0xe8),  # grape-5
  rgbFrom8Bit(0x3b, 0xc9, 0xdb),  # cyan-4
  rgbFrom8Bit(0xff, 0x92, 0x2b),  # orange-5
  rgbFrom8Bit(0x38, 0xd9, 0xa9),  # teal-4
  rgbFrom8Bit(0xf0, 0x65, 0x95),  # pink-5
  rgbFrom8Bit(0x84, 0x5e, 0xf7),  # violet-5
  rgbFrom8Bit(0x5c, 0x7c, 0xfa),  # indigo-5
  rgbFrom8Bit(0x94, 0xd8, 0x2d),  # lime-5
]

func hslToRgb*(hue, saturation, lightness: float): RgbColor =
  ## `hue` is a wheel fraction, any real value, wrapped into [0, 1).
  let wrappedHue = hue - floor(hue)

  if saturation <= 0.0:
    return (red: lightness, green: lightness, blue: lightness)

  let chromaHigh =
    if lightness < 0.5: lightness * (1.0 + saturation)
    else: lightness + saturation - lightness * saturation
  let chromaLow = 2.0 * lightness - chromaHigh

  func hueToChannel(chromaLow, chromaHigh, rawHue: float): float =
    var channelHue = rawHue
    if channelHue < 0.0: channelHue += 1.0
    if channelHue > 1.0: channelHue -= 1.0
    if channelHue < 1.0 / 6.0:
      return chromaLow + (chromaHigh - chromaLow) * 6.0 * channelHue
    if channelHue < 1.0 / 2.0:
      return chromaHigh
    if channelHue < 2.0 / 3.0:
      return chromaLow + (chromaHigh - chromaLow) * (2.0 / 3.0 - channelHue) * 6.0
    return chromaLow

  result = (
    red: hueToChannel(chromaLow, chromaHigh, wrappedHue + 1.0 / 3.0),
    green: hueToChannel(chromaLow, chromaHigh, wrappedHue),
    blue: hueToChannel(chromaLow, chromaHigh, wrappedHue - 1.0 / 3.0)
  )

func hueRangeFor(scheme: PaletteScheme): tuple[start, spread: float] =
  ## Only meaningful for psWarm/psCool; psGolden and psSpectrum generate their hues in generatePalette.
  case scheme
  of psWarm: (start: WARM_HUE_START, spread: WARM_HUE_SPREAD)
  of psCool: (start: COOL_HUE_START, spread: COOL_HUE_SPREAD)
  of psGolden, psSpectrum, psOpenColor: (start: 0.0, spread: 1.0)

func hueAt(scheme: PaletteScheme, index, count: int): float =
  case scheme
  of psGolden:
    result = (index.float * GOLDEN_RATIO_CONJUGATE)
    result -= floor(result)
  of psSpectrum:
    result = index.float / count.float
  of psWarm, psCool:
    let (start, spread) = hueRangeFor(scheme)
    # Single color: place it at the arc's start rather than dividing by zero.
    let arcPosition = if count <= 1: 0.0 else: index.float / (count - 1).float
    result = start + arcPosition * spread
    result -= floor(result)
  of psOpenColor:
    # Not hue-generated: generatePalette never consults hueAt for this scheme.
    # Guarded so a future call path fails loudly.
    raise newException(ValueError, "psOpenColor has no hue sequence")

func generatePalette*(count: int, scheme: PaletteScheme = psGolden;
    saturation: float = DEFAULT_SATURATION,
    lightness: float = DEFAULT_LIGHTNESS): seq[RgbColor] =
  if count <= 0:
    return @[]

  result = newSeq[RgbColor](count)
  if scheme == psOpenColor:
    # Truncate below the swatch count, wrap above.
    for colorIndex in 0 ..< count:
      result[colorIndex] = OPEN_COLOR_SWATCHES[colorIndex mod OPEN_COLOR_SWATCHES.len]
    return

  for colorIndex in 0 ..< count:
    let hue = hueAt(scheme, colorIndex, count)
    result[colorIndex] = hslToRgb(hue, saturation, lightness)

func flattenPalette*(palette: seq[RgbColor]): seq[float] =
  ## Interleaved [r0, g0, b0, r1, ...], the layout config.COLORS expects.
  result = newSeq[float](palette.len * 3)
  for colorIndex, color in palette:
    result[colorIndex * 3 + 0] = color.red
    result[colorIndex * 3 + 1] = color.green
    result[colorIndex * 3 + 2] = color.blue
