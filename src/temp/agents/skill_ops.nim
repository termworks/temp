## Target diff, collect, upstream drift check, skill hubs, and store backup/restore.

import std/[algorithm, json, os, osproc, sets, strutils, tables, times]

import ../core/config
import ../core/fs
import ../core/paths
import ./audit
import ./skills
import ./tools

type
  SkillDiffKind* = enum
    sdkMissing = "missing"
    sdkOutdated = "outdated"
    sdkShadowed = "shadowed"
    sdkUnmanaged = "unmanaged"
    sdkStale = "stale"

  SkillDiffEntry* = object
    target*: string
    mode*: SkillSyncMode
    skill*: string
    kind*: SkillDiffKind
    detail*: string

  CollectReport* = object
    collected*: seq[string]
    skipped*: seq[string]
    blocked*: seq[string]

  SkillCheckStatus* = enum
    scsUpToDate = "up-to-date"
    scsUpstreamAhead = "upstream-ahead"
    scsLocalModified = "local-modified"
    scsBothDiverged = "diverged"
    scsLocalOnly = "local-only"
    scsError = "error"

  SkillCheckResult* = object
    name*: string
    status*: SkillCheckStatus
    localCommit*: string
    remoteCommit*: string
    localChanged*: seq[string]
    diffText*: string
    detail*: string

  HubSkillHit* = object
    hub*: string
    name*: string
    relDir*: string
    description*: string
    fileCount*: int

# --- Target diff --------------------------------------------------------------

proc managedCopyMatches(srcDir, dstDir: string): bool =
  let marker = dstDir / ".temp-managed.json"
  if not fileExists(marker):
    return false
  let oldNode = try: parseFile(marker) except CatchableError: return false
  if oldNode{"source"}.getStr().normalizedPath() != srcDir.normalizedPath():
    return false
  let oldHashes = oldNode{"hashes"}
  if oldHashes == nil or oldHashes.kind != JObject:
    return false
  let srcFiles = collectFiles(srcDir)
  let dstFiles = collectFiles(dstDir)
  if srcFiles.len != dstFiles.len:
    return false
  for f in srcFiles:
    let want = sha1Hex(readFile(f.fullPath))
    let dstFile = dstDir / f.relPath
    if not fileExists(dstFile) or sha1Hex(readFile(dstFile)) != want:
      return false
  true

proc diffSkills*(root = ""; skillsBaseOverride = "";
    targetsOverride: seq[SkillTargetSpec] = @[]): seq[SkillDiffEntry] =
  let base = (if skillsBaseOverride.len > 0: skillsBaseOverride else: skillsDir(
      root)).normalizedPath()
  let entries = findStoreSkills(base)
  let targets = if targetsOverride.len >
      0: targetsOverride else: skillTargetSpecs()

  for spec in targets:
    let target = spec.path.normalizedPath()
    if target == base:
      continue
    var accepted = initTable[string, StoreSkillEntry]()
    for e in entries:
      if targetAcceptsSkill(spec, e.name, e.relDir):
        accepted[e.name] = e

    var seen = initHashSet[string]()
    if dirExists(target):
      var items: seq[tuple[kind: PathComponent; path: string]]
      for kind, path in walkDir(target):
        items.add((kind, path))
      items.sort(proc (a, b: tuple[kind: PathComponent; path: string]): int =
        cmp(a.path, b.path))
      for (kind, path) in items:
        let name = extractFilename(path)
        if name.startsWith("."): continue
        seen.incl(name)
        if kind in {pcLinkToDir, pcLinkToFile}:
          let dest = expandSymlink(path).normalizedPath()
          if name notin accepted:
            if dest.startsWith(base & $DirSep):
              result.add(SkillDiffEntry(target: target, mode: spec.mode,
                  skill: name, kind: sdkStale,
                  detail: "symlink to removed/excluded skill"))
          elif spec.mode == ssmCopy:
            result.add(SkillDiffEntry(target: target, mode: spec.mode,
                skill: name, kind: sdkOutdated,
                detail: "symlink exists where copy mode is configured"))
          elif dest != accepted[name].fullDir.normalizedPath():
            result.add(SkillDiffEntry(target: target, mode: spec.mode,
                skill: name, kind: sdkOutdated,
                detail: "symlink points to " & dest))
        elif kind == pcDir:
          let marker = path / ".temp-managed.json"
          if fileExists(marker):
            let src = try: parseFile(marker){"source"}.getStr().normalizedPath()
              except CatchableError: ""
            if name notin accepted:
              if src.startsWith(base & $DirSep):
                result.add(SkillDiffEntry(target: target, mode: spec.mode,
                    skill: name, kind: sdkStale,
                    detail: "managed copy of removed/excluded skill"))
            elif spec.mode == ssmSymlink:
              result.add(SkillDiffEntry(target: target, mode: spec.mode,
                  skill: name, kind: sdkOutdated,
                  detail: "managed copy exists where symlink mode is configured"))
            elif not managedCopyMatches(accepted[name].fullDir, path):
              result.add(SkillDiffEntry(target: target, mode: spec.mode,
                  skill: name, kind: sdkOutdated,
                  detail: "copied files differ from store"))
          elif name in accepted:
            result.add(SkillDiffEntry(target: target, mode: spec.mode,
                skill: name, kind: sdkShadowed,
                detail: "real directory shadows store skill (use `collect`)"))
          elif fileExists(path / "SKILL.md"):
            result.add(SkillDiffEntry(target: target, mode: spec.mode,
                skill: name, kind: sdkUnmanaged,
                detail: "unmanaged skill in target (use `temp skill collect`)"))

    var names: seq[string]
    for name in accepted.keys:
      names.add(name)
    names.sort()
    for name in names:
      if name notin seen:
        result.add(SkillDiffEntry(target: target, mode: spec.mode, skill: name,
            kind: sdkMissing, detail: "not yet synced to target"))

# --- Collect unmanaged target skills into store -------------------------------

proc collectSkills*(dryRun = false; force = false; targetFilter = "";
    skipAudit = false; root = ""; skillsBaseOverride = "";
    targetsOverride: seq[SkillTargetSpec] = @[]): CollectReport =
  let base = (if skillsBaseOverride.len > 0: skillsBaseOverride else: skillsDir(
      root)).normalizedPath()
  let targets = if targetsOverride.len >
      0: targetsOverride else: skillTargetSpecs()
  let auditCfg = appConfig().skillAudit
  if not dryRun:
    createDir(base)

  let filterNorm = if targetFilter.len > 0: expandTilde(
      targetFilter).normalizedPath() else: ""
  var processed = initHashSet[string]()

  for spec in targets:
    let target = spec.path.normalizedPath()
    if target == base or not dirExists(target):
      continue
    if filterNorm.len > 0 and target != filterNorm and
        extractFilename(parentDir(target)).strip(chars = {'.'}) != targetFilter:
      continue
    var dirs: seq[string]
    for kind, path in walkDir(target):
      let name = extractFilename(path)
      if kind == pcDir and not name.startsWith(".") and
          not fileExists(path / ".temp-managed.json") and
          fileExists(path / "SKILL.md"):
        dirs.add(path)
    dirs.sort()

    for path in dirs:
      let rawName = extractFilename(path)
      let cleanName = sanitizeSkillName(rawName)
      if cleanName in processed:
        continue
      let dst = base / cleanName
      if dirExists(dst) and not force:
        result.skipped.add(cleanName & " (already in store: " & path & ")")
        continue
      if not skipAudit:
        let aud = auditSkill(path, auditCfg)
        if auditBlocked(aud, auditCfg.blockLevel):
          result.blocked.add(cleanName & " (" & $aud.criticalCount & " critical)")
          continue
      processed.incl(cleanName)
      result.collected.add(cleanName & " <- " & path)
      if not dryRun:
        if dirExists(dst):
          removeDir(dst)
        createDir(dst)
        for f in collectFiles(path):
          let outFile = dst / f.relPath
          createDir(parentDir(outFile))
          copyFileWithPermissions(f.fullPath, outFile)
        removeDir(path)
        if spec.mode == ssmSymlink:
          createSymlink(dst, path)
  if not dryRun and result.collected.len > 0:
    discard linkSkills(root, skillsBaseOverride = base,
        targetsOverride = targets)

# --- Upstream & local drift check ---------------------------------------------

proc remoteHeadCommit(url, gitRef: string): tuple[ok: bool; commit, err: string] =
  let refArg = if gitRef.len > 0: gitRef else: "HEAD"
  let cmd = "GIT_TERMINAL_PROMPT=0 git ls-remote -- " & quoteShell(url) &
      " " & quoteShell(refArg)
  let (outText, code) = execCmdEx(cmd)
  if code != 0:
    return (false, "", outText.strip())
  for line in outText.splitLines():
    let parts = line.splitWhitespace()
    if parts.len >= 1 and parts[0].len >= 7:
      return (true, parts[0], "")
  (false, "", "ref not found: " & refArg)

proc localModifiedFiles(dir: string; origin: SkillOrigin): seq[string] =
  if origin.hashes.len == 0:
    return @[]
  var seen = initHashSet[string]()
  for f in collectFiles(dir):
    seen.incl(f.relPath)
    let cur = sha1Hex(readFile(f.fullPath))
    if not origin.hashes.hasKey(f.relPath):
      result.add("+ " & f.relPath)
    elif origin.hashes[f.relPath] != cur:
      result.add("~ " & f.relPath)
  for k in origin.hashes.keys:
    if k notin seen:
      result.add("- " & k)
  result.sort()

proc shortSha(sha: string): string =
  if sha.len > 8: sha[0 ..< 8] else: sha

proc checkInstalledSkills*(names: seq[string] = @[]; offline = false;
    showDiff = false; root = ""; skillsBaseOverride = ""): seq[
        SkillCheckResult] =
  let base = if skillsBaseOverride.len > 0: skillsBaseOverride else: skillsDir(root)
  let targetNames =
    if names.len > 0: names
    else:
      var all: seq[string]
      for e in findStoreSkills(base): all.add(e.name)
      all

  for name in targetNames:
    let dir = resolveStoreSkillDir(name, base)
    if not dirExists(dir):
      result.add(SkillCheckResult(name: name, status: scsError,
          detail: "skill not found"))
      continue
    let origin = readSkillOrigin(dir)
    if not origin.found or origin.url.len == 0:
      result.add(SkillCheckResult(name: name, status: scsLocalOnly,
          detail: "local skill (no git origin)"))
      continue

    let modified = localModifiedFiles(dir, origin)
    var remoteSha = ""
    var remoteErr = ""
    if not offline:
      let r = remoteHeadCommit(origin.url, origin.gitRef)
      if r.ok:
        remoteSha = r.commit
      else:
        remoteErr = r.err

    let ahead = remoteSha.len > 0 and origin.commit.len > 0 and
        remoteSha != origin.commit
    var status = scsUpToDate
    var detail = ""
    if remoteErr.len > 0 and modified.len == 0:
      status = scsError
      detail = remoteErr
    elif ahead and modified.len > 0:
      status = scsBothDiverged
      detail = shortSha(origin.commit) & " -> " & shortSha(remoteSha) &
          " & " & $modified.len & " local edit(s)"
    elif ahead:
      status = scsUpstreamAhead
      detail = shortSha(origin.commit) & " -> " & shortSha(remoteSha)
    elif modified.len > 0:
      status = scsLocalModified
      detail = $modified.len & " local file(s) changed"
    else:
      detail = if origin.commit.len > 0: "at " & shortSha(
          origin.commit) else: "up to date"

    var diffOut = ""
    if showDiff and not offline and (ahead or modified.len > 0):
      let tmp = getTempDir() / ("temp-skill-diff-" & $getCurrentProcessId() &
          "-" & name)
      defer:
        if dirExists(tmp): removeDir(tmp)
      try:
        let src = SkillSource(kind: sskGit, url: origin.url,
            gitRef: origin.gitRef, subpath: origin.subpath, repoName: name)
        cloneSkillRepo(src, tmp)
        let upstreamDir = if origin.subpath.len > 0: tmp / cleanRelPath(
            origin.subpath) else: tmp
        let (dOut, _) = execCmdEx("diff -ru -x .git -x .temp-origin.json -x .desk-origin.json -- " &
            quoteShell(upstreamDir) & " " & quoteShell(dir))
        diffOut = dOut.strip()
      except CatchableError as e:
        diffOut = "(diff failed: " & e.msg & ")"

    result.add(SkillCheckResult(
      name: name,
      status: status,
      localCommit: origin.commit,
      remoteCommit: remoteSha,
      localChanged: modified,
      diffText: diffOut,
      detail: detail,
    ))

# --- Skill hubs search --------------------------------------------------------

proc searchSkillHubs*(query: string; extraHubs: seq[string] = @[];
    refresh = false; root = ""): seq[HubSkillHit] =
  var hubs: seq[string]
  for h in appConfig().skillHubs:
    if h.len > 0 and h notin hubs: hubs.add(h)
  for h in extraHubs:
    if h.len > 0 and h notin hubs: hubs.add(h)
  if hubs.len == 0:
    return

  let cacheRoot = localStateDir(root) / "hubs"
  createDir(cacheRoot)
  let needle = query.strip().toLowerAscii()

  for hub in hubs:
    let src = parseSkillSource(hub)
    var repoDir = ""
    if src.kind == sskPath:
      repoDir = src.path
    else:
      let key = sha1Hex(src.url & "@" & src.gitRef)[0 ..< 12]
      repoDir = cacheRoot / key
      if not dirExists(repoDir):
        cloneSkillRepo(src, repoDir)
      elif refresh:
        discard runGit(repoDir, ["pull", "--ff-only", "--quiet"])

    let found = discoverSkills(repoDir, src.repoName, src.subpath)
    for sk in found:
      let hay = (sk.name & " " & sk.description & " " & sk.relDir).toLowerAscii()
      if needle.len == 0 or needle in hay:
        result.add(HubSkillHit(
          hub: hub,
          name: sk.name,
          relDir: sk.relDir,
          description: sk.description,
          fileCount: sk.files.len,
        ))

# --- Store backup & restore ---------------------------------------------------

proc backupsDir*(root = ""): string =
  localStateDir(root) / "backups"

proc listBackups*(root = ""): seq[tuple[name, path: string; size: int64]] =
  let dir = backupsDir(root)
  if not dirExists(dir):
    return
  var names: seq[string]
  for kind, path in walkDir(dir):
    if kind == pcFile and (path.endsWith(".tar.gz") or path.endsWith(".tgz")):
      names.add(extractFilename(path))
  names.sort(SortOrder.Descending)
  for name in names:
    let p = dir / name
    result.add((name, p, getFileSize(p)))

proc backupStore*(outPath = ""; root = ""): tuple[archivePath: string;
    size: int64; entries: seq[string]] =
  let base = ensureStoreLayout(root)
  let stamp = getTime().utc.format("yyyyMMdd-HHmmss")
  let dest =
    if outPath.strip().len > 0: absolutePath(expandTilde(outPath.strip()))
    else: backupsDir(base) / ("temp-backup-" & stamp & ".tar.gz")
  createDir(parentDir(dest))

  var includeItems: seq[string]
  for item in ["temp.toml", "templates", "agents", "skills", "rules"]:
    if fileExists(base / item) or dirExists(base / item):
      includeItems.add(item)
  if includeItems.len == 0:
    raise newException(ValueError, "Store is empty: " & base)

  var cmdParts = @["tar", "-czf", dest, "-C", base, "--"] & includeItems
  let (outText, code) = execCmdEx(quoteShellCommand(cmdParts))
  if code != 0:
    raise newException(IOError, "backup failed: " & outText.strip())
  (dest, getFileSize(dest), includeItems)

proc restoreStore*(archivePath: string; force = false; root = ""): seq[string] =
  let src = absolutePath(expandTilde(archivePath.strip()))
  if not fileExists(src):
    raise newException(ValueError, "Backup archive not found: " & archivePath)

  let (listOut, listCode) = execCmdEx("tar -tzf " & quoteShell(src))
  if listCode != 0:
    raise newException(IOError, "invalid backup archive: " & listOut.strip())
  for raw in listOut.splitLines():
    let entry = raw.strip()
    if entry.len == 0: continue
    if entry.startsWith("/") or entry.startsWith("\\"):
      raise newException(ValueError, "archive contains absolute path: " & entry)
    for seg in entry.replace('\\', '/').split('/'):
      if seg == "..":
        raise newException(ValueError, "archive contains path traversal: " & entry)

  let base = ensureStoreLayout(root)
  let tmpDir = getTempDir() / ("temp-restore-" & $getCurrentProcessId())
  if dirExists(tmpDir): removeDir(tmpDir)
  createDir(tmpDir)
  defer:
    if dirExists(tmpDir): removeDir(tmpDir)

  let (extOut, extCode) = execCmdEx("tar -xzf " & quoteShell(src) & " -C " &
      quoteShell(tmpDir))
  if extCode != 0:
    raise newException(IOError, "restore extract failed: " & extOut.strip())

  for item in ["temp.toml", "templates", "agents", "skills", "rules"]:
    let srcItem = tmpDir / item
    let dstItem = base / item
    if fileExists(srcItem):
      if fileExists(dstItem) and not force:
        continue
      copyFile(srcItem, dstItem)
      result.add(item)
    elif dirExists(srcItem):
      if dirExists(dstItem) and force:
        removeDir(dstItem)
        copyDir(srcItem, dstItem)
        result.add(item)
      elif not dirExists(dstItem):
        copyDir(srcItem, dstItem)
        result.add(item)
      else:
        for path in walkDirRec(srcItem, yieldFilter = {pcFile},
            relative = false):
          let rel = relativePath(path, srcItem, '/')
          let outF = dstItem / rel
          if not fileExists(outF):
            createDir(parentDir(outF))
            copyFileWithPermissions(path, outF)
        result.add(item & " (merged)")
