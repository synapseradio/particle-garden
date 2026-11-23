# Pure. The decay itself runs in web/shaders/src/post/fade.wgsl, which no native
# test can execute, so `fadedAlpha` and `fadedChannel` mirror it;
# src/runtime/webgpu_render.nim calls `fadeAmountFor` when it writes the fade
# uniform, so the GPU's number is the number the suite measures.
# `persistenceReferenceFrames` is the observable the slider is measured through:
# the fade multiplier crowds into the top of its range while the trail keeps
# lengthening, and reference frames are what a viewer watches.

import std/math

const
  TRAIL_FRAMES_PER_DIAMETER* = 2.0
    ## Reference frames a typical particle takes to cross one of its diameters,
    ## turning a length in diameters into a frame count. At 60 Hz and Time Scale
    ## 0.5 a rendered frame spans one reference frame.
  TRAIL_RESIDUAL_FRACTION* = 0.05
    ## What is left of a trail at the end of its frames: faint enough to read as
    ## its end, bright enough that the decay does not visibly stop early.
  TRAIL_ELONGATION_PER_DIAMETER* = 0.02
    ## Motion-blur elongation render.wgsl applies per diameter: dots stretch
    ## along their velocity by trailLength * this.
  TRAIL_TAPER_FULL_ELONGATION* = 1.0
    ## Tail length, in particle radii, at which the head-to-tip fade reaches its
    ## full depth; shorter tails fade proportionally less.

func fadeAmountFor*(trailLength: float): float =
  ## Zero length keeps nothing: the pass clears, so a zero-length trail is
  ## invisible rather than permanent. Above zero, the multiplier decays the trail
  ## to TRAIL_RESIDUAL_FRACTION over the reference frames the length names.
  if trailLength <= 0.0:
    0.0
  else:
    let visibleFrames = trailLength * TRAIL_FRAMES_PER_DIAMETER
    pow(TRAIL_RESIDUAL_FRACTION, 1.0 / visibleFrames)

func frameFadeFor*(trailLength, frameFactor: float): float =
  if trailLength <= 0.0:
    0.0
  else:
    pow(fadeAmountFor(trailLength), frameFactor)

func trailElongationScale*(trailLength: float): float =
  ## Linear, so the stretch reads as the same effect the fade lengthens.
  trailLength * TRAIL_ELONGATION_PER_DIAMETER

func trailTaperAlpha*(alongN, elongN: float): float =
  ## `alongN` is the fragment's position along the velocity axis in radius
  ## units: +1 at the head edge, -(1 + elongN) at the tail edge. `elongN` is the
  ## tail's length in the same units. Taper depth scales with elongN so a
  ## particle leaving rest does not flash: the full curve on any nonzero tail
  ## drops a barely-moving particle to a half-faded disc while its tail is too
  ## short to see, and speeds in a settled lattice cross zero every frame.
  let e = max(elongN, 0.0)
  let u = clamp((1.0 - alongN) / (2.0 + e), 0.0, 1.0)
  let depth = min(e / TRAIL_TAPER_FULL_ELONGATION, 1.0)
  1.0 - depth * (1.0 - sqrt(1.0 - u))

func fadedAlpha*(previousAlpha, fadeAmount: float): float =
  previousAlpha * fadeAmount

func fadedChannel*(background, previous, fadeAmount: float): float =
  ## The colour falls toward the background rather than black, at the rate alpha
  ## falls toward nothing.
  background + (previous - background) * fadeAmount

func persistenceFramesForFade*(fadeAmount: float): float =
  ## fadeAmount^n = 1/e, so n = -1 / ln(fadeAmount). A fade amount of zero
  ## persists for no frames: the pass clears.
  if fadeAmount <= 0.0:
    0.0
  else:
    -1.0 / ln(fadeAmount)

func persistenceReferenceFrames*(trailLength: float): float =
  ## Composing the two functions above collapses to trailLength *
  ## TRAIL_FRAMES_PER_DIAMETER / ln(1 / TRAIL_RESIDUAL_FRACTION), written out so
  ## a change to either half stays visible.
  persistenceFramesForFade(fadeAmountFor(trailLength))
