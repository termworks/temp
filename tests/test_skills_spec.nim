## Tests for Agent Skills specification (https://agentskills.io/specification).

import std/[json, os, strutils, tables, unittest]

import ../src/temp/agents/skills
import ../src/temp/core/fs
import ./test_support

suite "Agent Skills specification (agentskills.io)":
  test "name validation enforces spec character, length, and hyphen rules":
    check validSkillName("pdf-processing").ok
    check validSkillName("a").ok
    check validSkillName("skill-2-beta").ok
    check not validSkillName("").ok
    check not validSkillName("PDF-Processing").ok
    check not validSkillName("my_skill").ok
    check not validSkillName("my.skill").ok
    check not validSkillName("-leading").ok
    check not validSkillName("trailing-").ok
    check not validSkillName("double--hyphen").ok
    check not validSkillName(repeat('a', 65)).ok
    check sanitizeSkillName("My_Cool.Skill--2!") == "my-cool-skill-2"

  test "parseSkillMd parses all 6 official frontmatter fields":
    let md = """---
name: pdf-processing
description: >
  Extract text and tables from PDF files, fill forms, and merge documents.
  Use when working with PDF files or document extraction.
license: Apache-2.0
compatibility: Requires python3 and poppler-utils on PATH
metadata:
  author: acme-org
  version: "1.2.0"
allowed-tools: Bash(git:*) Bash(pdftotext *) Read
---

# PDF Processing

See [API guide](references/api.md) and run [extract](scripts/extract.sh).
"""
    let spec = parseSkillMd(md)
    check spec.hasFrontmatter
    check spec.name == "pdf-processing"
    check "Extract text and tables from PDF files" in spec.description
    check "Use when working with PDF files" in spec.description
    check spec.license == "Apache-2.0"
    check spec.compatibility == "Requires python3 and poppler-utils on PATH"
    check spec.metadata["author"] == "acme-org"
    check spec.metadata["version"] == "1.2.0"
    check spec.allowedTools == @["Bash(git:*)", "Bash(pdftotext *)", "Read"]
    check spec.extraFields.len == 0
    check extractRelativeRefs(spec.body) == @["references/api.md", "scripts/extract.sh"]

  test "validateSkill catches spec errors, broken refs, non-exec scripts, and oversized bodies":
    let env = newTestEnv("skills-spec-validate")
    defer: env.cleanup()

    let badDir = env.root / "wrong-folder"
    let badMd = "---\nname: Bad_Name\ndescription: " & repeat('x', 1025) &
        "\ncompatibility: " & repeat('c', 501) &
        "\nunknown-key: nope\n---\n\nSee [missing](references/nope.md).\n"
    atomicWriteFile(badDir / "SKILL.md", badMd)
    atomicWriteFile(badDir / "scripts" / "run.sh", "#!/bin/sh\necho hi\n")
    let badVal = validateSkill(badDir)
    check not badVal.ok()
    check badVal.errors.len >= 5
    check badVal.warnings.len >= 2

    let bigDir = env.root / "big-skill"
    var bigBody = ""
    for i in 1 .. 520:
      bigBody.add("Line " & $i & " of instructions.\n")
    atomicWriteFile(bigDir / "SKILL.md",
        "---\nname: big-skill\ndescription: A large skill used when testing progressive disclosure limits.\n---\n\n" & bigBody)
    let bigVal = validateSkill(bigDir)
    check bigVal.ok()
    check not bigVal.strictOk()
    check bigVal.warnings.len >= 1

  test "scaffoldSkill, createSkillFile, validate, props, and XML prompt CLI":
    let env = newTestEnv("skills-spec-cli")
    defer: env.cleanup()

    let rNew = env.runTemp([
      "skill", "new", "data-audit",
      "Audit datasets and schemas for consistency. Use when checking data quality.",
      "--license", "MIT",
      "--compatibility", "Requires python3",
      "--allowed-tools", "Bash(python3 *) Read",
      "--author", "tester",
      "--version", "1.0",
      "--full",
    ])
    check rNew.code == 0

    let rFile = env.runTemp(["skill", "add-file", "data-audit",
        "scripts/check.sh"])
    check rFile.code == 0
    let scriptPath = env.dataDir / "skills" / "data-audit" / "scripts" / "check.sh"
    check fileExists(scriptPath)
    check fpUserExec in getFilePermissions(scriptPath)

    let rVal = env.runTemp(["skill", "validate", "data-audit", "--strict", "--json"])
    check rVal.code == 0
    let arr = parseJson(rVal.output)
    check arr.len == 1
    check arr[0]["strict_ok"].getBool()

    let rProps = env.runTemp(["skill", "props", "data-audit"])
    check rProps.code == 0
    let props = parseJson(rProps.output)
    check props["name"].getStr() == "data-audit"
    check props["license"].getStr() == "MIT"
    check props["metadata"]["version"].getStr() == "1.0"
    check props["allowed-tools"].getStr() == "Bash(python3 *) Read"

    let rXml = env.runTemp(["skill", "prompt", "data-audit"])
    check rXml.code == 0
    check "<available_skills>" in rXml.output
    check "<name>data-audit</name>" in rXml.output
    check "<location>" in rXml.output
    check "data-audit/SKILL.md</location>" in rXml.output

  test "skill fix repairs frontmatter & scripts and export/import round-trips .skill archives":
    let env = newTestEnv("skills-fix-archive")
    defer: env.cleanup()

    let skDir = env.dataDir / "skills" / "demo-fix"
    atomicWriteFile(skDir / "SKILL.md", """---
name: Demo_Fix
version: 2.1.0
description: Demo skill for testing automated agentskills.io repair and archive round-trip.
license: MIT
allowed-tools:
  - Read
  - Grep
---

# Demo Fix

Keep this body intact.
""")
    atomicWriteFile(skDir / "scripts" / "run.sh", "#!/bin/sh\necho ok\n")
    check not validateSkill(skDir).ok()

    let rFix = env.runTemp(["skill", "fix", "demo-fix"])
    check rFix.code == 0
    let afterVal = validateSkill(skDir)
    check afterVal.strictOk()
    check afterVal.spec.name == "demo-fix"
    check afterVal.spec.metadata["version"] == "2.1.0"
    check afterVal.spec.allowedTools == @["Read", "Grep"]
    check "Keep this body intact." in afterVal.spec.body
    check fpUserExec in getFilePermissions(skDir / "scripts" / "run.sh")

    let archive = env.root / "demo-fix.skill"
    let rExp = env.runTemp(["skill", "export", "demo-fix", archive])
    check rExp.code == 0
    check fileExists(archive)

    let rRm = env.runTemp(["skill", "rm", "demo-fix"])
    check rRm.code == 0
    check not dirExists(skDir)

    let rImp = env.runTemp(["skill", "import", archive, "--no-link"])
    check rImp.code == 0
    check dirExists(skDir)
    check validateSkill(skDir).strictOk()
    check fpUserExec in getFilePermissions(skDir / "scripts" / "run.sh")
