local temp = require("temp")

-- V is its own compiler and build system, the way Zig is, so there is no build-system flavour to
-- choose. `.make.lua` drives `v` and nothing else.
temp.template("v", {
  description = "V library (--lib) or CLI (--bin) with v.mod, .make.lua, flake.nix, tests, and release hooks",
  language = "v",
  framework = "library",
  tags = { "builtin", "v", "library", "cli" },
  nix_packages = "            pkgs.vlang",
})
