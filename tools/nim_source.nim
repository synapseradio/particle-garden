# Reads Nim source for the bundler and the source-sweeping tests: comments
# told from code, the modules a file imports, and the sorted file walk.

import std/[algorithm, os, strutils]

type
  Comment* = tuple[line: int, text: string]

  NimScan = object
    code: string  ## the source with each comment blanked, newlines kept
    comments: seq[Comment]

func scanNim(source: string): NimScan =
  ## Splits `source` into code and comment lines; a `#` inside a string or
  ## character literal opens no comment.
  type Mode = enum
    inCode, inString, inRawString, inTriple, inLine, inBlock
  var
    mode = inCode
    line = 1
    depth = 0
    i = 0
    buffer = ""
  result.code = source
  template flush() =
    if buffer.len > 0:
      result.comments.add (line: line, text: buffer)
      buffer = ""
  template blank(first, last: int) =
    for k in first .. last:
      if source[k] != '\n': result.code[k] = ' '
  let n = source.len
  while i < n:
    let c = source[i]
    case mode
    of inCode:
      if c == '#':
        if source.continuesWith("##[", i):
          blank(i, i + 2)
          mode = inBlock
          depth = 1
          i += 3
        elif source.continuesWith("#[", i):
          blank(i, i + 1)
          mode = inBlock
          depth = 1
          i += 2
        else:
          blank(i, i)
          mode = inLine
          inc i
      elif c == '"':
        if source.continuesWith("\"\"\"", i):
          mode = inTriple
          i += 3
        else:
          mode = if i > 0 and source[i - 1] in IdentChars: inRawString else: inString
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
      if c == '"' and source.continuesWith("\"\"", i):
        i += 2
      else:
        if c == '"': mode = inCode
        elif c == '\n':
          mode = inCode
          inc line
        inc i
    of inTriple:
      if source.continuesWith("\"\"\"", i):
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
        blank(i, i)
      inc i
    of inBlock:
      if source.continuesWith("#[", i):
        blank(i, i + 1)
        inc depth
        i += 2
      elif source.continuesWith("]#", i):
        blank(i, i + 1)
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
          blank(i, i)
        inc i
  flush()

func commentTexts*(source: string): seq[Comment] =
  ## Each comment line of Nim source, numbered from 1, without its opener.
  scanNim(source).comments

func codeOf*(source: string): string =
  ## `source` with every comment blanked and every line break kept.
  scanNim(source).code

func topLevelItems(statement: string): seq[string] =
  ## Comma-separated items outside brackets.
  var depth = 0
  var item = ""
  for ch in statement:
    case ch
    of '[':
      inc depth
      item.add ch
    of ']':
      dec depth
      item.add ch
    of ',':
      if depth == 0:
        result.add item.strip()
        item = ""
      else:
        item.add ch
    else:
      item.add ch
  if item.strip().len > 0:
    result.add item.strip()

func modulesOfStatement(statement: string): seq[string] =
  ## Module paths named by one `import`, `from` or `include` statement, with
  ## `prefix/[a, b]` groups expanded.
  var body: string
  if statement.startsWith("from "):
    body = statement["from ".len .. ^1].split(" import")[0]
  elif statement.startsWith("import "):
    body = statement["import ".len .. ^1]
  elif statement.startsWith("include "):
    body = statement["include ".len .. ^1]
  else:
    return
  for item in topLevelItems(body.split(" except ")[0]):
    let bare = item.split(" as ")[0].strip()
    let open = bare.find("/[")
    if open >= 0:
      let prefix = bare[0 ..< open]
      for inner in topLevelItems(bare[open + 2 ..< bare.rfind(']')]):
        result.add prefix & "/" & inner
    else:
      result.add bare

func importedModules*(source: string): seq[string] =
  ## Every module `source` imports, includes or imports `from`, continuation
  ## lines joined and comments ignored. A name is not resolved to a file.
  let lines = codeOf(source).splitLines()
  var i = 0
  while i < lines.len:
    var text = lines[i].strip()
    inc i
    if not (text.startsWith("import ") or text.startsWith("from ") or
        text.startsWith("include ")):
      continue
    while i < lines.len and (text.endsWith(",") or text.endsWith(" import") or
        text.count('[') > text.count(']')):
      text.add " " & lines[i].strip()
      inc i
    result.add modulesOfStatement(text)

proc nimFilesUnder*(root: string): seq[string] =
  ## Every `.nim` file below `root`, sorted.
  for path in walkDirRec(root):
    if path.endsWith(".nim"):
      result.add path
  result.sort()
