local temp = require("temp")

temp.template("fol", {
  description = "Pure-FOL app or library with build.fol, .make.lua, cached flake.nix, tests, and release hooks",
  language = "fol",
  framework = "cli",
  tags = { "builtin", "fol", "cli", "library" },
  default_flavour = "cli",
  environment = "The dev shell provides the latest FOL toolchain (`fol` CLI and LSP) from github:fol-lang/fol with cache.bresilla.com.",

  flavours = {
    {
      name = "cli",
      environment = "Pure-FOL CLI application (`build.fol` with `standard_target`/`standard_optimize`, `src/main.fol`, `test/main.fol`).",
    },
    {
      name = "lib",
      environment = "Pure-FOL library + CLI (`src/lib.fol` exported module & static lib, `cmd/main.fol`, `test/main.fol`).",
    },
  },
})
