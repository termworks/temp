# Package

version       = "0.18.0"
author        = "Trim Bresilla"
description   = "Templates, coding agents, skills, and rules engine"
license       = "MIT"
srcDir        = "src"
binDir        = "bin"
bin           = @["temp"]

requires "nim >= 2.2.0"
requires "https://github.com/bresilla/bobabrew"

task test, "Run CLI regression tests":
  exec "sh -c 'mkdir -p bin && nim c --out:bin/temp-test src/temp.nim && export TEMP_TEST_BIN=\"$PWD/bin/temp-test\" && for t in tests/test_*.nim; do case \"$t\" in *test_support.nim) continue;; esac; nim c -r \"$t\" || exit 1; done'"
