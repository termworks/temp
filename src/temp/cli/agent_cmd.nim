## `temp agent` — agent profiles, skills, rules, and local tool application.

import std/[json, os, sequtils, sets, strutils, tables, terminal]

import ../agents/apply
import ../agents/audit
import ../agents/render
import ../agents/rules
import ../agents/skill_ops
import ../agents/skills
import ../agents/tools
import ../core/cliargs
import ../core/config
import ../core/fs
import ../core/paths
import ../core/ui
import ../tui/skill_picker

proc showAgentHelp() =
  echo heading("temp agent", "canonical agent profiles, skills, and rules for all coding tools") & """


Usage: temp agent <COMMAND>

Profiles:
  list                        list profiles and target tools
  show NAME [--render TOOL]   inspect AGENT.md or rendered output for a tool
  new NAME [DESCRIPTION...]   create a starter AGENT.md
  edit NAME                   edit AGENT.md in $EDITOR
  rm NAME                     remove an agent profile
  apply [--notes]             render profiles, link skills, and write rules locally
  seed [--force]              seed shipped starter agents and skills into store

Nested resources:
  skill (sk)                  list|show|new|edit|rm|install|update|link|seed
  rule  (r)                   show|edit|set|apply|list|rm

Targets: Claude Code, OpenCode, Gemini/Antigravity, Codex, Muse, and Magi.
"""

proc showSkillHelp() =
  echo heading("temp agent skill", "Agent Skills (agentskills.io/specification)") & """


Usage: temp skill <COMMAND> [--project|-p]

  list [--raw|--json]         list skills, spec & audit status, layout, and targets
  show NAME [--json]          inspect SKILL.md properties, budget, audit, and files
  validate [NAME|PATH...]     validate against agentskills.io/specification (--strict, --json)
  audit [NAME|PATH...]        security scan for prompt injection & exfil (--block, --json)
  fix [NAME|PATH...]          auto-fix frontmatter, allowed-tools, and script +x (--dry-run)
  diff [--json]               compare store skills against all target directories
  collect [options]           pull unmanaged skills from targets into store (--dry-run, --force)
  check [NAME...]             check local edits & upstream git commits (--diff, --offline, --json)
  prompt [NAME...]            emit <available_skills> catalog (--format xml|markdown|json)
  props NAME|PATH             print parsed frontmatter properties as JSON
  hub [list|search QUERY]     list or search configured skill hubs (--hub, --refresh)
  export NAME [FILE.skill]    package a skill into a portable .skill archive
  import ARCHIVE [options]    import from .skill archive (--name, --force, --skip-audit, --no-link)
  new NAME [DESCRIPTION...]   scaffold a spec-compliant skill (--license, --compatibility,
                              --allowed-tools, --author, --version, --full)
  edit NAME [FILE]            edit SKILL.md (or FILE) in $EDITOR
  add-file NAME RELPATH       create a file in scripts/, references/, or assets/
  rm NAME                     remove a skill and refresh links
  install SOURCE [options]    install from git/path (--all, --ref, --path, --name, --include,
                              --exclude, --skip-audit, --no-link)
  update [NAME...]            refresh git-installed skills (--skip-audit, --no-link)
  link [--dry-run]            sync skills (symlink/copy) into configured targets
  seed [--force]              seed shipped starter skills into store

Global option:
  -p, --project               operate on current repo's .agents/skills instead of global store
"""

proc showRuleHelp() =
  echo heading("temp agent rule", "global and named AGENTS.md instructions") & """


Usage: temp agent rule <COMMAND>

  show [global|SCOPE]         print rules
  edit [global|SCOPE]         edit rules in $EDITOR
  set global|SCOPE FILE       import a local file as rules
  apply                       write global rules to installed coding tools
  list                        list rule scopes in store
  rm global|SCOPE             remove rules for a scope
"""

proc resolveSkillTargetDir(arg: string; skillsBase = ""): string =
  let base = if skillsBase.len > 0: skillsBase else: skillsDir()
  let expanded = expandTilde(arg)
  if dirExists(expanded) and (arg.startsWith("./") or arg.startsWith("../") or
      arg.startsWith("/") or arg.startsWith("~/") or
      fileExists(expanded / "SKILL.md")):
    return absolutePath(expanded).normalizedPath()
  let parts = arg.split('/')
  for p in parts:
    if not validName(p):
      die("Invalid skill name: " & arg, 2)
  resolveStoreSkillDir(arg, base)

proc formatResourceBadge(s: SkillInfo): string =
  var parts: seq[string]
  if s.scriptCount > 0: parts.add("S:" & $s.scriptCount)
  if s.referenceCount > 0: parts.add("R:" & $s.referenceCount)
  if s.assetCount > 0: parts.add("A:" & $s.assetCount)
  if parts.len == 0: $s.fileCount & "f" else: parts.join(" ")

proc validationToJson(v: SkillValidation): JsonNode =
  var errs = newJArray()
  for e in v.errors:
    errs.add(%*{"field": e.field, "message": e.message})
  var warns = newJArray()
  for w in v.warnings:
    warns.add(%*{"field": w.field, "message": w.message})
  %*{
    "name": v.dirName,
    "dir": v.dir,
    "ok": v.ok(),
    "strict_ok": v.strictOk(),
    "body_lines": v.spec.bodyLines,
    "approx_tokens": v.spec.approxTokens,
    "errors": errs,
    "warnings": warns,
  }

proc handleSkillSub(argsIn: seq[string]) =
  var args = argsIn
  let projectMode = popFlag(args, ["-p", "--project"])
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    showSkillHelp(); return
  let cmd = args[0]
  args.delete(0)
  let ctx = skillContext(projectMode)
  let skBase = ctx.skillsBase
  let skTargets = ctx.targets

  case cmd
  of "list", "ls", "l":
    let raw = popFlag(args, ["-r", "--raw"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    let skills = listSkills(skillsBaseOverride = skBase,
        targetsOverride = skTargets)
    if asJson:
      var arr = newJArray()
      for s in skills:
        var obj = skillSpecToJson(s.spec, s.dir / "SKILL.md")
        if s.category.len > 0:
          obj["category"] = %s.category
        obj["files"] = %s.fileCount
        obj["scripts"] = %s.scriptCount
        obj["references"] = %s.referenceCount
        obj["assets"] = %s.assetCount
        obj["linked_tools"] = %s.linkedTools
        obj["spec_errors"] = %s.errorCount
        obj["spec_warnings"] = %s.warningCount
        obj["audit_critical"] = %s.auditCritical
        obj["audit_high"] = %s.auditHigh
        arr.add(obj)
      echo arr.pretty()
      return
    if skills.len == 0:
      notice("No skills in " & skBase & ". Install with `temp skill install SOURCE` or `temp skill seed`")
      return
    if raw:
      for s in skills:
        echo s.name & "\t" & $s.errorCount & "\t" & $s.warningCount & "\t" &
            $s.auditCritical & "\t" & s.dir
      return
    let totalTargets = skTargets.len
    var rows: seq[seq[string]]
    for s in skills:
      let specMark =
        if s.auditCritical > 0: bad("✗ SEC")
        elif s.errorCount > 0: bad("✗ " & $s.errorCount & "E")
        elif s.auditHigh > 0: warning("! SEC")
        elif s.warningCount > 0: warning("! " & $s.warningCount & "W")
        else: good("✓")
      let linked = $s.linkedTools.len & "/" & $totalTargets & " " &
          s.linkedTools.join(" ")
      let label = if s.category.len > 0: s.category & "/" & s.name else: s.name
      rows.add(@[label, specMark, linked.strip(), formatResourceBadge(s),
          clip(s.description, 44)])
    echo table(@["Skill", "Status", "Targets", "Layout", "Description"], rows)
  of "show", "info":
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill show NAME [--json]")
    let dir = resolveSkillTargetDir(args[0], skBase)
    if not dirExists(dir): die("Skill '" & args[0] & "' not found")
    let val = validateSkill(dir)
    let res = classifySkillResources(dir)
    let origin = readSkillOrigin(dir)
    let auditCfg = appConfig().skillAudit
    let aud = auditSkill(dir, auditCfg)
    if asJson:
      var obj = skillSpecToJson(val.spec, dir / "SKILL.md")
      obj["validation"] = validationToJson(val)
      obj["audit"] = auditReportToJson(aud, auditCfg.blockLevel)
      obj["scripts"] = %(res.scripts.mapIt(it.relPath))
      obj["references"] = %(res.references.mapIt(it.relPath))
      obj["assets"] = %(res.assets.mapIt(it.relPath))
      if origin.found:
        obj["origin"] = %*{"url": origin.url, "ref": origin.gitRef,
            "commit": origin.commit, "subpath": origin.subpath}
      echo obj.pretty()
      return
    let spec = val.spec
    let status =
      if not val.ok(): bad("✗ " & $val.errors.len & " error(s), " &
          $val.warnings.len & " warning(s)")
      elif val.warnings.len > 0: warning("! valid with " & $val.warnings.len &
          " warning(s)")
      else: good("✓ spec-compliant")
    let critStr = $aud.criticalCount & " critical, " & $aud.highCount & " high"
    let highStr = $aud.highCount & " high, " & $aud.mediumCount & " medium"
    let auditStatus =
      if aud.criticalCount > 0: bad("✗ " & critStr)
      elif aud.highCount > 0 or aud.mediumCount > 0: warning("! " & highStr)
      else: good("✓ clean")
    echo heading(extractFilename(dir), dir)
    var metaPairs: seq[string]
    for k, v in spec.metadata:
      metaPairs.add(k & "=" & v)
    let origStr =
      if origin.found:
        origin.url &
          (if origin.gitRef.len > 0: "@" & origin.gitRef else: "") &
          (if origin.commit.len >= 7: " (" & origin.commit[0 ..< 8] & ")" else: "")
      else: ""
    echo facts([
      ("spec", status),
      ("audit", auditStatus),
      ("name", spec.name),
      ("description", spec.description),
      ("license", spec.license),
      ("compatibility", spec.compatibility),
      ("allowed-tools", spec.allowedTools.join(" ")),
      ("metadata", metaPairs.join(", ")),
      ("budget", $spec.bodyLines & "/" & $RecommendedMaxLines &
          " lines · ~" & $spec.approxTokens & "/" & $RecommendedMaxTokens &
          " tokens"),
      ("origin", origStr),
    ])
    for err in val.errors:
      echo "  " & bad("✗ ") & strong(err.field) & ": " & err.message
    for warn in val.warnings:
      echo "  " & warning("! ") & strong(warn.field) & ": " & warn.message
    for f in aud.findings:
      echo "  " & bad("[" & $f.severity & ":" & f.ruleId & "] ") & f.relPath &
          ":" & $f.line & " — " & f.message
    echo ""
    for f in collectFiles(dir):
      let tag =
        if f.relPath == "SKILL.md": accent("spec ")
        elif f.relPath.startsWith("scripts/"):
          if f.executable: good("exec ") else: warning("scr  ")
        elif f.relPath.startsWith("references/"): info("ref  ")
        elif f.relPath.startsWith("assets/"): mute("asset")
        else: mute("file ")
      echo "  " & tag & " " & padRight(f.relPath, 42) & mute(padLeft(
          formatBytes(f.size), 10))
  of "validate", "lint":
    let strict = popFlag(args, ["--strict", "-s"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    var dirs: seq[string]
    if args.len > 0:
      for a in args:
        dirs.add(resolveSkillTargetDir(a, skBase))
    else:
      for s in listSkills(skillsBaseOverride = skBase,
          targetsOverride = skTargets):
        dirs.add(s.dir)
    if dirs.len == 0:
      if asJson: echo "[]"
      else: notice("No skills to validate")
      return
    var vals: seq[SkillValidation]
    var failed = 0
    for d in dirs:
      let v = validateSkill(d)
      vals.add(v)
      if not v.ok() or (strict and not v.strictOk()):
        inc failed
    if asJson:
      var arr = newJArray()
      for v in vals:
        arr.add(validationToJson(v))
      echo arr.pretty()
      if failed > 0: quit(1)
      return
    echo heading("temp skill validate", "agentskills.io/specification")
    for v in vals:
      let badgeText =
        if not v.ok(): bad("✗")
        elif v.warnings.len > 0: warning("!")
        else: good("✓")
      let budget = mute($v.spec.bodyLines & "L · ~" & $v.spec.approxTokens & " tok")
      echo "  " & badgeText & " " & padRight(strong(v.dirName), 22) & budget
      for e in v.errors:
        echo "      " & bad("error [" & e.field & "] ") & e.message
      for w in v.warnings:
        echo "      " & warning("warn  [" & w.field & "] ") & w.message
    if failed > 0:
      quit(1)
  of "audit":
    let asJson = popFlag(args, ["--json"])
    let blockOv = popValue(args, ["--block"], appConfig().skillAudit.blockLevel)
    rejectUnknownOptions(args)
    var cfg = appConfig().skillAudit
    cfg.blockLevel = blockOv
    var dirs: seq[string]
    if args.len > 0:
      for a in args:
        dirs.add(resolveSkillTargetDir(a, skBase))
    else:
      for s in listSkills(skillsBaseOverride = skBase,
          targetsOverride = skTargets):
        dirs.add(s.dir)
    if dirs.len == 0:
      if asJson: echo "[]"
      else: notice("No skills to audit")
      return
    var reps: seq[SkillAuditReport]
    var blockedCount = 0
    for d in dirs:
      let r = auditSkill(d, cfg)
      reps.add(r)
      if auditBlocked(r, cfg.blockLevel):
        inc blockedCount
    if asJson:
      var arr = newJArray()
      for r in reps:
        arr.add(auditReportToJson(r, cfg.blockLevel))
      echo arr.pretty()
      if blockedCount > 0: quit(1)
      return
    echo heading("temp skill audit", "security scan (block >= " &
        cfg.blockLevel & ")")
    for r in reps:
      let mark =
        if auditBlocked(r, cfg.blockLevel): bad("✗")
        elif r.findings.len > 0: warning("!")
        else: good("✓")
      let summary =
        if r.findings.len == 0: mute("clean")
        else: mute($r.criticalCount & "C · " & $r.highCount & "H · " &
            $r.mediumCount & "M · " & $r.lowCount & "L")
      echo "  " & mark & " " & padRight(strong(r.name), 22) & summary
      for f in r.findings:
        let sevTag =
          if f.severity == asCritical: bad($f.severity)
          elif f.severity == asHigh: warning($f.severity)
          else: info($f.severity)
        echo "      [" & sevTag & ":" & f.ruleId & "] " & f.relPath & ":" &
            $f.line & " — " & f.message
        if f.snippet.len > 0:
          echo "        " & mute(f.snippet)
    if blockedCount > 0:
      quit(1)
  of "diff":
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    let diffs = diffSkills(skillsBaseOverride = skBase,
        targetsOverride = skTargets)
    if asJson:
      var arr = newJArray()
      for d in diffs:
        arr.add(%*{"target": d.target, "mode": $d.mode, "skill": d.skill,
            "kind": $d.kind, "detail": d.detail})
      echo arr.pretty()
      return
    if diffs.len == 0:
      success("All skill targets are in sync with " & skBase)
      return
    var rows: seq[seq[string]]
    for d in diffs:
      let kindStr =
        case d.kind
        of sdkMissing: warning("missing")
        of sdkOutdated: warning("outdated")
        of sdkShadowed: bad("shadowed")
        of sdkUnmanaged: info("unmanaged")
        of sdkStale: bad("stale")
      rows.add(@[d.skill, kindStr, $d.mode, d.target, d.detail])
    echo table(@["Skill", "Status", "Mode", "Target", "Detail"], rows)
  of "collect":
    let dryRun = popFlag(args, ["-d", "--dry-run"])
    let force = popFlag(args, ["-f", "--force"])
    let skipAudit = popFlag(args, ["--skip-audit"])
    let targetFilter = popValue(args, ["-t", "--target"])
    rejectUnknownOptions(args)
    let rep = collectSkills(dryRun = dryRun, force = force,
        targetFilter = targetFilter, skipAudit = skipAudit,
        skillsBaseOverride = skBase, targetsOverride = skTargets)
    if rep.collected.len == 0 and rep.skipped.len == 0 and rep.blocked.len == 0:
      notice("No unmanaged skills found in targets")
      return
    let tag = if dryRun: " (dry-run)" else: ""
    for item in rep.collected:
      echo "  " & good("+ ") & item & tag
    for item in rep.skipped:
      caution("Skipped " & item)
    for item in rep.blocked:
      caution("Blocked by audit: " & item)
    if not dryRun:
      success("Collected " & $rep.collected.len & " skill(s) into " & skBase)
  of "check":
    let offline = popFlag(args, ["--offline"])
    let showDiff = popFlag(args, ["--diff"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    let checks = checkInstalledSkills(args, offline = offline,
        showDiff = showDiff, skillsBaseOverride = skBase)
    if asJson:
      var arr = newJArray()
      for c in checks:
        arr.add(%*{"name": c.name, "status": $c.status,
            "local_commit": c.localCommit, "remote_commit": c.remoteCommit,
            "local_changed": c.localChanged, "detail": c.detail})
      echo arr.pretty()
      return
    if checks.len == 0:
      notice("No skills in store")
      return
    echo heading("temp skill check", skBase)
    for c in checks:
      let sym =
        case c.status
        of scsUpToDate: good("✓")
        of scsLocalOnly: mute("·")
        of scsUpstreamAhead, scsLocalModified: warning("!")
        of scsBothDiverged, scsError: bad("✗")
      echo "  " & sym & " " & padRight(strong(c.name), 22) &
          padRight($c.status, 16) & mute(c.detail)
      for ch in c.localChanged:
        echo "      " & mute(ch)
      if c.diffText.len > 0:
        for line in c.diffText.splitLines():
          echo "      " & line
  of "hub":
    let refresh = popFlag(args, ["--refresh"])
    let extraHubs = popValues(args, ["--hub"])
    rejectUnknownOptions(args)
    let sub = if args.len == 0: "list" else: args[0]
    if args.len > 0: args.delete(0)
    case sub
    of "list", "ls":
      let hubs = appConfig().skillHubs & extraHubs
      if hubs.len == 0:
        notice("No skill hubs configured. Add `temp.skills.hubs = { \"owner/repo\" }` to init.lua")
        return
      for h in hubs:
        echo "  " & accent("◆ ") & h
    of "search", "find":
      let query = args.join(" ").strip()
      try:
        let hits = searchSkillHubs(query, extraHubs = extraHubs,
            refresh = refresh)
        if hits.len == 0:
          notice("No matching hub skills found")
          return
        var rows: seq[seq[string]]
        for h in hits:
          rows.add(@[h.name, h.hub, $h.fileCount & "f", clip(h.description, 48)])
        echo table(@["Skill", "Hub", "Files", "Description"], rows)
      except CatchableError as err:
        die(err.msg)
    else:
      die("Unknown hub subcommand: " & sub & " (use list or search)", 2)
  of "fix":
    let dryRun = popFlag(args, ["-d", "--dry-run"])
    rejectUnknownOptions(args)
    var dirs: seq[string]
    if args.len > 0:
      for a in args:
        dirs.add(resolveSkillTargetDir(a, skBase))
    else:
      for s in listSkills(skillsBaseOverride = skBase,
          targetsOverride = skTargets):
        dirs.add(s.dir)
    if dirs.len == 0:
      notice("No skills to fix")
      return
    var totalChanges = 0
    for d in dirs:
      let rep = fixSkill(d, dryRun = dryRun)
      if rep.changes.len == 0:
        continue
      totalChanges += rep.changes.len
      let tag = if dryRun: " (dry-run)" else: ""
      echo heading(rep.dirName, $rep.changes.len & " fix(es)" & tag)
      for c in rep.changes:
        echo "  " & good("✓ ") & c
    if totalChanges == 0:
      success("All skills already clean (no auto-fixes needed)")
    elif dryRun:
      notice("Dry-run complete: " & $totalChanges & " fix(es) would be applied")
    else:
      success("Applied " & $totalChanges & " fix(es)")
  of "export", "pack":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill export NAME [FILE.skill]")
    let outFile = if args.len > 1: args[1] else: ""
    try:
      let res = exportSkillArchive(args[0], outFile,
          skillsBaseOverride = skBase)
      let specNote =
        if not res.validation.ok(): " [spec: " & $res.validation.errors.len & " error(s)]"
        elif res.validation.warnings.len > 0: " [spec: " &
            $res.validation.warnings.len & " warning(s)]"
        else: " [spec ✓]"
      success("Exported " & accent(args[0]) & " (" & $res.fileCount &
          " files) -> " & res.archivePath & specNote)
    except CatchableError as err:
      die(err.msg)
  of "import", "unpack":
    let nameOv = popValue(args, ["--name"])
    let force = popFlag(args, ["-f", "--force"])
    let skipAudit = popFlag(args, ["--skip-audit"])
    let noLink = popFlag(args, ["--no-link"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill import ARCHIVE [--name N] [--force] [--skip-audit] [--no-link]")
    try:
      let imported = importSkillArchive(args[0], nameOverride = nameOv,
          force = force, skillsBaseOverride = skBase, skipAudit = skipAudit)
      for item in imported:
        let specNote =
          if not item.validation.ok(): bad("  [spec: " &
              $item.validation.errors.len & " error(s)]")
          elif item.validation.warnings.len > 0: warning("  [spec: " &
              $item.validation.warnings.len & " warning(s)]")
          else: good("  [spec ✓]")
        echo "  " & good("✓ ") & accent(item.name) & mute("  (" &
            $item.fileCount & " files)") & specNote
      if not noLink:
        let lnk = linkSkills(skillsBaseOverride = skBase,
            targetsOverride = skTargets)
        notice("Synced " & $(lnk.linked + lnk.copied) & " target(s)")
    except CatchableError as err:
      die(err.msg)
  of "prompt", "to-prompt":
    let fmt = popValue(args, ["-f", "--format"], "xml")
    rejectUnknownOptions(args)
    let allSkills = listSkills(skillsBaseOverride = skBase,
        targetsOverride = skTargets)
    var chosen: seq[SkillInfo]
    if args.len == 0:
      chosen = allSkills
    else:
      for name in args:
        var matched = false
        for s in allSkills:
          if s.name == name:
            chosen.add(s)
            matched = true
            break
        if not matched:
          let d = resolveSkillTargetDir(name, skBase)
          if dirExists(d) and fileExists(d / "SKILL.md"):
            let val = validateSkill(d)
            chosen.add(SkillInfo(name: val.dirName, dir: d, spec: val.spec,
                description: val.spec.description))
          else:
            die("Skill '" & name & "' not found")
    stdout.write(renderSkillsPrompt(chosen, fmt))
  of "props", "read-properties":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill props NAME|PATH")
    let dir = resolveSkillTargetDir(args[0], skBase)
    if not fileExists(dir / "SKILL.md"):
      die("SKILL.md not found in " & dir)
    let spec = loadSkillSpec(dir)
    echo skillSpecToJson(spec, dir / "SKILL.md").pretty()
  of "new", "create":
    let license = popValue(args, ["--license"])
    let compat = popValue(args, ["--compatibility"])
    let allowedTools = popValue(args, ["--allowed-tools"])
    let author = popValue(args, ["--author"])
    let version = popValue(args, ["--version"])
    let full = popFlag(args, ["--full"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill new NAME [DESCRIPTION...] [options]")
    let desc = if args.len > 1: args[1 .. ^1].join(" ") else: ""
    try:
      let created = scaffoldSkill(args[0], desc, license = license,
          compatibility = compat, allowedTools = allowedTools,
          author = author, version = version, full = full,
          skillsBaseOverride = skBase)
      discard linkSkills(skillsBaseOverride = skBase,
          targetsOverride = skTargets)
      success("Created spec-compliant skill " & accent(created.name) &
          " at " & parentDir(created.skillMd))
    except CatchableError as err:
      die(err.msg, 2)
  of "add-file":
    rejectUnknownOptions(args)
    requireArgs(args, 2, "temp skill add-file NAME RELPATH")
    try:
      let dst = createSkillFile(args[0], args[1], skillsBaseOverride = skBase)
      success("Created " & accent(args[0] & "/" & cleanRelPath(args[1])) &
          " at " & dst)
    except CatchableError as err:
      die(err.msg, 2)
  of "edit":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill edit NAME [FILE]")
    let dir = resolveSkillTargetDir(args[0], skBase)
    let rel = if args.len > 1: cleanRelPath(args[1]) else: "SKILL.md"
    let target = dir / rel
    if not fileExists(target): die("Skill file not found: " & target)
    if not openInEditor(target, appConfig().editor): die("Editor exited with an error")
    let val = validateSkill(dir)
    if not val.ok():
      let note = "Spec check: " & $val.errors.len &
          " error(s) — run `temp skill validate " & args[0] & "`"
      caution(note)
    success("Saved " & accent(args[0] & "/" & rel))
  of "rm", "remove", "delete":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill rm NAME")
    if not validName(args[0]): die("Invalid skill name: " & args[0], 2)
    if not deleteSkill(args[0], skillsBaseOverride = skBase):
      die("Skill '" & args[0] & "' not found")
    discard linkSkills(skillsBaseOverride = skBase, targetsOverride = skTargets)
    success("Removed skill " & args[0])
  of "link":
    let dryRun = popFlag(args, ["-d", "--dry-run"])
    rejectUnknownOptions(args)
    let lnk = linkSkills(dryRun = dryRun, skillsBaseOverride = skBase,
        targetsOverride = skTargets)
    if dryRun:
      echo heading("temp skill link (dry-run)", skBase)
      if lnk.actions.len == 0 and lnk.skipped.len == 0:
        notice("All targets already up to date")
      for act in lnk.actions:
        echo "  " & info("› ") & act
      for s in lnk.skipped:
        caution("Would skip " & s & ": unmanaged real folder")
      return
    success("Skills synced: " & $lnk.linked & " linked, " & $lnk.copied &
        " copied, " & $lnk.removed & " removed")
    for s in lnk.skipped:
      caution("Left " & s & " alone: real folder, not managed (use `temp skill collect`)")
  of "seed":
    let force = popFlag(args, ["-f", "--force"])
    rejectUnknownOptions(args)
    let res = seedSkills(force)
    discard linkSkills()
    success("Skills seeded: +" & $res.added & " added, ~" & $res.updated & " updated")
  of "install":
    let all = popFlag(args, ["--all", "-y", "--yes"])
    let noLink = popFlag(args, ["--no-link"])
    let skipAudit = popFlag(args, ["--skip-audit"])
    let gitRef = popValue(args, ["--ref", "-b", "--branch"])
    let subpath = popValue(args, ["--path", "--subpath"])
    let nameOv = popValue(args, ["--name"])
    let includePats = popValues(args, ["--include"])
    let excludePats = popValues(args, ["--exclude"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill install SOURCE [options]")
    let source = try: parseSkillSource(args[0], gitRef, subpath)
      except SkillInstallError as err: die(err.msg, 2); SkillSource()
    var existing = initHashSet[string]()
    for s in listSkills(skillsBaseOverride = skBase,
        targetsOverride = skTargets):
      existing.incl(s.name)
    var tmpDir = ""
    var repoDir = ""
    defer:
      if tmpDir.len > 0 and dirExists(tmpDir): removeDir(tmpDir)
    try:
      if source.kind == sskGit:
        tmpDir = getTempDir() / ("temp-skill-install-" & $getCurrentProcessId())
        notice("Fetching " & source.url & "...")
        cloneSkillRepo(source, tmpDir)
        repoDir = tmpDir
      else:
        repoDir = source.path

      var discovered = discoverSkills(repoDir, source.repoName, source.subpath,
          includePats = includePats, excludePats = excludePats)
      for i in 0 ..< discovered.len:
        discovered[i].existsLocally = discovered[i].name in existing

      let baseDir = if source.subpath.len > 0: repoDir /
          cleanRelPath(source.subpath) else: repoDir
      let interactive = not all and isatty(stdin) and isatty(stdout)
      var selected: seq[SelectedSkill]
      if interactive:
        let repoFiles = collectFiles(baseDir)
        if repoFiles.len == 0: die("No files found in " & args[0], 2)
        let picked = runSkillPicker(args[0], baseDir, source.repoName,
            discovered, repoFiles)
        if not picked.confirmed:
          notice("Cancelled"); return
        selected = picked.skills
      else:
        if discovered.len == 0: die("No skills found in " & args[0], 2)
        for sk in discovered:
          selected.add(SelectedSkill(name: sk.name, baseDir: sk.fullDir,
              relFiles: sk.files.mapIt(it.relPath)))

      if nameOv.len > 0:
        if selected.len != 1: die("--name requires a single selected skill", 2)
        selected[0].name = sanitizeSkillName(nameOv)

      for sk in selected:
        writeSkillFromSelection(sk, source, repoDir,
            skillsBaseOverride = skBase, skipAudit = skipAudit)
        let val = validateSkill(skBase / sk.name)
        let specNote =
          if not val.ok(): bad("  [spec: " & $val.errors.len & " error(s)]")
          elif val.warnings.len > 0: warning("  [spec: " & $val.warnings.len &
              " warning(s)]")
          else: good("  [spec ✓]")
        echo "  " & good("✓ ") & accent(sk.name) & mute("  (" &
            $sk.relFiles.len & " files)") & specNote
      if not noLink:
        let lnk = linkSkills(skillsBaseOverride = skBase,
            targetsOverride = skTargets)
        notice("Synced " & $(lnk.linked + lnk.copied) & " target(s)")
    except CatchableError as err:
      die(err.msg)
  of "update":
    let noLink = popFlag(args, ["--no-link"])
    let skipAudit = popFlag(args, ["--skip-audit"])
    rejectUnknownOptions(args)
    try:
      let res = updateInstalledSkills(args, skillsBaseOverride = skBase,
          skipAudit = skipAudit)
      success("Updated " & $res.updated & " skill(s), skipped " & $res.skipped)
      for name in res.details:
        let val = validateSkill(resolveStoreSkillDir(name, skBase))
        if not val.ok():
          caution(name & ": " & $val.errors.len & " spec error(s)")
      if not noLink and res.updated > 0:
        discard linkSkills(skillsBaseOverride = skBase,
            targetsOverride = skTargets)
    except CatchableError as err:
      die(err.msg)
  else:
    die("Unknown skill command: " & cmd, 2)

proc handleRuleSub(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    showRuleHelp(); return
  let cmd = if args.len == 0: "show" else: args[0]
  if args.len > 0: args.delete(0)
  rejectUnknownOptions(args)

  case cmd
  of "show", "cat":
    let scope = if args.len > 0: args[0] else: GlobalRulesKey
    if not validName(scope): die("Invalid rule scope: " & scope, 2)
    let res = readRule(scope)
    if not res.found: notice("No rules for '" & scope & "'")
    else: stdout.write(res.content)
  of "edit":
    let scope = if args.len > 0: args[0] else: GlobalRulesKey
    if not validName(scope): die("Invalid rule scope: " & scope, 2)
    let target = ruleFile(scope)
    if not fileExists(target):
      writeRule(scope, "# Rules (" & scope & ")\n\n")
    if not openInEditor(target, appConfig().editor): die("Editor exited with an error")
    success("Saved rules for " & accent(scope))
  of "set":
    requireArgs(args, 2, "temp rule set global|SCOPE FILE")
    if not validName(args[0]): die("Invalid rule scope: " & args[0], 2)
    if not fileExists(args[1]): die("File not found: " & args[1], 2)
    writeRule(args[0], readFile(args[1]))
    success("Updated rules for " & accent(args[0]))
  of "apply":
    let rep = applyRules()
    success("Rules applied: " & $rep.rulesWritten.len & " written")
    for p in rep.rulesLeft:
      caution("Left " & p & " alone: temp did not write it")
  of "list", "ls":
    let scopes = listRuleScopes()
    if scopes.len == 0:
      notice("No rules in store yet (`temp rule edit`)")
      return
    for s in scopes:
      echo "  " & accent("◆ ") & s
  of "rm", "remove", "delete":
    requireArgs(args, 1, "temp rule rm global|SCOPE")
    if not validName(args[0]): die("Invalid rule scope: " & args[0], 2)
    if not deleteRule(args[0]): die("No rules for '" & args[0] & "'")
    success("Removed rules for " & args[0])
  else:
    die("Unknown rule command: " & cmd, 2)

proc handleAgent*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or args[0] in ["-h", "--help"]:
    showAgentHelp(); return
  let cmd = args[0]
  args.delete(0)

  case cmd
  of "skill", "sk", "skills":
    handleSkillSub(args)
  of "rule", "r", "rules":
    handleRuleSub(args)
  of "list", "ls", "l":
    rejectUnknownOptions(args)
    let profiles = listAgents()
    if profiles.len == 0:
      notice("No agent profiles in store. Run `temp agent seed` or `temp agent new NAME`")
      return
    var rows: seq[seq[string]]
    for p in profiles:
      var marks: seq[string]
      for (key, _) in ToolHomes:
        marks.add(if toolInstalled(key): good("●") else: mute("·"))
      rows.add(@[p.name] & marks & @[clip(p.description, 48)])
    echo table(@["Agent"] & ToolHomes.mapIt(it[0]) & @["Role"], rows)
  of "show", "info":
    let renderTool = popValue(args, ["--render", "-t"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp agent show NAME [--render TOOL]")
    let loaded = loadAgent(args[0])
    if not loaded.found: die("Agent '" & args[0] & "' not found")
    if renderTool.len > 0:
      for r in renderAllTargets(loaded.profile):
        if r.target == renderTool.toLowerAscii():
          echo heading(loaded.profile.name, "~/" & r.relPath)
          echo r.content
          return
      die("Unknown target tool: " & renderTool, 2)
    echo heading(loaded.profile.name, loaded.profile.description)
    echo facts([
      ("model", loaded.profile.model),
      ("mode", loaded.profile.mode),
      ("thinking", loaded.profile.thinking),
      ("skills", loaded.profile.skills.join(", ")),
      ("default", loaded.profile.defaultAction),
      ("allow", loaded.profile.allow.join(", ")),
      ("deny", loaded.profile.deny.join(", ")),
    ])
  of "new", "create":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp agent new NAME [DESCRIPTION...]")
    let name = args[0]
    let desc = if args.len > 1: args[1 .. ^1].join(
        " ") else: "Coding agent profile"
    if loadAgent(name).found: die("Agent '" & name & "' already exists", 2)
    saveAgent(name, StarterAgent.replace("$name", name).replace("$description", desc))
    success("Created agent " & accent(name))
  of "edit":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp agent edit NAME")
    if not validName(args[0]): die("Invalid agent name: " & args[0], 2)
    let path = agentFile(args[0])
    if not fileExists(path): die("Agent '" & args[0] & "' not found")
    if not openInEditor(path, appConfig().editor): die("Editor exited with an error")
    success("Saved agent " & accent(args[0]))
  of "rm", "remove", "delete":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp agent rm NAME")
    if not validName(args[0]): die("Invalid agent name: " & args[0], 2)
    if not deleteAgent(args[0]): die("Agent '" & args[0] & "' not found")
    success("Removed agent " & args[0])
  of "apply", "sync":
    let verbose = popFlag(args, ["--notes", "-v", "--verbose"])
    rejectUnknownOptions(args)
    let rep = applyAll(verbose)
    success("Applied locally: " & $rep.agentsWritten & " agents · " &
        $rep.skillsLinked & " skills linked · " & $rep.rulesWritten.len & " rules")
    for s in rep.agentsSkipped & rep.skillsSkipped & rep.rulesLeft:
      caution("Left " & s & " alone")
    if verbose:
      for n in rep.notes:
        echo "  " & mute(n)
  of "seed":
    let force = popFlag(args, ["-f", "--force"])
    rejectUnknownOptions(args)
    let a = seedAgents(force)
    let s = seedSkills(force)
    success("Seeded agents(+" & $a.added & ") and skills(+" & $s.added & ")")
  else:
    die("Unknown agent command: " & cmd & " (run `temp agent --help`)", 2)
