# Tests

A test here fails only when a behavior someone relies on breaks: a promise at a module's exposed
interface, an agreement between two sources of one fact, or an outcome the panel or the world
shows. A refactor that keeps every such behavior keeps every test green. Each test file opens with
a header saying what it holds.

## Kinds, ranked by what a failure means

- **Relation**: two sources of one fact agree, such as the preset clamps and the ranges in `config_ranges.nim`. A
  failure means drift.
- **Property**: an identity, range, monotonicity or conservation law holds over a class of inputs.
  A failure means broken behavior for that class.
- **Sequence**: an order is pinned, only where the order is itself the contract, such as the
  passes a frame runs or the preset apply order.
- **Warranted fixture**: a literal value, only with an authority outside the code, such as an
  analytic kernel normalization or a published Gray-Scott regime. The test cites it.
- **Gate**: a sweep over source or docs, such as `test_no_modes.nim` or `test_help_content.nim`.
  Every gate that reads the filesystem asserts its subject is non-empty, which
  `test_meta_vacuity.nim` holds.

A scalar pinned without an outside authority restates its source, and fails only when someone
retypes the number.

Several modules test a **reference oracle**: a pure Nim mirror of math that runs in WGSL, where no
native test reaches the shader. Which mirrors exist, and which the app also reads as the source of
a uniform, is the Reference oracles section of [docs/enforcement.md](../docs/enforcement.md).

## Browser-Dependent Code

No test runs against WebGPU, the DOM, or the FFI bindings. Every Nim module the suite reaches
compiles natively, so logic that can leave the browser surface moves into a pure module and is
tested there. The bindings themselves are checked by the application build and by in-app runs.

## Layout

- `tests/*.nim`: the native suite. `test_all.nim` imports each module and discards its marker
  constant; `--warningAsError:UnusedImport` fails the build on an import whose marker goes unread.
  `coupling_space.nim` is a shared fixture with no suite of its own.
- `web-ui/test/`: the TypeScript suite, panel-side logic with no Nim owner.
- `tests/shell/`: the bats suite for `enter`, `leave` and `tools/garden.sh`; its own README covers
  setup and tags.

## Running

`just check` runs five stages: `shaders`, `test` (the native suite), `test-ui` (`bun test` over
`web-ui/test/`), `test-shell` (`bats tests/shell`), and `lint-shell` (shellcheck over the onboarding
scripts). `shaders` runs first because a native test reads the bundled `web/shaders/*.wgsl`.

One native module runs alone with `nim c -r --hints:off <quality_flags> tests/<module>.nim`, with
`quality_flags` copied from the `justfile`; without them a module can pass here and fail `just test`.

Run the suites through `just`, never `nimble test`: nimble 0.22.x exits 0 when the task it ran
failed.
