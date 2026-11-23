# Pure schema for saving and loading presets, on std/json alone so it compiles
# on native and JS.
#
# Every entry point that accepts external JSON (`validate`, `parsePreset`)
# degrades hostile or stale input to clamped defaults instead of raising. The
# one rejection is a `schemaVersion` newer than this build understands.
#
# std/json's `[]` (https://nim-lang.org/docs/json.html#%5B%5D%2CJsonNode%2Cstring)
# and `hasKey` (https://nim-lang.org/docs/json.html#hasKey%2CJsonNode%2Cstring)
# guard their kind invariant with `assert`, which `-d:release` compiles out, so
# a node of the wrong kind would read a case-object field through the wrong
# variant arm (verified against the Nim 2.2.10 stdlib source). This module never
# calls them on untrusted nodes; `field`/`elemAt` use `getFields`
# (https://nim-lang.org/docs/json.html#getFields%2CJsonNode) and `getElems`
# (https://nim-lang.org/docs/json.html#getElems%2CJsonNode%2Cseq%5BJsonNode%5D),
# whose kind checks are a real `if`.
#
# Dependencies stay pure FFI-free leaves (config_ranges, palette), so no
# DOM/JsObject code comes in transitively.

import std/json
import config_ranges
import palette

# The clamp bounds are the live slider ranges: control/param_descriptor.nim reads
# the same constants, so schema and UI cannot disagree.
export config_ranges

const CURRENT_SCHEMA_VERSION* = 4
  ## The schema version this build writes and understands; `validate` rejects a
  ## higher one. A bump adds a `migrate` branch upgrading one version forward.

const MAX_SPECIES* = 12
  ## Mirrors memory_layout.MAX_SPECIES as a literal: memory_layout is a
  ## cross-language contract file, and this module stays a leaf with no
  ## dependency on other src/ modules.

const MATRIX_LEN* = MAX_SPECIES * MAX_SPECIES

const CHEMISTRY_STRIDE* = 2
  ## (secretion, tropism) per species slot. Mirrors config.nim's
  ## SPECIES_CHEMISTRY_STRIDE as a literal, for the same dependency reason.

const CHEMISTRY_LEN* = MAX_SPECIES * CHEMISTRY_STRIDE

type
  PaletteColor* = array[3, float] ## Interleaved RGB, each channel in [0, 1].
  Matrix* = array[MATRIX_LEN, float] ## Row-major attraction matrix, values in [-1, 1].
  Palette* = array[MAX_SPECIES, PaletteColor]
  Chemistry* = array[CHEMISTRY_LEN, float]
    ## Interleaved (secretion, tropism) per species slot. Beside `matrix`
    ## rather than in PresetSettings, which holds one number per name.

  PresetSettings* = object
    ## Every CONFIG scalar a preset can restore, mirroring ConfigObject field for
    ## field; config.nim is not imported because it pulls in FFI bindings.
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
    fluidStrength*: float
    sphRestDensity*: float
    sphStiffness*: float
    sphRadiusFraction*: float
    sphViscosity*: float
    longRangeStrength*: float
    longRangeReach*: float
    longRangeGridIndex*: int
      ## A position in config_ranges.LR_GRID_SIZES, so a preset cannot carry a
      ## mesh the transform cannot run on.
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
      ## What a body reads off the world when it ignites. Bodies alive at save
      ## time are not saved: a body is an event with a fixed life.
    climateDrift*: bool
    climateSpeed*: float
    forceWeather*: bool
    forceWeatherSpeed*: float
    cameraDrift*: bool
      ## A preset carries the motion, not the camera's position.
    cameraDriftSpeed*: float
    bloomIntensity*: float
    exposure*: float
    saturation*: float
    contrast*: float
    temperature*: float

  Preset* = object
    ## The persisted shape: `{schemaVersion, name, createdAt, settings, matrix,
    ## chemistry, palette}`. No mode field: there is one world, and a preset is a
    ## point in its parameter space. v1's `mode` survives only inside `migrate`.
    schemaVersion*: int
    name*: string
    createdAt*: string
      ## ISO-8601, or "" for unknown. This module has no clock; the storage
      ## layer stamps a real value on save.
    settings*: PresetSettings
    matrix*: Matrix
    chemistry*: Chemistry
    palette*: Palette

# The slider-backed bounds live in config_ranges (re-exported above); only
# bounds with no slider are defined here.

const
  FORCE_MODEL_MIN* = 0
  FORCE_MODEL_MAX* = 1              ## 0=polynomial, 1=exponential.
  PALETTE_CHANNEL_MIN* = 0.0
  PALETTE_CHANNEL_MAX* = 1.0

static:
  doAssert MAX_SPECIES == SPECIES_COUNT_MAX,
    "preset array sizing and the species slider ceiling must agree"

const DEFAULT_PRESET_NAME* = "Untitled Preset"

func openColorDefaultPalette(): Palette =
  for speciesIndex in 0 ..< MAX_SPECIES:
    # Mod-wrapped like generatePalette's psOpenColor branch, so a species
    # count past the swatch count reuses hues instead of indexing out.
    let swatch = OPEN_COLOR_SWATCHES[speciesIndex mod OPEN_COLOR_SWATCHES.len]
    result[speciesIndex] = [swatch.red, swatch.green, swatch.blue]

const DEFAULT_PALETTE*: Palette = openColorDefaultPalette()

func defaultSettings*(): PresetSettings =
  ## Mirrors config.nim's createConfig() defaults exactly.
  PresetSettings(
    particleCount: 32000,
    speciesCount: 4,
    interactionRadius: 50,
    forceStrength: 1.0,
    # The shipped world runs no crowding term, so a preset that never mentions one restores none.
    crowdingStrength: 0.0,
    friction: 0.12,
    ruleWildness: 0.3,
    timeScale: 0.5,
    particleSize: 3,
    trails: false,
    trailLength: 0.0,
    glowIntensity: 0.8,
    velocityGlowScale: 1.0,
    maxVelocity: 50.0,
    repulsionEnd: 0.5,
    attractionPeak: 0.75,
    forceModel: 0,
    expRepulsionAlpha: 6.0,
    expAttractionBeta: 3.0,
    glowRadiusScale: 3.0,
    glowFalloff: 6.0,
    glowWarmth: 0.4,
    # The shipped world runs no fluid, so a preset that never mentions one restores none.
    fluidStrength: 0.0,
    sphRestDensity: 3.0,
    sphStiffness: 8.0,
    # The whole interaction radius; the v1 branch below pins 1.0 itself, the kernel a v1 fluid ran.
    sphRadiusFraction: 1.0,
    sphViscosity: 0.1,
    # The shipped world runs no long-range coupling, so a preset that never
    # mentions one restores none and no version branch is needed. The grid index
    # reads config_ranges because it indexes a table this module already imports.
    longRangeStrength: 0.0,
    longRangeReach: 600.0,
    longRangeGridIndex: LONG_RANGE_GRID_INDEX_DEFAULT,
    # Literals mirroring field_core.RD_DEFAULT_*, since dependencies stay restricted to config_ranges and palette.
    rdFeed: 0.030,
    rdKill: 0.062,
    rdDeposit: 0.02,
    rdFieldForce: 7.5,
    # The band's floor. An absent scale (see validateSettings) decodes to 1
    # instead: a preset saved before the control existed ran at the base rates.
    rdPatternScale: RD_PATTERN_SCALE_DEFAULT,
    # Bodies ship acting and the world silent, so a preset that never mentions
    # bodies restores a world whose bodies are all the player's.
    bodiesStrength: 1.0,
    bodyRadius: 240.0,
    bodyBand: 120.0,
    bodyProximity: 6.0,
    bodyEnclosure: 0.0,
    bodyLifetime: 8.0,
    bodyIgnitionRate: 0.0,
    # Weather is opt-in, so a preset missing these restores a world that moves only when asked.
    climateDrift: false,
    climateSpeed: 0.25,
    forceWeather: false,
    forceWeatherSpeed: 0.5,
    cameraDrift: false,
    cameraDriftSpeed: 0.25,
    # Literals mirroring bloom_core.BLOOM_DEFAULT_*.
    bloomIntensity: 0.0,
    exposure: 1.0,
    saturation: 1.0,
    contrast: 1.0,
    temperature: 0.0
  )

func defaultMatrix*(): Matrix =
  ## All-neutral: no canonical default rule set exists, as matrices are randomized at startup.
  discard

func defaultChemistry*(): Chemistry =
  ## Mirrors field_core's RD_DEFAULT_SECRETION / RD_DEFAULT_TROPISM for every slot.
  for speciesIndex in 0 ..< MAX_SPECIES:
    let base = speciesIndex * CHEMISTRY_STRIDE
    result[base] = 1.0
    result[base + 1] = -1.0

func defaultPreset*(): Preset =
  Preset(
    schemaVersion: CURRENT_SCHEMA_VERSION,
    name: DEFAULT_PRESET_NAME,
    createdAt: "",
    settings: defaultSettings(),
    matrix: defaultMatrix(),
    chemistry: defaultChemistry(),
    palette: DEFAULT_PALETTE
  )

func builtinRegimePreset*(id, label: string; scale: float): Preset =
  ## regimeRow's row for `id` at `scale`, not the raw RD_REGIMES row: a regime
  ## whose scale-1 coordinates drift (Coral, Worms) opens at the wrong pattern
  ## otherwise.
  let row = regimeRow(id, scale)
  result = defaultPreset()
  result.name = label
  result.settings.rdFeed = row.feed
  result.settings.rdKill = row.kill
  result.settings.rdDeposit = max(result.settings.rdDeposit, row.minDeposit)
  result.settings.rdPatternScale = scale


type
  PresetErrorKind* = enum
    pekNone               ## Fields may still have been clamped or defaulted.
    pekInvalidJson
    pekNewerSchemaVersion

  PresetLoadResult* = object
    ## Always carries a safe `preset` (`defaultPreset()` on error), so a caller
    ## that ignores `errorKind` still gets a valid one.
    preset*: Preset
    errorKind*: PresetErrorKind
    errorMessage*: string

func isOk*(loadResult: PresetLoadResult): bool =
  loadResult.errorKind == pekNone

proc field(node: JsonNode; key: string): JsonNode =
  ## Nil-safe; see the file header for why not `node[key]` or `node.hasKey`.
  node.getOrDefault(key)

proc elemAt(node: JsonNode; index: int): JsonNode =
  ## Built on std/json's `{}` for the same reason as `field`; only called with `index >= 0`.
  node{index}

func clampInt(value, lowBound, highBound: int): int =
  max(lowBound, min(highBound, value))

func clampFloat(value, lowBound, highBound: float): float =
  max(lowBound, min(highBound, value))

proc validateSettings(node: JsonNode): PresetSettings =
  ## Each field independently defaults (missing or wrong type) or clamps (out of
  ## range); one bad field never invalidates the rest.
  let defaults = defaultSettings()
  result.particleCount = clampInt(
    field(node, "particleCount").getInt(defaults.particleCount), PARTICLE_COUNT_MIN, PARTICLE_COUNT_MAX)
  result.speciesCount = clampInt(
    field(node, "speciesCount").getInt(defaults.speciesCount), SPECIES_COUNT_MIN, SPECIES_COUNT_MAX)
  result.interactionRadius = clampInt(
    field(node, "interactionRadius").getInt(defaults.interactionRadius), INTERACTION_RADIUS_MIN, INTERACTION_RADIUS_MAX)
  result.forceStrength = clampFloat(
    field(node, "forceStrength").getFloat(defaults.forceStrength), FORCE_STRENGTH_MIN, FORCE_STRENGTH_MAX)
  result.crowdingStrength = clampFloat(
    field(node, "crowdingStrength").getFloat(defaults.crowdingStrength),
    CROWDING_STRENGTH_MIN, CROWDING_STRENGTH_MAX)
  result.friction = clampFloat(
    field(node, "friction").getFloat(defaults.friction), FRICTION_MIN, FRICTION_MAX)
  result.ruleWildness = clampFloat(
    field(node, "ruleWildness").getFloat(defaults.ruleWildness), RULE_WILDNESS_MIN, RULE_WILDNESS_MAX)
  result.timeScale = clampFloat(
    field(node, "timeScale").getFloat(defaults.timeScale), TIME_SCALE_MIN, TIME_SCALE_MAX)
  result.particleSize = clampInt(
    field(node, "particleSize").getInt(defaults.particleSize), PARTICLE_SIZE_MIN, PARTICLE_SIZE_MAX)
  result.trails = field(node, "trails").getBool(defaults.trails)
  result.trailLength = clampFloat(
    field(node, "trailLength").getFloat(defaults.trailLength), TRAIL_LENGTH_MIN, TRAIL_LENGTH_MAX)
  result.glowIntensity = clampFloat(
    field(node, "glowIntensity").getFloat(defaults.glowIntensity), GLOW_INTENSITY_MIN, GLOW_INTENSITY_MAX)
  result.velocityGlowScale = clampFloat(
    field(node, "velocityGlowScale").getFloat(defaults.velocityGlowScale), VELOCITY_GLOW_SCALE_MIN, VELOCITY_GLOW_SCALE_MAX)
  result.maxVelocity = clampFloat(
    field(node, "maxVelocity").getFloat(defaults.maxVelocity), MAX_VELOCITY_MIN, MAX_VELOCITY_MAX)
  result.repulsionEnd = clampFloat(
    field(node, "repulsionEnd").getFloat(defaults.repulsionEnd), REPULSION_END_MIN, REPULSION_END_MAX)
  result.attractionPeak = clampFloat(
    field(node, "attractionPeak").getFloat(defaults.attractionPeak), ATTRACTION_PEAK_MIN, ATTRACTION_PEAK_MAX)
  result.forceModel = clampInt(
    field(node, "forceModel").getInt(defaults.forceModel), FORCE_MODEL_MIN, FORCE_MODEL_MAX)
  result.expRepulsionAlpha = clampFloat(
    field(node, "expRepulsionAlpha").getFloat(defaults.expRepulsionAlpha), EXP_REPULSION_ALPHA_MIN, EXP_REPULSION_ALPHA_MAX)
  result.expAttractionBeta = clampFloat(
    field(node, "expAttractionBeta").getFloat(defaults.expAttractionBeta), EXP_ATTRACTION_BETA_MIN, EXP_ATTRACTION_BETA_MAX)
  result.glowRadiusScale = clampFloat(
    field(node, "glowRadiusScale").getFloat(defaults.glowRadiusScale), GLOW_RADIUS_SCALE_MIN, GLOW_RADIUS_SCALE_MAX)
  result.glowFalloff = clampFloat(
    field(node, "glowFalloff").getFloat(defaults.glowFalloff), GLOW_FALLOFF_MIN, GLOW_FALLOFF_MAX)
  result.glowWarmth = clampFloat(
    field(node, "glowWarmth").getFloat(defaults.glowWarmth), GLOW_WARMTH_MIN, GLOW_WARMTH_MAX)
  result.fluidStrength = clampFloat(
    field(node, "fluidStrength").getFloat(defaults.fluidStrength),
    FLUID_STRENGTH_MIN, FLUID_STRENGTH_MAX)
  result.sphRestDensity = clampFloat(
    field(node, "sphRestDensity").getFloat(defaults.sphRestDensity), SPH_REST_DENSITY_MIN, SPH_REST_DENSITY_MAX)
  result.sphStiffness = clampFloat(
    field(node, "sphStiffness").getFloat(defaults.sphStiffness), SPH_STIFFNESS_MIN, SPH_STIFFNESS_MAX)
  result.sphRadiusFraction = clampFloat(
    field(node, "sphRadiusFraction").getFloat(defaults.sphRadiusFraction),
    SPH_RADIUS_FRACTION_MIN, SPH_RADIUS_FRACTION_MAX)
  result.sphViscosity = clampFloat(
    field(node, "sphViscosity").getFloat(defaults.sphViscosity), SPH_VISCOSITY_MIN, SPH_VISCOSITY_MAX)
  result.longRangeStrength = clampFloat(
    field(node, "longRangeStrength").getFloat(defaults.longRangeStrength),
    LONG_RANGE_STRENGTH_MIN, LONG_RANGE_STRENGTH_MAX)
  result.longRangeReach = clampFloat(
    field(node, "longRangeReach").getFloat(defaults.longRangeReach),
    LONG_RANGE_REACH_MIN, LONG_RANGE_REACH_MAX)
  result.longRangeGridIndex = clampInt(
    field(node, "longRangeGridIndex").getInt(defaults.longRangeGridIndex),
    LONG_RANGE_GRID_INDEX_MIN, LONG_RANGE_GRID_INDEX_MAX)
  result.rdFeed = clampFloat(
    field(node, "rdFeed").getFloat(defaults.rdFeed), RD_FEED_MIN, RD_FEED_MAX)
  result.rdKill = clampFloat(
    field(node, "rdKill").getFloat(defaults.rdKill), RD_KILL_MIN, RD_KILL_MAX)
  result.rdDeposit = clampFloat(
    field(node, "rdDeposit").getFloat(defaults.rdDeposit),
    RD_DEPOSIT_MIN, RD_DEPOSIT_MAX)
  result.rdFieldForce = clampFloat(
    field(node, "rdFieldForce").getFloat(defaults.rdFieldForce),
    RD_FIELD_FORCE_MIN, RD_FIELD_FORCE_MAX)
  # RD_PATTERN_SCALE_MAX, not defaults.rdPatternScale: a file with no key
  # predates the control, so it decodes at the scale that world ran at (1).
  result.rdPatternScale = clampFloat(
    field(node, "rdPatternScale").getFloat(RD_PATTERN_SCALE_MAX),
    RD_PATTERN_SCALE_MIN, RD_PATTERN_SCALE_MAX)
  result.bodiesStrength = clampFloat(
    field(node, "bodiesStrength").getFloat(defaults.bodiesStrength),
    BODIES_STRENGTH_MIN, BODIES_STRENGTH_MAX)
  result.bodyRadius = clampFloat(
    field(node, "bodyRadius").getFloat(defaults.bodyRadius),
    BODY_RADIUS_MIN, BODY_RADIUS_MAX)
  result.bodyBand = clampFloat(
    field(node, "bodyBand").getFloat(defaults.bodyBand),
    BODY_BAND_MIN, BODY_BAND_MAX)
  result.bodyProximity = clampFloat(
    field(node, "bodyProximity").getFloat(defaults.bodyProximity),
    BODY_PROXIMITY_MIN, BODY_PROXIMITY_MAX)
  result.bodyEnclosure = clampFloat(
    field(node, "bodyEnclosure").getFloat(defaults.bodyEnclosure),
    BODY_ENCLOSURE_MIN, BODY_ENCLOSURE_MAX)
  result.bodyLifetime = clampFloat(
    field(node, "bodyLifetime").getFloat(defaults.bodyLifetime),
    BODY_LIFETIME_MIN, BODY_LIFETIME_MAX)
  result.bodyIgnitionRate = clampFloat(
    field(node, "bodyIgnitionRate").getFloat(defaults.bodyIgnitionRate),
    BODY_IGNITION_RATE_MIN, BODY_IGNITION_RATE_MAX)
  result.climateDrift = field(node, "climateDrift").getBool(defaults.climateDrift)
  result.climateSpeed = clampFloat(
    field(node, "climateSpeed").getFloat(defaults.climateSpeed),
    CLIMATE_SPEED_MIN, CLIMATE_SPEED_MAX)
  # No legacy pinning here: the versioned decode pins a field only where its
  # shipped default differs from the value that preserves a saved world
  # (crowdingStrength and the fluid fraction). Force weather ships off, as every
  # earlier world ran, so a v1 case would assert nothing.
  result.forceWeather =
    field(node, "forceWeather").getBool(defaults.forceWeather)
  result.forceWeatherSpeed = clampFloat(
    field(node, "forceWeatherSpeed").getFloat(defaults.forceWeatherSpeed),
    FORCE_WEATHER_SPEED_MIN, FORCE_WEATHER_SPEED_MAX)
  result.cameraDrift = field(node, "cameraDrift").getBool(defaults.cameraDrift)
  result.cameraDriftSpeed = clampFloat(
    field(node, "cameraDriftSpeed").getFloat(defaults.cameraDriftSpeed),
    CAMERA_DRIFT_SPEED_MIN, CAMERA_DRIFT_SPEED_MAX)
  # A preset saved while bloom was an on/off switch carries `bloomEnabled`: off
  # showed no bloom, and on with no intensity glowed at 1.0.
  let bloomSwitch = field(node, "bloomEnabled")
  let savedIntensity =
    if bloomSwitch.isNil:
      field(node, "bloomIntensity").getFloat(defaults.bloomIntensity)
    elif bloomSwitch.getBool(true): field(node, "bloomIntensity").getFloat(1.0)
    else: 0.0
  result.bloomIntensity =
    clampFloat(savedIntensity, BLOOM_INTENSITY_MIN, BLOOM_INTENSITY_MAX)
  result.exposure = clampFloat(
    field(node, "exposure").getFloat(defaults.exposure), EXPOSURE_MIN, EXPOSURE_MAX)
  result.saturation = clampFloat(
    field(node, "saturation").getFloat(defaults.saturation), SATURATION_MIN, SATURATION_MAX)
  result.contrast = clampFloat(
    field(node, "contrast").getFloat(defaults.contrast), CONTRAST_MIN, CONTRAST_MAX)
  result.temperature = clampFloat(
    field(node, "temperature").getFloat(defaults.temperature), TEMPERATURE_MIN, TEMPERATURE_MAX)

proc validateMatrix(node: JsonNode): Matrix =
  ## Missing or non-numeric entries default to 0.0; numeric ones clamp to
  ## [-1, 1]. Repaired per index.
  for matrixIndex in 0 ..< MATRIX_LEN:
    result[matrixIndex] = clampFloat(
      elemAt(node, matrixIndex).getFloat(0.0), MATRIX_MIN_VALUE, MATRIX_MAX_VALUE)

proc validateChemistry(node: JsonNode): Chemistry =
  ## Repaired per slot. The channels clamp against different ranges,
  ## asymmetrically: tropism's ceiling sits below its floor's magnitude, so a
  ## hand-edited preset asking for strong positive tropism is brought back to
  ## the bound.
  let defaults = defaultChemistry()
  for speciesIndex in 0 ..< MAX_SPECIES:
    let secretionAt = speciesIndex * CHEMISTRY_STRIDE
    let tropismAt = secretionAt + 1
    result[secretionAt] = clampFloat(
      elemAt(node, secretionAt).getFloat(defaults[secretionAt]),
      SECRETION_MIN, SECRETION_MAX)
    result[tropismAt] = clampFloat(
      elemAt(node, tropismAt).getFloat(defaults[tropismAt]),
      TROPISM_MIN, TROPISM_MAX)

proc validateColor(node: JsonNode; fallback: PaletteColor): PaletteColor =
  ## Valid only as a whole numeric triple; a partially decoded triple is no
  ## safer than the species' default.
  let elems = node.getElems()
  if elems.len == 3:
    [
      clampFloat(elems[0].getFloat(fallback[0]), PALETTE_CHANNEL_MIN, PALETTE_CHANNEL_MAX),
      clampFloat(elems[1].getFloat(fallback[1]), PALETTE_CHANNEL_MIN, PALETTE_CHANNEL_MAX),
      clampFloat(elems[2].getFloat(fallback[2]), PALETTE_CHANNEL_MIN, PALETTE_CHANNEL_MAX)
    ]
  else:
    fallback

proc validatePalette(node: JsonNode): Palette =
  ## Repaired per species slot.
  for speciesIndex in 0 ..< MAX_SPECIES:
    result[speciesIndex] = validateColor(
      elemAt(node, speciesIndex), DEFAULT_PALETTE[speciesIndex])

type
  LegacyCouplings = object
    ## What a v1 mode id meant, as strengths. `keep` names a strength the mode's
    ## world used; the rest zero.
    keepForces: bool
    keepFluid: bool
    keepChemistry: bool

const LEGACY_MODE_COUPLINGS: array[3, (string, LegacyCouplings)] = [
  ("particle-life", LegacyCouplings(
    keepForces: true, keepFluid: false, keepChemistry: false)),
  ("sph", LegacyCouplings(
    keepForces: false, keepFluid: true, keepChemistry: false)),
  ("reaction-diffusion", LegacyCouplings(
    keepForces: false, keepFluid: false, keepChemistry: true)),
]
  ## The only place that names a mode: a table about v1 files, reachable only
  ## from the v1 branch of `migrate`. Translation, not subtraction: v1
  ## serializes every scalar and parses each with a nonzero default, so a v1
  ## particle-life file carries a deposit and field force from sliders its mode
  ## hid, which would switch chemistry on in a world that has none.

const OLD_MAX_SPECIES* = 6
  ## The species ceiling of every schemaVersion <= 2 file, its matrix stride;
  ## the v3 branch of `migrate` remaps it onto V3_MAX_SPECIES.

const V3_MAX_SPECIES* = 8
  ## The ceiling of a schemaVersion 3 file. Each restride step names both its
  ## strides so the ladder composes: a v2 matrix goes 6 -> 8 -> MAX_SPECIES. A
  ## step straight to MAX_SPECIES would leave the next reading a wide array at
  ## the narrow stride.

const V1_FIELD_FORCE_SCALE* = 0.25
  ## What a v1 field force multiplies by. The v1 field grid was 512 cells
  ## across, this one four times finer, and field-force.wgsl turns a per-cell
  ## gradient into a world-unit impulse, so the same number would carry a
  ## particle four times further. Equals 1 / field_core.FIELD_PATTERN_SHRINK, a
  ## literal for the same dependency reason as MAX_SPECIES.

proc legacyCouplingsFor(modeName: string): LegacyCouplings =
  ## An unrecognised mode keeps everything it carries, minus the fluid it has no
  ## field for, so a preset from an unknown build loads as the world it describes
  ## rather than being emptied.
  for (modeId, couplings) in LEGACY_MODE_COUPLINGS:
    if modeId == modeName: return couplings
  LegacyCouplings(keepForces: true, keepFluid: false, keepChemistry: true)

proc restrideMatrix(node: JsonNode; oldStride, newStride: int) =
  ## Re-lays a flattened row-major matrix from `oldStride` onto `newStride` in
  ## place on `node["matrix"]`: old flat index i keeps its row and column, new
  ## slots stay 0. Without it elemAt's reads would scramble the matrix silently:
  ## at stride 6 read as 8, old index 6 (row 1, col 0) lands at row 0, col 6.
  ## No-ops on a node with no matrix array.
  let oldMatrix = field(node, "matrix")
  if oldMatrix == nil or oldMatrix.kind != JArray:
    return
  var restrided = newSeq[JsonNode](newStride * newStride)
  for slot in 0 ..< restrided.len:
    restrided[slot] = %0.0
  for oldIndex in 0 ..< min(oldMatrix.len, oldStride * oldStride):
    let newIndex = (oldIndex div oldStride) * newStride + (oldIndex mod oldStride)
    restrided[newIndex] = oldMatrix[oldIndex]
  node["matrix"] = %restrided

proc migrate*(node: JsonNode; fromVersion: int): JsonNode =
  ## Steps fall through, so a preset many versions old upgrades in one call.
  result = node
  if fromVersion < 2:
    # v1 -> v2: the mode says which carried values are live; every other
    # coupling strength zeroes. Written onto the settings node so validateSettings
    # clamps the result; a translation bypassing it is a second, unclamped way in.
    let settings = field(result, "settings")
    if settings != nil and settings.kind == JObject:
      let legacy = legacyCouplingsFor(field(result, "mode").getStr(""))
      if not legacy.keepForces:
        settings["forceStrength"] = %0.0
      if not legacy.keepChemistry:
        settings["rdDeposit"] = %0.0
        settings["rdFieldForce"] = %0.0
      elif settings.hasKey("rdFieldForce"):
        # Rescale rather than clamp: a v1 field force is world units per unit of
        # gradient per field cell, and the field grid is finer than the one v1
        # wrote against, so verbatim it would clamp to the new maximum and land
        # stronger than the world it was saved from.
        settings["rdFieldForce"] =
          %(field(settings, "rdFieldForce").getFloat(0.0) * V1_FIELD_FORCE_SCALE)
      # v1 has no fluidStrength: a v1 fluid world runs its fluid at full effect, every other none.
      settings["fluidStrength"] = %(if legacy.keepFluid: 1.0 else: 0.0)
      # Pinned, not defaulted: a v1 world runs the force law without crowding,
      # and a default that later moves off zero would change a value the file
      # never specified. Written unconditionally, so a stray key is overwritten.
      settings["crowdingStrength"] = %0.0
      # Pinned likewise: a v1 smoothing radius is always the whole interaction radius.
      settings["sphRadiusFraction"] = %1.0
  if fromVersion < 3:
    # v2 -> v3: the species ceiling grew, so the matrix restrides; chemistry and
    # palette repair their new slots through ordinary validation.
    restrideMatrix(result, OLD_MAX_SPECIES, V3_MAX_SPECIES)
  if fromVersion < 4:
    # v3 -> v4: the same, up to MAX_SPECIES.
    restrideMatrix(result, V3_MAX_SPECIES, MAX_SPECIES)

proc validate*(node: JsonNode): PresetLoadResult =
  ## Missing or malformed fields default or clamp; the one rejection is a
  ## `schemaVersion` newer than this build, whose fields cannot be interpreted safely.
  if node == nil or node.kind != JObject:
    return PresetLoadResult(
      preset: defaultPreset(),
      errorKind: pekInvalidJson,
      errorMessage: "preset root is not a JSON object")

  let versionNode = field(node, "schemaVersion")
  let version =
    if versionNode != nil and versionNode.kind == JInt: versionNode.getInt(CURRENT_SCHEMA_VERSION)
    else: CURRENT_SCHEMA_VERSION
      ## A missing or wrong-typed schemaVersion assumes current rather than rejecting.

  if version > CURRENT_SCHEMA_VERSION:
    return PresetLoadResult(
      preset: defaultPreset(),
      errorKind: pekNewerSchemaVersion,
      errorMessage: "preset schemaVersion " & $version &
        " is newer than the supported version " & $CURRENT_SCHEMA_VERSION)

  let working = if version < CURRENT_SCHEMA_VERSION: migrate(node, version) else: node

  result = PresetLoadResult(
    preset: Preset(
      schemaVersion: CURRENT_SCHEMA_VERSION,
      name: field(working, "name").getStr(DEFAULT_PRESET_NAME),
      createdAt: field(working, "createdAt").getStr(""),
      settings: validateSettings(field(working, "settings")),
      matrix: validateMatrix(field(working, "matrix")),
      chemistry: validateChemistry(field(working, "chemistry")),
      palette: validatePalette(field(working, "palette"))
    ),
    errorKind: pekNone,
    errorMessage: ""
  )

proc parsePreset*(jsonText: string): PresetLoadResult =
  ## Malformed JSON text is reported as `pekInvalidJson` rather than propagating a `JsonParsingError`.
  var node: JsonNode
  try:
    node = parseJson(jsonText)
  except ValueError as err:
    return PresetLoadResult(
      preset: defaultPreset(),
      errorKind: pekInvalidJson,
      errorMessage: "malformed JSON: " & err.msg)
  validate(node)

proc toJson*(settings: PresetSettings): JsonNode =
  result = newJObject()
  result["particleCount"] = %settings.particleCount
  result["speciesCount"] = %settings.speciesCount
  result["interactionRadius"] = %settings.interactionRadius
  result["forceStrength"] = %settings.forceStrength
  result["crowdingStrength"] = %settings.crowdingStrength
  result["friction"] = %settings.friction
  result["ruleWildness"] = %settings.ruleWildness
  result["timeScale"] = %settings.timeScale
  result["particleSize"] = %settings.particleSize
  result["trails"] = %settings.trails
  result["trailLength"] = %settings.trailLength
  result["glowIntensity"] = %settings.glowIntensity
  result["velocityGlowScale"] = %settings.velocityGlowScale
  result["maxVelocity"] = %settings.maxVelocity
  result["repulsionEnd"] = %settings.repulsionEnd
  result["attractionPeak"] = %settings.attractionPeak
  result["forceModel"] = %settings.forceModel
  result["expRepulsionAlpha"] = %settings.expRepulsionAlpha
  result["expAttractionBeta"] = %settings.expAttractionBeta
  result["glowRadiusScale"] = %settings.glowRadiusScale
  result["glowFalloff"] = %settings.glowFalloff
  result["glowWarmth"] = %settings.glowWarmth
  result["fluidStrength"] = %settings.fluidStrength
  result["sphRestDensity"] = %settings.sphRestDensity
  result["sphStiffness"] = %settings.sphStiffness
  result["sphRadiusFraction"] = %settings.sphRadiusFraction
  result["sphViscosity"] = %settings.sphViscosity
  result["longRangeStrength"] = %settings.longRangeStrength
  result["longRangeReach"] = %settings.longRangeReach
  result["longRangeGridIndex"] = %settings.longRangeGridIndex
  result["rdFeed"] = %settings.rdFeed
  result["rdKill"] = %settings.rdKill
  result["rdDeposit"] = %settings.rdDeposit
  result["rdFieldForce"] = %settings.rdFieldForce
  result["rdPatternScale"] = %settings.rdPatternScale
  result["bodiesStrength"] = %settings.bodiesStrength
  result["bodyRadius"] = %settings.bodyRadius
  result["bodyBand"] = %settings.bodyBand
  result["bodyProximity"] = %settings.bodyProximity
  result["bodyEnclosure"] = %settings.bodyEnclosure
  result["bodyLifetime"] = %settings.bodyLifetime
  result["bodyIgnitionRate"] = %settings.bodyIgnitionRate
  result["climateDrift"] = %settings.climateDrift
  result["climateSpeed"] = %settings.climateSpeed
  result["forceWeather"] = %settings.forceWeather
  result["forceWeatherSpeed"] = %settings.forceWeatherSpeed
  result["cameraDrift"] = %settings.cameraDrift
  result["cameraDriftSpeed"] = %settings.cameraDriftSpeed
  result["bloomIntensity"] = %settings.bloomIntensity
  result["exposure"] = %settings.exposure
  result["saturation"] = %settings.saturation
  result["contrast"] = %settings.contrast
  result["temperature"] = %settings.temperature

proc toJson*(preset: Preset): JsonNode =
  result = newJObject()
  result["schemaVersion"] = %preset.schemaVersion
  result["name"] = %preset.name
  result["createdAt"] = %preset.createdAt
  result["settings"] = toJson(preset.settings)

  var matrixArr = newJArray()
  for matrixValue in preset.matrix:
    matrixArr.add(%matrixValue)
  result["matrix"] = matrixArr

  var chemistryArr = newJArray()
  for chemistryValue in preset.chemistry:
    chemistryArr.add(%chemistryValue)
  result["chemistry"] = chemistryArr

  var paletteArr = newJArray()
  for color in preset.palette:
    var colorArr = newJArray()
    for channel in color:
      colorArr.add(%channel)
    paletteArr.add(colorArr)
  result["palette"] = paletteArr

proc toJsonString*(preset: Preset): string =
  $toJson(preset)
