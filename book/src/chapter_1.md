# Introduction

`temp` is a focused **templates, coding agents, skills, and rules engine**. It keeps your project
scaffolding templates, canonical coding-agent profiles, reusable skills, and `AGENTS.md` rules in
one plain-file store (`~/.local/share/temp`, or `$TEMP_DATA`) — with no database, no daemon, and no
central server required.

The tool is implemented in Nim with an embedded Lua 5.4 configuration and template runtime, and it
is completely language-neutral: templates scaffold Go, Rust, Nim, Python, C, C++, Zig, OCaml, D,
Haskell, Crystal, Vala, Odin, V, C3, Carbon, Mojo, or any custom stack you add.

## Core commands

- `temp template ...` (`t`, `tpl`) — list, inspect, create, edit, install, seed, and apply templates
- `temp new TEMPLATE TARGET [options]` — shortcut for `temp template apply`
- `temp agent ...` (`a`) — manage `AGENT.md` profiles and apply them across installed coding tools
- `temp skill ...` (`sk`) — manage, install, update, and symlink `SKILL.md` bundles
- `temp rule ...` (`r`) — manage global and named `AGENTS.md` standing rules
- `temp search QUERY` (`find`) — full-text search across templates, agents, skills, and rules
- `temp sync` — peer-to-peer store sync over `knot` QUIC pipes (`knot sync temp`)
- `temp tui` — 4-tab terminal dashboard

System utilities: `temp init`, `temp config`, `temp doctor`, and `temp completions`.

Running `temp` with no arguments opens the TUI.
