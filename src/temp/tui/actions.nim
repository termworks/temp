## Domain actions, $EDITOR suspension, and async workers (knot sync, skills, templates).

import std/[os, osproc, strutils, times]

import boba

import ../agents/apply as agentApply
import ../agents/render as agentRender
import ../agents/rules as agentRules
import ../agents/skills as agentSkills
import ../agents/tools as agentTools
import ../core/config
import ../core/fs
import ../core/lua/hostapi
import ../core/paths
import ../core/store_git
import ../templates/templates
import ./model

const StarterTemplateLua = """local temp = require("temp")

temp.template("$name", {
  description = "$description",
  language = "$language",
})
"""

proc resolveEditorCmd*(filePath, preferredEditor: string): tuple[exe: string;
    args: seq[string]] =
  var ed = preferredEditor.strip()
  if ed.len == 0: ed = getEnv("VISUAL").strip()
  if ed.len == 0: ed = getEnv("EDITOR").strip()
  if ed.len == 0: ed = "vi"
  let parts = ed.splitWhitespace()
  let exe = if parts.len > 0: parts[0] else: "vi"
  var args: seq[string]
  if parts.len > 1:
    args.add(parts[1 .. ^1])
  args.add(filePath)
  (exe, args)

proc launchEditorCmd*(filePath, label, preferredEditor: string;
    relinkSkills = false): Cmd =
  let (exe, args) = resolveEditorCmd(filePath, preferredEditor)
  let p = filePath
  let lbl = label
  let relink = relinkSkills
  ExecProcess(exe, args, proc (exitCode: int): Msg {.gcsafe.} =
    EditorDoneMsg(exitCode: exitCode, path: p, label: lbl,
        relinkSkills: relink))

proc materializeTemplateToStore*(tplName, root: string): string =
  let storeDir = templatesDir(root) / tplName
  if dirExists(storeDir):
    return storeDir
  let found = findTemplate(tplName, root)
  if not found.found:
    raise newException(IOError, "Template '" & tplName & "' not found")
  let srcDir = templatePath(found.spec)
  createDir(storeDir)
  copyDir(srcDir, storeDir)
  storeDir

proc resolveEditablePath*(item: TuiItem; root: string): tuple[path,
    label: string; relinkSkills: bool] =
  case item.kind
  of ikTemplate:
    let dir = materializeTemplateToStore(item.id, root)
    return (dir / ManifestName, item.id & "/" & ManifestName, false)
  of ikTemplateFile:
    let parts = item.id.split(':', 1)
    if parts.len == 2:
      let dir = materializeTemplateToStore(parts[0], root)
      return (dir / cleanRelPath(parts[1]), parts[0] & "/" & parts[1], false)
  of ikSkill:
    let dst = skillsDir(root) / item.id / "SKILL.md"
    if not fileExists(dst):
      atomicWriteFile(dst, StarterSkill.replace("$name", item.id).replace(
          "$description", "Reusable agent skill"))
    return (dst, item.id & "/SKILL.md", true)
  of ikSkillFile:
    return (item.editPath, item.title, true)
  of ikRule:
    let dst = agentRules.ruleFile(item.id, root)
    if not fileExists(dst):
      agentRules.writeRule(item.id, "# " & item.id & " rules\n\n", root)
    return (dst, "rules/" & item.id, false)
  else:
    discard
  (item.editPath, item.title, false)

proc statusExpireCmd*(token: int): Cmd =
  let tok = token
  Tick(initDuration(seconds = 4), proc (t: Time): Msg {.gcsafe.} =
    StatusExpireMsg(token: tok))

proc syncCmd*(mode, scope: string; showModal = false): Cmd =
  let m = mode
  let sc = scope.strip()
  let modal = showModal
  proc (): Msg {.gcsafe.} =
    let knotBin = findExe("knot")
    if knotBin.len == 0:
      return SyncDoneMsg(
        ok: false,
        label: "knot not found on PATH",
        output: "`knot` binary was not found on PATH.\nInstall knot and run `knot daemon` to sync temp across peers.",
        showModal: true,
      )
    var args = @["sync", "temp"]
    case m
    of "dry-run": args.add("--dry-run")
    of "pull": args.add("--pull")
    of "push": args.add("--push")
    else: discard
    if sc.len > 0:
      args.add("--only")
      args.add(sc)
    let (captured, code) = execCmdEx(quoteShellCommand(@[knotBin] & args))
    let clean = captured.strip()
    let lbl =
      if m == "dry-run": "sync dry-run"
      elif m == "pull": "sync pull"
      elif m == "push": "sync push"
      elif sc.len > 0: "sync " & sc
      else: "sync"
    SyncDoneMsg(
      ok: code == 0,
      label: lbl,
      output: if clean.len > 0: clean else: (if code ==
          0: "already up to date" else: "knot exited with status " & $code),
      showModal: modal or code != 0,
    )

proc storeGitCmd*(action: string; root: string; showModal = false): Cmd =
  let act = action
  let r = root
  let modal = showModal
  proc (): Msg {.gcsafe.} =
    try:
      var lbl = ""
      var output = ""
      {.cast(gcsafe).}:
        case act
        of "git-pull":
          lbl = "store pull"
          let res = storePull(root = r)
          let rep = agentApply.applyAll(false, res.root)
          let head = if res.changed: "Pulled " & res.branch & " @ " &
              (if res.afterRev.len >= 7: res.afterRev[0 ..
                  6] else: res.afterRev)
            else: "Already up to date (" & res.branch & ")"
          output = head & "\nApplied: " & $rep.agentsWritten & " agent(s), " &
              $rep.skillsLinked & " skill link(s), " & $rep.rulesWritten.len &
              " rule file(s)"
        of "git-push":
          lbl = "store push"
          let res = storePush(root = r)
          if res.nothingToCommit:
            output = "Store already clean and pushed (" & res.branch & ")"
          else:
            let sha = if res.commitSha.len >= 7: res.commitSha[0 ..
                6] else: res.commitSha
            output = "Pushed " & res.branch & " @ " & sha & " (" &
                $res.files.len & " file(s))\n" & res.commitMsg
        else:
          lbl = "store status"
          let st = storeStatus(r)
          if not st.isGit:
            output = "Store at " & st.root & " is not a git repository.\nRun `temp store init --from <owner/repo>`."
          else:
            var lines = @[
              "branch: " & st.branch,
              "remote: " & (if st.remote.len > 0: st.remote else: "(none)"),
              "ahead/behind: +" & $st.ahead & "/-" & $st.behind,
            ]
            let dirty = st.staged.len + st.modified.len + st.untracked.len
            if dirty == 0:
              lines.add("working tree: clean")
            else:
              lines.add("changes: " & $dirty)
              for f in st.staged: lines.add("  A " & f)
              for f in st.modified: lines.add("  M " & f)
              for f in st.untracked: lines.add("  ? " & f)
            output = lines.join("\n")
      SyncDoneMsg(ok: true, label: lbl, output: output, showModal: modal)
    except CatchableError as e:
      SyncDoneMsg(ok: false, label: act, output: e.msg, showModal: true)

proc skillDiscoverCmd*(sourceRaw: string): Cmd =
  let raw = sourceRaw.strip()
  proc (): Msg {.gcsafe.} =
    try:
      var src: agentSkills.SkillSource
      var tmp = ""
      var repoDir = ""
      var found: seq[agentSkills.DiscoveredSkill]
      {.cast(gcsafe).}:
        src = agentSkills.parseSkillSource(raw)
        if src.kind == sskGit:
          tmp = getTempDir() / ("temp-tui-skill-" & $getCurrentProcessId() &
              "-" & $epochTime().int)
          agentSkills.cloneSkillRepo(src, tmp)
          repoDir = tmp
        else:
          repoDir = src.path
        found = agentSkills.discoverSkills(repoDir, src.repoName, src.subpath)
      if found.len == 0:
        if tmp.len > 0 and dirExists(tmp): removeDir(tmp)
        return SkillDiscoverMsg(ok: false, err: "No SKILL.md found in " & raw,
            sourceRaw: raw)
      SkillDiscoverMsg(ok: true, sourceRaw: raw, source: src, tmpDir: tmp,
          repoDir: repoDir, skills: found)
    except CatchableError as e:
      SkillDiscoverMsg(ok: false, err: e.msg, sourceRaw: raw)

proc skillUpdateCmd*(names: seq[string]; root: string): Cmd =
  let targetNames = names
  let r = root
  proc (): Msg {.gcsafe.} =
    try:
      var upd = 0
      var skip = 0
      var details: seq[string]
      {.cast(gcsafe).}:
        let res = agentSkills.updateInstalledSkills(targetNames, r)
        upd = res.updated
        skip = res.skipped
        details = res.details
        discard agentSkills.linkSkills(r)
      let msg =
        if upd > 0: "updated " & $upd & " skill(s): " & details.join(", ")
        elif skip > 0: "no git-managed skills to update (" & $skip & " local skipped)"
        else: "all skills up to date"
      WorkerDoneMsg(ok: true, message: msg, reload: true)
    except CatchableError as e:
      WorkerDoneMsg(ok: false, message: "skill update failed: " & e.msg)

proc templateApplyCmd*(tplName, targetDir, projName, kind, flavour,
    root: string): Cmd =
  let tname = tplName
  let target = absolutePath(expandTilde(targetDir.strip())).normalizedPath()
  let pname = projName.strip()
  let reqKind = kind.strip()
  let flav = flavour.strip()
  let r = root
  proc (): Msg {.gcsafe.} =
    setHostOutputSuppressed(true)
    defer: setHostOutputSuppressed(false)
    try:
      var effective = pname
      var appliedKind = "lib"
      var fileCount = 0
      {.cast(gcsafe).}:
        let res = applyTemplate(tname, target, projectName = pname,
            requestedFlavour = flav, root = r, requestedKind = reqKind)
        effective = res.effectiveName
        appliedKind = res.kind
        fileCount = res.plan.copyFiles.len
      let msg = "scaffolded " & effective & " (" & appliedKind & ", " &
          $fileCount & " files) at " & target
      WorkerDoneMsg(ok: true, message: msg, reload: false)
    except CatchableError as e:
      WorkerDoneMsg(ok: false, message: "template apply failed: " & e.msg)

proc tempSubcommandCmd*(cmdline, root: string; quiet = false): Cmd =
  let parts = cmdline.strip().splitWhitespace()
  let r = root
  let isQuiet = quiet
  proc (): Msg {.gcsafe.} =
    if parts.len == 0:
      return WorkerDoneMsg(ok: false, message: "empty command")
    let exe = getAppFilename()
    let prevData = getEnv("TEMP_DATA")
    let cmd = "TEMP_DATA=" & quoteShell(r) & " " & quoteShellCommand(@[exe] & parts)
    discard prevData
    let (captured, code) = execCmdEx(cmd)
    let clean = captured.strip()
    let firstLine = if clean.len > 0: clean.splitLines()[0] else: (
        if code == 0: "done" else: "command failed (" & $code & ")")
    if not isQuiet and (code != 0 or clean.splitLines().len > 1):
      return WorkerDoneMsg(
        ok: code == 0,
        message: parts.join(" ") & ": " & firstLine,
        detailTitle: "temp " & parts.join(" "),
        detailLines: clean.splitLines(),
        reload: true,
      )
    WorkerDoneMsg(ok: code == 0, message: parts.join(" ") & ": " & firstLine,
        reload: true)

proc templateInstallCmd*(source, root: string): Cmd =
  let src = source.strip()
  let r = root
  proc (): Msg {.gcsafe.} =
    try:
      var names: seq[string]
      {.cast(gcsafe).}:
        names = installTemplate(src, force = false, root = r)
      WorkerDoneMsg(ok: true, message: "installed template(s): " & names.join(
          ", "), reload: true)
    except CatchableError as e:
      WorkerDoneMsg(ok: false, message: "template install failed: " & e.msg)

proc doctorLines*(root: string): seq[string] =
  let gitExe = findExe("git")
  let flowExe = findExe("git-flow")
  let knotExe = findExe("knot")
  let cfgPath = configFile()
  let tpls = listTemplates(root)
  let profs = agentRender.listAgents(root)
  let skills = agentSkills.listSkills(root)
  let rules = agentRules.listRuleScopes(root)
  let tools = agentTools.installedTools()

  var skillErrors = 0
  var skillWarnings = 0
  var auditCrit = 0
  var auditHigh = 0
  for s in skills:
    if s.errorCount > 0: inc skillErrors
    elif s.warningCount > 0: inc skillWarnings
    auditCrit += s.auditCritical
    auditHigh += s.auditHigh

  result = @[
    "Store:         " & root,
    "Config:        " & cfgPath & (if fileExists(
        cfgPath): " (present)" else: " (default)"),
    "Editor:        " & resolveEditorCmd("", appConfig().editor).exe,
    "",
    "Binaries:",
    "  git          " & (if gitExe.len > 0: "✓ " &
        gitExe else: "✗ missing"),
    "  git-flow     " & (if flowExe.len > 0: "✓ " &
        flowExe else: "· optional"),
    "  knot         " & (if knotExe.len > 0: "✓ " &
        knotExe else: "· not installed (sync disabled)"),
    "",
    "Counts:",
    "  Templates    " & $tpls.len,
    "  Agents       " & $profs.len,
    "  Skills       " & $skills.len & "  (" & $(skills.len - skillErrors -
        skillWarnings) & " spec-clean · " & $skillWarnings & " warn · " &
        $skillErrors & " err · audit " & $auditCrit & "C/" & $auditHigh & "H)",
    "  Rules        " & $rules.len,
    "",
    "Coding Tools (" & $tools.len & " installed):",
    "  " & (if tools.len > 0: tools.join(", ") else: "(none detected)"),
  ]

proc createNewTemplate*(name, lang, desc, root: string): string =
  let clean = name.strip()
  if not validName(clean):
    raise newException(ValueError, "invalid template name: " & clean)
  let dir = templatesDir(root) / clean
  if dirExists(dir):
    raise newException(ValueError, "template '" & clean & "' already exists")
  let manifest = dir / ManifestName
  let body = StarterTemplateLua
    .replace("$name", clean)
    .replace("$description", if desc.len > 0: desc else: clean & " project template")
    .replace("$language", if lang.len > 0: lang else: clean)
  atomicWriteFile(manifest, body)
  manifest
