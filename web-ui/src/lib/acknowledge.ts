// Times the settling indicator, which stays lit until a control's declared
// response horizon elapses.

export type Horizon = "instant" | "settling" | "structural";

/** Milliseconds after a move that the world's response may still arrive; instant needs no indicator. */
export function horizonMs(horizon: Horizon): number {
  if (horizon === "settling") return 1200;
  if (horizon === "structural") return 4000;
  return 0;
}

/** `movedAt` is null for a control never moved. */
export function settlingActive(
  movedAt: number | null,
  horizon: Horizon,
  now: number,
): boolean {
  if (movedAt === null) return false;
  return now - movedAt < horizonMs(horizon);
}
