# The justfile and particle_garden.nimble carry the same compiler flags; a flag in one alone is fatal through one entry point and silent through the other.

import std/[unittest, strutils, algorithm]

const BUILD_FLAGS_TESTS_LOADED* = true

const
  Justfile = "justfile"
  Nimblefile = "particle_garden.nimble"

func flagTokens(text: string): seq[string] =
  ## Sorted: neither file's order is meaningful to `nim`.
  for token in text.split({' ', '"'}):
    if token.startsWith("--") or token.startsWith("-d:"):
      result.add token
  result.sort()

proc flagsOnLinesContaining(path: string; needles: openArray[string]): seq[string] =
  for line in readFile(path).splitLines():
    for needle in needles:
      if needle in line:
        result.add flagTokens(line)
        break
  result.sort()

suite "The Two Build Entry Points Compile With The Same Flags":
  test "the justfile and the nimble file agree on the quality flags":
    # The justfile holds them on one line; the nimble file splits them across
    # styleFlags and warningFlags.
    let fromJust = flagsOnLinesContaining(Justfile, ["quality_flags :="])
    let fromNimble = flagsOnLinesContaining(Nimblefile,
      ["const styleFlags", "const warningFlags"])

    if fromJust != fromNimble:
      for flag in fromJust:
        if flag notin fromNimble:
          checkpoint(Justfile & " has " & flag & ", " & Nimblefile & " does not")
      for flag in fromNimble:
        if flag notin fromJust:
          checkpoint(Nimblefile & " has " & flag & ", " & Justfile & " does not")
    check fromJust == fromNimble

    # A wrong working directory or a rename would compare two empty lists.
    check fromJust.len > 0

  test "the justfile and the nimble file agree on the release flags":
    # Read from the defining lines, since the recipes interpolate.
    let fromJust = flagsOnLinesContaining(Justfile,
      ["js_flags :=", "native_flags :="])
    let fromNimble = flagsOnLinesContaining(Nimblefile,
      ["const jsFlags", "const nativeFlags"])

    if fromJust != fromNimble:
      checkpoint(Justfile & ": " & fromJust.join(" "))
      checkpoint(Nimblefile & ": " & fromNimble.join(" "))
    check fromJust == fromNimble
    check fromJust.len > 0

  test "the justfile and the nimble file agree on the Windows static flags":
    let fromJust = flagsOnLinesContaining(Justfile, ["windows_static_flags :="])
    let fromNimble = flagsOnLinesContaining(Nimblefile,
      ["const windowsStaticFlags"])

    if fromJust != fromNimble:
      checkpoint(Justfile & ": " & fromJust.join(" "))
      checkpoint(Nimblefile & ": " & fromNimble.join(" "))
    check fromJust == fromNimble
    check fromJust.len > 0
