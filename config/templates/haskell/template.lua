local temp = require("temp")

-- Cabal is Haskell's build system, so there is no build-system flavour to choose. GHC is the
-- compiler and cabal drives it.
temp.template("haskell", {
  description = "Haskell library (--lib) or CLI (--bin) with cabal, .make.lua, flake.nix, tests, and release hooks",
  language = "haskell",
  framework = "library",
  tags = { "builtin", "haskell", "library", "cli" },
  nix_packages = [[
            pkgs.ghc
            pkgs.cabal-install
            pkgs.ormolu
            pkgs.hlint]],
})
