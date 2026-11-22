# Imports point down the layers of src/. A module imports from its own
# layer or one below it, never above; the files directly in src/ (the
# loop, the server, the page-side input drivers) sit above every layer.

import std/[algorithm, os, strutils, unittest]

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

func topLevelItems(statement: string): seq[string] =
  ## Comma-separated items outside brackets.
  var depth = 0
  var item = ""
  for ch in statement:
    case ch
    of '[':
      inc depth
      item.add ch
    of ']':
      dec depth
      item.add ch
    of ',':
      if depth == 0:
        result.add item.strip()
        item = ""
      else:
        item.add ch
    else:
      item.add ch
  if item.strip().len > 0:
    result.add item.strip()

func importedModules(statement: string): seq[string] =
  ## Module paths named by one `import`, `from` or `include` statement.
  var body: string
  if statement.startsWith("from "):
    body = statement["from ".len .. ^1].split(" import")[0]
  elif statement.startsWith("import "):
    body = statement["import ".len .. ^1]
  elif statement.startsWith("include "):
    body = statement["include ".len .. ^1]
  else:
    return
  for item in topLevelItems(body.split(" except ")[0]):
    let bare = item.split(" as ")[0].strip()
    let open = bare.find("/[")
    if open >= 0:
      let prefix = bare[0 ..< open]
      for inner in topLevelItems(bare[open + 2 ..< bare.rfind(']')]):
        result.add prefix & "/" & inner
    else:
      result.add bare

proc statementsOf(path: string): seq[string] =
  ## Each import-like statement in `path`, continuation lines joined.
  let lines = readFile(path).splitLines()
  var i = 0
  while i < lines.len:
    var text = lines[i].split('#')[0].strip()
    inc i
    if not (text.startsWith("import ") or text.startsWith("from ") or
        text.startsWith("include ")):
      continue
    while i < lines.len and (text.endsWith(",") or text.endsWith(" import") or
        text.count('[') > text.count(']')):
      text.add " " & lines[i].split('#')[0].strip()
      inc i
    result.add text

proc sourceFiles(root: string): seq[string] =
  for path in walkDirRec(root):
    if path.endsWith(".nim"):
      result.add path
  result.sort()

proc importViolations(root: string): seq[string] =
  ## One line per import whose target sits in a higher layer than its source.
  for path in sourceFiles(root):
    let origin = relativePath(path, root)
    for statement in statementsOf(path):
      for module in importedModules(statement):
        let target = normalizedPath(path.parentDir / module & ".nim")
        if not fileExists(target):
          continue
        let destination = relativePath(target, root)
        let lower = layerOf(origin)
        let higher = layerOf(destination)
        if rankOfLayer(higher) > rankOfLayer(lower):
          result.add root & "/" & origin & " (" & lower & ") imports " & module &
            " (" & higher & ")"

func numbersALayer(line: string): bool =
  ## Whether the comment on `line` says "layer" followed by a digit. The
  ## layers have names, and a number goes stale when one is inserted.
  let hash = line.find('#')
  if hash < 0:
    return false
  let comment = line[hash .. ^1].toLowerAscii()
  var at = comment.find("layer ")
  while at >= 0:
    let digitAt = at + "layer ".len
    let wordStart = at == 0 or comment[at - 1] notin Letters
    if wordStart and digitAt < comment.len and comment[digitAt] in Digits:
      return true
    at = comment.find("layer ", at + 1)

proc numberedLayerComments(root: string): seq[string] =
  ## One `file:line` per comment under `root` that numbers a layer.
  for path in sourceFiles(root):
    let lines = readFile(path).splitLines()
    for i, line in lines:
      if numbersALayer(line):
        result.add path & ":" & $(i + 1)

suite "Imports Point Down The Layers":
  test "no module in src imports a layer above its own":
    let violations = importViolations(SourceRoot)
    for violation in violations:
      checkpoint(violation)
    check violations.len == 0

    # The sweep owes what it demands: modules were found, in every layer.
    var perLayer: array[Layers.len, int]
    for path in sourceFiles(SourceRoot):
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
    check numbersALayer("# Layer 3: browser integration")
    check numbersALayer("  x = 1  # layer 4 only")
    check not numbersALayer("# the layer below webgpu_render")
    check not numbersALayer("let players = 3")
