# Checks on WGSL source text the bundler runs before the browser compiles it.
# A WGSL parse error invalidates the pipeline that uses it, so the frame draws
# nothing and no Nim-side signal fires; the build is the last place to catch it.

import std/strutils

func isIdentChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

func precededByFn(line: string, identStart: int): bool =
  ## Whether the identifier at identStart is a function being declared, whose
  ## `name: type` parameter pairs are valid WGSL.
  var i = identStart - 1
  while i >= 0 and line[i] in {' ', '\t'}:
    dec i
  i >= 1 and line[i] == 'n' and line[i - 1] == 'f' and
    (i - 2 < 0 or not isIdentChar(line[i - 2]))

func namedFieldConstructorLines*(code: string): seq[int] =
  ## 1-indexed lines where a struct constructor names its fields, which WGSL's
  ## positional-only constructors reject.
  ##
  ## Only a callee starting with an uppercase letter counts: every struct type
  ## here is PascalCase and every WGSL builtin is lowerCamel. A false positive
  ## blocks every build, so an ambiguous form stays unflagged.
  var lineNumber = 0
  for line in code.splitLines:
    inc lineNumber
    if line.strip.startsWith("//"):
      continue
    for i in 0 ..< line.len:
      if line[i] != '(':
        continue

      var identEnd = i - 1
      while identEnd >= 0 and line[identEnd] in {' ', '\t'}:
        dec identEnd
      var identStart = identEnd
      while identStart >= 0 and isIdentChar(line[identStart]):
        dec identStart
      inc identStart
      if identStart > identEnd or line[identStart] notin {'A'..'Z'}:
        continue
      if precededByFn(line, identStart):
        continue

      var argStart = i + 1
      while argStart < line.len and line[argStart] in {' ', '\t'}:
        inc argStart
      var argEnd = argStart
      while argEnd < line.len and isIdentChar(line[argEnd]):
        inc argEnd
      if argEnd == argStart:
        continue
      var colon = argEnd
      while colon < line.len and line[colon] in {' ', '\t'}:
        inc colon
      if colon < line.len and line[colon] == ':':
        result.add(lineNumber)
        break
