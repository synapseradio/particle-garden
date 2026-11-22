# Tests for src/wgsl_lint.nim, plus a check of the real shader sources. The lint
# exists because WGSL is compiled by the browser's GPUDevice.createShaderModule
# (https://www.w3.org/TR/webgpu/#shader-module-creation), not by `just happen`
# or `just check`, so a parse error there is invisible to both and the app
# draws nothing at runtime instead.
#
# The last suite here reads web/shaders/src/ directly, the assertion that
# protects the app; the suites above it keep the checker honest about what it
# flags and what it leaves alone.

import std/[unittest, os, strutils, tables, sets, sequtils]
import ../src/wgsl_lint
import ../src/gpu_passes
import ../src/shader_config

const WGSL_LINT_TESTS_LOADED* = true


suite "Named-Field Constructors Are Caught":
  test "a struct constructor naming its fields is flagged":
    # WGSL constructors are positional (https://www.w3.org/TR/WGSL/#structures-builtin);
    # a named-field one is a shader-creation error, so the pipeline never builds
    # and the frame using it is never submitted — the canvas stays black.
    let code = "let prevCam = Camera(centerX: params.prevCenterX, zoom: 1.0);"
    check namedFieldConstructorLines(code) == @[1]

  test "the flagged line number points at the offending line, not the file":
    let code = "fn main() {\n  var x = 1.0;\n  let c = Camera(centerX: x);\n}"
    check namedFieldConstructorLines(code) == @[3]

  test "a constructor split across lines is caught on the line the fields start":
    let code = "let prevCam = Camera(\n  centerX: params.prevCenterX,\n" &
      "  zoom: params.prevZoom);"
    # The callee and the first field are on different lines, so this form is
    # NOT caught — recorded here as the checker's known blind spot rather than
    # left for someone to discover by shipping a black screen.
    check namedFieldConstructorLines(code).len == 0

  test "every offending line is reported, not just the first":
    let code = "let a = Camera(centerX: 1.0);\nlet b = FadeParams(fadeAmount: 0.5);"
    check namedFieldConstructorLines(code) == @[1, 2]


suite "Valid WGSL Is Left Alone":
  # A false positive here blocks every build, which is worse than the failure
  # the checker prevents. These are the constructs it must stay quiet about.

  test "a function declaration's parameter list is not a constructor":
    let code = "fn cameraToClip(worldPos: vec2f, cam: Camera) -> vec2f {"
    check namedFieldConstructorLines(code).len == 0

  test "a positional struct constructor is valid":
    let code = "let prevCam = Camera(params.prevCenterX, params.prevCenterY, 1.0, 0.0);"
    check namedFieldConstructorLines(code).len == 0

  test "a for loop declaring a typed variable is not a constructor":
    let code = "for (var i: u32 = 0u; i < count; i = i + 1u) {"
    check namedFieldConstructorLines(code).len == 0

  test "lowercase builtin calls are never treated as constructors":
    # WGSL's predeclared types and built-in functions
    # (https://www.w3.org/TR/WGSL/#predeclared-types) are lowerCamel; the
    # checker's uppercase rule is what separates a struct type from them
    # without parsing WGSL.
    let code = "let prev = textureSample(prevFrame, prevSampler, driftUv);"
    check namedFieldConstructorLines(code).len == 0

  test "a commented-out constructor is not flagged":
    let code = "// let prevCam = Camera(centerX: 1.0);"
    check namedFieldConstructorLines(code).len == 0

  test "an uppercase function declaration is still a declaration":
    # The uppercase rule alone would flag this; the `fn` check is what saves it.
    # No shader declares a PascalCase function, which is exactly why the
    # guard needs a test rather than a caller.
    let code = "fn Camera(centerX: f32) -> f32 {"
    check namedFieldConstructorLines(code).len == 0

  test "a generic type in a parameter list is not a constructor":
    let code = "fn colormapPolyEval(coeffs: array<vec3f, 6>, rampT: f32) -> vec3f {"
    check namedFieldConstructorLines(code).len == 0


suite "The Shipped Shaders Parse As WGSL":
  test "no shader source uses a named-field constructor":
    # The assertion that protects the app: everything above keeps the checker
    # honest; this one is why it exists. It reads the real sources, so a newly
    # added shader is covered without anyone remembering to add a case.
    var offenders: seq[string]
    var scanned = 0
    for dir in ["web/shaders/src", "web/shaders/modules"]:
      for path in walkFiles(dir / "*.wgsl"):
        inc scanned
        for lineNumber in namedFieldConstructorLines(readFile(path)):
          offenders.add(path & ":" & $lineNumber)
    if offenders.len > 0:
      checkpoint("WGSL named-field constructors: " & offenders.join(", "))
    check offenders.len == 0
    # The harvest, asserted beside the sweep rather than as a neighbouring
    # dirExists test: a wrong working directory or a renamed source directory
    # leaves this examining nothing, and "no offender was found" then reads
    # identically to "nothing was read".
    check scanned > 0


suite "Declared Bindings Are Parsed":
  test "a single @binding is captured":
    let code = "@group(0) @binding(0) var<uniform> params: GridParams;"
    check bindingsDeclared(code) == @[0]

  test "multiple @bindings are captured in sorted order":
    let code = "@group(0) @binding(2) var<uniform> b: T;\n" &
      "@group(0) @binding(0) var<storage, read> a: array<u32>;\n" &
      "@group(0) @binding(1) var<storage, read_write> c: array<u32>;"
    check bindingsDeclared(code) == @[0, 1, 2]

  test "a duplicate @binding number is reported once":
    let code = "@group(0) @binding(0) var a: T;\n@group(1) @binding(0) var b: T;"
    check bindingsDeclared(code) == @[0]

  test "code with no @binding declarations yields an empty seq":
    let code = "fn main() {\n  let x = 1.0;\n}"
    check bindingsDeclared(code).len == 0

  test "a full-line comment naming a binding is not counted":
    let code = "// @binding(3) used to live here\n@group(0) @binding(0) var a: T;"
    check bindingsDeclared(code) == @[0]

  test "a trailing comment does not add a phantom binding beyond the real one":
    let code = "@group(0) @binding(1) var a: T; // was @binding(9) before a rename"
    check bindingsDeclared(code) == @[1]

  test "a block comment naming a binding IS still counted":
    # `/* */` is not stripped — recorded here as the checker's known blind
    # spot, the same way namedFieldConstructorLines pins its own blind spot
    # above, rather than leaving it to be rediscovered as a false build pass.
    let code = "/* @binding(9) example */"
    check bindingsDeclared(code) == @[9]


func withoutComment(line: string): string =
  let commentAt = line.find("//")
  (if commentAt >= 0: line[0 ..< commentAt] else: line).strip

func mentions(errors: seq[string]; words: varargs[string]): bool =
  for error in errors:
    if words.allIt(it in error):
      return true

func sourcesWith(shader: Shader; source: string): array[Shader, string] =
  result = SHADER_SOURCES
  result[shader] = source

suite "A Source Uses Only The Bindings Its Row Declares":
  test "the shipped sources pass":
    check bindingSiteErrors(SHADERS, SHADER_SOURCES).len == 0
    check readOnlyWriteErrors(SHADERS, SHADER_SOURCES).len == 0

  test "a binding declared by hand in the source is rejected":
    let sources = sourcesWith(shBinCount, SHADER_SOURCES[shBinCount] &
      "\n@group(0) @binding(3) var<storage, read> extra: array<u32>;\n")
    check bindingSiteErrors(SHADERS, sources).mentions($shBinCount, "extra")

  test "a source without the bindings directive is rejected":
    let sources = sourcesWith(shBinCount,
      SHADER_SOURCES[shBinCount].replace(BINDINGS_DIRECTIVE, ""))
    check bindingSiteErrors(SHADERS, sources).mentions($shBinCount)

  test "a store into a read-only buffer is rejected":
    let sources = sourcesWith(shBinCount, SHADER_SOURCES[shBinCount] &
      "\nfn spoil() { particles[0].pos = vec2f(0.0); }\n")
    check readOnlyWriteErrors(SHADERS, sources).mentions(
      $shBinCount, "particles")

  test "an atomic update through a uniform is rejected":
    let sources = sourcesWith(shBinCount, SHADER_SOURCES[shBinCount] &
      "\nfn spoil() { atomicAdd(&params.cellCount, 1u); }\n")
    check readOnlyWriteErrors(SHADERS, sources).mentions($shBinCount, "params")

  test "a texture store into a sampled texture is rejected":
    let sources = sourcesWith(shRdStep, SHADER_SOURCES[shRdStep] &
      "\nfn spoil() { textureStore(srcField, vec2u(0u), vec4f(0.0)); }\n")
    check readOnlyWriteErrors(SHADERS, sources).mentions($shRdStep, "srcField")

  test "a comparison or a store into a local of the same prefix is no write":
    let sources = sourcesWith(shBinCount, SHADER_SOURCES[shBinCount] &
      "\nfn fine() { var particlesSeen = 0u; particlesSeen = 1u;" &
      " let same = particles[0].pos == vec2f(0.0); }\n")
    check readOnlyWriteErrors(SHADERS, sources).len == 0


proc declarationsIn(code: string): seq[string] =
  for line in code.splitLines:
    if "@binding(" in line.withoutComment:
      result.add line.withoutComment

suite "The Bundled Shaders Carry Their Rows' Declarations":
  test "each bundled shader declares exactly what its row generates":
    # web/shaders/*.wgsl is gitignored bundler output that `just check` does not
    # build, so the bundled set is compared with the rows as an equality: a
    # clone that never ran `just shaders` fails naming every shader.
    var bundled = initHashSet[string]()
    for path in walkFiles("web/shaders" / "*.wgsl"):
      bundled.incl path.extractFilename.changeFileExt("")
    var rows = initHashSet[string]()
    for shader in Shader:
      rows.incl SHADERS[shader].file
    check bundled == rows
    let placeholders = getPlaceholderMap()
    for shader in Shader:
      let path = "web/shaders" / SHADERS[shader].file & ".wgsl"
      if not fileExists(path):
        continue
      var generated = declarationLines(SHADERS[shader])
      for key, value in placeholders:
        generated = generated.replace("{{" & key & "}}", value)
      check declarationsIn(readFile(path)) == declarationsIn(generated)
    check rows.len == Shader.high.ord + 1


proc shaderNamesWebgpuRenderEmbeds(): seq[string] =
  ## The bundled shader names behind src/webgpu_render.nim's staticRead
  ## consts, in the order those consts appear.
  for line in readFile("src/webgpu_render.nim").splitLines:
    let trimmed = line.strip
    if "staticRead(" in trimmed and ".wgsl" in trimmed:
      let quoteStart = trimmed.find('"', trimmed.find("staticRead(")) + 1
      let quoteEnd = trimmed.find('"', quoteStart)
      result.add trimmed[quoteStart ..< quoteEnd].extractFilename.replace(".wgsl", "")

proc bundledModulesOf(bundledShaderContent: string): seq[string] =
  ## The module list the bundler recorded on its banner line, which is
  ## exactly the set of `//! import` directives its source resolved.
  for line in bundledShaderContent.splitLines:
    if line.startsWith("// Bundled modules: "):
      return line["// Bundled modules: ".len .. ^1].split(", ")

suite "No Render Shader Reads The Field":
  test "no shader src/webgpu_render.nim embeds imports field_grid or colormap, or names fieldTexture":
    let names = shaderNamesWebgpuRenderEmbeds()
    check names.len > 0
    var offenders: seq[string]
    var scanned = 0
    for name in names:
      let path = "web/shaders" / name & ".wgsl"
      if not fileExists(path):
        continue
      inc scanned
      let content = readFile(path)
      let modules = bundledModulesOf(content)
      if "field_grid" in modules or "colormap" in modules:
        offenders.add(name & ": imports " & modules.join(", "))
      if "fieldTexture" in content:
        offenders.add(name & ": names fieldTexture")
    if offenders.len > 0:
      checkpoint(offenders.join("; "))
    check offenders.len == 0
    check scanned > 0

  test "src/webgpu_render.nim names neither activeFieldView nor fieldSampledView":
    let source = readFile("src/webgpu_render.nim")
    let namesActiveFieldView = "activeFieldView" in source
    let namesFieldSampledView = "fieldSampledView" in source
    check not namesActiveFieldView
    check not namesFieldSampledView
