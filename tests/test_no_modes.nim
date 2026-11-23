# The simulation mode concept is deleted: this sweeps src/ and web-ui/src/ for the vocabulary a mode model used, so the concept cannot grow back under a name that once meant something here.

import std/[unittest, os, strutils]

const NO_MODES_TESTS_LOADED* = true

const FORBIDDEN_IDENTIFIERS = [
  "SimKind", "simKindId", "parseSimKind", "couplingsFor", "controlGroupsFor",
  "simKindCeiling", "setSimMode", "getSimMode", "simModes",
]

const FORBIDDEN_MODE_STRINGS = [
  "\"particle-life\"", "\"sph\"", "\"reaction-diffusion\"",
]
  ## Quoted so a hit requires the literal token: `sphRestDensity`,
  ## `forces-sph.wgsl` and `atmosphere` carry `sph` as a substring but none as a
  ## standalone quoted string.

const SWEEP_ROOTS = ["src", "web-ui" / "src"]
const SWEEP_EXTENSIONS = [".nim", ".ts", ".tsx"]

# preset.nim's LEGACY_MODE_COUPLINGS maps each pre-2.0 mode id to coupling
# strengths so migrate's fromVersion < 2 branch can translate an old preset; no
# live path reaches it. The exemption is the table's own source span, so a mode
# concept added anywhere else in preset.nim is still caught.

const PRESET_FILE = "src" / "world" / "preset.nim"
const LEGACY_TABLE_START = "const LEGACY_MODE_COUPLINGS"
const LEGACY_TABLE_END = "proc legacyCouplingsFor"

func maskLegacyTable(content: string): string =
  result = content
  let startIdx = content.find(LEGACY_TABLE_START)
  let endIdx = content.find(LEGACY_TABLE_END)
  if startIdx >= 0 and endIdx > startIdx:
    for i in startIdx ..< endIdx:
      if result[i] != '\n':
        result[i] = ' '

func isIdentChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

func wholeWordOffsets(content, needle: string): seq[int] =
  var start = 0
  while true:
    let idx = content.find(needle, start)
    if idx < 0: break
    let before = idx - 1
    let after = idx + needle.len
    if (before < 0 or not isIdentChar(content[before])) and
       (after >= content.len or not isIdentChar(content[after])):
      result.add idx
    start = idx + 1

func literalOffsets(content, needle: string): seq[int] =
  var start = 0
  while true:
    let idx = content.find(needle, start)
    if idx < 0: break
    result.add idx
    start = idx + 1

func lineAt(content: string, offset: int): int =
  result = 1
  for i in 0 ..< offset:
    if content[i] == '\n': inc result

proc sweptFiles(): seq[string] =
  for root in SWEEP_ROOTS:
    if not dirExists(root): continue
    for path in walkDirRec(root):
      if path.splitFile.ext in SWEEP_EXTENSIONS:
        result.add path

suite "The Legacy Mode Table Stays Honest":
  test "LEGACY_MODE_COUPLINGS is where the exemption says it is":
    # If the markers stop matching, maskLegacyTable masks nothing and the sweep
    # flags preset.nim's own legacy table.
    let content = readFile(PRESET_FILE)
    check content.find(LEGACY_TABLE_START) >= 0
    check content.find(LEGACY_TABLE_END) > content.find(LEGACY_TABLE_START)

  test "the exempted span still names all three legacy modes":
    # The exemption is honest only while its span is the mode-id table, not an
    # emptied stub.
    let content = readFile(PRESET_FILE)
    let startIdx = content.find(LEGACY_TABLE_START)
    let endIdx = content.find(LEGACY_TABLE_END)
    require startIdx >= 0 and endIdx > startIdx
    let exempt = content[startIdx ..< endIdx]
    for lit in FORBIDDEN_MODE_STRINGS:
      check lit in exempt

suite "No Mode Concept In Source":
  test "no forbidden mode identifier appears in src/ or web-ui/src/":
    var offenders: seq[string]
    var swept = 0
    for path in sweptFiles():
      inc swept
      let content = readFile(path)
      for id in FORBIDDEN_IDENTIFIERS:
        for offset in wholeWordOffsets(content, id):
          offenders.add(path & ":" & $lineAt(content, offset) & " " & id)
    if offenders.len > 0:
      checkpoint("mode identifiers found: " & offenders.join(", "))
    check offenders.len == 0
    # sweptFiles skips a missing root silently, so a wrong working directory
    # leaves this examining nothing.
    check swept > 0

  test "no mode-id string literal appears in src/ or web-ui/src/ outside the legacy table":
    var offenders: seq[string]
    var swept = 0
    for path in sweptFiles():
      inc swept
      var content = readFile(path)
      if path == PRESET_FILE:
        content = maskLegacyTable(content)
      for lit in FORBIDDEN_MODE_STRINGS:
        for offset in literalOffsets(content, lit):
          offenders.add(path & ":" & $lineAt(content, offset) & " " & lit)
    if offenders.len > 0:
      checkpoint("mode-id strings found: " & offenders.join(", "))
    check offenders.len == 0
    check swept > 0
    check dirExists(SWEEP_ROOTS[1])
