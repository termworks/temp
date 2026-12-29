## temp TUI program: geto-inspired multi-line cards, drill-down navigation, $EDITOR, and knot sync.

import std/[os, sequtils, strutils]

import boba
import boba/bubbles/spinner
import boba/bubbles/textinput

import ../agents/apply as agentApply
import ../agents/render as agentRender
import ../agents/rules as agentRules
import ../agents/skill_ops as agentSkillOps
import ../agents/skills as agentSkills
import ../core/cliargs
import ../core/config
import ../core/fs
import ../core/paths
import ../core/store_git
import ../core/ui
import ../templates/templates
import ./actions
import ./decor
import ./model
import ./render
import ./state

proc tuiHelp*() =
  echo """Usage: temp tui [--snapshot]

Interactive TUI for templates, coding agents, skills, rules, and sync.

Navigation:
  1 / 2 / 3 / 4     Switch tab (Templates · Agents · Skills · Rules)
  [ / ] or Tab      Cycle tabs (or sub-scopes inside drill-down)
  j / k / Up / Down Move card selection
  h / l / PgUp/PgDn Previous / next page (or drill in / back)
  g / G             Jump to first / last item
  Enter             Drill into Template / Agent / Skill, or open reader
  Esc / Backspace   Pop drill-down layer or clear filter
  J / K / Ctrl-D/U  Scroll preview pane
  v                 Toggle preview pane (or open full reader on narrow screens)

Editing, Skills & Sync:
  e                 Open selected template / agent / skill / rule in $EDITOR
  a                 Create new item in current tab (opens in $EDITOR)
  d                 Delete selected item (Yes/No confirmation)
  i / u             Install template or skill (git/path) · update git skills
  V / X / W / D / O Validate & audit · XML prompt · auto-fix · target diff · collect
  p                 Apply agents, link skills, and write global rules locally
  A / B             Apply template to directory · Seed bundled assets
  S                 Sync menu via knot (`knot sync temp`)
  /                 Live filter current list
  F / Ctrl-F        Global full-text search across the entire store
  C / I             Edit init.lua in $EDITOR · Doctor diagnostics
  r / ? / q         Reload · Full help · Quit
"""

# --- Status toast & spinner helpers -------------------------------------------

proc flash*(m: TempApp; msg: string; isErr = false): Cmd =
  m.message = msg
  m.messageIsErr = isErr
  inc m.statusToken
  statusExpireCmd(m.statusToken)

proc startWorker*(m: TempApp; work: Cmd): Cmd =
  let wasIdle = m.busy == 0
  inc m.busy
  if wasIdle:
    Batch(work, m.spin.tickCmd())
  else:
    work

proc finishWorker*(m: TempApp) =
  m.busy = max(0, m.busy - 1)

proc reload*(m: TempApp; reloadCfg = false) =
  if reloadCfg:
    {.cast(gcsafe).}:
      reloadAppConfig()
  m.data = loadTuiSnapshot(m.data.dataDir)
  m.refreshDrillStack()
  m.clampSelection()

proc cleanupSkillSelect(m: TempApp) =
  if m.skillSelect.tmpDir.len > 0 and dirExists(m.skillSelect.tmpDir):
    try: removeDir(m.skillSelect.tmpDir)
    except CatchableError: discard
  m.skillSelect = SkillSelectState()

# --- Modal openers ------------------------------------------------------------

proc mkInput(initial = ""; placeholder = ""): TextInput =
  result = newTextInput()
  result.prompt = ""
  result.placeholder = placeholder
  result.focused = false
  if initial.len > 0:
    result.setValue(initial)

proc openForm(m: TempApp; kind: FormKind; title, subtitle: string;
    fields: seq[FormField]; contextId = "") =
  m.form = FormState(
    kind: kind,
    title: title,
    subtitle: subtitle,
    fields: fields,
    focus: 0,
    contextId: contextId,
  )
  for i in 0 ..< m.form.fields.len:
    m.form.fields[i].input.focused = (i == 0)
  m.mode = modeForm

proc openReader(m: TempApp; title: string; lines: seq[string]; editPath = "";
    item: TuiItem = TuiItem(); hasItem = false) =
  m.overlayTitle = title
  m.overlayLines = if lines.len > 0: lines else: @["(empty)"]
  m.overlayScroll = 0
  m.overlayEditPath = editPath
  m.overlayEditItem = item
  m.overlayHasItem = hasItem
  m.mode = modeOverlay

proc openSyncMenu(m: TempApp) =
  let isGit = store_git.isGitRepo(m.data.dataDir)
  let hasKnot = findExe("knot").len > 0
  let sub =
    if isGit: "Git store sync (`temp store pull|push|status`) and knot QUIC pipes"
    elif hasKnot: "Runs `knot sync temp` asynchronously over QUIC pipes"
    else: "Connect a git repo (`temp store init --from <repo>`) or install `knot`"
  var entries: seq[MenuEntry]
  var n = 1
  if isGit:
    entries.add(MenuEntry(key: $n, id: "git-pull", title: "Git Pull & Apply",
        subtitle: "temp store pull — pull remote changes and relink skills/agents/rules"))
    inc n
    entries.add(MenuEntry(key: $n, id: "git-push", title: "Git Push",
        subtitle: "temp store push — commit and push local store changes to origin"))
    inc n
    entries.add(MenuEntry(key: $n, id: "git-status", title: "Git Store Status",
        subtitle: "temp store status — inspect branch, ahead/behind, and dirty files"))
    inc n
  entries.add(MenuEntry(key: $n, id: "both", title: "Knot: Sync all scopes",
      subtitle: "knot sync temp — bidirectional sync across templates, agents, skills, rules"))
  inc n
  entries.add(MenuEntry(key: $n, id: "dry-run", title: "Knot: Dry-run preview",
      subtitle: "knot sync temp --dry-run — preview pending changes without modifying files"))
  inc n
  entries.add(MenuEntry(key: $n, id: "pull", title: "Knot: Pull from peers",
      subtitle: "knot sync temp --pull — fetch newer files from online peers"))
  inc n
  entries.add(MenuEntry(key: $n, id: "push", title: "Knot: Push to peers",
      subtitle: "knot sync temp --push — send local changes to online peers"))
  inc n
  entries.add(MenuEntry(key: $n, id: "scope",
      title: "Knot: Sync specific scope…",

subtitle: "Filter by scope (templates, agents, skills, rules)"))
  m.menu = MenuState(
    kind: menuSync,
    title: "Sync temp store",
    subtitle: sub,
    cursor: 0,
    entries: entries,
  )
  m.mode = modeMenu

proc openSearchModal(m: TempApp) =
  var inp = mkInput("", "type to search…")
  inp.focused = true
  m.search = SearchState(input: inp, hits: @[], cursor: 0)
  m.mode = modeSearch

# --- Navigation helpers -------------------------------------------------------

proc switchPillar(m: TempApp; pk: PillarKind) =
  m.drill.setLen(0)
  m.pillar = pk
  m.cursor = 0
  m.page = 0
  m.scroll = 0
  m.detailScroll = 0
  m.filter = ""
  m.clampSelection()

proc stepScopeOrTab(m: TempApp; delta: int) =
  if m.drill.len == 0:
    let order = [pkTemplates, pkAgents, pkSkills, pkRules]
    let cur = ord(m.pillar)
    let nextIdx = (cur + delta + order.len) mod order.len
    m.switchPillar(order[nextIdx])
    return
  let scopes = activeScopes(m)
  if scopes.len <= 1: return
  let nextIdx = (activeScopeIdx(m) + delta + scopes.len) mod scopes.len
  m.setActiveScopeIdx(nextIdx)
  m.cursor = 0
  m.page = 0
  m.scroll = 0
  m.detailScroll = 0
  m.filter = ""
  m.clampSelection()

proc moveCursor(m: TempApp; delta: int) =
  let items = filteredItems(m)
  if items.len == 0: return
  m.cursor = clamp(m.cursor + delta, 0, items.high)
  m.detailScroll = 0
  m.clampSelection()

proc movePage(m: TempApp; delta: int) =
  let items = filteredItems(m)
  if items.len == 0: return
  let pp = max(1, m.perPage)
  let pages = totalPages(items.len, pp)
  let nextPage = clamp(m.page + delta, 0, pages - 1)
  if nextPage == m.page: return
  let rowInPage = m.cursor mod pp
  m.page = nextPage
  m.cursor = min(items.high, nextPage * pp + rowInPage)
  m.scroll = nextPage * pp
  m.detailScroll = 0

proc pushDrill(m: TempApp; item: TuiItem): bool =
  let root = m.data.dataDir
  var frame: DrillFrame
  case item.kind
  of ikSkill:
    frame = buildSkillDrill(item.id, root)
  of ikTemplate:
    frame = buildTemplateDrill(item.id, root)
  of ikAgent:
    frame = buildAgentDrill(item.id, root)
  else:
    return false
  frame.savedCursor = m.cursor
  frame.savedPage = m.page
  frame.savedFilter = m.filter
  m.drill.add(frame)
  m.cursor = 0
  m.page = 0
  m.scroll = 0
  m.detailScroll = 0
  m.filter = ""
  m.clampSelection()
  true

proc popDrill(m: TempApp): bool =
  if m.drill.len == 0: return false
  let prev = m.drill.pop()
  m.filter = prev.savedFilter
  m.cursor = prev.savedCursor
  m.page = prev.savedPage
  m.detailScroll = 0
  m.clampSelection()
  true

# --- Edit & Domain Mutations --------------------------------------------------

proc editItemInEditor(m: TempApp; item: TuiItem): Cmd =
  if item.editPath.len == 0:
    return m.flash("nothing editable for " & item.title, isErr = true)
  try:
    let resolved = resolveEditablePath(item, m.data.dataDir)
    if resolved.path.len == 0:
      return m.flash("no editable file path", isErr = true)
    launchEditorCmd(resolved.path, resolved.label, appConfig().editor,
        resolved.relinkSkills)
  except CatchableError as e:
    m.flash("edit failed: " & e.msg, isErr = true)

proc editConfigInEditor(m: TempApp): Cmd =
  let target = configFile()
  if not fileExists(target):
    atomicWriteFile(target, """-- temp configuration (~/.config/temp/init.lua).
local temp = require("temp")

-- temp.code_root = "~/data/code"
-- temp.editor = "hx"
-- temp.default_flavour = "nix"
""")
  launchEditorCmd(target, "init.lua", appConfig().editor)

proc requestDelete(m: TempApp): Cmd =
  let sel = selectedItem(m)
  if not sel.found: return nil
  if sel.item.kind in {ikTemplate, ikTemplateFile} and sel.item.readOnly:
    return m.flash("bundled template is read-only (only store templates can be deleted)",
        isErr = true)
  if sel.item.kind in {ikAgentTarget, ikInfo}:
    return m.flash("this entry is read-only", isErr = true)
  var body = "Delete “" & sel.item.title & "”?"
  if sel.item.kind == ikSkill:
    body = "Delete skill “" & sel.item.id & "” and remove its symlinks from coding tools?"
  m.confirm = ConfirmState(
    kind: confirmDelete,
    title: "Confirm Delete",
    body: body,
    targetId: sel.item.id,
    targetKind: sel.item.kind,
    targetLabel: sel.item.title,
    yesFocused: false,
  )
  m.mode = modeConfirm
  nil

proc executeDelete(m: TempApp): Cmd =
  let id = m.confirm.targetId
  let kind = m.confirm.targetKind
  let label = m.confirm.targetLabel
  let root = m.data.dataDir
  var ok = false
  try:
    case kind
    of ikTemplate:
      let dir = templatesDir(root) / id
      if dirExists(dir): removeDir(dir); ok = true
    of ikTemplateFile:
      let parts = id.split(':', 1)
      if parts.len == 2:
        let f = templatesDir(root) / parts[0] / cleanRelPath(parts[1])
        if fileExists(f): removeFile(f); ok = true
    of ikAgent:
      ok = agentRender.deleteAgent(id, root)
    of ikSkill:
      ok = agentSkills.deleteSkill(id, root)
      if ok: discard agentSkills.linkSkills(root)
    of ikSkillFile:
      let parts = id.split(':', 1)
      if parts.len == 2:
        let f = skillsDir(root) / parts[0] / cleanRelPath(parts[1])
        if fileExists(f): removeFile(f); ok = true
    of ikRule:
      ok = agentRules.deleteRule(id, root)
    else: discard
  except CatchableError as e:
    return m.flash("delete failed: " & e.msg, isErr = true)
  m.reload()
  if ok: m.flash("deleted " & label)
  else: m.flash("could not delete " & label, isErr = true)

proc openAddForm(m: TempApp): Cmd =
  if m.inDrill() and m.currentDrill().kind == dkSkill:
    let sname = m.currentDrill().id
    let scopeName = currentScope(m).name
    let defPath =
      case scopeName
      of "Scripts": "scripts/run.sh"
      of "References": "references/guide.md"
      of "Assets": "assets/template.txt"
      else: "references/guide.md"
    m.openForm(formNewSkillFile, "New File in Skill · " & sname,
        "scripts/ files get +x automatically; opens in $EDITOR", @[
      FormField(label: "Relative path (scripts/, references/, or assets/)",
          input: mkInput(defPath, defPath)),
    ], contextId = sname)
    return nil

  case m.pillar
  of pkTemplates:
    m.openForm(formNewTemplate, "New Template",
        "Creates template.lua in store and opens it in $EDITOR", @[
      FormField(label: "Template name", input: mkInput("", "rust-cli")),
      FormField(label: "Language", input: mkInput("", "rust")),
      FormField(label: "Description", input: mkInput("", "Starter template")),
    ])
  of pkAgents:
    m.openForm(formAddAgent, "New Agent Profile",
        "Creates AGENT.md and opens it directly in $EDITOR", @[
      FormField(label: "Profile name", input: mkInput("", "architect")),
      FormField(label: "Description", input: mkInput("",
          "Coding agent profile")),
    ])
  of pkSkills:
    m.openForm(formNewSkill, "New Agent Skill (agentskills.io)",
        "Creates spec-compliant SKILL.md, links it to tools, and opens in $EDITOR", @[
      FormField(label: "Skill name (lowercase a-z, 0-9, hyphens; max 64)",
          input: mkInput("", "my-skill")),
      FormField(label: "Description (what it does & when to use it)",
          input: mkInput("", "Reusable workflow. Use when...")),
      FormField(label: "License (optional, e.g. MIT)", input: mkInput("",
          "MIT")),
      FormField(label: "Full layout (scripts/references/assets)? [y/N]",
          input: mkInput("n", "n")),
    ])
  of pkRules:
    m.openForm(formNewRule, "New / Edit Rule",
        "Creates rules/<scope>/AGENTS.md and opens it in $EDITOR", @[
      FormField(label: "Scope (`global` or named rule)", input: mkInput(
          "global", "global")),
    ])
  nil

proc submitForm(m: TempApp): Cmd =
  let kind = m.form.kind
  let ctxId = m.form.contextId
  var vals: seq[string]
  for f in m.form.fields:
    vals.add(f.input.value().strip())
  m.mode = modeMain
  m.form = FormState()
  let root = m.data.dataDir
  let ed = appConfig().editor

  try:
    case kind
    of formNewTemplate:
      let manifest = createNewTemplate(vals[0], vals[1], vals[2], root)
      m.reload()
      return launchEditorCmd(manifest, vals[0] & "/template.lua", ed)

    of formApplyTemplate:
      if vals[0].len == 0: return m.flash("target directory is required", isErr = true)
      let reqKind = if vals.len > 2: vals[2] else: ""
      let reqFlav = if vals.len > 3: vals[3] else: ""
      return Batch(m.flash("applying template " & ctxId & "…"),
          m.startWorker(templateApplyCmd(ctxId, vals[0], vals[1], reqKind,
              reqFlav, root)))

    of formInstallTemplate:
      if vals[0].len == 0: return m.flash("template source is required", isErr = true)
      return Batch(m.flash("installing template from " & vals[0] & "…"),
          m.startWorker(templateInstallCmd(vals[0], root)))

    of formAddAgent:
      let name = vals[0]
      if name.len == 0: return m.flash("agent name is required", isErr = true)
      if agentRender.loadAgent(name, root).found:
        return m.flash("agent '" & name &
            "' already exists (press `e` to edit)", isErr = true)
      let desc = if vals[1].len > 0: vals[1] else: "Coding agent profile"
      agentRender.saveAgent(name, StarterAgent.replace("$name", name).replace(
          "$description", desc), root)
      m.reload()
      return launchEditorCmd(agentRender.agentFile(name, root), name &
          "/AGENT.md", ed)

    of formNewSkill:
      if vals[0].len == 0: return m.flash("skill name is required", isErr = true)
      let lic = if vals.len > 2: vals[2] else: ""
      let wantFull = vals.len > 3 and vals[3].toLowerAscii() in ["y", "yes",
          "true", "1"]
      let created = agentSkills.scaffoldSkill(vals[0], vals[1], license = lic,
          full = wantFull, root = root)
      discard agentSkills.linkSkills(root)
      m.reload()
      return launchEditorCmd(created.skillMd, created.name & "/SKILL.md", ed,
          relinkSkills = true)

    of formNewSkillFile:
      if vals[0].len == 0: return m.flash("filename is required", isErr = true)
      let clean = cleanRelPath(vals[0])
      let dst = agentSkills.createSkillFile(ctxId, clean, root = root)
      m.reload()
      return launchEditorCmd(dst, ctxId & "/" & clean, ed, relinkSkills = true)

    of formInstallSkill:
      if vals[0].len == 0: return m.flash("skill source is required", isErr = true)
      return Batch(m.flash("fetching skills from " & vals[0] & "…"),
          m.startWorker(skillDiscoverCmd(vals[0])))

    of formNewRule:
      let scopeName = if vals[0].len > 0: vals[0] else: "global"
      let dst = agentRules.ruleFile(scopeName, root)
      if not fileExists(dst):
        agentRules.writeRule(scopeName, "# " & scopeName & " rules\n\n", root)
      m.reload()
      return launchEditorCmd(dst, "rules/" & scopeName, ed)

    of formSyncScope:
      let sc = vals[0]
      return Batch(m.flash("syncing " & (if sc.len > 0: sc else: "all") &
          " via knot…"), m.startWorker(syncCmd("both", sc,
              showModal = false)))

    else: discard
  except CatchableError as e:
    return m.flash(e.msg, isErr = true)
  nil

proc runSyncChoice(m: TempApp; choiceId: string): Cmd =
  m.mode = modeMain
  m.menu = MenuState()
  if choiceId in ["git-pull", "git-push", "git-status"]:
    let showModal = (choiceId == "git-status")
    return Batch(m.flash("running " & choiceId & "…"),
        m.startWorker(storeGitCmd(choiceId, m.data.dataDir,
            showModal = showModal)))
  if choiceId == "scope":
    let defScope =
      case m.pillar
      of pkTemplates: "templates"
      of pkAgents: "agents"
      of pkSkills: "skills"
      of pkRules: "rules"
    m.openForm(formSyncScope, "Sync Specific Scope",
        "Comma-separated: templates, agents, skills, rules", @[
      FormField(label: "Scopes", input: mkInput(defScope, "skills,agents")),
    ])
    return nil
  let showModal = (choiceId == "dry-run")
  Batch(m.flash("running knot sync (" & choiceId & ")…"),
      m.startWorker(syncCmd(choiceId, "", showModal = showModal)))

proc installSelectedSkills(m: TempApp): Cmd =
  let root = m.data.dataDir
  var installed = 0
  try:
    for i, sk in m.skillSelect.skills:
      if i < m.skillSelect.selected.len and m.skillSelect.selected[i]:
        var rels: seq[string]
        for f in sk.files: rels.add(f.relPath)
        agentSkills.writeSkillFromSelection(
          SelectedSkill(name: sk.name, baseDir: sk.fullDir, relFiles: rels),
          m.skillSelect.source, m.skillSelect.repoDir, root)
        inc installed
    if installed > 0:
      discard agentSkills.linkSkills(root)
  except CatchableError as e:
    m.cleanupSkillSelect()
    m.mode = modeMain
    return m.flash("install failed: " & e.msg, isErr = true)
  m.cleanupSkillSelect()
  m.mode = modeMain
  m.reload()
  if installed == 0: m.flash("no skills selected")
  else: m.flash("installed & linked " & $installed & " skill(s)")

proc jumpToSearchHit(m: TempApp; hit: SearchHitItem; openEditor: bool): Cmd =
  m.mode = modeMain
  if openEditor and hit.editPath.len > 0:
    return launchEditorCmd(hit.editPath, hit.title, appConfig().editor,
        relinkSkills = (hit.kind == "skill"))
  m.drill.setLen(0)
  m.pillar = hit.jumpPillar
  m.scopeIdx[m.pillar] = hit.jumpScope
  m.filter = ""
  m.detailScroll = 0
  let items = filteredItems(m)
  m.cursor = 0
  for i, it in items:
    if it.id == hit.jumpId:
      m.cursor = i
      break
  m.clampSelection()
  m.flash("jumped to " & hit.title)

# --- Bubble Tea Lifecycle -----------------------------------------------------

method init(m: TempApp): Cmd =
  nil

method update(m: TempApp; msg: Msg): (Model, Cmd) =
  if msg of WindowSizeMsg:
    let sz = WindowSizeMsg(msg)
    m.width = sz.width
    m.height = sz.height
    m.clampSelection()
    return (Model(m), nil)

  if msg of SpinnerTickMsg:
    if m.busy > 0:
      return (Model(m), m.spin.update(msg))
    return (Model(m), nil)

  if msg of StatusExpireMsg:
    let ex = StatusExpireMsg(msg)
    if ex.token == m.statusToken:
      m.message = ""
      m.messageIsErr = false
    return (Model(m), nil)

  if msg of EditorDoneMsg:
    let ed = EditorDoneMsg(msg)
    if ed.relinkSkills:
      discard agentSkills.linkSkills(m.data.dataDir)
    let isCfg = ed.label == "init.lua"
    m.reload(reloadCfg = isCfg)
    if ed.exitCode == 0:
      return (Model(m), m.flash("saved " & ed.label))
    return (Model(m), m.flash("editor exited with code " & $ed.exitCode, isErr = true))

  if msg of SyncDoneMsg:
    m.finishWorker()
    let sm = SyncDoneMsg(msg)
    m.reload()
    if sm.showModal:
      m.openReader("knot " & sm.label, sm.output.splitLines())
    let summary = sm.output.splitLines()[0]
    return (Model(m), m.flash(sm.label & ": " & summary, isErr = not sm.ok))

  if msg of SkillDiscoverMsg:
    m.finishWorker()
    let sd = SkillDiscoverMsg(msg)
    if not sd.ok:
      return (Model(m), m.flash(sd.err, isErr = true))
    if sd.skills.len == 1:
      let sk = sd.skills[0]
      var rels: seq[string]
      for f in sk.files: rels.add(f.relPath)
      try:
        agentSkills.writeSkillFromSelection(
          SelectedSkill(name: sk.name, baseDir: sk.fullDir, relFiles: rels),
          sd.source, sd.repoDir, m.data.dataDir)
        discard agentSkills.linkSkills(m.data.dataDir)
      finally:
        if sd.tmpDir.len > 0 and dirExists(sd.tmpDir): removeDir(sd.tmpDir)
      m.reload()
      return (Model(m), m.flash("installed & linked skill " & sk.name))
    m.cleanupSkillSelect()
    m.skillSelect = SkillSelectState(
      sourceRaw: sd.sourceRaw,
      source: sd.source,
      tmpDir: sd.tmpDir,
      repoDir: sd.repoDir,
      skills: sd.skills,
      selected: newSeqWith(sd.skills.len, true),
      cursor: 0,
    )
    m.mode = modeSkillSelect
    return (Model(m), nil)

  if msg of WorkerDoneMsg:
    m.finishWorker()
    let wm = WorkerDoneMsg(msg)
    if wm.reload:
      m.reload()
    if wm.detailLines.len > 0:
      m.openReader(wm.detailTitle, wm.detailLines)
    return (Model(m), m.flash(wm.message, isErr = not wm.ok))

  if not (msg of KeyPressMsg):
    return (Model(m), nil)

  let key = KeyPressMsg(msg).key
  if key.matchString("ctrl+c"):
    m.cleanupSkillSelect()
    return (Model(m), Quit)

  case m.mode
  of modeOverlay:
    let maxBody = max(6, m.height - 12)
    let maxScroll = max(0, readerWrappedCount(m.overlayLines, m.width) - maxBody)
    if key.matchString("esc", "q"):
      m.mode = modeMain
    elif key.matchString("e") and m.overlayEditPath.len > 0:
      let p = m.overlayEditPath
      let t = m.overlayTitle
      let hadItem = m.overlayHasItem
      let it = m.overlayEditItem
      m.mode = modeMain
      if hadItem:
        return (Model(m), m.editItemInEditor(it))
      return (Model(m), launchEditorCmd(p, t, appConfig().editor))
    elif key.matchString("j", "down"):
      m.overlayScroll = min(maxScroll, m.overlayScroll + 1)
    elif key.matchString("k", "up"):
      m.overlayScroll = max(0, m.overlayScroll - 1)
    elif key.matchString("ctrl+d", "pgdn"):
      m.overlayScroll = min(maxScroll, m.overlayScroll + max(4, maxBody div 2))
    elif key.matchString("ctrl+u", "pgup"):
      m.overlayScroll = max(0, m.overlayScroll - max(4, maxBody div 2))
    elif key.matchString("g", "home"):
      m.overlayScroll = 0
    elif key.matchString("G", "end"):
      m.overlayScroll = maxScroll
    return (Model(m), nil)

  of modeConfirm:
    if key.matchString("esc", "n", "N"):
      m.mode = modeMain
      return (Model(m), m.flash("cancelled"))
    elif key.matchString("left", "right", "h", "l", "tab"):
      m.confirm.yesFocused = not m.confirm.yesFocused
    elif key.matchString("y", "Y"):
      m.mode = modeMain
      return (Model(m), m.executeDelete())
    elif key.matchString("enter"):
      m.mode = modeMain
      if m.confirm.yesFocused:
        return (Model(m), m.executeDelete())
      return (Model(m), m.flash("cancelled"))
    return (Model(m), nil)

  of modeForm:
    if key.matchString("esc"):
      m.mode = modeMain
      m.form = FormState()
      return (Model(m), nil)
    elif key.matchString("tab", "down"):
      if m.form.fields.len > 1:
        m.form.fields[m.form.focus].input.focused = false
        m.form.focus = (m.form.focus + 1) mod m.form.fields.len
        m.form.fields[m.form.focus].input.focused = true
      return (Model(m), nil)
    elif key.matchString("shift+tab", "up"):
      if m.form.fields.len > 1:
        m.form.fields[m.form.focus].input.focused = false
        m.form.focus = (m.form.focus - 1 +
            m.form.fields.len) mod m.form.fields.len
        m.form.fields[m.form.focus].input.focused = true
      return (Model(m), nil)
    elif key.matchString("enter", "ctrl+s"):
      return (Model(m), m.submitForm())
    else:
      if m.form.fields.len > 0:
        m.form.fields[m.form.focus].input.update(msg)
      return (Model(m), nil)

  of modeMenu:
    if key.matchString("esc", "q"):
      m.mode = modeMain
      m.menu = MenuState()
      return (Model(m), nil)
    elif key.matchString("j", "down"):
      if m.menu.entries.len > 0:
        m.menu.cursor = (m.menu.cursor + 1) mod m.menu.entries.len
    elif key.matchString("k", "up"):
      if m.menu.entries.len > 0:
        m.menu.cursor = (m.menu.cursor - 1 +
            m.menu.entries.len) mod m.menu.entries.len
    elif key.matchString("enter"):
      if m.menu.entries.len > 0:
        let choice = m.menu.entries[m.menu.cursor].id
        if m.menu.kind == menuSync:
          return (Model(m), m.runSyncChoice(choice))
    else:
      for e in m.menu.entries:
        if key.text == e.key:
          if m.menu.kind == menuSync:
            return (Model(m), m.runSyncChoice(e.id))
    return (Model(m), nil)

  of modeSearch:
    if key.matchString("esc"):
      m.mode = modeMain
      return (Model(m), nil)
    elif key.matchString("down", "ctrl+n"):
      if m.search.hits.len > 0:
        m.search.cursor = min(m.search.hits.high, m.search.cursor + 1)
      return (Model(m), nil)
    elif key.matchString("up", "ctrl+p"):
      m.search.cursor = max(0, m.search.cursor - 1)
      return (Model(m), nil)
    elif key.matchString("enter"):
      if m.search.hits.len > 0:
        let hit = m.search.hits[clamp(m.search.cursor, 0, m.search.hits.high)]
        return (Model(m), m.jumpToSearchHit(hit, openEditor = false))
      return (Model(m), nil)
    elif key.matchString("ctrl+e"):
      if m.search.hits.len > 0:
        let hit = m.search.hits[clamp(m.search.cursor, 0, m.search.hits.high)]
        return (Model(m), m.jumpToSearchHit(hit, openEditor = true))
      return (Model(m), nil)
    else:
      m.search.input.update(msg)
      m.search.hits = runGlobalSearch(m.search.input.value(), m.data.dataDir)
      m.search.cursor = 0
      return (Model(m), nil)

  of modeSkillSelect:
    if key.matchString("esc", "q"):
      m.cleanupSkillSelect()
      m.mode = modeMain
      return (Model(m), m.flash("install cancelled"))
    elif key.matchString("j", "down"):
      if m.skillSelect.skills.len > 0:
        m.skillSelect.cursor = min(m.skillSelect.skills.high,
            m.skillSelect.cursor + 1)
    elif key.matchString("k", "up"):
      m.skillSelect.cursor = max(0, m.skillSelect.cursor - 1)
    elif key.code == KeySpace:
      if m.skillSelect.cursor < m.skillSelect.selected.len:
        m.skillSelect.selected[m.skillSelect.cursor] = not m.skillSelect.selected[
            m.skillSelect.cursor]
    elif key.matchString("a"):
      let allOn = m.skillSelect.selected.allIt(it)
      for i in 0 ..< m.skillSelect.selected.len:
        m.skillSelect.selected[i] = not allOn
    elif key.matchString("enter"):
      return (Model(m), m.installSelectedSkills())
    return (Model(m), nil)

  of modeFilter:
    if key.matchString("esc"):
      m.filter = ""
      m.filterInput.clear()
      m.mode = modeMain
      m.clampSelection()
      return (Model(m), nil)
    elif key.matchString("enter"):
      m.filter = m.filterInput.value().strip()
      m.mode = modeMain
      m.cursor = 0
      m.detailScroll = 0
      m.clampSelection()
      return (Model(m), nil)
    else:
      m.filterInput.update(msg)
      m.filter = m.filterInput.value().strip()
      m.cursor = 0
      m.detailScroll = 0
      m.clampSelection()
      return (Model(m), nil)

  of modeMain:
    let selForKey = selectedItem(m)
    let keyCtx = [
      ("pillar", ($m.pillar).toLowerAscii()),
      ("tab", ($m.pillar).toLowerAscii()),
      ("selected_name", if selForKey.found: selForKey.item.title else: ""),
      ("selected_id", if selForKey.found: selForKey.item.id else: ""),
      ("edit_path", if selForKey.found: selForKey.item.editPath else: ""),
      ("data_dir", m.data.dataDir),
    ]
    var customAct: TuiKeyAction
    {.cast(gcsafe).}:
      customAct = dispatchTuiKey($m.pillar, $key, keyCtx)
    case customAct.kind
    of tkDisabled:
      return (Model(m), nil)
    of tkQuit:
      m.cleanupSkillSelect()
      return (Model(m), Quit)
    of tkReload:
      m.reload(reloadCfg = true)
      return (Model(m), m.flash("reloaded store & config"))
    of tkPillar:
      m.switchPillar(pillarFromName(customAct.pillar))
      return (Model(m), nil)
    of tkOverlay:
      m.openReader(customAct.title, customAct.content.splitLines())
      return (Model(m), nil)
    of tkMessage:
      if customAct.message.len > 0:
        return (Model(m), m.flash(customAct.message,
            isErr = customAct.message.startsWith("failed:")))
      return (Model(m), nil)
    of tkCommand:
      return (Model(m), Batch(m.flash("running: " & customAct.command & "…"),
          m.startWorker(tempSubcommandCmd(customAct.command, m.data.dataDir,
              customAct.quiet))))
    of tkNone:
      discard

    if key.matchString("q"):
      if m.inDrill():
        discard m.popDrill()
        return (Model(m), nil)
      return (Model(m), Quit)
    elif key.matchString("1"): m.switchPillar(pkTemplates)
    elif key.matchString("2"): m.switchPillar(pkAgents)
    elif key.matchString("3"): m.switchPillar(pkSkills)
    elif key.matchString("4"): m.switchPillar(pkRules)
    elif key.matchString("tab", "]"): m.stepScopeOrTab(1)
    elif key.matchString("shift+tab", "["): m.stepScopeOrTab(-1)
    elif key.matchString("j", "down"): m.moveCursor(1)
    elif key.matchString("k", "up"): m.moveCursor(-1)
    elif key.matchString("pgdn", "f"): m.movePage(1)
    elif key.matchString("pgup", "b"): m.movePage(-1)
    elif key.matchString("l", "right"):
      let items = filteredItems(m)
      if totalPages(items.len, max(1, m.perPage)) > 1:
        m.movePage(1)
      else:
        let sel = selectedItem(m)
        if sel.found and sel.item.drillable:
          discard m.pushDrill(sel.item)
    elif key.matchString("h", "left"):
      let items = filteredItems(m)
      if m.page > 0:
        m.movePage(-1)
      elif m.inDrill():
        discard m.popDrill()
      elif totalPages(items.len, max(1, m.perPage)) > 1:
        m.movePage(-1)
    elif key.matchString("g", "home"):
      m.cursor = 0
      m.detailScroll = 0
      m.clampSelection()
    elif key.matchString("G", "end"):
      let items = filteredItems(m)
      if items.len > 0:
        m.cursor = items.high
        m.detailScroll = 0
        m.clampSelection()
    elif key.matchString("J", "ctrl+d"):
      let sel = selectedItem(m)
      if sel.found:
        let prevW = max(28, m.width - max(44, ((m.width - 4) * 58) div 100) - 7)
        let total = wrappedDetailLines(sel.item, prevW).len
        let step = if key.matchString("ctrl+d"): 8 else: 3
        m.detailScroll = clamp(m.detailScroll + step, 0, max(0, total - 4))
    elif key.matchString("K", "ctrl+u"):
      let step = if key.matchString("ctrl+u"): 8 else: 3
      m.detailScroll = max(0, m.detailScroll - step)
    elif key.matchString("v"):
      if m.width >= 96:
        m.showPreview = not previewVisible(m)
        m.previewToggled = true
      else:
        let sel = selectedItem(m)
        if sel.found:
          m.openReader(sel.item.title, sel.item.detail, sel.item.editPath,
              sel.item, true)
    elif key.matchString("enter"):
      let sel = selectedItem(m)
      if sel.found:
        if sel.item.drillable:
          discard m.pushDrill(sel.item)
        else:
          m.openReader(sel.item.title, sel.item.detail, sel.item.editPath,
              sel.item, true)
    elif key.matchString("esc"):
      if m.filter.len > 0:
        m.filter = ""
        m.filterInput.clear()
        m.clampSelection()
      elif m.inDrill():
        discard m.popDrill()
      elif m.showFullHelp:
        m.showFullHelp = false
        m.clampSelection()
    elif key.matchString("backspace"):
      if m.inDrill():
        discard m.popDrill()
    elif key.matchString("/"):
      m.filterInput = mkInput(m.filter, "filter items…")
      m.filterInput.focused = true
      m.mode = modeFilter
    elif key.matchString("F", "ctrl+f"):
      m.openSearchModal()
    elif key.matchString("?"):
      m.showFullHelp = not m.showFullHelp
      m.clampSelection()
    elif key.matchString("e"):
      let sel = selectedItem(m)
      if sel.found:
        return (Model(m), m.editItemInEditor(sel.item))
    elif key.matchString("a"):
      return (Model(m), m.openAddForm())
    elif key.matchString("d"):
      return (Model(m), m.requestDelete())
    elif key.matchString("i"):
      if m.pillar == pkTemplates:
        m.openForm(formInstallTemplate, "Install Template",
            "Local directory, git URL, or github:owner/repo", @[
          FormField(label: "Source", input: mkInput("", "github:owner/repo")),
        ])
      else:
        m.openForm(formInstallSkill, "Install Skill",
            "owner/repo, git URL, web tree URL, or local folder", @[
          FormField(label: "Source", input: mkInput("", "owner/repo")),
        ])
    elif key.matchString("u"):
      if m.pillar == pkSkills or (m.inDrill() and m.currentDrill().kind == dkSkill):
        var names: seq[string]
        if m.inDrill() and m.currentDrill().kind == dkSkill:
          names = @[m.currentDrill().id]
        else:
          let sel = selectedItem(m)
          if sel.found and sel.item.kind == ikSkill:
            names = @[sel.item.id]
        return (Model(m), Batch(m.flash("updating skill(s) from git…"),
            m.startWorker(skillUpdateCmd(names, m.data.dataDir))))
    elif key.matchString("p"):
      if m.pillar in {pkAgents, pkSkills, pkRules}:
        let rep = agentApply.applyAll(root = m.data.dataDir)
        m.reload()
        let msg = "applied " & $rep.agentsWritten & " agents · +" &
            $rep.skillsLinked & " links · " & $rep.rulesWritten.len & " rules"
        return (Model(m), m.flash(msg))
    elif key.matchString("A"):
      let sel = selectedItem(m)
      var tplName = ""
      if m.inDrill() and m.currentDrill().kind == dkTemplate:
        tplName = m.currentDrill().id
      elif sel.found and sel.item.kind == ikTemplate:
        tplName = sel.item.id
      if tplName.len > 0:
        let codeRoot = if appConfig().codeRoot.len > 0: appConfig().codeRoot else: getCurrentDir()
        let defKind = if appConfig().defaultKind.len > 0: appConfig().defaultKind else: "lib"
        m.openForm(formApplyTemplate, "Apply Template · " & tplName,
            "Scaffolds a new directory from this template", @[
          FormField(label: "Target directory", input: mkInput(codeRoot /
              "new-project", "~/data/code/app")),
          FormField(label: "Project name (optional, defaults to dir name)",
              input: mkInput("", "new-project")),
          FormField(label: "Kind (`lib` default or `bin`)",
              input: mkInput(defKind, "lib")),
          FormField(label: "Flavour (env/build system, optional)",
              input: mkInput("", "default")),
        ], contextId = tplName)
    elif key.matchString("B"):
      let root = m.data.dataDir
      if m.pillar == pkTemplates:
        let t = seedTemplates(false, root)
        m.reload()
        return (Model(m), m.flash("seeded templates: +" & $t.added &
            " added, " & $t.skipped & " existing"))
      elif m.pillar in {pkAgents, pkSkills}:
        let a = agentRender.seedAgents(false, root)
        let s = agentSkills.seedSkills(false, root)
        discard agentSkills.linkSkills(root)
        m.reload()
        return (Model(m), m.flash("seeded agents(+" & $a.added &
            ") · skills(+" & $s.added & ")"))
    elif key.matchString("V"):
      var targetSkill = ""
      if m.inDrill() and m.currentDrill().kind == dkSkill:
        targetSkill = m.currentDrill().id
      elif m.pillar == pkSkills:
        let sel = selectedItem(m)
        if sel.found and sel.item.kind == ikSkill:
          targetSkill = sel.item.id
      let title =
        if targetSkill.len > 0: "Skill Validation · " & targetSkill
        else: "Skill Validation · All Skills"
      let editP =
        if targetSkill.len > 0: skillsDir(m.data.dataDir) / targetSkill / "SKILL.md"
        else: ""
      m.openReader(title, buildSkillValidationLines(targetSkill,
          m.data.dataDir), editPath = editP)
    elif key.matchString("X"):
      var targetSkill = ""
      if m.inDrill() and m.currentDrill().kind == dkSkill:
        targetSkill = m.currentDrill().id
      let title =
        if targetSkill.len > 0: "<available_skills> · " & targetSkill
        else: "<available_skills> Prompt XML"
      m.openReader(title, buildSkillPromptLines(targetSkill, m.data.dataDir))
    elif key.matchString("W"):
      if m.pillar == pkSkills or (m.inDrill() and m.currentDrill().kind == dkSkill):
        var targetDir = ""
        if m.inDrill() and m.currentDrill().kind == dkSkill:
          targetDir = agentSkills.resolveStoreSkillDir(m.currentDrill().id,
              skillsDir(m.data.dataDir))
        else:
          let sel = selectedItem(m)
          if sel.found and sel.item.kind == ikSkill:
            targetDir = agentSkills.resolveStoreSkillDir(sel.item.id,
                skillsDir(m.data.dataDir))
        if targetDir.len > 0:
          let rep = agentSkills.fixSkill(targetDir)
          m.reload()
          if rep.changes.len == 0:
            return (Model(m), m.flash(rep.dirName & ": no auto-fixes needed"))
          return (Model(m), m.flash("fixed " & rep.dirName & ": " &
              rep.changes.join(", ")))
    elif key.matchString("D"):
      if m.pillar == pkSkills:
        m.openReader("Skill Target Diff", buildSkillDiffLines(m.data.dataDir))
    elif key.matchString("O"):
      if m.pillar == pkSkills:
        var rep: CollectReport
        {.cast(gcsafe).}:
          rep = agentSkillOps.collectSkills(root = m.data.dataDir)
        m.reload()
        if rep.collected.len > 0:
          return (Model(m), m.flash("collected " & $rep.collected.len & " skill(s)"))
        if rep.blocked.len > 0:
          return (Model(m), m.flash("audit blocked " & $rep.blocked.len &
              " skill(s)", isErr = true))
        return (Model(m), m.flash("no unmanaged skills found in targets"))
    elif key.matchString("S"):
      m.openSyncMenu()
    elif key.matchString("C"):
      return (Model(m), m.editConfigInEditor())
    elif key.matchString("I"):
      m.openReader("temp doctor", doctorLines(m.data.dataDir))
    elif key.matchString("r"):
      m.reload(reloadCfg = true)
      return (Model(m), m.flash("reloaded store & config"))

  (Model(m), nil)

method view(m: TempApp): View =
  let base = renderDashboard(m)
  var content = base
  case m.mode
  of modeMain, modeFilter:
    discard
  of modeOverlay:
    content = composeModal(base, renderReaderModal(m))
  of modeConfirm:
    content = composeModal(base, renderConfirmModal(m))
  of modeForm:
    content = composeModal(base, renderFormModal(m))
  of modeMenu:
    content = composeModal(base, renderMenuModal(m))
  of modeSearch:
    content = composeModal(base, renderSearchModal(m))
  of modeSkillSelect:
    content = composeModal(base, renderSkillSelectModal(m))
  result = newView(content)
  result.altScreen = true
  result.windowTitle = "temp"

proc newTempApp*(snap: TuiSnapshot; startPillar: PillarKind;
    decorClient: DecorClient = nil; width = 100; height = 30): TempApp =
  result = TempApp(
    data: snap,
    decor: decorClient,
    pillar: startPillar,
    perPage: 5,
    spin: newSpinner(frames = LineFrames),
    filterInput: newTextInput(),
    width: width,
    height: height,
  )
  result.clampSelection()

proc runTui*(argsIn: seq[string] = @[]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    tuiHelp(); return
  let snapshot = popFlag(args, ["--snapshot"])
  rejectUnknownOptions(args)
  if args.len > 0:
    die("Unknown tui argument: " & args[0], 2)

  let cfg = appConfig()
  let snap = loadTuiSnapshot()
  if snapshot:
    stdout.write(renderSnapshot(snap))
    return

  let startPillar = pillarFromName(cfg.tuiStartPillar)
  let decorClient = newDecorClient(cfg.decor)
  defer: closeDecor(decorClient)
  let app = newTempApp(snap, startPillar, decorClient)
  discard newProgram(Model(app)).run()
