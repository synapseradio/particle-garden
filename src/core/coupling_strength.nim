# ==============================================================================
#
# How strongly the world couples one contribution, and `acts`, the one test of
# whether that coupling contributes at all. The type borrows no comparison, so
# a strength compared to zero, to a threshold or to another strength does not
# compile anywhere: a pass gated on anything but `acts` would run at zero or
# skip at a tiny nonzero value.
#
# Used by:
#   - src/gpu/sim_registry.nim (WorldCouplings, LiveValues and the frame's gate)
#   - src/core/balance_core.nim (the oracle's fluid gate)
#
# ==============================================================================

type
  CouplingStrength* = distinct float
    ## The number a coupling's shader multiplies its whole output by.

func acts*(strength: CouplingStrength): bool =
  ## Whether a coupling contributes at all: exactly when its strength is not
  ## zero.
  strength.float != 0.0

func `*`*(strength: CouplingStrength; factor: float): float =
  ## The strength scaling a contribution.
  strength.float * factor

func `*`*(strength: CouplingStrength; factor: float32): float32 =
  ## The strength scaling a contribution in the shader's f32.
  strength.float.float32 * factor

static:
  doAssert not compiles(CouplingStrength(0.0) == CouplingStrength(0.0)) and
    not compiles(CouplingStrength(0.0) != 0.0) and
    not compiles(0.0 == CouplingStrength(0.0)) and
    not compiles(CouplingStrength(0.0) > 0.0) and
    not compiles(CouplingStrength(0.0) <= 0.0) and
    not compiles(CouplingStrength(0.0) < CouplingStrength(0.0)),
    "a coupling strength compares only through acts; a borrowed comparison " &
    "lets a pass gate on its own threshold"
