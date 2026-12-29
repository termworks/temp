local temp = require("temp")

-- dune is OCaml's build system, so there is no build-system flavour to choose. ocamlformat is
-- driven through dune's own @fmt alias rather than invoked directly.
temp.template("ocaml", {
  description = "OCaml library (--lib) or CLI (--bin) with dune, .make.lua, flake.nix, tests, and release hooks",
  language = "ocaml",
  framework = "library",
  tags = { "builtin", "ocaml", "library", "cli" },
  nix_packages = [[
            pkgs.ocaml
            pkgs.dune_3
            pkgs.ocamlformat
            pkgs.ocamlPackages.ocaml-lsp]],
})
