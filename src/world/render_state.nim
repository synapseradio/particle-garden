# The defaults here are the single authoritative ones; createConfig copies them into CONFIG.

import ../core/bloom_core
import camera_drift

type
  RenderState* = object
    particleSize*: int
    trails*: bool
    trailLength*: float       ## Trail length in particle diameters (0 = no trails).
    glowIntensity*: float
    velocityGlowScale*: float
    glowRadiusScale*: float   ## Glow halo radius = (particleSize+1) * this
    glowFalloff*: float       ## Gaussian falloff exponent (higher = tighter)
    glowWarmth*: float        ## Density-driven warm shift, [0,1]
    # At bloomIntensity 0 the render skips the whole bloom path; the grade fields act only inside it.
    bloomIntensity*: float    ## Gain on the blurred bloom in the composite
    exposure*: float          ## HDR exposure before the ACES tonemap
    saturation*: float        ## Grade: 1 = unchanged, 0 = greyscale
    contrast*: float          ## Grade: 1 = unchanged, around a 0.5 pivot
    temperature*: float       ## Grade: signed warm/cool tint, 0 = neutral
    # Read by the frame loop, never by a shader.
    cameraDrift*: bool
    cameraDriftSpeed*: float   ## View widths the camera travels per minute.

const TRAIL_LENGTH_WHEN_ENABLED* = 25.0
  ## The length the Trails toggle lifts a zero-length trail to: at length 0 the
  ## fade pass retains nothing, so the toggle would switch on a pass that clears.
  ## 25 diameters decays the trail to 5% over roughly 50 frames.

func withTrails*(state: RenderState, enabled: bool): RenderState =
  ## Enabling lifts a zero length but never overwrites a length the user chose;
  ## disabling leaves the length alone.
  result = state
  result.trails = enabled
  if enabled and state.trailLength <= 0.0:
    result.trailLength = TRAIL_LENGTH_WHEN_ENABLED

type BloomSwitch* = object
  ## What toggleBloom switches back to. Kept outside RenderState, whose every field reaches the frame.
  lit*: float  ## The last bloom strength above 0.

func initBloomSwitch*(): BloomSwitch =
  BloomSwitch(lit: BLOOM_SWITCH_ON_INTENSITY)

func remembering*(bloomSwitch: BloomSwitch; strength: float): BloomSwitch =
  result = bloomSwitch
  if strength > 0.0:
    result.lit = strength

func toggled*(bloomSwitch: BloomSwitch; strength: float): float =
  if strength > 0.0: 0.0 else: bloomSwitch.lit

func initRenderState*(): RenderState =
  ## (particleSize + 1) * glowRadiusScale must stay 12.0 to reproduce the radius
  ## glow.wgsl hard-coded before the knobs existed (pinned by tests/test_sim_config.nim).
  RenderState(
    particleSize: 3,
    trails: false,
    trailLength: 0.0,
    glowIntensity: 0.8,
    velocityGlowScale: 1.0,
    glowRadiusScale: 3.0,
    glowFalloff: 6.0,
    glowWarmth: 0.4,
    bloomIntensity: BLOOM_DEFAULT_INTENSITY,
    exposure: BLOOM_DEFAULT_EXPOSURE,
    saturation: BLOOM_DEFAULT_SATURATION,
    contrast: BLOOM_DEFAULT_CONTRAST,
    temperature: BLOOM_DEFAULT_TEMPERATURE,
    cameraDrift: false,
    cameraDriftSpeed: CAMERA_DRIFT_DEFAULT_SPEED
  )
