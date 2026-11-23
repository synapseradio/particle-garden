# The corners of the coupling-strength space: buildFrame asks only whether each strength
# is zero, so these sixty-four worlds are the whole frame space.

import ../src/gpu/sim_registry

const
  COUPLING_OFF* = CouplingStrength(0.0)
  COUPLING_ON* = CouplingStrength(1.0)
    ## Any nonzero value; the frame path cannot tell it from 0.08 or 150.

const ALL_COUPLINGS* = block:
  var combinations: seq[WorldCouplings]
  for forces in [COUPLING_OFF, COUPLING_ON]:
    for fluid in [COUPLING_OFF, COUPLING_ON]:
      for deposit in [COUPLING_OFF, COUPLING_ON]:
        for fieldForce in [COUPLING_OFF, COUPLING_ON]:
          for bodies in [COUPLING_OFF, COUPLING_ON]:
            for longRange in [COUPLING_OFF, COUPLING_ON]:
              combinations.add WorldCouplings(forces: forces, fluid: fluid,
                deposit: deposit, fieldForce: fieldForce, bodies: bodies,
                longRange: longRange)
  combinations

const FULLY_COUPLED* = WorldCouplings(forces: COUPLING_ON, fluid: COUPLING_ON,
  deposit: COUPLING_ON, fieldForce: COUPLING_ON, bodies: COUPLING_ON,
  longRange: COUPLING_ON)

const UNCOUPLED* = WorldCouplings(forces: COUPLING_OFF, fluid: COUPLING_OFF,
  deposit: COUPLING_OFF, fieldForce: COUPLING_OFF, bodies: COUPLING_OFF,
  longRange: COUPLING_OFF)
