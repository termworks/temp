local temp = require("temp")

temp.template("fol", {
  description = "Pure-FOL library (--lib default) or CLI app (--bin) with build.fol, .make.lua, cached flake.nix, and tests",
  language = "fol",
  framework = "library",
  tags = { "builtin", "fol", "library", "cli" },
  environment = "The dev shell provides the latest FOL toolchain (`fol` CLI and LSP) from github:fol-lang/fol with cache.bresilla.com.",
})
