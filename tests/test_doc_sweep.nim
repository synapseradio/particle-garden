## Docs name what exists. The sweep covers docs/ (research and records aside,
## being historical), CLAUDE.md and README.md, plus the comments in src/, and
## reports file and line for each stale reference: a file:line cite, a missing
## path, a dead link, a bare file name or CamelCase identifier no file holds,
## a comment path that resolves to nothing, and a ledger entry a doc restates.

import std/[unittest, os, strutils, sequtils, sets, tables, osproc, algorithm]
import ../tools/nim_source
import ../src/agreements
import ../src/guarantees

const DOC_SWEEP_TESTS_LOADED* = true

type
  Finding = object
    file: string
    line: int
    what: string

  Repo = ref object
    tracked: HashSet[string]
    dirs: HashSet[string]  ## every directory above a tracked file
    names: HashSet[string]  ## basenames of tracked files
    words: HashSet[string]  ## identifier words of every file under CODE_DIRS
    ignored: Table[string, bool]  ## git's answers, asked once per path

const
  DOC_ROOT = "docs"
  EXEMPT_DIRS = ["docs" / "research", "docs" / "records"]
  TOP_LEVEL_DOCS = ["CLAUDE.md", "README.md"]
  CODE_DIRS = ["src", "tools", "tests"]
  COMMENT_DIR = "src"
  CITE_EXTENSIONS = @["nim", "ts", "tsx", "wgsl", "md", "js", "json", "toml", "yaml", "yml", "sh", "bats"]
  PATH_EXTENSIONS = CITE_EXTENSIONS & @["css", "html", "txt"]

func isPathChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', '/'}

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

func startsAtRoot(path: string): bool =
  path.startsWith("/") or path.startsWith("./") or path.startsWith("../")

func readsAsFile(span: string, slashed: bool): bool =
  ## A backtick span that reads as a repo path (`slashed`: a slash, and a
  ## known extension or a trailing slash) or as a bare file name (no slash, a
  ## known extension). A placeholder or glob character rules it out.
  ('/' in span) == slashed and span.allIt(isPathChar(it)) and
    not span.startsAtRoot and
    (extensionOf(span) in PATH_EXTENSIONS or (slashed and span.endsWith("/")))

func isCamelCase(span: string): bool =
  ## Two or more humps, so a plain capitalised word is left alone.
  span.len > 2 and span[0] in {'A'..'Z'} and span[1] in {'a'..'z', '0'..'9'} and
    span.allIt(it in IdentChars and it != '_') and span[2 .. ^1].anyIt(it in {'A'..'Z'})

func identifierWords(text: string): HashSet[string] =
  var i = 0
  while i < text.len:
    if text[i] notin IdentChars:
      inc i
      continue
    var j = i
    while j < text.len and text[j] in IdentChars: inc j
    result.incl text[i ..< j]
    i = j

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

proc readOnce(path: string): string =
  var contents {.global.}: Table[string, string]
  if path notin contents:
    contents[path] = readFile(path)
  contents[path]

proc newRepo(tracked: seq[string], code: string): Repo =
  result = Repo(tracked: tracked.toHashSet, words: identifierWords(code))
  for path in tracked:
    result.names.incl path.extractFilename
    var dir = path.parentDir
    while dir.len > 0:
      result.dirs.incl dir
      dir = dir.parentDir

proc anyIgnored(repo: Repo, candidates: seq[string]): bool =
  ## Asks git once for the paths not yet asked. Git answers for a path that
  ## does not exist, so a build output counts before the build runs.
  let unasked = candidates.filterIt(it notin repo.ignored).deduplicate
  # A path that leaves the repository makes git fail rather than answer.
  let askable = unasked.filterIt(".." notin it)
  if askable.len > 0:
    let (answer, status) = execCmdEx("git check-ignore --stdin -z",
      options = {poUsePath}, input = askable.join("\0") & "\0")
    # Exit 1 means nothing was ignored.
    require status in [0, 1]
    let hits = answer.split('\0').toHashSet
    for path in unasked:
      repo.ignored[path] = path in hits
  candidates.anyIt(repo.ignored[it])

proc resolves(repo: Repo, path: string): bool =
  ## From the root or from src/, as a tracked file or directory or as build output.
  let candidates = @[path, COMMENT_DIR / path]
  for candidate in candidates:
    let bare = candidate.strip(leading = false, chars = {'/'})
    if bare in repo.tracked or bare in repo.dirs:
      return true
  repo.anyIgnored(candidates)

proc hasFileNamed(repo: Repo, name: string): bool =
  ## A tracked file, or a build output in a directory that holds tracked files.
  name in repo.names or repo.anyIgnored(name & repo.dirs.toSeq.mapIt(it / name))

proc loadRepo(): Repo =
  var repo {.global.}: Repo
  if repo.isNil:
    let (listing, status) = execCmdEx("git ls-files -z --cached --others --exclude-standard")
    require status == 0
    let tracked = listing.split('\0').filterIt(it.len > 0 and fileExists(it))
    var code = ""
    for path in tracked:
      if CODE_DIRS.anyIt(path.startsWith(it & "/")):
        code.add readOnce(path)
        code.add '\n'
    repo = newRepo(tracked, code)
  repo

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
    if '/' in token and not token.startsAtRoot and
        extensionOf(token) in PATH_EXTENSIONS:
      result.add token

proc scanText(file, content: string, repo: Repo): seq[Finding] =
  ## `file` is its repo-relative path; links resolve against its directory.
  for (n, line) in proseLines(content):
    for c in cites(line):
      result.add Finding(file: file, line: n, what: "file:line cite " & c)
    for span in spans(line):
      if span.readsAsFile(slashed = true) and not repo.resolves(span):
        result.add Finding(file: file, line: n, what: "missing path " & span)
    for l in relativeLinks(line):
      let resolved = file.parentDir / l
      if not (fileExists(resolved) or dirExists(resolved)):
        result.add Finding(file: file, line: n, what: "unresolved link " & l)

proc staleSpans(file, content: string,
    verdict: proc (span: string): string {.closure.}): seq[Finding] =
  ## One finding per backtick span the verdict describes; "" passes a span.
  for (n, line) in proseLines(content):
    for span in spans(line):
      let what = verdict(span)
      if what.len > 0:
        result.add Finding(file: file, line: n, what: what)

proc staleNames(file, content: string, repo: Repo): seq[Finding] =
  staleSpans(file, content) do (span: string) -> string:
    if span.readsAsFile(slashed = false) and not repo.hasFileNamed(span):
      "bare file name " & span & " is no tracked or generated file"
    else:
      ""

proc staleIdentifiers(file, content: string, repo: Repo): seq[Finding] =
  staleSpans(file, content) do (span: string) -> string:
    if isCamelCase(span) and span notin repo.words:
      "identifier " & span & " occurs nowhere in src, tools or tests"
    else:
      ""

proc staleCommentPaths(file, source: string, repo: Repo): seq[Finding] =
  for (n, text) in commentTexts(source):
    for token in pathTokens(text):
      if not repo.resolves(token):
        result.add Finding(file: file, line: n, what: "comment path " & token & " is no tracked or generated file")

const
  RESTATEMENT_WORDS = 5
    ## The shortest run of an entry's words a doc may not repeat. A run of
    ## four already matches phrases docs share with statements as vocabulary,
    ## such as "by a shader source".
  KEY_CHARS = {'a'..'z', 'A'..'Z', '0'..'9', '-', '_'}

type LedgerEntry = object
  key: string  ## a key, or a home's fact
  words: seq[string]  ## its statement, or a home's fact, as normalWords

func normalWords(text: string): seq[string] =
  ## Lowercased runs of letters and digits; markup and punctuation separate them.
  var word = ""
  for c in text & ' ':
    if c in {'a'..'z', 'A'..'Z', '0'..'9'}:
      word.add c.toLowerAscii
    elif word.len > 0:
      result.add word
      word = ""

func ledgerKeys(): seq[string] =
  for entry in AGREEMENTS: result.add entry.key
  for entry in GUARANTEES: result.add entry.key

func ledgerEntries(): seq[LedgerEntry] =
  ## A home has no statement; its fact is both its key and its text.
  for entry in AGREEMENTS:
    result.add LedgerEntry(key: entry.key, words: normalWords(entry.statement))
  for entry in GUARANTEES:
    result.add LedgerEntry(key: entry.key, words: normalWords(entry.statement))
  for entry in HOMES:
    result.add LedgerEntry(key: entry.fact, words: normalWords(entry.fact))

func namesKey(line, key: string): bool =
  ## `key` as a whole token, in any case.
  let hay = line.toLowerAscii
  let needle = key.toLowerAscii
  var start = 0
  while true:
    let idx = hay.find(needle, start)
    if idx < 0: return false
    let after = idx + needle.len
    if (idx == 0 or hay[idx - 1] notin KEY_CHARS) and
        (after >= hay.len or hay[after] notin KEY_CHARS):
      return true
    start = idx + 1

proc ledgerRestatements(file, content: string; keys: seq[string];
    entries: seq[LedgerEntry]): seq[Finding] =
  ## Each line naming a key, and each line where RESTATEMENT_WORDS consecutive
  ## words of an entry start, the run free to wrap. An entry shorter than the
  ## run is never matched.
  var words: seq[string]
  var lineOf: seq[int]
  let lines = content.split('\n')
  for n, line in lines:
    for key in keys:
      if line.namesKey(key):
        result.add Finding(file: file, line: n + 1, what: "names ledger key `" & key & "`")
    for word in normalWords(line):
      words.add word
      lineOf.add n + 1
  var runStarts: Table[string, seq[int]]
  for i in 0 .. words.len - RESTATEMENT_WORDS:
    runStarts.mgetOrPut(words[i ..< i + RESTATEMENT_WORDS].join(" "), @[]).add lineOf[i]
  for entry in entries:
    var flagged: HashSet[int]
    for i in 0 .. entry.words.len - RESTATEMENT_WORDS:
      let run = entry.words[i ..< i + RESTATEMENT_WORDS].join(" ")
      for n in runStarts.getOrDefault(run):
        if n notin flagged:
          flagged.incl n
          result.add Finding(file: file, line: n,
            what: "restates `" & entry.key & "`: " & run)
  result.sort(proc (a, b: Finding): int = cmp(a.line, b.line))

proc swept(): seq[string] =
  for p in TOP_LEVEL_DOCS: result.add p
  for p in walkDirRec(DOC_ROOT):
    if p.endsWith(".md") and not EXEMPT_DIRS.anyIt(p.startsWith(it & DirSep)):
      result.add p

proc report(fs: seq[Finding]): string =
  fs.mapIt(it.file & ":" & $it.line & " " & it.what).join("\n")

template sweepClean(files: seq[string], scan: untyped) =
  ## Runs `scan`, an expression over `path` and `content`, on every file and
  ## expects no finding; more than one file must have been read.
  var findings: seq[Finding]
  var scanned = 0
  for path {.inject.} in files:
    inc scanned
    let content {.inject.} = readOnce(path)
    findings.add scan
  checkpoint(report(findings))
  check findings.len == 0
  check scanned > 1

suite "Docs Name Files That Exist":
  test "the sweep reads the docs it claims to":
    let files = swept()
    check "CLAUDE.md" in files
    check ("docs" / "enforcement.md") in files
    check ("docs" / "research" / "README.md") notin files

  test "no doc carries a file:line cite, a missing path, or a dead link":
    let repo = loadRepo()
    sweepClean(swept(), scanText(path, content, repo))

  test "each kind of stale reference is flagged with its line":
    let sample = "ok\nsee `src/nowhere/x.nim` here\nand src/a.nim:42\n" &
      "[l](docs/missing.md) and [e](https://x.org/a.md)\n" &
      "```\n`src/inside/fence.nim`\n```\n"
    let fs = scanText("README.md", sample, loadRepo())
    check fs.mapIt(it.line) == @[2, 3, 4]

  test "a bare file name in a doc names a tracked or generated file":
    let repo = loadRepo()
    sweepClean(swept(), staleNames(path, content, repo))
    check repo.names.len > 1

  test "a backticked identifier in a doc occurs in src, tools or tests":
    let repo = loadRepo()
    sweepClean(swept(), staleIdentifiers(path, content, repo))
    check repo.words.len > 1

  test "a path in a src comment names a tracked or generated file":
    let repo = loadRepo()
    sweepClean(nimFilesUnder(COMMENT_DIR), staleCommentPaths(path, content, repo))
    check repo.tracked.len > 1

  test "each new rule flags a stale reference and passes a good one":
    let repo = newRepo(
      @["src/a.nim", "src/control/p.nim", "docs/x.md", "tests/test_doc_sweep.nim",
        "web/index.html"],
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

suite "Docs Point At The Ledger":
  test "a doc names no ledger key and restates no ledger entry":
    let keys = ledgerKeys()
    let entries = ledgerEntries()
    check keys.len > 1
    check entries.countIt(it.words.len >= RESTATEMENT_WORDS) > 1
    sweepClean(swept(), ledgerRestatements(path, content, keys, entries))

  test "a ledger key or a restated entry is flagged with its line":
    let entries = @[
      LedgerEntry(key: "fact-stated", words: normalWords("every word of this statement holds a fact")),
      LedgerEntry(key: "shader sources", words: normalWords("shader sources"))]
    let doc = "ok the-keyring, pre-the-key and the_key\n" &
      "names The-Key here\n" &
      "Every word of\nthis `statement` holds\n" &
      "shader sources, and a run of four: of this statement holds\n"
    let found = ledgerRestatements("README.md", doc, @["the-key"], entries)
    check found.mapIt(it.line) == @[2, 3]
    check found.mapIt(it.what.split(' ')[^1]) == @["`the-key`", "statement"]
