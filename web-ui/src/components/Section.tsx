// Sections start collapsed unless the caller opens them. defaultOpen is read
// once, at mount: sections stay mounted, so a manual toggle sticks until reload.

import { createEffect, createSignal, Show, type JSX } from "solid-js";

export function Section(props: {
  title: string;
  defaultOpen?: boolean;
  onOpenChange?: (open: boolean) => void;
  children: JSX.Element;
}) {
  const [open, setOpen] = createSignal(props.defaultOpen ?? false);
  createEffect(() => props.onOpenChange?.(open()));
  return (
    <div class="control-section">
      <button class="section-header" onClick={() => setOpen(!open())}>
        {props.title} <span class="section-toggle">{open() ? "−" : "+"}</span>
      </button>
      <Show when={open()}>
        <div class="section-content">{props.children}</div>
      </Show>
    </div>
  );
}
