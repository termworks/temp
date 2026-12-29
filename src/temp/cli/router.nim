## Canonical CLI router for templates, agents, skills, rules, and system ops.

import std/[os, strutils]

import ../core/config
import ../core/meta
import ../core/ui
import ./agent_cmd
import ./help
import ./knot_adapter
import ./system_cmd
import ./template_cmd

proc dispatchCommand*(command: string; argsIn: seq[string]) =
  var args = argsIn
  if command notin ["config", "cfg", "help", "completions", "completion"]:
    discard appConfig()
  case command
  of "template", "t", "tpl", "templates":
    handleTemplateSub(args)
  of "new":
    handleNewShortcut(args)
  of "agent", "a", "agents":
    handleAgent(args)
  of "skill", "sk", "skills":
    args.insert("skill", 0)
    handleAgent(args)
  of "rule", "r", "rules":
    args.insert("rule", 0)
    handleAgent(args)
  of "search", "find":
    handleSearch(args)
  of "init":
    handleInit(args)
  of "store", "st":
    handleStore(args)
  of "config", "cfg":
    handleConfig(args)
  of "doctor":
    handleDoctor(args)
  of "backup":
    handleBackup(args)
  of "restore":
    handleRestore(args)
  of "completions", "completion":
    handleCompletions(args)
  of "help":
    handleHelpCommand(args)
  of "sync":
    handleSync(args)
  else:
    die("Unknown command: " & command & " (run `temp --help`)", 2)

proc main*(argsIn: seq[string] = @[]) =
  var args = if argsIn.len > 0: argsIn else: commandLineParams()
  if args.len == 0 or args[0] in ["-h", "--help"]:
    showHelp()
    return
  if args[0] in ["-V", "--version"]:
    echo Version
    return
  if args[0] == "--about":
    echo About
    return
  if args[0] == "help":
    args.delete(0)
    if args.len == 0 or args[0].startsWith("-"):
      handleHelpCommand(args)
      return
    let target = args[0]
    args.delete(0)
    args.add("--help")
    dispatchCommand(target, args)
    return
  let command = args[0]
  args.delete(0)
  dispatchCommand(command, args)
