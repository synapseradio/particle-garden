# The members of window.gardenAPI, one row each, with parameters and return
# type in TypeScript's terms. web_api.nim installs only the members a row
# declares, with the arity and primitive types the row states, and
# tools/garden_api_ts.nim writes the panel's GardenAPI interface from the rows.

from std/strutils import allCharsInSet, contains, IdentChars

type
  ApiParam* = object
    name*: string
    ts*: string  ## TypeScript type

  ApiMember* = object
    name*: string
    params*: seq[ApiParam]
    returns*: string  ## TypeScript type
    doc*: string      ## the member's comment in the generated interface

const
  FunctionType* = "=>"
    ## What tsOfNim answers for a Nim proc type: any declared function type
    ## agrees with it.
  OpaqueType* = ""
    ## What tsOfNim answers for JsObject, which carries no TypeScript type.
  UnmappedType* = "?"

func arg(name, ts: string): ApiParam = ApiParam(name: name, ts: ts)

func member(name: string; params: openArray[ApiParam] = []; returns = "void";
    doc = ""): ApiMember =
  ApiMember(name: name, params: @params, returns: returns, doc: doc)

const GARDEN_API*: seq[ApiMember] = @[
  member("isReady", returns = "boolean"),
  member("onReady", [arg("callback", "() => void")]),

  member("descriptor", returns = "ParamDescriptor[]"),
  member("getParam", [arg("id", "string")], "number"),
  member("setParam", [arg("id", "string"), arg("value", "number")]),
  member("commitParam", [arg("id", "string")]),
  member("dragOverlay", [arg("id", "string"), arg("active", "boolean")],
    doc = "Drag-active signal for the spatial overlay. Nim owns the closed " &
      "set of spatial ids; a non-spatial id crosses and draws nothing."),
  member("help", returns = "{ key: string; body: string }[]",
    doc = "Help sections in display order: descriptor-group keys plus " &
      "\"orientation\" and \"glossary\", bodies in the restricted markdown subset."),
  member("clampParam", [arg("id", "string"), arg("value", "number")], "number",
    doc = "Bound a value against its descriptor without writing it, for " &
      "controls that own their own storage: the per-species grid writes " &
      "cells of chemistry() by reference and clamps them through here."),
  member("paramValueAt", [arg("id", "string"), arg("position", "number")],
    "number",
    doc = "Slider position in [0, 1] to lattice value. Nim owns both " &
      "directions of the travel curve; the panel computes no mapping."),
  member("paramPositionOf", [arg("id", "string"), arg("value", "number")],
    "number", doc = "Lattice value to slider position in [0, 1]."),

  member("getTrails", returns = "boolean"),
  member("setTrails", [arg("enabled", "boolean")]),
  member("getCameraDrift", returns = "boolean",
    doc = "The camera's self-motion. Its speed is an ordinary descriptor; " &
      "only the toggle needs a pair of its own."),
  member("setCameraDrift", [arg("enabled", "boolean")]),

  member("getForceModel", returns = "number"),
  member("setForceModel", [arg("model", "number")]),

  member("paletteSchemes", returns = "PaletteSchemeEntry[]"),
  member("getPaletteScheme", returns = "string"),
  member("isPaletteCustom", returns = "boolean"),
  member("setPaletteScheme", [arg("id", "string")]),
  member("rdRegimes", returns = "RdRegime[]"),
  member("getRdRegime", returns = "string"),
  member("applyRdRegime", [arg("id", "string")]),

  member("getClimateDrift", returns = "boolean",
    doc = "Drifting climate (\"weather\")."),
  member("setClimateDrift", [arg("enabled", "boolean")]),
  member("climateParamIds", returns = "string[]",
    doc = "The parameter ids the climate writes as it drifts. Nim names them " &
      "once (climate_core.CLIMATE_PARAM_IDS); the panel asks rather than " &
      "listing them, so an axis added there reaches it without a TypeScript edit."),

  member("getForceWeather", returns = "boolean",
    doc = "Drifting force parameters (\"force weather\"): a second waypoint " &
      "table on the same tour, with its own switch and its own speed, so " &
      "the two weathers run independently."),
  member("setForceWeather", [arg("enabled", "boolean")]),
  member("forceWeatherParamIds", returns = "string[]",
    doc = "Asked for rather than listed, on the same terms climateParamIds is."),

  member("matrix", returns = "Float32Array",
    doc = "The attraction matrix, a live reference, valid after onReady."),
  member("matrixCellColor", [arg("value", "number")], "string"),
  member("clampMatrixValue", [arg("value", "number")], "number"),
  member("matrixSpec",
    returns = "{ min: number; max: number; step: number; precision: number }",
    doc = "The served band, step, and display precision, from the range " &
      "authority. The editor serves these and restates none of them."),
  member("matrixStride", returns = "number"),
  member("speciesColor", [arg("index", "number")], "string"),
  member("randomizeMatrix"),

  member("chemistry", returns = "Float32Array",
    doc = "Per-species field chemistry, a live reference on the same contract " &
      "as matrix(): the frame loop copies the array into the SpeciesChemistry " &
      "uniform every frame, so a write lands on the next frame with no upload " &
      "call. Which columns exist comes from descriptor()'s per-species entries."),
  member("chemistryStride", returns = "number"),

  member("resetParticles"),

  member("reseedField"),

  member("igniteBody", [arg("x", "number"), arg("y", "number")], "boolean",
    doc = "Light a body at a world point, with the shape and lifetime the " &
      "bodies sliders currently describe. False when every slot is taken."),

  member("onStats", [arg("callback", "(stats: StatsSample) => void")]),

  member("startListening",
    doc = "Leaves the listen affordance Requesting before it returns, with no " &
      "promise; the outcome arrives on the metering push."),
  member("stopListening",
    doc = "Leaves the listen affordance Disconnected before it returns."),
  member("onAudio", [arg("callback", "(sample: AudioSample) => void")],
    "() => void",
    doc = "Pushes the current state once on subscribe, and returns the " &
      "unsubscribe."),
  member("audioSources", returns = "AudioSourceEntry[]"),
  member("dormantParams", returns = "Record<string, boolean>",
    doc = "Dormancy: id -> whether the control's consumer can act. Evaluated " &
      "Nim-side; called on the panel's own writes and on each stats push."),

  member("connectMidi",
    doc = "Requests MIDI access only when called and leaves the affordance " &
      "Requesting before it returns; the outcome arrives through midiState() " &
      "on the next push."),
  member("disconnectMidi",
    doc = "Leaves the affordance Disconnected before it returns."),
  member("midiState", returns = "MidiState"),
  member("midiPorts", returns = "MidiPortEntry[]"),

  member("mappingRows", returns = "MappingRow[]",
    doc = "Nim owns the row model, validation, the document schema and the " &
      "shipped default; the panel owns localStorage under matrixKeys().mapping."),
  member("mappingSources", returns = "SourceEntry[]",
    doc = "Every declared source of every registered family, in registration " &
      "order."),
  member("mappingActions", returns = "string[]",
    doc = "Every action id a fire row may name."),
  member("defaultMappingRows", returns = "MappingRowSpec[]"),
  member("setMappingRow", [arg("index", "number"), arg("row", "MappingRowSpec")],
    "MappingEditResult",
    doc = "Each edit validates and answers a refusal without changing the " &
      "mapping."),
  member("addMappingRow", [arg("row", "MappingRowSpec")], "MappingEditResult"),
  member("removeMappingRow", [arg("index", "number")], "MappingEditResult"),
  member("setMappingRank", [arg("index", "number"), arg("rank", "number")],
    "MappingEditResult"),
  member("armLearn", [arg("slot", "MappingRowSpec")],
    doc = "Learn stays armed until a qualifying source arrives or cancel is " &
      "called."),
  member("cancelLearn"),
  member("learnState", returns = "LearnState"),
  member("onMapping", [arg("callback", "(rows: MappingRow[]) => void")],
    "() => void",
    doc = "Pushed once on subscribe and again whenever the mapping changes: " &
      "an edit, an applied document, or a learn arming completing a row. " &
      "Returns the unsubscribe."),
  member("matrixKeys", returns = "MatrixKeys"),
  member("exportMappingJson", returns = "string"),
  member("applyMappingJson", [arg("json", "string")], "MappingEditResult",
    doc = "The same validate-first decode a load runs; a refused document " &
      "leaves the mapping as it was."),

  member("presetKeys", returns = "PresetKeys",
    doc = "Nim owns the preset schema, validation and apply order; the panel " &
      "owns storage."),
  member("normalizePresetName", [arg("raw", "string")], "string"),
  member("exportPresetJson", [arg("name", "string")], "string"),
  member("exportPresetJsonPretty", [arg("name", "string")], "string"),
  member("applyPresetJson", [arg("json", "string")], "ApplyPresetResult"),
  member("builtinPresets", returns = "BuiltinPreset[]"),
]

func memberIndex*(name: string): int =
  ## The row declaring `name`, or -1.
  for index, row in GARDEN_API:
    if row.name == name:
      return index
  -1

func uninstalled*(installed: openArray[string]): seq[string] =
  ## The declared members missing from `installed`.
  for row in GARDEN_API:
    if row.name notin installed:
      result.add row.name

func tsOfNim*(nimType: string): string =
  ## The TypeScript type a Nim parameter or return type crosses the boundary
  ## as, with "" naming no return.
  case nimType
  of "": "void"
  of "cstring": "string"
  of "int", "float": "number"
  of "bool": "boolean"
  of "Float32Array": "Float32Array"
  of "JsObject": OpaqueType
  else: UnmappedType

func typeAgrees*(declared, installed: string): bool =
  ## Whether a declared TypeScript type admits what the Nim side installs,
  ## `installed` being what tsOfNim answers for its type. A bare type name
  ## over a cstring, such as MidiState, is taken as a string-literal union.
  const Exact = ["string", "number", "boolean", "void", "Float32Array"]
  let declaredFunction = "=>" in declared
  if installed == FunctionType:
    declaredFunction
  elif declaredFunction or installed == UnmappedType:
    false
  elif installed == OpaqueType:
    declared notin Exact
  elif declared in Exact:
    declared == installed
  else:
    installed == "string" and declared.allCharsInSet(IdentChars)
