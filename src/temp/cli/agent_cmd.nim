## `temp agent` — agent profiles, skills, rules, and local tool application.

import std/[json, os, sequtils, sets, strutils, tables, terminal]

import ../agents/apply
import ../agents/render
import ../agents/rules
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


Usage: temp skill <COMMAND>

  list [--raw|--json]         list skills, spec status, resources, and symlinks
  show NAME [--json]          inspect SKILL.md properties, budget, and files
  validate [NAME|PATH...]     validate against agentskills.io/specification (--strict, --json)
  fix [NAME|PATH...]          auto-fix frontmatter metadata, name, allowed-tools, and script +x (--dry-run)
  prompt [NAME...]            emit <available_skills> catalog (--format xml|markdown|json)
  props NAME|PATH             print parsed frontmatter properties as JSON
  export NAME [FILE.skill]    package a skill into a portable .skill archive
  import ARCHIVE [options]    import skill(s) from a .skill / .tar.gz archive (--name, --force, --no-link)
  new NAME [DESCRIPTION...]   scaffold a spec-compliant skill (--license, --compatibility,
                              --allowed-tools, --author, --version, --full)
  edit NAME [FILE]            edit SKILL.md (or FILE) in $EDITOR
  add-file NAME RELPATH       create a file in scripts/, references/, or assets/
  rm NAME                     remove a skill and refresh links
  install SOURCE [options]    install from git repo or folder (--all, --ref, --path, --name)
  update [NAME...]            refresh git-installed skills from upstream
  link                        re-symlink all skills into configured targets
  seed [--force]              seed shipped starter skills into store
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

proc resolveSkillTargetDir(arg: string): string =
  let expanded = expandTilde(arg)
  if dirExists(expanded) and (arg.startsWith("./") or arg.startsWith("../") or
      arg.startsWith("/") or arg.startsWith("~/") or
      fileExists(expanded / "SKILL.md")):
    return absolutePath(expanded).normalizedPath()
  if not validName(arg):
    die("Invalid skill name: " & arg, 2)
  skillsDir() / arg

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
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    showSkillHelp(); return
  let cmd = args[0]
  args.delete(0)

  case cmd
  of "list", "ls", "l":
    let raw = popFlag(args, ["-r", "--raw"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    let skills = listSkills()
    if asJson:
      var arr = newJArray()
      for s in skills:
        var obj = skillSpecToJson(s.spec, s.dir / "SKILL.md")
        obj["files"] = %s.fileCount
        obj["scripts"] = %s.scriptCount
        obj["references"] = %s.referenceCount
        obj["assets"] = %s.assetCount
        obj["linked_tools"] = %s.linkedTools
        obj["spec_errors"] = %s.errorCount
        obj["spec_warnings"] = %s.warningCount
        arr.add(obj)
      echo arr.pretty()
      return
    if skills.len == 0:
      notice("No skills in store. Install with `temp skill install SOURCE` or `temp skill seed`")
      return
    if raw:
      for s in skills:
        echo s.name & "\t" & $s.errorCount & "\t" & $s.warningCount & "\t" & s.dir
      return
    let totalTargets = skillTargets().len
    var rows: seq[seq[string]]
    for s in skills:
      let specMark =
        if s.errorCount > 0: bad("✗ " & $s.errorCount & "E")
        elif s.warningCount > 0: warning("! " & $s.warningCount & "W")
        else: good("✓")
      let linked = $s.linkedTools.len & "/" & $totalTargets & " " &
          s.linkedTools.join(" ")
      rows.add(@[s.name, specMark, linked.strip(), formatResourceBadge(s),
          clip(s.description, 46)])
    echo table(@["Skill", "Spec", "Linked", "Layout", "Description"], rows)
  of "show", "info":
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill show NAME [--json]")
    let dir = resolveSkillTargetDir(args[0])
    if not dirExists(dir): die("Skill '" & args[0] & "' not found")
    let val = validateSkill(dir)
    let res = classifySkillResources(dir)
    let origin = readSkillOrigin(dir)
    if asJson:
      var obj = skillSpecToJson(val.spec, dir / "SKILL.md")
      obj["validation"] = validationToJson(val)
      obj["scripts"] = %(res.scripts.mapIt(it.relPath))
      obj["references"] = %(res.references.mapIt(it.relPath))
      obj["assets"] = %(res.assets.mapIt(it.relPath))
      if origin.found:
        obj["origin"] = %*{"url": origin.url, "ref": origin.gitRef,
            "subpath": origin.subpath}
      echo obj.pretty()
      return
    let spec = val.spec
    let status =
      if not val.ok(): bad("✗ " & $val.errors.len & " error(s), " &
          $val.warnings.len & " warning(s)")
      elif val.warnings.len > 0: warning("! valid with " & $val.warnings.len &
          " warning(s)")
      else: good("✓ spec-compliant")
    echo heading(extractFilename(dir), dir)
    var metaPairs: seq[string]
    for k, v in spec.metadata:
      metaPairs.add(k & "=" & v)
    echo facts([
      ("spec", status),
      ("name", spec.name),
      ("description", spec.description),
      ("license", spec.license),
      ("compatibility", spec.compatibility),
      ("allowed-tools", spec.allowedTools.join(" ")),
      ("metadata", metaPairs.join(", ")),
      ("budget", $spec.bodyLines & "/" & $RecommendedMaxLines &
          " lines · ~" & $spec.approxTokens & "/" & $RecommendedMaxTokens &
          " tokens"),
      ("origin", if origin.found: origin.url & (if origin.gitRef.len > 0: "@" &
          origin.gitRef else: "") else: ""),
    ])
    for err in val.errors:
      echo "  " & bad("✗ ") & strong(err.field) & ": " & err.message
    for warn in val.warnings:
      echo "  " & warning("! ") & strong(warn.field) & ": " & warn.message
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
  of "validate", "check", "lint":
    let strict = popFlag(args, ["--strict", "-s"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    var dirs: seq[string]
    if args.len > 0:
      for a in args:
        dirs.add(resolveSkillTargetDir(a))
    else:
      for s in listSkills():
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
  of "fix":
    let dryRun = popFlag(args, ["-d", "--dry-run"])
    rejectUnknownOptions(args)
    var dirs: seq[string]
    if args.len > 0:
      for a in args:
        dirs.add(resolveSkillTargetDir(a))
    else:
      for s in listSkills():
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
      let res = exportSkillArchive(args[0], outFile)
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
    let noLink = popFlag(args, ["--no-link"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill import ARCHIVE [--name N] [--force] [--no-link]")
    try:
      let imported = importSkillArchive(args[0], nameOverride = nameOv,
          force = force)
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
        let lnk = linkSkills()
        notice("Linked " & $lnk.linked & " skill symlink(s)")
    except CatchableError as err:
      die(err.msg)
  of "prompt", "to-prompt":
    let fmt = popValue(args, ["-f", "--format"], "xml")
    rejectUnknownOptions(args)
    let allSkills = listSkills()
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
          let d = resolveSkillTargetDir(name)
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
    let dir = resolveSkillTargetDir(args[0])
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
          author = author, version = version, full = full)
      discard linkSkills()
      success("Created spec-compliant skill " & accent(created.name) &
          " at " & parentDir(created.skillMd))
    except CatchableError as err:
      die(err.msg, 2)
  of "add-file":
    rejectUnknownOptions(args)
    requireArgs(args, 2, "temp skill add-file NAME RELPATH")
    try:
      let dst = createSkillFile(args[0], args[1])
      success("Created " & accent(args[0] & "/" & cleanRelPath(args[1])) &
          " at " & dst)
    except CatchableError as err:
      die(err.msg, 2)
  of "edit":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill edit NAME [FILE]")
    if not validName(args[0]): die("Invalid skill name: " & args[0], 2)
    let rel = if args.len > 1: cleanRelPath(args[1]) else: "SKILL.md"
    let target = skillsDir() / args[0] / rel
    if not fileExists(target): die("Skill file not found: " & target)
    if not openInEditor(target, appConfig().editor): die("Editor exited with an error")
    let val = validateSkill(skillsDir() / args[0])
    if not val.ok():
      let note = "Spec check: " & $val.errors.len &
          " error(s) — run `temp skill validate " & args[0] & "`"
      caution(note)
    success("Saved " & accent(args[0] & "/" & rel))
  of "rm", "remove", "delete":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill rm NAME")
    if not validName(args[0]): die("Invalid skill name: " & args[0], 2)
    if not deleteSkill(args[0]): die("Skill '" & args[0] & "' not found")
    discard linkSkills()
    success("Removed skill " & args[0])
  of "link":
    rejectUnknownOptions(args)
    let lnk = linkSkills()
    success("Skills linked: " & $lnk.linked & " created, " & $lnk.removed & " removed")
    for s in lnk.skipped:
      caution("Left " & s & " alone: real folder, not a link")
  of "seed":
    let force = popFlag(args, ["-f", "--force"])
    rejectUnknownOptions(args)
    let res = seedSkills(force)
    discard linkSkills()
    success("Skills seeded: +" & $res.added & " added, ~" & $res.updated & " updated")
  of "install":
    let all = popFlag(args, ["--all", "-y", "--yes"])
    let noLink = popFlag(args, ["--no-link"])
    let gitRef = popValue(args, ["--ref", "-b", "--branch"])
    let subpath = popValue(args, ["--path", "--subpath"])
    let nameOv = popValue(args, ["--name"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp skill install SOURCE [options]")
    let source = try: parseSkillSource(args[0], gitRef, subpath)
      except SkillInstallError as err: die(err.msg, 2); SkillSource()
    var existing = initHashSet[string]()
    for s in listSkills(): existing.incl(s.name)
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

      var discovered = discoverSkills(repoDir, source.repoName, source.subpath)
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
        writeSkillFromSelection(sk, source, repoDir)
        let val = validateSkill(skillsDir() / sk.name)
        let specNote =
          if not val.ok(): bad("  [spec: " & $val.errors.len & " error(s)]")
          elif val.warnings.len > 0: warning("  [spec: " & $val.warnings.len &
              " warning(s)]")
          else: good("  [spec ✓]")
        echo "  " & good("✓ ") & accent(sk.name) & mute("  (" &
            $sk.relFiles.len & " files)") & specNote
      if not noLink:
        let lnk = linkSkills()
        notice("Linked " & $lnk.linked & " skill symlink(s)")
    except CatchableError as err:
      die(err.msg)
  of "update":
    let noLink = popFlag(args, ["--no-link"])
    rejectUnknownOptions(args)
    try:
      let res = updateInstalledSkills(args)
      success("Updated " & $res.updated & " skill(s), skipped " & $res.skipped)
      for name in res.details:
        let val = validateSkill(skillsDir() / name)
        if not val.ok():
          caution(name & ": " & $val.errors.len & " spec error(s)")
      if not noLink and res.updated > 0:
        discard linkSkills()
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
