// Where a live ceiling cuts a slider's track, as pure geometry over numbers Nim
// owns.

// The share of the track above a ceiling, 0..1 from the right-hand end; null
// when the ceiling leaves the whole track live, so the caller skips rendering.
// A ceiling at or below the minimum takes the whole track, a real state.
export function dormantShare(
  ceiling: number | undefined,
  min: number,
  max: number,
): number | null {
  if (ceiling === undefined || !Number.isFinite(ceiling)) return null;
  const span = max - min;
  if (!(span > 0)) return null;
  if (ceiling >= max) return null;
  if (ceiling <= min) return 1;
  return (max - ceiling) / span;
}

// The span a live excursion shades from the handle's base position, both in
// track fractions. Null for no excursion, a non-finite one or one that moves
// nothing.
export function excursionSpan(
  basePosition: number,
  offset: number | undefined,
): [number, number] | null {
  if (offset === undefined || !Number.isFinite(offset) || offset === 0) {
    return null;
  }
  const target = basePosition + offset;
  const clamp = (position: number) => Math.min(1, Math.max(0, position));
  return [clamp(Math.min(basePosition, target)), clamp(Math.max(basePosition, target))];
}
