# Memory layout constants live in memory_layout.nim; this module re-exports them.

from std/jsffi import JsObject
import ../bindings/typed_arrays
import ../core/memory_layout
import ../core/field_core
import palette
import simulation_state
import render_state

type
  ConfigObject* = ref object of JsObject
    ## Flat GPU-facing mirror of the typed records.
    particleCount*: int
    speciesCount*: int
    interactionRadius*: int
    forceStrength*: float
    crowdingStrength*: float
    friction*: float
    ruleWildness*: float
    timeScale*: float
    particleSize*: int
    trails*: bool
    trailLength*: float
    glowIntensity*: float
    velocityGlowScale*: float
    maxVelocity*: float
    repulsionEnd*: float
    attractionPeak*: float
    forceModel*: int
    expRepulsionAlpha*: float
    expAttractionBeta*: float
    glowRadiusScale*: float
    glowFalloff*: float
    glowWarmth*: float
    bloomIntensity*: float
    exposure*: float
    saturation*: float
    contrast*: float
    temperature*: float
    fluidStrength*: float
    sphRestDensity*: float
    sphStiffness*: float
    sphRadiusFraction*: float
    sphViscosity*: float
    longRangeStrength*: float
    longRangeReach*: float
    longRangeGridIndex*: int
    rdFeed*: float
    rdKill*: float
    rdDeposit*: float
    rdFieldForce*: float
    rdPatternScale*: float
    bodiesStrength*: float
    bodyRadius*: float
    bodyBand*: float
    bodyProximity*: float
    bodyEnclosure*: float
    bodyLifetime*: float
    bodyIgnitionRate*: float
    climateDrift*: bool
    climateSpeed*: float
    forceWeather*: bool
    forceWeatherSpeed*: float
    cameraDrift*: bool
    cameraDriftSpeed*: float

  MemoryLayoutObject* = ref object of JsObject
    particlesA*: int
    matrix*: int
    totalSize*: int

let MAX_PARTICLES*: int = memory_layout.MAX_PARTICLES
let MAX_SPECIES*: int = memory_layout.MAX_SPECIES
let MAX_GRID*: int = memory_layout.MAX_GRID

let PARTICLE_STRIDE*: int = memory_layout.PARTICLE_STRIDE
let PARTICLE_POS_X_OFFSET*: int = memory_layout.PARTICLE_POS_X_OFFSET
let PARTICLE_POS_Y_OFFSET*: int = memory_layout.PARTICLE_POS_Y_OFFSET
let PARTICLE_VEL_X_OFFSET*: int = memory_layout.PARTICLE_VEL_X_OFFSET
let PARTICLE_VEL_Y_OFFSET*: int = memory_layout.PARTICLE_VEL_Y_OFFSET
let PARTICLE_SPECIES_OFFSET*: int = memory_layout.PARTICLE_SPECIES_OFFSET
let PARTICLE_DENSITY_OFFSET*: int = memory_layout.PARTICLE_DENSITY_OFFSET

# Independent of canvas resolution: 4K as reference keeps particle density and
# physics the same across display sizes.
let WORLD_W*: float = 3840.0
let WORLD_H*: float = 2160.0

let WASM_MEMORY_PAGES*: int = memory_layout.WASM_MEMORY_PAGES
let WASM_MEMORY_PAGES_MAX*: int = memory_layout.WASM_MEMORY_PAGES_MAX
let WASM_DATA_OFFSET*: int = memory_layout.WASM_DATA_OFFSET

proc createMemoryLayout(): MemoryLayoutObject =
  result = MemoryLayoutObject()
  result.particlesA = memory_layout.OFFSETS.particlesA
  result.matrix = memory_layout.OFFSETS.matrix
  result.totalSize = memory_layout.OFFSETS.totalSize

var MEMORY_LAYOUT*: MemoryLayoutObject = createMemoryLayout()

proc createConfig(): ConfigObject =
  ## Copies the defaults from the typed records, so a literal here cannot drift from them.
  let sim = initSimulationState()
  let visual = initRenderState()
  result = ConfigObject()
  result.particleCount = sim.particleCount
  result.speciesCount = sim.speciesCount
  result.interactionRadius = sim.interactionRadius
  result.forceStrength = sim.forceStrength
  result.crowdingStrength = sim.crowdingStrength
  result.friction = sim.friction
  result.ruleWildness = sim.ruleWildness
  result.timeScale = sim.timeScale
  result.maxVelocity = sim.maxVelocity
  result.repulsionEnd = sim.repulsionEnd
  result.attractionPeak = sim.attractionPeak
  result.forceModel = sim.forceModel
  result.expRepulsionAlpha = sim.expRepulsionAlpha
  result.expAttractionBeta = sim.expAttractionBeta
  result.fluidStrength = sim.fluidStrength
  result.sphRestDensity = sim.sphRestDensity
  result.sphStiffness = sim.sphStiffness
  result.sphRadiusFraction = sim.sphRadiusFraction
  result.sphViscosity = sim.sphViscosity
  result.longRangeStrength = sim.longRangeStrength
  result.longRangeReach = sim.longRangeReach
  result.longRangeGridIndex = sim.longRangeGridIndex
  result.rdFeed = sim.rdFeed
  result.rdKill = sim.rdKill
  result.rdDeposit = sim.rdDeposit
  result.rdFieldForce = sim.rdFieldForce
  result.rdPatternScale = sim.rdPatternScale
  result.bodiesStrength = sim.bodiesStrength
  result.bodyRadius = sim.bodyRadius
  result.bodyBand = sim.bodyBand
  result.bodyProximity = sim.bodyProximity
  result.bodyEnclosure = sim.bodyEnclosure
  result.bodyLifetime = sim.bodyLifetime
  result.bodyIgnitionRate = sim.bodyIgnitionRate
  result.climateDrift = sim.climateDrift
  result.climateSpeed = sim.climateSpeed
  result.forceWeather = sim.forceWeather
  result.forceWeatherSpeed = sim.forceWeatherSpeed
  result.particleSize = visual.particleSize
  result.trails = visual.trails
  result.trailLength = visual.trailLength
  result.glowIntensity = visual.glowIntensity
  result.velocityGlowScale = visual.velocityGlowScale
  result.glowRadiusScale = visual.glowRadiusScale
  result.glowFalloff = visual.glowFalloff
  result.glowWarmth = visual.glowWarmth
  result.bloomIntensity = visual.bloomIntensity
  result.exposure = visual.exposure
  result.saturation = visual.saturation
  result.contrast = visual.contrast
  result.temperature = visual.temperature
  result.cameraDrift = visual.cameraDrift
  result.cameraDriftSpeed = visual.cameraDriftSpeed

var CONFIG*: ConfigObject = createConfig()

# COLORS holds one interleaved RGB triple per species, up to MAX_SPECIES.

var COLORS*: Float32Array =
  newFloat32Array(flattenPalette(generatePalette(MAX_SPECIES, psOpenColor)))

# SPECIES_CHEMISTRY holds one (secretion, tropism) pair per species slot,
# interleaved at SPECIES_CHEMISTRY_STRIDE. It sits beside COLORS rather than in
# the SharedArrayBuffer because no worker reads it. Every slot, including those
# above speciesCount, carries field_core's defaults, so growing the species
# count exposes a defaulted species.

var SPECIES_CHEMISTRY*: Float32Array = block:
  let values = newFloat32Array(MAX_SPECIES * SPECIES_CHEMISTRY_STRIDE)
  for speciesIndex in 0 ..< MAX_SPECIES:
    let base = speciesIndex * SPECIES_CHEMISTRY_STRIDE
    values[base + SPECIES_SECRETION_SLOT] = RD_DEFAULT_SECRETION
    values[base + SPECIES_TROPISM_SLOT] = RD_DEFAULT_TROPISM
  values
