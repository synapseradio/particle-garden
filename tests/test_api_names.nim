# The member names of window.gardenAPI agree between the Nim side that
# installs them and the TypeScript interface the panel calls through.

import std/[os, sets, strutils, unittest]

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
