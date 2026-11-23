# A gate over the test suite itself: a test block that reads the filesystem must assert something beyond a comparison to zero, or an emptied subject reads like coverage.

import std/[unittest, os, strutils, sequtils]

const META_VACUITY_TESTS_LOADED* = true

const
  TestSourceDir = "tests"
  FilesystemReaders = ["readFile", "walkFiles", "walkDirRec", ".lines",
                       "nimFilesUnder", "readOnce", "loadRepo(", "swept()"]
    ## Reading any of these makes the subject external, so it can be empty for
    ## reasons no line of the test states. `.lines` carries its dot because the
    ## bare word is a substring of `namedFieldConstructorLines` and every other
    ## identifier ending in it.
  AssertionOpeners = ["check ", "require ", "check(", "require(", "sweepClean("]

type TestBlock = object
  file: string
  name: string
  body: seq[string]

func quotedName(line: string): string =
  let opening = line.find('"')
  let closing = line.rfind('"')
  if closing > opening: line[opening + 1 ..< closing] else: ""

proc testBlocks(path: string): seq[TestBlock] =
  ## A block runs from its `test` line to the next `test` or `suite`, which
  ## over-reads a `test` nested in a helper proc; an over-read block can only
  ## add assertions, so the error leans toward passing a real offender.
  var current = TestBlock(file: path)
  var open = false
  for line in path.lines:
    let stripped = line.strip()
    let opensTest = stripped.startsWith("test \"")
    if opensTest or stripped.startsWith("suite \""):
      if open:
        result.add current
      open = opensTest
      current = TestBlock(file: path, name: if opensTest: quotedName(stripped) else: "")
      continue
    if open and not stripped.startsWith("#"):
      current.body.add stripped
  if open:
    result.add current

func readsFilesystem(blk: TestBlock): bool =
  for line in blk.body:
    for reader in FilesystemReaders:
      if reader in line:
        return true

func assertions(blk: TestBlock): seq[string] =
  for line in blk.body:
    for opener in AssertionOpeners:
      if line.startsWith(opener):
        result.add line
        break

func comparesToZero(assertion: string): bool =
  ## A test block that reads the filesystem must assert something beyond a
  ## comparison to zero: a count guard (`check swept > 0`), a set equality or an
  ## expected value. Where the positive assertion is a set equality, which
  ## source text cannot show non-vacuous, write the count guard alongside it.
  assertion.endsWith("== 0") or ".len == 0" in assertion

suite "No Test Sweeps A Subject That Can Be Empty":
  test "every filesystem-reading test asserts something beyond an absence":
    var swept = 0
    var sweeps = 0
    var offenders: seq[string]
    for path in walkFiles(TestSourceDir / "*.nim"):
      inc swept
      for blk in testBlocks(path):
        if not blk.readsFilesystem:
          continue
        inc sweeps
        let checks = blk.assertions
        # An empty `checks` flags too: a block that reads a file and asserts
        # nothing recognisable is the same defect. Every assertion here opens
        # with one of AssertionOpeners on its own line, so an empty list means
        # no assertion.
        if checks.allIt(it.comparesToZero):
          offenders.add(blk.file.extractFilename & ": \"" & blk.name &
            "\" asserts only " & checks.join(" / "))

    for offender in offenders:
      checkpoint(offender)
    check offenders.len == 0

    check swept > 0
    check sweeps > 0

suite "Every Test Module Declares Itself":
  test "every test module opens with a header and exports its loaded marker":
    var swept = 0
    var offenders: seq[string]
    for path in walkFiles(TestSourceDir / "test_*.nim"):
      let name = path.extractFilename
      if name == "test_all.nim":
        continue
      inc swept
      let lines = toSeq(path.lines)
      if lines.len == 0 or not lines[0].startsWith("#"):
        offenders.add(name & ": first line is not a # header comment")
      if not lines.anyIt(it.startsWith("const ") and
          "_TESTS_LOADED* = true" in it):
        offenders.add(name & ": no exported <NAME>_TESTS_LOADED marker")

    for offender in offenders:
      checkpoint(offender)
    check offenders.len == 0
    check swept > 0
