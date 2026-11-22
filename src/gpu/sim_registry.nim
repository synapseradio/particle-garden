# The frame as data: a pure, natively-tested description of the GPU work one
# physics frame performs. webgpu_compute.nim builds the frame once (at init and
# whenever a strength crosses zero, never per frame) and walks it each frame,
# resolving symbolic dispatch sizes against the live particle count and grid
# dimensions.
#
# A new coupling adds a strength, a node in NODES and its place in FRAME instead
# of forking the executor: its passes become data, its pipelines pre-warm at
# init with every other, and its composition with the couplings that already
# exist is pinned by tests/test_sim_registry.nim rather than written out per
# combination. docs/one-world.md, "Adding a coupling", holds the decision and pointers.
#
# Pure module: no FFI. Compiles on both the native (just test) and JS backends.

# profiler_slots, gpu_resources and DispatchSize are re-exported: webgpu_compute
# and the tests read node ids, buffers and dispatch sizes through sim_registry.
# The rest of gpu_passes stays unexported, since its Pass members collide with
# ParamStore's in modules that import both.
import ../core/field_core
import ../core/balance_core
import profiler_slots
export profiler_slots
import gpu_resources
export gpu_resources
import gpu_passes
export DispatchSize
from std/math import ceil
from std/strutils import contains
# The substep plan reads the range authority's ceilings and the fluid's own
# stiffness law; the crowd onset reads the crowd onset ratio. Both modules
# are pure, so importing them keeps this module's purity.
from ../world/config_ranges import SUBSTEPS_MAX, SPH_STIFFNESS_MAX, CROWD_ONSET_RATIO,
  PRESSURE_STEP_BOUND, LONG_STEP_BOUND
from ../core/sph_core import SPH_STABILITY_COEFFICIENT,
  SPH_CEILING_REFERENCE_FRAME_SECONDS, stableStiffnessCeiling, SPH_XSPH_EPSILON
from ../core/physics_core import FRAME_DT_REFERENCE, stepClock, travel, retention,
  forceGain, smoothingGain, longStepB, densityCarry

# There is one world. Species forces, fluid pressure, and chemistry are things
# that world does at once and in any proportion, so each arrives as a continuous
# strength rather than a switch, and zero is an ordinary value of that strength
# rather than a state of the world. A world with no fluid is a world whose fluid
# strength is zero, reached by moving a slider, indistinguishable in kind from a
# world with a little fluid.
#
# THE FRAME ASKS EXACTLY ONE QUESTION OF A STRENGTH: is it zero. Nothing here
# reads a magnitude, compares against a threshold, or branches on a combination.
# A pass whose strength is exactly zero provably contributes nothing, so the
# frame may leave it out; that skip is derived from a number the user set and is
# invisible above the executor.
#
# WHICH PASSES A STRENGTH MAY SKIP, AND WHY THE ANSWER IS NOT "ITS OWN".
# A strength may skip a pass only when it multiplies EVERYTHING that pass
# produces. Where a pass also produces something no strength scales, skipping it
# would remove an output the strength never owned and the world would jump at
# zero — which is the mode returning as a floating-point comparison. So passes
# divide in two:
#
#   World-intrinsic, never skipped. The spatial hash, the neighbour sweep in
#   forces.wgsl (which measures density and carries the mouse and the blast as
#   well as applying the species force), the field's own Gray-Scott evolution,
#   and integrate. These are what the world IS.
#
#   Coupling-owned, skipped at exactly zero. forces-sph's velocity contribution,
#   the deposit, field-force, and the long-range mesh's whole chain. Each is
#   multiplied by its strength across its entire output — for the chain, that
#   output is the one velocity delta its last pass writes, which is what lets a
#   single strength skip the chain's seven dispatches.
#
# Forces are the asymmetric case and the reason this split exists: the
# force TERM is coupling-owned and `forces` scales it inside the shader, but its
# pass measures density and applies user input too, so no force strength may
# skip it. The neighbour sweep therefore runs in a world where no forces act.
# That is the honest price of one world, paid in the frame rather than in a
# discontinuity.

type
  WorldCouplings* = object
    ## How strongly this world couples each contribution. Every member is a
    ## live simulation parameter, not a copy of one: the panel writes these
    ## through the same descriptor path as any other slider.
    forces*: float
      ## Species attraction and repulsion (forces.wgsl's force term). Scales
      ## the term inside a pass that runs regardless — see above.
    fluid*: float
      ## Smoothed-particle pressure and viscosity (forces-sph.wgsl), scaling
      ## its whole per-pair velocity contribution.
    deposit*: float
      ## How much a particle secretes into the chemical field
      ## (field-deposit.wgsl).
    fieldForce*: float
      ## How hard the field's gradient steers particles (field-force.wgsl).
    bodies*: float
      ## How much of what a body says lands (body-force.wgsl and
      ## body-integrate.wgsl), scaling the forces particles receive and the
      ## reaction bodies receive together, so action and reaction cannot be
      ## scaled apart.
    longRange*: float
      ## How hard the long-range mesh pulls (lr-force.wgsl). It scales the
      ## whole chain's only output — the velocity delta the force pass
      ## accumulates — so at zero the solve feeding it is skipped too.

func sameFrameShape*(lhs, rhs: WorldCouplings): bool =
  ## Whether two coupling vectors compose the same frame. Only the zeros decide
  ## that, which is why this compares them rather than the strengths: a slider
  ## moving from 0.4 to 0.5 must not rebuild anything, and the two settings are
  ## the same world as far as the executor is concerned.
  ##
  ## It sits beside buildFrame because it answers a question about buildFrame:
  ## a strength missing from this comparison leaves the executor running the
  ## frame a previous world composed.
  (lhs.forces == 0.0) == (rhs.forces == 0.0) and
    (lhs.fluid == 0.0) == (rhs.fluid == 0.0) and
    (lhs.deposit == 0.0) == (rhs.deposit == 0.0) and
    (lhs.fieldForce == 0.0) == (rhs.fieldForce == 0.0) and
    (lhs.bodies == 0.0) == (rhs.bodies == 0.0) and
    (lhs.longRange == 0.0) == (rhs.longRange == 0.0)

func acts(strength: float): bool =
  ## Whether a coupling contributes at all. The one place the frame compares a
  ## strength to anything, so a threshold cannot be introduced anywhere else
  ## without deleting this function first.
  strength != 0.0

type
  Dispatch* = object
    ## One setPipeline/setBindGroup/dispatchWorkgroups triple. pipelineKey
    ## indexes webgpu_compute's pipelines/bindGroups dictionaries.
    pipelineKey*: string
    size*: DispatchSize

  FrameNodeKind* = enum
    fnkClearBuffer
    fnkCopyBuffer
    fnkComputePass

  FrameNodeCadence* = enum
    ## How often the executor encodes a node inside one rendered frame.
    fncEverySubstep  ## Once per substep, which is what substepping is for.
    fncOncePerFrame  ## Once per rendered frame, however many substeps run.

  FrameNode* = object
    ## One step of a frame: an encoder-level buffer operation or a compute
    ## pass grouping dispatches under a node id.
    ##
    ## A node is the unit the executor skips, so a node holds exactly one
    ## cadence: work that must run per substep and work that must not cannot
    ## share one.
    cadence*: FrameNodeCadence
    case kind*: FrameNodeKind
    of fnkClearBuffer:
      clearTarget*: SimBuffer
    of fnkCopyBuffer:
      copySource*: SimBuffer
      copyDest*: SimBuffer
    of fnkComputePass:
      id*: Node
      dispatches*: seq[Dispatch]

  FrameDescription* = seq[FrameNode]

  NodeDecl* = object
    ## One compute node: the coupling whose strength gates it, its cadence,
    ## and the passes it dispatches in order.
    label*: string
    owner*: Owner
      ## owWorld runs at every strength; any other owner runs while its
      ## strength is not zero.
    cadence*: FrameNodeCadence
    passes*: seq[Pass]
    chain*: seq[Pass]
      ## Dispatched after `passes`, cycling through this list for as many
      ## steps as the frame's FieldSteps count.

  FrameStepKind* = enum
    fskNode
    fskCopy

  FrameStep* = object
    ## One entry of FRAME: a node, or a buffer copy between two nodes.
    case kind*: FrameStepKind
    of fskNode:
      node*: Node
    of fskCopy:
      source*: SimBuffer
      dest*: SimBuffer

const NODES*: array[Node, NodeDecl] = [
  ndGrid: NodeDecl(label: "Grid Build", owner: owWorld,
    cadence: fncEverySubstep,
    passes: @[psBinCount, psPrefixLocal, psPrefixBlocks, psPrefixFinal]),
  # forces.wgsl measures density and applies the mouse and the blast, none of
  # which a strength scales, so the node is the world's; `couplings.forces`
  # scales the species force inside the shader.
  ndPhysics: NodeDecl(label: "Physics", owner: owWorld,
    cadence: fncEverySubstep, passes: @[psBinScatter, psForces]),
  # Apart from Physics so the profiler reports the fluid's cost alone.
  ndFluid: NodeDecl(label: "Fluid", owner: owFluid, cadence: fncEverySubstep,
    passes: @[psForcesSph]),
  # Nothing outside the chain reads the density, either spectrum or the
  # potential, so the strength scales the chain's whole output and one
  # strength skips it. Once per frame: a per-substep solve would make the
  # substep count a second control over how hard the mesh pulls.
  ndLongRange: NodeDecl(label: "Long Range Solve", owner: owLongRange,
    cadence: fncOncePerFrame,
    passes: @[psLrDeposit, psLrFftRows, psLrFftCols, psLrKernel,
      psLrFftColsInv, psLrFftRowsInv]),
  # fieldResolve consumes the deposit buffer, so FRAME places this node ahead
  # of the field's.
  ndDeposit: NodeDecl(label: "Deposit", owner: owDeposit,
    cadence: fncOncePerFrame, passes: @[psFieldDeposit]),
  # The field evolves at every strength: a pattern frozen at zero deposit would
  # be a visible mode. fieldResolve writes the trailing texture, so the chain
  # starts ToFront and its odd count leaves the live field on the front, where
  # the renderer, fieldForce and the next resolve read it. Once per frame: at
  # the substep cadence the substep count would set how fast the pattern moves.
  ndField: NodeDecl(label: "Field (RD)", owner: owWorld,
    cadence: fncOncePerFrame, passes: @[psFieldResolve],
    chain: @[psRdStepToFront, psRdStepToTrail]),
  ndScent: NodeDecl(label: "Field Force", owner: owScent,
    cadence: fncEverySubstep, passes: @[psFieldForce]),
  # Every substep reads the potential the once-per-frame solve left.
  ndLrForce: NodeDecl(label: "Long Range Force", owner: owLongRange,
    cadence: fncEverySubstep, passes: @[psLrForce]),
  # The skip at zero is exact while bodies are not drawn: a body's motion shows
  # only through forces this strength scales. WebGPU orders the two dispatches
  # inside one compute pass, so the integrate reads the sum bodyForce wrote.
  ndBodies: NodeDecl(label: "Bodies", owner: owBodies,
    cadence: fncEverySubstep, passes: @[psBodyForce, psBodyIntegrate]),
  ndIntegrate: NodeDecl(label: "Integrate", owner: owWorld,
    cadence: fncEverySubstep, passes: @[psIntegrate]),
]

func nodeStep(node: Node): FrameStep = FrameStep(kind: fskNode, node: node)

func copyStep(source, dest: SimBuffer): FrameStep =
  FrameStep(kind: fskCopy, source: source, dest: dest)

const FRAME* = [
  nodeStep(ndGrid),
  # bin-scatter's write cursors start at each cell's exclusive-scan offset.
  copyStep(sbGridOffsets, sbFillPointers),
  nodeStep(ndPhysics),
  nodeStep(ndFluid),
  nodeStep(ndLongRange),
  nodeStep(ndDeposit),
  nodeStep(ndField),
  nodeStep(ndScent),
  nodeStep(ndLrForce),
  # Last among the contributors, so the bodies' step closes on this substep's
  # forces.
  nodeStep(ndBodies),
  # The one pass that reads the summed deltas and moves particles.
  nodeStep(ndIntegrate),
]
  ## The frame's order. Each node runs or is skipped whole; the order holds
  ## whichever nodes run.

func resolveOneDimensional*(size: DispatchSize;
    particleWorkgroups, scanBlocks: int): int =
  ## The one-integer dispatch path: a size that names a single workgroup count
  ## resolved against the live counts.
  ##
  ## A size of another dimensionality raises here rather than returning a
  ## number. It would be a number the executor could dispatch — the field's
  ## (x, y) or the mesh's (x, y, z) flattened to x alone — and the GPU would
  ## run it without complaint, leaving the rest of the grid holding the
  ## previous frame's contents. The executor dispatches those sizes from their
  ## own branches of the frame walk.
  case size
  of dsParticleWorkgroups: particleWorkgroups
  of dsScanBlocks: scanBlocks
  of dsOne: 1
  of dsFieldWorkgroups, dsLrRowWorkgroups, dsLrColWorkgroups,
      dsLrBinWorkgroups:
    raise newException(CatchableError,
      $size & " is dispatched multi-dimensionally, not as one workgroup count")

func clearBufferNode*(target: SimBuffer;
    cadence: FrameNodeCadence = fncEverySubstep): FrameNode =
  FrameNode(kind: fnkClearBuffer, clearTarget: target, cadence: cadence)

func copyBufferNode*(source, dest: SimBuffer;
    cadence: FrameNodeCadence = fncEverySubstep): FrameNode =
  FrameNode(kind: fnkCopyBuffer, copySource: source, copyDest: dest,
    cadence: cadence)

func computePassNode*(id: Node; dispatches: seq[Dispatch];
    cadence: FrameNodeCadence = fncEverySubstep): FrameNode =
  FrameNode(kind: fnkComputePass, id: id, dispatches: dispatches,
    cadence: cadence)

func label*(node: FrameNode): string = NODES[node.id].label

func dispatch*(pipelineKey: string, size: DispatchSize): Dispatch =
  Dispatch(pipelineKey: pipelineKey, size: size)

func acts(owner: Owner; couplings: WorldCouplings): bool =
  case owner
  of owWorld: true
  of owSpecies: acts(couplings.forces)
  of owFluid: acts(couplings.fluid)
  of owScent: acts(couplings.fieldForce)
  of owDeposit: acts(couplings.deposit)
  of owLongRange: acts(couplings.longRange)
  of owBodies: acts(couplings.bodies)

func cadenceOf(reset: Reset): FrameNodeCadence =
  case reset
  of rsNever, rsEverySubstep: fncEverySubstep
  of rsOncePerFrame: fncOncePerFrame

func buildFrame*(couplings: WorldCouplings;
    rdSteps: FieldSteps = fieldSteps(FIELD_STEPS_PER_REFERENCE_FRAME)): FrameDescription =
  ## The full GPU frame this world runs: every world-owned node, plus each
  ## node whose owner's strength is not zero, in FRAME's order.
  ##
  ## rdSteps is how many Gray-Scott steps the chemistry runs this frame, which
  ## the field clock sets from world time (field_core.advanceFieldClock).
  ## FieldSteps admits only odd counts within the ceiling, so the chain closes
  ## by construction.
  ##
  ## READ THIS AS A UNION, NEVER AS A TABLE OF WORLDS. No combination is named
  ## anywhere, and stripping the coupling-owned nodes from any frame leaves
  ## exactly the world-owned sequence, which tests/test_sim_registry.nim
  ## asserts as a derivation rather than as a list.
  ##
  ## THE FRAME OWNS THE DELTA RESETS. Every resource whose reset is not rsNever
  ## is cleared here, at its reset's cadence, before anything writes it; every
  ## contributing pass accumulates only. If each pass self-reset velocityDelta
  ## in its own prologue, whichever ran second would erase the first's
  ## contribution.
  ##
  ## The clears are encoder-level operations in the same ordered command stream
  ## as the compute passes, so a clear that precedes a dispatch is ordered
  ## before it, not racing it.
  ##
  ## Substepping is an executor loop, not frame nodes: the executor encodes this
  ## description once per substep in one command encoder.
  for resource in Resource:
    let reset = RESOURCES[resource].reset
    if reset != rsNever:
      result.add clearBufferNode(SimBuffer(resource), cadenceOf(reset))
  for step in FRAME:
    case step.kind
    of fskCopy:
      result.add copyBufferNode(step.source, step.dest)
    of fskNode:
      let decl = NODES[step.node]
      if not acts(decl.owner, couplings):
        continue
      var dispatches: seq[Dispatch]
      for pass in decl.passes:
        dispatches.add dispatch(pipelineKey(pass), PASSES[pass].size)
      if decl.chain.len > 0:
        for index in 0 ..< rdSteps.count:
          let pass = decl.chain[index mod decl.chain.len]
          dispatches.add dispatch(pipelineKey(pass), PASSES[pass].size)
      result.add computePassNode(step.node, dispatches, decl.cadence)

func resetErrors*(resources: array[Resource, ResourceDecl];
    shaders: array[Shader, ShaderDecl]; passes: array[Pass, PassDecl];
    frame: FrameDescription): seq[string] =
  ## Static check 4: a resource that resets is written only atomically, and the
  ## frame clears it at its reset's cadence and clears nothing else.
  for pass in Pass:
    let bindings = shaders[passes[pass].shader].bindings
    for i in 0 ..< min(bindings.len, passes[pass].resources.len):
      let resource = passes[pass].resources[i]
      if resources[resource].reset != rsNever and bindings[i].access.writes and
          "atomic<" notin bindings[i].wgslType:
        result.add $pass & " writes " & $resource & " as " &
          bindings[i].wgslType & ", but " & $resource &
          " resets, so it may only be accumulated atomically"
  var cleared: array[Resource, seq[FrameNodeCadence]]
  for node in frame:
    if node.kind == fnkClearBuffer:
      cleared[node.clearTarget].add node.cadence
  for resource in Resource:
    let reset = resources[resource].reset
    if reset == rsNever:
      if cleared[resource].len > 0:
        result.add "the frame clears " & $resource &
          ", which declares no reset"
    elif cleared[resource] != @[cadenceOf(reset)]:
      result.add $resource & " resets " & $reset & " but the frame clears it " &
        $cleared[resource]

func privacyErrors*(resources: array[Resource, ResourceDecl];
    passes: array[Pass, PassDecl]; nodes: array[Node, NodeDecl]): seq[string] =
  ## Static check 5: a private resource is bound only by passes of a node its
  ## owner owns. A pass in no node is the world's.
  var ownerOf: array[Pass, Owner]
  for node in Node:
    for pass in nodes[node].passes & nodes[node].chain:
      ownerOf[pass] = nodes[node].owner
  for pass in Pass:
    let owner = ownerOf[pass]
    for resource in passes[pass].resources:
      let privateTo = resources[resource].private
      if privateTo != owWorld and privateTo != owner:
        result.add $pass & " binds " & $resource & ", private to " &
          $privateTo & ", from a pass " & $owner & " owns"

func coverageErrors*(shaders: array[Shader, ShaderDecl];
    passes: array[Pass, PassDecl]; frame: FrameDescription): seq[string] =
  ## Static check 6: every compute pass sits in exactly one node of the frame at
  ## its row's size, every dispatch names a pass, and every shader has a pass.
  var nodesHolding: array[Pass, int]
  for node in frame:
    if node.kind != fnkComputePass:
      continue
    var inThisNode: set[Pass]
    for step in node.dispatches:
      var named = false
      for pass in Pass:
        if pipelineKey(pass) == step.pipelineKey and
            shaders[passes[pass].shader].stage == skCompute:
          named = true
          inThisNode.incl pass
          if step.size != passes[pass].size:
            result.add $pass & " is dispatched at " & $step.size &
              " but its row says " & $passes[pass].size
      if not named:
        result.add "the frame dispatches \"" & step.pipelineKey &
          "\", which names no compute pass"
    for pass in inThisNode:
      inc nodesHolding[pass]
  for pass in Pass:
    if shaders[passes[pass].shader].stage != skCompute:
      continue
    let expected = if pass in OUTSIDE_FRAME: 0 else: 1
    if nodesHolding[pass] != expected:
      result.add $pass & " sits in " & $nodesHolding[pass] &
        " nodes of the frame, not " & $expected
  for shader in Shader:
    var run = false
    for pass in Pass:
      if passes[pass].shader == shader:
        run = true
    if not run:
      result.add $shader & " has no pass"

const FULL_FRAME* = buildFrame(WorldCouplings(forces: 1.0, fluid: 1.0,
  deposit: 1.0, fieldForce: 1.0, bodies: 1.0, longRange: 1.0), fieldSteps(3))
  ## The frame with every coupling acting and both field step directions run.

requireNone(resetErrors(RESOURCES, SHADERS, PASSES, FULL_FRAME))
requireNone(privacyErrors(RESOURCES, PASSES, NODES))
requireNone(coverageErrors(SHADERS, PASSES, FULL_FRAME))

# One declaration per coupling: the strength parameter that gates it, the unit
# function that states its impulse (balance_core.UnitFnId), its dimming
# predicate, the parameters its bounds read, the descriptors it alone shapes,
# the space each of its sizes is measured in, and whether it can raise the
# crowd density the neighbour sweep iterates over.
#
# Declarations as an array indexed by Coupling, not a seq: a coupling added to
# the enum without an entry here fails to compile, rather than passing a
# native suite that could miss it.

type
  Coupling* = enum
    cpSpecies, cpFluid, cpScent, cpDeposit, cpLongRange, cpBodies

  SizeSpace* = enum
    ssWorld, ssFieldCell, ssScreenPx

  SubstepNeedId* = enum
    ## What a coupling's live values ask of the substep count.
    snNone
    snFluidStiffness

  CouplingDecl* = object
    strengthParam*: string     ## descriptor id
    unit*: UnitFnId            ## balance_core enum
    dormancy*: string          ## dormancy predicate id (control/dormancy.nim)
    boundsRead*: seq[string]   ## param ids its registered ceilings read
    ownParams*: seq[string]    ## descriptors that shape only this coupling
    sizes*: seq[(string, SizeSpace)]
    raisesCrowd*: bool
    substepNeed*: SubstepNeedId

const COUPLINGS*: array[Coupling, CouplingDecl] = [
  cpSpecies: CouplingDecl(
    strengthParam: "forceStrength",
    unit: ufSpecies,
    dormancy: "forceOff",
    ownParams: @["crowdingStrength", "repulsionEnd", "attractionPeak",
      "expRepulsionAlpha", "expAttractionBeta"],
    sizes: @[("interactionRadius", ssWorld)],
    raisesCrowd: true,
    substepNeed: snNone),
  cpFluid: CouplingDecl(
    strengthParam: "fluidStrength",
    unit: ufFluid,
    dormancy: "fluidOff",
    boundsRead: @["interactionRadius", "sphRadiusFraction", "timeScale"],
    ownParams: @["sphRadiusFraction", "sphRestDensity", "sphStiffness",
      "sphViscosity"],
    raisesCrowd: false,
    substepNeed: snFluidStiffness),
  cpScent: CouplingDecl(
    strengthParam: "rdFieldForce",
    unit: ufScent,
    dormancy: "tropismOff",
    boundsRead: @["rdPatternScale"],
    ownParams: @["tropism"],
    sizes: @[("rdPatternScale", ssFieldCell)],
    raisesCrowd: true,
    substepNeed: snNone),
  cpDeposit: CouplingDecl(
    strengthParam: "rdDeposit",
    unit: ufDeposit,
    dormancy: "depositOff",
    ownParams: @["secretion"],
    sizes: @[("rdDepositSplatRadius", ssFieldCell)],
    raisesCrowd: false,
    substepNeed: snNone),
  cpLongRange: CouplingDecl(
    strengthParam: "longRangeStrength",
    unit: ufLongRange,
    dormancy: "longRangeOff",
    boundsRead: @["interactionRadius", "longRangeGridIndex",
      "longRangeReach"],
    ownParams: @["longRangeReach", "longRangeGridIndex"],
    sizes: @[("longRangeReach", ssWorld)],
    raisesCrowd: true,
    substepNeed: snNone),
  cpBodies: CouplingDecl(
    strengthParam: "bodiesStrength",
    unit: ufBodies,
    dormancy: "bodiesOff",
    # bodyIgnitionRate is excluded from ownParams: a body keeps igniting at
    # bodiesStrength 0 (docs/help/35-bodies.md), so it is not this
    # coupling's alone to dim.
    ownParams: @["bodyRadius", "bodyBand", "bodyProximity", "bodyEnclosure",
      "bodyLifetime"],
    sizes: @[("bodyBand", ssWorld), ("bodyRadius", ssWorld)],
    raisesCrowd: true,
    substepNeed: snNone),
]

const RENDER_SIZES*: seq[(string, SizeSpace)] = @[
  ("particleSize", ssScreenPx),
  ("glowRadiusScale", ssScreenPx),
]
  ## Screen-pixel lengths that belong to no coupling: Particle Size and the
  ## glow halo radius.

# How many times the executor runs buildFrame's description in one rendered
# frame, and the two effect-time clamps that hold past SUBSTEPS_MAX.

type
  Retention* {.requiresInit.} = distinct float
    ## The share of a particle's velocity one reference frame keeps: one minus
    ## the friction slider's loss, the retention input stepClock takes.

  LiveValues* = object
    ## What substepPlan reads: the six coupling strengths, and
    ## the coupling parameters each declared substep need consults.
    forces*, fluid*, scent*, deposit*, bodies*, longRange*: float
    maxVelocity*: float
    interactionRadius*: float
    sphRadiusFraction*: float
    sphStiffness*: float
    sphViscosity*: float
    retention*: Retention
    timeScale*: float
    bodyBand*: float
    bodyLive*: bool
      ## body_core.liveSlots(state, now) > 0: whether any body
      ## is a surface this frame's travel could carry a particle through.

  SubstepCountSource* = enum
    ## Which of the two counts the plan's count came from, or that neither
    ## asked for more than one substep. Distinct from SubstepNeedId, which
    ## says what one coupling declares; this says which count won across the
    ## whole plan.
    scNone
    scTravelBound    ## n_T = ceil(maxVelocity * ff / T)
    scCouplingNeed   ## n_c, a coupling's own declared need

  SubstepPlan* = object
    ## What the executor runs this rendered frame: the substep
    ## count, the two effect-time clamps applied past SUBSTEPS_MAX, and
    ## which count asked for it.
    count*: int
    effMaxVelocity*: float
    effStiffness*: float
    effSmoothGain*: float
      ## physics_core.smoothingGain at this frame's substep clock: the
      ## fluid's per-pair smoothing coefficient multiplier.
    source*: SubstepCountSource

const SUBSTEP_STIFFNESS_RATE = SPH_STABILITY_COEFFICIENT / FRAME_DT_REFERENCE
  ## sph_core's stiffness law (SPH_STABILITY_COEFFICIENT * h * substeps / dt)
  ## read per reference frame: one substep of one reference frame holds the
  ## fluid still up to this times the smoothing radius.

func liveStrength(live: LiveValues; coupling: Coupling): float =
  ## The strength that gates one coupling, so the walk below reads the same
  ## number the frame's own gate reads.
  case coupling
  of cpSpecies: live.forces
  of cpFluid: live.fluid
  of cpScent: live.scent
  of cpDeposit: live.deposit
  of cpLongRange: live.longRange
  of cpBodies: live.bodies

func travelBound(live: LiveValues): float =
  ## The length a substep's travel has to stay inside, or zero where no acting
  ## coupling declares one. Only the bodies declare a length: a particle
  ## carried past an enclosing body's band in one substep skips the hold's rise
  ## entirely. With no live body there is no surface to carry it through, so
  ## the band declares nothing. The pair core's repulsion reaches a quarter of
  ## the interaction radius against a per-step travel of twice that, and the
  ## fluid, scent and long range act smoothly over their ranges.
  if acts(live.bodies) and live.bodyLive: live.bodyBand else: 0.0

func substepPlan*(ff: float; live: LiveValues): SubstepPlan =
  ## What this rendered frame runs: count = min(max(n_T, n_c), SUBSTEPS_MAX),
  ## the larger of two asks under the ceiling. The frame factor sets no count
  ## of its own: integrate's step limit holds every frame factor stable on
  ## its own.
  ##   n_T  = ceil(maxVelocity * ff / T), the travel bound, where T is the
  ##          length travelBound above states
  ##   n_c  = what an acting coupling's own substepNeed asks for
  ## Past the ceiling the ask goes unmet, so the two effect-time clamps hold
  ## the bounds instead. Each is a min against the stored value and neither is
  ## written back: below the ceiling the min is the stored value itself, since
  ## n_T <= SUBSTEPS_MAX says exactly that maxVelocity <= T * SUBSTEPS_MAX / ff.
  let bound = travelBound(live)
  let askedByTravel =
    if bound > 0.0 and ff > 0.0:
      max(1.0, ceil(live.maxVelocity * ff / bound))
    else: 1.0
  result.effMaxVelocity =
    if bound > 0.0 and ff > 0.0:
      min(live.maxVelocity, bound * SUBSTEPS_MAX.float / ff)
    else: live.maxVelocity
  result.effStiffness = live.sphStiffness

  var askedByCoupling = 1.0
  for coupling in Coupling:
    if not acts(liveStrength(live, coupling)): continue
    case COUPLINGS[coupling].substepNeed
    of snNone: discard
    of snFluidStiffness:
      let smoothingRadius = live.interactionRadius * live.sphRadiusFraction
      if smoothingRadius > 0.0 and ff > 0.0:
        let holds = SUBSTEP_STIFFNESS_RATE * smoothingRadius
        askedByCoupling = max(askedByCoupling,
          max(1.0, ceil(live.sphStiffness * ff / holds)))
        # The panel's own ceiling comes in too: it is what the served slider
        # offered, and the clamp may not hand the fluid more than that.
        result.effStiffness = min(min(live.sphStiffness,
            stableStiffnessCeiling(smoothingRadius, SUBSTEPS_MAX,
              live.timeScale * SPH_CEILING_REFERENCE_FRAME_SECONDS,
              SPH_STIFFNESS_MAX)),
          holds * SUBSTEPS_MAX.float / ff)

  let asked = max(askedByTravel, askedByCoupling)
  result.count = int(min(asked, SUBSTEPS_MAX.float))

  # nu_max bounds every particle's XSPH-plus-viscosity blend.
  let substepFf = (ff / result.count.float).float32
  let smoothClock = stepClock(substepFf, live.retention.float32)
  let nuMax = live.fluid.float32 * (live.sphViscosity.float32 + SPH_XSPH_EPSILON)
  result.effSmoothGain = smoothingGain(smoothClock, nuMax,
    PRESSURE_STEP_BOUND.float32, LONG_STEP_BOUND.float32).float

  # A tie is named by the more particular asker: a coupling's own declaration
  # over the world's travel bound.
  result.source =
    if asked <= 1.0: scNone
    elif askedByCoupling == asked: scCouplingNeed
    else: scTravelBound

# The clock-derived subset of IntegrationParams (src/gpu/gpu_types.nim): what
# stepClock alone determines from a substep's frame factor and retention,
# plus the long-step bound and the density carry, all read from the same clock so a value computed at a
# different ff or retention than its substep cannot reach the uniform block. webgpu_compute.nim fills the remaining fields
# (world size, particle count, max velocity) from inputs stepClock does not
# take.

type
  IntegrationUniforms* = object
    frameFactor*, retention*, forceGain*: float32
    stepBound*: float32       ## physics_core.longStepB
    densityCarry*: float32    ## physics_core.densityCarry

func integrationUniforms*(ff, retention, smoothFactor: float32):
    IntegrationUniforms =
  ## The uniforms one substep's clock sets, each read from physics_core at
  ## that substep's ff and retention. `smoothFactor` is the density
  ## smoothing's carry per reference frame.
  let clock = stepClock(ff, retention)
  let carry = densityCarry(clock, smoothFactor)
  IntegrationUniforms(
    frameFactor: travel(clock),
    retention: retention(clock),
    forceGain: forceGain(clock),
    stepBound: longStepB(clock,
      PRESSURE_STEP_BOUND.float32, LONG_STEP_BOUND.float32),
    densityCarry: carry)

type
  CrowdOnsetWorld* = object
    ## What the crowd onset reads: the live values the world's own mean
    ## crowd density and the contact floor are measured from.
    particleCount*: int
    interactionRadius*: float
    worldWidth*, worldHeight*: float
    repulsionEnd*: float
      ## The pair law's rest spacing, which the floor's lattice sits at.

func crowdOnset*(world: CrowdOnsetWorld): float =
  ## The crowd density a particle's attraction starts fading at,
  ## max(x_on * mean, floor). The frame recomputes it each frame and writes it
  ## as one uniform, the shape physics_core.crowdOnsetFade reads an onset in.
  crowdOnsetDensity(UnitConfig(
    particleCount: world.particleCount,
    interactionRadius: world.interactionRadius,
    worldWidth: world.worldWidth,
    worldHeight: world.worldHeight,
    repulsionEnd: world.repulsionEnd,
    onsetRatio: CROWD_ONSET_RATIO))
