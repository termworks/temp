local temp = require("temp")

temp.template("go", {
  description = "Go library (--lib) or CLI (--bin) with .make.lua, flake.nix, tests, and release hooks",
  language = "go",
  framework = "library",
  tags = { "builtin", "go", "library", "cli" },
  nix_packages = [[
            pkgs.go
            pkgs.gopls
            pkgs.gotools
            pkgs.go-tools
            pkgs.delve
            pkgs.golangci-lint
            pkgs.goreleaser]],
})
