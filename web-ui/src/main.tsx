// Mounts the Solid control panel at #ui-root. Nothing mounts when gardenAPI is
// missing, which means app.js, loaded first, failed to evaluate.
import { render } from "solid-js/web";
import { createPanelController } from "./state";
import { Panel } from "./components/Panel";
import "./ui.css";

const root = document.getElementById("ui-root");
const api = window.gardenAPI;

if (root && api) {
  const ctrl = createPanelController(api);
  render(() => <Panel ctrl={ctrl} />, root);
}
