// Descriptor group arithmetic. Nim decides group membership; this module reads
// it back. Every group Nim serves is laid out, which
// tests/test_panel_reachability.nim enforces.

import type { ParamArity } from "../garden-api";

export interface GroupedParam {
  id: string;
  group: string;
}

export interface ArityParam {
  id: string;
  arity: ParamArity;
}

export function groupParamIds(
  descriptors: readonly GroupedParam[],
  group: string,
): string[] {
  return descriptors
    .filter((entry) => entry.group === group)
    .map((entry) => entry.id);
}

/**
 * A per-species column holds one value per species, so getParam has no single
 * number for it; the panel reads and writes those cells directly and clamps
 * them through clampParam.
 */
export function scalarParamIds(descriptors: readonly ArityParam[]): string[] {
  return descriptors
    .filter((entry) => entry.arity === "scalar")
    .map((entry) => entry.id);
}
