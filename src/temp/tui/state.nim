## Snapshot loader, multi-layer drill-down builders, pagination, and search helpers.

import std/[os, strutils, tables]

import ../agents/audit as agentAudit
import ../agents/render as agentRender
import ../agents/rules as agentRules
import ../agents/skill_ops as agentSkillOps
import ../agents/skills as agentSkills
import ../agents/tools as agentTools
import ../core/config
import ../core/fs
import ../core/paths
import ../core/ui
import ../templates/search as tsearch
import ../templates/templates
import ./model

const CardHeight* = 3

proc firstPreviewLine(text: string; fallback = ""): string =
  var inFront = false
  var lineNo = 0
  for raw in text.splitLines():
    let s = raw.strip()
    if lineNo == 0 and s == "---":
      inFront = true
      inc lineNo
      continue
    if inFront:
      if s == "---":
        inFront = false
      inc lineNo
      continue
    inc lineNo
    if s.len == 0:
      continue
    let cleaned = s.strip(leading = true, trailing = false, chars = {'#', ' ',
        '-', '*'})
    if cleaned.len > 0:
      return cleaned
  fallback

proc filePreviewLines(path: string; maxLines = 400): seq[string] =
  if not fileExists(path):
    return @["(file not found: " & path & ")"]
  let raw = try: readFile(path) except CatchableError: return @["(unreadable file)"]
  if '\0' in raw:
    return @["(binary file — " & formatBytes(raw.len.int64) & ")"]
  let lines = raw.splitLines()
  let lim = min(lines.len, maxLines)
  for i in 0 ..< lim:
    result.add(lines[i])
  if lines.len > maxLines:
    result.add("")
    result.add("… (" & $(lines.len - maxLines) & " more lines — press `e` to open in $EDITOR)")

proc shortOriginUrl(origin: SkillOrigin): string =
  if not origin.found or origin.url.len == 0:
    return ""
  origin.url.replace("https://github.com/", "").replace("https://", "").replace(
      ".git", "")

proc buildTemplatesPillar(root: string): PillarData =
  let tpls = listTemplates(root)
  let storeT = templatesDir(root).normalizedPath()
  var tplItems: seq[TuiItem]
  for s in tpls:
    let tpath = templatePath(s)
    let inStore = tpath.normalizedPath().startsWith(storeT)
    let files = agentSkills.collectFiles(tpath)
    var detail = @[
      "Template:    " & s.name & (if inStore: "  (store)" else: "  (bundled)"),
      "Language:    " & noneIfEmpty(s.language),
      "Flavours:    " & flavourSummary(s),
      "Path:        " & tpath,
      "Files:       " & $files.len,
      "Description: " & (if s.description.len > 0: s.description else: "—"),
      "Tags:        " & (if s.tags.len > 0: s.tags.join(", ") else: "—"),
      "",
      "template.lua:",
    ]
    detail.add(filePreviewLines(tpath / ManifestName, 160))

    let flav = flavourSummary(s)
    var metaParts = @[if inStore: "store" else: "bundled", $files.len & " files"]
    if flav != "None" and flav.len > 0:
      metaParts.add(flav)
    tplItems.add(TuiItem(
      id: s.name,
      kind: ikTemplate,
      title: s.name,
      meta: metaParts.join(" · "),
      metaRight: if s.tags.len > 0: s.tags.join(",") else: s.language,
      subtitle: if s.description.len > 0: s.description else: tpath,
      badge: if s.language.len > 0: s.language else: (
          if inStore: "store" else: "bundled"),
      badgeKind: if inStore: "ok" else: "info",
      dotKind: if inStore: "ok" else: "info",
      editPath: tpath / ManifestName,
      drillable: true,
      readOnly: not inStore,
      detail: detail,
    ))

  PillarData(
    kind: pkTemplates,
    scopes: @[
      ScopeData(name: "Templates",
          empty: "No templates. Press `B` to seed bundled templates or `a` to create one.",
          items: tplItems),
    ],
  )

proc buildAgentsPillar(root: string): PillarData =
  let installed = agentTools.installedTools()
  let profiles = agentRender.listAgents(root)

  var profItems: seq[TuiItem]
  for p in profiles:
    let filePath = agentRender.agentFile(p.name, root)
    var detail = @[
      "Profile:  " & p.name,
      "Role:     " & (if p.description.len > 0: p.description else: "—"),
      "Model:    " & (if p.model.len > 0: p.model else: "default") &
        "   Mode: " & (if p.mode.len > 0: p.mode else: "auto") &
        "   Default: " & p.defaultAction,
      "Skills:   " & (if p.skills.len > 0: p.skills.join(", ") else: "—"),
      "File:     " & filePath,
      "",
      "Installed targets (" & $installed.len & "):",
    ]
    for r in agentRender.renderAllTargets(p):
      let mark = if r.target in installed: "● " else: "· "
      detail.add("  " & mark & padRight(r.target, 10) & "~/" & r.relPath)
    if p.prompt.len > 0:
      detail.add("")
      detail.add("Prompt:")
      for line in p.prompt.splitLines():
        detail.add(line)

    var metaParts: seq[string]
    if p.model.len > 0: metaParts.add("model:" & p.model)
    if p.mode.len > 0: metaParts.add("mode:" & p.mode)
    metaParts.add($installed.len & " tools")
    if p.skills.len > 0: metaParts.add($p.skills.len & " skills")

    profItems.add(TuiItem(
      id: p.name,
      kind: ikAgent,
      title: p.name,
      meta: metaParts.join(" · "),
      metaRight: p.defaultAction,
      subtitle: if p.description.len > 0: p.description else: filePath,
      badge: if p.mode.len > 0: p.mode else: $installed.len & " tools",
      badgeKind: "accent",
      dotKind: "accent",
      editPath: filePath,
      drillable: true,
      detail: detail,
    ))

  PillarData(
    kind: pkAgents,
    scopes: @[
      ScopeData(name: "Agents",
          empty: "No agent profiles. Press `a` to create or `B` to seed bundled.",
          items: profItems),
    ],
  )

proc buildSkillsPillar(root: string): PillarData =
  let skills = agentSkills.listSkills(root)
  let targetCount = agentTools.skillTargets().len

  var skillItems: seq[TuiItem]
  for s in skills:
    let skillMd = s.dir / "SKILL.md"
    let originUrl = shortOriginUrl(s.origin)
    let files = agentSkills.collectFiles(s.dir)
    let val = agentSkills.validateSkill(s.dir)
    let spec = val.spec
    let specStatus =
      if not val.ok(): "✗ " & $val.errors.len & " error(s), " &
          $val.warnings.len & " warning(s)"
      elif val.warnings.len > 0: "! valid with " & $val.warnings.len &
          " warning(s)"
      else: "✓ agentskills.io compliant"

    var detail = @[
      "Skill:         " & s.name,
      "Spec:          " & specStatus,
      "Budget:        " & $spec.bodyLines & "/" &
          $agentSkills.RecommendedMaxLines & " lines · ~" &
          $spec.approxTokens & "/" & $agentSkills.RecommendedMaxTokens &
      " tokens",
      "Layout:        " & $s.fileCount & " files  (scripts:" & $s.scriptCount &
          " · references:" & $s.referenceCount & " · assets:" &
      $s.assetCount & ")",
      "Linked:        " & (if s.linkedTools.len > 0: s.linkedTools.join(
          ", ") else: "not linked (press `p`)"),
    ]
    if spec.license.len > 0:
      detail.add("License:       " & spec.license)
    if spec.compatibility.len > 0:
      detail.add("Compatibility: " & spec.compatibility)
    if spec.allowedTools.len > 0:
      detail.add("Allowed Tools: " & spec.allowedTools.join(" "))
    if spec.metadata.len > 0:
      var mp: seq[string]
      for k, v in spec.metadata:
        mp.add(k & "=" & v)
      detail.add("Metadata:      " & mp.join(", "))
    if originUrl.len > 0:
      detail.add("Origin:        " & originUrl & "  (press `u` to update)")
    detail.add("Path:          " & s.dir)

    if val.errors.len > 0 or val.warnings.len > 0:
      detail.add("")
      detail.add("Spec Diagnostics (press `V` for full report, `X` for XML prompt):")
      for e in val.errors:
        detail.add("  ✗ [" & e.field & "] " & e.message)
      for w in val.warnings:
        detail.add("  ! [" & w.field & "] " & w.message)

    detail.add("")
    detail.add("Files (Enter to browse scripts/references/assets/spec):")
    for f in files[0 ..< min(files.len, 14)]:
      detail.add("  · " & padRight(f.relPath, 34) & formatBytes(f.size))
    if files.len > 14:
      detail.add("  … +" & $(files.len - 14) & " more files")
    if fileExists(skillMd):
      detail.add("")
      detail.add("SKILL.md:")
      detail.add(filePreviewLines(skillMd, 180))

    let fullyLinked = s.linkedTools.len == targetCount and targetCount > 0
    var metaParts = @[$spec.bodyLines & "L"]
    var layoutParts: seq[string]
    if s.scriptCount > 0: layoutParts.add("S:" & $s.scriptCount)
    if s.referenceCount > 0: layoutParts.add("R:" & $s.referenceCount)
    if s.assetCount > 0: layoutParts.add("A:" & $s.assetCount)
    if layoutParts.len > 0:
      metaParts.add(layoutParts.join(" "))
    else:
      metaParts.add($s.fileCount & " files")
    if s.linkedTools.len > 0:
      metaParts.add(s.linkedTools.join(" "))
    else:
      metaParts.add("unlinked")

    let specGlyph =
      if s.auditCritical > 0 or s.errorCount > 0: "✗"
      elif s.auditHigh > 0 or s.warningCount > 0: "!"
      else: "✓"
    var badge = specGlyph & " " & $s.linkedTools.len & "/" & $targetCount
    if s.auditCritical > 0:
      badge = "SEC ✗ · " & badge
    elif originUrl.len > 0:
      badge = "git · " & badge
    let statusKind =
      if s.auditCritical > 0 or s.errorCount > 0: "bad"
      elif s.auditHigh > 0 or s.warningCount > 0 or not fullyLinked: "warn"
      else: "ok"
    var rightParts: seq[string]
    if s.category.len > 0:
      rightParts.add(s.category)
    if spec.metadata.hasKey("version"):
      rightParts.add("v" & spec.metadata["version"])
    if spec.license.len > 0:
      rightParts.add(spec.license)
    let metaRight =
      if rightParts.len > 0: rightParts.join(" · ")
      elif originUrl.len > 0: originUrl
      else: "local"

    skillItems.add(TuiItem(
      id: s.name,
      kind: ikSkill,
      title: s.name,
      meta: metaParts.join(" · "),
      metaRight: metaRight,
      subtitle: if s.description.len > 0: s.description else: s.dir,
      badge: badge,
      badgeKind: statusKind,
      dotKind: statusKind,
      editPath: skillMd,
      drillable: true,
      detail: detail,
    ))

  PillarData(
    kind: pkSkills,
    scopes: @[
      ScopeData(name: "Skills",
          empty: "No skills. Press `a` to create, `i` to install, or `B` to seed.",
          items: skillItems),
    ],
  )

proc buildRulesPillar(root: string): PillarData =
  let installed = agentTools.installedTools()
  let ruleScopes = agentRules.listRuleScopes(root)

  var ruleItems: seq[TuiItem]
  for sc in ruleScopes:
    let filePath = agentRules.ruleFile(sc, root)
    let r = agentRules.readRule(sc, root)
    let lineCount = if r.found: r.content.splitLines().len else: 0
    let byteCount = if r.found: r.content.len.int64 else: 0'i64
    var detail = @[
      "Rule Scope: " & sc,
      "File:       " & filePath,
      "Size:       " & $lineCount & " lines · " & formatBytes(byteCount),
      "",
    ]
    if r.found:
      detail.add(filePreviewLines(filePath))

    let targetDesc =
      if sc == "global": "CLAUDE.md · GEMINI.md · AGENTS.md (" &
          $installed.len & " tools)"
      else: "named rule · rules/" & sc & "/AGENTS.md"
    ruleItems.add(TuiItem(
      id: sc,
      kind: ikRule,
      title: sc,
      meta: targetDesc,
      metaRight: $lineCount & " lines",
      subtitle: firstPreviewLine(r.content,
          "empty rule · press e to edit in $EDITOR"),
      badge: formatBytes(byteCount),
      badgeKind: "ok",
      dotKind: "ok",
      editPath: filePath,
      drillable: false,
      detail: detail,
    ))

  PillarData(
    kind: pkRules,
    scopes: @[
      ScopeData(name: "Rules",
          empty: "No rules. Press `a` to create global or named rules.",
          items: ruleItems),
    ],
  )

# --- Layer 2 Drill-Down Builders ----------------------------------------------

proc makeSkillFileItem(skillName: string; f: SkillFile): TuiItem =
  let isMain = f.relPath == "SKILL.md"
  let isScript = f.relPath.startsWith("scripts/")
  let isRef = f.relPath.startsWith("references/")
  let isAsset = f.relPath.startsWith("assets/")
  let roleTag =
    if isMain: "spec"
    elif isScript: (if f.executable: "script +x" else: "script")
    elif isRef: "reference"
    elif isAsset: "asset"
    else:
      let ext = splitFile(f.relPath).ext.strip(chars = {'.'})
      if ext.len > 0: ext else: "file"
  let roleKind =
    if isMain: "accent"
    elif isScript: (if f.executable: "ok" else: "warn")
    elif isRef: "info"
    else: "mute"
  let previewLines = filePreviewLines(f.fullPath)
  let sub =
    if previewLines.len > 0 and not previewLines[0].startsWith("(binary"):
      firstPreviewLine(previewLines.join("\n"), f.fullPath)
    elif previewLines.len > 0: previewLines[0]
    else: f.fullPath
  TuiItem(
    id: skillName & ":" & f.relPath,
    kind: ikSkillFile,
    title: f.relPath,
    meta: roleTag & " · skills/" & skillName & "/" & f.relPath,
    metaRight: formatBytes(f.size),
    subtitle: sub,
    badge: if isMain: "SKILL.md" else: roleTag,
    badgeKind: roleKind,
    dotKind: roleKind,
    editPath: f.fullPath,
    drillable: false,
    detail: @["File: " & f.fullPath, "Role: " & roleTag,
        "Size: " & formatBytes(f.size), ""] & previewLines,
  )

proc buildSkillValidationLines*(skillName, root: string): seq[string] =
  var dirs: seq[string]
  if skillName.len > 0:
    dirs.add(agentSkills.resolveStoreSkillDir(skillName, skillsDir(root)))
  else:
    for s in agentSkills.listSkills(root):
      dirs.add(s.dir)
  if dirs.len == 0:
    return @["No skills found in store."]
  let auditCfg = appConfig().skillAudit
  result.add("Agent Skills Specification & Security Audit (agentskills.io)")
  result.add("")
  for d in dirs:
    let v = agentSkills.validateSkill(d)
    let aud = agentAudit.auditSkill(d, auditCfg)
    let mark =
      if not v.ok() or aud.criticalCount > 0: "✗"
      elif v.warnings.len > 0 or aud.findings.len > 0: "!"
      else: "✓"
    result.add(mark & " " & v.dirName & "  (" & $v.spec.bodyLines & "/" &
        $agentSkills.RecommendedMaxLines & " lines · ~" &
        $v.spec.approxTokens & "/" & $agentSkills.RecommendedMaxTokens &
        " tokens · audit: " & $aud.findings.len & ")")
    if v.errors.len == 0 and v.warnings.len == 0 and aud.findings.len == 0:
      result.add("    all spec & security checks passed")
    for e in v.errors:
      result.add("    ✗ spec  [" & e.field & "]: " & e.message)
    for w in v.warnings:
      result.add("    ! warn  [" & w.field & "]: " & w.message)
    for f in aud.findings:
      result.add("    ✗ audit [" & $f.severity & ":" & f.ruleId & "] " &
          f.relPath & ":" & $f.line & " — " & f.message)
    result.add("")

proc buildSkillDiffLines*(root: string): seq[string] =
  let diffs = agentSkillOps.diffSkills(root)
  if diffs.len == 0:
    return @["All skill targets are in sync with " & skillsDir(root) & "."]
  result.add("Skill Target Diff (" & $diffs.len & " item(s))")
  result.add("")
  for d in diffs:
    result.add("[" & $d.kind & "] " & d.skill & "  (" & $d.mode & ")  " & d.target)
    result.add("    " & d.detail)
  result.add("")
  result.add("Press `p` to sync links/copies, or `O` to collect unmanaged target skills.")

proc buildSkillPromptLines*(skillName, root: string): seq[string] =
  let allSkills = agentSkills.listSkills(root)
  var chosen: seq[SkillInfo]
  if skillName.len > 0:
    for s in allSkills:
      if s.name == skillName:
        chosen.add(s)
        break
  else:
    chosen = allSkills
  if chosen.len == 0:
    return @["No skills found in store."]
  agentSkills.renderSkillsPrompt(chosen, "xml").strip().splitLines()

proc buildSkillDrill*(skillName, root: string): DrillFrame =
  let dir = agentSkills.resolveStoreSkillDir(skillName, skillsDir(root))
  let skillMd = dir / "SKILL.md"
  let files = agentSkills.collectFiles(dir)
  let val = agentSkills.validateSkill(dir)
  let aud = agentAudit.auditSkill(dir, appConfig().skillAudit)

  var mainItems, scriptItems, refItems, assetItems, otherItems: seq[TuiItem]
  for f in files:
    let item = makeSkillFileItem(skillName, f)
    if f.relPath == "SKILL.md": mainItems.add(item)
    elif f.relPath.startsWith("scripts/"): scriptItems.add(item)
    elif f.relPath.startsWith("references/"): refItems.add(item)
    elif f.relPath.startsWith("assets/"): assetItems.add(item)
    else: otherItems.add(item)
  let allItems = mainItems & scriptItems & refItems & assetItems & otherItems

  var specItems: seq[TuiItem]
  let valStatus =
    if not val.ok(): "✗ " & $val.errors.len & " error(s)"
    elif val.warnings.len > 0: "! " & $val.warnings.len & " warning(s)"
    else: "✓ spec-compliant"
  specItems.add(TuiItem(
    id: skillName & ":spec-summary",
    kind: ikInfo,
    title: "Specification Check (" & valStatus & ")",
    meta: $val.spec.bodyLines & "/" & $agentSkills.RecommendedMaxLines &
        " lines · ~" & $val.spec.approxTokens & "/" &
        $agentSkills.RecommendedMaxTokens & " tokens",
    metaRight: "agentskills.io",
    subtitle: "Press e to edit SKILL.md · Enter for full validation report",
    badge: valStatus,
    badgeKind: if not val.ok(): "bad" elif val.warnings.len >
        0: "warn" else: "ok",
    dotKind: if not val.ok(): "bad" elif val.warnings.len >
        0: "warn" else: "ok",
    editPath: skillMd,
    readOnly: true,
    detail: buildSkillValidationLines(skillName, root),
  ))
  for e in val.errors:
    specItems.add(TuiItem(
      id: skillName & ":err:" & e.field,
      kind: ikInfo,
      title: "Error: " & e.field,
      meta: "spec violation · agentskills.io/specification",
      metaRight: "error",
      subtitle: e.message,
      badge: "error",
      badgeKind: "bad",
      dotKind: "bad",
      editPath: skillMd,
      readOnly: true,
      detail: @["Field: " & e.field, "Severity: error", "", e.message, "",
          "Press `e` to edit SKILL.md"],
    ))
  for w in val.warnings:
    specItems.add(TuiItem(
      id: skillName & ":warn:" & w.field,
      kind: ikInfo,
      title: "Warning: " & w.field,
      meta: "progressive disclosure / resource check",
      metaRight: "warn",
      subtitle: w.message,
      badge: "warn",
      badgeKind: "warn",
      dotKind: "warn",
      editPath: skillMd,
      readOnly: true,
      detail: @["Field: " & w.field, "Severity: warning", "", w.message, "",
          "Press `e` to edit SKILL.md"],
    ))
  for f in aud.findings:
    let k = if f.severity == asCritical: "bad" elif f.severity ==
        asHigh: "warn" else: "info"
    specItems.add(TuiItem(
      id: skillName & ":audit:" & f.ruleId & ":" & $f.line,
      kind: ikInfo,
      title: "Audit [" & $f.severity & "]: " & f.ruleId,
      meta: f.relPath & ":" & $f.line,
      metaRight: $f.severity,
      subtitle: f.message,
      badge: "audit",
      badgeKind: k,
      dotKind: k,
      editPath: dir / f.relPath,
      readOnly: true,
      detail: @["Rule: " & f.ruleId, "Severity: " & $f.severity,
          "File: " & f.relPath & ":" & $f.line, "", f.message, "", f.snippet],
    ))
  specItems.add(TuiItem(
    id: skillName & ":prompt-xml",
    kind: ikInfo,
    title: "<available_skills> Prompt XML",
    meta: "Tier-1 catalog block for system prompt injection",
    metaRight: "xml",
    subtitle: "Enter to inspect XML · `temp skill prompt " & skillName & "`",
    badge: "prompt",
    badgeKind: "info",
    dotKind: "info",
    editPath: skillMd,
    readOnly: true,
    detail: buildSkillPromptLines(skillName, root),
  ))

  DrillFrame(
    kind: dkSkill,
    id: skillName,
    label: skillName,
    scopes: @[
      ScopeData(name: "All",
          empty: "Empty skill directory. Press `a` to create a file.",
          items: allItems),
      ScopeData(name: "Scripts",
          empty: "No scripts/ yet. Press `a` to create an executable script.",
          items: scriptItems),
      ScopeData(name: "References",
          empty: "No references/ yet. Press `a` to add on-demand documentation.",
          items: refItems),
      ScopeData(name: "Assets",
          empty: "No assets/ yet. Press `a` to add templates or static resources.",
          items: assetItems),
      ScopeData(name: "Spec",
          empty: "No diagnostics.",
          items: specItems),
    ],
  )

proc buildTemplateDrill*(tplName, root: string): DrillFrame =
  let tpls = listTemplates(root)
  var tpath = templatesDir(root) / tplName
  var inStore = true
  let storeT = templatesDir(root).normalizedPath()
  for s in tpls:
    if s.name == tplName:
      tpath = templatePath(s)
      inStore = tpath.normalizedPath().startsWith(storeT)
      break
  let files = agentSkills.collectFiles(tpath)
  var manifestItems, otherItems: seq[TuiItem]
  for f in files:
    let isManifest = f.relPath == ManifestName or f.relPath == "init.lua"
    let previewLines = filePreviewLines(f.fullPath)
    let sub =
      if previewLines.len > 0 and not previewLines[0].startsWith("(binary"):
        firstPreviewLine(previewLines.join("\n"), f.fullPath)
      elif previewLines.len > 0: previewLines[0]
      else: f.fullPath
    let item = TuiItem(
      id: tplName & ":" & f.relPath,
      kind: ikTemplateFile,
      title: f.relPath,
      meta: (if inStore: "store" else: "bundled (edit copies to store)") &
          " · " & tplName,
      metaRight: formatBytes(f.size),
      subtitle: sub,
      badge: if isManifest: "lua" else: formatBytes(f.size),
      badgeKind: if isManifest: "accent" else: "info",
      dotKind: if isManifest: "accent" else: "info",
      editPath: f.fullPath,
      drillable: false,
      readOnly: not inStore,
      detail: @["File: " & f.fullPath, "Size: " & formatBytes(f.size), ""] &
          previewLines,
    )
    if isManifest: manifestItems.add(item)
    else: otherItems.add(item)
  let fileItems = manifestItems & otherItems

  DrillFrame(
    kind: dkTemplate,
    id: tplName,
    label: tplName,
    scopes: @[
      ScopeData(name: "Files",
          empty: "No files in template.",
          items: fileItems),
    ],
  )

proc buildAgentDrill*(agentName, root: string): DrillFrame =
  let loaded = agentRender.loadAgent(agentName, root)
  let filePath = agentRender.agentFile(agentName, root)
  let installed = agentTools.installedTools()
  var items: seq[TuiItem]
  items.add(TuiItem(
    id: agentName & ":source",
    kind: ikAgent,
    title: "AGENT.md (canonical source)",
    meta: "agents/" & agentName & "/AGENT.md",
    metaRight: "source",
    subtitle: "press e or Enter to edit canonical profile in $EDITOR",
    badge: "edit",
    badgeKind: "accent",
    dotKind: "accent",
    editPath: filePath,
    detail: filePreviewLines(filePath),
  ))
  if loaded.found:
    for r in agentRender.renderAllTargets(loaded.profile):
      let inst = r.target in installed
      var detail = @[
        "Target:    " & agentTools.toolName(r.target) & (
            if inst: " (installed)" else: " (not installed)"),
        "Output:    ~/" & r.relPath,
      ]
      if r.notes.len > 0:
        detail.add("")
        detail.add("Translation notes:")
        for n in r.notes:
          detail.add("  ! " & n)
      detail.add("")
      detail.add("Rendered content:")
      for ln in r.content.splitLines():
        detail.add(ln)
      items.add(TuiItem(
        id: agentName & ":" & r.target,
        kind: ikAgentTarget,
        title: agentTools.toolName(r.target),
        meta: "~/" & r.relPath,
        metaRight: if r.notes.len > 0: $r.notes.len & " notes" else: "clean",
        subtitle: "rendered output for " & r.target &
            " · press e to edit AGENT.md",
        badge: if inst: "installed ✓" else: "not installed",
        badgeKind: if inst: "ok" else: "mute",
        dotKind: if inst: "ok" else: "mute",
        editPath: filePath,
        readOnly: true,
        detail: detail,
      ))

  DrillFrame(
    kind: dkAgent,
    id: agentName,
    label: agentName,
    scopes: @[
      ScopeData(name: "Source & Targets", empty: "Agent profile not found.",
          items: items),
    ],
  )

proc refreshDrillStack*(m: TempApp) =
  let root = m.data.dataDir
  for i in 0 ..< m.drill.len:
    let prev = m.drill[i]
    var rebuilt =
      case prev.kind
      of dkSkill: buildSkillDrill(prev.id, root)
      of dkTemplate: buildTemplateDrill(prev.id, root)
      of dkAgent: buildAgentDrill(prev.id, root)
      of dkNone: prev
    rebuilt.scopeIdx = clamp(prev.scopeIdx, 0, max(0, rebuilt.scopes.high))
    rebuilt.savedCursor = prev.savedCursor
    rebuilt.savedPage = prev.savedPage
    rebuilt.savedFilter = prev.savedFilter
    m.drill[i] = rebuilt

proc loadTuiSnapshot*(root = ""): TuiSnapshot =
  let base = if root.len > 0: root else: dataRoot()
  result.dataDir = base
  {.cast(gcsafe).}:
    result.pillars[pkTemplates] = buildTemplatesPillar(base)
    result.pillars[pkAgents] = buildAgentsPillar(base)
    result.pillars[pkSkills] = buildSkillsPillar(base)
    result.pillars[pkRules] = buildRulesPillar(base)

# --- Active scope, filtering, selection, pagination ---------------------------

proc inDrill*(m: TempApp): bool = m.drill.len > 0

proc currentDrill*(m: TempApp): DrillFrame =
  if m.drill.len > 0: m.drill[^1] else: DrillFrame()

proc activeScopes*(m: TempApp): seq[ScopeData] =
  if m.drill.len > 0: m.drill[^1].scopes
  else: m.data.pillars[m.pillar].scopes

proc activeScopeIdx*(m: TempApp): int =
  let scopes = activeScopes(m)
  if scopes.len == 0: return 0
  if m.drill.len > 0: clamp(m.drill[^1].scopeIdx, 0, scopes.high)
  else: clamp(m.scopeIdx[m.pillar], 0, scopes.high)

proc setActiveScopeIdx*(m: TempApp; idx: int) =
  let scopes = activeScopes(m)
  if scopes.len == 0: return
  let clamped = clamp(idx, 0, scopes.high)
  if m.drill.len > 0:
    m.drill[^1].scopeIdx = clamped
  else:
    m.scopeIdx[m.pillar] = clamped

proc currentScope*(m: TempApp): ScopeData =
  let scopes = activeScopes(m)
  if scopes.len == 0: return ScopeData()
  scopes[activeScopeIdx(m)]

proc filteredItems*(m: TempApp): seq[TuiItem] =
  let sc = currentScope(m)
  let needle = m.filter.strip().toLowerAscii()
  if needle.len == 0:
    return sc.items
  for item in sc.items:
    let hay = (item.title & " " & item.meta & " " & item.metaRight & " " &
        item.subtitle & " " & item.badge).toLowerAscii()
    if needle in hay:
      result.add(item)

proc helpLineCount*(m: TempApp): int =
  if m.showFullHelp: 9 else: 1

proc totalPages*(total, perPage: int): int =
  if total <= 0: return 1
  max(1, (total + max(1, perPage) - 1) div max(1, perPage))

proc computePerPage*(m: TempApp): int =
  let chrome = 2 + 2 + 2 + 2 + 1 + helpLineCount(m) + 1
  let avail = max(CardHeight, m.height - chrome)
  max(1, avail div CardHeight)

proc clampSelection*(m: TempApp) =
  let items = filteredItems(m)
  let pp = computePerPage(m)
  m.perPage = pp
  if items.len == 0:
    m.cursor = 0
    m.page = 0
    m.scroll = 0
    return
  m.cursor = clamp(m.cursor, 0, items.high)
  m.page = m.cursor div pp
  m.scroll = m.page * pp

proc selectedItem*(m: TempApp): tuple[found: bool; item: TuiItem] =
  let items = filteredItems(m)
  if items.len == 0:
    return (false, TuiItem())
  let idx = clamp(m.cursor, 0, items.high)
  (true, items[idx])

proc previewVisible*(m: TempApp): bool =
  if m.previewToggled:
    return m.showPreview and m.width >= 96
  m.width >= 118

proc runGlobalSearch*(query, root: string): seq[SearchHitItem] =
  if query.strip().len == 0:
    return @[]
  let res = tsearch.searchStore(query, root)
  for f in res.files:
    var editPath = ""
    var jp = pkTemplates
    var jid = f.name
    case f.kind
    of "template":
      editPath = templatesDir(root) / f.name / f.relPath
      jp = pkTemplates; jid = f.name
    of "agent":
      editPath = agentsDir(root) / f.name / f.relPath
      jp = pkAgents; jid = f.name
    of "skill":
      editPath = skillsDir(root) / f.name / f.relPath
      jp = pkSkills; jid = f.name
    of "rule":
      editPath = rulesDir(root) / f.name / f.relPath
      jp = pkRules; jid = f.name
    else: discard
    result.add(SearchHitItem(
      kind: f.kind,
      title: f.name & "/" & f.relPath,
      subtitle: f.snippet,
      editPath: editPath,
      jumpPillar: jp, jumpScope: 0, jumpId: jid,
    ))

proc pillarFromName*(name: string): PillarKind =
  case name.strip().toLowerAscii()
  of "agents", "agent": pkAgents
  of "skills", "skill": pkSkills
  of "rules", "rule": pkRules
  else: pkTemplates

proc renderSnapshot*(snap: TuiSnapshot): string =
  var lines = @["temp · " & snap.dataDir, ""]
  for pk in PillarKind:
    let p = snap.pillars[pk]
    let total = if p.scopes.len > 0: p.scopes[0].items.len else: 0
    lines.add($pk & ":  " & $total)
  lines.join("\n") & "\n"
