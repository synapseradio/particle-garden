// Notch geometry and snapping. Every distance is measured in travel, the [0, 1]
// the handle moves through, not in value: under a curve equal value distances
// buy unequal travel, and a magnet measured in value would grip hard where the
// curve is dense. The conversion is the boundary's, handed in as positionOf.

import type { ParamNotch } from "../garden-api";

// How close a drag must come to a notch to snap, as a fraction of full travel;
// 1.5% is roughly a handle-width at typical panel sizes. A soft magnet:
// dragging past the pull still reaches values between notches.
export const SNAP_FRACTION = 0.015;

// A notch never pulls further than this fraction of the distance to its nearest
// neighbour, capped below 0.5 so two pulls never meet; a flat pull could
// exceed the gap between close notches and make the span unreachable
// (reachability property test in notches.test.ts).
const NEIGHBOUR_PULL_FRACTION = 0.4;

// Ties go to the earlier notch in the served order, so a drag between two
// equidistant notches does not flicker.
export function snapTarget(
  raw: number,
  notches: readonly ParamNotch[],
  positionOf: (value: number) => number,
): ParamNotch | null {
  const rawPosition = positionOf(raw);
  // Without a position there is nothing to snap against.
  if (!Number.isFinite(rawPosition)) return null;
  let best: ParamNotch | null = null;
  let bestDistance = Infinity;
  for (const { notch, position, nearest } of withNeighbours(
    notches,
    positionOf,
  )) {
    const distance = Math.abs(position - rawPosition);
    if (distance >= bestDistance) continue;
    if (distance <= effectivePull(nearest)) {
      best = notch;
      bestDistance = distance;
    }
  }
  return best;
}

// Memoized on the notch array, which the descriptor hands over once and never
// mutates: a drag asks on every input event. One array belongs to one
// descriptor and its curve, so a hit carries that descriptor's positions. The
// WeakMap holds no array past its descriptor.
type NotchNeighbour = { notch: ParamNotch; position: number; nearest: number };

const neighbourCache = new WeakMap<readonly ParamNotch[], NotchNeighbour[]>();

function withNeighbours(
  notches: readonly ParamNotch[],
  positionOf: (value: number) => number,
): NotchNeighbour[] {
  const cached = neighbourCache.get(notches);
  if (cached !== undefined) return cached;
  const placed = notches.map((notch) => ({
    notch,
    position: positionOf(notch.value),
  }));
  const paired = placed.map(({ notch, position }) => {
    let nearest = Infinity;
    for (const other of placed) {
      if (other.notch === notch) continue;
      nearest = Math.min(nearest, Math.abs(other.position - position));
    }
    return { notch, position, nearest };
  });
  neighbourCache.set(notches, paired);
  return paired;
}

// A lone notch has no neighbour to cap against and keeps the whole magnet.
function effectivePull(nearest: number): number {
  if (!Number.isFinite(nearest)) return SNAP_FRACTION;
  return Math.min(SNAP_FRACTION, nearest * NEIGHBOUR_PULL_FRACTION);
}

export function applySnap(
  raw: number,
  notches: readonly ParamNotch[],
  positionOf: (value: number) => number,
): number {
  return snapTarget(raw, notches, positionOf)?.value ?? raw;
}
