# Derives the Nim files whose edit changes bundled shader text: the import
# closure under src/ of the modules the bundler reads constants and rows from.

import std/[os, strutils, sets]

const Roots = [
  "src/gpu/shader_config.nim",
  "src/gpu/gpu_passes.nim",
  "src/gpu/gpu_types.nim",
  "src/core/memory_layout.nim",
]

proc importedModules(source: string): seq[string] =
  ## Module paths named by `import` and `from ... import` statements, with
  ## `prefix/[a, b]` groups expanded and continuation lines joined. Too wide a
  ## read costs a spurious rebuild; too narrow lets a stale bundle pass.
  var statement = ""
  var open = false
  for raw in source.splitLines:
    let line = raw.split('#')[0].strip
    if not open:
      if not (line.startsWith("import ") or line.startsWith("from ")):
        continue
      statement = line
    else:
      statement &= " " & line
    open = line.endsWith(",") or line.count('[') > line.count(']') or
      statement.count('[') > statement.count(']')
    if open:
      continue
    var body = statement
    if body.startsWith("from "):
      body = body[5 .. ^1].split(" import ")[0]
    else:
      body = body[7 .. ^1].split(" except ")[0]
    var depth = 0
    var token = ""
    var tokens: seq[string]
    for c in body:
      if c == '[':
        inc depth
      elif c == ']':
        dec depth
      if c == ',' and depth == 0:
        tokens.add token
        token = ""
      else:
        token.add c
    tokens.add token
    for t in tokens:
      let item = t.strip.split(" as ")[0].strip
      let group = item.find("/[")
      if group >= 0:
        let prefix = item[0 .. group]
        for name in item[group + 2 .. ^1].strip(chars = {']'}).split(','):
          result.add prefix & name.strip
      elif item.len > 0:
        result.add item

proc bundlerNimInputs*(repoRoot: string): seq[string] =
  ## Paths relative to `repoRoot`, in discovery order. Imports that resolve to
  ## no file under src/ (the standard library, nimble packages) are skipped.
  var seen = initHashSet[string]()
  var pending = @Roots
  while pending.len > 0:
    let path = pending.pop
    if path in seen or not fileExists(repoRoot / path):
      continue
    seen.incl path
    result.add path
    let dir = path.parentDir
    for module in importedModules(readFile(repoRoot / path)):
      let local = normalizedPath(dir / module & ".nim")
      let flat = normalizedPath("src" / module & ".nim")
      if fileExists(repoRoot / local):
        pending.add local
      elif fileExists(repoRoot / flat):
        pending.add flat
