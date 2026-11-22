# Every late-bound proc variable canvas_input declares has its wiring line in app.nim.

import std/[os, strutils, unittest]

const LATE_BINDING_TESTS_LOADED* = true

const
  CanvasInput = "src" / "runtime" / "canvas_input.nim"
  AppFile = "src" / "app.nim"

func lateBoundVars(source: string): seq[string] =
  ## Names of the exported proc-typed variables initialised to nil, which
  ## stay nil until another module assigns them.
  for line in source.splitLines():
    if line.startsWith("var ") and ": proc" in line and
        line.endsWith("= nil") and '*' in line:
      result.add line["var ".len ..< line.find('*')]

func setterOf(source, name: string): string =
  ## The proc whose body assigns `name`, or "" when none does.
  var current = ""
  for line in source.splitLines():
    if line.startsWith("proc "):
      current = line["proc ".len .. ^1].split({'*', '(', '['})[0]
    elif line.startsWith("  " & name & " = "):
      return current

func isWired(appSource, name, setter: string): bool =
  ## Whether a non-comment line of app.nim assigns `name` directly or calls
  ## its setter.
  for line in appSource.splitLines():
    let code = line.strip()
    if code.startsWith("#"):
      continue
    if code.startsWith("canvas_input." & name & " = ") or
        (setter.len > 0 and code.startsWith("canvas_input." & setter & "(")):
      return true

func unwired(canvasSource, appSource: string): seq[string] =
  for name in lateBoundVars(canvasSource):
    if not isWired(appSource, name, setterOf(canvasSource, name)):
      result.add name

suite "Late-Bound Procs Are Wired":
  test "every late-bound proc canvas_input declares is wired in app.nim":
    let canvasSource = readFile(CanvasInput)
    let declared = lateBoundVars(canvasSource)
    # The scan owes what it demands: the callbacks and the camera hooks are
    # found, so an empty result cannot pass for a clean one.
    check declared.len >= 5
    for name in unwired(canvasSource, readFile(AppFile)):
      checkpoint(name & " is declared in canvas_input.nim and never wired in app.nim")
      fail()

  test "a late-bound proc with no wiring line is reported":
    let canvasSource = "var onThing*: proc() = nil\n\n" &
      "proc setThingCallback*(callback: proc()) =\n  onThing = callback\n"
    check unwired(canvasSource, "canvas_input.setOtherCallback(go)\n") == @["onThing"]
    check unwired(canvasSource, "  canvas_input.setThingCallback(go)\n").len == 0
    check unwired(canvasSource, "  # canvas_input.setThingCallback(go)\n") == @["onThing"]
