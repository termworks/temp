{
  description = "temp — templates, coding agents, skills, and rules engine";

  nixConfig = {
    extra-substituters = [ "https://cache.bresilla.com/bresilla" ];
    extra-trusted-public-keys = [ "bresilla:zsecaZYIrjCJQS4AuGPmEVU5PRkiMmB/Mds3KaCzTvE=" ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs?rev=4c1018dae018162ec878d42fec712642d214fdfa";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    { nixpkgs, flake-utils, ... }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; };

        buildEnv = {
          LUA_DEV = pkgs.lua5_4;
          LUA_MUSL = pkgs.pkgsMusl.lua5_4;
          MUSL_DEV = pkgs.musl.dev;
        };

        buildTools = [
          pkgs.nim
          pkgs.nimble
          pkgs.gcc
          pkgs.binutils
          pkgs.file
          pkgs.pkg-config
        ];

        bobabrew = pkgs.fetchurl {
          url = "https://github.com/bresilla/bobabrew/archive/b88ebcfe82f5bdfd03044b318ff013f0526e23a0.tar.gz";
          hash = "sha256-X/kfDh1FowuBhkPPqzSJ7IhA8IvDsTqroAU4YICI5iM=";
        };

        temp = pkgs.stdenv.mkDerivation (finalAttrs: {
          pname = "temp";
          version = builtins.head (builtins.match ".*version[[:space:]]*=[[:space:]]*\"([^\"]+)\".*" (builtins.readFile ./temp.nimble));
          src = pkgs.lib.cleanSource ./.;
          nativeBuildInputs = [ pkgs.nim ];
          TEMP_LUA = pkgs.pkgsMusl.lua5_4;
          buildPhase = ''
            runHook preBuild
            export HOME=$TMPDIR
            mkdir -p "$TMPDIR/bobabrew"
            tar -xf ${bobabrew} -C "$TMPDIR/bobabrew" --strip-components=1
            nim c -d:release --cc:gcc --noNimblePath --path:"$TMPDIR/bobabrew/src" \
              --gcc.exe:${pkgs.musl.dev}/bin/musl-gcc \
              --gcc.linkerexe:${pkgs.musl.dev}/bin/musl-gcc \
              --passL:-static --out:temp src/temp.nim
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            install -Dm755 temp $out/bin/temp
            mkdir -p $out/share/temp
            cp -r config/templates config/agents config/skills $out/share/temp/
            runHook postInstall
          '';
          doInstallCheck = true;
          installCheckPhase = ''
            runHook preInstallCheck
            export HOME=$TMPDIR/temp-home
            export XDG_CONFIG_HOME=$HOME/config
            export TEMP_DATA=$HOME/data
            mkdir -p "$HOME"
            cd "$HOME"
            test "$($out/bin/temp --version)" = '${finalAttrs.version}'
            $out/bin/temp --help
            $out/bin/temp init --seed
            $out/bin/temp tui --snapshot | grep -F 'Templates:'
            $out/bin/temp template list --raw | grep -F fol
            $out/bin/temp template apply nim "$HOME/generated" --name cache_smoke --no-git
            test -f "$HOME/generated/cache_smoke.nimble"
            if readelf -l $out/bin/temp | grep -q INTERP; then exit 1; fi
            if readelf -d $out/bin/temp | grep -q NEEDED; then exit 1; fi
            runHook postInstallCheck
          '';
          meta = {
            description = "Templates, coding agents, skills, and rules engine";
            homepage = "https://github.com/termworks/temp";
            license = pkgs.lib.licenses.mit;
            mainProgram = "temp";
            platforms = pkgs.lib.platforms.linux;
          };
        });
      in
      {
        devShells.ci = pkgs.mkShell (buildEnv // { packages = buildTools; });

        devShells.default = pkgs.mkShell (buildEnv // {
          packages = buildTools ++ [
            pkgs.nimlsp
            pkgs.nimlangserver
            pkgs.git-cliff
            pkgs.clang
            pkgs.mold
          ];
        });
      } // (if builtins.elem system [ "x86_64-linux" "aarch64-linux" ] then {
        packages = { default = temp; inherit temp; };
        apps.default = { type = "app"; program = "${temp}/bin/temp"; };
        apps.temp = { type = "app"; program = "${temp}/bin/temp"; };
        checks.temp = temp;
      } else {})
    );
}
