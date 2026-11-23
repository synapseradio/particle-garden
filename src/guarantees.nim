# ==============================================================================
#
# The inventory of guarantees and homes: what each guarantee in this repository
# rests on, and which file owns each kind of fact. Credit no guarantee that is
# not recorded here or in src/agreements.nim, and credit it at the tier it
# records.
#
# Every holder is a path and a literal anchor that occurs in that file, taken
# from the test name or assertion text that holds the guarantee, so a holder
# that disappears fails its gate in tests/test_agreements.nim. Facts a test or
# a static assertion cannot reach are entries at Unenforced or AgentCheckable
# and say what would close them.
#
# Used by:
#   - tests/test_agreements.nim (the gates over these tables)
#
# docs/enforcement.md explains the tiers and holds the reasons.
#
# ==============================================================================

import agreements

type
  Guarantee* = object
    key*: string            ## unique across GUARANTEES and AGREEMENTS
    statement*: string      ## the guarantee, one sentence
    tier*: AgreementTier
    holder*: AgreementSite
      ## The test name or assertion text in its file that holds the guarantee.
      ## Empty at Unenforced.
    subject*: AgreementSite
      ## The code an Unenforced guarantee is about, when one file holds it.
    gap*: string            ## what the holder leaves unread
    wouldClose*: string     ## required at Unenforced and AgentCheckable

  Home* = object
    fact*: string           ## the kind of fact
    site*: AgreementSite
      ## The owning file and an anchor occurring once in it, or a directory
      ## with an empty anchor.

const GUARANTEES*: seq[Guarantee] = @[
  # --- Parameters, descriptors and help ---------------------------------------

  Guarantee(
    key: "descriptor-id-names-field",
    statement: "a descriptor id names a field of its store's record, on the " &
      "write path and the read path",
    tier: BuildAsserted,
    holder: site("src/api/api_params.nim",
      "THE READ GATE, the counterpart of the write gate below")),

  Guarantee(
    key: "routed-id-one-field",
    statement: "every routed id maps to one field",
    tier: TestHeld,
    holder: site("tests/test_param_descriptor.nim",
      "Every Routed Id Names A Field Of Its Store")),

  Guarantee(
    key: "sliders-documented",
    statement: "every slider is documented: its group has a file, the group id " &
      "exists, its file names the descriptor, and no file names a missing id",
    tier: TestHeld,
    holder: site("tests/test_help_content.nim",
      "every descriptor is named by its group's file")),

  Guarantee(
    key: "bodies-group-documented",
    statement: "the bodies group is documented, like every other slider group",
    tier: TestHeld,
    holder: site("tests/test_help_content.nim",
      "every descriptor group has a help file")),

  Guarantee(
    key: "actions-documented",
    statement: "every toggle, selector and button is documented",
    tier: Unenforced,
    gap: "these are gardenAPI functions outside the descriptor table, so no " &
      "relation ranges over them",
    wouldClose: "the four help-coverage relations ranging over served action " &
      "and toggle ids too"),

  Guarantee(
    key: "gesture-in-help",
    statement: "a gesture cannot exist without appearing in the help reference",
    tier: Derived,
    holder: site("src/control/help_content.nim",
      "func bindingReferenceBody*(): string")),

  # --- Shader bundling and bindings ------------------------------------------

  Guarantee(
    key: "bundled-shaders-equal-rows",
    statement: "the bundled shader set equals the SHADERS rows, and each " &
      "bundled shader declares exactly the bindings its row generates",
    tier: TestHeld,
    holder: site("tests/test_wgsl_lint.nim",
      "each bundled shader declares exactly what its row generates"),
    gap: "just check bundles first so the sweep has a subject"),

  Guarantee(
    key: "binding-declarations-generated",
    statement: "a shader's binding declarations equal its SHADERS row in " &
      "number, name, type and access",
    tier: Derived,
    holder: site("tools/wgsl_bundle.nim",
      "declarations from its gpu_passes.SHADERS row at the `//! bindings` line")),

  Guarantee(
    key: "shader-source-static-checks",
    statement: "a source declares no binding by hand, holds the bindings " &
      "directive once, stores into no binding its row declares read-only, " &
      "uniform or sampled, and defines each pass's entry point",
    tier: BuildAsserted,
    holder: site("src/gpu/gpu_passes.nim",
      "Each source holds the bindings directive once"),
    gap: "a store through a pointer (`let p = &name; *p = ...`) goes unseen",
    wouldClose: "a WGSL parser, which the bundler declines"),

  Guarantee(
    key: "workgroup-size-from-row",
    statement: "a compute shader's @workgroup_size equals its row's workgroup",
    tier: Derived,
    holder: site("tools/wgsl_bundle.nim", "{{WORKGROUP_SIZE}}")),

  Guarantee(
    key: "dispatch-divisor-from-row",
    statement: "the executor's dispatch divisor for a pass equals its row's " &
      "workgroup",
    tier: Derived,
    holder: site("src/gpu/gpu_passes.nim",
      "func groupsFor*(pass: Pass; items: int): int =")),

  Guarantee(
    key: "scan-block-size-from-workgroup",
    statement: "the scan shaders' BLOCK_SIZE equals their workgroup width",
    tier: Derived,
    holder: site("web/shaders/src/grid/prefix-sum-local.wgsl",
      "const BLOCK_SIZE: u32 = {{WORKGROUP_SIZE}}u;")),

  Guarantee(
    key: "scan-block-size-not-hand-written",
    statement: "neither scan shader spells its block size by hand",
    tier: TestHeld,
    holder: site("tests/test_agreements.nim",
      "the scan shaders take BLOCK_SIZE from their workgroup placeholder")),

  Guarantee(
    key: "force-peaks-from-cores",
    statement: "the mouse and blast peaks, the blast distance floor and the " &
      "overlay kinds in the shaders equal their cores' constants",
    tier: Derived,
    holder: site("web/shaders/src/particles/forces.wgsl",
      "{{MOUSE_FORCE_PEAK}}")),

  Guarantee(
    key: "force-peaks-equal-cores",
    statement: "each emitted force peak, blast floor and overlay kind equals " &
      "its core's constant",
    tier: TestHeld,
    holder: site("tests/test_shader_config.nim", "Shader Literals Come From Their Cores")),

  Guarantee(
    key: "force-peaks-not-hand-copied",
    statement: "forces.wgsl and overlay.wgsl spell no force peak or overlay kind",
    tier: TestHeld,
    holder: site("tests/test_agreements.nim",
      "forces.wgsl and overlay.wgsl spell no force peak or overlay kind")),

  Guarantee(
    key: "unreplaced-placeholder-named",
    statement: "a placeholder with no source stops just shaders, naming it",
    tier: TestHeld,
    holder: site("tests/test_shader_config.nim",
      "A Placeholder With No Source Is Named")),

  Guarantee(
    key: "bundler-inputs",
    statement: "the bundler's Nim inputs cover every module shader_config " &
      "imports, so editing a constant any of them holds rebuilds the shaders",
    tier: TestHeld,
    holder: site("tests/test_shader_config.nim",
      "the bundler's Nim inputs cover every module shader_config imports")),

  Guarantee(
    key: "shader-constant-from-config",
    statement: "a shader constant equals its config value where it travels by " &
      "placeholder",
    tier: Derived,
    holder: site("src/gpu/shader_config.nim",
      "proc getPlaceholderMap*(): Table[string, string] ="),
    gap: "the bundler fails on an unresolved placeholder"),

  Guarantee(
    key: "blast-radius-from-config",
    statement: "the blast radius in forces.wgsl equals shader_config's blast " &
      "range",
    tier: Derived,
    holder: site("web/shaders/src/particles/forces.wgsl",
      "{{TUNABLE_BLAST_RANGE_SQ}}")),

  Guarantee(
    key: "emitted-placeholder-consumed",
    statement: "every key getPlaceholderMap emits is read by a shader source",
    tier: TestHeld,
    holder: site("tests/test_agreements.nim",
      "every key getPlaceholderMap emits is read by a shader source")),

  Guarantee(
    key: "struct-modules-from-layouts",
    statement: "the WGSL struct modules match the Nim layout tables",
    tier: Derived,
    holder: site("src/gpu/gpu_types.nim",
      "func toWgslStruct*(layout: GpuStruct): string =")),

  Guarantee(
    key: "pass-rows-bind-consistently",
    statement: "each PASSES row binds one resource per binding, of a kind its " &
      "access fits, never binding a written resource twice; a resource that " &
      "resets is written only atomically and the frame clears it at its " &
      "cadence; every compute pass sits in one frame node at its row's size",
    tier: BuildAsserted,
    holder: site("src/gpu/gpu_passes.nim",
      "Static check 1: a pass binds one resource per binding its shader declares.")),

  Guarantee(
    key: "groups-built-from-rows",
    statement: "every compute and render bind group and layout is built from " &
      "its pass's or shader's row, and every buffer is allocated from its " &
      "RESOURCES row",
    tier: Derived,
    holder: site("src/runtime/gpu_bind.nim",
      "proc groupFor*(pass: Pass): GPUBindGroup")),

  Guarantee(
    key: "compute-group-names-row",
    statement: "a compute pass's group holds the bindings its row declares, as " &
      "its auto layout requires, for each shader file",
    tier: TestHeld,
    holder: site("tests/test_gpu_bind.nim",
      "every compute shader names each binding its row declares"),
    gap: "the test reads each source file; the bundled modules it imports go " &
      "unread"),

  Guarantee(
    key: "compute-entry-point-subsets",
    statement: "a compute pass's group holds only the bindings its entry point " &
      "uses, as its auto layout requires, for each entry point",
    tier: AgentCheckable,
    holder: site("src/runtime/webgpu_compute.nim",
      "proc createBindGroups(): Future[void] {.async.} ="),
    gap: "a file whose entry points use different subsets of its row passes " &
      "the compute-group test and fails createBindGroups at init, naming the " &
      "pass; each such file splits by entry point, as the long-range row " &
      "transform does",
    wouldClose: "explicit layouts from the rows"),

  Guarantee(
    key: "frame-from-registry",
    statement: "the frame runs its nodes in FRAME's order, each with the " &
      "passes, owner and cadence its NODES row gives, and the [gpu-profile] " &
      "line names each compute node and render span by its enum string",
    tier: Derived,
    holder: site("src/gpu/sim_registry.nim", "func buildFrame*(couplings: WorldCouplings;")),

  Guarantee(
    key: "profiler-slots-distinct",
    statement: "each compute node and render span times into its own profiler slot",
    tier: TestHeld,
    holder: site("tests/test_sim_registry.nim", "Profiler Slots")),

  Guarantee(
    key: "build-flags-agree",
    statement: "the compiler flag list in justfile equals the one in " &
      "particle_garden.nimble",
    tier: TestHeld,
    holder: site("tests/test_build_flags.nim",
      "the justfile and the nimble file agree on the quality flags"),
    wouldClose: "one file reading the other"),

  # --- Ranges, layouts and capacity -------------------------------------------

  Guarantee(
    key: "coupling-strengths-reach-zero",
    statement: "every coupling strength's range reaches zero, so each coupling " &
      "turns off through its own slider",
    tier: BuildAsserted,
    holder: site("src/world/config_ranges.nim", "doAssert strengthFloor == 0.0,"),
    gap: "crowding, which shapes the force law instead of gating a pass, is " &
      "asserted beside it"),

  Guarantee(
    key: "body-layouts-match-gpu",
    statement: "a body's GPU record and its params match the Nim layouts field " &
      "for field",
    tier: BuildAsserted,
    holder: site("src/gpu/gpu_types.nim",
      "SpeciesChemistryLayout, BodyLayout, BodyParamsLayout, LrParamsLayout]:")),

  Guarantee(
    key: "lr-params-layout",
    statement: "LrParamsLayout's field offsets and its written and allocated " &
      "sizes match the generated lr_params module",
    tier: BuildAsserted,
    holder: site("src/gpu/gpu_types.nim",
      "assert LrParamsLayout.totalSize == 48")),

  Guarantee(
    key: "one-workgroup-covers-bodies",
    statement: "one workgroup covers the whole body table, which makes " &
      "bodyIntegrate's single-group dispatch correct",
    tier: BuildAsserted,
    holder: site("src/gpu/shader_config.nim",
      "MAX_BODIES <= SHADERS[shBodyIntegrate].workgroup[0]")),

  Guarantee(
    key: "sph-radius-exceeds-pair-floor",
    statement: "the smallest SPH smoothing radius exceeds the 2 px pair-" &
      "distance floor, so the kernels see a neighbour at every slider position",
    tier: BuildAsserted,
    holder: site("src/gpu/shader_config.nim",
      "SPH_RADIUS_FRACTION_MIN * INTERACTION_RADIUS_MIN.float >")),

  Guarantee(
    key: "body-accumulators-do-not-overflow",
    statement: "a full crowd cannot overflow a body's force or torque accumulator",
    tier: BuildAsserted,
    holder: site("src/core/body_core.nim",
      "the body force accumulator overflows int32 under a full crowd")),

  Guarantee(
    key: "velocity-words-hold-crowd",
    statement: "a full crowd at the range maxima fits both velocity words",
    tier: BuildAsserted,
    holder: site("src/world/config_ranges.nim",
      "a full crowd at the range maxima wraps the fine velocity word")),

  Guarantee(
    key: "lr-density-fits-i32",
    statement: "the whole particle budget deposits into one mesh cell without " &
      "wrapping an i32 negative",
    tier: BuildAsserted,
    holder: site("src/core/long_range_core.nim",
      "MAX_PARTICLES * LR_DENSITY_SCALE < high(int32).int"),
    gap: "exact because the deposit is unit charge and the strength " &
      "multiplies in the force pass alone"),

  Guarantee(
    key: "lr-grid-fits-ceiling",
    statement: "every declared long-range grid size fits the allocation ceiling",
    tier: BuildAsserted,
    holder: site("src/world/config_ranges.nim",
      "a declared long-range grid size exceeds the allocation ceiling in")),

  Guarantee(
    key: "lr-line-fits-workgroup-storage",
    statement: "one line of a long-range grid fits WebGPU's guaranteed " &
      "workgroup storage",
    tier: BuildAsserted,
    holder: site("src/core/long_range_core.nim",
      "2 * LR_FFT_MAX_LINE * 8 <= LR_WORKGROUP_STORAGE_GUARANTEE"),
    gap: "the assertion holds the guarantee, not this adapter's limit, which " &
      "is twice it"),

  Guarantee(
    key: "shipped-mapping-validates",
    statement: "every shipped mapping row validates against the descriptor " &
      "table and the declared sources",
    tier: BuildAsserted,
    holder: site("src/control/shipped_mapping.nim",
      "THE SHIPPED-MAPPING GATE, in the style of the descriptor table's own")),

  # --- Bodies and long range ---------------------------------------------------

  Guarantee(
    key: "body-pull-bounded",
    statement: "a body's pull on a particle is bounded in size and in region: " &
      "at most one BODY_FORCE_CEILING times strength and envelope, and exactly " &
      "zero past twice the band in the evaluation's distance",
    tier: TestHeld,
    holder: site("tests/test_body_core.nim",
      "One Evaluation Yields Both Proximity And Enclosure"),
    gap: "the mirror covers one body; the sum across slots is the shader's " &
      "loop, held by the body-slot-sum entry"),

  Guarantee(
    key: "crowd-cannot-destabilize-body",
    statement: "no reachable crowd drives a body unstable",
    tier: TestHeld,
    holder: site("tests/test_body_core.nim",
      "A Crowd Cannot Drive A Body Unstable")),

  Guarantee(
    key: "body-cannot-be-tunnelled",
    statement: "the fastest particle cannot tunnel through an enclosing body",
    tier: TestHeld,
    holder: site("tests/test_body_core.nim",
      "An Enclosing Body Cannot Be Tunnelled"),
    gap: "BODY_BAND_MIN is a literal in config_ranges that nothing derives; " &
      "containment comes from substepPlan, which counts the substeps a " &
      "particle's travel needs and clamps the effective Max Velocity past " &
      "SUBSTEPS_MAX, and the suite checks the fastest particle lands on the " &
      "enclosure ramp at the floor and below it"),

  Guarantee(
    key: "velocity-crowd-decodes",
    statement: "a full crowd at the range maxima decodes to its impulse",
    tier: TestHeld,
    holder: site("tests/test_physics.nim", "A Full Crowd Decodes To Its Impulse"),
    gap: "the suite sums a full crowd through the split and decode oracles " &
      "with wrapping adds; the shaders' split and decode follow the oracles " &
      "by review"),

  Guarantee(
    key: "lr-transform-is-dft",
    statement: "the long-range transform equals a discrete Fourier transform, " &
      "and its round trip is the identity",
    tier: TestHeld,
    holder: site("tests/test_long_range_core.nim",
      "The Reference Transform Agrees With A Direct Transform"),
    gap: "the reference is a naive O(N^2) DFT written in the test file"),

  Guarantee(
    key: "lr-kernel-isotropic",
    statement: "the mesh kernel answers to physical wavenumbers, so equal world " &
      "distances along x and along y give equal potential on a grid whose " &
      "cells are not square",
    tier: TestHeld,
    holder: site("tests/test_long_range_core.nim",
      "The Potential Is Isotropic In World Units"),
    gap: "the test catches a kernel indexed by bin number"),

  # --- Control, audio and the boundary ----------------------------------------

  Guarantee(
    key: "audio-features-bounded",
    statement: "every audio feature is finite and in [0, 1], with silence reading zero",
    tier: TestHeld,
    holder: site("tests/test_audio_core.nim",
      "every feature stays finite and in range when the arrays are random")),

  Guarantee(
    key: "capture-chain-lifecycle",
    statement: "the capture chain is created inside the listen gesture and " &
      "released on stop",
    tier: Unenforced,
    subject: site("src/audio_input.nim", "stopAllTracks"),
    gap: "held by review against audio_input",
    wouldClose: "an agent procedure that starts and stops listening and " &
      "observes the capture released"),

  Guarantee(
    key: "audio-analysed-before-physics",
    statement: "audio is analysed before the frame's physics",
    tier: Unenforced,
    subject: site("src/app.nim", "audio_input.pollAudioFrame(cappedDt)"),
    gap: "held by review of the loop in app",
    wouldClose: "a test over the frame loop's call order"),

  Guarantee(
    key: "writers-apply-in-rank",
    statement: "colliding writers to one parameter apply in ascending rank",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "colliding writers apply in ascending rank")),

  Guarantee(
    key: "soft-takeover-crossing",
    statement: "a soft takeover engages when the control crosses the live value",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "soft takeover engages by crossing the live value")),

  Guarantee(
    key: "envelope-release-constant",
    statement: "a modulating source rises at once and falls over its release constant",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "a falling source approaches over the release constant while the rise landed at once")),

  Guarantee(
    key: "flush-sole-writer",
    statement: "the flush is the frame's only parameter writer",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "the flush is the frame loop's only parameter writer"),
    gap: "the test is a source sweep over app"),

  Guarantee(
    key: "midi-transport",
    statement: "MIDI transport acquisition and hot-plug behave as the panel expects",
    tier: Unenforced,
    subject: site("src/midi_input.nim", "access.onstatechange = onStateChange"),
    gap: "held by review against midi_input",
    wouldClose: "an agent procedure that attaches and detaches a MIDI device " &
      "and observes the sources follow"),

  Guarantee(
    key: "modulation-base-is-stored",
    statement: "the modulation base and getParam read the stored record, never " &
      "the CONFIG mirror",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "the modulation base is the stored record")),

  Guarantee(
    key: "preset-snapshot-reads-stored",
    statement: "the preset snapshot reads stored state for every modulated field",
    tier: Unenforced,
    subject: site("src/api/api_presets.nim", "proc snapshotPreset*(name: string): Preset ="),
    gap: "snapshotPreset mirrors the stored simulation and render records " &
      "over a copy of CONFIG and hands that copy to settingsOf, which reads " &
      "every setting from it by name",
    wouldClose: "routing each settings line through storedParamValue, the one " &
      "read that answers from the stored record"),

  Guarantee(
    key: "stop-releases-modulate-rows",
    statement: "stopping a source family returns its Modulate rows to base",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "withdrawSourceFamily releases a held Modulate row to base")),

  Guarantee(
    key: "stop-call-sites",
    statement: "each source family's stop path calls withdrawSourceFamily",
    tier: AgentCheckable,
    holder: site("src/audio_input.nim", "web_api.withdrawSourceFamily(\"audio\")"),
    gap: "the test holds the primitive; the audio and MIDI call sites are " &
      "reached only by stopping a source in the app",
    wouldClose: "a test over each source's stop path"),

  Guarantee(
    key: "event-modulate-impulse",
    statement: "a Modulate row on an event source is an impulse that releases to base",
    tier: TestHeld,
    holder: site("tests/test_control_matrix.nim",
      "an impulse row releases over its release constant and re-mirrors the base after the last excursion")),

  Guarantee(
    key: "garden-api-interface-generated",
    statement: "the panel's GardenAPI interface states exactly the GARDEN_API " &
      "rows, and is rewritten from them before tsc and the bundler read it",
    tier: Derived,
    holder: site("tools/garden_api_ts.nim", "func gardenApiTs*(): string =")),

  Guarantee(
    key: "garden-api-generated-file-current",
    statement: "the committed garden-api.gen.ts equals what the generator " &
      "writes from GARDEN_API",
    tier: TestHeld,
    holder: site("tests/test_api_names.nim",
      "the committed GardenAPI interface is what the generator writes from GARDEN_API")),

  Guarantee(
    key: "garden-api-members-named",
    statement: "buildGardenApi installs exactly the members GARDEN_API declares",
    tier: BuildAsserted,
    holder: site("src/api/web_api.nim",
      "buildGardenApi installs every member GARDEN_API declares")),

  Guarantee(
    key: "garden-api-arity",
    statement: "each installed gardenAPI member takes as many parameters as " &
      "its GARDEN_API row declares",
    tier: BuildAsserted,
    holder: site("src/api/web_api.nim",
      "its GARDEN_API row declares \" & $declared.params.len")),

  Guarantee(
    key: "garden-api-argument-types",
    statement: "each installed gardenAPI member takes the argument types and " &
      "returns the type its GARDEN_API row declares",
    tier: BuildAsserted,
    holder: site("src/api/web_api.nim",
      "typeAgrees(param.ts, crossesAs(nimType))"),
    gap: "a JsObject admits any declared object or array type, and a bare " &
      "type name over a cstring is taken as a string-literal union, so those " &
      "shapes rest on the hand-written types in web-ui/src/garden-api.ts"),

  # --- Layering, wiring and the tree's own checks ------------------------------

  Guarantee(
    key: "import-direction",
    statement: "a module in src imports only its own layer or one below it, in " &
      "the order bindings, core, world, gpu, control, runtime, api, then the " &
      "files directly in src",
    tier: TestHeld,
    holder: site("tests/test_import_direction.nim",
      "no module in src imports a layer above its own"),
    gap: "the test reads import, from and include lines whose path resolves " &
      "to a file under src; an import by --path name or a path built in a " &
      "macro goes unread"),

  Guarantee(
    key: "layer-numbering",
    statement: "no comment in src numbers a layer; each names layers as the " &
      "tree's layer order declares them",
    tier: TestHeld,
    holder: site("tests/test_import_direction.nim", "no comment in src numbers a layer")),

  Guarantee(
    key: "late-binding-wired",
    statement: "every late-bound proc canvas_input declares is wired in app",
    tier: TestHeld,
    holder: site("tests/test_late_binding.nim",
      "every late-bound proc canvas_input declares is wired in app.nim")),

  Guarantee(
    key: "strength-zero-through-acts",
    statement: "a value typed CouplingStrength compares to zero only through acts",
    tier: BuildAsserted,
    holder: site("src/core/coupling_strength.nim",
      "a coupling strength compares only through acts"),
    gap: "the type cannot see a raw store float read before conversion, an " &
      "explicit `float` conversion that unwraps a strength into a number, " &
      "or a comparison borrowed in another module"),

  Guarantee(
    key: "test-module-headers",
    statement: "every test module opens with a header and exports its loaded marker",
    tier: TestHeld,
    holder: site("tests/test_meta_vacuity.nim",
      "every test module opens with a header and exports its loaded marker")),

  Guarantee(
    key: "doc-bare-file-names",
    statement: "a bare file name in a doc names a tracked or generated file",
    tier: TestHeld,
    holder: site("tests/test_doc_sweep.nim",
      "a bare file name in a doc names a tracked or generated file")),

  Guarantee(
    key: "doc-identifiers",
    statement: "a backticked identifier in a doc occurs in src, tools or tests",
    tier: TestHeld,
    holder: site("tests/test_doc_sweep.nim",
      "a backticked identifier in a doc occurs in src, tools or tests")),

  Guarantee(
    key: "src-comment-paths",
    statement: "a path in a src comment names a tracked or generated file",
    tier: TestHeld,
    holder: site("tests/test_doc_sweep.nim",
      "a path in a src comment names a tracked or generated file")),

  Guarantee(
    key: "doc-no-ledger-restatement",
    statement: "no swept doc names a ledger key or restates a ledger entry",
    tier: TestHeld,
    holder: site("tests/test_doc_sweep.nim",
      "a doc names no ledger key and restates no ledger entry")),

  # --- Reference oracles and shader math with no mirror ------------------------

  Guarantee(
    key: "reference-oracles",
    statement: "each reference oracle's expressions equal the shader its " &
      "header comment names",
    tier: Unenforced,
    gap: "held by review: change a shader and its mirror in the same diff, or " &
      "the pair drifts",
    wouldClose: "a native run of the shader's arithmetic against its mirror"),

  Guarantee(
    key: "body-slot-sum",
    statement: "the per-slot loop in applyBodyForce sums the bodies' pulls as " &
      "the mirror's overlap test expects",
    tier: Unenforced,
    subject: site("web/shaders/src/bodies/body-force.wgsl", "fn applyBodyForce("),
    gap: "the mirror has no entry for the sum across slots",
    wouldClose: "a multi-body entry in body_core whose slot loop the shader's " &
      "mirrors, held by the overlap test"),

  Guarantee(
    key: "bin-count-matches-binned",
    statement: "the cell count equals the particles binned per cell",
    tier: Unenforced,
    subject: site("web/shaders/src/grid/bin-count.wgsl", "fn main("),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "bin-scatter-permutation",
    statement: "the scatter permutation places each particle in its cell's range",
    tier: Unenforced,
    subject: site("web/shaders/src/grid/bin-scatter.wgsl", "fn main("),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "sph-density-accumulation",
    statement: "the SPH density accumulation and its encode sum each pair's contribution",
    tier: Unenforced,
    subject: site("web/shaders/src/fluid/forces-sph.wgsl", "fn computeForces("),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "inhibitor-gradient",
    statement: "the inhibitor's central-difference gradient reads its neighbours " &
      "on the torus",
    tier: Unenforced,
    subject: site("web/shaders/modules/field_grid.wgsl",
      "fn fieldInhibitorGradient("),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "alive-cell-census",
    statement: "the alive-cell census counts the cells above the alive threshold",
    tier: Unenforced,
    subject: site("web/shaders/src/field/field-resolve.wgsl", "fn resolveField("),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "density-size-and-brightness",
    statement: "the density-driven particle size and brightness follow the density",
    tier: Unenforced,
    subject: site("web/shaders/src/render/render.wgsl",
      "// Density-based brightness: lonely particles are dimmer"),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "velocity-whitening",
    statement: "the velocity whitening in the glow pass follows the particle's speed",
    tier: Unenforced,
    subject: site("web/shaders/src/render/glow.wgsl", "velocityFactor: f32,"),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "tonemap-coverage-alpha",
    statement: "the coverage alpha in tonemap paints bright, particle-covered " &
      "pixels over the background",
    tier: Unenforced,
    subject: site("web/shaders/src/post/tonemap.wgsl", "let coverage = clamp("),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  Guarantee(
    key: "overlay-line-thickness",
    statement: "the overlay's pixel-to-world line thickness holds a line's screen " &
      "thickness at every zoom",
    tier: Unenforced,
    subject: site("web/shaders/src/post/overlay.wgsl", "World units per screen pixel"),
    gap: "no native function computes it",
    wouldClose: "a mirror function and a test against it"),

  # --- Landmines ----------------------------------------------------------------

  Guarantee(
    key: "bodies-skip-at-zero",
    statement: "dropping both bodies passes at zero strength, the body's own " &
      "integrate included, is exact",
    tier: AgentCheckable,
    holder: site("src/gpu/sim_registry.nim", "of owBodies: acts(couplings.bodies)"),
    gap: "exact only while bodies are invisible, because everything a body does " &
      "reaches the world through forces the strength scales; give a body any " &
      "observable route the strength does not scale (draw it, let it deposit " &
      "into the field, report its pose) and a frozen body stops being " &
      "indistinguishable from a drifting one, which makes the integrate " &
      "world-intrinsic and this guard wrong",
    wouldClose: "making the integrate intrinsic at the same time as making a " &
      "body observable, or scaling the new route by the same strength"),

  Guarantee(
    key: "long-range-skip-at-zero",
    statement: "skipping the seven-dispatch long-range chain, the six " &
      "dispatches of the Long Range Solve node and then lrForce in its own " &
      "node, at zero strength is exact",
    tier: AgentCheckable,
    holder: site("src/gpu/sim_registry.nim",
      "Static check 5: a private resource is bound only by passes of a node its"),
    gap: "exact only while nothing outside the chain reads its buffers; give " &
      "the mesh density, either spectrum or the potential a reader elsewhere " &
      "(a renderer, a probe, a second coupling) and the deposit and the solve " &
      "become world-intrinsic, the strength stops multiplying everything the " &
      "chain produces, and the world jumps as the slider leaves zero; static " &
      "check 5 rejects a pass outside the long-range owner's nodes that binds " &
      "one of the four buffers, and a reader that is no pass goes unseen",
    wouldClose: "a check over every reader of the four buffers, passes or not"),

  Guarantee(
    key: "builds-go-through-just",
    statement: "every build goes through just, whose recipes call nim directly",
    tier: AgentCheckable,
    holder: site("justfile", "exits 0 even when a task's exec fails"),
    gap: "nimble exits 0 on task failure, and its tasks never build the UI " &
      "bundle that main embeds, so a fresh clone fails the native compile and " &
      "a stale bundle ships an old panel",
    wouldClose: "nimble tasks that fail on a failed step and build the UI " &
      "bundle, or no nimble tasks"),

  Guarantee(
    key: "buffer-offsets-from-layout",
    statement: "every byte offset into a particle buffer comes from memory_layout",
    tier: AgentCheckable,
    holder: site("src/core/memory_layout.nim", "PARTICLE_STRIDE*"),
    gap: "a byte offset written outside memory_layout keeps its old value when " &
      "the layout changes, and reads or writes the wrong particle field with " &
      "no error",
    wouldClose: "a sweep for numeric offsets written outside memory_layout"),

  Guarantee(
    key: "frame-survives-device-loss",
    statement: "a lost device or a thrown frame is visible and recoverable",
    tier: AgentCheckable,
    holder: site("src/runtime/webgpu_init.nim", "isWebGPUAvailable = false"),
    gap: "device loss clears isWebGPUAvailable, which the frame guard in app " &
      "never reads, and no handler wraps the loop, so one throw or one lost " &
      "device stops the world with nothing visible",
    wouldClose: "a guard that reads the loss flag, and a handler that " &
      "reinitializes or reports"),

  # --- Gates that cannot fail --------------------------------------------------

  Guarantee(
    key: "config-defaults-test",
    statement: "tests/test_config.nim fails when a default in config changes",
    tier: Unenforced,
    subject: site("tests/test_config.nim", "These mirror config.nim's createConfig() defaults"),
    gap: "it asserts against local copies of the defaults, so a change in " &
      "config.nim leaves it green",
    wouldClose: "parsing the source, as test_field_core does for the world size"),

  Guarantee(
    key: "bundler-source-absent",
    statement: "the bundler fails when its source directory is absent",
    tier: Unenforced,
    subject: site("tools/wgsl_bundle.nim", "does not exist yet"),
    gap: "it prints a note and exits without bundling",
    wouldClose: "treating absence as failure"),

  Guarantee(
    key: "meta-vacuity-detectors",
    statement: "a test whose subject went empty is seen",
    tier: Unenforced,
    subject: site("tests/test_meta_vacuity.nim", "FilesystemReaders"),
    gap: "the gate guards filesystem-reading tests only; zero-value lookups, " &
      "local-copy tests and success on absent input have no detector",
    wouldClose: "one detector per signature"),
]

const HOMES*: seq[Home] = @[
  Home(
    fact: "ranges and bounds",
    site: site("src/world/config_ranges.nim", "doAssert PARTICLE_COUNT_MIN < PARTICLE_COUNT_MAX")),
  Home(
    fact: "particle buffer layout",
    site: site("src/core/memory_layout.nim", "PARTICLE_STRIDE*")),
  Home(
    fact: "parameter contract",
    site: site("src/control/param_descriptor.nim", "ParamKind* = enum")),
  Home(
    fact: "preset schema",
    site: site("src/world/preset.nim", "CURRENT_SCHEMA_VERSION*")),
  Home(
    fact: "what a frame dispatches, in what order, and each node's owner and cadence",
    site: site("src/gpu/sim_registry.nim", "const NODES*: array[Node, NodeDecl] = [")),
  Home(
    fact: "the profiler slot of each compute node and render span, and its [gpu-profile] name",
    site: site("src/gpu/profiler_slots.nim", "func slot*(node: Node): int = node.ord")),
  Home(
    fact: "shader declarations and their bindings",
    site: site("src/gpu/gpu_passes.nim", "const SHADERS*: array[Shader, ShaderDecl] = [")),
  Home(
    fact: "the passes that run the shaders",
    site: site("src/gpu/gpu_passes.nim", "const PASSES*: array[Pass, PassDecl] = [")),
  Home(
    fact: "the resources the passes bind",
    site: site("src/gpu/gpu_resources.nim", "const RESOURCES*: array[Resource, ResourceDecl] = [")),
  Home(
    fact: "probe registry and context slices",
    site: site("src/control/response_probe.nim", "proc probeRegistry*(): Table[string, ProbeSpec] =")),
  Home(
    fact: "slider travel mapping, which the panel computes none of",
    site: site("src/control/slider_curve.nim", "func valueAt*(descriptor: ParamDescriptor; position: float;")),
  Home(
    fact: "every mouse, touch and key binding, as data",
    site: site("src/control/binding_table.nim", "const InputBindings* = [")),
  Home(
    fact: "weather tours and their step ceilings",
    site: site("src/world/climate_core.nim", "RD_CLIMATE_TOUR* = rdClimateTour(RD_PATTERN_SCALE_MAX)")),
  Home(
    fact: "weather tour registration",
    site: site("src/control/shipped_mapping.nim", "const SHIPPED_TOURS* = [CLIMATE_TOUR, FORCE_WEATHER_TOUR_DECL]")),
  Home(
    fact: "the self-moving view",
    site: site("src/world/camera_drift.nim", "DriftMotion* = enum")),
  Home(
    fact: "per-capability requirements, each citing its gate",
    site: site("openspec/specs", "")),
  Home(
    fact: "facts stated at two sites, each with its tier",
    site: site("src/agreements.nim", "const AGREEMENTS*")),
  Home(
    fact: "what each guarantee rests on, and where each kind of fact lives",
    # Split so this literal is not a second occurrence of its own anchor.
    site: site("src/guarantees.nim", "const GUARANTEES" & "*")),
  Home(
    fact: "what each tier means",
    site: site("docs/enforcement.md", "## Tiers")),
  Home(
    fact: "shader sources",
    site: site("tools/wgsl_bundle.nim", "SrcDir = \"web/shaders/src\"")),
  Home(
    fact: "shared shader modules",
    site: site("tools/wgsl_bundle.nim", "ModulesDir = \"web/shaders/modules\"")),
  Home(
    fact: "audio feature definitions, thresholds and windows",
    site: site("src/control/audio_core.nim", "ANALYSER_FFT_SIZE*")),
  Home(
    fact: "the control matrix: rows, validation, arbitration, takeover, envelopes and the mapping document schema",
    site: site("src/control/control_matrix.nim", "RowKind* = enum rkModulate, rkWrite, rkFire, rkTouch, rkTour")),
  Home(
    fact: "the shipped mapping, its source declarations and tour registrations",
    site: site("src/control/shipped_mapping.nim", "const SHIPPED_MIDI_SOURCES* = [")),
]
