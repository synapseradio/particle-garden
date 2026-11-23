# src/core/trail_core.nim: the trail's geometric decay (what fade.wgsl runs) and the trail-length slider's mapping onto it (what webgpu_render.nim writes into the fade uniform).
# `persistenceReferenceFrames`, the reference frames a trail takes to decay to 1/e, is what a response probe reads: fadeAmount crowds into the top of its range while the trail keeps growing.

import std/[unittest, math, random]
import ../src/core/trail_core
import ../src/world/config_ranges
import ../src/world/render_state

const TRAIL_CORE_TESTS_LOADED* = true

const
  EPSILON = 1e-12
  FRAME_TOLERANCE = 1e-9
  SWEEP_STEPS = 64

func sweptLength(step: int): float =
  TRAIL_LENGTH_MIN +
    (TRAIL_LENGTH_MAX - TRAIL_LENGTH_MIN) * step.float / SWEEP_STEPS.float


suite "The Trail Decays Geometrically":
  test "persistence length is 1/e frames at the fade amount":
    # fade.wgsl multiplies the previous frame's alpha by fadeAmount every frame,
    # so brightness after n frames is fadeAmount^n and the 1/e point sits at n =
    # -1 / ln(fadeAmount).
    for step in 1 .. SWEEP_STEPS:
      let fade = fadeAmountFor(sweptLength(step))
      let frames = persistenceFramesForFade(fade)
      check frames > 0.0
      check abs(pow(fade, frames) - 1.0 / E) < FRAME_TOLERANCE

      # The same answer by iteration, as the fade pass does: one frame short is
      # still brighter than 1/e, one frame past is dimmer.
      var alpha = 1.0
      for _ in 0 ..< int(floor(frames)):
        alpha = fadedAlpha(alpha, fade)
      check alpha >= 1.0 / E - FRAME_TOLERANCE
      alpha = fadedAlpha(alpha, fade)
      check alpha < 1.0 / E

  test "zero fade amount gives zero persistence":
    # webgpu_render writes fadeAmount 0 for a zero-length trail and fade.wgsl
    # then keeps nothing, so a persistence of one frame would credit a frame the
    # viewer never sees.
    check persistenceFramesForFade(0.0) == 0.0
    check persistenceReferenceFrames(TRAIL_LENGTH_MIN) == 0.0
    check fadeAmountFor(TRAIL_LENGTH_MIN) == 0.0
    check fadedAlpha(1.0, 0.0) == 0.0

  test "the mix carries the trail's colour at the alpha's own rate":
    # fade.wgsl mixes the previous colour toward the background with the same
    # fadeAmount, so one rate governs the whole trail.
    let fade = fadeAmountFor(TRAIL_LENGTH_WHEN_ENABLED)
    for background in [0.0, 0.04, 0.06]:
      for previous in [0.0, 0.25, 1.0]:
        let faded = fadedChannel(background, previous, fade)
        check abs((faded - background) - fade * (previous - background)) <
          EPSILON


suite "The Trail Slider Buys Reference Frames":
  test "persistence rises monotonically with trailLength":
    var previous = -1.0
    for step in 0 .. SWEEP_STEPS:
      let frames = persistenceReferenceFrames(sweptLength(step))
      check frames > previous
      previous = frames

  test "persistence in reference frames is linear in trail length":
    # fadeAmountFor crowds into the top of its range (0.963 by a fifth of the
    # track, 0.993 at the end) while the reference frames are proportional to
    # the position: persistence = trailLength * TRAIL_FRAMES_PER_DIAMETER /
    # ln(1/residual).
    let expectedSlope = TRAIL_FRAMES_PER_DIAMETER /
      ln(1.0 / TRAIL_RESIDUAL_FRACTION)
    for step in 1 .. SWEEP_STEPS:
      let length = sweptLength(step)
      check abs(persistenceReferenceFrames(length) - length * expectedSlope) <
        FRAME_TOLERANCE

  test "a trail decays to the residual fraction over the reference frames it names":
    # A trail of L diameters is meant to be visible for L * frames-per-diameter
    # reference frames: 25 diameters decays to 5% over roughly 50.
    for length in [TRAIL_LENGTH_WHEN_ENABLED, TRAIL_LENGTH_MAX,
        TRAIL_LENGTH_MAX * 0.1]:
      let fade = fadeAmountFor(length)
      let visibleFrames = length * TRAIL_FRAMES_PER_DIAMETER
      check abs(pow(fade, visibleFrames) - TRAIL_RESIDUAL_FRACTION) <
        FRAME_TOLERANCE

  test "the fade multiplier stays inside the range the shader can use":
    # A fadeAmount at or above 1 would keep the previous frame whole and never
    # clear; below 0 it would invert the trail.
    for step in 0 .. SWEEP_STEPS:
      let fade = fadeAmountFor(sweptLength(step))
      check fade >= 0.0
      check fade < 1.0


suite "The Trail Elongates With Length":
  test "the elongation scale pins the shipped motion-blur mapping":
    # render.wgsl stretches dots along their velocity by this multiplier; zero
    # length elongates nothing and 100 diameters doubles the stretch.
    check trailElongationScale(0.0) == 0.0
    check abs(trailElongationScale(100.0) - 2.0) < 1e-12

  test "the elongation scale is linear in trail length":
    for step in 0 .. SWEEP_STEPS:
      let length = sweptLength(step)
      check abs(trailElongationScale(length) -
        length * TRAIL_ELONGATION_PER_DIAMETER) < 1e-12


suite "The Trail Opens From Rest Without A Step":
  # Speeds in a settled lattice oscillate around zero, so any step in this curve
  # at elongN = 0 fires across the whole field at once, which a viewer reports
  # as flicker.
  const
    SPINE_SAMPLES = 32
    OPENING_STEPS = 24
    TAPER_TOLERANCE = 1e-6

  func sampledAlongN(sample: int, elongN: float): float =
    let tailEdge = -(1.0 + elongN)
    tailEdge + (1.0 - tailEdge) * sample.float / SPINE_SAMPLES.float

  test "a motionless particle carries one flat alpha across its whole disc":
    for sample in 0 .. SPINE_SAMPLES:
      check abs(trailTaperAlpha(sampledAlongN(sample, 0.0), 0.0) - 1.0) <
        TAPER_TOLERANCE

  test "the taper never fades deeper than the tail that earns it":
    # However far the alpha sits from flat, the tail is at least that long, so
    # sweeping elongN toward zero squeezes the spine onto the flat disc with no
    # step to cross. Applying the full head-to-tip curve to every non-zero tail
    # fails this at the tail edge.
    for step in 1 .. OPENING_STEPS:
      let elongN = pow(10.0, -step.float / 3.0)
      for sample in 0 .. SPINE_SAMPLES:
        let alpha = trailTaperAlpha(sampledAlongN(sample, elongN), elongN)
        checkpoint("elongN " & $elongN & " alpha " & $alpha)
        check 1.0 - alpha <= min(elongN, 1.0) + TAPER_TOLERANCE

  test "a tail too short to see leaves the disc flat":
    # One frame out of rest the tail measures a millionth of a radius, so the
    # particle's brightness may not have moved.
    let elongN = 1e-6
    for sample in 0 .. SPINE_SAMPLES:
      let alpha = trailTaperAlpha(sampledAlongN(sample, elongN), elongN)
      check abs(alpha - 1.0) < 1e-5

  test "a tail that is open fades from head to tip":
    let head = trailTaperAlpha(1.0, 2.0)
    let tip = trailTaperAlpha(-3.0, 2.0)
    check head > tip
    check abs(head - 1.0) < TAPER_TOLERANCE
    check tip < 0.05

  test "alpha never leaves the range a blend can use":
    for step in 0 .. OPENING_STEPS:
      let elongN = step.float * 0.25
      for sample in 0 .. SPINE_SAMPLES:
        let alpha = trailTaperAlpha(sampledAlongN(sample, elongN), elongN)
        check alpha >= 0.0
        check alpha <= 1.0


suite "The Trail Fades Per Reference Frame":
  const
    FF_SEQUENCE_SEED = 20_260_922
    FF_SPANS = [(span: 1.0, steps: 3), (span: 120.0, steps: 12),
      (span: 600.0, steps: 40)]
      ## Frame factors are drawn from [0, min(30, remaining)], a subrange of the
      ## app's ff domain [0, 30].
    FF_TRIALS_PER_SPAN = 5
    FADE_PRODUCT_TOLERANCE = 1e-6

  template checkNoVerdicts(verdicts: seq[string]) =
    for message in verdicts[0 ..< min(verdicts.len, 4)]:
      checkpoint message
    check verdicts.len == 0

  func ffSequenceSumming(rng: var Rand, span: float, steps: int): seq[float] =
    result = newSeq[float](steps)
    var total = 0.0
    for i in 0 ..< steps - 1:
      let v = rng.rand(0.0 .. min(30.0, span - total))
      result[i] = v
      total += v
    result[steps - 1] = span - total

  test "a trail keeps the same share over the same world time at every frame factor":
    # frameFadeFor(L, ff) = fadeRef^ff, so any split of a span of reference
    # frames must multiply back to fadeRef^(sum of ff).
    var rng = initRand(FF_SEQUENCE_SEED)
    var verdicts: seq[string]
    for step in 1 .. SWEEP_STEPS:
      let length = sweptLength(step)
      for spanCase in FF_SPANS:
        for trial in 0 ..< FF_TRIALS_PER_SPAN:
          let sequence = ffSequenceSumming(rng, spanCase.span, spanCase.steps)
          var product = 1.0
          for ff in sequence:
            product *= frameFadeFor(length, ff)
          let expected = pow(TRAIL_RESIDUAL_FRACTION,
            spanCase.span / (length * TRAIL_FRAMES_PER_DIAMETER))
          if abs(product - expected) > FADE_PRODUCT_TOLERANCE:
            verdicts.add "L " & $length & " span " & $spanCase.span &
              " trial " & $trial & ": product " & $product & ", expected " &
              $expected
    checkNoVerdicts(verdicts)

  test "a zero-length trail clears at every frame factor":
    # pow(0.0, 0.0) is 1 in Nim's std/math, so the zero-length branch must run
    # ahead of the power or a stopped frame would keep a cleared trail whole.
    for ff in [0.0, 0.084, 0.42, 1.0, 30.0]:
      check frameFadeFor(0.0, ff) == 0.0

  test "a frame that advances no world time keeps the trail whole":
    # ff 0 means the world did not move this frame, so no trail may fade.
    for length in [1.0, 25.0, 200.0]:
      check frameFadeFor(length, 0.0) == 1.0
