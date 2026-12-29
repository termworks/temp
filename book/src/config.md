# Configuration

`temp` embeds a Lua 5.4 interpreter and reads `$XDG_CONFIG_HOME/temp/init.lua` alongside template
manifests (`template.lua`) and optional template logic sidecars (`init.lua`).

Every config file is a list of statements: assign settings onto `temp`, register templates and
hooks by calling functions, and return nothing. Unassigned keys are left alone so environment
variables and CLI flags stay in control (**CLI flags > env vars > `init.lua` > defaults**).

Run `temp config init` to scaffold a starter `init.lua`, `temp config check` to validate it,
`temp config edit` to open it in `$EDITOR`, or `temp config show` / `temp config path` to inspect
active settings. Pass `--no-config` (or set `TEMP_NO_CONFIG=1`) to skip Lua config completely.

## Where the files are

| Path | What it is |
| --- | --- |
| `$XDG_CONFIG_HOME/temp/init.lua` | your config: preferences, colors, TUI settings, template overrides, hooks |
| `$XDG_CONFIG_HOME/temp/lua/*.lua` | Lua modules loaded via `require("...")` |
| `~/.local/share/temp/` | unified store (`templates/`, `agents/`, `skills/`, `rules/`, `.local/`) |
| `<templates>/<name>/template.lua` | template manifest declaring metadata and flavours |
| `<templates>/<name>/init.lua` | optional template check / file-filter sidecar |

A syntax or runtime error in `init.lua` is fatal and names the file and line.

## Environment variables

| Variable | Purpose |
| --- | --- |
| `TEMP_DATA` | Override the unified store path (default `$XDG_DATA_HOME/temp` or `~/.local/share/temp`) |
| `TEMP_TEMPLATE_DIR` | Additional template root directory |
| `TEMP_SKILL_TARGETS` | Colon-separated list of skill symlink target directories |
| `TEMP_ASSETS_DIR` | Override bundled assets directory (templates, starter agents, starter skills) |
| `TEMP_NO_CONFIG` | Skip loading `~/.config/temp/init.lua` when non-empty |
| `TEMP_LUA` | Build-time path to static musl Lua libraries (used by `oslo make build`) |

## Template roots

Templates are **not** carried inside the binary. A `temp` checkout keeps bundled templates under
`config/templates/`, and `oslo make configs` (or `oslo make install`) mirrors `config/` into
`$XDG_CONFIG_HOME/temp/`:

```sh
oslo make configs                   # config/ -> $XDG_CONFIG_HOME/temp
oslo make configs --dest=/opt/temp
```

Each entry is mirrored individually so your own `init.lua` and custom templates are left untouched.

Roots are searched in order, with later roots overriding earlier ones by name:

```text
$TEMP_TEMPLATE_DIR                   (when set)
$TEMP_ASSETS_DIR/templates           (when set)
<binary>/../share/temp/templates
<binary>/config/templates
./config/templates
$TEMP_DATA/templates                 (store templates, wins)
```

Any template registered directly in `~/.config/temp/init.lua` takes precedence over manifest files.

### `common/` & `kinds/` layers

A template is assembled by stacking:
`common/` → `base/` (or root) → `kinds/<lib|bin>/` → `flavours/<flavour>/` → optional `flavours/<flavour>/<lib|bin>/`,
each layer overwriting the last. `--lib` is the default project kind; pass `--bin` for a binary/CLI
project. Flavours are strictly for environment managers or build systems (`xmake`/`cmake`,
`nix`/`uv`/`pixi`/`micromamba`) and work orthogonally with `--lib` and `--bin`.

## Declaring a template

```lua
local temp = require("temp")

temp.template("go", {
  description = "Go CLI app with .make.lua, flake.nix, tests, and release hooks",
  language = "go",
  framework = "cli",
  tags = { "builtin", "go", "cli" },
  nix_packages = [[
            pkgs.go
            pkgs.gopls]],
})
```

Adding a template is dropping a directory in — nothing is recompiled.

### Flavours

A flavour is a named variant with its own packages and environment note:

```lua
temp.template("python", {
  default_flavour = "nix",
  flavours = {
    { name = "nix", nix_packages = [[...]], environment = "...from Nix directly." },
    { name = "uv",  nix_packages = [[...]], environment = "...run `make setup`." },
  },
})
```

An array rather than a map, because the order is the order a listing shows and a manifest puts its
default first.

## Your own `init.lua`

```lua
local temp = require("temp")

-- Core preferences (env vars and CLI flags still override when set)
temp.code_root = "~/code"
temp.editor = "hx"
temp.default_kind = "lib" -- "lib" (default) | "bin"
temp.default_flavour = "nix"
temp.store = {
  repo = "bresilla/temp", -- GitHub shorthand, HTTPS, SSH, or local git repo
  branch = "main",
  -- dir = "~/.local/share/temp", -- optional override (TEMP_DATA still wins)
  auto_apply = true,      -- auto-relink skills/agents/rules after `temp store init|pull`
}

temp.skills.targets = {
  "~/.claude/skills",
  { path = "~/.codex/skills", mode = "copy", exclude = { "caveman" } },
  "~/.agents/skills",
  { path = "~/.config/magi/skills", include = { "spec", "review-spec", "drift" } },
}
temp.skills.audit = {
  block = "critical", -- "critical" | "high" | "medium" | "none"
  ignore_rules = {},
}
temp.skills.hubs = { "anthropics/skills" }
temp.agents.tools = { "claude", "opencode", "gemini", "codex", "muse", "magi" }

-- CLI & TUI colors (256-color index, #rrggbb, or ANSI color name)
temp.ui.colors.accent = "#a78bfa"
temp.tui.colors.primary = "#a78bfa"
temp.tui.colors.selected_bg = 237
temp.tui.start_pillar = "templates" -- templates | agents | skills | rules

-- Optional TUI chrome delegation (falls back gracefully to built-in UI)
temp.tui.decor = {
  exec = "pixy serve --stdio",
  header = "temp.header",
  footer = "temp.footer",
  dialog = "temp.dialog",
  empty = "temp.empty",
  refresh_ms = 250,
}

-- Custom TUI keybindings (global or per-tab: templates, agents, skills, rules)
temp.tui.keys["ctrl+s"] = "sync"
temp.tui.keys.skills["ctrl+u"] = function(ctx)
  return { cmd = "skill update " .. ctx.selected_name, quiet = false }
end
temp.tui.keys["d"] = false
```

### Host helpers

`temp.sys` and `temp.fs` provide read-only machine queries (safe for dynamic theming, e.g. reading
`~/.cache/lule/colors.json`):

- `temp.sys.has(cmd)` — true when `cmd` is on `$PATH`
- `temp.sys.env(name)` — environment variable value or `nil`
- `temp.sys.expand(path)` — expand leading `~`
- `temp.sys.exists(path)` / `temp.fs.exists(path)`
- `temp.sys.read(path)` / `temp.fs.read(path)` — file text or `nil`
- `temp.sys.ls(dir)` / `temp.fs.ls(dir)` — sorted entry names
- `temp.warn(msg)` / `temp.info(msg)`

### Template overrides

`init.lua` overrides discovered template manifests: registering a name that already exists replaces
it rather than adding a second.

```lua
local temp = require("temp")

-- replace a bundled template outright
temp.template("go", { description = "my go template", language = "go" })

-- add one whose files live outside every root: an absolute dir is taken as written
temp.template("paper", { description = "a LaTeX paper", dir = "/home/me/templates/paper" })
```

### Placeholders

Keyed by the token they replace. A value is a string, or a function of the apply context
(`template`, `flavour`, `name`, `path`):

```lua
temp.placeholders["{{author}}"] = "bresilla"
temp.placeholders["{{year}}"]   = function(ctx) return os.date("%Y") end
```

Custom placeholders are applied before the built-in ones, so built-in tokens can be redefined.

### Checks, file filters, and apply hooks

Templates and `init.lua` can register repeatable hooks:

```lua
-- Warn or refuse before applying a template
temp.on.check(function(ctx)
  if not temp.sys.has("nix") then
    temp.warn("nix is not installed")
  end
  -- return { refuse = "reason" } to abort apply
end)

-- Skip individual template files dynamically
temp.on.file(function(ctx)
  if ctx.flavour == "minimal" and ctx.file == "flake.nix" then
    return { skip = true }
  end
end)

-- Run after a template has been applied
temp.on.apply(function(ctx)
  temp.info("generated " .. ctx.name .. " at " .. ctx.path)
end)
```

Handlers run in registration order. If one raises an error, it is reported to stderr and the
remaining handlers continue.

## When something is wrong

A config file that cannot be read or parsed is fatal, reported with file and line:

```text
temp config: /home/me/.config/temp/init.lua:6: syntax error near 'is'
```

## `temp doctor`

```sh
temp doctor
```

Checks the tools `temp` relies on (`git`, `git-flow`), inspects the unified store (`templates`,
`agents`, `skills`, and `rules` counts), and reports detected coding tools. Every warning or failure
prints a concrete fix, and `temp doctor` exits non-zero only on a hard failure.
