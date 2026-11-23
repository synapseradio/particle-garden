# The parameter descriptor table, the boundary contract the TypeScript UI reads instead of duplicating any range, default or step: every descriptor must agree with config_ranges (the range authority) and the typed state defaults (the default authority).

import std/[unittest, sets, math, strutils, sequtils]
import ../src/control/param_descriptor
import ../src/control/slider_curve
import ../src/world/config_ranges
import ../src/core/field_core
import ../src/core/physics_core
import ../src/core/sph_core
import ../src/world/simulation_state
import ../src/world/render_state
import ../src/world/palette

const PARAM_DESCRIPTOR_TESTS_LOADED* = true

let descriptors = buildParamDescriptors()

proc byId(id: string): ParamDescriptor =
  for descriptor in descriptors:
    if descriptor.id == id:
      return descriptor
  raise newException(KeyError, "no descriptor with id: " & id)

type FieldKind = enum
  fkAbsent
  fkInt
  fkFloat

proc numericFieldKind[T](record: T; name: string): FieldKind =
  for fieldName, value in record.fieldPairs:
    if fieldName == name:
      when value is int: return fkInt
      elif value is float: return fkFloat
      else: return fkAbsent
  fkAbsent

proc numericFieldNames[T](record: T): HashSet[string] =
  for fieldName, value in record.fieldPairs:
    when value is int or value is float:
      result.incl fieldName

suite "Descriptor Table Covers The Full Tunable Inventory":
  test "every control the panel offers has exactly one descriptor":
    let expectedIds = toHashSet([
      "particleCount", "speciesCount", "interactionRadius", "forceStrength",
      "crowdingStrength",
      "friction", "timeScale", "ruleWildness", "maxVelocity",
      "particleSize", "trailLength",
      "glowIntensity", "velocityGlowScale", "glowRadiusScale", "glowFalloff",
      "glowWarmth",
      "bloomIntensity", "exposure", "saturation", "contrast", "temperature",
      "repulsionEnd", "attractionPeak", "expRepulsionAlpha",
      "expAttractionBeta",
      "paletteSaturation", "paletteLightness",
      "fluidStrength",
      "sphRadiusFraction",
      "sphRestDensity", "sphStiffness", "sphViscosity",
      "rdFeed", "rdKill", "rdDeposit", "rdFieldForce", "rdPatternScale",
      # bodiesStrength is the coupling strength; the six below it say what a
      # body is. The three a body is also born with (anisotropy, envelope skew,
      # sustain) are absent on purpose: they travel on the ignition gesture and
      # are clamped there, so no slider can move them mid-life.
      "bodiesStrength", "bodyRadius", "bodyBand", "bodyProximity",
      "bodyEnclosure", "bodyLifetime", "bodyIgnitionRate",
      "longRangeStrength", "longRangeReach", "longRangeGridIndex",
      "climateSpeed", "forceWeatherSpeed",
      "cameraZoom",
      "cameraDriftSpeed",
      "secretion", "tropism"])
    var seenIds = initHashSet[string]()
    for descriptor in descriptors:
      check descriptor.id notin seenIds
      seenIds.incl(descriptor.id)
    check seenIds == expectedIds

  test "every descriptor names a non-empty label and group":
    for descriptor in descriptors:
      check descriptor.label.len > 0
      check descriptor.group.len > 0


suite "Hints Name Only Reachable Slider Positions":
  # Hints live in Nim so the range, step and precision that decide reachability
  # sit beside the text: a kill-rate hint reading "movers ~.0609" against a
  # slider whose step is 0.001 sends the user hunting for a setting that does
  # not exist.

  proc numeralsIn(hint: string): seq[float] =
    var current = ""
    for character in hint & " ":
      if character in {'0' .. '9', '.'}:
        current.add character
      else:
        if current.len > 0 and current != ".":
          try:
            result.add parseFloat(current)
          except ValueError:
            discard
        current = ""

  test "every numeral a hint names is a value its slider can actually reach":
    var checkedNumerals = 0
    for descriptor in descriptors:
      if descriptor.hint.len == 0:
        continue
      for named in numeralsIn(descriptor.hint):
        inc checkedNumerals
        check named >= descriptor.minValue
        check named <= descriptor.maxValue
        let steps = (named - descriptor.minValue) / descriptor.step
        check abs(steps - round(steps)) < 1e-6
        check abs(named - parseFloat(formatFloat(
          named, ffDecimal, descriptor.precision))) < 1e-9
    check checkedNumerals > 0

  test "every hint numeral and notch coordinate stays reachable under its parameter's curve":
    # The curve warps the handle's travel, never the value set, so every
    # position a hint or notch names must survive the round trip through the
    # curve pair exactly.
    for descriptor in descriptors:
      if descriptor.arity == paPerSpecies:
        continue # a grid cell has no track to curve
      for entry in descriptor.notches:
        check abs(valueAt(descriptor, positionOf(descriptor, entry.value)) -
          entry.value) < 1e-9
      for named in numeralsIn(descriptor.hint):
        check abs(valueAt(descriptor, positionOf(descriptor, named)) -
          named) < 1e-9

  test "the regime coordinates are no longer carried as hint numerals":
    # The regime coordinates live in the notches; a hint restating them is a
    # second copy free to drift.
    check numeralsIn(byId("rdFeed").hint).len == 0
    check numeralsIn(byId("rdKill").hint).len == 0
    check byId("rdFeed").notches.len == RD_REGIMES.len
    check byId("rdKill").notches.len == RD_REGIMES.len

  test "hints that name no numeral are plain guidance":
    # The deposit and field-force hints describe direction, not coordinates, but
    # they mention 0, which must be a real slider position.
    for id in ["rdDeposit", "rdFieldForce"]:
      check byId(id).hint.len > 0
      check byId(id).minValue == 0.0

suite "Every Descriptor Is Internally Coherent":
  test "ranges are non-empty and defaults lie inside them":
    for descriptor in descriptors:
      check descriptor.minValue < descriptor.maxValue
      check descriptor.defaultValue >= descriptor.minValue
      check descriptor.defaultValue <= descriptor.maxValue

  test "step derives from kind and precision":
    for descriptor in descriptors:
      case descriptor.kind
      of pkInt:
        check descriptor.step == 1.0
      of pkFloat:
        if descriptor.precision <= 0:
          check descriptor.step == 1.0
        else:
          check abs(descriptor.step - pow(10.0, -float(descriptor.precision))) < 1e-12

  test "integer parameters are exactly the five integer CONFIG fields":
    for descriptor in descriptors:
      let expectInt = descriptor.id in [
        "particleCount", "speciesCount", "interactionRadius", "particleSize",
        "longRangeGridIndex"]
      check (descriptor.kind == pkInt) == expectInt

suite "Descriptors Agree With The Range Authority":
  let rangeExpectations: seq[(string, float, float)] = @[
    ("particleCount", PARTICLE_COUNT_MIN.float, PARTICLE_COUNT_MAX.float),
    ("speciesCount", SPECIES_COUNT_MIN.float, SPECIES_COUNT_MAX.float),
    ("interactionRadius", INTERACTION_RADIUS_MIN.float,
      INTERACTION_RADIUS_MAX.float),
    ("forceStrength", FORCE_STRENGTH_MIN, FORCE_STRENGTH_MAX),
    ("crowdingStrength", CROWDING_STRENGTH_MIN, CROWDING_STRENGTH_MAX),
    ("friction", FRICTION_MIN, FRICTION_MAX),
    ("timeScale", TIME_SCALE_MIN, TIME_SCALE_MAX),
    ("ruleWildness", RULE_WILDNESS_MIN, RULE_WILDNESS_MAX),
    ("maxVelocity", MAX_VELOCITY_MIN, MAX_VELOCITY_MAX),
    ("particleSize", PARTICLE_SIZE_MIN.float, PARTICLE_SIZE_MAX.float),
    ("trailLength", TRAIL_LENGTH_MIN, TRAIL_LENGTH_MAX),
    ("glowIntensity", GLOW_INTENSITY_MIN, GLOW_INTENSITY_MAX),
    ("velocityGlowScale", VELOCITY_GLOW_SCALE_MIN, VELOCITY_GLOW_SCALE_MAX),
    ("glowRadiusScale", GLOW_RADIUS_SCALE_MIN, GLOW_RADIUS_SCALE_MAX),
    ("glowFalloff", GLOW_FALLOFF_MIN, GLOW_FALLOFF_MAX),
    ("glowWarmth", GLOW_WARMTH_MIN, GLOW_WARMTH_MAX),
    ("bloomIntensity", BLOOM_INTENSITY_MIN, BLOOM_INTENSITY_MAX),
    ("exposure", EXPOSURE_MIN, EXPOSURE_MAX),
    ("saturation", SATURATION_MIN, SATURATION_MAX),
    ("contrast", CONTRAST_MIN, CONTRAST_MAX),
    ("temperature", TEMPERATURE_MIN, TEMPERATURE_MAX),
    ("repulsionEnd", REPULSION_END_MIN, REPULSION_END_MAX),
    ("attractionPeak", ATTRACTION_PEAK_MIN, ATTRACTION_PEAK_MAX),
    ("expRepulsionAlpha", EXP_REPULSION_ALPHA_MIN, EXP_REPULSION_ALPHA_MAX),
    ("expAttractionBeta", EXP_ATTRACTION_BETA_MIN, EXP_ATTRACTION_BETA_MAX),
    ("paletteSaturation", PALETTE_SATURATION_MIN, PALETTE_SATURATION_MAX),
    ("paletteLightness", PALETTE_LIGHTNESS_MIN, PALETTE_LIGHTNESS_MAX),
    ("sphRadiusFraction", SPH_RADIUS_FRACTION_MIN, SPH_RADIUS_FRACTION_MAX),
    ("sphRestDensity", SPH_REST_DENSITY_MIN, SPH_REST_DENSITY_MAX),
    ("sphStiffness", SPH_STIFFNESS_MIN, SPH_STIFFNESS_MAX),
    ("sphViscosity", SPH_VISCOSITY_MIN, SPH_VISCOSITY_MAX),
    ("rdFeed", RD_FEED_MIN, RD_FEED_MAX),
    ("rdKill", RD_KILL_MIN, RD_KILL_MAX),
    ("rdDeposit", RD_DEPOSIT_MIN, RD_DEPOSIT_MAX),
    ("rdFieldForce", RD_FIELD_FORCE_MIN, RD_FIELD_FORCE_MAX),
    # The grid index is a position in LR_GRID_SIZES, so its ceiling is the
    # table's own length.
    ("longRangeStrength", LONG_RANGE_STRENGTH_MIN, LONG_RANGE_STRENGTH_MAX),
    ("longRangeReach", LONG_RANGE_REACH_MIN, LONG_RANGE_REACH_MAX),
    ("longRangeGridIndex", LONG_RANGE_GRID_INDEX_MIN.float,
      LONG_RANGE_GRID_INDEX_MAX.float),
    ("bodiesStrength", BODIES_STRENGTH_MIN, BODIES_STRENGTH_MAX),
    ("bodyRadius", BODY_RADIUS_MIN, BODY_RADIUS_MAX),
    ("bodyBand", BODY_BAND_MIN, BODY_BAND_MAX),
    ("bodyProximity", BODY_PROXIMITY_MIN, BODY_PROXIMITY_MAX),
    ("bodyEnclosure", BODY_ENCLOSURE_MIN, BODY_ENCLOSURE_MAX),
    ("bodyLifetime", BODY_LIFETIME_MIN, BODY_LIFETIME_MAX),
    ("bodyIgnitionRate", BODY_IGNITION_RATE_MIN, BODY_IGNITION_RATE_MAX),
    # TROPISM_MAX is deliberately not -TROPISM_MIN (config_ranges records the
    # chemotaxis-stability asymmetry).
    ("secretion", SECRETION_MIN, SECRETION_MAX),
    ("tropism", TROPISM_MIN, TROPISM_MAX),
  ]

  test "every listed parameter's range is the one config_ranges holds":
    for (id, expectedMin, expectedMax) in rangeExpectations:
      let descriptor = byId(id)
      if descriptor.minValue != expectedMin or
          descriptor.maxValue != expectedMax:
        checkpoint("range drift for " & id)
      check descriptor.minValue == expectedMin
      check descriptor.maxValue == expectedMax

suite "Descriptors Agree With The Default Authority":
  let simDefaults = initSimulationState()
  let renderDefaults = initRenderState()

  let defaultExpectations: seq[(string, float)] = @[
    ("particleCount", simDefaults.particleCount.float),
    ("speciesCount", simDefaults.speciesCount.float),
    ("interactionRadius", simDefaults.interactionRadius.float),
    ("forceStrength", simDefaults.forceStrength),
    ("crowdingStrength", simDefaults.crowdingStrength),
    ("friction", simDefaults.friction),
    ("timeScale", simDefaults.timeScale),
    ("ruleWildness", simDefaults.ruleWildness),
    ("maxVelocity", simDefaults.maxVelocity),
    ("repulsionEnd", simDefaults.repulsionEnd),
    ("attractionPeak", simDefaults.attractionPeak),
    ("expRepulsionAlpha", simDefaults.expRepulsionAlpha),
    ("expAttractionBeta", simDefaults.expAttractionBeta),
    ("sphRadiusFraction", simDefaults.sphRadiusFraction),
    ("sphRestDensity", simDefaults.sphRestDensity),
    ("sphStiffness", simDefaults.sphStiffness),
    ("sphViscosity", simDefaults.sphViscosity),
    ("rdFeed", simDefaults.rdFeed),
    ("rdKill", simDefaults.rdKill),
    ("rdDeposit", simDefaults.rdDeposit),
    ("rdFieldForce", simDefaults.rdFieldForce),
    ("bodiesStrength", simDefaults.bodiesStrength),
    ("bodyRadius", simDefaults.bodyRadius),
    ("bodyBand", simDefaults.bodyBand),
    ("bodyProximity", simDefaults.bodyProximity),
    ("bodyEnclosure", simDefaults.bodyEnclosure),
    ("bodyLifetime", simDefaults.bodyLifetime),
    ("bodyIgnitionRate", simDefaults.bodyIgnitionRate),
    ("longRangeStrength", simDefaults.longRangeStrength),
    ("longRangeReach", simDefaults.longRangeReach),
    ("longRangeGridIndex", simDefaults.longRangeGridIndex.float),
    ("particleSize", renderDefaults.particleSize.float),
    ("trailLength", renderDefaults.trailLength),
    ("glowIntensity", renderDefaults.glowIntensity),
    ("velocityGlowScale", renderDefaults.velocityGlowScale),
    ("glowRadiusScale", renderDefaults.glowRadiusScale),
    ("glowFalloff", renderDefaults.glowFalloff),
    ("glowWarmth", renderDefaults.glowWarmth),
    ("bloomIntensity", renderDefaults.bloomIntensity),
    ("exposure", renderDefaults.exposure),
    ("saturation", renderDefaults.saturation),
    ("contrast", renderDefaults.contrast),
    ("temperature", renderDefaults.temperature),
    ("paletteSaturation", DEFAULT_SATURATION),
    ("paletteLightness", DEFAULT_LIGHTNESS),
    ("secretion", RD_DEFAULT_SECRETION),
    ("tropism", RD_DEFAULT_TROPISM),
  ]

  test "every listed parameter's default is the one its authority holds":
    for (id, expectedDefault) in defaultExpectations:
      let descriptor = byId(id)
      if descriptor.defaultValue != expectedDefault:
        checkpoint("default drift for " & id)
      check descriptor.defaultValue == expectedDefault

suite "Store Routing Sends Each Parameter To Its Mutation Path":
  test "palette knobs route to the palette store, everything else to CONFIG":
    # cameraZoom writes the live view, reaching neither CONFIG nor the palette;
    # it is named explicitly so a future descriptor cannot escape the routing
    # contract inside the CONFIG arm.
    for descriptor in descriptors:
      if descriptor.id in ["paletteSaturation", "paletteLightness"]:
        check descriptor.store == psPalette
      elif descriptor.id == "cameraZoom":
        check descriptor.store == psCamera
      elif descriptor.id in ["secretion", "tropism"]:
        # The per-species columns reach CONFIG by reference, not through
        # updateSimulation: the panel writes cells of the live SPECIES_CHEMISTRY
        # array and the frame loop uploads it.
        check descriptor.store == psSpeciesChemistry
      else:
        check descriptor.store in [psSimulation, psRender]

  test "the camera is the only parameter that never reaches CONFIG":
    # Anything routed through psCamera is absent from the preset schema by
    # construction; a second one appearing would widen that hole unnoticed.
    var cameraRouted: seq[string]
    for descriptor in descriptors:
      if descriptor.store == psCamera:
        cameraRouted.add descriptor.id
    check cameraRouted == @["cameraZoom"]

  test "render-pipeline parameters route to the render store":
    for id in ["particleSize", "trailLength", "glowIntensity",
        "velocityGlowScale", "glowRadiusScale", "glowFalloff", "glowWarmth",
        "bloomIntensity", "exposure", "saturation", "contrast", "temperature"]:
      check byId(id).store == psRender

  test "only the two count parameters re-initialize particles on commit":
    for descriptor in descriptors:
      let expectReinit = descriptor.id in ["particleCount", "speciesCount"]
      check descriptor.reinitOnCommit == expectReinit

suite "Every Routed Id Names A Field Of Its Store":
  # web_api.nim's generated dispatch walks the routed record's field names and
  # assigns the one the descriptor id spells, so an id naming no field would
  # write nowhere; its build gate makes that a compile error and this reports
  # the same break natively, without a JS compile.

  test "every simulation-store descriptor id names a field of SimulationState":
    let fields = numericFieldNames(initSimulationState())
    for descriptor in descriptors:
      if descriptor.store != psSimulation:
        continue
      if descriptor.id notin fields:
        checkpoint("SimulationState has no assignable field named " &
          descriptor.id)
      check descriptor.id in fields

  test "every render-store descriptor id names a field of RenderState":
    let fields = numericFieldNames(initRenderState())
    for descriptor in descriptors:
      if descriptor.store != psRender:
        continue
      if descriptor.id notin fields:
        checkpoint("RenderState has no assignable field named " & descriptor.id)
      check descriptor.id in fields

  test "each routed id names a field of the kind its descriptor declares":
    # A pkFloat descriptor over an int field truncates every value it carries
    # silently, because the dispatch coerces to whatever the field holds.
    for descriptor in descriptors:
      let found =
        case descriptor.store
        of psSimulation: numericFieldKind(initSimulationState(), descriptor.id)
        of psRender: numericFieldKind(initRenderState(), descriptor.id)
        else: fkAbsent
      if found == fkAbsent:
        continue
      let expected = (if descriptor.kind == pkInt: fkInt else: fkFloat)
      if found != expected:
        checkpoint("field kind " & $found & " under descriptor " &
          descriptor.id & ", which declares " & $descriptor.kind)
      check found == expected

  test "the two routes that are not field assignments carry exactly their ids":
    # web_api's explicit arms are written against these ids by name, so a third
    # palette knob or a second camera control would reach an arm that does not
    # know it exists.
    var palette: seq[string]
    var camera: seq[string]
    for descriptor in descriptors:
      case descriptor.store
      of psPalette: palette.add descriptor.id
      of psCamera: camera.add descriptor.id
      else: discard
    check palette == @["paletteSaturation", "paletteLightness"]
    check camera == @["cameraZoom"]

suite "Clamping Is The Descriptor's Job":
  test "values below the range clamp to the minimum":
    let descriptor = byId("forceStrength")
    check clampParamValue(descriptor, descriptor.minValue - 100.0) ==
      descriptor.minValue

  test "values above the range clamp to the maximum":
    let descriptor = byId("forceStrength")
    check clampParamValue(descriptor, descriptor.maxValue + 100.0) ==
      descriptor.maxValue

  test "in-range values pass through unchanged":
    check clampParamValue(byId("friction"), 0.25) == 0.25

  test "integer parameters truncate fractional values":
    # Integer parameters truncate through int() rather than rounding, so a drag
    # position lands on the value below it and never above.
    check clampParamValue(byId("speciesCount"), 4.9) == 4.0
    check clampParamValue(byId("particleSize"), 2.2) == 2.0


suite "The Long-Range Group Is Led By Its Strength":

  proc longRangeGroup(): seq[ParamDescriptor] =
    for descriptor in descriptors:
      if descriptor.group == "long-range":
        result.add descriptor

  test "the long-range group holds its three controls with the strength first":
    let ids = longRangeGroup().mapIt(it.id)
    if ids != @["longRangeStrength", "longRangeReach", "longRangeGridIndex"]:
      checkpoint("the long-range group reads " & $ids)
    check ids == @["longRangeStrength", "longRangeReach", "longRangeGridIndex"]

  test "each long-range control clamps a write outside its range onto the range":
    for descriptor in longRangeGroup():
      checkpoint("clamping " & descriptor.id)
      check clampParamValue(descriptor, descriptor.minValue - 1000.0) ==
        descriptor.minValue
      check clampParamValue(descriptor, descriptor.maxValue + 1000.0) ==
        descriptor.maxValue
      check clampParamValue(descriptor, descriptor.defaultValue) ==
        descriptor.defaultValue

  test "the grid selector admits no index outside the declared table":
    # A size that is not a power of two, or larger than the allocation ceiling,
    # is unrepresentable rather than clamped, because the only thing storable is
    # a position in LR_GRID_SIZES.
    let selector = byId("longRangeGridIndex")
    check selector.kind == pkInt
    check selector.minValue == 0.0
    check selector.maxValue == float(LR_GRID_SIZES.len - 1)
    check selector.maxValue == LONG_RANGE_GRID_INDEX_MAX.float
    for outside in [-4.0, -1.0, float(LR_GRID_SIZES.len),
        float(LR_GRID_SIZES.len) + 7.0]:
      let landed = clampParamValue(selector, outside)
      if landed < 0.0 or landed > selector.maxValue:
        checkpoint("index " & $outside & " stored as " & $landed &
          ", outside the declared table of " & $LR_GRID_SIZES.len & " sizes")
      check landed >= 0.0
      check landed <= selector.maxValue

  test "the reach travels logarithmically against a strictly positive floor":
    # The floor above zero is what the gate at the bottom of param_descriptor
    # permits the non-default curve against, and what gives the uniform's
    # inverse squared screening length a finite value at every reachable
    # position.
    let reach = byId("longRangeReach")
    check reach.curve == cLog
    check reach.minValue > 0.0
    check reach.maxValue >= LONG_RANGE_REACH_MAX

  test "the strength marks both ends of what the coupling can do":
    let strength = byId("longRangeStrength")
    check strength.minValue == 0.0
    check strength.notches.anyIt(it.value == LONG_RANGE_STRENGTH_MIN)
    check strength.notches.anyIt(it.value == LONG_RANGE_STRENGTH_MAX)


suite "Cardinality Rides On The Descriptor, Not On A Second Table":
  # Secretion and tropism hold one value per species where a slider holds one
  # for the world: an arity plus the slot inside a species' stride, so the panel
  # branches on it to render a grid row. A second record shape would owe the
  # panel every guarantee this one already gives.

  proc perSpecies(): seq[ParamDescriptor] =
    for descriptor in descriptors:
      if descriptor.arity == paPerSpecies:
        result.add descriptor

  test "the per-species columns are exactly secretion and tropism":
    var ids: HashSet[string]
    for descriptor in perSpecies():
      ids.incl descriptor.id
    check ids == toHashSet(["secretion", "tropism"])

  test "every other descriptor is scalar":
    # The default cardinality is stated so a new descriptor cannot acquire a
    # slot by accident and start indexing a per-species array it has no place
    # in.
    for descriptor in descriptors:
      if descriptor.id notin ["secretion", "tropism"]:
        check descriptor.arity == paScalar

  test "the columns fill one species' stride exactly, with no slot spare":
    # The panel indexes as species * stride + slot: a repeated slot aliases two
    # columns onto one number, a gap reserves space nothing writes, and a slot
    # at or past the stride overruns into the next species.
    var slots: HashSet[int]
    for descriptor in perSpecies():
      check descriptor.slot >= 0
      check descriptor.slot < SPECIES_CHEMISTRY_STRIDE
      slots.incl descriptor.slot
    check slots == toHashSet(toSeq(0 ..< SPECIES_CHEMISTRY_STRIDE))

  test "one clamp serves both cardinalities":
    for descriptor in perSpecies():
      check clampParamValue(descriptor, descriptor.minValue - 100.0) ==
        descriptor.minValue
      check clampParamValue(descriptor, descriptor.maxValue + 100.0) ==
        descriptor.maxValue
      check clampParamValue(descriptor, descriptor.defaultValue) ==
        descriptor.defaultValue

  test "every per-species column carries a hint, because neither name explains itself":
    # Secretion and Tropism are the field's own vocabulary and both are signed;
    # which direction a negative value means is what a bare label cannot say.
    for descriptor in perSpecies():
      check descriptor.hint.len > 0


suite "Notches Mark Only Reachable Positions":
  # A notch outside its own slider's range is a labelled position the user
  # cannot reach.

  test "every notch value lies inside its parameter's range":
    for descriptor in buildParamDescriptors():
      for entry in descriptor.notches:
        check entry.value >= descriptor.minValue
        check entry.value <= descriptor.maxValue

  test "every notch sits on a position the slider can actually land on":
    # A notch off the step grid is a tick the handle slides past without
    # stopping, so snapping to it would leave the readout showing a value the
    # slider cannot hold.
    var checkedNotches = 0
    for descriptor in buildParamDescriptors():
      for entry in descriptor.notches:
        inc checkedNotches
        let steps = (entry.value - descriptor.minValue) / descriptor.step
        check abs(steps - round(steps)) < 1e-6
        check abs(entry.value - parseFloat(formatFloat(
          entry.value, ffDecimal, descriptor.precision))) < 1e-9
    check checkedNotches > 0

  test "every notch carries a label":
    for descriptor in buildParamDescriptors():
      for entry in descriptor.notches:
        check entry.label.len > 0

  test "no parameter declares the same notch value twice":
    # Two labels on one position is a contradiction the panel cannot render, and
    # usually means a default coincides with a named value.
    for descriptor in buildParamDescriptors():
      var seen: HashSet[float]
      for entry in descriptor.notches:
        check entry.value notin seen
        seen.incl entry.value

  test "feed and kill each carry all six named regimes":
    # A regime is a point, so both axes must offer the same six labels.
    for id in ["rdFeed", "rdKill"]:
      let labels = byId(id).notches.mapIt(it.label)
      check labels.len == RD_REGIMES.len
      for regime in RD_REGIMES:
        check regime.label in labels

  test "each regime's notch values are the coordinates the range authority holds":
    for regime in RD_REGIMES:
      var feedFound, killFound = false
      for entry in byId("rdFeed").notches:
        if entry.label == regime.label and entry.value == regime.feed:
          feedFound = true
      for entry in byId("rdKill").notches:
        if entry.label == regime.label and entry.value == regime.kill:
          killFound = true
      check feedFound
      check killFound

  test "the high-feed deposit notch is the floor the regime table measured":
    # One measurement, two consumers: the Deposit slider's notch and the floor
    # the regime buttons raise the deposit to; if they drift a user could pick
    # Coral, land on the notch and see nothing.
    for regime in RD_REGIMES:
      if regime.minDeposit > 0.0:
        check regime.minDeposit == RD_REGIME_HIGH_FEED_DEPOSIT
    check byId("rdDeposit").notches.anyIt(
      it.value == RD_REGIME_HIGH_FEED_DEPOSIT)

  test "the particle-count notch is only the default — its range ceiling is the one budget":
    # PARTICLE_COUNT_MAX is the only ceiling this slider has, and its max is
    # pinned there above, so no second notch survives to drift from it.
    check byId("particleCount").notches.len == 1
    check byId("particleCount").notches[0].label == "default"

  test "every coupling strength offers a notch at zero":
    # Zero is an ordinary value of a coupling strength, and an unmarked off
    # position hides the setting that isolates what a coupling contributes.
    for id in ["forceStrength", "fluidStrength", "rdDeposit", "rdFieldForce",
        "bodiesStrength", "longRangeStrength"]:
      let descriptor = byId(id)
      checkpoint("coupling strength " & id)
      check descriptor.minValue == 0.0
      check descriptor.notches.anyIt(it.value == 0.0)

  test "the camera zoom notches lie inside the camera range":
    for value in [CAMERA_ZOOM_NOTCH_WORLD, CAMERA_ZOOM_NOTCH_CREATURE]:
      check value >= CAMERA_ZOOM_MIN
      check value <= CAMERA_ZOOM_MAX


# Most bounds are the envelope in the descriptor and nothing else. The stiffness
# the fluid can hold depends on how far its kernel reaches and how long a frame
# is, so the descriptor cites a registered ceiling function; the envelope
# constants do not move, store-time clamping runs against them, and the ceiling
# applies where the value takes effect.

proc ceilingInputBoxWithoutSubsteps(): seq[CeilingInputs] =
  ## The ceiling reads only the interaction radius, the fluid radius fraction
  ## and the time scale, no substep axis.
  for interactionRadius in [INTERACTION_RADIUS_MIN, INTERACTION_RADIUS_MAX]:
    for fraction in [SPH_RADIUS_FRACTION_MIN, SPH_RADIUS_FRACTION_MAX]:
      for timeScale in [TIME_SCALE_MIN, TIME_SCALE_MAX]:
        result.add CeilingInputs(
          interactionRadius: interactionRadius,
          sphRadiusFraction: fraction,
          timeScale: timeScale)

suite "A Derived Bound Cites A Registered Ceiling":
  test "every descriptor carries a bound, and only the fluid's stiffness derives":
    var derived: seq[string] = @[]
    for descriptor in descriptors:
      case descriptor.bound.kind
      of bConstant: discard
      of bDerived: derived.add descriptor.id
    check derived == @["sphStiffness"]
    check byId("sphStiffness").bound.ceilingId == pcStableStiffness

  test "every bDerived descriptor cites a registered ceiling":
    # The citation is an enum, so an unregistered ceiling cannot be written
    # down; what stays checkable is that the function behind it answers with a
    # usable number everywhere its inputs can go.
    for descriptor in descriptors:
      if descriptor.bound.kind != bDerived: continue
      for inputs in ceilingInputBoxWithoutSubsteps():
        let ceiling = evaluateCeiling(descriptor.bound.ceilingId, inputs)
        checkpoint(descriptor.id & " at radius " & $inputs.interactionRadius &
          ", fraction " & $inputs.sphRadiusFraction &
          ", time scale " & $inputs.timeScale)
        check ceiling > 0.0
        check ceiling <= descriptor.maxValue
      check ceilingReason(descriptor.bound.ceilingId).len > 0

  test "the minimum ceiling is the corner it claims to be":
    # minimumCeiling names one corner of the deriving inputs' box; this sweep
    # checks the corner is the smallest point in it.
    for id in ParamCeilingId:
      let floorValue = minimumCeiling(id)
      check floorValue > 0.0
      for inputs in ceilingInputBoxWithoutSubsteps():
        checkpoint($id & " at radius " & $inputs.interactionRadius &
          ", fraction " & $inputs.sphRadiusFraction &
          ", time scale " & $inputs.timeScale)
        check evaluateCeiling(id, inputs) >= floorValue

  test "every notch of a bDerived parameter sits below the minimum ceiling over its input box":
    # A notch above the worst-case cap names a position the fluid can never
    # honour, a label pointing into the dormant region.
    for descriptor in descriptors:
      if descriptor.bound.kind != bDerived: continue
      let floorValue = minimumCeiling(descriptor.bound.ceilingId)
      for entry in descriptor.notches:
        checkpoint(descriptor.id & " notch " & entry.label &
          " at " & $entry.value & " against minimum ceiling " & $floorValue)
        check entry.value <= floorValue

  test "store-time clamping still runs against the envelope alone":
    # The envelope owns what can be stored and the ceiling owns what takes
    # effect; a clamp that knew about the ceiling would destroy the stored
    # value.
    let stiffness = byId("sphStiffness")
    check clampParamValue(stiffness, SPH_STIFFNESS_MAX) == SPH_STIFFNESS_MAX
    check clampParamValue(stiffness, SPH_STIFFNESS_MAX + 10.0) ==
      SPH_STIFFNESS_MAX

suite "The Effective Value Is Bounded Without The Stored One Moving":
  test "a fluid that cannot hold the stored stiffness runs at its ceiling":
    var sim = initSimulationState()
    sim.sphStiffness = SPH_STIFFNESS_MAX
    sim.sphRadiusFraction = SPH_RADIUS_FRACTION_MIN
    let effective = effectiveSimulation(sim)
    checkpoint("ceiling " & $evaluateCeiling(pcStableStiffness, ceilingInputs(sim)))
    check effective.sphStiffness < sim.sphStiffness
    check effective.sphStiffness ==
      evaluateCeiling(pcStableStiffness, ceilingInputs(sim))
    check sim.sphStiffness == SPH_STIFFNESS_MAX

  test "shrinking the fraction drops the effective stiffness":
    var sim = initSimulationState()
    sim.sphStiffness = SPH_STIFFNESS_MAX
    var previous = Inf
    for fraction in [SPH_RADIUS_FRACTION_MAX, 0.5, 0.25,
        SPH_RADIUS_FRACTION_MIN]:
      sim.sphRadiusFraction = fraction
      let effective = effectiveSimulation(sim).sphStiffness
      checkpoint("fraction " & $fraction & " -> " & $effective)
      check effective <= previous
      previous = effective
    check previous < SPH_STIFFNESS_MAX

  test "restoring the fraction restores the stored value's full effect, with no hysteresis":
    # Clamping at effect time rather than store time lets the stored value
    # survive the trip, so the fluid comes back exactly as it was.
    var sim = initSimulationState()
    sim.sphStiffness = SPH_STIFFNESS_MAX
    sim.sphRadiusFraction = SPH_RADIUS_FRACTION_MAX
    let before = effectiveSimulation(sim).sphStiffness
    for fraction in [SPH_RADIUS_FRACTION_MIN, 0.3, 0.7,
        SPH_RADIUS_FRACTION_MAX]:
      sim.sphRadiusFraction = fraction
      discard effectiveSimulation(sim)
    check effectiveSimulation(sim).sphStiffness == before
    check sim.sphStiffness == SPH_STIFFNESS_MAX

  test "a ceiling input other than the fraction moves the effective value too":
    # Time scale runs the other way from the fraction: a world run faster has a
    # longer timestep and holds less stiffness.
    var sim = initSimulationState()
    sim.sphStiffness = SPH_STIFFNESS_MAX
    sim.sphRadiusFraction = 0.5
    sim.timeScale = TIME_SCALE_MIN
    let slowWorld = effectiveSimulation(sim).sphStiffness
    sim.timeScale = TIME_SCALE_MAX
    let fastWorld = effectiveSimulation(sim).sphStiffness
    check slowWorld > fastWorld

  test "every parameter with a constant bound passes through untouched":
    # effectiveSimulation is the one place a stored value and a running value
    # differ, and it may differ in exactly the derived ones.
    var sim = initSimulationState()
    sim.sphRadiusFraction = SPH_RADIUS_FRACTION_MIN
    sim.sphStiffness = SPH_STIFFNESS_MAX
    let effective = effectiveSimulation(sim)
    check effective.interactionRadius == sim.interactionRadius
    check effective.sphRadiusFraction == sim.sphRadiusFraction
    check effective.sphViscosity == sim.sphViscosity
    check effective.sphRestDensity == sim.sphRestDensity
    check effective.fluidStrength == sim.fluidStrength
    check effective.timeScale == sim.timeScale

  test "the shipped default is never clamped in its own world":
    # A derived ceiling that bit the defaults would ship a fluid nobody chose:
    # the default stiffness stays reachable at the default interaction radius,
    # fraction and time scale.
    let sim = initSimulationState()
    checkpoint("ceiling " & $evaluateCeiling(pcStableStiffness, ceilingInputs(sim)))
    check effectiveSimulation(sim).sphStiffness == sim.sphStiffness

suite "The Reference Frame Is The One The Ceilings Were Measured At":
  # sph_core states the frame its stability ceiling was bisected at and
  # physics_core the dt a shipped frame carries; the second is the first scaled
  # by the shipped Time Scale, and a default change that broke the relation
  # would silently move every ceiling derived from it.

  test "FRAME_DT_REFERENCE is the ceiling's reference frame at the shipped timeScale":
    check abs(FRAME_DT_REFERENCE -
      initSimulationState().timeScale * SPH_CEILING_REFERENCE_FRAME_SECONDS) < 1e-12

suite "The Field's Reference Clock Is The Shipped One":
  # field_core counts its steps at a stated Time Scale and cannot import the
  # state record; a default that moved without this constant would silently
  # change how fast the pattern runs at the shipped settings.

  test "RD_REFERENCE_TIME_SCALE is the shipped timeScale default":
    check RD_REFERENCE_TIME_SCALE == initSimulationState().timeScale
