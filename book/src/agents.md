# Agents, skills, and rules

`temp` manages one canonical set of coding-agent configuration in `~/.local/share/temp` (or
`$TEMP_DATA`) and applies it across every installed tool on your machine: Claude Code, OpenCode,
Gemini CLI / Antigravity, Codex, Muse, and Magi.

## Agent profiles

An agent profile lives at `~/.local/share/temp/agents/<name>/AGENT.md` with YAML frontmatter
(`name`, `description`, `model`, `thinking`, `mode`, `memory` / `stateless`, `agents`, `skills`,
`tools.allow`, `tools.ask`, `tools.deny`, `default`) and a Markdown prompt body.

Magi profiles are rendered directly into `~/.config/magi/profiles/<name>.md` (honoring `mode`,
`thinking`, `memory: none` / `stateless: true`, `skills_preload`, `agents`, and Magi grant
shorthands).

```sh
temp agent list
temp agent show reviewer
temp agent show reviewer --render claude
temp agent new reviewer "Reviews diffs for bugs"
temp agent edit reviewer
temp agent rm reviewer
temp agent seed
temp agent apply --notes
```

`temp agent apply` renders each profile into every installed tool's native format, refreshes skill
symlinks, and writes global rules. Where a tool cannot express a rule, the stricter reading wins
and is reported with `--notes`.

## Skills (Agent Skills specification)

`temp` implements the open [Agent Skills specification](https://agentskills.io/specification).
Each skill is a directory under `~/.local/share/temp/skills/<name>/` containing a required
`SKILL.md` (YAML frontmatter + Markdown instructions) and optional progressive-disclosure folders:

```text
~/.local/share/temp/skills/<name>/
├── SKILL.md        # Required: YAML frontmatter + instructions (recommended <= 500 lines / < 5,000 tokens)
├── scripts/        # Optional: executable scripts (+x preserved on install and auto-set by add-file)
├── references/     # Optional: detailed documentation loaded on demand
└── assets/         # Optional: templates, schemas, and static resources
```

### Supported `SKILL.md` frontmatter

| Field | Required | Spec constraints |
| --- | --- | --- |
| `name` | Yes | 1–64 chars, lowercase `a-z`, `0-9`, `-` only; no leading/trailing `-` or `--`; must match directory name |
| `description` | Yes | 1–1,024 chars; describes what the skill does and when to activate it |
| `license` | No | License identifier (e.g. `MIT`, `Apache-2.0`) or bundled license reference |
| `compatibility` | No | Max 500 chars; environment, tool, package, or network requirements |
| `metadata` | No | Key-value string map (e.g. `author`, `version`) |
| `allowed-tools` | No | Experimental space-delimited list of pre-approved tools |

### Commands

```sh
temp skill list [--raw|--json]                           # list skills, spec & audit status, layout (S/R/A), targets
temp skill show NAME [--json]                            # inspect frontmatter, budget, audit, origin, and files
temp skill validate [NAME|PATH...] [--strict] [--json]   # validate against agentskills.io/specification
temp skill audit [NAME|PATH...] [--block LEVEL] [--json] # security scan (prompt injection, exfil, stealth Unicode)
temp skill fix [NAME|PATH...] [--dry-run]                # auto-fix frontmatter metadata, name, allowed-tools, script +x
temp skill diff [--json]                                 # compare store skills against all target directories
temp skill collect [--dry-run] [--force] [--target DIR]  # pull unmanaged target skills into store and replace with links
temp skill check [NAME...] [--diff] [--offline] [--json] # detect local edits & upstream git drift without modifying
temp skill prompt [NAME...] [--format xml|markdown|json] # emit <available_skills> catalog for system prompts
temp skill props NAME|PATH                               # print parsed SKILL.md frontmatter as JSON
temp skill hub [list|search QUERY] [--hub SRC]           # list or search configured skill hubs
temp skill export NAME [FILE.skill]                      # package a skill into a portable .skill archive
temp skill import ARCHIVE [--name N] [--force]           # import skill(s) from a .skill / .tar.gz archive
temp skill new my-skill "Description" --license MIT --full
temp skill add-file my-skill scripts/check.sh            # create script (+x), reference, or asset file
temp skill edit my-skill [FILE]                          # edit SKILL.md or any bundled file in $EDITOR
temp skill install https://github.com/owner/repo         # interactive picker + security audit + spec check
temp skill install owner/repo --all --exclude "wip-*"    # batch install with glob filters
temp skill update [NAME...]                              # refresh git-installed skills from upstream
temp skill link [--dry-run]                              # sync skills (symlink or copy mode) into targets
temp skill rm my-skill
temp skill seed
```

### Security audit, ignore filters, categories & project mode

- **Security audit**: `temp skill install`, `import`, `update`, and `collect` automatically run the
  built-in scanner (`unicode-stealth`, `prompt-override`, `pipe-to-shell`, `credential-exfil`,
  `destructive-cmd`, `persistence-write`, `obfuscated-exec`, `symlink-escape`,
  `hidden-html-directive`, `privilege-escalation`) and block `critical` findings by default (pass
  `--skip-audit` to override, or configure `temp.skills.audit` in `init.lua`).
- **`.skillignore`**: place glob patterns (`draft-*`, `experimental/**`) in `.skillignore` (or
  `.skillignore.local`) at the store root or inside a remote repo to skip skills during discovery
  and target syncing.
- **Category folders**: skills can be grouped one level deep (`skills/writing/humanizer/SKILL.md`)
  and are automatically flattened when linked/copied into tool targets.
- **Per-target modes & filters**: entries in `temp.skills.targets` accept either a path string or a
  table `{ path = "...", mode = "symlink"|"copy", include = {...}, exclude = {...} }`.
- **Project-local skills (`-p` / `--project`)**: pass `--project` to any `temp skill` command to
  manage repo-scoped skills under `<repo>/.agents/skills` and sync into repo-local tool dirs.
- **Store backups**: `temp backup [OUTFILE]` / `temp backup --list` snapshots the entire store into
  `.local/backups/`; `temp restore ARCHIVE [--force]` restores it safely.

`temp skill validate` checks all required frontmatter fields, name/directory matching, character and
length limits, unexpected frontmatter keys, progressive-disclosure budgets (`<= 500` lines,
`< 5,000` estimated tokens), broken relative links to `scripts/` / `references/` / `assets/`, and
missing `+x` permissions on scripts. Pass `--strict` to fail on warnings too.

`temp skill prompt` emits the standard `<available_skills>` XML catalog block (or `--format markdown`
/ `--format json`) for Tier-1 progressive disclosure in any agent runtime.

Git-installed skills record their upstream URL, ref, subpath, and selected files in
`.temp-origin.json` inside the skill folder so `temp skill update` can refresh them cleanly.

Skills are symlinked directly from `~/.local/share/temp/skills/<name>` into `~/.claude/skills`,
`~/.codex/skills`, `~/.agents/skills`, and `~/.config/magi/skills`. Override target directories
with `TEMP_SKILL_TARGETS` (colon-separated) or `temp.skills.targets` in `init.lua`.

## Rules

Standing instructions live under `~/.local/share/temp/rules/<scope>/AGENTS.md`:

```sh
temp rule list                 # list all rule scopes in store
temp rule show [global|SCOPE]  # print rules (defaults to global)
temp rule edit [global|SCOPE]  # edit rules in $EDITOR
temp rule set global FILE      # import a local file into a rule scope
temp rule apply                # write global rules to installed coding tools
temp rule rm SCOPE             # remove rules for a scope
```

- **Global rules** (`rules/global/AGENTS.md`) are written by `temp rule apply` (and
  `temp agent apply`) into each installed tool's home directory (`~/.claude/CLAUDE.md`,
  `~/.gemini/GEMINI.md`, `~/.config/opencode/AGENTS.md`, `~/.codex/AGENTS.md`,
  `~/.config/muse/AGENTS.md`, `~/.config/magi/AGENTS.md`). `temp` only overwrites rule files it
  manages and leaves user-authored files untouched.
- **Named rules** (`rules/<scope>/AGENTS.md`) let you keep reusable rule sets in the store for
  inspection, editing, full-text search (`temp search`), and peer syncing.

## Git-backed store sync

The unified store (`~/.local/share/temp`) can live directly in a GitHub repository containing
`skills/`, `agents/`, `templates/`, and `rules/` while `.local/` stays gitignored:

```sh
temp store init --from owner/repo   # clone store + link skills & apply agents/rules
temp store status                   # inspect branch, remote, ahead/behind, dirty files, target drift
temp store pull                     # pull --rebase, audit incoming skills, and auto-relink
temp store push [-m "msg"]          # stage store changes (never .local/), commit, and push
temp store push --dry-run           # preview files and generated commit message
```

Because `skills/<name>/SKILL.md` matches the standard Agent Skills layout, the same repository
can be consumed directly by `temp skill install owner/repo`, `npx skills add owner/repo`, and
compatible tools.

## Peer-to-peer sync

Use `temp sync` to synchronize `templates`, `agents`, `skills`, and `rules` across machines over
`knot` QUIC pipes (`knot sync temp`):

```sh
temp sync                      # bidirectional sync of all scopes
temp sync --dry-run            # preview pending changes
temp sync --pull               # pull newer files from peers
temp sync --push               # push local changes to peers
```
