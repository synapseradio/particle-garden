# `acts` is the one test of whether a coupling contributes. The type borrows no
# comparison, so gating on anything else would run a pass at zero or skip it at
# a tiny nonzero value.

type
  CouplingStrength* = distinct float
    ## The number a coupling's shader multiplies its whole output by.

func acts*(strength: CouplingStrength): bool =
  strength.float != 0.0

func `*`*(strength: CouplingStrength; factor: float): float =
  strength.float * factor

func `*`*(strength: CouplingStrength; factor: float32): float32 =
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
