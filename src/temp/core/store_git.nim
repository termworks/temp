## Git-backed store lifecycle: init/clone, status, pull, and push for ~/.local/share/temp.

import std/[algorithm, os, osproc, sets, strutils, times]

import ./paths

type
  StoreGitError* = object of CatchableError

  StoreGitStatus* = object
    root*: string
    isGit*: bool
    remote*: string
    branch*: string
    ahead*: int
    behind*: int
    staged*: seq[string]
    modified*: seq[string]
    untracked*: seq[string]

  StoreInitResult* = object
    root*: string
    remote*: string
    branch*: string
    cloned*: bool
    attached*: bool

  StorePullResult* = object
    root*: string
    remote*: string
    branch*: string
    beforeRev*: string
    afterRev*: string
    changed*: bool
    summary*: string

  StorePushResult* = object
    root*: string
    remote*: string
    branch*: string
    commitMsg*: string
    commitSha*: string
    files*: seq[string]
    dryRun*: bool
    nothingToCommit*: bool
    pushed*: bool

proc runGitStore(dir: string; args: openArray[string]): tuple[output: string;
    code: int] =
  let gitBin = findExe("git")
  if gitBin.len == 0:
    return ("git not found on PATH", 127)
  var cmd = @[gitBin, "-C", dir]
  for a in args:
    cmd.add(a)
  let res = execCmdEx(quoteShellCommand(cmd))
  (res.output, res.exitCode)

proc runGitRaw(args: openArray[string]): tuple[output: string; code: int] =
  let gitBin = findExe("git")
  if gitBin.len == 0:
    return ("git not found on PATH", 127)
  var cmd = @[gitBin]
  for a in args:
    cmd.add(a)
  let res = execCmdEx(quoteShellCommand(cmd))
  (res.output, res.exitCode)

proc isGitRepo*(root = ""): bool =
  let base = if root.len > 0: expandTilde(root) else: dataRoot()
  dirExists(base / ".git") or fileExists(base / ".git")

proc normalizeStoreRepo*(spec: string): string =
  let raw = spec.strip()
  if raw.len == 0:
    return ""
  if raw.startsWith("file://") or raw.startsWith("http://") or
      raw.startsWith("https://") or raw.startsWith("ssh://") or
      raw.startsWith("git://") or raw.startsWith("git@"):
    return raw
  if raw.startsWith("github:"):
    let slug = raw["github:".len .. ^1].strip(chars = {'/'})
    if slug.endsWith(".git"):
      return "https://github.com/" & slug
    return "https://github.com/" & slug & ".git"
  if raw.startsWith("/") or raw.startsWith("./") or raw.startsWith("../") or
      raw.startsWith("~"):
    return expandTilde(raw).normalizedPath()
  if dirExists(raw):
    return expandFilename(raw)
  let parts = raw.strip(chars = {'/'}).split('/')
  if parts.len == 2 and parts[0].len > 0 and parts[1].len > 0 and
      ' ' notin raw:
    let repo = if parts[1].endsWith(".git"): parts[1] else: parts[1] & ".git"
    return "https://github.com/" & parts[0] & "/" & repo
  raw

proc ensureStoreGitIgnore*(root: string) =
  let gi = root / ".gitignore"
  if not fileExists(gi):
    writeFile(gi, DefaultStoreGitIgnore)
    return
  let cur = readFile(gi)
  if cur.strip() == ".local/":
    writeFile(gi, DefaultStoreGitIgnore)
    return
  var hasLocal = false
  for line in cur.splitLines():
    let s = line.strip()
    if s == ".local/" or s == ".local":
      hasLocal = true
      break
  if not hasLocal:
    let sep = if cur.len > 0 and not cur.endsWith("\n"): "\n" else: ""
    writeFile(gi, cur & sep & ".local/\n")

proc hasUserStoreContent(dir: string): bool =
  if not dirExists(dir):
    return false
  for sub in ["templates", "agents", "skills", "rules"]:
    let p = dir / sub
    if not dirExists(p):
      continue
    for kind, _ in walkDir(p):
      if kind in {pcFile, pcDir, pcLinkToFile, pcLinkToDir}:
        return true
  false

proc currentBranch(dir: string): string =
  let sym = runGitStore(dir, ["symbolic-ref", "--short", "HEAD"])
  if sym.code == 0 and sym.output.strip().len > 0:
    return sym.output.strip()
  let rev = runGitStore(dir, ["rev-parse", "--short", "HEAD"])
  if rev.code == 0 and rev.output.strip().len > 0:
    return rev.output.strip()
  "main"

proc remoteUrl(dir: string): string =
  let res = runGitStore(dir, ["remote", "get-url", "origin"])
  if res.code == 0: res.output.strip() else: ""

proc headRev(dir: string): string =
  let res = runGitStore(dir, ["rev-parse", "HEAD"])
  if res.code == 0: res.output.strip() else: ""

proc aheadBehind(dir: string): tuple[ahead, behind: int] =
  let res = runGitStore(dir, ["rev-list", "--left-right", "--count",
      "@{u}...HEAD"])
  if res.code != 0:
    return (0, 0)
  let parts = res.output.strip().splitWhitespace()
  if parts.len == 2:
    try:
      return (parseInt(parts[1]), parseInt(parts[0]))
    except ValueError:
      discard
  (0, 0)

proc isLocalOnlyPath(rel: string): bool =
  let clean = rel.strip(chars = {'"'}).replace("\\", "/")
  clean == ".local" or clean.startsWith(".local/")

proc storeStatus*(root = ""): StoreGitStatus =
  let base = if root.len > 0: expandTilde(root) else: dataRoot()
  result.root = base
  if not isGitRepo(base):
    return
  result.isGit = true
  result.remote = remoteUrl(base)
  result.branch = currentBranch(base)
  let (ah, bh) = aheadBehind(base)
  result.ahead = ah
  result.behind = bh
  let st = runGitStore(base, ["status", "--porcelain=v1", "-uall"])
  if st.code != 0:
    return
  for line in st.output.splitLines():
    if line.len < 4:
      continue
    let x = line[0]
    let y = line[1]
    var path = line[3 .. ^1].strip()
    let arrow = path.find(" -> ")
    if arrow >= 0:
      path = path[arrow + 4 .. ^1].strip()
    if isLocalOnlyPath(path):
      continue
    if x == '?' and y == '?':
      result.untracked.add(path)
    else:
      if x != ' ' and x != '?':
        result.staged.add(path)
      if y != ' ' and y != '?':
        result.modified.add(path)
  result.staged.sort()
  result.modified.sort()
  result.untracked.sort()

proc dirtyFileList(st: StoreGitStatus): seq[string] =
  var seen = initHashSet[string]()
  for p in st.staged & st.modified & st.untracked:
    if p notin seen:
      seen.incl(p)
      result.add(p)
  result.sort()

proc autoCommitMessage(files: seq[string]): string =
  var scopes: seq[string]
  for f in files:
    let top = f.split('/')[0]
    let sc =
      if top in ["skills", "agents", "templates", "rules"]: top
      else: "store"
    if sc notin scopes:
      scopes.add(sc)
  scopes.sort()
  if scopes.len == 1:
    return "chore(" & scopes[0] & "): sync temp store"
  var msg = "chore(store): update " & scopes.join(", ")
  if msg.len > 50:
    msg = "chore(store): sync temp store"
  msg

proc storeInitFromRepo*(repoSpec: string; branch = ""; root = "";
    force = false): StoreInitResult =
  let base = if root.len > 0: expandTilde(root) else: dataRoot()
  let url = normalizeStoreRepo(repoSpec)
  if url.len == 0:
    raise newException(StoreGitError,
        "No store repository specified (pass --from <repo> or set temp.store.repo)")
  result.root = base
  result.remote = url

  if isGitRepo(base):
    let existing = remoteUrl(base)
    if existing == url:
      result.branch = currentBranch(base)
      ensureStoreGitIgnore(base)
      discard ensureStoreLayout(base)
      return
    if not force:
      raise newException(StoreGitError, "Store at " & base &
          " is already a git repo (origin: " & existing &
          "; pass --force to replace origin)")
    if existing.len > 0:
      let upd = runGitStore(base, ["remote", "set-url", "origin", url])
      if upd.code != 0:
        raise newException(StoreGitError, "git remote set-url failed: " &
            upd.output.strip())
    else:
      let add = runGitStore(base, ["remote", "add", "origin", url])
      if add.code != 0:
        raise newException(StoreGitError, "git remote add failed: " &
            add.output.strip())
    result.branch = currentBranch(base)
    result.attached = true
    ensureStoreGitIgnore(base)
    discard ensureStoreLayout(base)
    return

  if hasUserStoreContent(base):
    if not force:
      raise newException(StoreGitError, "Store at " & base &
          " already contains files (back up with `temp backup` or pass --force to attach remote)")
    let br = if branch.len > 0: branch else: "main"
    let initRes = runGitStore(base, ["init", "-b", br])
    if initRes.code != 0:
      raise newException(StoreGitError, "git init failed: " &
          initRes.output.strip())
    let addRes = runGitStore(base, ["remote", "add", "origin", url])
    if addRes.code != 0:
      raise newException(StoreGitError, "git remote add failed: " &
          addRes.output.strip())
    ensureStoreGitIgnore(base)
    discard ensureStoreLayout(base)
    let fetchRes = runGitStore(base, ["fetch", "origin"])
    if fetchRes.code == 0:
      discard runGitStore(base, ["branch", "--set-upstream-to=origin/" & br, br])
    result.branch = br
    result.attached = true
    return

  let parent = parentDir(base)
  if parent.len > 0:
    createDir(parent)
  let stamp = $getCurrentProcessId() & "-" & $epochTime().int
  let savedLocal = parent / (".temp-local-save-" & stamp)
  var hadLocal = false
  if dirExists(base / ".local"):
    copyDir(base / ".local", savedLocal)
    hadLocal = true
  if dirExists(base):
    removeDir(base)

  var cloneArgs = @["clone"]
  if branch.len > 0:
    cloneArgs.add("-b")
    cloneArgs.add(branch)
  cloneArgs.add(url)
  cloneArgs.add(base)
  let cloneRes = runGitRaw(cloneArgs)
  if cloneRes.code != 0:
    if hadLocal:
      createDir(base)
      copyDir(savedLocal, base / ".local")
      removeDir(savedLocal)
    let errText = cloneRes.output.strip()
    raise newException(StoreGitError, "git clone failed: " & errText)

  if hadLocal:
    copyDir(savedLocal, base / ".local")
    removeDir(savedLocal)
  ensureStoreGitIgnore(base)
  discard ensureStoreLayout(base)
  result.branch = currentBranch(base)
  result.cloned = true

proc storePull*(root = ""; branch = ""): StorePullResult =
  let base = if root.len > 0: expandTilde(root) else: dataRoot()
  if not isGitRepo(base):
    raise newException(StoreGitError, "Store at " & base &
        " is not a git repository (run `temp store init --from <repo>`)")
  result.root = base
  result.remote = remoteUrl(base)
  result.branch = if branch.len > 0: branch else: currentBranch(base)
  result.beforeRev = headRev(base)

  var args = @["pull", "--rebase", "--autostash"]
  if branch.len > 0:
    args.add("origin")
    args.add(branch)
  let res = runGitStore(base, args)
  if res.code != 0:
    let outStr = res.output.strip()
    if outStr.toLowerAscii().contains("no tracking information") or
        outStr.toLowerAscii().contains("no upstream"):
      let retry = runGitStore(base, ["pull", "--rebase", "--autostash",
          "origin", result.branch])
      if retry.code != 0:
        raise newException(StoreGitError, "git pull failed: " &
            retry.output.strip())
      result.summary = retry.output.strip()
    else:
      raise newException(StoreGitError, "git pull failed: " & outStr)
  else:
    result.summary = res.output.strip()

  result.afterRev = headRev(base)
  result.changed = result.beforeRev != result.afterRev
  discard ensureStoreLayout(base)

proc storePush*(root = ""; message = ""; dryRun = false;
    noPull = false): StorePushResult =
  let base = if root.len > 0: expandTilde(root) else: dataRoot()
  if not isGitRepo(base):
    raise newException(StoreGitError, "Store at " & base &
        " is not a git repository (run `temp store init --from <repo>`)")
  result.root = base
  result.remote = remoteUrl(base)
  result.branch = currentBranch(base)
  result.dryRun = dryRun

  let st = storeStatus(base)
  let files = dirtyFileList(st)
  result.files = files
  let msg = if message.strip().len > 0: message.strip()
            else: autoCommitMessage(files)
  result.commitMsg = msg

  if dryRun:
    result.nothingToCommit = files.len == 0 and st.ahead == 0
    return

  ensureStoreGitIgnore(base)
  if files.len > 0:
    let addRes = runGitStore(base, ["add", "-A"])
    if addRes.code != 0:
      raise newException(StoreGitError, "git add failed: " &
          addRes.output.strip())
    discard runGitStore(base, ["reset", "-q", "HEAD", "--", ".local"])
    let staged = runGitStore(base, ["diff", "--cached", "--name-only"])
    if staged.code == 0 and staged.output.strip().len > 0:
      let commitRes = runGitStore(base, ["commit", "-m", msg])
      if commitRes.code != 0:
        raise newException(StoreGitError, "git commit failed: " &
            commitRes.output.strip())
      result.commitSha = headRev(base)

  if not noPull and result.remote.len > 0:
    let fetchRes = runGitStore(base, ["fetch", "origin"])
    if fetchRes.code == 0:
      let (_, bh) = aheadBehind(base)
      if bh > 0:
        let pullRes = runGitStore(base, ["pull", "--rebase", "--autostash"])
        if pullRes.code != 0:
          let errText = pullRes.output.strip()
          raise newException(StoreGitError,
              "git pull --rebase failed: " & errText)
        result.commitSha = headRev(base)

  let (ah, _) = aheadBehind(base)
  let hasUpstream = runGitStore(base, ["rev-parse", "--abbrev-ref",
      "@{u}"]).code == 0
  if files.len == 0 and hasUpstream and ah == 0:
    result.nothingToCommit = true
    return

  let pushArgs =
    if hasUpstream: @["push"]
    else: @["push", "-u", "origin", result.branch]
  let pushRes = runGitStore(base, pushArgs)
  if pushRes.code != 0:
    raise newException(StoreGitError, "git push failed: " &
        pushRes.output.strip())
  result.pushed = true
  if result.commitSha.len == 0:
    result.commitSha = headRev(base)
