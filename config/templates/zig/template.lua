local temp = require("temp")

temp.template("zig", {
  description = "Zig library (--lib) or CLI (--bin) with build.zig, .make.lua, flake.nix, and release hooks",
  language = "zig",
  framework = "library",
  tags = { "builtin", "zig", "library", "cli" },
  nix_packages = [[
            pkgs.zig
            pkgs.zls]],
})
