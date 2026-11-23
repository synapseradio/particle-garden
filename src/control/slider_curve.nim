# Maps a handle position in [0, 1] to a parameter value and back, so the panel
# computes no mapping and setParam's clamp never disagrees with the handle.
# valueAt and positionOf are mutual inverses on the descriptor's step lattice:
# valueAt lands on it, positionOf is continuous. Both read the bounds the
# caller says are served (`boundMin`/`boundMax` default to the descriptor's
# envelope), so position means "fraction of the reachable track" at every
# ceiling.

import std/math

import param_descriptor

func servedInterval(descriptor: ParamDescriptor;
    boundMin, boundMax: float): tuple[lo, hi: float] =
  (
    lo: (if boundMin.isNaN: descriptor.minValue else: boundMin),
    hi: (if boundMax.isNaN: descriptor.maxValue else: boundMax))

func snapToLattice(descriptor: ParamDescriptor;
    value, lo, hi: float): float =
  ## The nearest position the slider can land on: the step lattice anchored at
  ## the envelope minimum, clamped to the served interval.
  if descriptor.step <= 0.0:
    return clamp(value, lo, hi)
  let stepped = descriptor.minValue +
    round((value - descriptor.minValue) / descriptor.step) * descriptor.step
  clamp(stepped, lo, hi)

func valueAt*(descriptor: ParamDescriptor; position: float;
    boundMin = NaN; boundMax = NaN): float =
  let (lo, hi) = servedInterval(descriptor, boundMin, boundMax)
  if hi <= lo:
    return lo
  let travel = clamp(position, 0.0, 1.0)
  let raw =
    case descriptor.curve
    of cLinear:
      lo + travel * (hi - lo)
    of cLog:
      # param_descriptor's static gate holds lo above zero for cLog.
      lo * pow(hi / lo, travel)
    of cPower:
      lo + (hi - lo) * pow(travel, descriptor.curveExponent)
  snapToLattice(descriptor, raw, lo, hi)

func positionStep*(descriptor: ParamDescriptor): float =
  ## The uniform position increment that walks the value lattice under cLinear;
  ## under a warp, a fine-enough handle granularity.
  if descriptor.step > 0.0 and descriptor.maxValue > descriptor.minValue:
    descriptor.step / (descriptor.maxValue - descriptor.minValue)
  else:
    0.01

func positionOf*(descriptor: ParamDescriptor; value: float;
    boundMin = NaN; boundMax = NaN): float =
  ## Where on the track a value sits. Rounding belongs to the value direction
  ## alone, or the pair stops being inverses.
  let (lo, hi) = servedInterval(descriptor, boundMin, boundMax)
  if hi <= lo:
    return 0.0
  let clamped = clamp(value, lo, hi)
  case descriptor.curve
  of cLinear:
    (clamped - lo) / (hi - lo)
  of cLog:
    ln(clamped / lo) / ln(hi / lo)
  of cPower:
    pow((clamped - lo) / (hi - lo), 1.0 / descriptor.curveExponent)
