# 4-Tab TUI

Running `temp` with no arguments (or `temp tui`) launches the interactive 4-tab terminal dashboard
over the unified store.

```sh
temp
temp tui
temp tui --snapshot
```

`--snapshot` renders a static non-interactive snapshot of the store to stdout.

## Layout

The dashboard is organized around four top-level tabs (`1 Templates · 2 Agents · 3 Skills · 4 Rules`):

| Tab | Key | What it shows |
| --- | --- | --- |
| **Templates** | `1` | store and bundled scaffolding templates, language, flavours, and description |
| **Agents** | `2` | canonical `AGENT.md` profiles and their rendered target status across tools |
| **Skills** | `3` | `SKILL.md` bundles, `agentskills.io` spec compliance, resource layout (`S/R/A`), and symlink status per tool |
| **Rules** | `4` | global and named `AGENTS.md` rule scopes |

Each row renders as a 3-line zebra card with a live preview pane on wide terminals (toggle with `v`,
or open a full-screen reader modal on narrow terminals). Pressing `Enter` on a **Template**,
**Agent**, or **Skill** drills down into its files and rendered targets; inside a **Skill**,
`Tab` / `[` / `]` switch between `All · Scripts · References · Assets · Spec`. `Esc` or `Backspace`
pops back up.

## Keys

### Navigation

| Key | Action |
| --- | --- |
| `1` / `2` / `3` / `4` | Switch tab (`Templates` · `Agents` · `Skills` · `Rules`) |
| `[` / `]` or `Tab` / `Shift-Tab` | Cycle tabs (or sub-scopes inside drill-down) |
| `j` / `k` / `↑` / `↓` | Move card selection |
| `h` / `l` / `PgUp` / `PgDn` / `b` / `f` | Previous / next page (or drill in / back) |
| `g` / `G` | Jump to first / last item |
| `Enter` | Drill into Template / Agent / Skill, or open full reader |
| `Esc` / `Backspace` | Pop drill-down layer or clear active filter |
| `J` / `K` / `Ctrl-D` / `Ctrl-U` | Scroll preview pane |
| `v` | Toggle preview pane (or open reader modal on narrow screens) |

### Editing, skills, search & sync

| Key | Action |
| --- | --- |
| `e` | Open selected template, agent, skill, or rule in `$EDITOR` |
| `a` | Create a new item in the current tab (opens directly in `$EDITOR`) |
| `d` | Delete selected store item (Yes/No confirmation) |
| `i` | Install a template or skill from a git URL, `owner/repo`, or local path |
| `u` | Update git-installed skill(s) from upstream |
| `V` | Validate & security-audit selected skill (or all skills) |
| `W` | Auto-fix selected skill (move extra fields to `metadata`, normalize `allowed-tools`, `chmod +x` scripts) |
| `D` | Show target diff (missing, outdated, shadowed, unmanaged, stale links/copies) |
| `O` | Collect unmanaged skills from target directories into the store |
| `X` | Preview `<available_skills>` XML prompt catalog |
| `p` | Apply agents, link skills, and write global rules locally |
| `A` | Apply the selected template to a target directory |
| `B` | Seed bundled templates, starter agents, and starter skills into the store |
| `S` | Open the `knot` sync menu (`knot sync temp`: all scopes, dry-run, pull, push, or specific scope) |
| `/` | Live filter the current list |
| `F` / `Ctrl-F` | Global full-text search across templates, agents, skills, and rules (`Enter` jumps, `Ctrl-E` edits) |
| `C` | Edit `~/.config/temp/init.lua` in `$EDITOR` (reloads config on exit) |
| `I` | Open `temp doctor` diagnostics modal |
| `r` | Reload store and Lua configuration |
| `?` / `q` | Toggle full help · Pop drill-down or quit |

Custom keybindings, colors, icons, starting tab, and optional `pixy` chrome can be configured in
`~/.config/temp/init.lua` — see [Configuration](./config.md).
