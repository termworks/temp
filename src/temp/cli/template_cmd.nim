## `temp template` and `temp new` — scaffolding templates and project creation.

import std/[json, os, sequtils, strutils]

import ../core/cliargs
import ../core/config
import ../core/fs
import ../core/paths
import ../core/ui
import ../templates/templates

proc showTemplateHelp() =
  echo heading("temp template", "project scaffolding templates") & """


Usage: temp template <COMMAND>

  list [--raw|--json]                list available templates
  show NAME                          inspect template metadata and flavours
  new NAME [DESCRIPTION...]          create a new template in the store
  edit NAME [FILE]                   edit template.lua (or FILE) in $EDITOR
  rm NAME                            remove a template from the store
  apply TEMPLATE TARGET [options]    apply a template into TARGET
  install SOURCE [--name N] [--force] install template(s) from path or git URL
  seed [--force]                     seed bundled templates into the store

Apply options:
  --lib                 scaffold a library project (default)
  --bin                 scaffold a binary / CLI application
  -n, --name NAME       override project name placeholder
  --flavour NAME        select an env-manager or build-system flavour
  -d, --dry-run         preview files without writing
  -f, --force           overwrite conflicting files
  --skip-existing       keep existing files
  --allow-symlinks      allow symlinks from template
  --no-git              skip git / git-flow initialization

Shortcut: `temp new TEMPLATE TARGET [options]` is an alias for `temp template apply`.
"""

proc applyTemplateCommand*(argsIn: seq[string]; usage: string) =
  var args = argsIn
  let asLib = popFlag(args, ["--lib"])
  let asBin = popFlag(args, ["--bin"])
  if asLib and asBin:
    die("Cannot pass both --lib and --bin", 2)
  let reqKind = if asBin: "bin" elif asLib: "lib" else: ""
  let projName = popValue(args, ["-n", "--name"])
  let flavour = popValue(args, ["--flavour", "--flavor"])
  let dryRun = popFlag(args, ["--dry-run", "-d"])
  let force = popFlag(args, ["-f", "--force"])
  let skipExisting = popFlag(args, ["--skip-existing"])
  let allowSymlinks = popFlag(args, ["--allow-symlinks"])
  let noGit = popFlag(args, ["--no-git"])
  rejectUnknownOptions(args)
  requireArgs(args, 2, usage)
  try:
    let res = applyTemplate(args[0], args[1], projName, flavour, dryRun,
        force, skipExisting, allowSymlinks, noGit, requestedKind = reqKind)
    if dryRun:
      echo heading("Dry run: " & args[0] & " (" & res.kind & ")",
          res.effectiveName)
      for f in res.plan.copyFiles: echo "  + " & f
      for f in res.plan.symlinks: echo "  @ " & f
      for f in res.plan.rejectedSymlinks: echo "  ! rejected symlink: " & f
      for f in res.plan.conflicts: echo "  ! conflict: " & f
    else:
      success("Applied " & accent(args[0]) & " (" & res.kind & ") -> " &
          args[1] & " (" & $res.plan.copyFiles.len & " files)")
      if res.repo.initialized and res.repo.flow:
        notice("Initialized git repo and git-flow (main, develop)")
      elif res.repo.initialized:
        notice("Initialized git repo (" & res.repo.note & ")")
  except CatchableError as err:
    die(err.msg)

proc handleNewShortcut*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    echo heading("temp new", "scaffold a directory from a template") & """


Usage: temp new TEMPLATE TARGET [options]

Options:
  --lib                 scaffold a library project (default)
  --bin                 scaffold a binary / CLI application
  -n, --name NAME       override project name placeholder
  --flavour NAME        select an env-manager or build-system flavour
  -d, --dry-run         preview files without writing
  -f, --force           overwrite conflicting files
  --skip-existing       keep existing files
  --no-git              skip git initialization
"""
    return
  applyTemplateCommand(args, "temp new TEMPLATE TARGET [options]")

proc handleTemplateSub*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    showTemplateHelp(); return
  let cmd = args[0]
  args.delete(0)

  case cmd
  of "list", "ls", "l":
    let raw = popFlag(args, ["-r", "--raw"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    let specs = listTemplates()
    if asJson:
      var arr = newJArray()
      for s in specs:
        arr.add(%*{"name": s.name, "description": s.description,
            "language": s.language, "flavours": flavourNames(s),
            "kinds": kindNames(s), "path": templatePath(s)})
      echo arr.pretty()
    elif raw:
      for s in specs:
        echo s.name & "\t" & s.language & "\t" & templatePath(s)
    elif specs.len == 0:
      notice("No templates found. Run `temp template seed`")
    else:
      echo table(@["Name", "Language", "Flavours", "Description"],
          specs.mapIt(@[it.name, noneIfEmpty(it.language), flavourSummary(it),
              clip(it.description, 52)]))
  of "show", "info":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp template show NAME")
    let hit = findTemplate(args[0])
    if not hit.found: die("Template '" & args[0] & "' not found")
    let s = hit.spec
    echo heading(s.name, s.language)
    echo facts([
      ("description", s.description),
      ("path", templatePath(s)),
      ("kinds", kindSummary(s)),
      ("flavours", flavourSummary(s)),
      ("tags", s.tags.join(", ")),
    ])
  of "new", "create":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp template new NAME [DESCRIPTION...]")
    let name = args[0]
    if not validName(name): die("Invalid template name: " & name, 2)
    let desc = if args.len > 1: args[1 .. ^1].join(" ") else: "Custom template"
    let dir = templatesDir() / name
    if dirExists(dir): die("Template '" & name & "' already exists", 2)
    let manifest = StarterManifest.replace("$name", name).replace(
        "$description", desc)
    atomicWriteFile(dir / ManifestName, manifest)
    success("Created template " & accent(name) & " at " & dir)
  of "edit":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp template edit NAME [FILE]")
    let name = args[0]
    if not validName(name): die("Invalid template name: " & name, 2)
    let rel = if args.len > 1: cleanRelPath(args[1]) else: ManifestName
    let dir = templatesDir() / name
    if not dirExists(dir):
      let hit = findTemplate(name)
      if hit.found:
        copyDir(templatePath(hit.spec), dir)
      else:
        die("Template '" & name & "' not found")
    if not openInEditor(dir / rel, appConfig().editor):
      die("Editor exited with an error")
    success("Saved " & accent(name & "/" & rel))
  of "rm", "remove", "delete":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp template rm NAME")
    if not validName(args[0]): die("Invalid template name: " & args[0], 2)
    let dir = templatesDir() / args[0]
    if not dirExists(dir): die("Template '" & args[0] & "' is not in the store")
    removeDir(dir)
    success("Removed template " & args[0])
  of "apply", "use":
    applyTemplateCommand(args, "temp template apply TEMPLATE TARGET_PATH [options]")
  of "install":
    let nameOv = popValue(args, ["--name"])
    let force = popFlag(args, ["-f", "--force"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "temp template install SOURCE [--name N] [--force]")
    try:
      let names = installTemplate(args[0], nameOv, force)
      for n in names:
        success("Installed template " & accent(n))
    except CatchableError as err:
      die(err.msg)
  of "seed":
    let force = popFlag(args, ["-f", "--force"])
    rejectUnknownOptions(args)
    let s = seedTemplates(force)
    success("Templates seeded: +" & $s.added & " added, ~" & $s.updated &
        " updated, " & $s.skipped & " skipped")
  else:
    die("Unknown template command: " & cmd, 2)
