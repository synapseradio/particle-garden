// Stats readouts fed by the gardenAPI push stream. A GPU row shows "-" until a
// nonzero timestamp-query measurement arrives, and while its pass contributes
// nothing: the frame leaves a coupling's passes out at zero strength.

import type { PanelController } from "../state";
import { formatMs, formatWithThousands } from "../lib/format";

export function StatsPanel(props: { ctrl: PanelController }) {
  const stats = props.ctrl.stats;
  const gpu = (value: number | undefined) =>
    value === undefined || value === 0 ? "-" : formatMs(value, 2);
  return (
    <div class="stats">
      <div>FPS: <span>{stats()?.fps ?? 0}</span></div>
      <div>
        Particles: <span>{formatWithThousands(stats()?.particleCount ?? 0)}</span>
      </div>
      <div>Frame: <span>{formatMs(stats()?.workerTimeMs ?? 0, 1)}</span>ms</div>
      <div>GPU grid: <span>{gpu(stats()?.gpuGridMs)}</span>ms</div>
      <div>GPU field: <span>{gpu(stats()?.gpuFieldMs)}</span>ms</div>
      <div>GPU physics: <span>{gpu(stats()?.gpuPhysicsMs)}</span>ms</div>
      <div>GPU long range: <span>{gpu(stats()?.gpuLongRangeMs)}</span>ms</div>
      <div>GPU bodies: <span>{gpu(stats()?.gpuBodiesMs)}</span>ms</div>
      <div>GPU draw: <span>{gpu(stats()?.gpuDrawMs)}</span>ms</div>
      <div>GPU present: <span>{gpu(stats()?.gpuPresentMs)}</span>ms</div>
    </div>
  );
}
