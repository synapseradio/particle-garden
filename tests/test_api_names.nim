# The member names of window.gardenAPI agree between the Nim side that
# installs them and the TypeScript interface the panel calls through.

import std/[os, sequtils, sets, strutils, tables, unittest]
import ../tools/nim_source

const API_NAMES_TESTS_LOADED* = true

const
  TS_FILE = "web-ui" / "src" / "garden-api.ts"
  TS_INTERFACE_OPEN = "export interface GardenAPI {"
  INSTALL_MARK = "\"] = toJs(proc"
  Unparsed = -1  ## the parameter list never closes
  Property = -2  ## a member that is not callable

# Parameters of the list opening at `source[openAt]` (a '('), counted as the
# pieces between depth-zero ',' and ';'. A nested signature, generic or
# bracketed type holds its own separators at deeper depth. Unparsed when the
# list never closes.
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
  Unparsed

# Nim install key to parameter count. Every closure Nim stores under a string
# key on a JS object is a gardenAPI member, wherever under src/ the install
# sits; no other src/ code assigns one.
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
  for path in nimFilesUnder(root):
    for key, count in nimInstalledArities(readFile(path)):
      result[key] = count

# Members of the GardenAPI interface sit at two-space indent, as `name(` or
# `name:`; deeper lines belong to nested types or comments. A method maps to
# its parameter count and a property, which is not callable, to Property.
proc tsInterfaceArities*(source: string): Table[string, int] =
  var inside = false
  var offset = 0
  for line in source.splitLines():
    let lineStart = offset
    offset += line.len + 1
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
    let rest = line[at .. ^1].strip(trailing = false)
    if name.len == 0 or rest.len == 0:
      continue
    if rest[0] == '(':
      result[name] = paramCount(source, lineStart + line.len - rest.len,
        angleBrackets = true)
    elif rest[0] in {':', '?'}:
      result[name] = Property

func arityDisagreements*(nimArity, tsArity: Table[string, int]): seq[string] =
  for key, nimCount in nimArity:
    if key notin tsArity:
      continue
    let tsCount = tsArity[key]
    if tsCount == Property:
      continue
    if nimCount == Unparsed:
      result.add "`" & key & "` has a Nim parameter list that did not parse"
    elif tsCount == Unparsed:
      result.add "`" & key & "` has a TypeScript parameter list that did not parse"
    elif nimCount != tsCount:
      result.add "`" & key & "` takes " & $nimCount & " parameters in Nim and " &
        $tsCount & " in " & TS_FILE

func nameDisagreements*(nimMembers, tsMembers: Table[string, int]): seq[string] =
  let nimKeys = toSeq(nimMembers.keys).toHashSet
  let tsKeys = toSeq(tsMembers.keys).toHashSet
  for key in nimKeys - tsKeys:
    result.add "`" & key & "` is installed by Nim and missing from " & TS_FILE
  for key in tsKeys - nimKeys:
    result.add "`" & key & "` is declared in " & TS_FILE &
      " and missing from the Nim install"

suite "gardenAPI member names":
  test "Nim install and TypeScript interface name the same members":
    let nimMembers = nimInstalledAritiesUnder("src")
    let tsMembers = tsInterfaceArities(readFile(TS_FILE))
    check nimMembers.len > 0
    check tsMembers.len > 0
    let problems = nameDisagreements(nimMembers, tsMembers)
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
    let problems = nameDisagreements(nimInstalledArities(nimSource),
      tsInterfaceArities(tsSource))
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
