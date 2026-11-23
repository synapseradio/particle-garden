# A dormant control dims, names its missing precondition, and stays movable.
# A predicate's meaning is review-enforced; the native suite checks only that
# its declared names exist. A strength's own control declares none: the slider
# at zero is the way back.

import std/tables
import ../core/coupling_strength
import ../world/palette

type
  DormancyPredicate* = object
    id*: string
    line*: string
    simFields*: seq[string]
    renderFields*: seq[string]
    statsFields*: seq[string]   ## World signals from the pushed stats stream.
    paletteFields*: seq[string]
    eval*: proc (values: Table[string, float]): bool {.nimcall, noSideEffect.}
      ## True means DORMANT. The table is keyed by the declared field names;
      ## booleans arrive as 0.0 / 1.0.

const StatsWorldSignals* = ["fieldAliveCells"]
  ## World signals the stats push carries.

func subcriticalClimate*(feed, kill: float): bool =
  ## F < 4(F+k)^2: no nontrivial fixed point, so a pattern must be nucleated
  ## by deposits — feed and kill alone cannot light the field.
  feed < 4.0 * (feed + kill) * (feed + kill)

func evalBloomOff(values: Table[string, float]): bool =
  values["bloomIntensity"] == 0.0

func evalForceOff(values: Table[string, float]): bool =
  not acts(CouplingStrength(values["forceStrength"]))

func evalFluidOff(values: Table[string, float]): bool =
  not acts(CouplingStrength(values["fluidStrength"]))

func evalLongRangeOff(values: Table[string, float]): bool =
  not acts(CouplingStrength(values["longRangeStrength"]))

func evalDepositOff(values: Table[string, float]): bool =
  not acts(CouplingStrength(values["rdDeposit"]))

func evalTropismOff(values: Table[string, float]): bool =
  not acts(CouplingStrength(values["rdFieldForce"]))

func evalBodiesOff(values: Table[string, float]): bool =
  not acts(CouplingStrength(values["bodiesStrength"]))

func evalCameraDriftOff(values: Table[string, float]): bool =
  values["cameraDrift"] == 0.0

func evalPaletteFixed(values: Table[string, float]): bool =
  values["scheme"] == ord(psOpenColor).float

func evalFieldSubcritical(values: Table[string, float]): bool =
  ## Both terms matter: the named regimes sit subcritical, so the line speaks
  ## only while the field is dark; crossing into F >= 4(F+k)^2 wakes the pair
  ## before anything ignites.
  values["fieldAliveCells"] == 0.0 and
    subcriticalClimate(values["rdFeed"], values["rdKill"])

proc dormancyRegistry*(): Table[string, DormancyPredicate] =
  result = {
    "bloomOff": DormancyPredicate(id: "bloomOff",
      line: "Bloom is off",
      renderFields: @["bloomIntensity"], eval: evalBloomOff),
    "forceOff": DormancyPredicate(id: "forceOff",
      line: "the species force is off",
      simFields: @["forceStrength"], eval: evalForceOff),
    "fluidOff": DormancyPredicate(id: "fluidOff",
      line: "the world has no fluid",
      simFields: @["fluidStrength"], eval: evalFluidOff),
    "longRangeOff": DormancyPredicate(id: "longRangeOff",
      line: "the mesh pulls nothing",
      simFields: @["longRangeStrength"], eval: evalLongRangeOff),
    "depositOff": DormancyPredicate(id: "depositOff",
      line: "nothing deposits into the field",
      simFields: @["rdDeposit"], eval: evalDepositOff),
    "tropismOff": DormancyPredicate(id: "tropismOff",
      line: "the field pushes nothing",
      simFields: @["rdFieldForce"], eval: evalTropismOff),
    "bodiesOff": DormancyPredicate(id: "bodiesOff",
      line: "no body's push reaches the world",
      simFields: @["bodiesStrength"], eval: evalBodiesOff),
    "cameraDriftOff": DormancyPredicate(id: "cameraDriftOff",
      line: "the camera holds still",
      renderFields: @["cameraDrift"], eval: evalCameraDriftOff),
    "paletteFixed": DormancyPredicate(id: "paletteFixed",
      line: "the scheme is Open Color",
      paletteFields: @["scheme"], eval: evalPaletteFixed),
    "fieldSubcritical": DormancyPredicate(id: "fieldSubcritical",
      line: "nothing has ignited yet",
      simFields: @["rdFeed", "rdKill"],
      statsFields: @["fieldAliveCells"], eval: evalFieldSubcritical),
  }.toTable
