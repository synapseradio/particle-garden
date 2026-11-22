## Docs name files that exist. The sweep covers docs/ (research and records
## aside, being historical), CLAUDE.md and README.md, and reports file and line
## for each stale reference.

import std/[unittest, os, strutils, sequtils]

const DOC_SWEEP_TESTS_LOADED* = true

type Finding = object
  file: string
  line: int
  what: string

const
  DOC_ROOT = "docs"
  EXEMPT_DIRS = ["docs" / "research", "docs" / "records"]
  TOP_LEVEL_DOCS = ["CLAUDE.md", "README.md"]
  GENERATED_PATHS = ["web/app.js"]
  CITE_EXTENSIONS = @["nim", "ts", "tsx", "wgsl", "md", "js", "json", "toml", "yaml", "yml", "sh", "bats"]
  PATH_EXTENSIONS = CITE_EXTENSIONS & @["css", "html", "txt"]

func isPathChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', '/'}

func cites(line: string): seq[string] =
  ## A `name.ext:digits` token, the `file:line` form.
  for ext in CITE_EXTENSIONS:
    var start = 0
    let needle = "." & ext & ":"
    while true:
      let idx = line.find(needle, start)
      if idx < 0: break
      let digitsAt = idx + needle.len
      if digitsAt < line.len and line[digitsAt] in {'0'..'9'}:
        result.add line[max(0, idx - 20) .. digitsAt]
      start = idx + 1

func backtickedPaths(line: string): seq[string] =
  ## Backtick spans that read as a repo path: a slash, no space, no
  ## placeholder or glob character, and a known extension or a trailing slash.
  var parts = line.split('`')
  var i = 1
  while i < parts.len:
    let span = parts[i]
    i += 2
    if '/' notin span or span.anyIt(not isPathChar(it)): continue
    if span in GENERATED_PATHS: continue
    if span.startsWith("/") or span.startsWith("./") or span.startsWith("../"): continue
    let ext = span.splitFile.ext.strip(chars = {'.'})
    if span.endsWith("/") or ext in PATH_EXTENSIONS:
      result.add span

func relativeLinks(line: string): seq[string] =
  var start = 0
  while true:
    let idx = line.find("](", start)
    if idx < 0: break
    let close = line.find(')', idx)
    if close < 0: break
    var target = line[idx + 2 ..< close]
    start = close
    let hash = target.find('#')
    if hash >= 0: target = target[0 ..< hash]
    if target.len == 0 or "://" in target or target.startsWith("mailto:"): continue
    result.add target

proc scanText(file, content: string): seq[Finding] =
  ## `file` is its repo-relative path; links resolve against its directory.
  var inFence = false
  let lines = content.split('\n')
  for n in 0 ..< lines.len:
    let line = lines[n]
    if line.startsWith("```"):
      inFence = not inFence
      continue
    if inFence: continue
    for c in cites(line):
      result.add Finding(file: file, line: n + 1, what: "file:line cite " & c)
    for p in backtickedPaths(line):
      if not (fileExists(p) or dirExists(p)):
        result.add Finding(file: file, line: n + 1, what: "missing path " & p)
    for l in relativeLinks(line):
      let resolved = file.parentDir / l
      if not (fileExists(resolved) or dirExists(resolved)):
        result.add Finding(file: file, line: n + 1, what: "unresolved link " & l)

proc swept(): seq[string] =
  for p in TOP_LEVEL_DOCS: result.add p
  for p in walkDirRec(DOC_ROOT):
    if p.endsWith(".md") and not EXEMPT_DIRS.anyIt(p.startsWith(it & DirSep)):
      result.add p

proc report(fs: seq[Finding]): string =
  fs.mapIt(it.file & ":" & $it.line & " " & it.what).join("\n")

suite "Docs Name Files That Exist":
  test "the sweep reads the docs it claims to":
    let files = swept()
    check "CLAUDE.md" in files
    check ("docs" / "enforcement.md") in files
    check ("docs" / "research" / "README.md") notin files

  test "no doc carries a file:line cite, a missing path, or a dead link":
    var findings: seq[Finding]
    var scanned = 0
    for f in swept():
      inc scanned
      findings.add scanText(f, readFile(f))
    checkpoint(report(findings))
    check findings.len == 0
    check scanned > 1

  test "each kind of stale reference is flagged with its line":
    let sample = "ok\nsee `src/nowhere/x.nim` here\nand src/a.nim:42\n" &
      "[l](docs/missing.md) and [e](https://x.org/a.md)\n" &
      "```\n`src/inside/fence.nim`\n```\n"
    let fs = scanText("README.md", sample)
    check fs.mapIt(it.line) == @[2, 3, 4]
