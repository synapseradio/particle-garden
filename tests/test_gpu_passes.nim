# Tests for src/gpu_passes.nim and src/gpu_resources.nim: the tables agree with
# the WGSL sources, and each static check rejects a table that breaks its rule
# while accepting the real one. Each fixture is the real table with one row
# changed, so a check that fires on it fires for that row alone.

import std/[unittest, os, strutils, sequtils, sets, tables]
import ../src/gpu_resources
import ../src/gpu_passes
import ../src/sim_registry except PassDecl
import ../src/wgsl_lint
from ../src/field_core import fieldSteps

const GPU_PASSES_TESTS_LOADED* = true

const ShaderSourceDir = "web/shaders/src"

const MeshBuffers = [sbLrDensity, sbLrSpectrumA, sbLrSpectrumB, sbLrPotential]
  ## The four buffers the long-range skip at zero rests on nobody else reading
  ## (docs/enforcement.md, Landmines, "The long-range skip at zero").

const LongRangeChain = {psLrDeposit, psLrFftRows, psLrFftCols, psLrKernel,
  psLrFftColsInv, psLrFftRowsInv, psLrForce}
  ## The six dispatches of the "Long Range Solve" node and lrForce.

func mentions(errors: seq[string]; words: varargs[string]): bool =
  ## Whether one error names every word.
  for error in errors:
    if words.allIt(it in error):
      return true

suite "The Tables Match The WGSL As It Stands":
  test "each shader row declares the binding numbers its source declares":
    var compared = 0
    for shader in Shader:
      let path = ShaderSourceDir / SHADERS[shader].file & ".wgsl"
      let declared = bindingsDeclared(readFile(path))
      let rowNumbers = SHADERS[shader].bindings.mapIt(it.number)
      for number in declared:
        if number notin rowNumbers:
          checkpoint($shader & ": source declares binding " & $number &
            ", the row does not")
      for number in rowNumbers:
        if number notin declared:
          checkpoint($shader & ": row declares binding " & $number &
            ", the source does not")
      check declared == rowNumbers
      inc compared
    check compared == Shader.high.ord + 1

  test "every shader source has a row and every row has a source":
    var sources = initHashSet[string]()
    for path in walkFiles(ShaderSourceDir / "*.wgsl"):
      sources.incl path.extractFilename.changeFileExt("")
    var rows = initHashSet[string]()
    for shader in Shader:
      rows.incl SHADERS[shader].file
    check sources.len > 0
    check sources == rows

  test "each declaration in a source matches its row's name, type and access":
    check declarationErrors(SHADERS, SHADER_SOURCES).len == 0
    var shaders = SHADERS
    shaders[shForces].bindings[5].access = acRead
    check declarationErrors(shaders, SHADER_SOURCES).mentions($shForces, "binding 5")

  test "ExpectedShaderBindings lists each row's binding numbers by file":
    check ExpectedShaderBindings.len == Shader.high.ord + 1
    for shader in Shader:
      check ExpectedShaderBindings[SHADERS[shader].file] ==
        SHADERS[shader].bindings.mapIt(it.number)

suite "Each Static Check Rejects A Bad Row And Accepts The Real Tables":
  test "the real tables pass every check":
    check bindingCountErrors(SHADERS, PASSES).len == 0
    check accessErrors(RESOURCES, SHADERS, PASSES).len == 0
    check aliasErrors(SHADERS, PASSES).len == 0
    check resetErrors(RESOURCES, SHADERS, PASSES, FULL_FRAME).len == 0
    check privacyErrors(RESOURCES, PASSES, COUPLINGS).len == 0
    check coverageErrors(SHADERS, PASSES, FULL_FRAME).len == 0
    check entryErrors(SHADERS, PASSES, SHADER_SOURCES).len == 0

  test "the compile-time gate refuses a table with an error and admits one without":
    const badPasses = block:
      var passes = PASSES
      passes[psForces].resources.setLen(7)
      passes
    check not compiles(requireNone(bindingCountErrors(SHADERS, badPasses)))
    check compiles(requireNone(bindingCountErrors(SHADERS, PASSES)))

  test "check 1: a pass binding fewer resources than its shader declares":
    var passes = PASSES
    passes[psForces].resources.setLen(7)
    check bindingCountErrors(SHADERS, passes).mentions($psForces, $shForces)

  test "check 2: a storage buffer at a uniform binding":
    var passes = PASSES
    passes[psForces].resources[0] = sbParticlesSorted
    check accessErrors(RESOURCES, SHADERS, passes).mentions(
      $psForces, $sbParticlesSorted)

  test "check 3: one buffer bound twice where one binding writes":
    var passes = PASSES
    passes[psBinScatter].resources[1] = sbParticlesSorted
    check aliasErrors(SHADERS, passes).mentions(
      $psBinScatter, $sbParticlesSorted)

  test "check 4: a reset the frame clears at another cadence":
    var resources = RESOURCES
    resources[sbVelocityDelta].reset = rsOncePerFrame
    check resetErrors(resources, SHADERS, PASSES, FULL_FRAME).mentions(
      $sbVelocityDelta)

  test "check 4: a reset on a buffer written whole rather than accumulated":
    var resources = RESOURCES
    resources[sbParticlesSorted].reset = rsEverySubstep
    check resetErrors(resources, SHADERS, PASSES, FULL_FRAME).mentions(
      $psBinScatter, $sbParticlesSorted)

  test "check 4: a clear in the frame of a buffer that declares no reset":
    var resources = RESOURCES
    resources[sbGridCounts].reset = rsNever
    check resetErrors(resources, SHADERS, PASSES, FULL_FRAME).mentions(
      $sbGridCounts)

  test "check 5: any pass outside the chain binding a mesh buffer":
    var rejected = 0
    for pass in Pass:
      if pass in LongRangeChain:
        continue
      for buffer in MeshBuffers:
        var passes = PASSES
        passes[pass].resources[0] = buffer
        check privacyErrors(RESOURCES, passes, COUPLINGS).mentions(
          $pass, $buffer)
        inc rejected
    check rejected == (Pass.high.ord + 1 - LongRangeChain.card) *
      MeshBuffers.len

  test "check 6: a pass no node of the frame dispatches":
    let noLongRange = buildFrame(WorldCouplings(forces: 1.0, fluid: 1.0,
      deposit: 1.0, fieldForce: 1.0, bodies: 1.0, longRange: 0.0),
      fieldSteps(3))
    check coverageErrors(SHADERS, PASSES, noLongRange).mentions($psLrForce)

  test "check 6: a pass dispatched from two nodes":
    var frame = FULL_FRAME
    frame.add computePassNode("Twice", PROFILER_SLOT_PHYSICS,
      @[dispatch("forces", dsParticleWorkgroups)])
    check coverageErrors(SHADERS, PASSES, frame).mentions($psForces)

  test "check 6: a frame dispatch that names no pass":
    var frame = FULL_FRAME
    frame.add computePassNode("Typo", PROFILER_SLOT_PHYSICS,
      @[dispatch("forcez", dsParticleWorkgroups)])
    check coverageErrors(SHADERS, PASSES, frame).mentions("forcez")

  test "check 6: a shader no pass runs":
    var passes = PASSES
    passes[psOverlay].shader = shRender
    passes[psOverlay].resources = PASSES[psRender].resources
    check coverageErrors(SHADERS, passes, FULL_FRAME).mentions($shOverlay)

  test "check 7: an entry point its shader does not define":
    var passes = PASSES
    passes[psForces].entry = "computeForcez"
    check entryErrors(SHADERS, passes, SHADER_SOURCES).mentions(
      $psForces, "computeForcez")
