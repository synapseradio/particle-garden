# The GPU profiler's timestamp slots: one per compute node of the frame and one
# per timed render span. Each member's string is the name the [gpu-profile]
# log line prints.
#
# Pure module: no FFI. Compiles on both the native and JS backends.

type
  Node* = enum
    ## One compute node of the frame; sim_registry's NODES declares each.
    ndGrid = "grid"
    ndPhysics = "physics"
    ndFluid = "fluid"
    ndLongRange = "lr"
    ndDeposit = "deposit"
    ndField = "field"
    ndScent = "scent"
    ndLrForce = "lrforce"
    ndBodies = "bodies"
    ndIntegrate = "integrate"

  RenderSpan* = enum
    spDraw = "draw"
    spPresent = "present"
    spBloom = "bloom"

func slot*(node: Node): int = node.ord

func slot*(span: RenderSpan): int = Node.high.ord + 1 + span.ord

const SLOT_COUNT* = Node.high.ord + 1 + RenderSpan.high.ord + 1
