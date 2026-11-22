# The member names of window.gardenAPI agree between the Nim side that
# installs them and the TypeScript interface the panel calls through.

import std/[os, sets, strutils, tables, unittest]

const API_NAMES_TESTS_LOADED* = true

const
  TS_FILE = "web-ui" / "src" / "garden-api.ts"
  TS_INTERFACE_OPEN = "export interface GardenAPI {"
  INSTALL_MARK = "\"] = toJs(proc"

# Every closure Nim stores under a string key on a JS object is a gardenAPI
# member, wherever under src/ the install sits; no other src/ code assigns one.
proc nimInstalledKeys*(source: string): HashSet[string] =
  for line in source.splitLines():
    let markAt = line.find(INSTALL_MARK)
    if markAt < 0:
      continue
    let openAt = line.rfind("[\"", last = markAt)
    if openAt >= 0:
      result.incl line[openAt + 2 ..< markAt]

proc nimInstalledKeysUnder*(root: string): HashSet[string] =
  for path in walkDirRec(root):
    if path.endsWith(".nim"):
      result.incl nimInstalledKeys(readFile(path))

# Members of the GardenAPI interface sit at two-space indent, as `name(` or
# `name:`; deeper lines belong to nested types or comments.
proc tsInterfaceKeys*(source: string): HashSet[string] =
  var inside = false
  for line in source.splitLines():
    if not inside:
      inside = line.startsWith(TS_INTERFACE_OPEN)
      continue
    if line.startsWith("}"):
      break
    if not line.startsWith("  ") or line.startsWith("   "):
      continue
    var name = ""
    for ch in line[2 .. ^1]:
      if ch in IdentChars: name.add ch
      else: break
    let rest = line[2 + name.len .. ^1].strip(trailing = false)
    if name.len > 0 and rest.len > 0 and rest[0] in {'(', ':', '?'}:
      result.incl name

# Parameters of the list opening at `source[openAt]` (a '('), counted as the
# pieces between depth-zero ',' and ';'. A nested signature, generic or
# bracketed type holds its own separators at deeper depth. -1 when the list
# never closes.
proc paramCount(source: string, openAt: int, angleBrackets: bool): int =
  var depth = 0
  var piece = false
  for i in openAt ..< source.len:
    let ch = source[i]
    if ch in {'(', '[', '{'} or (angleBrackets and ch == '<'):
      if depth > 0: piece = true
      inc depth
    elif ch in {')', ']', '}'} or
        (angleBrackets and ch == '>' and source[i - 1] != '='):
      dec depth
      if depth == 0:
        return result + (if piece: 1 else: 0)
      piece = true
    elif depth == 1 and ch in {',', ';'}:
      if piece: inc result
      piece = false
    elif depth >= 1 and ch notin Whitespace:
      piece = true
  -1

# Nim install key to parameter count; -1 marks a list that did not parse.
proc nimInstalledArities*(source: string): Table[string, int] =
  var from0 = 0
  while true:
    let markAt = source.find(INSTALL_MARK, from0)
    if markAt < 0:
      break
    from0 = markAt + INSTALL_MARK.len
    let lineStart = source.rfind('\n', last = markAt) + 1
    let openAt = source.rfind("[\"", start = lineStart, last = markAt)
    if openAt < 0:
      continue
    let key = source[openAt + 2 ..< markAt]
    result[key] =
      if from0 < source.len and source[from0] == '(':
        paramCount(source, from0, angleBrackets = false)
      else: 0

proc nimInstalledAritiesUnder*(root: string): Table[string, int] =
  for path in walkDirRec(root):
    if path.endsWith(".nim"):
      for key, count in nimInstalledArities(readFile(path)):
        result[key] = count

# Methods of the GardenAPI interface to parameter count; a property is not
# callable and is left out. -1 marks a list that did not parse.
proc tsInterfaceArities*(source: string): Table[string, int] =
  var inside = false
  let lines = source.splitLines()
  for index, line in lines:
    if not inside:
      inside = line.startsWith(TS_INTERFACE_OPEN)
      continue
    if line.startsWith("}"):
      break
    if not line.startsWith("  ") or line.startsWith("   "):
      continue
    var name = ""
    for ch in line[2 .. ^1]:
      if ch in IdentChars: name.add ch
      else: break
    let at = 2 + name.len
    if name.len > 0 and at < line.len and line[at] == '(':
      let rest = lines[index .. ^1].join("\n")
      result[name] = paramCount(rest, at, angleBrackets = true)

func arityDisagreements*(nimArity, tsArity: Table[string, int]): seq[string] =
  for key, nimCount in nimArity:
    if key notin tsArity:
      continue
    let tsCount = tsArity[key]
    if nimCount < 0:
      result.add "`" & key & "` has a Nim parameter list that did not parse"
    elif tsCount < 0:
      result.add "`" & key & "` has a TypeScript parameter list that did not parse"
    elif nimCount != tsCount:
      result.add "`" & key & "` takes " & $nimCount & " parameters in Nim and " &
        $tsCount & " in " & TS_FILE

func nameDisagreements*(nimKeys, tsKeys: HashSet[string]): seq[string] =
  for key in nimKeys - tsKeys:
    result.add "`" & key & "` is installed by Nim and missing from " & TS_FILE
  for key in tsKeys - nimKeys:
    result.add "`" & key & "` is declared in " & TS_FILE &
      " and missing from the Nim install"

suite "gardenAPI member names":
  test "Nim install and TypeScript interface name the same members":
    let nimKeys = nimInstalledKeysUnder("src")
    let tsKeys = tsInterfaceKeys(readFile(TS_FILE))
    check nimKeys.len > 0
    check tsKeys.len > 0
    let problems = nameDisagreements(nimKeys, tsKeys)
    for problem in problems:
      checkpoint problem
    check problems.len == 0

  test "a one-sided key is named with the side it is missing from":
    let nimSource = """
    result["shared"] = toJs(proc() = discard)
    api["nimOnly"] = toJs(proc(x: float): bool = true)
    item["data"] = toJs(cstring"not a member")
"""
    let tsSource = """
export interface Other {
  outside(): void;
}
export interface GardenAPI {
  shared(): void;
  // tsComment(): void;
  tsOnly(id: string): number;
  nested(): { inner: number };
}
"""
    let problems = nameDisagreements(nimInstalledKeys(nimSource),
      tsInterfaceKeys(tsSource))
    check problems.len == 3
    check ("`nimOnly` is installed by Nim and missing from " & TS_FILE) in problems
    check ("`tsOnly` is declared in " & TS_FILE &
      " and missing from the Nim install") in problems
    check ("`nested` is declared in " & TS_FILE &
      " and missing from the Nim install") in problems

suite "gardenAPI member arity":
  test "each installed member takes as many parameters as its GardenAPI declaration":
    let nimArity = nimInstalledAritiesUnder("src")
    let tsArity = tsInterfaceArities(readFile(TS_FILE))
    check nimArity.len > 0
    check tsArity.len > 0
    let problems = arityDisagreements(nimArity, tsArity)
    for problem in problems:
      checkpoint problem
    check problems.len == 0

  test "a member whose counts differ is named with both counts":
    let nimSource = """
    result["same"] = toJs(proc(a: float; b: float): bool = true)
    result["grouped"] = toJs(proc(x, y: float): bool = true)
    result["wide"] = toJs(proc(a: int, b: int, c: int) = discard)
    result["spans"] = toJs(proc(callback: proc(s: JsObject);
        other: cstring) = discard)
    result["cb"] = toJs(proc(callback: proc(a, b: int)): proc() = nil)
    result["none"] = toJs(proc() = discard)
    result["prop"] = toJs(proc(a: int) = discard)
"""
    let tsSource = """
export interface GardenAPI {
  same(a: number, b: number): boolean;
  grouped(x: number, y: number): boolean;
  wide(a: number, b: number): void;
  spans(
    callback: (s: object) => void,
    other: Map<string, number>,
  ): void;
  cb(callback: (a: number, b: number) => void): () => void;
  none(): void;
  prop: (a: number) => void;
}
"""
    let problems = arityDisagreements(nimInstalledArities(nimSource),
      tsInterfaceArities(tsSource))
    check problems == @["`wide` takes 3 parameters in Nim and 2 in " & TS_FILE]
