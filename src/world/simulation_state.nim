# The defaults here are the single authoritative ones; createConfig copies them into CONFIG.

import ../core/field_core
import climate_core
import config_ranges

type
  SimulationState* = object
    particleCount*: int
    speciesCount*: int
    interactionRadius*: int
    forceStrength*: float
    crowdingStrength*: float  ## Attenuates every attractive contribution by
                              ## `1 / (1 + crowdingStrength * ln(1 + density))`;
                              ## repulsion is untouched. Zero is crowding absent.
    friction*: float
    ruleWildness*: float   ## Std dev sigma for the bell-curve rule randomizer
    timeScale*: float
    maxVelocity*: float
    repulsionEnd*: float      ## Where the repulsion zone ends (0-1)
    attractionPeak*: float    ## Where attraction peaks (0-1)
    forceModel*: int          ## 0=polynomial, 1=exponential
    expRepulsionAlpha*: float ## Exponential repulsion steepness
    expAttractionBeta*: float ## Exponential attraction range
    fluidStrength*: float     ## Multiplies the SPH pass's whole per-pair
                              ## contribution; zero skips the pass exactly.
    sphRestDensity*: float    ## SPH target density the Tait EOS drives toward
                              ## (the floor on it is in sph_core.flooredTaitPressure).
    sphStiffness*: float      ## SPH pressure gain (Tait stiffness)
    sphRadiusFraction*: float ## A fraction of interactionRadius rather than a
                              ## length, so the fluid keeps its relative scale
                              ## and a radius past the neighbour sweep's reach
                              ## cannot be expressed.
    sphViscosity*: float      ## SPH XSPH viscosity strength
    longRangeStrength*: float ## Multiplies the force pass alone, which keeps the
                              ## density accumulator's overflow bound a function
                              ## of the particle ceiling rather than of this
                              ## slider. Zero skips all five passes exactly.
    longRangeReach*: float    ## The screening length lambda, in world units:
                              ## small confines the force to a neighbourhood,
                              ## large approaches the unscreened 2D limit. The
                              ## k-space multiply makes the kernel a formula, so
                              ## there is no mode or kernel selector.
    longRangeGridIndex*: int  ## Index into config_ranges.LR_GRID_SIZES, so a
                              ## size the transform cannot run on is
                              ## unrepresentable.
    rdFeed*: float            ## Gray-Scott feed rate F
    rdKill*: float            ## Gray-Scott kill rate k
    rdDeposit*: float         ## Inhibitor each particle folds into its field
                              ## cell per frame: a perturbation on an already
                              ## ignited field, not what ignites it.
    rdFieldForce*: float      ## Gain from the sampled field gradient to a
                              ## per-frame velocity impulse.
    rdPatternScale*: float    ## Both diffusion rates' common factor: 1 is the
                              ## base rates.
    bodiesStrength*: float    ## Multiplies the whole output of both bodies
                              ## passes; zero skips both exactly.
    bodyRadius*: float        ## The semi-axis a newly ignited body carries along
                              ## its own x; a body keeps what it was ignited with.
    bodyBand*: float          ## Proximity's reach either side of the surface,
                              ## and enclosure's ramp.
    bodyProximity*: float     ## Signed pull toward the surface; negative pushes off.
    bodyEnclosure*: float     ## Signed hold across the surface: positive keeps
                              ## particles in, negative out.
    bodyLifetime*: float      ## Seconds a body lives, attack through release;
                              ## fixed at ignition, so Nim knows when a slot
                              ## frees without reading the GPU.
    bodyIgnitionRate*: float  ## Bodies a second the world ignites on its own;
                              ## zero leaves every body to the player.
    climateDrift*: bool       ## Off by default: weather is something a user
                              ## turns on, never something that moves their
                              ## sliders unasked.
    climateSpeed*: float      ## Tours of the named regimes per minute.
    forceWeather*: bool       ## Whether the force parameters wander on their
                              ## own; off by default on the same terms.
    forceWeatherSpeed*: float ## Tours of the force waypoints per minute,
                              ## independent of climateSpeed.

func initSimulationState*(): SimulationState =
  SimulationState(
    particleCount: 32000,
    speciesCount: 4,
    interactionRadius: 50,
    forceStrength: 1.0,
    # Crowding starts off, so the shipped world is the force law every other default was chosen against.
    crowdingStrength: 0.0,
    friction: 0.12,
    ruleWildness: 0.3,  # Tight bell curve: +/-0.99 is ~3.3 sigma out
    timeScale: 0.5,
    maxVelocity: 50.0,
    repulsionEnd: 0.5,     # Inner 50% is repulsion zone
    attractionPeak: 0.75,
    forceModel: 0,         # Polynomial (smooth curves)
    expRepulsionAlpha: 6.0,
    expAttractionBeta: 3.0,
    # The fluid starts silent: its stiffness ceiling is an unverified
    # hypothesis at full strength on top of the other couplings' defaults, so it
    # waits behind a slider the panel always shows.
    fluidStrength: 0.0,
    sphRestDensity: 3.0,  # ~6 neighbors at r=0.5-0.6h settle at density 2.6-3.5
    sphStiffness: 8.0,
    # The whole interaction radius, as every shipped fluid world runs it.
    sphRadiusFraction: 1.0,
    sphViscosity: 0.1,
    # The long-range mesh starts silent, like the fluid.
    longRangeStrength: 0.0,
    # Four times the neighbour sweep's maximum reach of 150, so it couples
    # across distances the sweep cannot, and a sixth of the world's width of
    # 3840, so it is a reach rather than the unscreened limit.
    longRangeReach: 600.0,
    longRangeGridIndex: LONG_RANGE_GRID_INDEX_DEFAULT,
    rdFeed: RD_DEFAULT_FEED,
    rdKill: RD_DEFAULT_KILL,
    rdDeposit: RD_DEFAULT_DEPOSIT,
    rdFieldForce: RD_DEFAULT_FIELD_FORCE,
    rdPatternScale: RD_PATTERN_SCALE_DEFAULT,
    # Bodies ship with the coupling acting and the world silent: the ignition
    # rate starts at its floor.
    bodiesStrength: BODIES_DEFAULT_STRENGTH,
    bodyRadius: BODY_DEFAULT_RADIUS,
    bodyBand: BODY_DEFAULT_BAND,
    bodyProximity: BODY_DEFAULT_PROXIMITY,
    bodyEnclosure: BODY_DEFAULT_ENCLOSURE,
    bodyLifetime: BODY_DEFAULT_LIFETIME,
    bodyIgnitionRate: BODY_DEFAULT_IGNITION_RATE,
    climateDrift: false,
    climateSpeed: CLIMATE_DEFAULT_SPEED,
    forceWeather: false,
    forceWeatherSpeed: FORCE_WEATHER_DEFAULT_SPEED
  )
