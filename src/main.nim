# Serves the app on port 8089 with the Cross-Origin-Opener-Policy and
# Cross-Origin-Embedder-Policy headers SharedArrayBuffer needs, and opens a
# native WebUI window onto that address; --serve runs the server alone until
# killed.

import webui
import std/[os, asynchttpserver, asyncdispatch, net, strutils, tables]

const ServerPort = 8089

const MimeTypes = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript",
  ".css": "text/css; charset=utf-8",
}.toTable

const StaticFiles = {
  "/index.html": staticRead("../web/index.html"),
  "/app.js": staticRead("../web/app.js"),
  # The Solid panel bundle from web-ui/build.ts is not checked in: staticRead is a
  # compile-time readFile, so a missing file fails the build rather than shipping
  # a stale UI.
  "/ui-bundle.js": staticRead("../web/ui-bundle.js"),
  "/ui-bundle.css": staticRead("../web/ui-bundle.css"),
}.toTable

proc getMimeType(path: string): string =
  for ext, mime in MimeTypes:
    if path.endsWith(ext):
      return mime
  return "text/plain"

proc startCrossOriginIsolatedServer(): Future[void] {.async.} =
  var server = newAsyncHttpServer()

  proc handler(req: Request) {.async.} =
    echo "[DEBUG] Request: ", req.reqMethod, " ", req.url.path

    let path = if req.url.path == "/": "/index.html" else: req.url.path

    if StaticFiles.hasKey(path):
      let content = StaticFiles[path]
      let headers = newHttpHeaders([
        ("Content-Type", getMimeType(path)),
        ("Cross-Origin-Opener-Policy", "same-origin"),
        ("Cross-Origin-Embedder-Policy", "require-corp")
      ])
      await req.respond(Http200, content, headers)
    else:
      await req.respond(Http404, "Not Found", newHttpHeaders())

  echo "🦠 Starting Cross-Origin Isolated server on http://127.0.0.1:", ServerPort
  echo "   Headers: COOP=same-origin, COEP=require-corp"
  echo "   SharedArrayBuffer: ENABLED"

  await server.serve(Port(ServerPort), handler)

proc serverThread() {.thread.} =
  waitFor startCrossOriginIsolatedServer()

proc main() =
  let args = commandLineParams()
  let serveOnly = args == @["--serve"]
  if args.len > 0 and not serveOnly:
    stderr.writeLine "usage: main [--serve]"
    quit(2)

  var thread: Thread[void]
  createThread(thread, serverThread)

  if serveOnly:
    echo "Serving http://127.0.0.1:", ServerPort, " with no window. Ctrl-C to stop."
    joinThread(thread)
    return

  sleep(100)

  let window = newWindow()
  window.setSize(1400, 900)

  let url = "http://127.0.0.1:" & $ServerPort
  echo "Opening browser to ", url
  window.show(url)

  wait()

when isMainModule:
  main()
