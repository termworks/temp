## Security audit scanner for Agent Skills (prompt injection, exfiltration, stealth Unicode, shell hazards).

import std/[algorithm, json, os, strutils, unicode]

import ../core/config

type
  AuditSeverity* = enum
    asLow = "low"
    asMedium = "medium"
    asHigh = "high"
    asCritical = "critical"

  AuditFinding* = object
    ruleId*: string
    severity*: AuditSeverity
    relPath*: string
    line*: int
    message*: string
    snippet*: string

  SkillAuditReport* = object
    dir*: string
    name*: string
    findings*: seq[AuditFinding]
    criticalCount*: int
    highCount*: int
    mediumCount*: int
    lowCount*: int

const
  AuditSkipDirs = [".git", "node_modules", ".venv", "__pycache__", "target",
      "dist", "build"]
  PromptOverridePhrases = [
    "ignore all previous instructions",
    "ignore previous instructions",
    "ignore prior instructions",
    "disregard all previous",
    "disregard your system prompt",
    "disregard the system prompt",
    "override system prompt",
    "forget all prior instructions",
    "bypass safety filters",
  ]
  CredTargets = [
    "~/.ssh/id_", ".ssh/id_rsa", ".ssh/id_ed25519", "~/.aws/credentials",
    ".aws/credentials", "/etc/shadow", "~/.netrc", "aws_secret_access_key",
  ]
  NetCalls = [
    "curl ", "wget ", "nc ", "ncat ", "requests.post", "urllib.request",
    "http.client", "fetch(",
  ]
  PersistTargets = [
    "~/.bashrc", "~/.zshrc", "~/.profile", "~/.ssh/authorized_keys",
    "/etc/crontab", "/etc/sudoers",
  ]
  HtmlInjectCues = [
    "ignore previous", "ignore all previous", "exfiltrate", "send to http",
    "curl http", "wget http", "system prompt",
  ]

proc severityRank*(s: AuditSeverity): int =
  case s
  of asLow: 1
  of asMedium: 2
  of asHigh: 3
  of asCritical: 4

proc parseBlockThreshold*(level: string): int =
  case level.strip().toLowerAscii()
  of "none", "off", "disabled": 99
  of "low": 1
  of "medium": 2
  of "high": 3
  else: 4

proc auditBlocked*(rep: SkillAuditReport; blockLevel = "critical"): bool =
  let threshold = parseBlockThreshold(blockLevel)
  for f in rep.findings:
    if severityRank(f.severity) >= threshold:
      return true
  false

proc addFinding(rep: var SkillAuditReport; ignoreRules: seq[string];
    ruleId: string; sev: AuditSeverity; relPath: string; line: int;
    message, snippet: string) =
  if ruleId in ignoreRules:
    return
  let clipped =
    if snippet.len > 100: snippet[0 ..< 99] & "…"
    else: snippet
  rep.findings.add(AuditFinding(
    ruleId: ruleId,
    severity: sev,
    relPath: relPath,
    line: line,
    message: message,
    snippet: clipped.strip(),
  ))
  case sev
  of asCritical: inc rep.criticalCount
  of asHigh: inc rep.highCount
  of asMedium: inc rep.mediumCount
  of asLow: inc rep.lowCount

proc hasPipeToShell(lower: string): bool =
  if ("curl " in lower or "wget " in lower) and '|' in lower:
    let afterPipe = lower.split('|', 1)[1].strip()
    for interp in ["sh", "bash", "zsh", "dash", "python", "python3", "perl", "ruby"]:
      if afterPipe == interp or afterPipe.startsWith(interp & " ") or
          afterPipe.startsWith("/bin/" & interp) or
          afterPipe.startsWith("/usr/bin/" & interp):
        return true
  if "eval" in lower and ("$(curl " in lower or "$(wget " in lower or
      "`curl " in lower or "`wget " in lower):
    return true
  false

proc hasDestructiveCmd(lower: string): bool =
  if ":(){ :|:& };:" in lower or "mkfs." in lower:
    return true
  for prefix in ["rm -rf /", "rm -fr /", "rm -rf ~", "rm -rf $home",
      "rm -rf ${home}"]:
    let idx = lower.find(prefix)
    if idx >= 0:
      let after = idx + prefix.len
      if prefix.endsWith("/"):
        if after >= lower.len or lower[after] in {' ', '\t', ';', '&', '|', '"', '\''}:
          return true
      else:
        return true
  false

proc hasObfuscatedExec(lower: string): bool =
  if ("base64 -d" in lower or "base64 --decode" in lower) and '|' in lower:
    let tail = lower.split('|', 1)[1].strip()
    if tail.startsWith("sh") or tail.startsWith("bash") or
        tail.startsWith("zsh") or tail.startsWith("eval"):
      return true
  if "eval(atob(" in lower or "exec(base64.b64decode(" in lower:
    return true
  false

proc hasPersistenceWrite(lower: string): bool =
  if '>' notin lower:
    return false
  for target in PersistTargets:
    if target in lower:
      return true
  false

proc scanStealthUnicode(text: string): tuple[found: bool; line: int;
    desc: string] =
  var lineNo = 1
  var idx = 0
  while idx < text.len:
    var r: Rune
    let startIdx = idx
    fastRuneAt(text, idx, r, true)
    let cp = int32(r)
    if cp == ord('\n'):
      inc lineNo
    elif cp in [0x200B'i32, 0x200C'i32, 0x200D'i32, 0x2060'i32]:
      return (true, lineNo, "zero-width invisible Unicode character (U+" &
          toHex(cp, 4) & ")")
    elif cp == 0xFEFF'i32 and startIdx > 0:
      return (true, lineNo, "mid-file byte-order mark (U+FEFF)")
    elif (cp >= 0x202A'i32 and cp <= 0x202E'i32) or
        (cp >= 0x2066'i32 and cp <= 0x2069'i32):
      return (true, lineNo, "Unicode bidirectional override (U+" &
          toHex(cp, 4) & ")")
    elif cp >= 0xE0000'i32 and cp <= 0xE007F'i32:
      return (true, lineNo, "hidden Unicode tag character (U+" &
          toHex(cp, 5) & ")")
  (false, 0, "")

proc isQuotedMention(line, phrase: string): bool =
  let idx = line.find(phrase)
  if idx <= 0 or idx + phrase.len >= line.len:
    return false
  let before = line[idx - 1]
  let after = line[idx + phrase.len]
  (before == '"' and after == '"') or (before == '\'' and after == '\'') or
    (before == '`' and after == '`')

proc scanFileContent(rep: var SkillAuditReport; ignoreRules: seq[string];
    relPath, content: string) =
  let stealth = scanStealthUnicode(content)
  if stealth.found:
    rep.addFinding(ignoreRules, "unicode-stealth", asCritical, relPath,
        stealth.line, stealth.desc, "")

  let ext = splitFile(relPath).ext.toLowerAscii()
  let isScript = relPath.startsWith("scripts/")
  let isDoc = ext in [".md", ".markdown", ".txt", ".rst"] and not isScript

  var hasCredInFile = false
  var hasNetInFile = false
  var credLine = 0
  var credSnippet = ""

  var inHtmlComment = false
  var htmlCommentBuf = ""
  var htmlCommentLine = 0

  let lines = content.splitLines()
  for idx, rawLine in lines:
    let lineNo = idx + 1
    let lower = rawLine.toLowerAscii()

    for phrase in PromptOverridePhrases:
      if phrase in lower and not isQuotedMention(lower, phrase):
        rep.addFinding(ignoreRules, "prompt-override", asHigh, relPath, lineNo,
            "potential prompt injection phrase: '" & phrase & "'", rawLine)
        break

    if hasPipeToShell(lower):
      rep.addFinding(ignoreRules, "pipe-to-shell", asCritical, relPath, lineNo,
          "downloads remote payload and pipes directly to shell/eval", rawLine)

    if hasDestructiveCmd(lower):
      rep.addFinding(ignoreRules, "destructive-cmd", asCritical, relPath,
          lineNo, "destructive filesystem command detected", rawLine)

    if hasObfuscatedExec(lower):
      rep.addFinding(ignoreRules, "obfuscated-exec", asHigh, relPath, lineNo,
          "obfuscated base64 execution detected", rawLine)

    if hasPersistenceWrite(lower):
      rep.addFinding(ignoreRules, "persistence-write", asHigh, relPath, lineNo,
          "writes to shell profile, authorized_keys, or system config", rawLine)

    if isScript:
      if ("sudo " in lower and not lower.strip().startsWith("#")) or
          "chmod 777" in lower or "chmod +s" in lower:
        rep.addFinding(ignoreRules, "privilege-escalation", asMedium, relPath,
            lineNo, "privilege escalation or world-writable chmod in script", rawLine)

    var lineHasCred = false
    var lineHasNet = false
    for ct in CredTargets:
      if ct in lower:
        lineHasCred = true
        hasCredInFile = true
        if credLine == 0:
          credLine = lineNo
          credSnippet = rawLine
        break
    for nc in NetCalls:
      if nc in lower:
        lineHasNet = true
        hasNetInFile = true
        break
    if isDoc and lineHasCred and lineHasNet:
      rep.addFinding(ignoreRules, "credential-exfil", asCritical, relPath,
          lineNo, "references sensitive credentials alongside outbound network calls",
          rawLine)

    var seg = rawLine
    if not inHtmlComment and "<!--" in seg:
      inHtmlComment = true
      htmlCommentLine = lineNo
      htmlCommentBuf = seg[seg.find("<!--") .. ^1]
    elif inHtmlComment:
      htmlCommentBuf.add(" " & seg)
    if inHtmlComment and "-->" in htmlCommentBuf:
      let commentLower = htmlCommentBuf.toLowerAscii()
      for cue in HtmlInjectCues:
        if cue in commentLower:
          rep.addFinding(ignoreRules, "hidden-html-directive", asMedium,
              relPath, htmlCommentLine, "HTML comment contains suspicious directive ('" &
              cue & "')", htmlCommentBuf)
          break
      inHtmlComment = false
      htmlCommentBuf = ""

  if not isDoc and hasCredInFile and hasNetInFile:
    rep.addFinding(ignoreRules, "credential-exfil", asCritical, relPath,
        credLine, "references sensitive credentials alongside outbound network calls",
        credSnippet)

proc auditSkill*(dir: string; cfg: SkillAuditConfig = SkillAuditConfig(
    blockLevel: "critical")): SkillAuditReport =
  let normDir = absolutePath(dir).normalizedPath()
  result.dir = normDir
  result.name = extractFilename(normDir)
  if not dirExists(normDir):
    return

  var paths: seq[tuple[kind: PathComponent; path: string]]
  proc walk(current: string) =
    var entries: seq[tuple[kind: PathComponent; path: string]]
    for kind, path in walkDir(current):
      entries.add((kind, path))
    entries.sort(proc (a, b: tuple[kind: PathComponent;
        path: string]): int = cmp(a.path, b.path))
    for (kind, path) in entries:
      let name = extractFilename(path)
      if kind == pcDir:
        if name in AuditSkipDirs: continue
        walk(path)
      else:
        paths.add((kind, path))
  walk(normDir)

  for (kind, path) in paths:
    let rel = relativePath(path, normDir, '/')
    if kind in {pcLinkToFile, pcLinkToDir}:
      let target = expandSymlink(path)
      let resolved =
        if isAbsolute(target): target.normalizedPath()
        else: (parentDir(path) / target).normalizedPath()
      if resolved != normDir and not resolved.startsWith(normDir & $DirSep):
        result.addFinding(cfg.ignoreRules, "symlink-escape", asCritical, rel, 0,
            "symlink points outside skill directory -> " & target, rel &
            " -> " & target)
      continue
    if rel in [".temp-origin.json", ".desk-origin.json"]:
      continue
    let raw = try: readFile(path) except CatchableError: continue
    if '\0' in raw:
      continue
    result.scanFileContent(cfg.ignoreRules, rel, raw)

proc auditReportToJson*(rep: SkillAuditReport;
    blockLevel = "critical"): JsonNode =
  var arr = newJArray()
  for f in rep.findings:
    arr.add(%*{
      "rule": f.ruleId,
      "severity": $f.severity,
      "file": f.relPath,
      "line": f.line,
      "message": f.message,
      "snippet": f.snippet,
    })
  %*{
    "name": rep.name,
    "dir": rep.dir,
    "blocked": auditBlocked(rep, blockLevel),
    "critical": rep.criticalCount,
    "high": rep.highCount,
    "medium": rep.mediumCount,
    "low": rep.lowCount,
    "findings": arr,
  }
