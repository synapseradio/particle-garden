// One range slider bound to a descriptor. Input events write through setParam
// (clamped, synchronous mirror); release fires commitParam. Acknowledgement
// lights on every input event; settling stays lit until a non-instant horizon
// elapses; dormant dims, shows the line Nim served, and stays fully movable.

import { createMemo, createSignal, For, onCleanup, Show } from "solid-js";
import type { PanelController } from "../state";
import { formatParamValue } from "../lib/format";
import { applySnap } from "../lib/notches";
import { dormantShare, excursionSpan } from "../lib/bounds";
import { horizonMs } from "../lib/acknowledge";

const ACK_MS = 250;

export function ParamSlider(props: { ctrl: PanelController; id: string }) {
  const descriptor = props.ctrl.byId.get(props.id);
  if (!descriptor) return null;
  const value = () => props.ctrl.params[props.id] ?? descriptor.defaultValue;

  const controlDormant = () => props.ctrl.dormantControls[props.id] ?? false;

  const [acknowledged, setAcknowledged] = createSignal(false);
  const [settling, setSettling] = createSignal(false);
  let ackTimer: ReturnType<typeof setTimeout> | undefined;
  let settleTimer: ReturnType<typeof setTimeout> | undefined;
  onCleanup(() => {
    clearTimeout(ackTimer);
    clearTimeout(settleTimer);
  });

  // Held, not strobed, through a drag: each event pushes the fade-out further
  // away.
  const acknowledge = () => {
    setAcknowledged(true);
    clearTimeout(ackTimer);
    ackTimer = setTimeout(() => setAcknowledged(false), ACK_MS);
    const horizon = horizonMs(descriptor.horizon);
    if (horizon > 0) {
      setSettling(true);
      clearTimeout(settleTimer);
      settleTimer = setTimeout(() => setSettling(false), horizon);
    }
  };

  // The stored value keeps its whole envelope, but the simulation runs at the
  // derived bound's live ceiling, so this shades the part of the travel the
  // fluid cannot honour.
  const bound = descriptor.bound;
  const dormant = createMemo(() =>
    bound.kind === "derived"
      ? dormantShare(
          props.ctrl.ceilings[props.id],
          descriptor.min,
          descriptor.max,
        )
      : null,
  );

  // Both the ticks and the magnet read it, so a notch is reached exactly where
  // its tick is drawn on any curve.
  const positionOf = (value: number) =>
    props.ctrl.paramPositionOf(props.id, value);

  // The offset arrives as signed travel, the handle's own coordinate, so it
  // adds to the handle's position with no conversion.
  const excursion = createMemo<[number, number] | null>(() =>
    excursionSpan(positionOf(value()), props.ctrl.excursions[props.id]),
  );

  // Nim asserts every notch is in range; this filter guards against an older
  // app.js.
  const ticks = () =>
    descriptor.notches
      .map((notch) => ({ notch, position: positionOf(notch.value) }))
      .filter((tick) => tick.position >= 0 && tick.position <= 1);

  const write = (raw: number) => {
    props.ctrl.setParam(
      props.id,
      applySnap(raw, descriptor.notches, positionOf),
    );
  };

  return (
    <div
      class="control-group"
      classList={{
        acknowledged: acknowledged(),
        "control-dormant": controlDormant(),
      }}
    >
      <label>
        {descriptor.label}
        <Show when={descriptor.hint}>
          <span class="param-hint"> — {descriptor.hint}</span>
        </Show>
        <Show when={settling()}>
          <span class="param-settling" aria-live="polite">
            settling…
          </span>
        </Show>
        <span class="value-display">
          {formatParamValue(value(), descriptor.kind, descriptor.precision)}
        </span>
      </label>
      <Show when={controlDormant() && descriptor.dormantLine}>
        <p class="param-dormant-line">{descriptor.dormantLine}</p>
      </Show>
      <Show when={bound.kind === "derived" && dormant() !== null}>
        <p class="param-dormant-note">
          {bound.kind === "derived" ? bound.reason : ""}
        </p>
      </Show>
      <div class="slider-track" classList={{ notched: ticks().length > 0 }}>
        <Show when={dormant()}>
          {(share) => (
            <div
              class="slider-dormant"
              style={{ width: `${share() * 100}%` }}
              aria-hidden="true"
            />
          )}
        </Show>
        <Show when={excursion()}>
          {(span) => (
            <div
              class="slider-excursion"
              style={{
                left: `${span()[0] * 100}%`,
                width: `${(span()[1] - span()[0]) * 100}%`,
              }}
              aria-hidden="true"
            />
          )}
        </Show>
        <input
          type="range"
          min={0}
          max={1}
          step={descriptor.positionStep}
          value={props.ctrl.paramPositionOf(props.id, value())}
          onInput={(event) => {
            acknowledge();
            write(
              props.ctrl.paramValueAt(
                props.id,
                parseFloat(event.currentTarget.value),
              ),
            );
          }}
          onPointerDown={() => props.ctrl.dragOverlay(props.id, true)}
          onPointerUp={() => props.ctrl.dragOverlay(props.id, false)}
          onPointerCancel={() => props.ctrl.dragOverlay(props.id, false)}
          onChange={() => {
            props.ctrl.dragOverlay(props.id, false);
            props.ctrl.commitParam(props.id);
          }}
        />
        <Show when={ticks().length > 0}>
          <div class="notch-rail" aria-hidden="true">
            <For each={ticks()}>
              {(tick) => (
                <span
                  class="notch-tick"
                  classList={{
                    active: Math.abs(value() - tick.notch.value) < 1e-9,
                  }}
                  style={{ left: `${(tick.position as number) * 100}%` }}
                  title={`${tick.notch.label} (${formatParamValue(
                    tick.notch.value,
                    descriptor.kind,
                    descriptor.precision,
                  )})`}
                >
                  <span class="notch-label">{tick.notch.label}</span>
                </span>
              )}
            </For>
          </div>
        </Show>
      </div>
    </div>
  );
}
