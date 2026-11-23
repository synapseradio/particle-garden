# The analytic mirror forces-sph.wgsl is written against (physics_core.nim plays
# the same role for the species force). Every function takes the smoothing
# radius h as a parameter: h is the runtime interactionRadius, so the kernel
# normalization is recomputed per call.

import std/math
import physics_core

const
  SPH_DENSITY_HEADROOM* = 2.0
    ## How much of the accumulator's span stays free above the largest density
    ## the world can produce. The accumulation is atomic across threads, so no
    ## contribution sees the running total; headroom is what covers that.
  SPH_DEFAULT_GAMMA* = 7.0
    ## Tait exponent: 7 is the classic water value (Monaghan), stiff enough that
    ## density stays near rest without a vanishingly small timestep.
  SPH_XSPH_EPSILON* = 0.5
    ## XSPH blend fraction in [0, 1]; the correction never moves a velocity by
    ## more than this fraction of the neighbor velocity gap.
  SPH_FORCE_SCALE* = 3.0
    ## Picked by ear. Pressure acceleration gain, in px per frame squared; the
    ## primary knob on how hard the fluid pushes back. It lives here because the
    ## stability ceiling scales with the product of this gain and the stiffness;
    ## shader_config feeds it to forces-sph.wgsl as a placeholder, the way it
    ## feeds SPH_XSPH_EPSILON.
  SPH_MAX_PRESSURE_ACCEL* = 5000.0
    ## Per-pair clamp on the pressure acceleration, guarding the fixed-point i32
    ## velocity delta from overflow. Reached only far above the stiffness
    ## envelope: at the shipped pressure-density ceiling one pair produces about
    ## 21 times the stiffness, so a stiffness near 236 is where this first binds.

func poly6Weight2d*(distance, smoothingRadius: float): float =
  ## The 2D-normalized poly6 kernel W(r, h) = C * (h^2 - r^2)^3, 0 for r >= h,
  ## with C = 4 / (π h⁸) from requiring ∫₀ʰ C (h² - r²)³ · 2πr dr = 1.
  if distance >= smoothingRadius:
    return 0.0
  let normalization = 4.0 / (PI * pow(smoothingRadius, 8.0))
  let radiusSq = smoothingRadius * smoothingRadius
  let diff = radiusSq - distance * distance
  normalization * diff * diff * diff

func spikyGradientMagnitude2d*(distance, smoothingRadius: float): float =
  ## Magnitude of the 2D spiky kernel's radial gradient, 0 for r >= h; the caller
  ## applies the (repulsive) direction. W = D (h - r)³ with D = 10 / (π h⁵) from
  ## ∫₀ʰ D (h - r)³ · 2πr dr = 1, so |dW/dr| = 30 / (π h⁵) · (h - r)².
  if distance >= smoothingRadius:
    return 0.0
  let normalization = 30.0 / (PI * pow(smoothingRadius, 5.0))
  let diff = smoothingRadius - distance
  normalization * diff * diff

func taitPressure*(density, restDensity, stiffness, gamma: float): float =
  ## P = stiffness * ((density/restDensity)^gamma - 1): zero at restDensity,
  ## rising with compression and negative (cohesive) below it. Pressure scales
  ## linearly with stiffness at a fixed ratio, which makes stiffness the pressure gain.
  stiffness * (pow(density / restDensity, gamma) - 1.0)

func flooredTaitPressure*(density, restDensity, stiffness, gamma: float):
    float =
  ## The purely-repulsive Tait EOS the shader evaluates: density is floored at
  ## restDensity, so pressure is 0 at and below rest. forces-sph.wgsl also clamps
  ## density at restDensity * SPH_MAX_DENSITY_RATIO, which this omits.
  ## restDensity must sit above the isolated particle's self-density (the
  ## accumulator starts at the normalized self-weight 1.0): if rest equals
  ## isolation, every contact reads as compression and the fluid disperses as a gas.
  taitPressure(max(density, restDensity), restDensity, stiffness, gamma)

func xsphVelocityCorrection*(velocitySelf, velocityNeighbor, neighborWeight,
    epsilon: float): float =
  ## One neighbor's summand of the XSPH correction ε Σⱼ (mⱼ/ρⱼ) (vⱼ - vᵢ) Wᵢⱼ
  ## along one axis: ε · w · (vⱼ - vᵢ), with w the normalized neighbor weight
  ## (mⱼ/ρⱼ)·Wᵢⱼ. integrate.wgsl applies the frame factor to the summed delta. w
  ## is clamped to [0, 1] so a single pair never moves the velocity by more than
  ## ε times the velocity gap, the bound that keeps the smoothing from overshooting.
  let weight = max(0.0, min(1.0, neighborWeight))
  epsilon * weight * (velocityNeighbor - velocitySelf)

func sphPairVelocityDelta*(pressureThis, pressureDensityThis, pressureOther,
    pressureDensityOther, gradientWeight, densityWeight, laggedDensityThis,
    laggedDensityOther, viscosity, fluidStrength: float;
    direction, velocityDiff: tuple[x, y: float]): tuple[x, y: float] =
  ## forces-sph.wgsl's pair term in the same order: the symmetrized pressure,
  ## scaled by SPH_FORCE_SCALE and clamped to SPH_MAX_PRESSURE_ACCEL, pushes
  ## along -`direction` over FRAME_DT_REFERENCE; the velocity blend moves along
  ## `velocityDiff` (other minus this). The pressures and densities arrive
  ## clamped the way the shader clamps them.
  let pairPressure =
    pressureThis / (pressureDensityThis * pressureDensityThis) +
    pressureOther / (pressureDensityOther * pressureDensityOther)
  let pressureAccel = clamp(SPH_FORCE_SCALE * pairPressure * gradientWeight,
    -SPH_MAX_PRESSURE_ACCEL, SPH_MAX_PRESSURE_ACCEL)
  let smoothDenominator = max(max(laggedDensityThis, laggedDensityOther), 1.0)
  let smoothCoefficient =
    (viscosity + SPH_XSPH_EPSILON) * densityWeight / smoothDenominator
  (x: fluidStrength * ((-pressureAccel * direction.x) * FRAME_DT_REFERENCE +
     smoothCoefficient * velocityDiff.x),
   y: fluidStrength * ((-pressureAccel * direction.y) * FRAME_DT_REFERENCE +
     smoothCoefficient * velocityDiff.y))

const
  SPH_STABILITY_COEFFICIENT* = 0.0025
    ## Picked by ear. The largest stiffness this integrator holds still at is
    ## `SPH_STABILITY_COEFFICIENT * h * substeps / dt`, h the smoothing radius in
    ## world pixels and dt the substepped frame's timestep in seconds. Linear in
    ## h rather than the Courant square: the integrator normalizes both kernels
    ## by their self-weight and advances position by the velocity itself, so one
    ## factor each of 1/h and dt survives.
  SPH_CEILING_REFERENCE_FRAME_SECONDS* = 1.0 / 60.0
    ## The frame the served ceiling reads its timestep against. app.nim's real
    ## timestep follows the browser's delivered frame, capped at 50 ms, so a
    ## ceiling built from it would move every frame and shrink threefold during a
    ## hitch; a slider whose dormant region breathes is not recoverable. The
    ## stability harness checks the coefficient against this frame.

func stableStiffnessCeiling*(smoothingRadius: float; substeps: int;
    dt: float; envelopeMax: float): float =
  ## The largest stiffness the fluid holds still at, never above `envelopeMax`,
  ## the absolute bound the range authority declares. The envelope is an
  ## argument because config_ranges imports this module. Takes the smoothing
  ## radius in pixels, not the fraction: the boundary follows the radius the
  ## kernel spans, so one fraction against a 10 px and a 150 px interaction
  ## radius describe fluids fifteen times apart in stability; the caller
  ## multiplies the two as forces-sph.wgsl does. The stored stiffness stays
  ## absolute pressure gain; the bound applies where the value takes effect.
  if dt <= 0.0 or substeps <= 0 or smoothingRadius <= 0.0:
    return 0.0
  min(envelopeMax,
    SPH_STABILITY_COEFFICIENT * smoothingRadius * substeps.float / dt)

func fixedPointCeiling*(fixedPointScale: float): float =
  ## Largest value an i32 atomic accumulator represents at this scale: the delta
  ## buffers encode `i32(value * scale)`.
  2147483647.0 / fixedPointScale

func sphDensityFixedPointScale*(maxParticles: int): float =
  ## Derived from the particle budget. forces-sph.wgsl divides each neighbour's
  ## poly6 weight by the self-weight, so a neighbour contributes at most 1.0 and
  ## density counts neighbours; with nothing bounding how many share a radius,
  ## the largest density is `maxParticles`. Not the shared velocity scale (65536)
  ## because density is a large positive count that wants range: that scale caps
  ## the count at 32768, the particle ceiling passes it 3.9x, and an i32 past its
  ## maximum wraps negative, which the equation of state reads as maximal
  ## expansion and answers with force in the wrong direction. Powers of two,
  ## because a float scaled by one is exact in binary: doubling the budget halves
  ## the scale and re-encodes every density identically.
  const i32Max = 2147483647.0
  let needed = float(maxParticles) * SPH_DENSITY_HEADROOM
  result = 1.0
  # Budgets past the whole signed range need a scale below 1; held apart from
  # the doubling below so both directions terminate.
  while result * needed > i32Max:
    result *= 0.5
  while result * 2.0 * needed <= i32Max:
    result *= 2.0
