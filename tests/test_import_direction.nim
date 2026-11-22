# Imports point down the layers of src/. A module imports from its own
# layer or one below it, never above; the files directly in src/ (the
# loop, the server, the page-side input drivers) sit above every layer.

import std/[os, strutils, unittest]
import ../tools/nim_source

const IMPORT_DIRECTION_TESTS_LOADED* = true

const
  SourceRoot = "src"
  Layers = ["bindings", "core", "world", "gpu", "control", "runtime", "api"]
    ## Lowest first.

func layerOf(relPath: string): string =
  let head = relPath.split({DirSep, '/'})[0]
  if head in Layers: head else: "src"

func rankOfLayer(layer: string): int =
  ## Index in Layers; the top level ranks above every layer.
  if layer in Layers: Layers.find(layer) else: Layers.len

proc importViolations(root: string): seq[string] =
  ## One line per import whose target sits in a higher layer than its source.
  for path in nimFilesUnder(root):
    let origin = relativePath(path, root)
    for module in importedModules(readFile(path)):
      let target = normalizedPath(path.parentDir / module & ".nim")
      if not fileExists(target):
        continue
      let destination = relativePath(target, root)
      let lower = layerOf(origin)
      let higher = layerOf(destination)
      if rankOfLayer(higher) > rankOfLayer(lower):
        result.add root & "/" & origin & " (" & lower & ") imports " & module &
          " (" & higher & ")"

func numbersALayer(comment: string): bool =
  ## Whether `comment` says "layer" followed by a digit. The layers have
  ## names, and a number goes stale when one is inserted.
  let lowered = comment.toLowerAscii()
  var at = lowered.find("layer ")
  while at >= 0:
    let digitAt = at + "layer ".len
    let wordStart = at == 0 or lowered[at - 1] notin Letters
    if wordStart and digitAt < lowered.len and lowered[digitAt] in Digits:
      return true
    at = lowered.find("layer ", at + 1)

func numberedLayerLines(source: string): seq[int] =
  ## The line of each comment in `source` that numbers a layer.
  for (line, text) in commentTexts(source):
    if numbersALayer(text):
      result.add line

proc numberedLayerComments(root: string): seq[string] =
  ## One `file:line` per comment under `root` that numbers a layer.
  for path in nimFilesUnder(root):
    for line in numberedLayerLines(readFile(path)):
      result.add path & ":" & $line

suite "Imports Point Down The Layers":
  test "no module in src imports a layer above its own":
    let violations = importViolations(SourceRoot)
    for violation in violations:
      checkpoint(violation)
    check violations.len == 0

    # The sweep owes what it demands: modules were found, in every layer.
    var perLayer: array[Layers.len, int]
    for path in nimFilesUnder(SourceRoot):
      let layer = layerOf(relativePath(path, SourceRoot))
      if layer in Layers:
        inc perLayer[Layers.find(layer)]
    for i, layer in Layers:
      checkpoint(layer)
      check perLayer[i] > 0

  test "an upward import is reported with its file, layer and target":
    let root = getTempDir() / "import_direction_fixture"
    removeDir(root)
    createDir(root / "core")
    createDir(root / "gpu")
    writeFile(root / "core" / "low.nim", "import ../gpu/high\n")
    writeFile(root / "gpu" / "high.nim", "")
    writeFile(root / "gpu" / "fine.nim", "import ../core/low\n")
    let violations = importViolations(root)
    removeDir(root)
    check violations.len == 1
    check "core/low.nim" in violations[0]
    check "(core)" in violations[0]
    check "../gpu/high" in violations[0]
    check "(gpu)" in violations[0]

  test "a multi-line from-import and a bracketed list are read":
    let root = getTempDir() / "import_direction_forms"
    removeDir(root)
    createDir(root / "core")
    createDir(root / "world")
    writeFile(root / "core" / "low.nim",
      "from ../world/high import\n  thing,\n  other\nimport std/[os, strutils], ../world/high2\n")
    writeFile(root / "world" / "high.nim", "")
    writeFile(root / "world" / "high2.nim", "")
    let violations = importViolations(root)
    removeDir(root)
    check violations.len == 2

suite "Layers Are Named":
  test "no comment in src numbers a layer":
    let numbered = numberedLayerComments(SourceRoot)
    for place in numbered:
      checkpoint(place)
    check numbered.len == 0

    # The detector owes what it demands: it reads the forms a comment takes.
    check numberedLayerLines("# Layer 3: browser integration") == @[1]
    check numberedLayerLines("  x = 1  # layer 4 only") == @[1]
    check numberedLayerLines("#[ a block\n   layer 2 spans lines ]#") == @[2]
    check numberedLayerLines("# the layer below webgpu_render").len == 0
    check numberedLayerLines("let players = 3").len == 0
    check numberedLayerLines("let s = \"# layer 5\"").len == 0
