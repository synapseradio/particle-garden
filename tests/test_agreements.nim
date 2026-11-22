# The gates over src/agreements.nim and src/guarantees.nim, the inventories of
# facts stated at two sites, of guarantees and of homes. Each predicate below
# is a named function so the live gate and the can-fail suite exercise the same
# code; a green here reports on predicates the can-fail suite has driven red.

import std/[os, sets, strutils, tables, unittest]

const AGREEMENTS_TESTS_LOADED* = true

import ../src/agreements
import ../src/guarantees
import ../src/gpu/shader_config

func label(entry: Agreement): string =
  "entry `" & entry.key & "`"

func label(entry: Guarantee): string =
  "guarantee `" & entry.key & "`"

func label(entry: Home): string =
  "home `" & entry.fact & "`"

proc sitePathsExist*(entry: Agreement): seq[string] =
  for site in entry.sites:
    if not fileExists(site.path):
      result.add entry.label & " names a missing file " & site.path

proc contentOf(path: string): string =
  var contents {.global.}: Table[string, string]
  if path notin contents:
    contents[path] = readFile(path)
  contents[path]

proc siteAnchorsFound*(entry: Agreement): seq[string] =
  for site in entry.sites:
    if not fileExists(site.path) or site.anchor notin contentOf(site.path):
      result.add entry.label & " anchor `" & site.anchor &
        "` not found in " & site.path

func hasTwoSites*(entry: Agreement): seq[string] =
  if entry.sites.len < 2:
    result.add entry.label & " names " & $entry.sites.len &
      " site(s); an agreement is two-sided"

proc anchorViolation(label, role: string; where: AgreementSite): seq[string] =
  ## A path that is no file, or an anchor its file lacks.
  if not fileExists(where.path):
    result.add label & " names " & role & " in a missing file " & where.path
  elif where.anchor notin contentOf(where.path):
    result.add label & " names " & role & " `" & where.anchor & "`, which " &
      where.path & " does not contain"

proc holderViolation(label: string; tier: AgreementTier;
    holder: AgreementSite): seq[string] =
  ## An Unenforced entry has no holder to check; any other must cite one.
  if tier != Unenforced:
    result = anchorViolation(label & " claims " & $tier, "its holder", holder)

proc holderCitationFound*(entry: Agreement): seq[string] =
  holderViolation(entry.label, entry.tier, entry.holder)

func reasonsPresent*(entry: Agreement): seq[string] =
  if entry.tier != Derived and entry.whyNotStronger.len == 0:
    result.add entry.label & " is " & $entry.tier &
      " and gives no reason it is not derived"
  if entry.tier == Unenforced and entry.wouldClose.len == 0:
    result.add entry.label & " is Unenforced and names nothing that would close it"

proc pathsOf(table: openArray[Agreement]): seq[string] =
  for entry in table:
    for site in entry.sites:
      result.add site.path

proc pathsOf(table: openArray[Guarantee]): seq[string] =
  for entry in table:
    for named in [entry.holder, entry.subject]:
      if named.path.len > 0:
        result.add named.path

proc pathsOf(table: openArray[Home]): seq[string] =
  for entry in table:
    result.add entry.site.path

proc inventoryIsPopulated*(name: string; paths: openArray[string]): seq[string] =
  if paths.len == 0:
    return @["the " & name & " is empty"]
  for path in paths:
    if fileExists(path) or dirExists(path):
      return
  result.add "no path the " & name & " names resolves from " & getCurrentDir()

proc tableIsPopulated*(table: openArray[Agreement]): seq[string] =
  inventoryIsPopulated("inventory", pathsOf(table))

proc guaranteeHolderFound*(entry: Guarantee): seq[string] =
  if entry.tier == Unenforced and
      (entry.holder.path.len > 0 or entry.holder.anchor.len > 0):
    result.add entry.label & " is Unenforced and cites the holder " &
      entry.holder.path & "; nothing holds it"
  else:
    result = holderViolation(entry.label, entry.tier, entry.holder)

proc guaranteeSubjectFound*(entry: Guarantee): seq[string] =
  if entry.subject.path.len > 0 or entry.subject.anchor.len > 0:
    result = anchorViolation(entry.label, "its subject", entry.subject)

func guaranteeReasonsPresent*(entry: Guarantee): seq[string] =
  if entry.statement.len == 0:
    result.add entry.label & " has no statement"
  if entry.tier in {Unenforced, AgentCheckable} and entry.wouldClose.len == 0:
    result.add entry.label & " is " & $entry.tier &
      " and names nothing that would close it"

proc homeSiteFound*(entry: Home): seq[string] =
  if dirExists(entry.site.path):
    if entry.site.anchor.len > 0:
      result.add entry.label & " names the directory " & entry.site.path &
        " with an anchor; a directory takes none"
  else:
    result = anchorViolation(entry.label, "its owner", entry.site)

func duplicateKeys*(keys: openArray[string]): seq[string] =
  var seen = initHashSet[string]()
  for key in keys:
    if key in seen:
      result.add "`" & key & "` names more than one entry"
    seen.incl key

func docTableViolations*(content: string; tiersAllowed: bool): seq[string] =
  ## Every table row except the tier meanings, and a tier the table omits.
  var tierNames = initHashSet[string]()
  for tier in AgreementTier:
    tierNames.incl $tier
  var tiersSeen = initHashSet[string]()
  for line in content.splitLines:
    if not line.startsWith("|"):
      continue
    let first = line.split('|')[1].strip
    let isTier = first in tierNames
    if isTier:
      tiersSeen.incl first
    if not (tiersAllowed and (isTier or first == "Tier" or first.startsWith("---"))):
      result.add "a table row beyond the tier meanings: " & line
  if tiersAllowed:
    for tier in AgreementTier:
      if $tier notin tiersSeen:
        result.add "the tier table has no row spelled `" & $tier & "`"

template checkClean(violations: seq[string]) =
  for violation in violations:
    checkpoint(violation)
  check violations.len == 0

suite "The Inventory Holds":
  test "the table is non-empty and its paths resolve from here":
    checkClean tableIsPopulated(AGREEMENTS)

  test "every site names a file that exists":
    for entry in AGREEMENTS:
      checkClean sitePathsExist(entry)

  test "every site's anchor occurs in its file":
    var sites = 0
    for entry in AGREEMENTS:
      checkClean siteAnchorsFound(entry)
      sites += entry.sites.len
    check sites > 0

  test "every entry names at least two sites":
    for entry in AGREEMENTS:
      checkClean hasTwoSites(entry)

  test "every held entry cites a holder its file contains":
    for entry in AGREEMENTS:
      checkClean holderCitationFound(entry)

  test "every entry below Derived says why, and every Unenforced entry what would close it":
    for entry in AGREEMENTS:
      checkClean reasonsPresent(entry)

suite "The Guarantees Hold":
  test "the table is non-empty and its paths resolve from here":
    checkClean inventoryIsPopulated("guarantee table", pathsOf(GUARANTEES))

  test "every held guarantee cites a holder its file contains, and no Unenforced one cites any":
    for entry in GUARANTEES:
      checkClean guaranteeHolderFound(entry)

  test "every subject an entry names exists and contains its anchor":
    for entry in GUARANTEES:
      checkClean guaranteeSubjectFound(entry)

  test "every guarantee states itself, and every Unenforced or AgentCheckable one says what would close it":
    for entry in GUARANTEES:
      checkClean guaranteeReasonsPresent(entry)

  test "every tier is recorded at least once":
    var seen = initHashSet[AgreementTier]()
    for entry in GUARANTEES:
      seen.incl entry.tier
    for tier in AgreementTier:
      checkpoint("no guarantee is recorded at " & $tier)
      check tier in seen

suite "The Homes Hold":
  test "the table is non-empty and its paths resolve from here":
    checkClean inventoryIsPopulated("home table", pathsOf(HOMES))

  test "every home names an owner that exists and contains its anchor":
    for entry in HOMES:
      checkClean homeSiteFound(entry)

suite "Every Key Names One Entry":
  test "keys are unique across the agreements and the guarantees":
    var keys: seq[string]
    for entry in AGREEMENTS:
      keys.add entry.key
    for entry in GUARANTEES:
      keys.add entry.key
    checkClean duplicateKeys(keys)
    check keys.len > 0

  test "each kind of fact has one home":
    var facts: seq[string]
    for entry in HOMES:
      facts.add entry.fact
    checkClean duplicateKeys(facts)
    check facts.len > 0

const ShaderSourceDirs = ["web" / "shaders" / "src", "web" / "shaders" / "modules"]

proc shaderSources(): Table[string, string] =
  ## Every shader source keyed by its stem.
  for dir in ShaderSourceDirs:
    for path in walkDirRec(dir):
      if path.endsWith(".wgsl"):
        result[path.extractFilename.changeFileExt("")] = readFile(path)

suite "Every Emitted Placeholder Is Consumed":
  # The bundler fails on a placeholder no key emits. This is the reverse: a key
  # emitted against a shader that spells the value by hand instead. The subject
  # is enumerated from the map and the sources, so no entry is needed.

  test "every key getPlaceholderMap emits is read by a shader source":
    let placeholders = getPlaceholderMap()
    let sources = shaderSources()
    var unconsumed: seq[string]
    for key in placeholders.keys:
      var read = false
      for content in sources.values:
        if ("{{" & key & "}}") in content:
          read = true
          break
      if not read:
        unconsumed.add key
    for key in unconsumed:
      checkpoint("emitted and read by no shader: " & key)
    check unconsumed.len == 0
    check placeholders.len > 0
    check sources.len > 0

suite "Collapsed Agreements Stay Collapsed":
  # Source sweeps over modules the native suite cannot import: each rejects a
  # hand copy of a value its module derives.

  test "matrix_state reads the species ceiling from config_ranges":
    let content = readFile("src" / "world" / "matrix_state.nim")
    check "SPECIES_COUNT_MAX" in content
    check "MATRIX_SIZE" notin content

  test "grid.nim sizes the grid through grid_core's oracle":
    # grid.nim pulls std/jsffi, so the native suite cannot import it; the
    # sweep is the available gate.
    let content = readFile("src" / "world" / "grid.nim")
    check "grid_core.computeGridDims" in content
    check "jsFloor(config.WORLD_W" notin content

  test "the scan shaders take BLOCK_SIZE from their workgroup placeholder":
    for stem in ["prefix-sum-local", "prefix-sum-blocks"]:
      let content = readFile("web" / "shaders" / "src" / "grid" / stem & ".wgsl")
      checkpoint(stem)
      check "const BLOCK_SIZE: u32 = {{WORKGROUP_SIZE}}u;" in content
      check "BLOCK_SIZE: u32 = 256u" notin content

  test "forces.wgsl and overlay.wgsl spell no force peak or overlay kind":
    let forces = readFile("web" / "shaders" / "src" / "particles" / "forces.wgsl")
    for key in ["MOUSE_FORCE_PEAK", "BLAST_FORCE_PEAK", "BLAST_DISTANCE_FLOOR"]:
      checkpoint(key)
      check "{{" & key & "}}" in forces
    check "3000.0" notin forces
    let overlay = readFile("web" / "shaders" / "src" / "post" / "overlay.wgsl")
    for key in ["OVERLAY_KIND_RING", "OVERLAY_KIND_FRAME"]:
      checkpoint(key)
      check "{{" & key & "}}" in overlay

const LedgerDocs = [
  "docs" / "enforcement.md",
  "docs" / "agreements.md"]

suite "The Documents Name No Entry":
  # A second list of entries could disagree with the inventories, and nothing
  # would detect it. The tier meanings are the one table the documents keep.

  test "the documents point at the inventories and name none of their keys":
    for path in LedgerDocs:
      check fileExists(path)
      let content = readFile(path)
      check "src/agreements.nim" in content
      check "src/guarantees.nim" in content
      for entry in AGREEMENTS:
        if entry.key in content:
          checkpoint(path & " names entry `" & entry.key & "`")
        check entry.key notin content
      for entry in GUARANTEES:
        if entry.key in content:
          checkpoint(path & " names guarantee `" & entry.key & "`")
        check entry.key notin content

  test "enforcement.md holds the tier meanings as its one table and agreements.md holds none":
    let enforcement = readFile("docs" / "enforcement.md")
    let agreementsDoc = readFile("docs" / "agreements.md")
    check enforcement.len > 0
    check agreementsDoc.len > 0
    checkClean docTableViolations(enforcement, true)
    checkClean docTableViolations(agreementsDoc, false)

const wellFormed = Agreement(
  key: "fixture",
  statement: "a fixture whose every site is this suite's own source",
  sites: @[
    site("tests" / "test_agreements.nim", "AGREEMENTS_TESTS_LOADED"),
    site("tests" / "test_all.nim", "import test_agreements")],
  tier: TestHeld,
  holder: site("tests" / "test_agreements.nim", "The Inventory Gate Can Fail"),
  whyNotStronger: "a fixture")

const wellFormedGuarantee = Guarantee(
  key: "fixture",
  statement: "a fixture held by this suite's own can-fail suite",
  tier: TestHeld,
  holder: site("tests" / "test_agreements.nim", "The Inventory Gate Can Fail"))

const wellFormedHome = Home(
  fact: "fixture",
  site: site("tests" / "test_agreements.nim", "AGREEMENTS_TESTS_LOADED"))

const wellFormedDoc = "| Tier | Meaning |\n|---|---|\n" &
  "| Derived | a |\n| BuildAsserted | b |\n| TestHeld | c |\n" &
  "| AgentCheckable | d |\n| Unenforced | e |\n"

suite "The Inventory Gate Can Fail":
  test "the well-formed fixture passes every predicate":
    checkClean sitePathsExist(wellFormed)
    checkClean siteAnchorsFound(wellFormed)
    checkClean hasTwoSites(wellFormed)
    checkClean holderCitationFound(wellFormed)
    checkClean reasonsPresent(wellFormed)

  test "a nonexistent path is seen":
    var entry = wellFormed
    entry.sites[0].path = "tests" / "no_such_file.nim"
    let violations = sitePathsExist(entry)
    check violations.len == 1
    check "no_such_file.nim" in violations[0]

  test "an absent anchor is seen":
    var entry = wellFormed
    entry.sites[1].anchor = "this text appears in no test module"
    let violations = siteAnchorsFound(entry)
    check violations.len == 1
    check "test_all.nim" in violations[0]

  test "a one-site entry is seen":
    var entry = wellFormed
    entry.sites = entry.sites[0 .. 0]
    let violations = hasTwoSites(entry)
    check violations.len == 1
    check "fixture" in violations[0]

  test "a BuildAsserted entry citing absent text is seen":
    var entry = wellFormed
    entry.tier = BuildAsserted
    entry.holder = site("src" / "world" / "preset.nim", "doAssert no such assertion exists")
    let violations = holderCitationFound(entry)
    check violations.len == 1
    check "BuildAsserted" in violations[0]

  test "a holder in a missing file is seen":
    var entry = wellFormed
    entry.holder = site("tests" / "no_such_file.nim", "anything")
    let violations = holderCitationFound(entry)
    check violations.len == 1
    check "no_such_file.nim" in violations[0]

  test "an Unenforced entry with no closing note is seen":
    var entry = wellFormed
    entry.tier = Unenforced
    entry.wouldClose = ""
    let violations = reasonsPresent(entry)
    check violations.len == 1
    check "would close" in violations[0]

  test "an entry below Derived with no reason is seen":
    var entry = wellFormed
    entry.whyNotStronger = ""
    let violations = reasonsPresent(entry)
    check violations.len == 1
    check "not derived" in violations[0]

  test "an empty table is seen":
    let violations = tableIsPopulated(newSeq[Agreement]())
    check violations == @["the inventory is empty"]

  test "a table whose paths resolve nowhere is seen":
    var entry = wellFormed
    for index in 0 ..< entry.sites.len:
      entry.sites[index].path = "nowhere" / $index & ".nim"
    let violations = tableIsPopulated([entry])
    check violations.len == 1
    check "resolves" in violations[0]

  test "an empty guarantee table and an empty home table are seen":
    check inventoryIsPopulated("guarantee table", newSeq[string]()) ==
      @["the guarantee table is empty"]
    check inventoryIsPopulated("home table", newSeq[string]()) ==
      @["the home table is empty"]

  test "the well-formed guarantee and home pass every predicate":
    checkClean guaranteeHolderFound(wellFormedGuarantee)
    checkClean guaranteeSubjectFound(wellFormedGuarantee)
    checkClean guaranteeReasonsPresent(wellFormedGuarantee)
    checkClean homeSiteFound(wellFormedHome)

  test "a guarantee held by a missing file is seen":
    var entry = wellFormedGuarantee
    entry.holder = site("tests" / "no_such_file.nim", "anything")
    let violations = guaranteeHolderFound(entry)
    check violations.len == 1
    check "no_such_file.nim" in violations[0]

  test "a guarantee citing text its file lacks is seen":
    var entry = wellFormedGuarantee
    entry.holder = site("tests" / "test_all.nim", "this text appears in no module")
    let violations = guaranteeHolderFound(entry)
    check violations.len == 1
    check "does not contain" in violations[0]

  test "an Unenforced guarantee that cites a holder is seen":
    var entry = wellFormedGuarantee
    entry.tier = Unenforced
    entry.wouldClose = "a test"
    let violations = guaranteeHolderFound(entry)
    check violations.len == 1
    check "Unenforced" in violations[0]

  test "a subject whose anchor is absent is seen, and an unset subject is not":
    var entry = wellFormedGuarantee
    check guaranteeSubjectFound(entry).len == 0
    entry.subject = site("tests" / "test_all.nim", "this text appears in no module")
    let violations = guaranteeSubjectFound(entry)
    check violations.len == 1
    check "test_all.nim" in violations[0]

  test "an Unenforced or AgentCheckable guarantee with no closing note is seen":
    for tier in [Unenforced, AgentCheckable]:
      var entry = wellFormedGuarantee
      entry.tier = tier
      let violations = guaranteeReasonsPresent(entry)
      checkpoint($tier)
      check violations.len == 1
      check "would close" in violations[0]

  test "a guarantee with no statement is seen":
    var entry = wellFormedGuarantee
    entry.statement = ""
    let violations = guaranteeReasonsPresent(entry)
    check violations.len == 1
    check "statement" in violations[0]

  test "a home in a missing file or with an absent anchor is seen":
    var missing = wellFormedHome
    missing.site.path = "tests" / "no_such_file.nim"
    check homeSiteFound(missing).len == 1
    var absent = wellFormedHome
    absent.site = site("tests" / "test_all.nim", "this text appears in no module")
    let violations = homeSiteFound(absent)
    check violations.len == 1
    check "test_all.nim" in violations[0]

  test "a home may be a directory, and only with no anchor":
    var directory = wellFormedHome
    directory.site = site("tests", "")
    checkClean homeSiteFound(directory)
    directory.site.anchor = "AGREEMENTS_TESTS_LOADED"
    check homeSiteFound(directory).len == 1

  test "a repeated key is seen once per repeat":
    check duplicateKeys(["a", "b", "c"]).len == 0
    let violations = duplicateKeys(["a", "b", "a"])
    check violations.len == 1
    check "`a`" in violations[0]

  test "a stray table row, a missing tier row and any row where none is allowed are seen":
    checkClean docTableViolations(wellFormedDoc, true)
    let stray = docTableViolations(wellFormedDoc & "| Derived guarantee | x |\n", true)
    check stray.len == 1
    check "Derived guarantee" in stray[0]
    let missing = docTableViolations(
      wellFormedDoc.replace("| TestHeld | c |\n", ""), true)
    check missing.len == 1
    check "TestHeld" in missing[0]
    check docTableViolations(wellFormedDoc, false).len > 0
    check docTableViolations("prose with a | pipe in it\n", false).len == 0
