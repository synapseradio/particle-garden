# Pure so the native suite tests what blur.wgsl receives. The shader samples the
# centre tap once and each side tap twice, so it needs only the half kernel
# (centre + one side), length radius + 1. The full kernel sums to 1, so
# centre + 2*sum(sides) == 1, which the shader relies on to preserve brightness.

import std/[math, strutils]

const
  BLOOM_BLUR_RADIUS* = 4
    ## Taps per side; the WGSL kernel array is BLOOM_BLUR_RADIUS + 1 long.
  BLOOM_BLUR_SIGMA* = 2.0
    ## In half-resolution texels.

  BLOOM_DEFAULT_INTENSITY* = 0.0
    ## Bloom strength; at 0 the render skips every bloom pass.
  BLOOM_SWITCH_ON_INTENSITY* = 1.0
    ## The strength toggleBloom lights before any strength above 0 was set.
  BLOOM_DEFAULT_EXPOSURE* = 1.0
  BLOOM_DEFAULT_SATURATION* = 1.0
  BLOOM_DEFAULT_CONTRAST* = 1.0
  BLOOM_DEFAULT_TEMPERATURE* = 0.0
    ## Signed warm/cool shift; 0 is neutral.

func gaussianKernel1D*(radius: int, sigma: float): seq[float] =
  result = newSeq[float](2 * radius + 1)
  let twoSigmaSq = 2.0 * sigma * sigma
  var total = 0.0
  for tap in -radius .. radius:
    let weight = exp(-(tap.float * tap.float) / twoSigmaSq)
    result[tap + radius] = weight
    total += weight
  for index in 0 ..< result.len:
    result[index] = result[index] / total

func bloomHalfKernel*(): seq[float] =
  ## Index i weights both the +i and -i taps.
  let full = gaussianKernel1D(BLOOM_BLUR_RADIUS, BLOOM_BLUR_SIGMA)
  for index in 0 .. BLOOM_BLUR_RADIUS:
    result.add full[BLOOM_BLUR_RADIUS + index]

func bloomWeightCount*(): int =
  BLOOM_BLUR_RADIUS + 1

func bloomWeightsWgsl*(): string =
  ## Each value carries a decimal point so it types as f32, never abstract-int.
  var parts: seq[string]
  for weight in bloomHalfKernel():
    parts.add formatFloat(weight, ffDecimal, 8)
  parts.join(", ")

# Mirrors web/shaders/modules/tonemap_grade.wgsl, the grading authority
# tonemap.wgsl runs, per channel: ACES and every grade step act channelwise, so
# a scalar mirror composes exactly.

func tonemapLuminance*(r, g, b: float): float =
  ## Rec. 709 luminance, the weights tonemap_grade.wgsl's `luminance` uses.
  0.2126 * r + 0.7152 * g + 0.0722 * b

func acesFilmic*(hdr: float): float =
  ## One channel of the Narkowicz ACES approximation, clamped to [0, 1].
  clamp(hdr * (2.51 * hdr + 0.03) / (hdr * (2.43 * hdr + 0.59) + 0.14),
    0.0, 1.0)

func gradedRgb*(lightR, lightG, lightB, exposure, saturation, contrast,
    temperature: float): tuple[r, g, b: float] =
  var cr = acesFilmic(lightR * exposure)
  var cg = acesFilmic(lightG * exposure)
  var cb = acesFilmic(lightB * exposure)
  let lum = tonemapLuminance(cr, cg, cb)
  cr = lum + saturation * (cr - lum)
  cg = lum + saturation * (cg - lum)
  cb = lum + saturation * (cb - lum)
  cr = (cr - 0.5) * contrast + 0.5
  cg = (cg - 0.5) * contrast + 0.5
  cb = (cb - 0.5) * contrast + 0.5
  cr = cr * (1.0 + temperature * 0.1)
  cb = cb * (1.0 - temperature * 0.1)
  (r: clamp(cr, 0.0, 1.0), g: clamp(cg, 0.0, 1.0), b: clamp(cb, 0.0, 1.0))
