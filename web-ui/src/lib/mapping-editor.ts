// Pure helpers behind the MIDI mapping editor, reading only fields the boundary
// serves on a MappingRow.

import type { MappingRow, MidiState } from "../garden-api";

// The parameter ids a row's rank orders it on: a write row's target, or every
// axis its registered tour writes. Only these two kinds carry a rank.
export function rowRankTargets(row: MappingRow): string[] {
  switch (row.kind) {
    case "write":
      return [row.writeParamId];
    case "tour":
      return row.axisParamIds;
    default:
      return [];
  }
}

// Parameter ids more than one writer reaches.
export function collidingTargets(rows: MappingRow[]): Set<string> {
  const counts = new Map<string, number>();
  for (const row of rows) {
    for (const target of new Set(rowRankTargets(row))) {
      counts.set(target, (counts.get(target) ?? 0) + 1);
    }
  }
  const colliding = new Set<string>();
  for (const [target, count] of counts) {
    if (count > 1) colliding.add(target);
  }
  return colliding;
}

// A rank matters only where another row writes one of the same parameters.
export function showsRank(row: MappingRow, colliding: Set<string>): boolean {
  return rowRankTargets(row).some((target) => colliding.has(target));
}

const MIDI_CHECKED_STATES: ReadonlySet<MidiState> = new Set([
  "Requesting",
  "Connected",
]);

export function midiConnectChecked(state: MidiState): boolean {
  return MIDI_CHECKED_STATES.has(state);
}

export function rowSummary(row: MappingRow): string {
  switch (row.kind) {
    case "modulate":
      return `${row.source} → ${row.modParamId} (depth ${row.depth.toFixed(2)})`;
    case "write":
      return `${row.source} → ${row.writeParamId} (rank ${row.rank}, ${
        row.jump ? "jump" : "soft takeover"
      })`;
    case "fire":
      return `${row.source} → ${row.actionId} (event ${row.ordinal})`;
    case "touch":
      return `${row.source} → ${row.gridCols}×${row.gridRows} pad from note ${row.baseNote}`;
    case "tour":
      return `${row.source} → ${row.tourId} tour (rank ${row.tourRank})`;
  }
}

export function isUnresolved(row: MappingRow): boolean {
  return !row.resolved;
}
