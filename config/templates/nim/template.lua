local temp = require("temp")

temp.template("nim", {
  description = "Nim library (--lib) or CLI (--bin) with nimble, .make.lua, flake.nix, tests, and release hooks",
  language = "nim",
  framework = "library",
  tags = { "builtin", "nim", "library", "cli" },
  nix_packages = [[
            pkgs.nim
            pkgs.nimble
            pkgs.nimlsp
            pkgs.nimlangserver]],
})
