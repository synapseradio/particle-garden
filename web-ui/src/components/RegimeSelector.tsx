// Buttons that set feed and kill together: a regime is a point in that plane,
// which a notch on either axis alone does not locate. Nim supplies the names,
// coordinates and deposit floor; a button only sends an id. Plain buttons
// rather than a dropdown, so the whole named set is visible at once.

import { For, Show } from "solid-js";
import type { PanelController } from "../state";

export function RegimeSelector(props: { ctrl: PanelController }) {
  const regimes = props.ctrl.api.rdRegimes?.() ?? [];
  if (regimes.length === 0) return null;

  return (
    <div class="control-group">
      <label>
        Regimes
        <span class="param-hint">
          {" "}
          — named settings that produce something; the sliders stay free
          between them
        </span>
      </label>
      <div class="model-selector regime-row">
        <For each={regimes}>
          {(regime) => (
            <button
              class="model-btn"
              classList={{ active: props.ctrl.rdRegime() === regime.id }}
              title={`feed ${regime.feed}, kill ${regime.kill}${
                regime.minDeposit > 0
                  ? ` — needs Secretion at least ${regime.minDeposit} to appear at all`
                  : ""
              }`}
              onClick={() => props.ctrl.applyRdRegime(regime.id)}
            >
              {regime.label}
            </button>
          )}
        </For>
      </div>
      <Show when={props.ctrl.rdRegime() === ""}>
        <div class="regime-note">Between regimes</div>
      </Show>
    </div>
  );
}
