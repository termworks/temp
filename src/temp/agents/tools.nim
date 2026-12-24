## Coding-tool definitions, home directories, and local installation detection.

import std/[os, strutils]

import ../core/config

const
  ToolHomes* = [
    ("claude", ".claude"),
    ("opencode", ".config/opencode"),
    ("gemini", ".gemini"),
    ("codex", ".codex"),
    ("muse", ".config/muse"),
    ("magi", ".config/magi"),
  ]

  ToolNames* = [
    ("claude", "Claude Code"),
    ("opencode", "OpenCode"),
    ("gemini", "Gemini CLI / Antigravity"),
    ("codex", "Codex"),
    ("muse", "Muse"),
    ("magi", "Magi"),
  ]

  ToolPrograms = [
    ("claude", "claude"),
    ("opencode", "opencode opencode2"),
    ("gemini", "gemini agy antigravity"),
    ("codex", "codex"),
    ("muse", "muse"),
    ("magi", "magi"),
  ]

  GlobalRuleFiles* = [
    ("claude", "CLAUDE.md"),
    ("opencode", "AGENTS.md"),
    ("gemini", "GEMINI.md"),
    ("codex", "AGENTS.md"),
    ("muse", "AGENTS.md"),
    ("magi", "AGENTS.md"),
  ]

proc toolHome*(target: string): string =
  for (key, dir) in ToolHomes:
    if key == target:
      return getHomeDir() / dir

proc toolName*(target: string): string =
  for (key, name) in ToolNames:
    if key == target:
      return name
  target

proc toolInstalled*(target: string): bool =
  let allowed = appConfig().agentTools
  if allowed.len > 0:
    return target in allowed
  let home = toolHome(target)
  if home.len > 0 and dirExists(home):
    return true
  for (key, programs) in ToolPrograms:
    if key == target:
      for program in programs.splitWhitespace():
        if findExe(program).len > 0:
          return true

proc installedTools*(): seq[string] =
  for (key, _) in ToolHomes:
    if toolInstalled(key):
      result.add(key)

proc skillTargetSpecs*(): seq[SkillTargetSpec] =
  let envTargets = getEnv("TEMP_SKILL_TARGETS").strip()
  if envTargets.len > 0:
    for item in envTargets.split(':'):
      let clean = item.strip()
      if clean.len > 0:
        result.add(SkillTargetSpec(path: expandTilde(clean), mode: ssmSymlink))
    return
  let fromLua = appConfig().skillTargetSpecs
  if fromLua.len > 0:
    return fromLua
  let home = getHomeDir()
  @[
    SkillTargetSpec(path: home / ".claude" / "skills", mode: ssmSymlink),
    SkillTargetSpec(path: home / ".codex" / "skills", mode: ssmSymlink),
    SkillTargetSpec(path: home / ".agents" / "skills", mode: ssmSymlink),
    SkillTargetSpec(path: home / ".config" / "magi" / "skills",
        mode: ssmSymlink),
  ]

proc skillTargets*(): seq[string] =
  for spec in skillTargetSpecs():
    result.add(spec.path)

proc findProjectRoot*(startDir = ""): string =
  var cur = if startDir.len > 0: absolutePath(startDir) else: getCurrentDir()
  cur = cur.normalizedPath()
  while cur.len > 0:
    if dirExists(cur / ".git") or fileExists(cur / ".git"):
      return cur
    let parent = parentDir(cur)
    if parent == cur:
      break
    cur = parent
  if startDir.len > 0: absolutePath(startDir).normalizedPath()
  else: getCurrentDir().normalizedPath()

proc projectSkillsDir*(projectRoot = ""): string =
  let root = if projectRoot.len > 0: projectRoot else: findProjectRoot()
  root / ".agents" / "skills"

proc projectSkillTargetSpecs*(projectRoot = ""): seq[SkillTargetSpec] =
  let root = if projectRoot.len > 0: projectRoot else: findProjectRoot()
  @[
    SkillTargetSpec(path: root / ".claude" / "skills", mode: ssmSymlink),
    SkillTargetSpec(path: root / ".codex" / "skills", mode: ssmSymlink),
    SkillTargetSpec(path: root / ".config" / "magi" / "skills",
        mode: ssmSymlink),
  ]
