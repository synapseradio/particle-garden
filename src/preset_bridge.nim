## Moves a preset's settings between the stored state records and PresetSettings.

import std/macros
import preset
import ui/state/simulation_state
import ui/state/render_state

const BODIES_SETTINGS = ["bodiesStrength", "bodyRadius", "bodyBand",
  "bodyProximity", "bodyEnclosure", "bodyLifetime", "bodyIgnitionRate"]
  ## Neither captured nor applied: a save writes each as 0, and a load leaves
  ## the live value alone. tests/test_preset.nim holds this as a skipped test.

const COUNT_SETTINGS = ["particleCount", "speciesCount"]
  ## Applied by their own preset apply steps, which clamp and re-seed.

func settingsOf*[T: object](stored: T): PresetSettings =
  ## The settings a preset saves, read by name from `stored`: CONFIG with the
  ## stored simulation and render records mirrored over it.
  static:
    for name, field in default(PresetSettings).fieldPairs:
      when name notin BODIES_SETTINGS:
        var landed = false
        for storedName, storedValue in default(T).fieldPairs:
          when storedValue is typeof(field):
            if storedName == name: landed = true
        if not landed:
          error("PresetSettings." & name & " has no stored field of that " &
            "name and type, so a save would write it as zero")
  for name, field in result.fieldPairs:
    when name notin BODIES_SETTINGS:
      for storedName, storedValue in stored.fieldPairs:
        when storedValue is typeof(field) and storedName == name:
          field = storedValue

func applySettings*(settings: PresetSettings; sim: var SimulationState;
    render: var RenderState) =
  ## Writes `settings` into the records, except the particle and species
  ## counts. Trails switched on at length 0 load at the length the Trails
  ## toggle lifts them to.
  for name, value in settings.fieldPairs:
    when name notin BODIES_SETTINGS and name notin COUNT_SETTINGS:
      for simName, simField in sim.fieldPairs:
        when simField is typeof(value) and simName == name:
          simField = value
      for renderName, renderField in render.fieldPairs:
        when renderField is typeof(value) and renderName == name:
          renderField = value
  sim.forceModel = clamp(settings.forceModel, 0, 1)
  render = render.withTrails(settings.trails)
