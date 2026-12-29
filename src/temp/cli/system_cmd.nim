## System commands: `temp init`, `temp config`, `temp search`, and `temp doctor`.

import std/[os, strutils]

import ../agents/apply as agentApply
import ../agents/audit as agentAudit
import ../agents/render as agentRender
import ../agents/rules as agentRules
import ../agents/skill_ops as agentSkillOps
import ../agents/skills as agentSkills
import ../agents/tools as agentTools
import ../core/cliargs
import ../core/config
import ../core/fs
import ../core/lua/hostapi
import ../core/lua/prelude
import ../core/lua/vm
import ../core/paths
import ../core/store_git
import ../core/ui
import ../templates/search
import ../templates/templates

const StarterConfig = """local temp = require("temp")

-- Core preferences
-- temp.code_root = "~/code"
-- temp.editor = "hx"
-- temp.default_flavour = "nix"
-- temp.store.repo = "owner/repo"
-- temp.skills.targets = { "~/.claude/skills", "~/.codex/skills", "~/.agents/skills", "~/.config/magi/skills" }

-- CLI & TUI colors (256-color index, #rrggbb, or ANSI color name)
-- temp.ui.colors.accent = "#a78bfa"
-- temp.tui.colors.accent = "#a78bfa"
-- temp.tui.start_pillar = "templates"

-- Lifecycle hooks
-- temp.on.apply(function(ctx) end)
"""

proc handleSearch*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    echo heading("temp search", "full-text search across templates, agents, skills, and rules") & """


Usage: temp search QUERY
"""
    return
  rejectUnknownOptions(args)
  let query = args.join(" ").strip()
  if query.len == 0:
    die("Usage: temp search QUERY", 2)
  let res = searchStore(query)
  if res.files.len == 0:
    notice("No matches for '" & query & "'")
    return
  echo heading("Search", query & " (" & $res.files.len & " matches)")
  for hit in res.files:
    echo "  " & accent("[" & hit.kind & "]") & " " & strong(hit.name) &
        mute(" · " & hit.relPath)
    if hit.snippet.len > 0:
      echo "    " & mute(hit.snippet)

proc handleInit*(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    echo heading("temp init", "initialize the unified temp store") & """


Usage: temp init [--seed] [--force]

Options:
  --seed        seed bundled templates, starter agents, and starter skills into the store
  --force       overwrite existing files when seeding
"""
    return
  let seed = popFlag(args, ["--seed"])
  let force = popFlag(args, ["--force"])
  rejectUnknownOptions(args)
  if args.len > 0:
    die("Usage: temp init [--seed] [--force]", 2)

  let root = ensureStoreLayout()
  success("Initialized temp store: " & accent(root))

  if seed:
    let t = seedTemplates(force, root)
    let a = agentRender.seedAgents(force, root)
    let s = agentSkills.seedSkills(force, root)
    notice("Seeded: templates(+" & $t.added & ") · agents(+" & $a.added &
        ") · skills(+" & $s.added & ")")

proc handleConfig*(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    echo heading("temp config", "inspect, check, scaffold, or edit ~/.config/temp/init.lua") & """


Usage: temp config [show | path | check | init [--force] | edit]
"""
    return
  let sub = if args.len == 0: "show" else: args[0]
  if args.len > 0: args.delete(0)

  case sub
  of "path":
    rejectUnknownOptions(args)
    echo configFile()
  of "init":
    let force = popFlag(args, ["-f", "--force"])
    rejectUnknownOptions(args)
    let target = configFile()
    if fileExists(target) and not force:
      die("Config already exists at " & target & " (pass --force to overwrite)", 2)
    atomicWriteFile(target, StarterConfig)
    success("Wrote " & accent(target))
  of "edit":
    rejectUnknownOptions(args)
    let target = configFile()
    if not fileExists(target):
      atomicWriteFile(target, StarterConfig)
    if not openInEditor(target, appConfig().editor):
      die("Editor exited with an error")
  of "check":
    rejectUnknownOptions(args)
    let target = configFile()
    if not fileExists(target):
      notice("No config file at " & target & " (using defaults)")
      return
    var vm = newLuaVm()
    defer: vm.close()
    try:
      vm.run(TempPrelude, "=[temp prelude]")
      registerHostApi(vm.L)
      vm.runText(readFile(target), "@" & target)
      success("Config OK: " & accent(target))
    except LuaError as err:
      die("Config error: " & err.msg)
  of "show", "info":
    rejectUnknownOptions(args)
    let cfg = appConfig()
    echo heading("temp config", if cfg.configPath.len >
        0: cfg.configPath else: "defaults")
    echo facts([
      ("config file", if cfg.configPath.len >
          0: cfg.configPath else: "(none — `temp config init`)"),
      ("data root", dataRoot()),
      ("store repo", if cfg.store.repo.len >
          0: cfg.store.repo else: "(none)"),
      ("code root", if cfg.codeRoot.len > 0: cfg.codeRoot else: "~/code"),
      ("editor", if cfg.editor.len > 0: cfg.editor else: getEnv("VISUAL",
          getEnv("EDITOR", "vi"))),
      ("default flavour", if cfg.defaultFlavour.len >
          0: cfg.defaultFlavour else: "(template default)"),
      ("default kind", if cfg.defaultKind.len >
          0: cfg.defaultKind else: "lib"),
    ])
  else:
    die("Unknown config subcommand: " & sub, 2)

type
  Verdict = enum vOk, vWarn, vFail
  Check = object
    name, detail, fix: string
    verdict: Verdict

proc checkTool(name, bin, fix: string; required = false): Check =
  let found = findExe(bin)
  if found.len > 0:
    Check(name: name, verdict: vOk, detail: found)
  else:
    Check(name: name, verdict: if required: vFail else: vWarn,
        detail: "not on $PATH", fix: fix)

proc handleDoctor*(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    echo heading("temp doctor", "check tools, unified store, and coding agents") & """


Usage: temp doctor
"""
    return
  rejectUnknownOptions(args)

  var checks: seq[Check]
  checks.add(checkTool("git", "git", "install git", required = true))
  checks.add(checkTool("git-flow", "git-flow", "install gitflow"))

  let root = dataRoot()
  let templates = listTemplates(root)
  let agents = agentRender.listAgents(root)
  let skills = agentSkills.listSkills(root)
  let rules = agentRules.listRuleScopes(root)
  checks.add(Check(name: "store", verdict: vOk,
      detail: root & " (" & $templates.len & " templates, " & $agents.len &
      " agents, " & $skills.len & " skills, " & $rules.len & " rules)"))

  let st = storeStatus(root)
  let cfgRepo = appConfig().store.repo
  if st.isGit:
    let dirtyCount = st.staged.len + st.modified.len + st.untracked.len
    var parts: seq[string]
    parts.add(st.branch)
    if st.remote.len > 0:
      parts.add(st.remote)
    if dirtyCount == 0:
      parts.add("clean")
    else:
      parts.add($dirtyCount & " pending change(s)")
    if st.ahead > 0 or st.behind > 0:
      parts.add("+" & $st.ahead & "/-" & $st.behind)
    let verdict = if dirtyCount > 0 or st.behind > 0: vWarn else: vOk
    let fix =
      if st.behind > 0: "run `temp store pull` to fetch remote updates"
      elif dirtyCount > 0: "run `temp store push` to publish local changes"
      else: ""
    checks.add(Check(name: "store git", verdict: verdict,
        detail: parts.join(" · "), fix: fix))
  elif cfgRepo.len > 0:
    checks.add(Check(name: "store git", verdict: vWarn,
        detail: "configured (" & cfgRepo &
        ") but local store is not a git repo",
        fix: "run `temp store init --from " & cfgRepo & "`"))

  let tools = agentTools.installedTools()
  if tools.len == 0:
    checks.add(Check(name: "coding tools", verdict: vWarn,
        detail: "none detected",
        fix: "install claude, opencode, codex, gemini, muse, or magi"))
  else:
    checks.add(Check(name: "coding tools", verdict: vOk,
        detail: tools.join(", ") & " · " & $agents.len & " profiles, " &
            $skills.len & " skills"))

  if skills.len > 0:
    var specErrors = 0
    var specWarnings = 0
    var specClean = 0
    for s in skills:
      if s.errorCount > 0: inc specErrors
      elif s.warningCount > 0: inc specWarnings
      else: inc specClean
    if specErrors > 0:
      let det = $specClean & " clean · " & $specWarnings & " warning(s) · " &
          $specErrors & " error(s)"
      checks.add(Check(name: "skill spec", verdict: vWarn, detail: det,
          fix: "run `temp skill validate` to inspect agentskills.io compliance"))
    elif specWarnings > 0:
      checks.add(Check(name: "skill spec", verdict: vOk,
          detail: $specClean & " clean · " & $specWarnings &
              " with progressive-disclosure notes"))
    else:
      checks.add(Check(name: "skill spec", verdict: vOk,
          detail: "all " & $skills.len &
          " skills pass agentskills.io/specification"))

    var auditCrit = 0
    var auditHigh = 0
    for s in skills:
      auditCrit += s.auditCritical
      auditHigh += s.auditHigh
    if auditCrit > 0 or auditHigh > 0:
      let det = $auditCrit & " critical · " & $auditHigh & " high finding(s)"
      checks.add(Check(name: "skill audit", verdict: vWarn, detail: det,
          fix: "run `temp skill audit` to inspect security findings"))
    else:
      checks.add(Check(name: "skill audit", verdict: vOk,
          detail: "no critical/high security findings across " & $skills.len &
              " skills"))

  echo heading("temp doctor", "system diagnostics")
  echo ""
  var failed = 0
  for c in checks:
    let sym = case c.verdict
      of vOk: good("✓")
      of vWarn: warning("!")
      of vFail: bad("✗")
    if c.verdict == vFail: inc failed
    echo "  " & sym & " " & padRight(strong(c.name), 16) & c.detail
    if c.fix.len > 0:
      echo "    " & mute("fix: " & c.fix)
  if failed > 0:
    quit(1)

proc handleBackup*(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    echo heading("temp backup", "snapshot the unified temp store to a .tar.gz archive") & """


Usage: temp backup [OUTFILE]
       temp backup --list
"""
    return
  let showList = popFlag(args, ["-l", "--list"])
  rejectUnknownOptions(args)
  if showList:
    let items = agentSkillOps.listBackups()
    if items.len == 0:
      notice("No backups found in " & agentSkillOps.backupsDir())
      return
    echo heading("temp backups", agentSkillOps.backupsDir())
    for item in items:
      echo "  " & accent("· ") & padRight(item.name, 36) & mute(
          agentSkills.formatBytes(item.size))
    return
  let outFile = if args.len > 0: args[0] else: ""
  try:
    let res = agentSkillOps.backupStore(outFile)
    success("Backup created: " & accent(res.archivePath) & " (" &
        agentSkills.formatBytes(res.size) & " · " & res.entries.join(", ") & ")")
  except CatchableError as err:
    die(err.msg)

proc handleRestore*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    echo heading("temp restore", "restore the unified temp store from a backup archive") & """


Usage: temp restore ARCHIVE [--force] [--no-link]
"""
    return
  let force = popFlag(args, ["-f", "--force"])
  let noLink = popFlag(args, ["--no-link"])
  rejectUnknownOptions(args)
  requireArgs(args, 1, "temp restore ARCHIVE [--force] [--no-link]")
  try:
    let restored = agentSkillOps.restoreStore(args[0], force = force)
    success("Restored from " & accent(args[0]) & ": " & restored.join(", "))
    if not noLink:
      let lnk = agentSkills.linkSkills()
      notice("Skills synced: " & $(lnk.linked + lnk.copied) & " active")
  except CatchableError as err:
    die(err.msg)

proc printStoreHelp() =
  echo heading("temp store", "manage the git-backed unified temp store") & """


Usage:
  temp store init [--from <repo>] [--branch <br>] [--seed] [--force] [--no-apply]
  temp store status
  temp store pull [--branch <br>] [--no-apply] [--skip-audit]
  temp store push [-m <msg>] [--dry-run] [--no-pull]
"""

proc applyAfterStoreSync(root: string) =
  let rep = agentApply.applyAll(false, root)
  notice("Applied: " & $rep.agentsWritten & " agent(s) · " &
      $rep.skillsLinked & " skill link(s) · " & $rep.rulesWritten.len &
      " rule file(s)")

proc auditAfterStorePull(root: string) =
  let cfg = appConfig().skillAudit
  let skills = agentSkills.listSkills(root)
  var flagged: seq[string]
  for sk in skills:
    let rep = agentAudit.auditSkill(sk.dir, cfg)
    if agentAudit.auditBlocked(rep, cfg.blockLevel):
      flagged.add(sk.name & " (" & $rep.criticalCount & "C/" &
          $rep.highCount & "H)")
  if flagged.len > 0:
    echo warning("! ") & "Security audit flagged incoming skills: " &
        flagged.join(", ") & " (run `temp skill audit`)"

proc handleStore*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or args[0] in ["-h", "--help"]:
    printStoreHelp()
    return
  let sub = args[0]
  args.delete(0)

  case sub
  of "init":
    if popFlag(args, ["-h", "--help"]):
      printStoreHelp()
      return
    let fromArg = popValue(args, ["--from", "-r", "--repo"])
    let branchArg = popValue(args, ["-b", "--branch"])
    let seed = popFlag(args, ["--seed"])
    let force = popFlag(args, ["-f", "--force"])
    let noApply = popFlag(args, ["--no-apply"])
    rejectUnknownOptions(args)
    if args.len > 1:
      die("Usage: temp store init [--from <repo>] [--branch <br>] [--seed] [--force] [--no-apply]", 2)

    let cfg = appConfig()
    let repoSpec =
      if fromArg.len > 0: fromArg
      elif args.len == 1: args[0]
      elif not seed and cfg.store.repo.len > 0: cfg.store.repo
      else: ""
    let branch = if branchArg.len > 0: branchArg else: cfg.store.branch

    if repoSpec.len > 0:
      try:
        let res = storeInitFromRepo(repoSpec, branch = branch, force = force)
        let verb =
          if res.cloned: "Cloned store"
          elif res.attached: "Attached store remote"
          else: "Store already linked"
        success(verb & ": " & accent(res.root) & " (" & res.branch & " <- " &
            res.remote & ")")
        if not noApply and cfg.store.autoApply:
          applyAfterStoreSync(res.root)
      except CatchableError as err:
        die(err.msg)
    else:
      let root = ensureStoreLayout()
      success("Initialized temp store: " & accent(root))
      if seed:
        let t = seedTemplates(force, root)
        let a = agentRender.seedAgents(force, root)
        let s = agentSkills.seedSkills(force, root)
        notice("Seeded: templates(+" & $t.added & ") · agents(+" & $a.added &
            ") · skills(+" & $s.added & ")")

  of "status", "st":
    if popFlag(args, ["-h", "--help"]):
      printStoreHelp()
      return
    rejectUnknownOptions(args)
    let st = storeStatus()
    if not st.isGit:
      echo heading("temp store status", st.root)
      notice("Store is not a git repository yet")
      let cfgRepo = appConfig().store.repo
      if cfgRepo.len > 0:
        notice("Configured repo: " & cfgRepo &
            " — run `temp store init --from " & cfgRepo & "`")
      else:
        notice("Run `temp store init --from <owner/repo>` to connect a GitHub repo")
      return
    let tracking =
      if st.ahead == 0 and st.behind == 0: "up to date"
      else: "+" & $st.ahead & " ahead / -" & $st.behind & " behind"
    echo heading("temp store status", st.root)
    echo facts([
      ("branch", st.branch),
      ("remote", if st.remote.len > 0: st.remote else: "(none)"),
      ("sync", tracking),
    ])
    let totalDirty = st.staged.len + st.modified.len + st.untracked.len
    if totalDirty == 0:
      echo ""
      success("Working tree clean")
    else:
      echo ""
      for p in st.staged:
        echo "  " & good("A ") & p
      for p in st.modified:
        echo "  " & warning("M ") & p
      for p in st.untracked:
        echo "  " & accent("? ") & p
    let diffs = agentSkillOps.diffSkills()
    if diffs.len == 0:
      notice("Skill targets: all in sync")
    else:
      echo warning("! ") & "Skill targets: " & $diffs.len &
          " drift item(s) (run `temp skill diff`)"

  of "pull":
    if popFlag(args, ["-h", "--help"]):
      printStoreHelp()
      return
    let branchArg = popValue(args, ["-b", "--branch"])
    let noApply = popFlag(args, ["--no-apply"])
    let skipAudit = popFlag(args, ["--skip-audit"])
    rejectUnknownOptions(args)
    let cfg = appConfig()
    let branch = if branchArg.len > 0: branchArg else: cfg.store.branch
    try:
      let res = storePull(branch = branch)
      if res.changed:
        let shortRev =
          if res.afterRev.len >= 7: res.afterRev[0 .. 6] else: res.afterRev
        success("Pulled store (" & res.branch & " @ " & shortRev & ")")
      else:
        success("Store already up to date (" & res.branch & ")")
      if not skipAudit:
        auditAfterStorePull(res.root)
      if not noApply and cfg.store.autoApply:
        applyAfterStoreSync(res.root)
    except CatchableError as err:
      die(err.msg)

  of "push":
    if popFlag(args, ["-h", "--help"]):
      printStoreHelp()
      return
    let msgArg = popValue(args, ["-m", "--message"])
    let dryRun = popFlag(args, ["-n", "--dry-run"])
    let noPull = popFlag(args, ["--no-pull"])
    rejectUnknownOptions(args)
    if args.len > 1:
      die("Usage: temp store push [-m <msg>] [--dry-run] [--no-pull]", 2)
    let msg = if msgArg.len > 0: msgArg elif args.len == 1: args[0] else: ""
    try:
      let res = storePush(message = msg, dryRun = dryRun, noPull = noPull)
      if res.dryRun:
        echo heading("temp store push (dry-run)", res.root)
        if res.nothingToCommit:
          notice("Nothing to commit or push")
        else:
          echo facts([
            ("branch", res.branch),
            ("remote", res.remote),
            ("message", res.commitMsg),
            ("files", $res.files.len),
          ])
          for f in res.files:
            echo "  " & accent("· ") & f
      elif res.nothingToCommit:
        success("Store already clean and pushed (" & res.branch & ")")
      else:
        let shortSha =
          if res.commitSha.len >= 7: res.commitSha[0 .. 6] else: res.commitSha
        success("Pushed store (" & res.branch & " @ " & shortSha & " · " &
            $res.files.len & " file(s))")
    except CatchableError as err:
      die(err.msg)

  else:
    die("Unknown store subcommand: " & sub &
        " (use init, status, pull, or push)", 2)
