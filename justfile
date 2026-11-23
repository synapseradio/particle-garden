# Recipes call `nim` directly: nimble 0.22.2 exits 0 even when a task's exec fails.
# The flag constants mirror particle_garden.nimble.

quality_flags := "--styleCheck:error --styleCheck:usages --warningAsError:Deprecated --warningAsError:BareExcept --warningAsError:CStringConv --warningAsError:EnumConv --warningAsError:HoleEnumConv --warningAsError:SmallLshouldNotBeUsed --warningAsError:ProveInit --warningAsError:UnusedImport --warningAsError:Effect --hint:XDeclaredButNotUsed:on"
js_flags := "-d:release " + quality_flags
native_flags := "-d:release --opt:speed " + quality_flags
# MinGW static linking on Windows (no VCRUNTIME140.dll dependency), matching
# particle_garden.nimble's release task.
windows_static_flags := if os() == "windows" { "--passL:-static --passL:-static-libgcc --passL:-static-libstdc++" } else { "" }

default: happen

# Bundle WGSL shaders (resolve //! import, substitute config)
shaders:
    nim c -r --path:src {{quality_flags}} tools/wgsl_bundle.nim

# Compile the Nim frontend: src/app.nim -> web/app.unminified.js, then bun
# minifies it to web/app.js (roughly half the bytes raw, a third less gzipped).
# esm because index.html loads app.js as type="module".
build-app:
    nim js {{js_flags}} --out:web/app.unminified.js src/app.nim
    bun build web/app.unminified.js --minify --target browser --format esm --outfile web/app.js

# Write web-ui/src/garden-api.gen.ts from the GARDEN_API rows
api-types:
    nim c -r {{quality_flags}} --out:build/garden_api_ts tools/garden_api_ts.nim

# Typecheck (tsc --noEmit, TS 7) and bundle the Solid UI -> web/ui-bundle.*
build-ui: api-types
    cd web-ui && bun install --frozen-lockfile && bun run typecheck && bun run build.ts

# Compile the native server (staticReads web/app.js + web/ui-bundle.*)
build-native:
    nim c {{native_flags}} --out:main src/main.nim

# Full build; build-native staticReads the other steps' output.
happen: shaders build-app build-ui build-native
    @echo "Build complete. Run with: ./main (or ./main --serve for no window)"

# Native Nim test suite (pure-logic modules)
test:
    nim c -r {{quality_flags}} tests/test_all.nim

# TypeScript pure-logic tests
test-ui:
    cd web-ui && bun test

# Shell suite for enter / leave / tools/garden.sh
test-shell:
    bats tests/shell

# shellcheck over the onboarding scripts (-x follows enter/leave into scripts/lib)
lint-shell:
    shellcheck -s bash -S style -x enter leave tools/garden.sh scripts/lib/*.sh

# The balance calibration arms, outside `check` and outside `test`: each one
# steps the native oracle world at 128 000 particles on the three gate seeds 42,
# 7 and 1001 for hundreds of frames, so the whole run costs core-hours. A
# test-name filter after the binary, `'Suite Name::*'`, runs one arm alone.
calibrate-balance:
    nim c -r {{native_flags}} -d:calibrateBalance tests/test_balance_core.nim

# Shaders first: the bundled web/shaders/*.wgsl are gitignored output, and the
# binding-set test in tests/test_wgsl_lint.nim reads them. Without this a clone
# that has never built runs that test against an empty directory.
check: shaders test test-ui test-shell lint-shell

# The fluid arms, outside `check` and `test`. A test-name filter runs one
# arm: `just calibrate-fluid 'The Blend Arm::*'`.
[positional-arguments]
calibrate-fluid *filter:
    nim c -r {{native_flags}} -d:calibrateFluid tests/test_balance_core.nim "$@"

# Sync project dependencies (idempotent); `be` runs it so a nimble.lock bump can't strand the build.
deps:
    nimble install -d -y
    nimble setup

# Sync deps, build everything, run
be:
    just deps
    just happen
    ./main

# Build, then serve the page with no webui window, for any WebGPU Chromium tab
serve: happen
    ./main --serve

# Optimized release build, in the nimble release task's order and flags
release: shaders build-app build-ui
    nim c {{native_flags}} {{windows_static_flags}} --out:main src/main.nim
