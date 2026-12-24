## Compile-time package metadata.

import std/strutils

const
  Version* = block:
    var found = ""
    for line in staticRead("../../../temp.nimble").splitLines():
      let parts = line.split('=', 1)
      if parts.len == 2 and parts[0].strip() == "version":
        found = parts[1].strip().strip(chars = {'"'})
        break
    doAssert found.len > 0, "temp.nimble is missing its version line"
    found

  About* = "templates, coding agents, skills, and rules engine"
