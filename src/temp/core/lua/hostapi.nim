## Host read-only helpers exposed under `temp.sys` and `temp.fs` in Lua.

import std/[algorithm, os]

import ./api

var hostOutputSuppressed {.threadvar.}: bool

proc setHostOutputSuppressed*(suppressed: bool) =
  hostOutputSuppressed = suppressed

proc argString(L: LuaState; idx: cint): string =
  var length: csize_t
  let text = lua_tolstring(L, idx, addr length)
  if text == nil: "" else: $text

proc tempHas(L: LuaState): cint {.cdecl.} =
  let name = argString(L, 1)
  let found = name.len > 0 and findExe(name).len > 0
  lua_pushboolean(L, if found: 1 else: 0)
  1

proc tempExists(L: LuaState): cint {.cdecl.} =
  let path = expandTilde(argString(L, 1))
  let found = path.len > 0 and (fileExists(path) or dirExists(path))
  lua_pushboolean(L, if found: 1 else: 0)
  1

proc tempExpand(L: LuaState): cint {.cdecl.} =
  let expanded = expandTilde(argString(L, 1))
  discard lua_pushlstring(L, expanded.cstring, expanded.len.csize_t)
  1

proc tempRead(L: LuaState): cint {.cdecl.} =
  let path = expandTilde(argString(L, 1))
  if path.len == 0 or not fileExists(path):
    lua_pushnil(L)
    return 1
  try:
    let body = readFile(path)
    discard lua_pushlstring(L, body.cstring, body.len.csize_t)
  except CatchableError:
    lua_pushnil(L)
  1

proc tempLs(L: LuaState): cint {.cdecl.} =
  let dir = expandTilde(argString(L, 1))
  lua_createtable(L, 0, 0)
  if dir.len == 0 or not dirExists(dir):
    return 1
  var names: seq[string]
  try:
    for _, path in walkDir(dir):
      names.add(extractFilename(path))
  except CatchableError:
    return 1
  names.sort()
  for i, name in names:
    discard lua_pushlstring(L, name.cstring, name.len.csize_t)
    lua_seti(L, -2, (i + 1).LuaInteger)
  1

proc tempEnv(L: LuaState): cint {.cdecl.} =
  let name = argString(L, 1)
  let value = if name.len > 0: getEnv(name) else: ""
  if value.len == 0 and not existsEnv(name):
    lua_pushnil(L)
  else:
    discard lua_pushlstring(L, value.cstring, value.len.csize_t)
  1

proc tempWarn(L: LuaState): cint {.cdecl.} =
  if not hostOutputSuppressed:
    stderr.writeLine("temp: " & argString(L, 1))
  0

proc tempInfo(L: LuaState): cint {.cdecl.} =
  if not hostOutputSuppressed:
    echo argString(L, 1)
  0

proc registerHostApi*(L: LuaState) =
  discard lua_getglobal(L, "temp")
  if lua_type(L, -1) != LuaTTable:
    lua_pop(L, 1)
    return

  lua_createtable(L, 0, 6)
  lua_pushcclosure(L, tempHas, 0)
  lua_setfield(L, -2, "has")
  lua_pushcclosure(L, tempExists, 0)
  lua_setfield(L, -2, "exists")
  lua_pushcclosure(L, tempEnv, 0)
  lua_setfield(L, -2, "env")
  lua_pushcclosure(L, tempExpand, 0)
  lua_setfield(L, -2, "expand")
  lua_pushcclosure(L, tempRead, 0)
  lua_setfield(L, -2, "read")
  lua_pushcclosure(L, tempLs, 0)
  lua_setfield(L, -2, "ls")
  lua_setfield(L, -2, "sys")

  lua_createtable(L, 0, 3)
  lua_pushcclosure(L, tempExists, 0)
  lua_setfield(L, -2, "exists")
  lua_pushcclosure(L, tempRead, 0)
  lua_setfield(L, -2, "read")
  lua_pushcclosure(L, tempLs, 0)
  lua_setfield(L, -2, "ls")
  lua_setfield(L, -2, "fs")

  lua_pushcclosure(L, tempWarn, 0)
  lua_setfield(L, -2, "warn")
  lua_pushcclosure(L, tempInfo, 0)
  lua_setfield(L, -2, "info")
  lua_pop(L, 1)
