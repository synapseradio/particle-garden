// Bundles the Solid control panel into web/ui-bundle.js (+ ui-bundle.css). A
// script rather than the `bun build` CLI, which cannot load the Babel transform
// from bun-plugin-solid that Solid's JSX needs. main.nim staticReads the
// outputs at compile time, so this runs before `nim c`.
import { SolidPlugin } from "@dschz/bun-plugin-solid";

const result = await Bun.build({
  entrypoints: ["./src/main.tsx"],
  outdir: "../web",
  target: "browser",
  format: "esm",
  minify: true,
  naming: { entry: "ui-bundle.[ext]", asset: "ui-bundle.[ext]" },
  plugins: [SolidPlugin({ generate: "dom", hydratable: false })],
});

if (!result.success) {
  for (const log of result.logs) console.error(log);
  process.exit(1);
}
for (const artifact of result.outputs) {
  console.log(`built ${artifact.path} (${artifact.size} bytes)`);
}
