# Nim owns every parameter fact and the panel restates none, but the two sides cannot type-check each other: these read the panel's source and fail on disagreements a compiler cannot see.

import std/[unittest, os, strutils]
import ../src/control/param_descriptor
import ../src/world/climate_core

const PANEL_REACHABILITY_TESTS_LOADED* = true

const PANEL_FILE = "web-ui" / "src" / "components" / "Panel.tsx"
const STATE_FILE = "web-ui" / "src" / "state.ts"

func namesId(panel, id: string): bool =
  ("\"" & id & "\"") in panel

func namesGroup(panel, group: string): bool =
  ## Matched on the call rather than the bare string, so a group id in a comment
  ## or a CSS class cannot count as layout.
  ("groupIds(\"" & group & "\")") in panel

suite "Every Descriptor Reaches The Panel":
  test "the panel source is where this suite says it is":
    # A wrong working directory would pass the sweep below vacuously.
    check fileExists(PANEL_FILE)
    check readFile(PANEL_FILE).len > 0

  test "every descriptor is placed by its id or by its group":
    # A control the panel never places is unreachable however complete its
    # descriptor looks; keyboard and mouse gestures are a second path, never the
    # only one.
    let panel = readFile(PANEL_FILE)
    require panel.len > 0
    var unplaced: seq[string]
    for descriptor in buildParamDescriptors():
      if not (namesId(panel, descriptor.id) or
              namesGroup(panel, descriptor.group)):
        unplaced.add(descriptor.id & " (group " & descriptor.group & ")")
    check unplaced.len == 0
    if unplaced.len > 0:
      echo "  Descriptors the panel never places: ", unplaced.join(", ")

  test "the guard rejects a descriptor whose group the panel never loops":
    # Both predicates are substring tests; an id and a group the panel cannot
    # contain must both come back unplaced.
    let panel = readFile(PANEL_FILE)
    check not namesId(panel, "noSuchParameter")
    check not namesGroup(panel, "no-such-group")

suite "The Panel Derives The Climate's Written Parameters":
  test "the controller source is where this suite says it is":
    check fileExists(STATE_FILE)
    check readFile(STATE_FILE).len > 0

  test "the controller quotes no parameter the climate writes":
    # The weather walks these ids from the frame loop and the controller
    # re-reads them; a second copy in TypeScript would leave an added axis
    # drifting unread while every file compiles. The controller must ask
    # gardenAPI which ids the climate writes.
    let state = readFile(STATE_FILE)
    require state.len > 0
    var restated: seq[string]
    for axis in ClimateAxis:
      if namesId(state, CLIMATE_PARAM_IDS[axis]):
        restated.add(CLIMATE_PARAM_IDS[axis])
    check restated.len == 0
    if restated.len > 0:
      echo "  Climate ids the controller restates: ", restated.join(", ")

  test "the controller asks gardenAPI for them":
    # Quoting none of the ids is also what a file that dropped the feature does,
    # so name the call that supplies them.
    let asksNim = "climateParamIds" in readFile(STATE_FILE)
    check asksNim

  test "the quoting guard can find a quoted id":
    check namesId("""const ids = ["rdFeed", "rdKill"];""", "rdFeed")
    check not namesId(readFile(STATE_FILE), "noSuchParameter")
