# Reading and writing a state record by descriptor id: a descriptor id and a
# state field of the same name need no third place declaring they belong
# together.

import ../world/simulation_state
import ../world/render_state
import param_descriptor

func readParamField*[T](record: T; id: string; value: var float): bool =
  ## Read the field of `record` named `id` into `value`; report whether it
  ## exists. Integer fields widen to the panel's one numeric channel.
  for name, field in record.fieldPairs:
    when field is int:
      if name == id:
        value = field.float
        return true
    elif field is float:
      if name == id:
        value = field
        return true
  false

func assignParamField*[T](record: var T; id: string; value: float): bool =
  ## Write `value` into the field of `record` named `id`; report whether it
  ## exists. An int field takes int(value): clampParamValue already rounded a
  ## pkInt parameter.
  for name, field in record.fieldPairs:
    when field is int:
      if name == id:
        field = int(value)
        return true
    elif field is float:
      if name == id:
        field = value
        return true
  false

func storedParamValue*(sim: SimulationState; render: RenderState;
    descriptor: ParamDescriptor): tuple[found: bool, value: float] =
  ## What the user stored for `descriptor`; `found: false` where its store holds
  ## no such record.
  var value = 0.0
  let found =
    case descriptor.store
    of psSimulation: readParamField(sim, descriptor.id, value)
    of psRender: readParamField(render, descriptor.id, value)
    of psPalette, psCamera, psSpeciesChemistry: false
  (found: found, value: if found: value else: 0.0)
