## Tests for Lua config, CLI router, 4-tab geto-style TUI, drill-down, $EDITOR, and sync menus.

import std/[os, strutils, unittest]

import boba

import ../src/temp/agents/render as agentRender
import ../src/temp/agents/rules as agentRules
import ../src/temp/core/config
import ../src/temp/core/fs
import ../src/temp/core/paths
import ../src/temp/templates/templates
import ../src/temp/tui/actions
import ../src/temp/tui/app
import ../src/temp/tui/model
import ../src/temp/tui/overlay
import ../src/temp/tui/render
import ../src/temp/tui/state
import ./test_support

proc keyMsg(s: string): Msg =
  case s
  of "enter": KeyPressMsg(key: Key(code: KeyEnter))
  of "esc": KeyPressMsg(key: Key(code: KeyEscape))
  of "tab": KeyPressMsg(key: Key(code: KeyTab))
  of "backspace": KeyPressMsg(key: Key(code: KeyBackspace))
  of "down": KeyPressMsg(key: Key(code: KeyDown))
  of "up": KeyPressMsg(key: Key(code: KeyUp))
  of "right": KeyPressMsg(key: Key(code: KeyRight))
  of "left": KeyPressMsg(key: Key(code: KeyLeft))
  of " ": KeyPressMsg(key: Key(code: KeySpace, text: " "))
  else:
    let ch = if s.len > 0: int32(s[0].ord) else: int32(0)
    KeyPressMsg(key: Key(code: ch, text: s))

proc sendKeys(app: TempApp; keys: openArray[string]): Cmd =
  var last: Cmd = nil
  for k in keys:
    let (_, c) = Model(app).update(keyMsg(k))
    if c != nil: last = c
  last

suite "config and 4-tab temp TUI":
  test "temp config init, check, path, and apply hooks":
    let env = newTestEnv("cfg")
    defer: env.cleanup()

    let r1 = env.runTemp(["config", "init"])
    check r1.code == 0
    let r2 = env.runTemp(["config", "check"])
    check r2.code == 0
    check "Config OK" in r2.output

    let hookLog = env.root / "hook.txt"
    writeFile(env.configDir / "temp" / "init.lua",
        """
local temp = require("temp")
temp.on.apply(function(ctx)
  local f = io.open(""" & "\"" & hookLog & "\"" & """, "w")
  f:write(ctx.template .. ":" .. ctx.name)
  f:close()
end)
""")
    let tplSrc = env.root / "nim-tpl"
    createDir(tplSrc)
    writeFile(tplSrc / "template.lua",
        "local temp = require('temp')\ntemp.template('nim', { description = 'Nim', language = 'nim' })\n")
    writeFile(tplSrc / "main.nim", "echo \"{{name}}\"\n")
    discard installTemplate(tplSrc, root = env.dataDir)

    let target = env.root / "hooked_app"
    let r3 = env.runTemp(["new", "nim", target, "--no-git"])
    check r3.code == 0
    check fileExists(hookLog)
    check readFile(hookLog) == "nim:hooked_app"

  test "4-tab 3-line cards, drill-down, $EDITOR resolution, modals, and search":
    let env = newTestEnv("tui")
    defer: env.cleanup()
    discard ensureStoreLayout(env.dataDir)

    atomicWriteFile(templatesDir(env.dataDir) / "fol" / "template.lua",
        "local temp = require('temp')\ntemp.template('fol', { description = 'FOL lib', language = 'fol' })\n")
    atomicWriteFile(templatesDir(env.dataDir) / "fol" / "build.fol", "// build\n")
    agentRender.saveAgent("critic", StarterAgent.replace("$name",
        "critic").replace("$description", "Stateless reviewer"), env.dataDir)
    atomicWriteFile(skillsDir(env.dataDir) / "caveman" / "SKILL.md",
        "---\nname: caveman\ndescription: Short replies\n---\n\nBe terse.\n")
    atomicWriteFile(skillsDir(env.dataDir) / "caveman" / "scripts" / "check.sh",
        "#!/bin/sh\necho ok\n")
    agentRules.writeRule("global", "# Global rules\n\nUse built-in tools.\n",
        env.dataDir)

    let snap = loadTuiSnapshot(env.dataDir)
    let txt = renderSnapshot(snap)
    check "Templates:" in txt
    check "Agents:" in txt
    check "Skills:" in txt
    check "Rules:" in txt

    let app = newTempApp(snap, pkTemplates, width = 132, height = 34)

    let frame = stripAnsi(renderDashboard(app))
    check "temp · Templates" in frame
    check "1 Templates" in frame
    check "2 Agents" in frame
    check "3 Skills" in frame
    check "4 Rules" in frame
    check "e edit" in frame

    # Drill into Template (Layer 2: Files)
    discard sendKeys(app, ["enter"])
    check app.inDrill()
    check app.currentDrill().kind == dkTemplate
    let tplFrame = stripAnsi(renderDashboard(app))
    check "temp › Templates ›" in tplFrame
    check "template.lua" in tplFrame
    discard sendKeys(app, ["esc"])
    check not app.inDrill()

    # Switch to Agents (tab 2) and drill into Source & Targets
    discard sendKeys(app, ["2"])
    check app.pillar == pkAgents
    let agentFrame = stripAnsi(renderDashboard(app))
    check "critic" in agentFrame
    check "Stateless reviewer" in agentFrame
    discard sendKeys(app, ["enter"])
    check app.inDrill()
    check app.currentDrill().kind == dkAgent
    check "AGENT.md" in stripAnsi(renderDashboard(app))
    discard sendKeys(app, ["esc"])

    # Switch to Skills (tab 3) -> drill into skill files -> edit in $EDITOR
    discard sendKeys(app, ["3"])
    check app.pillar == pkSkills
    let skillFrame = stripAnsi(renderDashboard(app))
    check "caveman" in skillFrame
    check "Short replies" in skillFrame

    discard sendKeys(app, ["enter"])
    check app.inDrill()
    check app.currentDrill().kind == dkSkill
    check app.currentDrill().scopes.len == 5
    let filesFrame = stripAnsi(renderDashboard(app))
    check "SKILL.md" in filesFrame
    check "scripts/check.sh" in filesFrame
    check "Scripts" in filesFrame
    check "References" in filesFrame
    check "Assets" in filesFrame
    check "Spec" in filesFrame

    # V opens spec validation modal and X opens <available_skills> XML modal
    discard sendKeys(app, ["V"])
    check app.mode == modeOverlay
    check "Skill Validation" in stripAnsi(Model(app).view().content)
    discard sendKeys(app, ["esc", "X"])
    check app.mode == modeOverlay
    check "<available_skills>" in stripAnsi(Model(app).view().content)
    discard sendKeys(app, ["esc"])

    let editCmd = sendKeys(app, ["e"])
    check editCmd != nil
    let editMsg = editCmd()
    check editMsg of ExecMsg
    let em = ExecMsg(editMsg)
    check em.args.len >= 1
    check em.args[^1].endsWith("caveman/SKILL.md")

    let (edExe, edArgs) = resolveEditorCmd("/tmp/test.md", "code --wait")
    check edExe == "code"
    check edArgs == @["--wait", "/tmp/test.md"]

    # Sync menu opens over dimmed backdrop
    discard sendKeys(app, ["esc", "S"])
    check app.mode == modeMenu
    check app.menu.kind == menuSync
    let syncView = stripAnsi(Model(app).view().content)
    check "Sync temp store" in syncView
    check "Dry-run preview" in syncView
    discard sendKeys(app, ["esc"])
    check app.mode == modeMain

    # Global full-text search finds rule content across store
    let hits = runGlobalSearch("built-in tools", env.dataDir)
    check hits.len >= 1
    check hits[0].kind == "rule"

    # Confirm delete modal uses Yes/No pills (defaults to No) and cancels safely
    discard sendKeys(app, ["d"])
    check app.mode == modeConfirm
    check not app.confirm.yesFocused
    let confView = stripAnsi(Model(app).view().content)
    check "Yes" in confView
    check "No" in confView
    discard sendKeys(app, ["n"])
    check app.mode == modeMain

    # Full help toggle renders all 3 columns
    discard sendKeys(app, ["?"])
    check app.showFullHelp
    let helpFrame = stripAnsi(renderDashboard(app))
    check "Navigation" in helpFrame
    check "Editing & Actions" in helpFrame
    check "Sync & System" in helpFrame
    discard sendKeys(app, ["?"])
    check not app.showFullHelp

    # Live filter mode filters cards cleanly and Esc clears
    discard sendKeys(app, ["/", "c", "a", "v", "enter"])
    check app.mode == modeMain
    check app.filter == "cav"
    check filteredItems(app).len == 1
    discard sendKeys(app, ["esc"])
    check app.filter == ""

    # Switch to Rules (tab 4)
    discard sendKeys(app, ["4"])
    check app.pillar == pkRules
    check "global" in stripAnsi(renderDashboard(app))

    # CLI snapshot and search work cleanly
    let cliSnap = env.runTemp(["tui", "--snapshot"])
    check cliSnap.code == 0
    check "Templates:" in cliSnap.output
    check "Agents:" in cliSnap.output
    check "Skills:" in cliSnap.output
    check "Rules:" in cliSnap.output

    let cliSearch = env.runTemp(["search", "terse"])
    check cliSearch.code == 0
    check "caveman" in cliSearch.output

  test "temp.tui.keys custom keybindings dispatch in TUI":
    let env = newTestEnv("tui-keys")
    defer: env.cleanup()
    discard ensureStoreLayout(env.dataDir)
    createDir(env.configDir / "temp")
    writeFile(env.configDir / "temp" / "init.lua", """
local temp = require("temp")
temp.tui.keys["d"] = false
temp.tui.keys["x"] = function(ctx)
  return { message = "custom:" .. ctx.pillar }
end
temp.tui.keys["z"] = function(ctx)
  return { tab = "rules" }
end
""")
    putEnv("XDG_CONFIG_HOME", env.configDir)
    reloadAppConfig()
    defer:
      delEnv("XDG_CONFIG_HOME")
      reloadAppConfig()

    let app = newTempApp(loadTuiSnapshot(env.dataDir), pkTemplates, width = 120,
        height = 30)
    discard sendKeys(app, ["d"])
    check app.mode == modeMain
    discard sendKeys(app, ["x"])
    check app.message == "custom:templates"
    discard sendKeys(app, ["z"])
    check app.pillar == pkRules
