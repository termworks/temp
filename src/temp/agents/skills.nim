## Agent Skills store (agentskills.io/specification), validation, prompt export, symlinking, and git install.

import std/[algorithm, json, os, osproc, sets, strutils, tables, unicode, uri]

import ../core/fs
import ../core/paths
import ./tools

type
  SkillSourceKind* = enum
    sskPath, sskGit

  SkillSource* = object
    kind*: SkillSourceKind
    url*: string
    path*: string
    gitRef*: string
    subpath*: string
    repoName*: string

  SkillFile* = object
    relPath*: string
    fullPath*: string
    size*: int64
    executable*: bool

  SkillSpec* = object
    hasSkillMd*: bool
    hasFrontmatter*: bool
    name*: string
    description*: string
    license*: string
    compatibility*: string
    metadata*: OrderedTable[string, string]
    metadataMalformed*: seq[string]
    allowedToolsRaw*: string
    allowedTools*: seq[string]
    allowedToolsMultiline*: bool
    extraFields*: seq[string]
    extraScalars*: OrderedTable[string, string]
    body*: string
    bodyLines*: int
    approxTokens*: int

  SkillDiagSeverity* = enum
    sdError, sdWarn

  SkillDiagnostic* = object
    severity*: SkillDiagSeverity
    field*: string
    message*: string

  SkillValidation* = object
    dir*: string
    dirName*: string
    spec*: SkillSpec
    errors*: seq[SkillDiagnostic]
    warnings*: seq[SkillDiagnostic]
    brokenRefs*: seq[string]

  SkillFixReport* = object
    dir*: string
    dirName*: string
    changes*: seq[string]
    before*: SkillValidation
    after*: SkillValidation

  SkillResources* = object
    scripts*: seq[SkillFile]
    references*: seq[SkillFile]
    assets*: seq[SkillFile]
    other*: seq[SkillFile]

  SkillOrigin* = object
    found*: bool
    url*: string
    gitRef*: string
    subpath*: string
    files*: seq[string]

  DiscoveredSkill* = object
    name*: string
    relDir*: string
    fullDir*: string
    description*: string
    files*: seq[SkillFile]
    existsLocally*: bool

  SelectedSkill* = object
    name*: string
    baseDir*: string
    relFiles*: seq[string]

  SkillInfo* = object
    name*: string
    dir*: string
    spec*: SkillSpec
    description*: string
    fileCount*: int
    scriptCount*: int
    referenceCount*: int
    assetCount*: int
    linkedTools*: seq[string]
    origin*: SkillOrigin
    errorCount*: int
    warningCount*: int

  SkillInstallError* = object of CatchableError

const
  MaxSkillNameLen* = 64
  MaxSkillDescLen* = 1024
  MaxSkillCompatLen* = 500
  RecommendedMaxLines* = 500
  RecommendedMaxTokens* = 5000
  AllowedFrontmatterFields* = [
    "name", "description", "license", "compatibility", "metadata", "allowed-tools"
  ]
  StarterSkill* = """---
name: $name
description: $description
---

# $name

Describe what this skill does and the exact steps an agent follows when activated.

## When to Use

- Describe the triggers and scenarios where an agent should activate this skill.

## Workflow

1. Step one.
2. Step two.
"""
  SkipDirs = [".git", "node_modules", ".venv", "__pycache__", "target",
      "dist", "build"]
  InternalMetaFiles = [".temp-origin.json", ".desk-origin.json"]
  ScriptExts = [".sh", ".bash", ".zsh", ".py", ".rb", ".pl", ".js", ".ts",
      ".mjs", ".lua", ".nim"]

# --- Name validation & formatting ---------------------------------------------

proc validSkillName*(name: string): tuple[ok: bool; reason: string] =
  if name.len == 0:
    return (false, "name must not be empty")
  if name.runeLen > MaxSkillNameLen:
    return (false, "name exceeds " & $MaxSkillNameLen & " characters (" &
        $name.runeLen & ")")
  if name.startsWith("-") or name.endsWith("-"):
    return (false, "name must not start or end with a hyphen")
  if "--" in name:
    return (false, "name must not contain consecutive hyphens ('--')")
  for ch in name:
    if ch notin {'a'..'z', '0'..'9', '-'}:
      return (false, "name must contain only lowercase letters (a-z), digits (0-9), and hyphens (-)")
  (true, "")

proc sanitizeSkillName*(raw: string): string =
  var outStr = ""
  for c in raw.strip().toLowerAscii():
    if c in {'a'..'z', '0'..'9'}:
      outStr.add(c)
    elif outStr.len > 0 and outStr[^1] != '-':
      outStr.add('-')
  outStr = outStr.strip(chars = {'-'})
  while "--" in outStr:
    outStr = outStr.replace("--", "-")
  if outStr.len > MaxSkillNameLen:
    outStr = outStr[0 ..< MaxSkillNameLen].strip(chars = {'-'})
  if outStr in ["", "new", "import"]:
    outStr = "skill"
  outStr

proc formatBytes*(n: int64): string =
  if n < 1024: return $n & " B"
  if n < 1024 * 1024: return formatFloat(float(n) / 1024.0, ffDecimal, 1) & " KB"
  formatFloat(float(n) / (1024.0 * 1024.0), ffDecimal, 1) & " MB"

proc xmlEscape(s: string): string =
  result = newStringOfCap(s.len)
  for ch in s:
    case ch
    of '&': result.add("&amp;")
    of '<': result.add("&lt;")
    of '>': result.add("&gt;")
    of '"': result.add("&quot;")
    of '\'': result.add("&apos;")
    else: result.add(ch)

# --- SKILL.md frontmatter parser (agentskills.io/specification) ---------------

proc parseAllowedToolsList*(raw: string): seq[string] =
  let trimmed = raw.strip()
  if trimmed.len == 0:
    return @[]
  var body = trimmed
  if body.startsWith("[") and body.endsWith("]"):
    body = body[1 ..< body.len - 1]
    for part in body.split(','):
      let clean = unquoteYaml(part)
      if clean.len > 0:
        result.add(clean)
    return
  var cur = ""
  var paren = 0
  for ch in body:
    if ch == '(':
      inc paren
      cur.add(ch)
    elif ch == ')':
      if paren > 0: dec paren
      cur.add(ch)
    elif ch in {' ', '\t'} and paren == 0:
      if cur.len > 0:
        result.add(cur)
        cur = ""
    else:
      cur.add(ch)
  if cur.len > 0:
    result.add(cur)

proc consumeBlockScalar(lines: seq[string]; startIdx: int;
    indicator: string): tuple[text: string; nextIdx: int] =
  let literal = indicator.startsWith("|")
  var rawLines: seq[string]
  var minIndent = high(int)
  var i = startIdx
  while i < lines.len:
    let ln = lines[i]
    let stripped = ln.strip()
    if stripped.len == 0:
      rawLines.add("")
      inc i
      continue
    let indent = ln.len - ln.strip(trailing = false).len
    if indent == 0:
      break
    if indent < minIndent:
      minIndent = indent
    rawLines.add(ln)
    inc i
  while rawLines.len > 0 and rawLines[^1].len == 0:
    rawLines.setLen(rawLines.len - 1)
  if minIndent == high(int):
    minIndent = 0
  var dedented: seq[string]
  for ln in rawLines:
    if ln.len == 0: dedented.add("")
    elif ln.len >= minIndent: dedented.add(ln[minIndent .. ^1])
    else: dedented.add(ln.strip())
  if literal:
    result = (dedented.join("\n").strip(), i)
  else:
    var parts: seq[string]
    var para: seq[string]
    for ln in dedented:
      if ln.len == 0:
        if para.len > 0:
          parts.add(para.join(" "))
          para.setLen(0)
      else:
        para.add(ln.strip())
    if para.len > 0:
      parts.add(para.join(" "))
    result = (parts.join("\n\n").strip(), i)

proc parseSkillMd*(text: string): SkillSpec =
  result.hasSkillMd = true
  result.metadata = initOrderedTable[string, string]()
  result.extraScalars = initOrderedTable[string, string]()
  let (head, body, hasFront) = splitFrontmatter(text)
  result.hasFrontmatter = hasFront
  result.body = body.strip(leading = true, trailing = true)
  if result.body.len > 0:
    result.bodyLines = result.body.splitLines().len
    result.approxTokens = max(1, (result.body.len + 3) div 4)
  if not hasFront:
    return

  let lines = head.splitLines()
  var i = 0
  while i < lines.len:
    let rawLine = lines[i]
    let trimmed = rawLine.strip()
    inc i
    if trimmed.len == 0 or trimmed.startsWith("#"):
      continue
    let indent = rawLine.len - rawLine.strip(trailing = false).len
    if indent > 0:
      continue
    let colon = trimmed.find(':')
    if colon <= 0:
      continue
    let key = trimmed[0 ..< colon].strip()
    let val = trimmed[colon + 1 .. ^1].strip()

    if key notin AllowedFrontmatterFields:
      if key notin result.extraFields:
        result.extraFields.add(key)
      if val.len > 0:
        result.extraScalars[key] = unquoteYaml(val)
      while i < lines.len:
        let nxt = lines[i]
        if nxt.strip().len > 0 and (nxt.len - nxt.strip(
            trailing = false).len) == 0:
          break
        inc i
      continue

    case key
    of "metadata":
      if val.len > 0:
        result.metadataMalformed.add(val)
      while i < lines.len:
        let nxt = lines[i]
        let nt = nxt.strip()
        if nt.len == 0 or nt.startsWith("#"):
          inc i
          continue
        let nIndent = nxt.len - nxt.strip(trailing = false).len
        if nIndent == 0:
          break
        inc i
        let mc = nt.find(':')
        if mc > 0:
          let mk = unquoteYaml(nt[0 ..< mc].strip())
          let mv = unquoteYaml(nt[mc + 1 .. ^1].strip())
          result.metadata[mk] = mv
        else:
          result.metadataMalformed.add(nt)
    of "description":
      if val in ["", ">", ">-", ">+", "|", "|-", "|+"]:
        let blk = consumeBlockScalar(lines, i, if val.len > 0: val else: ">")
        result.description = blk.text
        i = blk.nextIdx
      else:
        result.description = unquoteYaml(val)
    of "compatibility":
      if val in ["", ">", ">-", ">+", "|", "|-", "|+"]:
        let blk = consumeBlockScalar(lines, i, if val.len > 0: val else: ">")
        result.compatibility = blk.text
        i = blk.nextIdx
      else:
        result.compatibility = unquoteYaml(val)
    of "name":
      result.name = unquoteYaml(val)
    of "license":
      result.license = unquoteYaml(val)
    of "allowed-tools":
      if val.len > 0:
        result.allowedToolsRaw = unquoteYaml(val)
        result.allowedTools = parseAllowedToolsList(result.allowedToolsRaw)
      else:
        result.allowedToolsMultiline = true
        var items: seq[string]
        while i < lines.len:
          let nxt = lines[i]
          let nt = nxt.strip()
          if nt.len == 0 or nt.startsWith("#"):
            inc i
            continue
          if (nxt.len - nxt.strip(trailing = false).len) == 0:
            break
          inc i
          if nt.startsWith("- "):
            items.add(unquoteYaml(nt[2 .. ^1]))
        result.allowedTools = items
        result.allowedToolsRaw = items.join(" ")
    else:
      discard

proc frontmatterField*(text, fieldName: string): string =
  let spec = parseSkillMd(text)
  case fieldName
  of "name": spec.name
  of "description": spec.description
  of "license": spec.license
  of "compatibility": spec.compatibility
  of "allowed-tools": spec.allowedToolsRaw
  else:
    if spec.metadata.hasKey(fieldName): spec.metadata[fieldName] else: ""

proc loadSkillSpec*(dir: string): SkillSpec =
  let mdPath = dir / "SKILL.md"
  if not fileExists(mdPath):
    return SkillSpec(hasSkillMd: false, metadata: initOrderedTable[string,
        string]())
  parseSkillMd(readFile(mdPath))

proc skillSpecToJson*(spec: SkillSpec; location = ""): JsonNode =
  result = %*{
    "name": spec.name,
    "description": spec.description,
  }
  if spec.license.len > 0:
    result["license"] = %spec.license
  if spec.compatibility.len > 0:
    result["compatibility"] = %spec.compatibility
  if spec.allowedToolsRaw.len > 0:
    result["allowed-tools"] = %spec.allowedToolsRaw
  if spec.metadata.len > 0:
    var metaObj = newJObject()
    for k, v in spec.metadata:
      metaObj[k] = %v
    result["metadata"] = metaObj
  if location.len > 0:
    result["location"] = %location

# --- File collection & directory layout inspection ----------------------------

proc isExecFile(path: string): bool =
  try:
    fpUserExec in getFilePermissions(path)
  except OSError:
    false

proc collectFiles*(dir: string): seq[SkillFile] =
  proc walk(current, relPrefix: string; acc: var seq[SkillFile]) =
    var entries: seq[tuple[kind: PathComponent; path: string]]
    for kind, path in walkDir(current):
      entries.add((kind, path))
    entries.sort(proc (a, b: tuple[kind: PathComponent;
        path: string]): int = cmp(a.path, b.path))
    for (kind, path) in entries:
      let name = extractFilename(path)
      if kind in {pcLinkToFile, pcLinkToDir}: continue
      if kind == pcDir:
        if name in SkipDirs: continue
        let nextPrefix = if relPrefix.len > 0: relPrefix & "/" & name else: name
        walk(path, nextPrefix, acc)
      elif kind == pcFile:
        if relPrefix.len == 0 and name in InternalMetaFiles:
          continue
        let rel = if relPrefix.len > 0: relPrefix & "/" & name else: name
        acc.add(SkillFile(
          relPath: rel.replace('\\', '/'),
          fullPath: path,
          size: getFileSize(path),
          executable: isExecFile(path),
        ))
  if dirExists(dir):
    walk(dir, "", result)

proc classifySkillResources*(dir: string): SkillResources =
  for f in collectFiles(dir):
    if f.relPath == "SKILL.md":
      continue
    if f.relPath.startsWith("scripts/"):
      result.scripts.add(f)
    elif f.relPath.startsWith("references/"):
      result.references.add(f)
    elif f.relPath.startsWith("assets/"):
      result.assets.add(f)
    else:
      result.other.add(f)

proc extractRelativeRefs*(body: string): seq[string] =
  var seen = initHashSet[string]()
  proc maybeAdd(raw: string; seen: var HashSet[string]; acc: var seq[string]) =
    var p = raw.strip().strip(chars = {'`', '"', '\'', '<', '>'})
    let hashIdx = p.find('#')
    if hashIdx >= 0: p = p[0 ..< hashIdx]
    let qIdx = p.find('?')
    if qIdx >= 0: p = p[0 ..< qIdx]
    if p.startsWith("./"): p = p[2 .. ^1]
    if p.len == 0 or "://" in p or p.startsWith("mailto:") or p.startsWith("/"):
      return
    if '<' in p or '>' in p or '{' in p or '}' in p or '*' in p or '$' in p:
      return
    if not (p.startsWith("references/") or p.startsWith("scripts/") or
        p.startsWith("assets/")):
      return
    if p.endsWith("/"):
      return
    if p notin seen:
      seen.incl(p)
      acc.add(p)

  var i = 0
  while i < body.len:
    if body[i] == ']' and i + 1 < body.len and body[i + 1] == '(':
      let start = i + 2
      let stop = body.find(')', start)
      if stop > start and stop - start < 240:
        let inner = strutils.splitWhitespace(body[start ..< stop].strip())
        if inner.len > 0:
          maybeAdd(inner[0], seen, result)
        i = stop + 1
        continue
    inc i

proc hasShebang(path: string): bool =
  try:
    var f: File
    if open(f, path):
      defer: f.close()
      var buf = newString(2)
      return f.readChars(buf) == 2 and buf == "#!"
  except CatchableError:
    discard
  false

# --- Spec compliance validation (agentskills.io/specification) ----------------

proc ok*(v: SkillValidation): bool = v.errors.len == 0
proc strictOk*(v: SkillValidation): bool =
  v.errors.len == 0 and v.warnings.len == 0

proc validateSkill*(dir: string): SkillValidation =
  let normDir = dir.strip(chars = {'/', '\\'}, leading = false)
  result.dir = normDir
  result.dirName = extractFilename(normDir)

  if not dirExists(normDir):
    result.errors.add(SkillDiagnostic(severity: sdError, field: "directory",
        message: "skill directory does not exist: " & normDir))
    return

  let mdPath = normDir / "SKILL.md"
  if not fileExists(mdPath):
    result.errors.add(SkillDiagnostic(severity: sdError, field: "SKILL.md",
        message: "missing required SKILL.md at skill root"))
    return

  let spec = parseSkillMd(readFile(mdPath))
  result.spec = spec

  if not spec.hasFrontmatter:
    result.errors.add(SkillDiagnostic(severity: sdError, field: "frontmatter",
        message: "SKILL.md must begin with YAML frontmatter enclosed in --- markers"))
    return

  if spec.name.len == 0:
    result.errors.add(SkillDiagnostic(severity: sdError, field: "name",
        message: "missing required frontmatter field 'name'"))
  else:
    let nameCheck = validSkillName(spec.name)
    if not nameCheck.ok:
      result.errors.add(SkillDiagnostic(severity: sdError, field: "name",
          message: nameCheck.reason & " (got '" & spec.name & "')"))
    if result.dirName.len > 0 and spec.name != result.dirName:
      result.errors.add(SkillDiagnostic(severity: sdError, field: "name",
          message: "frontmatter name '" & spec.name &
              "' must match parent directory name '" & result.dirName & "'"))

  if spec.description.len == 0:
    result.errors.add(SkillDiagnostic(severity: sdError, field: "description",
        message: "missing required frontmatter field 'description'"))
  else:
    let dLen = spec.description.runeLen
    if dLen > MaxSkillDescLen:
      result.errors.add(SkillDiagnostic(severity: sdError, field: "description",
          message: "description exceeds " & $MaxSkillDescLen & " characters (" &
              $dLen & ")"))
    elif dLen < 20:
      let msg = "description is very short (" & $dLen &
          " chars); describe what it does and when to use it"
      result.warnings.add(SkillDiagnostic(severity: sdWarn,
          field: "description", message: msg))

  if spec.compatibility.len > 0 and spec.compatibility.runeLen > MaxSkillCompatLen:
    let cLen = $spec.compatibility.runeLen
    let msg = "compatibility exceeds " & $MaxSkillCompatLen &
        " characters (" & cLen & ")"
    result.errors.add(SkillDiagnostic(severity: sdError, field: "compatibility",
        message: msg))

  for extra in spec.extraFields:
    result.errors.add(SkillDiagnostic(severity: sdError, field: extra,
        message: "unexpected frontmatter field '" & extra &
            "' (allowed: name, description, license, compatibility, metadata, allowed-tools)"))

  for badMeta in spec.metadataMalformed:
    result.errors.add(SkillDiagnostic(severity: sdError, field: "metadata",
        message: "malformed metadata entry (expected key: value): " & badMeta))

  if spec.body.len == 0:
    result.warnings.add(SkillDiagnostic(severity: sdWarn, field: "body",
        message: "SKILL.md instruction body is empty"))
  else:
    if spec.bodyLines > RecommendedMaxLines:
      result.warnings.add(SkillDiagnostic(severity: sdWarn, field: "body",
          message: "SKILL.md body is " & $spec.bodyLines &
              " lines (recommended <= " & $RecommendedMaxLines &
              "; move reference material to references/)"))
    if spec.approxTokens > RecommendedMaxTokens:
      result.warnings.add(SkillDiagnostic(severity: sdWarn, field: "body",
          message: "SKILL.md body is ~" & $spec.approxTokens &
              " tokens (recommended < " & $RecommendedMaxTokens &
              " for progressive disclosure)"))

  for relRef in extractRelativeRefs(spec.body):
    let clean = try: cleanRelPath(relRef) except ValueError: ""
    if clean.len == 0 or (not fileExists(normDir / clean) and not dirExists(
        normDir / clean)):
      result.brokenRefs.add(relRef)
      result.warnings.add(SkillDiagnostic(severity: sdWarn, field: "references",
          message: "broken relative file reference in SKILL.md: " & relRef))

  let res = classifySkillResources(normDir)
  for sc in res.scripts:
    let ext = splitFile(sc.relPath).ext.toLowerAscii()
    if (ext in ScriptExts or hasShebang(sc.fullPath)) and not sc.executable:
      result.warnings.add(SkillDiagnostic(severity: sdWarn, field: "scripts",
          message: "script is not executable (chmod +x): " & sc.relPath))

proc renderFrontmatter(spec: SkillSpec): string =
  var front = @["name: " & spec.name]
  if '\n' in spec.description or spec.description.len > 100:
    front.add("description: >")
    for line in spec.description.splitLines():
      front.add("  " & line)
  else:
    front.add("description: " & quoteYaml(spec.description))
  if spec.license.len > 0:
    front.add("license: " & spec.license)
  if spec.compatibility.len > 0:
    front.add("compatibility: " & quoteYaml(spec.compatibility))
  if spec.metadata.len > 0:
    front.add("metadata:")
    for k, v in spec.metadata:
      front.add("  " & k & ": " & quoteYaml(v))
  if spec.allowedTools.len > 0:
    front.add("allowed-tools: " & spec.allowedTools.join(" "))
  "---\n" & front.join("\n") & "\n---\n"

proc fixSkill*(dir: string; dryRun = false): SkillFixReport =
  let normDir = dir.strip(chars = {'/', '\\'}, leading = false)
  result.dir = normDir
  result.dirName = extractFilename(normDir)
  result.before = validateSkill(normDir)

  let mdPath = normDir / "SKILL.md"
  if fileExists(mdPath):
    let raw = readFile(mdPath)
    let (_, rawBody, hasFront) = splitFrontmatter(raw)
    if hasFront:
      var spec = parseSkillMd(raw)
      var rewriteMd = false

      let dirValid = validSkillName(result.dirName)
      if dirValid.ok and spec.name != result.dirName:
        spec.name = result.dirName
        result.changes.add("set frontmatter name to '" & result.dirName & "'")
        rewriteMd = true

      for k in spec.extraFields:
        if spec.extraScalars.hasKey(k):
          if not spec.metadata.hasKey(k):
            spec.metadata[k] = spec.extraScalars[k]
          result.changes.add("moved top-level '" & k & "' into metadata")
        else:
          result.changes.add("removed unsupported frontmatter field '" & k & "'")
        rewriteMd = true

      if spec.allowedToolsMultiline and spec.allowedTools.len > 0:
        result.changes.add("normalized allowed-tools to space-delimited string")
        rewriteMd = true

      if rewriteMd and not dryRun:
        let bodyClean = rawBody.strip(leading = true, trailing = false)
        let updated = renderFrontmatter(spec) & "\n" & bodyClean
        atomicWriteFile(mdPath, updated)

  let res = classifySkillResources(normDir)
  for sc in res.scripts:
    let ext = splitFile(sc.relPath).ext.toLowerAscii()
    if (ext in ScriptExts or hasShebang(sc.fullPath)) and not sc.executable:
      result.changes.add("chmod +x " & sc.relPath)
      if not dryRun:
        try:
          let perms = getFilePermissions(sc.fullPath) +
              {fpUserExec, fpGroupExec, fpOthersExec}
          setFilePermissions(sc.fullPath, perms)
        except OSError:
          discard

  result.after = if dryRun: result.before else: validateSkill(normDir)

proc readSkillOrigin*(skillDir: string): SkillOrigin =
  let newOrigin = skillDir / ".temp-origin.json"
  let legacyOrigin = skillDir / ".desk-origin.json"
  let originPath = if fileExists(newOrigin): newOrigin else: legacyOrigin
  if not fileExists(originPath):
    return
  try:
    let node = parseFile(originPath)
    result.found = true
    result.url = node{"url"}.getStr()
    result.gitRef = node{"ref"}.getStr()
    result.subpath = node{"subpath"}.getStr()
    if node{"files"}.kind == JArray:
      for f in node["files"]:
        result.files.add(f.getStr())
  except CatchableError:
    discard

# --- Prompt catalog export (agentskills.io <available_skills>) ----------------

proc renderSkillsPrompt*(skills: seq[SkillInfo]; format = "xml"): string =
  case format.toLowerAscii()
  of "json":
    var arr = newJArray()
    for s in skills:
      arr.add(skillSpecToJson(s.spec, s.dir / "SKILL.md"))
    return arr.pretty() & "\n"
  of "markdown", "md":
    var lines = @["# Available Skills", ""]
    for s in skills:
      let nm = if s.spec.name.len > 0: s.spec.name else: s.name
      let desc = if s.spec.description.len >
          0: s.spec.description else: "(no description)"
      lines.add("- **" & nm & "**: " & desc)
      lines.add("  - Location: `" & (s.dir / "SKILL.md") & "`")
      if s.spec.license.len > 0:
        lines.add("  - License: " & s.spec.license)
      if s.spec.compatibility.len > 0:
        lines.add("  - Compatibility: " & s.spec.compatibility)
      if s.spec.allowedTools.len > 0:
        lines.add("  - Allowed tools: `" & s.spec.allowedTools.join(" ") & "`")
    return lines.join("\n") & "\n"
  else:
    var lines = @["<available_skills>"]
    for s in skills:
      let nm = if s.spec.name.len > 0: s.spec.name else: s.name
      lines.add("  <skill>")
      lines.add("    <name>" & xmlEscape(nm) & "</name>")
      lines.add("    <description>" & xmlEscape(s.spec.description) & "</description>")
      lines.add("    <location>" & xmlEscape(s.dir / "SKILL.md") & "</location>")
      lines.add("  </skill>")
    lines.add("</available_skills>")
    return lines.join("\n") & "\n"

# --- Scaffolding & store operations -------------------------------------------

proc renderSkillTemplate*(name, description: string; license = "";
    compatibility = ""; allowedTools = ""; author = "";
    version = ""): string =
  var front = @[
    "name: " & name,
    "description: " & quoteYaml(description),
  ]
  if license.len > 0:
    front.add("license: " & license)
  if compatibility.len > 0:
    front.add("compatibility: " & quoteYaml(compatibility))
  if author.len > 0 or version.len > 0:
    front.add("metadata:")
    if author.len > 0:
      front.add("  author: " & quoteYaml(author))
    if version.len > 0:
      front.add("  version: " & quoteYaml(version))
  if allowedTools.len > 0:
    front.add("allowed-tools: " & allowedTools)

  "---\n" & front.join("\n") & "\n---\n\n# " & name & "\n\n" &
    "Describe the step-by-step workflow an agent should follow when this skill is activated.\n\n" &
    "## When to Use\n\n- " & description & "\n\n" &
    "## Workflow\n\n1. Inspect the relevant inputs.\n2. Execute the task and verify results.\n"

proc scaffoldSkill*(rawName, description: string; license = "";
    compatibility = ""; allowedTools = ""; author = ""; version = "";
    full = false; root = ""): tuple[name, skillMd: string] =
  let name = sanitizeSkillName(rawName)
  let check = validSkillName(name)
  if not check.ok:
    raise newException(ValueError, check.reason)
  let dir = skillsDir(root) / name
  let dst = dir / "SKILL.md"
  if fileExists(dst):
    raise newException(ValueError, "Skill '" & name & "' already exists")
  let desc =
    if description.strip().len > 0: description.strip()
    else: "Reusable agent skill for " & name & ". Use when working on " & name & " tasks."
  let content = renderSkillTemplate(name, desc, license, compatibility,
      allowedTools, author, version)
  atomicWriteFile(dst, content)
  if full:
    createDir(dir / "scripts")
    createDir(dir / "references")
    createDir(dir / "assets")
    atomicWriteFile(dir / "references" / "REFERENCE.md",
        "# " & name & " Reference\n\nDetailed documentation loaded on demand.\n")
  (name, dst)

proc createSkillFile*(skillName, relPath: string; content = "";
    root = ""): string =
  if not validName(skillName):
    raise newException(ValueError, "Invalid skill name: " & skillName)
  let dir = skillsDir(root) / skillName
  if not dirExists(dir):
    raise newException(ValueError, "Skill '" & skillName & "' not found")
  let clean = cleanRelPath(relPath)
  let dst = dir / clean
  if not fileExists(dst):
    var body = content
    if body.len == 0 and clean.startsWith("scripts/"):
      let ext = splitFile(clean).ext.toLowerAscii()
      if ext in [".sh", ".bash", ""]:
        body = "#!/usr/bin/env bash\nset -euo pipefail\n\n"
      elif ext == ".py":
        body = "#!/usr/bin/env python3\n\n"
    atomicWriteFile(dst, body)
    if clean.startsWith("scripts/"):
      try:
        let perms = getFilePermissions(dst) + {fpUserExec, fpGroupExec, fpOthersExec}
        setFilePermissions(dst, perms)
      except OSError:
        discard
  dst

proc listSkills*(root = ""): seq[SkillInfo] =
  let base = skillsDir(root)
  if not dirExists(base):
    return
  let targets = skillTargets()
  var names: seq[string]
  for kind, path in walkDir(base):
    if kind == pcDir and not extractFilename(path).startsWith("."):
      names.add(extractFilename(path))
  names.sort()
  for name in names:
    let dir = base / name
    let val = validateSkill(dir)
    let res = classifySkillResources(dir)
    let files = collectFiles(dir)
    var linked: seq[string]
    for target in targets:
      let linkPath = target / name
      if symlinkExists(linkPath) and expandSymlink(linkPath) == dir:
        linked.add(extractFilename(parentDir(target)).strip(chars = {'.'}))
    result.add(SkillInfo(
      name: name,
      dir: dir,
      spec: val.spec,
      description: val.spec.description,
      fileCount: files.len,
      scriptCount: res.scripts.len,
      referenceCount: res.references.len,
      assetCount: res.assets.len,
      linkedTools: linked,
      origin: readSkillOrigin(dir),
      errorCount: val.errors.len,
      warningCount: val.warnings.len,
    ))

proc deleteSkill*(name: string; root = ""): bool =
  if not validName(name):
    return false
  let dir = skillsDir(root) / name
  if not dirExists(dir):
    return false
  removeDir(dir)
  true

proc linkSkills*(root = ""): tuple[linked, removed: int; skipped: seq[string]] =
  let base = skillsDir(root)
  createDir(base)
  var active: seq[string]
  for kind, path in walkDir(base):
    if kind == pcDir and not extractFilename(path).startsWith("."):
      active.add(extractFilename(path))
  active.sort()

  for target in skillTargets():
    createDir(target)
    for kind, path in walkDir(target):
      if kind in {pcLinkToDir, pcLinkToFile}:
        let dest = expandSymlink(path)
        let name = extractFilename(path)
        if dest.startsWith(base & $DirSep) and name notin active:
          removeFile(path)
          inc result.removed
    for name in active:
      let src = base / name
      let dst = target / name
      if symlinkExists(dst):
        if expandSymlink(dst) == src:
          continue
        removeFile(dst)
      elif dirExists(dst) or fileExists(dst):
        result.skipped.add(dst)
        continue
      createSymlink(src, dst)
      inc result.linked

proc seedSkills*(force = false; root = ""): tuple[added, updated,
    skipped: int] =
  let dstBase = skillsDir(root).normalizedPath()
  createDir(dstBase)
  var srcRoot = ""
  for assetDir in bundledAssetsDirs():
    let candidate = (assetDir / "skills").normalizedPath()
    if dirExists(candidate) and candidate != dstBase:
      srcRoot = candidate
      break
  if srcRoot.len == 0:
    return
  for kind, path in walkDir(srcRoot):
    if kind != pcDir or not fileExists(path / "SKILL.md"):
      continue
    let name = extractFilename(path)
    let dst = dstBase / name
    if dirExists(dst):
      if force:
        removeDir(dst)
        copyDir(path, dst)
        inc result.updated
      else:
        inc result.skipped
    else:
      copyDir(path, dst)
      inc result.added

# --- Git / path skill discovery & install -------------------------------------

proc repoNameFromUrl(url: string): string =
  var clean = url.strip(chars = {'/'})
  let cut = max(clean.rfind('/'), clean.rfind(':'))
  if cut >= 0 and cut + 1 < clean.len:
    clean = clean[cut + 1 .. ^1]
  if clean.endsWith(".git"):
    clean = clean[0 ..< clean.len - 4]
  sanitizeSkillName(clean)

proc parseWebTreeUrl(raw: string): tuple[matched: bool; url, gitRef,
    subpath: string] =
  let parsed = parseUri(raw)
  if parsed.scheme notin ["http", "https"] or parsed.hostname.len == 0:
    return
  var parts: seq[string]
  for seg in parsed.path.split('/'):
    if seg.len > 0: parts.add(seg)
  if parts.len < 4: return
  let baseUrl = parsed.scheme & "://" & parsed.hostname &
      (if parsed.port.len > 0: ":" & parsed.port else: "") &
      "/" & parts[0] & "/" & parts[1]
  if parts[2] == "tree" and parts.len >= 4:
    return (true, baseUrl, parts[3],
        if parts.len > 4: parts[4 .. ^1].join("/") else: "")
  if parts.len >= 5 and parts[2] == "-" and parts[3] == "tree":
    return (true, baseUrl, parts[4],
        if parts.len > 5: parts[5 .. ^1].join("/") else: "")
  if parts.len >= 5 and parts[2] == "src" and parts[3] in ["branch", "tag", "commit"]:
    return (true, baseUrl, parts[4],
        if parts.len > 5: parts[5 .. ^1].join("/") else: "")

proc isOwnerRepoShorthand(word: string): bool =
  let base = if '@' in word: word.split('@', 1)[0] else: word
  let parts = base.split('/')
  if parts.len != 2: return false
  for p in parts:
    if p.len == 0 or p.startsWith(".") or p.startsWith("~"): return false
    for c in p:
      if c notin {'A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'}: return false
  true

proc splitRefSuffix(remote: string): tuple[url, gitRef: string] =
  let at = remote.rfind('@')
  let sep = max(remote.rfind('/'), remote.rfind(':'))
  if at > sep and at + 1 < remote.len:
    return (remote[0 ..< at], remote[at + 1 .. ^1])
  (remote, "")

proc parseSkillSource*(raw: string; refOverride = "";
    pathOverride = ""): SkillSource =
  let word = raw.strip()
  if word.len == 0:
    raise newException(SkillInstallError, "source is required")
  let expanded = expandTilde(word)
  if dirExists(expanded) or word.startsWith("./") or word.startsWith("../") or
      word.startsWith("/") or word.startsWith("~/"):
    if not dirExists(expanded):
      raise newException(SkillInstallError, "directory does not exist: " & word)
    let abs = absolutePath(expanded)
    return SkillSource(
      kind: sskPath,
      path: abs,
      subpath: pathOverride.strip(chars = {'/'}),
      repoName: sanitizeSkillName(extractFilename(abs.strip(chars = {'/'},
          leading = false))),
    )
  let tree = parseWebTreeUrl(word)
  if tree.matched:
    return SkillSource(
      kind: sskGit,
      url: tree.url,
      gitRef: if refOverride.len > 0: refOverride else: tree.gitRef,
      subpath: if pathOverride.len > 0: pathOverride.strip(chars = {
          '/'}) else: tree.subpath,
      repoName: repoNameFromUrl(tree.url),
    )
  var remote = ""
  if word.startsWith("github:"):
    remote = "https://github.com/" & word["github:".len .. ^1]
  elif word.startsWith("https://") or word.startsWith("http://") or
      word.startsWith("git@") or word.startsWith("ssh://") or word.startsWith("file://"):
    remote = word
  elif isOwnerRepoShorthand(word):
    remote = "https://github.com/" & word
  else:
    raise newException(SkillInstallError, word & ": not a directory or recognizable git URL")
  let (urlRaw, parsedRef) = splitRefSuffix(remote)
  let cleanUrl = urlRaw.strip(chars = {'/'}, leading = false)
  SkillSource(
    kind: sskGit,
    url: cleanUrl,
    gitRef: if refOverride.len > 0: refOverride else: parsedRef,
    subpath: pathOverride.strip(chars = {'/'}),
    repoName: repoNameFromUrl(cleanUrl),
  )

proc cloneSkillRepo*(source: SkillSource; destDir: string) =
  if source.kind != sskGit:
    raise newException(SkillInstallError, "cannot clone a local path source")
  removeDir(destDir)
  let envPrefix = "GIT_TERMINAL_PROMPT=0 "
  let qUrl = quoteShell(source.url)
  let qDest = quoteShell(destDir)
  if source.gitRef.len > 0:
    let qRef = quoteShell(source.gitRef)
    let cmd = envPrefix & "git clone --depth 1 --branch " & qRef &
        " --quiet -- " & qUrl & " " & qDest
    let (_, code) = execCmdEx(cmd)
    if code == 0: return
    removeDir(destDir)
    let (cloneOut, cloneCode) = execCmdEx(envPrefix & "git clone --quiet -- " &
        qUrl & " " & qDest)
    if cloneCode != 0:
      raise newException(SkillInstallError, "git clone failed: " &
          cloneOut.strip())
    let (coOut, coCode) = execCmdEx(envPrefix & "git -C " & qDest &
        " checkout --quiet " & qRef)
    if coCode != 0:
      raise newException(SkillInstallError, "git checkout failed: " &
          coOut.strip())
  else:
    let cmd = envPrefix & "git clone --depth 1 --quiet -- " & qUrl & " " & qDest
    let (outText, code) = execCmdEx(cmd)
    if code != 0:
      raise newException(SkillInstallError, "git clone failed: " &
          outText.strip())

proc findSkillDirsUnder(root: string): seq[string] =
  proc walk(current: string; acc: var seq[string]) =
    if fileExists(current / "SKILL.md"):
      acc.add(current); return
    var entries: seq[tuple[kind: PathComponent; path: string]]
    for kind, path in walkDir(current):
      entries.add((kind, path))
    entries.sort(proc (a, b: tuple[kind: PathComponent;
        path: string]): int = cmp(a.path, b.path))
    for (kind, path) in entries:
      if kind == pcDir and extractFilename(path) notin SkipDirs:
        walk(path, acc)
  if dirExists(root):
    walk(root, result)

proc discoverSkills*(repoRoot, repoName: string; subpath = ""): seq[
    DiscoveredSkill] =
  let base = if subpath.len > 0: repoRoot / cleanRelPath(subpath) else: repoRoot
  if not dirExists(base):
    raise newException(SkillInstallError, "subpath does not exist: " & subpath)
  var dirs: seq[string]
  if dirExists(base / "skills"):
    dirs = findSkillDirsUnder(base / "skills")
  if dirs.len == 0:
    for candidate in [".agents/skills", ".claude/skills", ".codex/skills",
        ".config/magi/skills", ".magi/skills"]:
      if dirExists(base / candidate):
        dirs.add(findSkillDirsUnder(base / candidate))
  if dirs.len == 0 and fileExists(base / "SKILL.md"):
    dirs = @[base]
  if dirs.len == 0:
    dirs = findSkillDirsUnder(base)

  let fallbackName =
    if subpath.len > 0: sanitizeSkillName(extractFilename(base.strip(chars = {
        '/'}, leading = false)))
    else: repoName
  var used = initHashSet[string]()
  for d in dirs:
    let rel = relativePath(d, base, '/')
    let relDir = if rel == ".": "" else: rel
    let spec = loadSkillSpec(d)
    let baseName =
      if relDir.len > 0: sanitizeSkillName(extractFilename(d))
      elif spec.name.len > 0: sanitizeSkillName(spec.name)
      else: sanitizeSkillName(fallbackName)
    var candidate = baseName
    var suffix = 2
    while candidate in used:
      candidate = baseName & "-" & $suffix
      inc suffix
    used.incl(candidate)
    result.add(DiscoveredSkill(name: candidate, relDir: relDir, fullDir: d,
        description: spec.description, files: collectFiles(d)))

proc writeSkillFromSelection*(sk: SelectedSkill; source: SkillSource;
    repoDir: string; root = "") =
  let dst = skillsDir(root) / sk.name
  if dirExists(dst): removeDir(dst)
  createDir(dst)
  for rel in sk.relFiles:
    let clean = cleanRelPath(rel)
    let srcFile = sk.baseDir / clean
    if fileExists(srcFile):
      let dstFile = dst / clean
      createDir(parentDir(dstFile))
      copyFileWithPermissions(srcFile, dstFile)
  if source.kind == sskGit:
    let relSub = relativePath(sk.baseDir, repoDir, '/')
    let origin = %*{
      "url": source.url,
      "ref": source.gitRef,
      "subpath": (if relSub == ".": "" else: relSub),
      "files": sk.relFiles,
    }
    atomicWriteFile(dst / ".temp-origin.json", origin.pretty() & "\n")

proc updateInstalledSkills*(names: seq[string] = @[]; root = ""): tuple[
    updated, skipped: int; details: seq[string]] =
  let base = skillsDir(root)
  let targets =
    if names.len > 0: names
    else:
      var all: seq[string]
      for s in listSkills(root): all.add(s.name)
      all
  for name in targets:
    let origin = readSkillOrigin(base / name)
    if not origin.found or origin.url.len == 0:
      inc result.skipped
      continue
    let src = SkillSource(
      kind: sskGit,
      url: origin.url,
      gitRef: origin.gitRef,
      subpath: origin.subpath,
      repoName: name,
    )
    let tmp = getTempDir() / ("temp-skill-upd-" & $getCurrentProcessId() & "-" & name)
    defer:
      if dirExists(tmp): removeDir(tmp)
    cloneSkillRepo(src, tmp)
    let srcBase = if src.subpath.len > 0: tmp / cleanRelPath(
        src.subpath) else: tmp
    var relFiles: seq[string]
    if origin.files.len > 0:
      for f in origin.files:
        if fileExists(srcBase / f):
          relFiles.add(f)
    if relFiles.len == 0:
      for f in collectFiles(srcBase):
        relFiles.add(f.relPath)
    writeSkillFromSelection(SelectedSkill(name: name, baseDir: srcBase,
        relFiles: relFiles), src, tmp, root)
    inc result.updated
    result.details.add(name)

proc exportSkillArchive*(skillName, outPath: string; root = ""): tuple[
    archivePath: string; fileCount: int; validation: SkillValidation] =
  if not validName(skillName):
    raise newException(ValueError, "Invalid skill name: " & skillName)
  let base = skillsDir(root)
  let dir = base / skillName
  if not dirExists(dir):
    raise newException(ValueError, "Skill '" & skillName & "' not found")
  let dest =
    if outPath.strip().len > 0: absolutePath(expandTilde(outPath.strip()))
    else: getCurrentDir() / (skillName & ".skill")
  createDir(parentDir(dest))
  let cmd = "tar -czf " & quoteShell(dest) & " -C " & quoteShell(base) &
      " --exclude=.temp-origin.json --exclude=.desk-origin.json -- " &
      quoteShell(skillName)
  let (outText, code) = execCmdEx(cmd)
  if code != 0:
    raise newException(IOError, "tar export failed: " & outText.strip())
  (dest, collectFiles(dir).len, validateSkill(dir))

proc importSkillArchive*(archivePath: string; nameOverride = ""; force = false;
    root = ""): seq[tuple[name: string; fileCount: int;
    validation: SkillValidation]] =
  let src = absolutePath(expandTilde(archivePath.strip()))
  if not fileExists(src):
    raise newException(ValueError, "Archive not found: " & archivePath)
  let tmpDir = getTempDir() / ("temp-skill-import-" & $getCurrentProcessId())
  if dirExists(tmpDir): removeDir(tmpDir)
  createDir(tmpDir)
  defer:
    if dirExists(tmpDir): removeDir(tmpDir)
  let (outText, code) = execCmdEx("tar -xzf " & quoteShell(src) & " -C " &
      quoteShell(tmpDir))
  if code != 0:
    raise newException(IOError, "tar extract failed: " & outText.strip())
  let fallback = sanitizeSkillName(splitFile(src).name)
  var discovered = discoverSkills(tmpDir, fallback)
  if discovered.len == 0:
    raise newException(ValueError, "No SKILL.md found in archive: " & archivePath)
  if nameOverride.len > 0:
    if discovered.len != 1:
      raise newException(ValueError, "--name requires an archive containing a single skill")
    discovered[0].name = sanitizeSkillName(nameOverride)
  let dstBase = skillsDir(root)
  let pathSrc = SkillSource(kind: sskPath, path: tmpDir, repoName: fallback)
  for sk in discovered:
    if dirExists(dstBase / sk.name) and not force:
      raise newException(ValueError, "Skill '" & sk.name &
          "' already exists (pass --force to overwrite)")
    var rels: seq[string]
    for f in sk.files: rels.add(f.relPath)
    writeSkillFromSelection(SelectedSkill(name: sk.name, baseDir: sk.fullDir,
        relFiles: rels), pathSrc, tmpDir, root)
    result.add((sk.name, rels.len, validateSkill(dstBase / sk.name)))
