# Tests for gpu_passes.embedShaders, the one loop that compiles every shader
# into app.js.

import std/[unittest, os]
import ../src/gpu/gpu_passes

const SHADER_EMBED_TESTS_LOADED* = true

const SourceDir = currentSourcePath().parentDir.parentDir / "web" / "shaders" / "src"
const Embedded = embedShaders(SourceDir)

suite "Shader embedding":
  test "every SHADERS row's file is embedded under its own shader":
    for shader in Shader:
      check Embedded[shader] == readFile(SourceDir / SHADERS[shader].file & ".wgsl")
