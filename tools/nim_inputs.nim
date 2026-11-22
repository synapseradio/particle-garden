# Derives the Nim files whose edit changes bundled shader text: the import
# closure of the bundler, which reads constants and rows from them.

import std/[os, sets]
import nim_source

const BundlerRoot = "tools/wgsl_bundle.nim"

proc bundlerNimInputs*(repoRoot: string): seq[string] =
  ## Paths relative to `repoRoot`, in discovery order. Imports that resolve to
  ## no file under tools/ or src/ (the standard library, nimble packages) are
  ## skipped. Too wide a read costs a spurious rebuild; too narrow lets a stale
  ## bundle pass.
  var seen = initHashSet[string]()
  var pending = @[BundlerRoot]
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
