local temp = require("temp")

-- c3c is the compiler and the build tool both, reading project.json, so there is no build-system
-- flavour to choose. C3 compiles through LLVM to a native binary.
temp.template("c3", {
  description = "C3 library (--lib) or CLI (--bin) with project.json, .make.lua, flake.nix, tests, and release hooks",
  language = "c3",
  framework = "library",
  tags = { "builtin", "c3", "library", "cli" },
  nix_packages = "            pkgs.c3c",
})
