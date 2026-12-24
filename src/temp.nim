## Top-level binary entrypoint for temp.

import std/os

import temp/cli/router
import temp/core/config
import temp/tui/app as tui

when isMainModule:
  var args: seq[string]
  var noConfig = false
  var stopGlobal = false
  for arg in commandLineParams():
    if not stopGlobal and arg == "--":
      stopGlobal = true
      args.add(arg)
    elif not stopGlobal and arg == "--no-config":
      noConfig = true
    else:
      args.add(arg)
  setNoConfig(noConfig)

  if args.len == 0 or args[0] in ["tui", "ui", "dashboard"]:
    if args.len > 0:
      args.delete(0)
    tui.runTui(args)
  elif args.len >= 2 and args[0] == "help" and args[1] in ["tui", "ui", "dashboard"]:
    tui.tuiHelp()
  else:
    router.main(args)
