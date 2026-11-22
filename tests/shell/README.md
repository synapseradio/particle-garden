# Shell suite

BATS tests for `enter`, `leave`, `tools/garden.sh`, and the `scripts/lib/`
modules the first two share. Run them with `just test-shell`, or directly:

```
bats tests/shell                    # everything
bats tests/shell/unit_ledger.bats   # one file
bats tests/shell --filter-tags unit # by tag
```

Each test carries its tags in a `# bats test_tags=` comment above it.

## Setup

The suite needs bats-core plus the `bats-support`, `bats-assert` and `bats-file`
helper libraries. Without the helpers, every assertion dies as
`assert_output: command not found` and `just check` goes red on a clean tree.

```
brew tap bats-core/bats-core
brew trust --formula bats-core/bats-core/{bats-support,bats-assert,bats-file}
brew install bats-core bats-support bats-assert bats-file
```

Homebrew refuses to load formulae from an untrusted tap, and the suite's own
error message omits the `brew trust` step.

## Layout

- `helpers/setup.bash` loads the helper libraries and defines `isolate_env`,
  which re-homes the environment the scripts read and write under
  `$BATS_TEST_TMPDIR`, so no test touches real state. The exported
  `ENTER_CLONE_DIR` also keeps enter's adoption rule off this repository.
- `helpers/mocks.bash` holds `create-mock-tool`, a factory that writes stateful
  mocks of the tools the scripts call. Mocks follow the real interfaces
  observed on macOS 15 and use only builtins plus `/bin` tools, so they
  survive a `PATH` without `/usr/bin` (how the bootstrap suite makes `git`
  disappear). Every call lands in `$MOCK_CALLS/<name>.log` and the shared
  ordering log `$MOCK_CALLS/all.log`. Behavior pivots on files under
  `$MOCK_STATE` and per-repo files under `.git/`, which `mocks.bash` names.
- Every `.bats` file opens with a header saying what it holds, and its prefix
  says how it exercises the scripts. `unit_*.bats` files exercise single pieces:
  most source `./enter` (its strict mode and `main` call are sourcing-gated) or
  `scripts/lib/load.sh` through `load_shared_lib`. `integration_*.bats` files
  execute the scripts end to end against mocked machines and read the call
  logs plus the ledger.
- Every test in `unit_spinner.bats` carries a deadline, because the behavior it
  guards against is an unbounded hang. `start_run` puts a script in its own
  process group: a background job from a non-interactive shell inherits
  SIGINT ignored, and bash then refuses to let the script trap it.

## Seams the scripts expose for these tests

The scripts read `ENTER_*` environment variables as test seams, each documented
where its script reads it; `isolate_env` sets the ones every test needs. Mock
behavior pivots on `MOCK_*` variables that `helpers/mocks.bash` reads.

`ENTER_ASSUME_TTY` lets `confirm` read piped answers where a real run would
require a terminal or `--yes`, and `ENTER_FORCE_SPINNER` starts the spinner
without a TTY. They stay separate names so that answering a prompt in a test
does not fill its output with spinner frames.
