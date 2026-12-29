## Unified template engine: discovery, flavours, Lua hooks, apply, install, and seed.

import std/[algorithm, os, osproc, sequtils, streams, strutils, times]

import ../core/config
import ../core/fs
import ../core/lua/api
import ../core/lua/hostapi
import ../core/lua/prelude
import ../core/lua/vm
import ../core/paths

const
  ManifestName* = "template.lua"
  LogicName* = "init.lua"
  StarterManifest* = """local temp = require("temp")

temp.template("$name", {
  description = "$description",
  language = "",
  tags = {},
})
"""

type
  TemplateFlavour* = object
    name*: string
    nixPackages*: string
    environment*: string

  TemplateSpec* = object
    name*: string
    root*: string
    dir*: string
    description*: string
    language*: string
    framework*: string
    tags*: seq[string]
    nixPackages*: string
    environment*: string
    flavours*: seq[TemplateFlavour]
    defaultFlavour*: string

  TemplateApplyPlan* = object
    createDirs*: seq[string]
    copyFiles*: seq[string]
    symlinks*: seq[string]
    replacements*: seq[string]
    conflicts*: seq[string]
    rejectedSymlinks*: seq[string]
    skippedReplacements*: seq[string]
    skippedFiles*: seq[string]

  RepoSetup* = object
    initialized*: bool
    flow*: bool
    note*: string

# --- Roots & discovery --------------------------------------------------------

proc templateRoots*(root = ""): seq[string] =
  for assetDir in bundledAssetsDirs():
    let tdir = assetDir / "templates"
    if dirExists(tdir) and tdir.normalizedPath() notin result:
      result.add(tdir.normalizedPath())
  let storeT = templatesDir(root).normalizedPath()
  if dirExists(storeT) and storeT notin result:
    result.add(storeT)
  let envDir = getEnv("TEMP_TEMPLATE_DIR").strip()
  if envDir.len > 0:
    let norm = expandTilde(envDir).normalizedPath()
    if dirExists(norm) and norm notin result:
      result.add(norm)

proc readFlavours(L: LuaState; specIdx: cint): seq[TemplateFlavour] =
  let at = lua_absindex(L, specIdx)
  discard lua_getfield(L, at, "flavours")
  if lua_type(L, -1) == LuaTTable:
    let tbl = lua_gettop(L)
    for i in 1 .. lua_rawlen(L, tbl).int:
      discard lua_rawgeti(L, tbl, i.LuaInteger)
      if lua_type(L, -1) == LuaTTable:
        let name = fieldStr(L, -1, "name", "")
        if name.len > 0:
          result.add(TemplateFlavour(
            name: name,
            nixPackages: fieldStr(L, -1, "nix_packages", ""),
            environment: fieldStr(L, -1, "environment", ""),
          ))
      lua_pop(L, 1)
  lua_pop(L, 1)

proc readSpecs(L: LuaState): seq[TemplateSpec] =
  discard lua_getglobal(L, "temp")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1); return
  discard lua_getfield(L, -1, "templates")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 2); return
  let tbl = lua_gettop(L)
  for name in keysOf(L, tbl):
    discard lua_getfield(L, tbl, name.cstring)
    if lua_type(L, -1) == LuaTTable:
      let spec = lua_gettop(L)
      result.add(TemplateSpec(
        name: name,
        description: fieldStr(L, spec, "description", ""),
        dir: fieldStr(L, spec, "dir", fieldStr(L, spec, "__dir", name)),
        root: fieldStr(L, spec, "__root", ""),
        language: fieldStr(L, spec, "language", ""),
        framework: fieldStr(L, spec, "framework", ""),
        tags: fieldStrSeq(L, spec, "tags"),
        nixPackages: fieldStr(L, spec, "nix_packages", ""),
        environment: fieldStr(L, spec, "environment", ""),
        flavours: readFlavours(L, spec),
        defaultFlavour: fieldStr(L, spec, "default_flavour", ""),
      ))
    lua_pop(L, 1)
  lua_pop(L, 2)
  result.sort(proc (a, b: TemplateSpec): int = cmp(a.name, b.name))

proc setTempField(vm: LuaVm; key, value: string) =
  discard lua_getglobal(vm.L, "temp")
  discard lua_pushlstring(vm.L, value.cstring, value.len.csize_t)
  lua_setfield(vm.L, -2, key.cstring)
  lua_pop(vm.L, 1)

proc setTempBool(vm: LuaVm; key: string; value: bool) =
  discard lua_getglobal(vm.L, "temp")
  lua_pushboolean(vm.L, if value: 1 else: 0)
  lua_setfield(vm.L, -2, key.cstring)
  lua_pop(vm.L, 1)

proc openTemplateVm*(roots: seq[string]): LuaVm =
  result = newLuaVm()
  result.run(TempPrelude, "=[temp prelude]")
  registerHostApi(result.L)
  if not configDisabled() and fileExists(configFile()):
    let luaDir = configDir() / "lua"
    if dirExists(luaDir):
      addPackagePath(result.L, luaDir)
    result.runText(readFile(configFile()), "@" & configFile())
  var logic: seq[(string, string)]
  setTempBool(result, "__loading_manifests", true)
  try:
    for root in roots:
      if not dirExists(root): continue
      setTempField(result, "__root", root)
      var manifests: seq[string]
      for kind, path in walkDir(root):
        if kind == pcDir and fileExists(path / ManifestName):
          manifests.add(path / ManifestName)
      manifests.sort()
      for m in manifests:
        let dir = parentDir(m)
        let folderName = splitPath(dir).tail
        setTempField(result, "__dir", folderName)
        result.runText(readFile(m), "@" & m)
        if fileExists(dir / LogicName):
          logic.add((folderName, dir / LogicName))
  finally:
    setTempField(result, "__root", "")
    setTempField(result, "__dir", "")
    setTempBool(result, "__loading_manifests", false)
  for (name, sidecar) in logic:
    setTempField(result, "__owner", name)
    result.runText(readFile(sidecar), "@" & sidecar)
  setTempField(result, "__owner", "")

proc listTemplates*(root = ""): seq[TemplateSpec] =
  let roots = templateRoots(root)
  if roots.len == 0:
    return
  var vm = openTemplateVm(roots)
  defer: vm.close()
  readSpecs(vm.L)

proc findTemplate*(name: string; root = ""): tuple[found: bool;
    spec: TemplateSpec] =
  for spec in listTemplates(root):
    if spec.name == name:
      return (true, spec)
  (false, TemplateSpec())

proc templatePath*(spec: TemplateSpec): string =
  let expanded = expandTilde(spec.dir)
  if isAbsolute(expanded):
    return expanded
  if spec.root.len > 0: spec.root / spec.dir else: templatesDir() / spec.dir

proc flavourNames*(spec: TemplateSpec): seq[string] =
  spec.flavours.mapIt(it.name)

proc flavourSummary*(spec: TemplateSpec): string =
  if spec.flavours.len == 0:
    return "None"
  var labels: seq[string]
  for fl in spec.flavours:
    if fl.name == spec.defaultFlavour:
      labels.add(fl.name & " (default)")
    else:
      labels.add(fl.name)
  labels.join(", ")

proc resolveFlavour*(spec: TemplateSpec; requested: string;
    fallback = ""): string =
  if spec.flavours.len == 0:
    if requested.len > 0:
      raise newException(ValueError, "Template '" & spec.name & "' does not support flavours")
    return ""
  if requested.len > 0:
    result = requested.toLowerAscii()
    if result notin flavourNames(spec):
      raise newException(ValueError, "Unknown flavour '" & requested &
          "' for '" & spec.name & "'. Available: " & flavourNames(spec).join(", "))
    return
  let fb = fallback.toLowerAscii()
  if fb.len > 0 and fb in flavourNames(spec):
    return fb
  spec.defaultFlavour

# --- Placeholders & Lua hooks -------------------------------------------------

proc pascalCase(value: string): string =
  var atWordStart = true
  for ch in value:
    if ch in {'_', '-', ' ', '.'}:
      atWordStart = true
    elif atWordStart:
      result.add(ch.toUpperAscii())
      atWordStart = false
    else:
      result.add(ch)

proc capitalizeFirst(value: string): string =
  if value.len == 0: return ""
  result = value
  result[0] = result[0].toUpperAscii()

proc resolveKind*(requested: string; fallback = ""): string =
  if requested.len > 0:
    let k = requested.strip().toLowerAscii()
    if k notin ["lib", "bin"]:
      raise newException(ValueError, "Unknown project kind '" & requested &
          "' (use --lib or --bin)")
    return k
  let fb = fallback.strip().toLowerAscii()
  if fb in ["lib", "bin"]:
    return fb
  "lib"

proc kindNames*(spec: TemplateSpec): seq[string] =
  let tdir = templatePath(spec)
  for k in ["lib", "bin"]:
    if dirExists(tdir / "kinds" / k):
      result.add(k)

proc kindSummary*(spec: TemplateSpec): string =
  let ks = kindNames(spec)
  if ks.len == 0:
    return "lib (default), bin"
  var labels: seq[string]
  for k in ks:
    if k == "lib":
      labels.add("lib (default)")
    else:
      labels.add(k)
  labels.join(", ")

proc specPlaceholders(spec: TemplateSpec; flavour,
    kind: string): seq[(string, string)] =
  let langTitle =
    if spec.language.len > 0: spec.language[0].toUpperAscii() &
        spec.language.substr(1)
    else: ""
  var nixPkgs = spec.nixPackages
  var envDesc = spec.environment
  for fl in spec.flavours:
    if fl.name == flavour:
      if fl.nixPackages.len > 0: nixPkgs = fl.nixPackages
      if fl.environment.len > 0: envDesc = fl.environment
      break
  @[
    ("{{builtin_language}}", spec.language),
    ("{{builtin_language_title}}", langTitle),
    ("{{builtin_nix_packages}}", nixPkgs),
    ("{{builtin_flavour}}", flavour),
    ("{{builtin_kind}}", kind),
    ("{{builtin_environment_description}}", envDesc),
  ]

proc projectPlaceholders(projectName: string; extra: seq[(string,
    string)]): seq[(string, string)] =
  let kebab = projectName.replace("_", "-")
  let kebabLower = kebab.toLowerAscii()
  let snake = projectName.replace("-", "_")
  let snakeLower = snake.toLowerAscii()
  extra & @[
    ("{{PROJECT_NAME}}", projectName),
    ("{{project_name}}", projectName),
    ("{{PROJECT-NAME}}", kebab),
    ("{{project-name}}", kebabLower),
    ("{{name}}", projectName),
    ("{{NAME}}", projectName.toUpperAscii()),
    ("{{kebab_name}}", kebabLower),
    ("{{snake_name}}", snakeLower),
    ("{{PascalName}}", pascalCase(projectName)),
    ("{{Snake_name}}", capitalizeFirst(snakeLower)),
    ("{{year}}", $now().year),
  ]

proc handlersFor(L: LuaState; tableName, name: string): seq[cint] =
  discard lua_getglobal(L, "temp")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1); return
  discard lua_getfield(L, -1, tableName.cstring)
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 2); return
  let registry = lua_gettop(L)
  for key in [name, ""]:
    discard lua_getfield(L, registry, key.cstring)
    if lua_type(L, -1) == LuaTTable:
      let list = lua_gettop(L)
      for i in 1 .. lua_rawlen(L, list).int:
        discard lua_rawgeti(L, list, i.LuaInteger)
        if lua_type(L, -1) == LuaTFunction:
          result.add(lua_gettop(L))
        else:
          lua_pop(L, 1)
    else:
      lua_pop(L, 1)

proc placeholderOverrides(L: LuaState; ctx: openArray[(string, string)]): seq[(
    string, string)] =
  discard lua_getglobal(L, "temp")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1); return
  discard lua_getfield(L, -1, "placeholders")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 2); return
  let tbl = lua_gettop(L)
  for token in keysOf(L, tbl):
    discard lua_getfield(L, tbl, token.cstring)
    case lua_type(L, -1)
    of LuaTString, LuaTNumber:
      result.add((token, toStr(L, -1)))
    of LuaTFunction:
      let call = callWithContext(L, lua_gettop(L), ctx, 1)
      if call.ok:
        result.add((token, toStr(L, -1)))
        lua_pop(L, 1)
      else:
        stderr.writeLine("temp: placeholder " & token & ": " & call.err)
    else: discard
    lua_pop(L, 1)
  lua_pop(L, 2)

proc runChecks(L: LuaState; name: string; ctx: openArray[(string,
    string)]): tuple[ok: bool; reason: string] =
  result = (true, "")
  let base = lua_gettop(L)
  for fn in handlersFor(L, "checks", name):
    let call = callWithContext(L, fn, ctx, 1)
    if not call.ok:
      stderr.writeLine("temp: " & name & " check: " & call.err)
      continue
    if lua_type(L, -1) == LuaTTable:
      let refused = fieldStr(L, -1, "refuse", "")
      if refused.len > 0 and result.ok:
        result = (false, refused)
    lua_pop(L, 1)
  lua_settop(L, base)

proc fileAllowed(L: LuaState; name: string; ctx: openArray[(string,
    string)]): bool =
  result = true
  let base = lua_gettop(L)
  for fn in handlersFor(L, "filters", name):
    let call = callWithContext(L, fn, ctx, 1)
    if not call.ok:
      stderr.writeLine("temp: " & name & " filter: " & call.err)
      continue
    if lua_type(L, -1) == LuaTTable and fieldBool(L, -1, "skip", false):
      result = false
    lua_pop(L, 1)
  lua_settop(L, base)

proc runApplyHandlers(L: LuaState; ctx: openArray[(string, string)]) =
  discard lua_getglobal(L, "temp")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1); return
  discard lua_getfield(L, -1, "on")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 2); return
  discard lua_getfield(L, -1, "_apply")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 3); return
  let tbl = lua_gettop(L)
  for i in 1 .. lua_rawlen(L, tbl).int:
    discard lua_rawgeti(L, tbl, i.LuaInteger)
    if lua_type(L, -1) == LuaTFunction:
      let call = callWithContext(L, lua_gettop(L), ctx, 0)
      if not call.ok:
        stderr.writeLine("temp: on.apply handler " & $i & ": " & call.err)
    lua_pop(L, 1)
  lua_pop(L, 3)

# --- Layer materialization & apply --------------------------------------------

proc renderText(content: string; pairs: seq[(string, string)]): string =
  result = content
  for pair in pairs:
    result = result.replace(pair[0], pair[1])

proc copyLayer(srcDir, dstDir: string; pairs: seq[(string, string)];
    skipTopDirs: openArray[string] = []) =
  if not dirExists(srcDir):
    return
  for path in walkDirRec(srcDir, yieldFilter = {pcFile, pcLinkToFile,
      pcLinkToDir}, followFilter = {pcDir}, relative = false):
    let rel = relativePath(path, srcDir, '/')
    if rel in [ManifestName, LogicName]:
      continue
    if skipTopDirs.len > 0:
      let top = rel.split('/')[0]
      if top in skipTopDirs:
        continue
    let dst = dstDir / rel
    createDir(parentDir(dst))
    if symlinkExists(dst) or fileExists(dst):
      removeFile(dst)
    if symlinkExists(path):
      createSymlink(expandSymlink(path), dst)
    else:
      let raw = readFile(path)
      if '\0' in raw:
        copyFile(path, dst)
      else:
        writeFile(dst, renderText(raw, pairs))

proc buildLayers(spec: TemplateSpec; flavour, kind: string; roots: seq[string];
    stageDir: string) =
  let pairs = specPlaceholders(spec, flavour, kind)
  for r in roots:
    if dirExists(r / "common"):
      copyLayer(r / "common", stageDir, pairs)
  let tdir = templatePath(spec)
  if dirExists(tdir / "base"):
    copyLayer(tdir / "base", stageDir, pairs)
  else:
    copyLayer(tdir, stageDir, pairs, ["kinds", "flavours"])
  if kind.len > 0 and dirExists(tdir / "kinds" / kind):
    copyLayer(tdir / "kinds" / kind, stageDir, pairs)
  if flavour.len > 0 and dirExists(tdir / "flavours" / flavour):
    copyLayer(tdir / "flavours" / flavour, stageDir, pairs, ["lib", "bin"])
    if kind.len > 0 and dirExists(tdir / "flavours" / flavour / kind):
      copyLayer(tdir / "flavours" / flavour / kind, stageDir, pairs)

proc setupRepository*(path: string): RepoSetup =
  proc runIn(cmd: string; args: seq[string]): tuple[ok: bool; output: string] =
    let p = startProcess(cmd, workingDir = path, args = args,
        options = {poUsePath, poStdErrToStdOut})
    let outp = p.outputStream.readAll()
    let code = p.waitForExit()
    p.close()
    (code == 0, outp)

  if findExe("git").len == 0:
    return RepoSetup(note: "git is not on PATH")
  if dirExists(path / ".git") or
      (let r = runIn("git", @["rev-parse", "--is-inside-work-tree"]);
       r.ok and r.output.strip() == "true"):
    return RepoSetup(note: "already under version control")
  let created = runIn("git", @["init", "--quiet"])
  if not created.ok:
    return RepoSetup(note: "git init failed: " & created.output.strip())
  result = RepoSetup(initialized: true)
  discard runIn("git", @["add", "-A"])
  if findExe("git-flow").len == 0:
    result.note = "git-flow not on PATH"
    return
  let ident = runIn("git", @["var", "GIT_AUTHOR_IDENT"])
  if not ident.ok:
    result.note = "git has no author identity"
    return
  let flowed = runIn("git", @["flow", "init", "-d", "--preset=classic"])
  if flowed.ok:
    result.flow = true
  else:
    result.note = "git flow init failed"

proc applyTemplate*(templateName, targetPath: string; projectName = "";
    requestedFlavour = ""; dryRun = false; force = false;
    skipExisting = false; allowSymlinks = false; noGit = false;
    root = ""; requestedKind = ""): tuple[plan: TemplateApplyPlan;
    repo: RepoSetup; effectiveName, flavour, kind: string] =
  let roots = templateRoots(root)
  var vm = openTemplateVm(roots)
  defer: vm.close()
  let specs = readSpecs(vm.L)
  var spec: TemplateSpec
  var found = false
  for s in specs:
    if s.name == templateName:
      spec = s
      found = true
      break
  if not found:
    raise newException(ValueError, "Template '" & templateName & "' not found")

  let flavour = resolveFlavour(spec, requestedFlavour, appConfig().defaultFlavour)
  let kind = resolveKind(requestedKind, appConfig().defaultKind)
  let effName =
    if projectName.len > 0: projectName
    elif dirExists(targetPath) or fileExists(targetPath):
      raise newException(ValueError,
          "Target path '" & targetPath & "' exists; pass --name PROJECT_NAME")
    else:
      let clean = targetPath.strip(chars = {'/', '\\'}, leading = false)
      let tail = splitPath(clean).tail
      if tail.len > 0: tail else: "project"

  let ctx = [
    ("name", effName),
    ("template", spec.name),
    ("flavour", flavour),
    ("kind", kind),
    ("target", targetPath),
    ("path", targetPath),
    ("language", spec.language),
  ]
  let check = runChecks(vm.L, spec.name, ctx)
  if not check.ok:
    raise newException(ValueError, check.reason)

  let extra = placeholderOverrides(vm.L, ctx)
  let pairs = projectPlaceholders(effName, extra)

  let nowT = getTime()
  let stage = getTempDir() / ("temp-tpl-" & $getCurrentProcessId() & "-" &
      $nowT.toUnix() & "-" & $nowT.nanosecond)
  if dirExists(stage): removeDir(stage)
  createDir(stage)
  defer: removeDir(stage)
  buildLayers(spec, flavour, kind, roots, stage)

  var plan = TemplateApplyPlan()
  var filesToCopy: seq[(string, string)]
  var symlinksToCopy: seq[(string, string)]
  for path in walkDirRec(stage, yieldFilter = {pcFile, pcLinkToFile,
      pcLinkToDir}, followFilter = {pcDir}, relative = false):
    let rawRel = relativePath(path, stage, '/')
    let rel = renderText(rawRel, pairs)
    let fileCtx = [
      ("rel", rel), ("file", rel), ("name", effName), ("template", spec.name),
      ("flavour", flavour), ("kind", kind), ("target", targetPath),
      ("path", targetPath),
    ]
    if not fileAllowed(vm.L, spec.name, fileCtx):
      plan.skippedFiles.add(rel)
      continue
    if symlinkExists(path):
      if not allowSymlinks:
        plan.rejectedSymlinks.add(rel)
        continue
      plan.symlinks.add(rel)
      if fileExists(targetPath / rel) or dirExists(targetPath / rel) or
          symlinkExists(targetPath / rel):
        plan.conflicts.add(rel)
      symlinksToCopy.add((path, rel))
      continue
    plan.copyFiles.add(rel)
    if fileExists(targetPath / rel) or dirExists(targetPath / rel) or
        symlinkExists(targetPath / rel):
      plan.conflicts.add(rel)
    filesToCopy.add((path, rel))

  result.plan = plan
  result.effectiveName = effName
  result.flavour = flavour
  result.kind = kind
  if dryRun:
    return

  if plan.rejectedSymlinks.len > 0:
    raise newException(ValueError, "Template contains symlink '" &
        plan.rejectedSymlinks[0] & "' (pass --allow-symlinks to allow)")

  if plan.conflicts.len > 0 and not force and not skipExisting:
    raise newException(ValueError, "Template target conflict: " &
        plan.conflicts[0])

  createDir(targetPath)
  for (src, rel) in filesToCopy:
    let dst = targetPath / rel
    if fileExists(dst) or dirExists(dst) or symlinkExists(dst):
      if skipExisting: continue
      if symlinkExists(dst): removeFile(dst)
    createDir(parentDir(dst))
    let raw = readFile(src)
    if '\0' in raw:
      copyFile(src, dst)
    else:
      writeFile(dst, renderText(raw, pairs))

  for (src, rel) in symlinksToCopy:
    let dst = targetPath / rel
    if fileExists(dst) or dirExists(dst) or symlinkExists(dst):
      if skipExisting: continue
      if symlinkExists(dst) or fileExists(dst): removeFile(dst)
    createDir(parentDir(dst))
    createSymlink(expandSymlink(src), dst)

  if not noGit:
    result.repo = setupRepository(targetPath)
  runApplyHandlers(vm.L, ctx)

# --- Seeding & installing into the unified store ------------------------------

proc seedTemplates*(force = false; root = ""): tuple[added, updated,
    skipped: int] =
  let dstBase = templatesDir(root).normalizedPath()
  createDir(dstBase)
  var srcRoot = ""
  for assetDir in bundledAssetsDirs():
    let candidate = (assetDir / "templates").normalizedPath()
    if dirExists(candidate) and candidate != dstBase:
      srcRoot = candidate
      break
  if srcRoot.len == 0:
    return
  for kind, path in walkDir(srcRoot):
    if kind != pcDir:
      continue
    let name = extractFilename(path)
    if name.startsWith("."):
      continue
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

proc installTemplate*(source: string; nameOverride = ""; force = false;
    root = ""): seq[string] =
  var tmpDir = ""
  var srcDir = ""
  defer:
    if tmpDir.len > 0 and dirExists(tmpDir):
      removeDir(tmpDir)
  let expanded = expandTilde(source)
  if dirExists(expanded):
    srcDir = expanded
  else:
    let url =
      if source.startsWith("github:"):
        "https://github.com/" & source["github:".len .. ^1].split('@')[0] & ".git"
      else: source
    tmpDir = getTempDir() / ("temp-tpl-install-" & $getCurrentProcessId())
    let (outText, code) = execCmdEx("GIT_TERMINAL_PROMPT=0 git clone --depth 1 --quiet -- " &
        quoteShell(url) & " " & quoteShell(tmpDir))
    if code != 0:
      raise newException(IOError, "git clone failed: " & outText.strip())
    srcDir = tmpDir

  let dstBase = templatesDir(root)
  createDir(dstBase)

  var dirsToInstall: seq[(string, string)]
  if fileExists(srcDir / ManifestName):
    var declaredName = ""
    try:
      var probeVm = newLuaVm()
      defer: probeVm.close()
      probeVm.run(TempPrelude, "=[temp prelude]")
      registerHostApi(probeVm.L)
      probeVm.runText(readFile(srcDir / ManifestName), "@" & (srcDir / ManifestName))
      let specs = readSpecs(probeVm.L)
      if specs.len == 1:
        declaredName = specs[0].name
    except CatchableError:
      discard
    let tname =
      if nameOverride.len > 0: nameOverride
      elif declaredName.len > 0: declaredName
      else: splitPath(srcDir).tail
    dirsToInstall.add((tname, srcDir))
  else:
    for kind, path in walkDir(srcDir):
      if kind == pcDir and fileExists(path / ManifestName):
        dirsToInstall.add((extractFilename(path), path))
  if dirsToInstall.len == 0:
    raise newException(ValueError, "No template.lua found in " & source)

  for (tname, dir) in dirsToInstall:
    if not validName(tname):
      raise newException(ValueError, "Invalid template name: " & tname)
    let dst = dstBase / tname
    if dirExists(dst):
      if not force:
        raise newException(ValueError, "Template '" & tname & "' already exists (pass --force)")
      removeDir(dst)
    createDir(dst)
    for path in walkDirRec(dir, relative = false, skipSpecial = true):
      let rel = relativePath(path, dir, '/')
      if rel == ".git" or rel.startsWith(".git/"):
        continue
      createDir(parentDir(dst / rel))
      copyFile(path, dst / rel)
    result.add(tname)
