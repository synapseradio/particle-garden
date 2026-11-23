# Particle Garden

Particle Garden is an instrument to map expression into life. It runs one world in which several
systems of forces act visibly on the same matter at once in competition without the world
changing kind. User gestures and interaction alter what nature permits, and life answers by
igniting forms previously unmanifested. Particle Garden aims to be an instrument played visually,
in harmony with others, seeding the world and revealing life's answer in cadence and cascade.

## Read first

- [docs/engineering-principles.md](docs/engineering-principles.md): nine principles, each with
  its enforcement gate. Design and review every change against them.

## Build and test

- `just happen` after every change; `just check` (the stages its recipe in `justfile` lists) before any release; `just be` = deps, build, run.
- A checkout that has never been built (a fresh clone, a `git worktree add`, or a `wt switch
  --create`) needs `just deps` before `just happen` can compile `src/main.nim`, which resolves
  `import webui` through `nimble.paths` - gitignored, absent until `nimble setup` writes it. A `wt`
  worktree runs `just deps`, then `just shaders`, for itself via the committed `.config/wt.toml`
  pre-start hook, which `wt` reads from the checkout it is invoked in, so `wt switch --create` run
  from a checkout without that file skips both silently; a clone or a plain `git worktree add`
  still needs `just deps` typed by hand. `just happen` bundles the shaders itself as its first
  step, but a bare `nim js` compile of `src/app.nim` - a type-check without the rest of `happen` -
  needs `web/shaders/*.wgsl` already in place; a `wt` worktree carries it from creation, a clone or
  a plain `git worktree add` needs `just shaders` typed by hand first.
- Run the narrowest bats target that covers the change: `bats tests/shell/<file>.bats`, `bats -f '<name>' <file>`, or `bats --filter-tags unit tests/shell`. The whole shell suite runs once, at the end.
- A narrow `nim c -r tests/<module>.nim` sets none of the quality flags `just test` compiles `tests/test_all.nim` under, so the style checks and the warnings it makes errors go unchecked there. A module can be green narrowly and fail `just check` on an import a deletion left behind. To run a narrow module under the real bar, copy `quality_flags` from the `justfile` onto the command.
- The shell suite needs the bats helper libraries on the machine, or every assertion dies as `assert_output: command not found` and `just check` goes red on a clean tree. [tests/shell/README.md](tests/shell/README.md) holds the install steps.
- When subagents carry the work, each may run the test subsets relevant to its task. No subagent runs a whole suite (`just test`, `just check`, `just happen`, or the full shell suite); the integrator runs those once, at the end.
- Generated outputs, the build artifacts and bundled shaders that `.gitignore` lists under `web/`, are never edited by hand.
- `./main` serves the page over plain HTTP at `http://127.0.0.1:8089` with COOP/COEP headers and
  opens a webui window at that URL. The page loads only `app.js` and `ui-bundle.js` and calls
  nothing over the webui bridge, so any WebGPU-capable Chromium tab at that address runs the same
  app. `./main --serve` (`just serve` builds first) runs the server alone with no window until
  killed, and exits 1 when the port is taken.
- For any work that interacts with the app in a browser, use `./main --serve`, never bare `./main`
  or `just be`. Bare `./main` exits with code 0 when no browser attaches within webui's startup
  wait.
