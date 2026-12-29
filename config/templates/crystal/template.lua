local temp = require("temp")

-- Crystal compiles to a native binary through LLVM; the Ruby-shaped syntax is not an interpreter.
-- `crystal` is the compiler and the build tool, and `shards` resolves dependencies, so there is no
-- build-system flavour to choose.
temp.template("crystal", {
  description = "Crystal library (--lib) or CLI (--bin) with shards, .make.lua, flake.nix, specs, and release hooks",
  language = "crystal",
  framework = "library",
  tags = { "builtin", "crystal", "library", "cli" },
  nix_packages = [[
            pkgs.crystal
            pkgs.shards]],
})
