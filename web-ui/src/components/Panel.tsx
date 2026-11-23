// The control panel: sections, control order and button rows. Nim decides what
// a group contains; this file decides only where each group sits.
// tests/test_panel_reachability.nim reads this file and fails on any descriptor
// it places neither by id nor by group.

import { createSignal, For, onCleanup, Show } from "solid-js";
import type { PanelController } from "../state";
import { groupParamIds } from "../lib/param-groups";
import { Section } from "./Section";
import { HelpPanel } from "./HelpPanel";
import { ParamSlider } from "./ParamSlider";
import { MatrixEditor } from "./MatrixEditor";
import { RegimeSelector } from "./RegimeSelector";
import { ChemistryEditor } from "./ChemistryEditor";
import { PresetsSection } from "./PresetsSection";
import { AudioSection } from "./AudioSection";
import { MidiSection } from "./MidiSection";
import { StatsPanel } from "./StatsPanel";

// The camera zoom is written from outside the panel (the wheel, the zero key
// and the drift all run on the Nim side), which has no way to push at the
// panel, so it is read on mount and then polled. Section unmounts its content
// while closed, so the timer lives as long as the slider it feeds.
const CAMERA_POLL_MS = 250;

function CameraSection(props: { ctrl: PanelController }) {
  props.ctrl.syncParam("cameraZoom");
  const timer = setInterval(
    () => props.ctrl.syncParam("cameraZoom"),
    CAMERA_POLL_MS,
  );
  onCleanup(() => clearInterval(timer));
  return (
    <>
      <ParamSlider ctrl={props.ctrl} id="cameraZoom" />
      <div class="control-group">
        <label class="toggle-label">
          <input
            type="checkbox"
            checked={props.ctrl.cameraDrift()}
            onChange={(event) =>
              props.ctrl.setCameraDrift(event.currentTarget.checked)
            }
          />
          Drift
          <span class="param-hint">
            {" "}
            — the camera tours the world on its own
          </span>
        </label>
      </div>
      <ParamSlider ctrl={props.ctrl} id="cameraDriftSpeed" />
    </>
  );
}

export function Panel(props: { ctrl: PanelController }) {
  const ctrl = props.ctrl;
  const [collapsed, setCollapsed] = createSignal(false);
  const toggleCollapsed = () => setCollapsed(!collapsed());
  const [helpOpen, setHelpOpen] = createSignal(false);
  const [audioOpen, setAudioOpen] = createSignal(false);
  const [midiOpen, setMidiOpen] = createSignal(false);

  // "?" opens help from anywhere except a text edit in progress.
  const onKey = (event: KeyboardEvent) => {
    const tag = (event.target as HTMLElement | null)?.tagName;
    if (event.key === "?" && tag !== "INPUT" && tag !== "TEXTAREA") {
      setHelpOpen(true);
    }
  };
  document.addEventListener("keydown", onKey);
  onCleanup(() => document.removeEventListener("keydown", onKey));

  const groupIds = (group: string) => groupParamIds(ctrl.descriptors, group);

  return (
    <div class="controls" classList={{ collapsed: collapsed() }}>
      <button class="collapse-btn" onClick={toggleCollapsed}>
        {collapsed() ? "+" : "−"}
      </button>
      <h1>
        •🧬•
        <button class="collapse-btn" onClick={toggleCollapsed}>
          🦠
        </button>
        <button
          class="collapse-btn help-btn"
          title="Help (?)"
          onClick={() => setHelpOpen(true)}
        >
          ?
        </button>
      </h1>
      <HelpPanel ctrl={ctrl} open={helpOpen()} onClose={() => setHelpOpen(false)} />

      <div class="controls-content">
        <For
          each={[
            "particleCount",
            "speciesCount",
            "interactionRadius",
            "forceStrength",
            "crowdingStrength",
            "friction",
            "timeScale",
            "ruleWildness",
          ]}
        >
          {(id) => <ParamSlider ctrl={ctrl} id={id} />}
        </For>

        {/* The force weather sits under the sliders it moves. */}
        <div class="control-group">
          <label class="toggle-label">
            <input
              type="checkbox"
              checked={ctrl.forceWeather()}
              onChange={(event) =>
                ctrl.setForceWeather(event.currentTarget.checked)
              }
            />
            Force Weather
            <span class="param-hint">
              {" "}
              — the forces tour their waypoints on their own
            </span>
          </label>
        </div>
        <Show when={ctrl.forceWeather()}>
          <ParamSlider ctrl={ctrl} id="forceWeatherSpeed" />
        </Show>

        <div class="button-row">
          <button onClick={() => ctrl.randomizeMatrix()}>🎲 New Rules</button>
          <button onClick={() => ctrl.resetParticles()}>↺ Reset</button>
          <button
            class="secondary"
            classList={{ active: ctrl.trails() }}
            onClick={() => ctrl.setTrails(!ctrl.trails())}
          >
            Trails
          </button>
        </div>

        <Show when={ctrl.trails()}>
          <div class="trail-settings">
            <ParamSlider ctrl={ctrl} id="trailLength" />
          </div>
        </Show>

        <ParamSlider ctrl={ctrl} id="particleSize" />

        <Section title="Glow">
          <For each={groupIds("glow")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
        </Section>

        <Section title="Bloom & Grade">
          <For each={groupIds("bloom")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
        </Section>

        {/* Last of the view controls. Its notches name the scales worth
            stopping at, which a wheel gesture cannot offer. */}
        <Section title="Camera">
          <CameraSection ctrl={ctrl} />
        </Section>

        <ParamSlider ctrl={ctrl} id="maxVelocity" />

        <Section title="Force Model">
          <div class="control-group model-selector">
            <button
              class="model-btn"
              classList={{ active: ctrl.forceModel() === 0 }}
              onClick={() => ctrl.setForceModel(0)}
            >
              Polynomial
            </button>
            <button
              class="model-btn"
              classList={{ active: ctrl.forceModel() === 1 }}
              onClick={() => ctrl.setForceModel(1)}
            >
              Exponential
            </button>
          </div>
          <Show when={ctrl.forceModel() === 0}>
            <For each={groupIds("force-polynomial")}>
              {(id) => <ParamSlider ctrl={ctrl} id={id} />}
            </For>
          </Show>
          <Show when={ctrl.forceModel() === 1}>
            <For each={groupIds("force-exponential")}>
              {(id) => <ParamSlider ctrl={ctrl} id={id} />}
            </For>
          </Show>
        </Section>

        {/* Fluid strength leads its group: the knob that decides whether there
            is a fluid sits above the knobs that shape it. */}
        <Section title="SPH Fluid">
          <For each={groupIds("fluid")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
        </Section>

        {/* Bodies are invisible; the crowd's motion around one is all a player
            sees. The strength leads the group, as the fluid's does. */}
        <Section title="Bodies">
          <For each={groupIds("bodies")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
        </Section>

        {/* At zero strength the mesh never solves, so the reach and mesh size
            below are adjustments to a coupling already on. */}
        <Section title="Long Range">
          <For each={groupIds("long-range")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
        </Section>

        <Section title="Reaction-Diffusion">
          {/* Regimes first: they lead someone who does not know the literature
              to the living settings, and the sliders below read as adjustments
              to a named starting point. */}
          <RegimeSelector ctrl={ctrl} />
          <div class="control-group">
            <label class="toggle-label">
              <input
                type="checkbox"
                checked={ctrl.climateDrift()}
                onChange={(event) =>
                  ctrl.setClimateDrift(event.currentTarget.checked)
                }
              />
              Weather
              <span class="param-hint">
                {" "}
                — the climate tours the regimes on its own
              </span>
            </label>
          </div>
          <For each={groupIds("rd")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
          <div class="control-group model-selector">
            {/* Deliberate, never automatic: the field otherwise lights only
                where colonies deposit. */}
            <button
              class="model-btn"
              onClick={() => ctrl.api.reseedField?.()}
              title="Scatter a pattern across the field by hand, instead of waiting for colonies to grow one"
            >
              ✦ Scatter Spores
            </button>
          </div>
        </Section>

        <MatrixEditor ctrl={ctrl} />

        {/* Beside the attraction matrix: secretion and field steering are
            per-species numbers of the same kind. */}
        <ChemistryEditor ctrl={ctrl} ids={groupIds("chemistry")} />

        <Section title="Palette">
          <div class="control-group model-selector">
            <For each={ctrl.api.paletteSchemes()}>
              {(scheme) => (
                <button
                  class="model-btn"
                  classList={{
                    active:
                      !ctrl.paletteCustom() &&
                      ctrl.paletteScheme() === scheme.id,
                  }}
                  onClick={() => ctrl.setPaletteScheme(scheme.id)}
                >
                  {scheme.label}
                </button>
              )}
            </For>
          </div>
          <For each={groupIds("palette")}>
            {(id) => <ParamSlider ctrl={ctrl} id={id} />}
          </For>
        </Section>

        <Section title="MIDI" onOpenChange={setMidiOpen}>
          <MidiSection ctrl={ctrl} active={midiOpen() && !collapsed()} />
        </Section>

        <Section title="Audio" onOpenChange={setAudioOpen}>
          <AudioSection ctrl={ctrl} active={audioOpen() && !collapsed()} />
        </Section>

        <Section title="Presets">
          <PresetsSection ctrl={ctrl} />
        </Section>

        <StatsPanel ctrl={ctrl} />
      </div>
    </div>
  );
}
