## Tests for agents, skills, rules, and local tool application.

import std/[os, strutils, unittest]

import ../src/temp/agents/apply
import ../src/temp/agents/render
import ../src/temp/agents/rules
import ../src/temp/agents/skills
import ./test_support

suite "agents, skills, and rules":
  test "render AGENT.md for all 6 tools including Magi":
    let raw = """---
name: critic
description: Cold-eyes diff critic
model: opus
thinking: high
mode: plan
memory: none
agents: []
skills: [review-spec, drift]
tools:
  allow: [read, grep, glob, bash(git diff *)]
  deny: [edit, write, bash(rm *)]
default: ask
---

Review diffs ruthlessly.
"""
    let prof = parseAgentProfile(raw, "critic")
    check prof.name == "critic"
    check prof.mode == "plan"
    check prof.thinking == "high"
    check prof.stateless
    check prof.hasAgents and prof.agents.len == 0

    let targets = renderAllTargets(prof)
    check targets.len == 6

    let magi = toMagi(prof)
    check magi.relPath == ".config/magi/profiles/critic.md"
    check "mode: plan" in magi.content
    check "model: deep" in magi.content
    check "thinking: high" in magi.content
    check "memory: none" in magi.content
    check "skills_preload: [review-spec, drift]" in magi.content
    check "agents: []" in magi.content
    check "write:*" in magi.content

    let claude = toClaude(prof)
    check claude.relPath == ".claude/agents/critic.md"
    check "disallowedTools:" in claude.content

    let codex = toCodex(prof)
    check "# Written by temp from AGENT.md." in codex.content

  test "create agents & skills, link directly, and apply rules safely":
    let env = newTestEnv("agents-apply")
    defer: env.cleanup()

    putEnv("HOME", env.home)
    putEnv("TEMP_SKILL_TARGETS", env.home / ".claude/skills:" & env.home / ".config/magi/skills")
    createDir(env.home / ".claude")
    createDir(env.home / ".config/magi")

    saveAgent("critic", StarterAgent.replace("$name", "critic").replace(
        "$description", "Stateless reviewer"), env.dataDir)
    saveAgent("architect", StarterAgent.replace("$name", "architect").replace(
        "$description", "System architect"), env.dataDir)
    createDir(env.dataDir / "skills" / "spec")
    writeFile(env.dataDir / "skills" / "spec" / "SKILL.md",
        "---\nname: spec\ndescription: Draft a design spec\n---\n\nWrite specs.\n")
    createDir(env.dataDir / "skills" / "drift")
    writeFile(env.dataDir / "skills" / "drift" / "SKILL.md",
        "---\nname: drift\ndescription: Audit spec drift\n---\n\nCheck drift.\n")

    writeRule("global", "# Global Agent Rules\nBe concise.\n", env.dataDir)
    writeFile(env.home / ".claude/CLAUDE.md", "# User custom file\n")

    let rep = applyAll(root = env.dataDir)
    check rep.agentsWritten >= 2
    check rep.skillsLinked >= 4
    check fileExists(env.home / ".config/magi/profiles/critic.md")
    check fileExists(env.home / ".config/magi/AGENTS.md")
    check symlinkExists(env.home / ".config/magi/skills/spec")
    check readFile(env.home / ".claude/CLAUDE.md") == "# User custom file\n"
    check rep.rulesLeft.len == 1
    check not deleteAgent("../escape", env.dataDir)
    check not deleteSkill("../escape", env.dataDir)
    check not deleteRule("../escape", env.dataDir)
