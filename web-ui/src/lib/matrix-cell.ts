// The matrix cell's edit-state machine, pure so tests need no DOM. An edit
// belongs to the user until commit: intermediate text such as "", "-" and "0."
// is held as typed, and only commit parses, clamps and writes.

export type MatrixEdit = { row: number; col: number; text: string } | null;

/** An external matrix update refreshes the grid without touching what the user is typing. */
export function editText(
  edit: MatrixEdit,
  row: number,
  col: number,
  liveText: string,
): string {
  if (edit && edit.row === row && edit.col === col) return edit.text;
  return liveText;
}

/** Null when the text holds no number: the commit reverts to the live value instead of writing. */
export function commitValue(
  text: string,
  clamp: (value: number) => number,
): number | null {
  const parsed = parseFloat(text);
  if (Number.isNaN(parsed)) return null;
  return clamp(parsed);
}
