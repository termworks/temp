## Top-level help, command reference, and shell completions for temp.

import std/strutils

import ../core/cliargs
import ../core/ui

proc commandLine(name, alias, description: string): string =
  let label = if alias.len > 0: name & " " & mute(alias) else: name
  "  " & padRight(accent(label), 18) & description

proc showHelp*() =
  echo heading("temp", "templates, coding agents, skills, and rules engine")
  echo ""
  let usageOpts = mute(" [subcommand] [options]")
  let usageHint = mute("   ·   temp alone opens the TUI")
  echo "  " & mute("usage") & "  temp " & info("<command>") & usageOpts & usageHint
  echo ""
  echo strong("Core:")
  echo commandLine("template", "t", "project templates (list, show, apply, new, edit, install, seed)")
  echo commandLine("new", "", "scaffold a directory from a template (alias for `temp template apply`)")
  echo commandLine("agent", "a", "agent profiles, skills, rules, and applying to coding tools")
  echo commandLine("skill", "sk", "reusable coding-agent skills (alias for `temp agent skill`)")
  echo commandLine("rule", "r", "global and named AGENTS.md rules (alias for `temp agent rule`)")
  echo ""
  echo strong("System:")
  echo commandLine("tui", "", "open the 4-tab terminal dashboard")
  echo commandLine("search", "find", "full-text search across templates, agents, skills, and rules")
  echo commandLine("sync", "", "sync temp store across peers via knot QUIC pipes")
  echo commandLine("store", "st", "git-backed store operations (init, status, pull, push)")
  echo commandLine("init", "", "initialize the temp store (optional --seed)")
  echo commandLine("config", "cfg", "inspect, validate, scaffold, or edit ~/.config/temp/init.lua")
  echo commandLine("doctor", "", "check dependencies, store health, and coding tools")
  echo commandLine("backup", "", "snapshot the unified temp store to a .tar.gz archive")
  echo commandLine("restore", "", "restore the temp store from a backup archive")
  echo commandLine("completions", "", "generate bash, zsh, or fish shell completions")
  echo ""
  echo mute("  temp <cmd> -h  or  temp help <cmd>  ·  --no-config  ·  -V, --version")

proc commandReferenceMarkdown*(): string =
  """# temp command reference

## Core

### `temp template` (`t`, `tpl`) & `temp new`
- `temp new TEMPLATE TARGET [options]` — scaffold a directory from a template
- `temp template list|show|new|edit|rm|apply|install|seed` — project scaffolding templates

### `temp agent` (`a`)
- `temp agent list|show|new|edit|rm|seed` — canonical `AGENT.md` profiles
- `temp agent apply [--notes]` — render profiles, link skills, and place rules locally
- `temp skill` (`sk`) — `list|show|validate|audit|fix|diff|collect|check|prompt|props|hub|export|import|new|edit|add-file|rm|install|update|link|seed`
- `temp rule` (`r`) — `show|edit|set|apply|list|rm`

## System
- `temp tui` — 4-tab terminal dashboard
- `temp search QUERY` — full-text search across templates, agents, skills, and rules
- `temp sync` — peer-to-peer sync via `knot` QUIC pipes
- `temp store init|status|pull|push` — git-backed store sync (GitHub / git remote)
- `temp init [--seed]` — initialize store layout
- `temp config [show|path|check|init|edit]` — manage `~/.config/temp/init.lua`
- `temp doctor` — system diagnostics
- `temp backup [OUTFILE|--list]` & `temp restore ARCHIVE [--force]` — store snapshots
- `temp completions <bash|zsh|fish>` — shell completions
"""

proc handleHelpCommand*(argsIn: seq[string]) =
  var args = argsIn
  discard popFlag(args, ["-h", "--help"])
  let md = popFlag(args, ["--man", "--markdown"])
  rejectUnknownOptions(args)
  if md:
    echo commandReferenceMarkdown()
  else:
    showHelp()

proc handleCompletions*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    echo "Usage: temp completions <bash|zsh|fish>"
    return
  rejectUnknownOptions(args)
  let top = "template new agent skill rule search tui sync store init config doctor backup restore completions help"
  case args[0].toLowerAscii()
  of "bash":
    echo """_temp_complete() {
  local cur="${COMP_WORDS[COMP_CWORD]}"
  local prev="${COMP_WORDS[1]}"
  if [[ $COMP_CWORD -eq 1 ]]; then
    COMPREPLY=( $(compgen -W """ & "\"" & top & "\"" & """ -- "$cur") )
    return
  fi
  case "$prev" in
    template|t|tpl) COMPREPLY=( $(compgen -W "list show new edit rm apply install seed" -- "$cur") ) ;;
    agent|a) COMPREPLY=( $(compgen -W "list show new edit rm apply seed skill rule" -- "$cur") ) ;;
    skill|sk) COMPREPLY=( $(compgen -W "list show validate audit fix diff collect check prompt props hub export import new edit add-file rm install update link seed" -- "$cur") ) ;;
    rule|r) COMPREPLY=( $(compgen -W "show edit set apply list rm" -- "$cur") ) ;;
    store|st) COMPREPLY=( $(compgen -W "init status pull push" -- "$cur") ) ;;
    config|cfg) COMPREPLY=( $(compgen -W "show path check init edit" -- "$cur") ) ;;
  esac
}
complete -F _temp_complete temp"""
  of "zsh":
    echo """#compdef temp
_temp() {
  local -a cmds
  cmds=(
    'template:project scaffolding templates'
    'new:scaffold a directory from a template'
    'agent:agent profiles, skills, rules'
    'skill:reusable coding-agent skills'
    'rule:global and named AGENTS.md rules'
    'search:full-text search across the store'
    'tui:4-tab terminal dashboard'
    'sync:sync store via knot'
    'store:git-backed store operations (init, status, pull, push)'
    'init:initialize store'
    'config:manage init.lua'
    'doctor:system diagnostics'
    'backup:snapshot the temp store'
    'restore:restore a store backup'
    'completions:shell completions'
  )
  _describe 'command' cmds
}
compdef _temp temp"""
  of "fish":
    echo """complete -c temp -f
complete -c temp -n "__fish_use_subcommand" -a "template" -d "Project scaffolding templates"
complete -c temp -n "__fish_use_subcommand" -a "new" -d "Scaffold a directory from a template"
complete -c temp -n "__fish_use_subcommand" -a "agent" -d "Agent profiles, skills, rules"
complete -c temp -n "__fish_use_subcommand" -a "skill" -d "Reusable coding-agent skills"
complete -c temp -n "__fish_use_subcommand" -a "rule" -d "Global and named AGENTS.md rules"
complete -c temp -n "__fish_use_subcommand" -a "search tui sync store init config doctor backup restore completions" """
  else:
    die("Unsupported shell: " & args[0] & " (use bash, zsh, or fish)", 2)
