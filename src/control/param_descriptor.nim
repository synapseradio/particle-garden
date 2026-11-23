# One descriptor per user-facing tunable: id (the CONFIG field name), label,
# group, value kind, range, step, precision, default, and which mutation path a
# write routes through. The control panel reads this table via
# window.gardenAPI.descriptor() and web_api clamps every setParam against it:
# the one clamp authority. Arity (ParamArity) is a member of the descriptor, so
# the per-species chemistry columns obey the same range, default, step, clamp
# and notch rules the sliders do. Ranges come from config_ranges and defaults
# from the typed state records.

import std/math
import ../world/config_ranges
import ../core/camera_core
import ../core/field_core
import ../world/palette
import ../core/sph_core
import ../world/simulation_state
import ../world/render_state

type
  ParamKind* = enum
    pkInt
    pkFloat

  ParamStore* = enum
    ## Which mutation path a parameter write routes through.
    psSimulation  ## updateSimulation -> CONFIG (physics mirror)
    psRender      ## updateRender -> CONFIG (visual mirror)
    psPalette     ## palette editor state -> COLORS regeneration
    psSpeciesChemistry
      ## a cell of the live SPECIES_CHEMISTRY array -> the field passes
      ## Written by reference, as the attraction matrix is: the frame loop copies
      ## the array into its uniform every frame, so setParam does not route
      ## these; the panel writes the cell it edited and clamps it against this
      ## table first.
    psCamera      ## the live camera -> webgpu_render, NOT CONFIG
      ## VIEW state, deliberately absent from CONFIG and the preset schema: a
      ## preset restores a world and should not also move where the player is
      ## looking.

  ParamArity* = enum
    ## How many values one descriptor stands for. Everything else about a tunable
    ## is the same question whether the world holds one of it or each species
    ## holds its own.
    paScalar      ## One value for the world, reached by id through getParam.
    paPerSpecies  ## One value per species, interleaved in a live array; `slot`
                  ## says where inside a species' stride it sits.

  ParamCeilingId* = enum
    ## One member per registered ceiling function, so a descriptor cannot cite a
    ## ceiling that does not exist and `evaluateCeiling` cannot miss a case.
    pcStableStiffness  ## sph_core.stableStiffnessCeiling

  SliderCurve* = enum
    ## The travel curve. Position, in [0, 1], is what the user's hand moves; the
    ## curve decides what a distance of travel buys where.
    ##
    ## Every descriptor takes cLinear. Warping one means setting `curve` (and
    ## `curveExponent` for cPower), clearing the curve-floor gate at the bottom of
    ## this module, and, where the descriptor carries notches, confirming the
    ## magnet still measures in travel: notches.ts snaps through positionOf for
    ## that reason.
    cLinear
    cLog    ## equal travel multiplies the value equally; demands a floor
            ## above zero, and the static gate below holds the pair together
    cPower  ## equal travel buys more near the floor, by the exponent

  ResponseHorizon* = enum
    ## When the world answers a move of this control. Acknowledgement is the
    ## panel's own and always lands in the same tick; this declares the RESPONSE,
    ## which is the world changing.
    rhInstant     ## visible in the next frame; every render-store parameter
    rhSettling    ## visible over roughly a second as motion redistributes
    rhStructural  ## visible over many seconds, or on the next commit

  ParamBoundKind* = enum
    bConstant  ## the declared range is the whole bound
    bDerived   ## a registered ceiling bounds the value's EFFECT

  ParamBound* = object
    ## What bounds a parameter, beyond the envelope every parameter has.
    ##
    ## The ENVELOPE is the descriptor's own min and max: what can be stored, what
    ## a preset clamps against, and every build-time assertion. The CEILING is a
    ## pure function of other live parameters, registered under a ParamCeilingId.
    ## The EFFECT-TIME CLAMP applies that ceiling where the value takes effect and
    ## never at store time, so shrinking a ceiling input lowers what the
    ## simulation runs and restoring it brings the stored value back whole.
    ##
    ## A bound that is an exact structural fact folds into the parameterisation
    ## (the SPH radius fraction, capped at 1 by its own range). An empirical
    ## estimate stays a named clamp: re-parameterising stiffness as a fraction of
    ## an estimated ceiling would silently rescale every saved preset each time
    ## the estimate moved.
    case kind*: ParamBoundKind
    of bConstant: discard
    of bDerived:
      ceilingId*: ParamCeilingId

  CeilingInputs* = object
    ## The live values a registered ceiling may read, in one record for every
    ## ceiling, so the panel and the CONFIG mirror evaluate any of them from the
    ## same snapshot.
    interactionRadius*: int
    sphRadiusFraction*: float
    timeScale*: float

  ParamNotch* = object
    ## A value on a slider worth stopping at, and what to call it.
    ##
    ## A notch is a CLAIM that this position produces something worth seeing;
    ## the track stays continuous everywhere else. A published or measured value
    ## lives beside the range it must satisfy (in config_ranges or the core
    ## module that measured it), never as a literal in the panel.
    value*: float
    label*: string

  ParamDescriptor* = object
    id*: string           ## CONFIG field name (or palette state field)
    label*: string
    group*: string        ## Stable group id the panel's sections key on. It
                          ## decides where a control sits, never whether it
                          ## appears.
    kind*: ParamKind
    minValue*: float
    maxValue*: float
    step*: float          ## Slider step: 1 for ints, 10^-precision for floats
    precision*: int       ## Decimal places for display (0 for ints)
    defaultValue*: float
    store*: ParamStore
    reinitOnCommit*: bool
    hint*: string         ## Optional one-line guidance under the slider. Lives
                          ## here because any value a hint names has to be a
                          ## position the slider can reach, which only the range,
                          ## step and precision beside it can settle.
    notches*: seq[ParamNotch]
                          ## Labelled positions worth stopping at, warranted
                          ## only where a specific value is known to produce
                          ## something.
    curve*: SliderCurve   ## How handle travel maps to value; changes nothing but
                          ## the handle's position.
    curveExponent*: float ## The exponent cPower warps travel by; the gate below
                          ## rejects one that would invert or flatten the mapping.
    probe*: string        ## Id of this parameter's response probe in
                          ## response_probe.nim's registry; empty only where
                          ## `exemption` says why.
    exemption*: string    ## The written reason this parameter carries no
                          ## probe; empty wherever `probe` is set.
    horizon*: ResponseHorizon
                          ## When the world answers a move; the panel shows
                          ## settling until it elapses.
    horizonReview*: bool  ## True on a non-instant horizon no stepping mirror
                          ## executes: the claim is review-enforced.
    dormantWhen*: string  ## Dormancy-predicate id (dormancy.nim registry);
                          ## empty = never dormant. Never a predicate over
                          ## this control's own value alone.
    bound*: ParamBound    ## What bounds the value beyond its envelope;
                          ## bConstant is the zero value.
    case arity*: ParamArity
    of paScalar: discard
    of paPerSpecies:
      slot*: int          ## Offset inside one species' stride; the panel reads
                          ## a cell as species * stride + slot. Only on this
                          ## branch: slot 0 is a real slot, so a scalar's default
                          ## 0 would be indistinguishable from secretion's.

func notch(value: float; label: string): ParamNotch =
  ParamNotch(value: value, label: label)

func derivedBound(ceilingId: ParamCeilingId): ParamBound =
  ParamBound(kind: bDerived, ceilingId: ceilingId)

func ceilingInputs*(sim: SimulationState): CeilingInputs =
  ## Taken from the simulation state rather than CONFIG, so the value lands in
  ## the same tick as the write that moved it (the synchronous-mirror invariant
  ## web_api keeps).
  CeilingInputs(
    interactionRadius: sim.interactionRadius,
    sphRadiusFraction: sim.sphRadiusFraction,
    timeScale: sim.timeScale)

func evaluateCeiling*(id: ParamCeilingId; inputs: CeilingInputs): float =
  case id
  of pcStableStiffness:
    # The smoothing radius the shader forms (forces-sph.wgsl multiplies these
    # two), and the frame taken against sph_core's reference rather than the one
    # the browser delivered. SUBSTEPS_MAX is the count sim_registry.substepPlan
    # serves the fluid when this ceiling binds, so the panel offers exactly the
    # stiffness the integrator can then run.
    stableStiffnessCeiling(
      inputs.interactionRadius.float * inputs.sphRadiusFraction,
      SUBSTEPS_MAX,
      inputs.timeScale * SPH_CEILING_REFERENCE_FRAME_SECONDS,
      SPH_STIFFNESS_MAX)

func ceilingName*(id: ParamCeilingId): string =
  ## Written here rather than derived from the enum's spelling, so renaming the
  ## member cannot rename an interface string the panel reads.
  case id
  of pcStableStiffness: "stableStiffness"

func ceilingReason*(id: ParamCeilingId): string =
  ## Why the region above this ceiling is dormant, in the words the panel shows.
  ## A claim about the simulation, so the panel restates neither it nor the
  ## number behind it.
  case id
  of pcStableStiffness:
    "above the stable ceiling at the current interaction radius, fluid " &
      "radius and time scale"

func ceilingInputBox*(): seq[CeilingInputs] =
  ## Every corner of the box the ceiling inputs range over (each input at each
  ## end of its own range), plus the shipped default.
  for interactionRadius in [INTERACTION_RADIUS_MIN, INTERACTION_RADIUS_MAX]:
    for fraction in [SPH_RADIUS_FRACTION_MIN, SPH_RADIUS_FRACTION_MAX]:
      for timeScale in [TIME_SCALE_MIN, TIME_SCALE_MAX]:
        result.add CeilingInputs(
          interactionRadius: interactionRadius,
          sphRadiusFraction: fraction,
          timeScale: timeScale)
  result.add ceilingInputs(initSimulationState())

func minimumCeiling*(id: ParamCeilingId): float =
  ## The smallest value a ceiling takes anywhere its inputs can go: every
  ## labelled notch on the parameter it bounds must sit below it.
  ##
  ## Read off one corner rather than swept, because every registered ceiling
  ## rises with the interaction radius and the radius fraction and falls as the
  ## time scale lengthens the frame; tests/test_param_descriptor.nim sweeps the
  ## box to hold the corner to that.
  evaluateCeiling(id, CeilingInputs(
    interactionRadius: INTERACTION_RADIUS_MIN,
    sphRadiusFraction: SPH_RADIUS_FRACTION_MIN,
    timeScale: TIME_SCALE_MAX))

func effectiveSimulation*(sim: SimulationState): SimulationState =
  ## The state as the frame RUNS it: every stored value, with each derived
  ## parameter's effect bounded by its live ceiling.
  ##
  ## The returned record is a copy, so shrinking a ceiling input lowers what the
  ## fluid does and restoring it brings the stored value back whole. web_api
  ## mirrors THIS into CONFIG; getParam, the preset snapshot and the slider read
  ## the stored record, so the handle never moves on its own.
  ##
  ## One field per derived parameter, paired by hand with the descriptor citing
  ## the same ceiling, since Nim cannot reach a state field from a descriptor id;
  ## tests/test_param_descriptor.nim holds the two together.
  result = sim
  result.sphStiffness = min(sim.sphStiffness,
    evaluateCeiling(pcStableStiffness, ceilingInputs(sim)))

type RegimeAxis* = enum
  ## Which coordinate of a named regime a slider carries. A notch on one axis
  ## alone does not locate a regime; that is what the regime buttons are for.
  regimeFeed
  regimeKill

func regimeNotches*(axis: RegimeAxis): seq[ParamNotch] =
  for regime in RD_REGIMES:
    result.add notch(
      (case axis
       of regimeFeed: regime.feed
       of regimeKill: regime.kill),
      regime.label)

func paramStep(kind: ParamKind; precision: int): float =
  case kind
  of pkInt: 1.0
  of pkFloat:
    if precision <= 0: 1.0 else: pow(10.0, -float(precision))

func intParam(id, label, group: string; minValue, maxValue, defaultValue: int;
    store: ParamStore; reinitOnCommit = false;
    notches: seq[ParamNotch] = @[]; probe = "";
    exemption = ""; horizon = rhInstant; horizonReview = false;
    dormantWhen = ""): ParamDescriptor =
  ParamDescriptor(
    id: id, label: label, group: group, kind: pkInt,
    minValue: minValue.float, maxValue: maxValue.float,
    step: paramStep(pkInt, 0), precision: 0,
    defaultValue: defaultValue.float, store: store,
    reinitOnCommit: reinitOnCommit, notches: notches, arity: paScalar,
    probe: probe, exemption: exemption, horizon: horizon,
    horizonReview: horizonReview, dormantWhen: dormantWhen)

func floatParam(id, label, group: string;
    minValue, maxValue, defaultValue: float; precision: int;
    store: ParamStore; hint = "";
    notches: seq[ParamNotch] = @[];
    bound = ParamBound(kind: bConstant); probe = "";
    curve = cLinear; curveExponent = 0.0;
    horizon = rhInstant; horizonReview = false;
    dormantWhen = ""): ParamDescriptor =
  ParamDescriptor(
    id: id, label: label, group: group, kind: pkFloat,
    minValue: minValue, maxValue: maxValue,
    step: paramStep(pkFloat, precision), precision: precision,
    defaultValue: defaultValue, store: store,
    reinitOnCommit: false, hint: hint, notches: notches, bound: bound,
    arity: paScalar, probe: probe, curve: curve,
    curveExponent: curveExponent, horizon: horizon,
    horizonReview: horizonReview, dormantWhen: dormantWhen)

func perSpeciesParam(id, label, group: string; slot: int;
    minValue, maxValue, defaultValue: float; precision: int;
    hint = ""; probe = ""; horizon = rhInstant; horizonReview = false;
    dormantWhen = ""): ParamDescriptor =
  ## A column of the per-species grid, at `slot` inside the stride. No notches
  ## parameter: a column renders as a numeric cell with no track to mark.
  ParamDescriptor(
    id: id, label: label, group: group, kind: pkFloat,
    minValue: minValue, maxValue: maxValue,
    step: paramStep(pkFloat, precision), precision: precision,
    defaultValue: defaultValue, store: psSpeciesChemistry,
    reinitOnCommit: false, hint: hint,
    arity: paPerSpecies, slot: slot, probe: probe, horizon: horizon,
    horizonReview: horizonReview, dormantWhen: dormantWhen)

func withDefaultNotch(descriptor: ParamDescriptor;
    position: Natural): ParamDescriptor =
  ## The descriptor carrying a notch at its own defaultValue, spliced in at
  ## `position` so the notch list keeps the order the panel reads it in. The
  ## value is read off the built descriptor, so the marked position and the value
  ## a reset returns to are one number with one source.
  result = descriptor
  result.notches.insert(notch(descriptor.defaultValue, "default"), position)

func buildParamDescriptors*(): seq[ParamDescriptor] =
  ## The full tunable inventory, in the order the control panel presents it. The
  ## force-polynomial/force-exponential split mirrors the show/hide the
  ## force-model buttons perform.
  let sim = initSimulationState()
  let visual = initRenderState()
  @[
    intParam("particleCount", "Particles", "simulation",
      PARTICLE_COUNT_MIN, PARTICLE_COUNT_MAX, sim.particleCount,
      psSimulation, reinitOnCommit = true,
      exemption = "the observable is the count of things drawn — " &
        "structural and self-evident, and probing it would measure the " &
        "probe", horizon = rhStructural,
      horizonReview = true).withDefaultNotch(0),
    intParam("speciesCount", "Species", "simulation",
      SPECIES_COUNT_MIN, SPECIES_COUNT_MAX, sim.speciesCount,
      psSimulation, reinitOnCommit = true,
      exemption = "the observable is how many kinds are drawn — the same " &
        "structural count particleCount is exempt for",
      horizon = rhStructural, horizonReview = true),
    # "grid" rather than "simulation": interactionRadius is the neighbor search
    # radius forces.wgsl uses and the smoothing radius forces-sph.wgsl uses.
    # No coupling dormancy: it feeds the world-intrinsic density pass, which no
    # strength's zero switches off.
    intParam("interactionRadius", "Interaction Radius", "grid",
      INTERACTION_RADIUS_MIN, INTERACTION_RADIUS_MAX, sim.interactionRadius,
      psSimulation, probe = "force.reachAtFixedApproach",
      horizon = rhSettling, horizonReview = true),
    # A coupling strength, and its zero notch says so. Zero removes short-range
    # repulsion along with attraction (fMul scales both force zones), so particles
    # pass freely through each other: hence a notch label naming what happens
    # rather than "off".
    floatParam("forceStrength", "Force Strength", "species",
      FORCE_STRENGTH_MIN, FORCE_STRENGTH_MAX, sim.forceStrength, 1,
      psSimulation,
      notches = @[
        notch(FORCE_STRENGTH_MIN, "no forces"),
      ], probe = "force.multiplier",
      horizon = rhSettling, horizonReview = true).withDefaultNotch(1),
    # Beside forceStrength because it shapes that force: it scales the ATTRACTIVE
    # half alone, so a crowded colony pulls itself in less hard while the
    # short-range repulsion holding it apart is untouched.
    floatParam("crowdingStrength", "Crowding", "species",
      CROWDING_STRENGTH_MIN, CROWDING_STRENGTH_MAX, sim.crowdingStrength, 2,
      psSimulation,
      hint = "how much a crowd weakens its own attraction; repulsion is never weakened",
      notches = @[
        notch(CROWDING_STRENGTH_MIN, "off"),
      ], probe = "force.crowdingShare",
      horizon = rhSettling, horizonReview = true, dormantWhen = "forceOff"),
    floatParam("friction", "Friction", "simulation",
      FRICTION_MIN, FRICTION_MAX, sim.friction, 2, psSimulation,
      probe = "motion.frictionRetention",
      horizon = rhSettling, horizonReview = true),
    floatParam("timeScale", "Time Scale", "simulation",
      TIME_SCALE_MIN, TIME_SCALE_MAX, sim.timeScale, 1, psSimulation,
      probe = "motion.frameTravel",
      horizon = rhSettling, horizonReview = true),
    # Structural: the consumer is the randomize action, which answers at the
    # next commit and is always available — hence no dormancy either.
    floatParam("ruleWildness", "Wildness", "species",
      RULE_WILDNESS_MIN, RULE_WILDNESS_MAX, sim.ruleWildness, 2,
      psSimulation, probe = "matrix.sampleSpread",
      horizon = rhStructural, horizonReview = true),
    floatParam("maxVelocity", "Max Velocity", "simulation",
      MAX_VELOCITY_MIN, MAX_VELOCITY_MAX, sim.maxVelocity, 0, psSimulation,
      probe = "motion.softCap",
      horizon = rhSettling, horizonReview = true),

    intParam("particleSize", "Particle Size", "render",
      PARTICLE_SIZE_MIN, PARTICLE_SIZE_MAX, visual.particleSize, psRender,
      probe = "render.visibleRadius"),
    floatParam("trailLength", "Trail Length", "render",
      TRAIL_LENGTH_MIN, TRAIL_LENGTH_MAX, visual.trailLength, 0, psRender,
      probe = "render.trailPersistence"),

    floatParam("glowIntensity", "Intensity", "glow",
      GLOW_INTENSITY_MIN, GLOW_INTENSITY_MAX, visual.glowIntensity, 1,
      psRender, probe = "glow.clampedIntegral"),
    floatParam("velocityGlowScale", "Velocity Sweep", "glow",
      VELOCITY_GLOW_SCALE_MIN, VELOCITY_GLOW_SCALE_MAX,
      visual.velocityGlowScale, 1, psRender, probe = "glow.velocityIntegral"),
    floatParam("glowRadiusScale", "Halo Radius", "glow",
      GLOW_RADIUS_SCALE_MIN, GLOW_RADIUS_SCALE_MAX, visual.glowRadiusScale, 1,
      psRender, probe = "glow.radiusIntegral"),
    floatParam("glowFalloff", "Halo Falloff", "glow",
      GLOW_FALLOFF_MIN, GLOW_FALLOFF_MAX, visual.glowFalloff, 1, psRender,
      probe = "glow.falloffIntegral"),
    floatParam("glowWarmth", "Warmth", "glow",
      GLOW_WARMTH_MIN, GLOW_WARMTH_MAX, visual.glowWarmth, 2, psRender,
      probe = "glow.warmth"),

    # The four grade sliders sleep at bloom strength 0: the tonemap uniform is
    # written every frame but consumed only inside the bloom present path,
    # a branch no gate sees — the predicate and that branch agree by review.
    floatParam("bloomIntensity", "Bloom Intensity", "bloom",
      BLOOM_INTENSITY_MIN, BLOOM_INTENSITY_MAX, visual.bloomIntensity, 2,
      psRender, probe = "grade.bloomLuminance"),
    floatParam("exposure", "Exposure", "bloom",
      EXPOSURE_MIN, EXPOSURE_MAX, visual.exposure, 2, psRender,
      probe = "grade.exposureLuminance", dormantWhen = "bloomOff"),
    floatParam("saturation", "Saturation", "bloom",
      SATURATION_MIN, SATURATION_MAX, visual.saturation, 2, psRender,
      probe = "grade.chromaSpread", dormantWhen = "bloomOff"),
    floatParam("contrast", "Contrast", "bloom",
      CONTRAST_MIN, CONTRAST_MAX, visual.contrast, 2, psRender,
      probe = "grade.contrastSpread", dormantWhen = "bloomOff"),
    floatParam("temperature", "Temperature", "bloom",
      TEMPERATURE_MIN, TEMPERATURE_MAX, visual.temperature, 2, psRender,
      probe = "grade.temperatureSplit", dormantWhen = "bloomOff"),

    floatParam("repulsionEnd", "Repulsion End", "force-polynomial",
      REPULSION_END_MIN, REPULSION_END_MAX, sim.repulsionEnd, 2,
      psSimulation, probe = "force.polyAtMidzone",
      horizon = rhSettling, horizonReview = true, dormantWhen = "forceOff"),
    floatParam("attractionPeak", "Attraction Peak", "force-polynomial",
      ATTRACTION_PEAK_MIN, ATTRACTION_PEAK_MAX, sim.attractionPeak, 2,
      psSimulation, probe = "force.polyPeakLocation",
      horizon = rhSettling, horizonReview = true, dormantWhen = "forceOff"),
    floatParam("expRepulsionAlpha", "Repulsion α", "force-exponential",
      EXP_REPULSION_ALPHA_MIN, EXP_REPULSION_ALPHA_MAX,
      sim.expRepulsionAlpha, 2, psSimulation, probe = "force.expRepulsion",
      horizon = rhSettling, horizonReview = true, dormantWhen = "forceOff"),
    floatParam("expAttractionBeta", "Attraction β", "force-exponential",
      EXP_ATTRACTION_BETA_MIN, EXP_ATTRACTION_BETA_MAX,
      sim.expAttractionBeta, 2, psSimulation,
      probe = "force.expAttraction",
      horizon = rhSettling, horizonReview = true, dormantWhen = "forceOff"),

    floatParam("paletteSaturation", "Saturation", "palette",
      PALETTE_SATURATION_MIN, PALETTE_SATURATION_MAX, DEFAULT_SATURATION, 2,
      psPalette, probe = "palette.pairwiseDistance.saturation",
      dormantWhen = "paletteFixed"),
    floatParam("paletteLightness", "Lightness", "palette",
      PALETTE_LIGHTNESS_MIN, PALETTE_LIGHTNESS_MAX, DEFAULT_LIGHTNESS, 2,
      psPalette, probe = "palette.meanLuminance",
      dormantWhen = "paletteFixed"),

    # fluidStrength leads because it is the coupling strength; the four below say
    # what KIND of fluid this is (neighbourhood reach, resistance to compression,
    # relaxed spacing, shear rate), while this one says how much of that fluid's
    # verdict on a particle's velocity lands.
    floatParam("fluidStrength", "Fluid", "fluid",
      FLUID_STRENGTH_MIN, FLUID_STRENGTH_MAX, sim.fluidStrength, 2,
      psSimulation,
      hint = "how much of the fluid acts; the four below shape what kind of fluid it is",
      notches = @[
        notch(FLUID_STRENGTH_MIN, "no fluid"),
        notch(FLUID_STRENGTH_MAX, "full"),
      ], probe = "sph.pairShare",
      horizon = rhSettling, horizonReview = true),
    # Ahead of the other three because it sets the neighbourhood they are measured
    # in: a rest density counts neighbours inside this radius, and a stiffness is
    # stable only against it. A fraction rather than a length keeps the
    # interaction radius one control, and caps the kernel at the neighbour sweep's
    # reach.
    floatParam("sphRadiusFraction", "Fluid Scale", "fluid",
      SPH_RADIUS_FRACTION_MIN, SPH_RADIUS_FRACTION_MAX, sim.sphRadiusFraction,
      2, psSimulation,
      hint = "how far the fluid's kernel reaches, as a fraction of the interaction radius",
      notches = @[
        notch(SPH_RADIUS_FRACTION_MAX, "whole radius"),
      ], probe = "sph.fractionCeiling",
      horizon = rhSettling, horizonReview = true, dormantWhen = "fluidOff"),
    floatParam("sphRestDensity", "Rest Density", "fluid",
      SPH_REST_DENSITY_MIN, SPH_REST_DENSITY_MAX, sim.sphRestDensity, 2,
      psSimulation, probe = "sph.reachablePressureBand",
      horizon = rhSettling, horizonReview = true, dormantWhen = "fluidOff"),
    # The one derived bound this mechanism serves. The envelope is still the whole
    # of what can be STORED (a preset carrying 40 loads as 40), while how much of
    # it the fluid can honour depends on the interaction radius, the radius
    # fraction and the time scale, so the descriptor cites the ceiling.
    floatParam("sphStiffness", "Stiffness", "fluid",
      SPH_STIFFNESS_MIN, SPH_STIFFNESS_MAX, sim.sphStiffness, 1,
      psSimulation,
      hint = "how hard the fluid resists compression; a smaller interaction " &
        "radius, a narrower kernel or a faster world hold less of it",
      bound = derivedBound(pcStableStiffness), probe = "sph.pressureGain",
      horizon = rhSettling, horizonReview = true, dormantWhen = "fluidOff"),
    floatParam("sphViscosity", "Viscosity", "fluid",
      SPH_VISCOSITY_MIN, SPH_VISCOSITY_MAX, sim.sphViscosity, 2,
      psSimulation, probe = "sph.velocityBlend",
      horizon = rhSettling, horizonReview = true, dormantWhen = "fluidOff"),

    # Long-range mesh. The strength leads for the reason fluidStrength does; the
    # two below say what kind of reach it has, and dim while the strength is at
    # zero. The strength declares no dormancy, because moving it is the way back.
    floatParam("longRangeStrength", "Long Range", "long-range",
      LONG_RANGE_STRENGTH_MIN, LONG_RANGE_STRENGTH_MAX, sim.longRangeStrength,
      2, psSimulation,
      hint = "how much of the mesh's pull reaches the particles; the two " &
        "below say how far it carries",
      notches = @[
        notch(LONG_RANGE_STRENGTH_MIN, "no reach"),
        notch(LONG_RANGE_STRENGTH_MAX, "full"),
      ], probe = "longRange.impulseShare",
      horizon = rhSettling, horizonReview = true),
    # The one logarithmic control. Its range spans more than an order of
    # magnitude, so equal travel has to multiply rather than add, which the
    # curve-floor gate at the bottom of this module permits only against the
    # strictly positive floor config_ranges records the reason for.
    floatParam("longRangeReach", "Reach", "long-range",
      LONG_RANGE_REACH_MIN, LONG_RANGE_REACH_MAX, sim.longRangeReach, 0,
      psSimulation,
      hint = "the distance past which the pull is screened away; small is a " &
        "neighbourhood, large is the whole world",
      probe = "longRange.reachInCells", curve = cLog,
      horizon = rhSettling, horizonReview = true,
      dormantWhen = "longRangeOff"),
    # A position in config_ranges.LR_GRID_SIZES, not a size: a grid the
    # radix-2 transform cannot run on, or one past the allocation ceiling, has
    # no index and so cannot be written at all.
    intParam("longRangeGridIndex", "Mesh Size", "long-range",
      LONG_RANGE_GRID_INDEX_MIN, LONG_RANGE_GRID_INDEX_MAX,
      sim.longRangeGridIndex, psSimulation,
      exemption = "a two-position selector over the declared mesh sizes: " &
        "every step is a doubling of the grid on both axes, so the single " &
        "movement between the two positions is the whole response and the " &
        "cliff bar — written for divisible travel — cannot hold. What the " &
        "positions cost is measured instead, beside " &
        "LONG_RANGE_GRID_INDEX_DEFAULT in config_ranges, and what they mean " &
        "for the force is held by the long-range oracle's isotropy and " &
        "softening suites, which run at both aspect-equal sizes",
      horizon = rhStructural, horizonReview = true,
      dormantWhen = "longRangeOff"),

    # Feed and kill carry the six named regimes as notches, so the living parts of
    # the plane are positions the user can reach by name. The coordinates live in
    # config_ranges beside the ranges they must satisfy, and no hint restates
    # them: a hint naming values the notches already mark is a second copy free to
    # drift from the (0.082, 0.059) the regime table transcribes.
    floatParam("rdFeed", "Breath In", "rd",
      RD_FEED_MIN, RD_FEED_MAX, sim.rdFeed, 3, psSimulation,
      hint = "the feed rate F; a regime needs both axes, so the buttons set the pair",
      notches = regimeNotches(regimeFeed),
      probe = "field.aliveFraction.feed",
      horizon = rhStructural, dormantWhen = "fieldSubcritical"),
    floatParam("rdKill", "Breath Out", "rd",
      RD_KILL_MIN, RD_KILL_MAX, sim.rdKill, 3, psSimulation,
      hint = "the kill rate k; a regime needs both axes, so the buttons set the pair",
      notches = regimeNotches(regimeKill),
      probe = "field.aliveFraction.kill",
      horizon = rhStructural, dormantWhen = "fieldSubcritical"),
    # "Secretion Rate", not "Secretion": the per-species chemistry grid has a
    # Secretion column too, and the two are different KINDS of quantity (this is
    # the base amount every particle lays down; that is each species' signed share
    # of it). Each hint names the other.
    floatParam("rdDeposit", "Secretion Rate", "rd",
      RD_DEPOSIT_MIN, RD_DEPOSIT_MAX, sim.rdDeposit, 3, psSimulation,
      hint = "base amount every particle lays down; each species scales it " &
        "in Species Chemistry. 0 leaves the pattern undisturbed",
      notches = @[
        notch(RD_DEPOSIT_MIN, "inert"),
        # The floor for Worms and Coral to appear at all. Without it
        # those two regimes are dead buttons — see RD_REGIMES' minDeposit.
        notch(RD_REGIME_HIGH_FEED_DEPOSIT, "high-feed"),
      ], probe = "field.resolvedDeposit",
      horizon = rhStructural).withDefaultNotch(1),
    # One decimal, where the other strengths take none: the range divides by
    # FIELD_PATTERN_SHRINK (field_core.RD_DEFAULT_FIELD_FORCE says why), so the
    # default and the ceiling stop landing on whole numbers as the field grid gets
    # finer. A slider that cannot stop on its own default is a broken one.
    floatParam("rdFieldForce", "Scent-following", "rd",
      RD_FIELD_FORCE_MIN, RD_FIELD_FORCE_MAX, sim.rdFieldForce, 1,
      psSimulation,
      hint = "how hard the pattern pushes particles; 0 leaves them blind",
      notches = @[
        notch(RD_FIELD_FORCE_MIN, "blind"),
      ], probe = "field.tropism",
      horizon = rhSettling, horizonReview = true).withDefaultNotch(1),
    # No dormancy: the scale moves the chemistry, ignition included, while the
    # field is dark. rhStructural rather than rhSettling: the pattern redraws at a
    # new size over the following seconds, not instantly.
    floatParam("rdPatternScale", "Pattern Scale", "rd",
      RD_PATTERN_SCALE_MIN, RD_PATTERN_SCALE_MAX, sim.rdPatternScale, 2,
      psSimulation,
      hint = "how big the pattern draws; 1 is the base rates, the floor is " &
        "the smallest scale every named pattern still holds its shape at",
      probe = "field.patternDiameter",
      horizon = rhStructural, horizonReview = true),
    floatParam("climateSpeed", "Drift", "rd",
      CLIMATE_SPEED_MIN, CLIMATE_SPEED_MAX, sim.climateSpeed, 2, psSimulation,
      hint = "tours of the named regimes per minute, while Weather is on",
      probe = "climate.phaseStep",
      horizon = rhSettling, horizonReview = true),
    # "simulation", where friction and the other toured force parameters
    # document, rather than "rd" beside the climate speed it shares a tour
    # implementation with: someone asking what moved their force sliders looks
    # where those sliders are. It reads the same probe because the observable is
    # the same one: phase advanced per second.
    floatParam("forceWeatherSpeed", "Force Drift", "simulation",
      FORCE_WEATHER_SPEED_MIN, FORCE_WEATHER_SPEED_MAX, sim.forceWeatherSpeed,
      2, psSimulation,
      hint = "tours of the force waypoints per minute, while Force Weather is on",
      probe = "climate.phaseStep",
      horizon = rhSettling, horizonReview = true),

    # Bodies. bodiesStrength leads because it is the coupling strength; the six
    # below say what a body IS. A body is invisible, so every one of these is read
    # through the motion it causes. The three a body is also born with
    # (anisotropy, envelope skew and sustain) carry no descriptor: they travel on
    # the ignition gesture and are clamped there, so no slider can move them
    # mid-life.
    floatParam("bodiesStrength", "Bodies", "bodies",
      BODIES_STRENGTH_MIN, BODIES_STRENGTH_MAX, sim.bodiesStrength, 2,
      psSimulation,
      hint = "how much of what a body says lands; the six below say what a body is",
      notches = @[
        notch(BODIES_STRENGTH_MIN, "no bodies"),
        notch(BODIES_STRENGTH_MAX, "full"),
      ], probe = "bodies.impulseShare",
      horizon = rhSettling, horizonReview = true),
    # Ahead of the rest of the shape because it sets where the surface is, and the
    # band, proximity and enclosure below are measured from that surface.
    floatParam("bodyRadius", "Body Size", "bodies",
      BODY_RADIUS_MIN, BODY_RADIUS_MAX, sim.bodyRadius, 0, psSimulation,
      hint = "how big the next body is born; a living body keeps the size it was born with",
      probe = "bodies.surfaceOffset",
      horizon = rhStructural, horizonReview = true,
      dormantWhen = "bodiesOff"),
    floatParam("bodyBand", "Body Reach", "bodies",
      BODY_BAND_MIN, BODY_BAND_MAX, sim.bodyBand, 0, psSimulation,
      hint = "how far from its surface a body's forces reach",
      probe = "bodies.crossingImpulse",
      horizon = rhStructural, horizonReview = true,
      dormantWhen = "bodiesOff"),
    floatParam("bodyProximity", "Skin Pull", "bodies",
      BODY_PROXIMITY_MIN, BODY_PROXIMITY_MAX, sim.bodyProximity, 1,
      psSimulation,
      hint = "positive gathers particles onto the surface, negative clears them off it",
      notches = @[
        notch(0.0, "neither"),
      ], probe = "bodies.surfacePull",
      horizon = rhSettling, horizonReview = true,
      dormantWhen = "bodiesOff"),
    floatParam("bodyEnclosure", "Hold", "bodies",
      BODY_ENCLOSURE_MIN, BODY_ENCLOSURE_MAX, sim.bodyEnclosure, 1,
      psSimulation,
      hint = "positive keeps particles inside, negative keeps them out",
      notches = @[
        notch(0.0, "open"),
      ], probe = "bodies.netHold",
      horizon = rhSettling, horizonReview = true,
      dormantWhen = "bodiesOff"),
    floatParam("bodyLifetime", "Body Lifetime", "bodies",
      BODY_LIFETIME_MIN, BODY_LIFETIME_MAX, sim.bodyLifetime, 1, psSimulation,
      hint = "seconds the next body lives, fade in through fade out",
      probe = "bodies.presenceIntegral",
      horizon = rhStructural, horizonReview = true,
      dormantWhen = "bodiesOff"),
    floatParam("bodyIgnitionRate", "Wild Bodies", "bodies",
      BODY_IGNITION_RATE_MIN, BODY_IGNITION_RATE_MAX, sim.bodyIgnitionRate, 2,
      psSimulation,
      hint = "bodies a second the world makes on its own; 0 leaves them all to you",
      notches = @[
        notch(BODY_IGNITION_RATE_MIN, "yours alone"),
      ], probe = "bodies.standingCount",
      horizon = rhStructural, horizonReview = true),

    # Species chemistry: what each species does to the field, and what the field
    # does back. One value per species, so these carry paPerSpecies and a slot;
    # the panel renders the pair as grid columns beside the attraction matrix.
    # Both hints name the sign, because both values are signed.
    perSpeciesParam("secretion", "Secretion", "chemistry",
      SPECIES_SECRETION_SLOT, SECRETION_MIN, SECRETION_MAX,
      RD_DEFAULT_SECRETION, 2,
      hint = "this species' share of the Secretion Rate; negative erodes the " &
        "field instead of building it",
      probe = "field.speciesDeposit",
      horizon = rhStructural, horizonReview = true,
      dormantWhen = "depositOff"),
    perSpeciesParam("tropism", "Tropism", "chemistry",
      SPECIES_TROPISM_SLOT, TROPISM_MIN, TROPISM_MAX, RD_DEFAULT_TROPISM, 2,
      hint = "negative flees its own trail, positive chases it",
      probe = "field.tropismWeight",
      horizon = rhSettling, horizonReview = true,
      dormantWhen = "tropismOff"),

    # psCamera, not psRender: this writes the live view, never CONFIG, so it stays
    # out of the preset schema. Its notches name the two scales worth stopping at:
    # world is the whole world fitted to the window and the widest view the slider
    # offers, creature is close enough that the attraction matrix reads as
    # individual motion.
    floatParam("cameraZoom", "Zoom", "camera",
      CAMERA_ZOOM_MIN, CAMERA_ZOOM_MAX, CAMERA_DEFAULT_ZOOM.float, 2, psCamera,
      probe = "camera.apparentScale",
      # No numerals in this hint. The reachability test reads every number a
      # hint names as a slider position, and the zero key is a KEY — spelling it
      # as a digit makes the test report an unreachable value, correctly.
      hint = "the wheel zooms at the cursor; the zero key returns to the whole world",
      notches = @[
        notch(CAMERA_ZOOM_NOTCH_WORLD, "world"),
        notch(CAMERA_ZOOM_NOTCH_CREATURE, "creature"),
      ]),
    floatParam("cameraDriftSpeed", "Drift Speed", "camera",
      CAMERA_DRIFT_SPEED_MIN, CAMERA_DRIFT_SPEED_MAX, visual.cameraDriftSpeed,
      2, psRender,
      hint = "view widths the camera travels per minute, while Drift is on",
      notches = @[
        notch(CAMERA_DRIFT_SPEED_NOTCH_SCREEN, "a screen a minute"),
      ], probe = "camera.driftFrameTravel",
      dormantWhen = "cameraDriftOff").withDefaultNotch(0),
  ]

func clampParamValue*(descriptor: ParamDescriptor; value: float): float =
  let clamped = max(descriptor.minValue, min(descriptor.maxValue, value))
  case descriptor.kind
  of pkInt: float(int(clamped))
  of pkFloat: clamped

static:
  # THE CURVE-FLOOR GATE. A logarithm has no zero, so giving a parameter
  # logarithmic travel and giving it a positive floor are one decision, and a
  # flat or inverted power warp is no curve at all. Checked beside the
  # descriptors rather than in config_ranges because the pairing is
  # per-descriptor.
  for descriptor in buildParamDescriptors():
    if descriptor.curve == cLog:
      doAssert descriptor.minValue > 0.0,
        "descriptor " & descriptor.id & " pairs cLog with a range minimum " &
        "at or below zero; the curve and the floor are one decision"
    if descriptor.curve == cPower:
      doAssert descriptor.curveExponent > 0.0,
        "descriptor " & descriptor.id & " carries a cPower exponent that " &
        "would invert or flatten the mapping"
