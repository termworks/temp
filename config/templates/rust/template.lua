local temp = require("temp")

temp.template("rust", {
  description = "Rust library (--lib) or CLI (--bin) with Cargo, .make.lua, flake.nix, tests, and release hooks",
  language = "rust",
  framework = "library",
  tags = { "builtin", "rust", "library", "cli" },
  nix_packages = [[
            pkgs.rustc
            pkgs.cargo
            pkgs.rustfmt
            pkgs.clippy
            pkgs.rust-analyzer]],
})
