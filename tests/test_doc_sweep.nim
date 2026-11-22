## Docs name what exists. The sweep covers docs/ (research and records aside,
## being historical), CLAUDE.md and README.md, plus the comments in src/, and
## reports file and line for each stale reference: a file:line cite, a missing
## path, a dead link, a bare file name or CamelCase identifier no file holds,
## and a comment path that resolves to nothing.

import std/[unittest, os, strutils, sequtils, sets, osproc, algorithm]

const DOC_SWEEP_TESTS_LOADED* = true

type
  Finding = object
    file: string
    line: int
    what: string

  IgnoreRule = object
    ## One `.gitignore` line, which names what the build writes.
    parts: seq[string]
    anchored, dirOnly, negated: bool

  Repo = object
    tracked: HashSet[string]
    names: HashSet[string]  ## basenames of tracked files and of literal ignore lines
    ignores: seq[IgnoreRule]
    code: string  ## every file under CODE_DIRS, concatenated

  Comment = tuple[line: int, text: string]

const
  DOC_ROOT = "docs"
  EXEMPT_DIRS = ["docs" / "research", "docs" / "records"]
  TOP_LEVEL_DOCS = ["CLAUDE.md", "README.md"]
  GENERATED_PATHS = ["web/app.js"]
  CODE_DIRS = ["src", "tools", "tests"]
  COMMENT_DIR = "src"
  CITE_EXTENSIONS = @["nim", "ts", "tsx", "wgsl", "md", "js", "json", "toml", "yaml", "yml", "sh", "bats"]
  PATH_EXTENSIONS = CITE_EXTENSIONS & @["css", "html", "txt"]

func isPathChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', '/'}

func isIdentChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

func extensionOf(span: string): string =
  span.splitFile.ext.strip(chars = {'.'})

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

func spans(line: string): seq[string] =
  ## The text between each pair of backticks.
  let parts = line.split('`')
  var i = 1
  while i < parts.len:
    result.add parts[i]
    i += 2

func backtickedPaths(line: string): seq[string] =
  ## Backtick spans that read as a repo path: a slash, no space, no
  ## placeholder or glob character, and a known extension or a trailing slash.
  for span in spans(line):
    if '/' notin span or span.anyIt(not isPathChar(it)): continue
    if span in GENERATED_PATHS: continue
    if span.startsWith("/") or span.startsWith("./") or span.startsWith("../"): continue
    if span.endsWith("/") or extensionOf(span) in PATH_EXTENSIONS:
      result.add span

func bareNames(line: string): seq[string] =
  ## Backtick spans that are a file name: no slash, a known extension.
  for span in spans(line):
    if '/' in span or span.anyIt(not isPathChar(it)): continue
    if span.splitFile.name.len > 0 and extensionOf(span) in PATH_EXTENSIONS:
      result.add span

func isCamelCase(span: string): bool =
  ## Two or more humps, so a plain capitalised word is left alone.
  span.len > 2 and span[0] in {'A'..'Z'} and span[1] in {'a'..'z', '0'..'9'} and
    span.allIt(isIdentChar(it) and it != '_') and span[2 .. ^1].anyIt(it in {'A'..'Z'})

func occursAsWord(text, word: string): bool =
  var start = 0
  while true:
    let at = text.find(word, start)
    if at < 0: return false
    let stop = at + word.len
    if (at == 0 or not isIdentChar(text[at - 1])) and
        (stop >= text.len or not isIdentChar(text[stop])):
      return true
    start = at + 1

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

iterator proseLines(content: string): tuple[n: int, line: string] =
  ## Each line outside a fenced code block, numbered from 1.
  var inFence = false
  let lines = content.split('\n')
  for n in 0 ..< lines.len:
    if lines[n].startsWith("```"):
      inFence = not inFence
      continue
    if not inFence:
      yield (n + 1, lines[n])

func globMatches(pattern, text: string): bool =
  ## `*` matches any run of characters within one path component.
  let pieces = pattern.split('*')
  if pieces.len == 1: return pattern == text
  let head = pieces[0]
  let tail = pieces[^1]
  if text.len < head.len + tail.len or not text.startsWith(head) or not text.endsWith(tail):
    return false
  var at = head.len
  let stop = text.len - tail.len
  for middle in pieces[1 ..< pieces.high]:
    let found = text.find(middle, at)
    if found < 0 or found + middle.len > stop: return false
    at = found + middle.len
  true

func parseIgnore(gitignore: string): seq[IgnoreRule] =
  for raw in gitignore.splitLines:
    var line = raw.strip()
    if line.len == 0 or line[0] == '#': continue
    var rule = IgnoreRule()
    if line[0] == '!':
      rule.negated = true
      line = line[1 .. ^1]
    if line.endsWith("/"):
      rule.dirOnly = true
      line.setLen(line.len - 1)
    if line.startsWith("/"):
      rule.anchored = true
      line = line[1 .. ^1]
    rule.anchored = rule.anchored or '/' in line
    rule.parts = line.split('/')
    result.add rule

func matches(rule: IgnoreRule, components: seq[string]): bool =
  ## `components` is a file path split on '/', the last one the file itself.
  if rule.anchored:
    if components.len < rule.parts.len: return false
    for i, part in rule.parts:
      if not globMatches(part, components[i]): return false
    return not rule.dirOnly or components.len > rule.parts.len
  let last = if rule.dirOnly: components.high - 1 else: components.high
  for i in 0 .. last:
    if globMatches(rule.parts[0], components[i]): return true

func isIgnored(rules: seq[IgnoreRule], path: string): bool =
  ## The last matching line decides, as git does.
  let components = path.split('/')
  for rule in rules:
    if rule.matches(components):
      result = not rule.negated

func newRepo(tracked: seq[string], gitignore, code: string): Repo =
  result.tracked = tracked.toHashSet
  result.ignores = parseIgnore(gitignore)
  result.code = code
  for path in tracked:
    result.names.incl path.extractFilename
  for rule in result.ignores:
    if not rule.negated and not rule.dirOnly and not rule.parts.anyIt('*' in it):
      result.names.incl rule.parts[^1]

func resolves(repo: Repo, path: string): bool =
  ## From the root or from src/, as a tracked file or build output.
  for candidate in [path, COMMENT_DIR / path]:
    if candidate in repo.tracked or repo.ignores.isIgnored(candidate):
      return true

proc loadRepo(): Repo =
  let (listing, status) = execCmdEx("git ls-files -z --cached --others --exclude-standard")
  require status == 0
  let tracked = listing.split('\0').filterIt(it.len > 0 and fileExists(it))
  var code = ""
  for path in tracked:
    if CODE_DIRS.anyIt(path.startsWith(it & "/")):
      code.add readFile(path)
      code.add '\n'
  newRepo(tracked, readFile(".gitignore"), code)

func commentTexts(source: string): seq[Comment] =
  ## Each comment line of Nim source; a `#` inside a string or character
  ## literal opens none.
  type Mode = enum
    inCode, inString, inRawString, inTriple, inLine, inBlock
  var
    mode = inCode
    line = 1
    depth = 0
    i = 0
    buffer = ""
  template flush() =
    if buffer.len > 0:
      result.add (line: line, text: buffer)
      buffer = ""
  let n = source.len
  func at(s: string, i: int, needle: string): bool =
    i + needle.len <= s.len and s.substr(i, i + needle.len - 1) == needle
  while i < n:
    let c = source[i]
    case mode
    of inCode:
      if c == '#':
        if source.at(i, "##["):
          mode = inBlock
          depth = 1
          i += 3
        elif source.at(i, "#["):
          mode = inBlock
          depth = 1
          i += 2
        else:
          mode = inLine
          inc i
      elif c == '"':
        if source.at(i, "\"\"\""):
          mode = inTriple
          i += 3
        else:
          mode = if i > 0 and isIdentChar(source[i - 1]): inRawString else: inString
          inc i
      elif c == '\'':
        if i + 1 < n and source[i + 1] == '\\':
          let close = source.find('\'', i + 3)
          i = if close < 0: n else: close + 1
        elif i + 2 < n and source[i + 2] == '\'':
          i += 3
        else:
          inc i
      else:
        if c == '\n': inc line
        inc i
    of inString:
      if c == '\\' and i + 1 < n:
        if source[i + 1] == '\n': inc line
        i += 2
      else:
        if c == '"': mode = inCode
        elif c == '\n':
          mode = inCode
          inc line
        inc i
    of inRawString:
      if c == '"' and source.at(i, "\"\""):
        i += 2
      else:
        if c == '"': mode = inCode
        elif c == '\n':
          mode = inCode
          inc line
        inc i
    of inTriple:
      if source.at(i, "\"\"\""):
        mode = inCode
        i += 3
      else:
        if c == '\n': inc line
        inc i
    of inLine:
      if c == '\n':
        flush()
        mode = inCode
        inc line
      else:
        buffer.add c
      inc i
    of inBlock:
      if source.at(i, "#["):
        inc depth
        i += 2
      elif source.at(i, "]#"):
        dec depth
        i += 2
        if depth == 0:
          flush()
          mode = inCode
      else:
        if c == '\n':
          flush()
          inc line
        else:
          buffer.add c
        inc i
  flush()

func pathTokens(text: string): seq[string] =
  ## Runs of path characters holding a slash and a known extension, bar those
  ## that start at a root or parent (a URL leaves `//host/...`).
  var i = 0
  while i < text.len:
    if not isPathChar(text[i]):
      inc i
      continue
    var j = i
    while j < text.len and isPathChar(text[j]): inc j
    let token = text[i ..< j].strip(leading = false, chars = {'.'})
    i = j
    if '/' in token and not token.startsWith("/") and not token.startsWith("./") and
        not token.startsWith("../") and extensionOf(token) in PATH_EXTENSIONS:
      result.add token

proc scanText(file, content: string): seq[Finding] =
  ## `file` is its repo-relative path; links resolve against its directory.
  for (n, line) in proseLines(content):
    for c in cites(line):
      result.add Finding(file: file, line: n, what: "file:line cite " & c)
    for p in backtickedPaths(line):
      if not (fileExists(p) or dirExists(p)):
        result.add Finding(file: file, line: n, what: "missing path " & p)
    for l in relativeLinks(line):
      let resolved = file.parentDir / l
      if not (fileExists(resolved) or dirExists(resolved)):
        result.add Finding(file: file, line: n, what: "unresolved link " & l)

func staleNames(file, content: string, repo: Repo): seq[Finding] =
  for (n, line) in proseLines(content):
    for name in bareNames(line):
      if name notin repo.names:
        result.add Finding(file: file, line: n, what: "bare file name " & name & " is no tracked or generated file")

func staleIdentifiers(file, content: string, repo: Repo): seq[Finding] =
  for (n, line) in proseLines(content):
    for span in spans(line):
      if isCamelCase(span) and not repo.code.occursAsWord(span):
        result.add Finding(file: file, line: n, what: "identifier " & span & " occurs nowhere in src, tools or tests")

func staleCommentPaths(file, source: string, repo: Repo): seq[Finding] =
  for (n, text) in commentTexts(source):
    for token in pathTokens(text):
      if not repo.resolves(token):
        result.add Finding(file: file, line: n, what: "comment path " & token & " is no tracked or generated file")

proc swept(): seq[string] =
  for p in TOP_LEVEL_DOCS: result.add p
  for p in walkDirRec(DOC_ROOT):
    if p.endsWith(".md") and not EXEMPT_DIRS.anyIt(p.startsWith(it & DirSep)):
      result.add p

proc commentFiles(): seq[string] =
  for p in walkDirRec(COMMENT_DIR):
    if p.endsWith(".nim"): result.add p
  result.sort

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

  test "a bare file name in a doc names a tracked or generated file":
    let repo = loadRepo()
    var findings: seq[Finding]
    var scanned = 0
    for f in swept():
      inc scanned
      findings.add staleNames(f, readFile(f), repo)
    checkpoint(report(findings))
    check findings.len == 0
    check scanned > 1
    check repo.names.len > 1

  test "a backticked identifier in a doc occurs in src, tools or tests":
    let repo = loadRepo()
    var findings: seq[Finding]
    var scanned = 0
    for f in swept():
      inc scanned
      findings.add staleIdentifiers(f, readFile(f), repo)
    checkpoint(report(findings))
    check findings.len == 0
    check scanned > 1
    check repo.code.len > 1

  test "a path in a src comment names a tracked or generated file":
    let repo = loadRepo()
    var findings: seq[Finding]
    var scanned = 0
    for f in commentFiles():
      inc scanned
      findings.add staleCommentPaths(f, readFile(f), repo)
    checkpoint(report(findings))
    check findings.len == 0
    check scanned > 1
    check repo.tracked.len > 1

  test "each new rule flags a stale reference and passes a good one":
    let repo = newRepo(
      @["src/a.nim", "src/control/p.nim", "docs/x.md", "tests/test_doc_sweep.nim"],
      "web/app.js\nweb/shaders/*.wgsl\ntests/test_*\n!tests/test_*.nim\n",
      "type RealThing = object\nproc realProc() = discard\n")

    let docs = "ok `a.nim` `x.md` `app.js` `Nim` `SHADERS`\n" &
      "gone `gone.nim` `RealThing` `GhostThing` `GhostThing()`\n" &
      "```\n`fenced.nim` `FencedThing`\n```\n" &
      "also `main.nim` and `real_thingy.nim` `RealThingExtra`\n"
    check staleNames("README.md", docs, repo).mapIt(it.line) == @[2, 6, 6]
    check staleIdentifiers("README.md", docs, repo).mapIt(it.line) == @[2, 6]

    let source = "let s = \"ghost/in_string.nim\" # see src/a.nim and control/p.nim\n" &
      "## web/shaders/out.wgsl, web/app.js and web/shaders/src/gone.wgsl\n" &
      "#[ block ghost/block.nim\n" &
      "   ]# let c = '#' # tests/test_gone.nim, tests/test_doc_sweep.nim.\n" &
      "# https://example.org/a/b.md and ../up/none.nim and plain words/and.\n"
    let found = staleCommentPaths("src/x.nim", source, repo)
    check found.mapIt(it.line) == @[2, 3, 4]
    check found.mapIt(it.what.split(' ')[2]) ==
      @["web/shaders/src/gone.wgsl", "ghost/block.nim", "tests/test_gone.nim"]
