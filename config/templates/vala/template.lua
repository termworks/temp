local temp = require("temp")

-- Vala compiles through C: valac emits C, and a C compiler turns that into a native binary. Meson
-- is what drives both, so it is the build system and there is no flavour to choose.
temp.template("vala", {
  description = "Vala library (--lib) or CLI (--bin) with meson, .make.lua, flake.nix, tests, and release hooks",
  language = "vala",
  framework = "library",
  tags = { "builtin", "vala", "library", "cli" },
  nix_packages = [[
            pkgs.vala
            pkgs.meson
            pkgs.ninja
            pkgs.pkg-config
            pkgs.glib
            pkgs.gcc]],
})
