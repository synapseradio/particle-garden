# SimConfig composes the typed tunable records, SimulationState and RenderState.
# Couplings are derived, not stored: a stored copy could disagree with the six
# simulation parameters and dispatch a pass whose strength is zero, or skip one
# whose strength is not. worldCouplings only notifies the executor that the
# frame needs rebuilding.

import observable
import ../gpu/sim_registry
import ../world/simulation_state
import ../world/render_state

export observable, sim_registry, simulation_state, render_state

type
  SimConfig* = object
    ## Every live tunable, as one typed record.
    simulation*: SimulationState
    render*: RenderState

func defaultSimConfig*(): SimConfig =
  SimConfig(
    simulation: initSimulationState(),
    render: initRenderState()
  )

func couplingsOf*(simulation: SimulationState): WorldCouplings =
  ## What this world couples, read off the parameters that already say so.
  ## Each strength is the number its shader multiplies by, so a zero strength
  ## and a pass contributing nothing are the same statement, which lets
  ## buildFrame skip on it.
  WorldCouplings(
    forces: CouplingStrength(simulation.forceStrength),
    fluid: CouplingStrength(simulation.fluidStrength),
    deposit: CouplingStrength(simulation.rdDeposit),
    fieldForce: CouplingStrength(simulation.rdFieldForce),
    bodies: CouplingStrength(simulation.bodiesStrength),
    longRange: CouplingStrength(simulation.longRangeStrength)
  )

## The couplings the executor last acted on. A write whose zeros are unchanged
## costs nothing: webgpu_compute compares before rebuilding.
var worldCouplings* = newObservable(couplingsOf(initSimulationState()))
