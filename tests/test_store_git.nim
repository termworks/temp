## Tests for git-backed temp store (`temp store init|status|pull|push`) and `temp.store` Lua config.

import std/[os, osproc, strutils, unittest]

import ../src/temp/core/fs
import ../src/temp/core/paths
import ../src/temp/core/store_git
import ./test_support

proc gitOk(dir: string; args: openArray[string]): string =
  var cmd = @["git", "-C", dir]
  for a in args: cmd.add(a)
  let (outText, code) = execCmdEx(quoteShellCommand(cmd))
  doAssert code == 0, "git failed (" & $code & "): " & outText
  outText.strip()

suite "git-backed temp store":
  test "normalizeStoreRepo expands GitHub shorthand and preserves URLs and local paths":
    check normalizeStoreRepo("bresilla/temp") ==
        "https://github.com/bresilla/temp.git"
    check normalizeStoreRepo("github:bresilla/temp") ==
        "https://github.com/bresilla/temp.git"
    check normalizeStoreRepo("git@github.com:bresilla/temp.git") ==
        "git@github.com:bresilla/temp.git"
    check normalizeStoreRepo("https://github.com/bresilla/temp") ==
        "https://github.com/bresilla/temp"
    check normalizeStoreRepo("/tmp/bare-store.git") == "/tmp/bare-store.git"

  test "two-PC store init, push, pull, deletion propagation, and .local exclusion":
    let env = newTestEnv("store-git")
    defer: env.cleanup()

    let bare = env.root / "remote.git"
    createDir(bare)
    discard gitOk(bare, ["init", "--bare", "-b", "main"])

    let pc1Data = env.root / "pc1-data"
    discard ensureStoreLayout(pc1Data)
    atomicWriteFile(pc1Data / "skills" / "alpha" / "SKILL.md",
        "---\nname: alpha\ndescription: Alpha skill for store sync test.\n---\n\n# Alpha\n")
    atomicWriteFile(pc1Data / "skills" / "obsolete" / "SKILL.md",
        "---\nname: obsolete\ndescription: Skill removed later in sync test.\n---\n\n# Obsolete\n")
    atomicWriteFile(pc1Data / "agents" / "critic" / "AGENT.md",
        "---\nname: critic\ndescription: Reviewer profile\n---\n\nReview carefully.\n")
    atomicWriteFile(pc1Data / "rules" / "global" / "AGENTS.md",
        "# Global rules\n")
    atomicWriteFile(pc1Data / ".local" / "applied.json", "{\"local\":true}\n")

    let attachRes = storeInitFromRepo(bare, branch = "main", root = pc1Data,
        force = true)
    check attachRes.attached
    discard gitOk(pc1Data, ["config", "user.name", "Test User"])
    discard gitOk(pc1Data, ["config", "user.email", "test@example.com"])

    let dry = storePush(root = pc1Data, dryRun = true)
    check dry.dryRun
    check not dry.nothingToCommit
    check "skills/alpha/SKILL.md" in dry.files
    check "agents/critic/AGENT.md" in dry.files
    check "rules/global/AGENTS.md" in dry.files
    for f in dry.files:
      check not f.startsWith(".local")

    let pushed = storePush(root = pc1Data,
        message = "chore(store): initial test")
    check pushed.pushed
    check pushed.commitSha.len >= 7

    let lsTree = gitOk(bare, ["ls-tree", "-r", "--name-only", "main"])
    check "skills/alpha/SKILL.md" in lsTree
    check "agents/critic/AGENT.md" in lsTree
    check "rules/global/AGENTS.md" in lsTree
    check ".local/applied.json" notin lsTree

    let pc2Data = env.root / "pc2-data"
    let pc2Targets = env.root / "pc2-targets"
    createDir(pc2Targets)
    let initRes = env.runTemp(
      ["store", "init", "--from", bare],
      extraEnv = @[
        ("TEMP_DATA", pc2Data),
        ("TEMP_SKILL_TARGETS", pc2Targets),
      ],
    )
    check initRes.code == 0
    check fileExists(pc2Data / "skills" / "alpha" / "SKILL.md")
    check fileExists(pc2Data / "agents" / "critic" / "AGENT.md")
    check symlinkExists(pc2Targets / "alpha")
    check symlinkExists(pc2Targets / "obsolete")

    let stRes = env.runTemp(
      ["store", "status"],
      extraEnv = @[
        ("TEMP_DATA", pc2Data),
        ("TEMP_SKILL_TARGETS", pc2Targets),
      ],
    )
    check stRes.code == 0
    check "Working tree clean" in stRes.output
    check "all in sync" in stRes.output

    atomicWriteFile(pc1Data / "skills" / "alpha" / "SKILL.md",
        "---\nname: alpha\ndescription: Alpha skill updated from PC1.\n---\n\n# Alpha v2\n")
    removeDir(pc1Data / "skills" / "obsolete")
    let push2 = env.runTemp(
      ["store", "push", "-m", "chore(skills): update alpha"],
      extraEnv = @[("TEMP_DATA", pc1Data)],
    )
    check push2.code == 0

    let pull2 = env.runTemp(
      ["store", "pull"],
      extraEnv = @[
        ("TEMP_DATA", pc2Data),
        ("TEMP_SKILL_TARGETS", pc2Targets),
      ],
    )
    check pull2.code == 0
    check "Alpha v2" in readFile(pc2Data / "skills" / "alpha" / "SKILL.md")
    check not dirExists(pc2Data / "skills" / "obsolete")
    check symlinkExists(pc2Targets / "alpha")
    check not symlinkExists(pc2Targets / "obsolete")

  test "temp.store.repo in init.lua drives store init and doctor":
    let env = newTestEnv("store-lua-cfg")
    defer: env.cleanup()

    let bare = env.root / "cfg-remote.git"
    createDir(bare)
    discard gitOk(bare, ["init", "--bare", "-b", "main"])

    let seedDir = env.root / "seed"
    discard ensureStoreLayout(seedDir)
    atomicWriteFile(seedDir / "skills" / "beta" / "SKILL.md",
        "---\nname: beta\ndescription: Beta skill.\n---\n\n# Beta\n")
    discard storeInitFromRepo(bare, branch = "main", root = seedDir,
        force = true)
    discard gitOk(seedDir, ["config", "user.name", "Test User"])
    discard gitOk(seedDir, ["config", "user.email", "test@example.com"])
    discard storePush(root = seedDir, message = "chore(store): seed beta")

    let cfgFile = env.configDir / "temp" / "init.lua"
    atomicWriteFile(cfgFile,
        "local temp = require('temp')\n" &
        "temp.store.repo = '" & bare & "'\n" &
        "temp.store.auto_apply = false\n")

    let freshData = env.root / "fresh-store"
    let docBefore = env.runTemp(["doctor"],
        extraEnv = @[("TEMP_DATA", freshData)])
    check docBefore.code == 0
    check "store git" in docBefore.output

    let initFromCfg = env.runTemp(["store", "init"],
        extraEnv = @[("TEMP_DATA", freshData)])
    check initFromCfg.code == 0
    check fileExists(freshData / "skills" / "beta" / "SKILL.md")

    let docAfter = env.runTemp(["doctor"],
        extraEnv = @[("TEMP_DATA", freshData)])
    check docAfter.code == 0
    check "clean" in docAfter.output
