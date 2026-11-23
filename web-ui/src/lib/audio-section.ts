// Pure helpers behind the Audio section: which states hold the Listen switch
// checked, and the onset indicator's level. Nim owns every threshold and
// feature value.

import type { AudioSample, ListenState } from "../garden-api";

const CHECKED_STATES: ReadonlySet<ListenState> = new Set([
  "Requesting",
  "Connected",
  "Silent",
]);

export function listenChecked(state: ListenState): boolean {
  return CHECKED_STATES.has(state);
}

export function onsetLevel(sample: AudioSample): number {
  return sample.onset ?? 0;
}
