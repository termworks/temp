<img align="right" width="32%" src="./misc/pilot.png">

temp
====

`temp` is a focused **templates, coding agents, skills, and rules engine** backed by one plain-file
store (`~/.local/share/temp`, or `$TEMP_DATA`) — no database, no daemon, and no central server
required.

`temp` alone opens the 4-tab terminal dashboard (`1 Templates · 2 Agents · 3 Skills · 4 Rules`).
Run `temp <command> -h` for any subcommand.

## Commands

| Command | Alias | What it owns |
| --- | --- | --- |
| **`template`** | `t`, `tpl` | Lua-driven project scaffolding templates (`list`, `show`, `new`, `edit`, `rm`, `apply`, `install`, `seed`) |
| **`new`** | — | shortcut for `temp template apply TEMPLATE TARGET [options]` |
| **`agent`** | `a` | canonical `AGENT.md` profiles (`list`, `show`, `new`, `edit`, `rm`, `apply`, `seed`) across Claude Code, OpenCode, Gemini CLI / Antigravity, Codex, Muse, and Magi |
| **`skill`** | `sk` | [Agent Skills](https://agentskills.io/specification) workbench (`list`, `show`, `validate`, `audit`, `fix`, `diff`, `collect`, `check`, `prompt`, `props`, `hub`, `export`, `import`, `new`, `add-file`, `edit`, `rm`, `install`, `update`, `link`, `seed`, `--project`) |
| **`rule`** | `r` | global and named `AGENTS.md` standing rules (`show`, `edit`, `set`, `apply`, `list`, `rm`) |

**System ops**: `temp tui`, `temp search` (`find`), `temp store` (`init`, `status`, `pull`, `push`
for GitHub/git-backed stores), `temp sync` (peer-to-peer sync via `knot` QUIC pipes),
`temp backup`, `temp restore`, `temp init`, `temp config` (`cfg`), `temp doctor`,
`temp completions`.

## Quick start

```sh
temp init --seed                                    # create store + seed templates, agents, skills
temp store init --from owner/repo                   # bootstrap store from a GitHub repo + apply locally
temp store pull && temp store push                  # pull/push store across machines via git
temp new nim ~/code/mylib                           # scaffold a library (--lib is the default)
temp new zig ~/code/mytool --bin                    # scaffold a binary / CLI app (--bin)
temp template apply c ./mylib --flavour cmake       # orthogonal build-system/env flavour + --lib/--bin
temp skill install https://github.com/owner/repo    # pick and install skills with git origin tracking
temp skill validate                                 # validate skills against agentskills.io/specification
temp skill prompt                                   # emit <available_skills> XML prompt catalog
temp agent apply                                    # render agents, link skills, write global AGENTS.md
temp sync                                           # sync templates, agents, skills, rules via knot
```

## Unified store layout

```text
~/.local/share/temp/
├── temp.toml               # schema_version = 3
├── templates/<name>/       # template.lua + template files
├── agents/<name>/AGENT.md  # rendered into all installed coding tools
├── skills/<name>/SKILL.md  # symlinked directly into tool skill dirs (+ .temp-origin.json)
├── rules/<scope>/AGENTS.md # global or named standing rules
└── .local/                 # machine-local state (applied.json)
```

Configuration lives in `~/.config/temp/init.lua` (`local temp = require("temp")`; pass `--no-config`
or `TEMP_NO_CONFIG=1` to bypass).

## Development

```sh
nix develop .#ci
oslo make build             # static musl ./temp
oslo make test
oslo make verify            # fmt-check + check + test
```

## License

MIT. See [LICENSE.md](LICENSE.md).
