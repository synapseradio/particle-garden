// localStorage bookkeeping for saved presets. Nim owns the schema, validation
// and apply order; this module reads and writes under the keys
// src/world/preset_store_core.nim defines, so presets saved by earlier builds
// keep working. The index is a JSON array of names under keys.indexKey;
// malformed JSON, a non-array root or a non-string element degrades to an empty
// list.

import type { PresetKeys } from "../garden-api";

export interface StringStorage {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

export function parseIndexJson(text: string | null): string[] {
  if (text === null) return [];
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  if (!parsed.every((entry) => typeof entry === "string")) return [];
  return parsed;
}

export function indexToJson(names: string[]): string {
  return JSON.stringify(names);
}

export function addToIndex(names: string[], name: string): string[] {
  return names.includes(name) ? names : [...names, name];
}

export function readIndex(storage: StringStorage, keys: PresetKeys): string[] {
  return parseIndexJson(storage.getItem(keys.indexKey));
}

export function presetStorageKey(keys: PresetKeys, name: string): string {
  return keys.prefix + name;
}

export function readPreset(
  storage: StringStorage,
  keys: PresetKeys,
  name: string,
): string | null {
  return storage.getItem(presetStorageKey(keys, name));
}

export function writePreset(
  storage: StringStorage,
  keys: PresetKeys,
  name: string,
  presetJson: string,
): void {
  storage.setItem(presetStorageKey(keys, name), presetJson);
  const updated = addToIndex(readIndex(storage, keys), name);
  storage.setItem(keys.indexKey, indexToJson(updated));
}

export function presetExists(
  storage: StringStorage,
  keys: PresetKeys,
  name: string,
): boolean {
  return storage.getItem(presetStorageKey(keys, name)) !== null;
}

export function nameIsReserved(keys: PresetKeys, name: string): boolean {
  // A name composing to the index's own key would let a preset overwrite the
  // index.
  return presetStorageKey(keys, name) === keys.indexKey;
}
