## Tests for unified templates: install, flavours, Lua hooks, apply, and `temp new`.

import std/[os, strutils, unittest]

import ../src/temp/templates/templates
import ./test_support

proc makeFixtureTemplates(base: string) =
  let nimDir = base / "nim"
  createDir(nimDir)
  writeFile(nimDir / "template.lua", """
local temp = require("temp")
temp.template("nim", { description = "Nim project", language = "nim" })
""")
  writeFile(nimDir / "{{snake_name}}.nimble", "version = \"0.1.0\"\n")

  let pyDir = base / "python"
  createDir(pyDir / "base")
  createDir(pyDir / "flavours" / "uv")
  writeFile(pyDir / "template.lua", """
local temp = require("temp")
temp.template("python", {
  description = "Python project",
  language = "python",
  default_flavour = "uv",
  flavours = { { name = "uv" } },
})
""")
  writeFile(pyDir / "base" / "README.md", "# {{PROJECT_NAME}}\n")
  writeFile(pyDir / "flavours" / "uv" / "pyproject.toml", "name = \"{{kebab_name}}\"\n")

  let cDir = base / "c"
  createDir(cDir / "base")
  createDir(cDir / "flavours" / "cmake")
  writeFile(cDir / "template.lua", """
local temp = require("temp")
temp.template("c", {
  description = "C project",
  language = "c",
  default_flavour = "cmake",
  flavours = { { name = "cmake" } },
})
""")
  writeFile(cDir / "base" / "main.c", "int main(void) { return 0; }\n")
  writeFile(cDir / "flavours" / "cmake" / "CMakeLists.txt", "project({{snake_name}})\n")

suite "templates":
  test "install, list, apply nim and python flavour":
    let env = newTestEnv("templates")
    defer: env.cleanup()

    let fixtures = env.root / "fixtures"
    makeFixtureTemplates(fixtures)
    discard installTemplate(fixtures / "nim", root = env.dataDir)
    discard installTemplate(fixtures / "python", root = env.dataDir)

    let specs = listTemplates(env.dataDir)
    check specs.len == 2

    let nimOut = env.root / "my_nim_app"
    let applied = applyTemplate("nim", nimOut, noGit = true, root = env.dataDir)
    check applied.effectiveName == "my_nim_app"
    check fileExists(nimOut / "my_nim_app.nimble")

    let pyOut = env.root / "py_uv_app"
    let pyRes = applyTemplate("python", pyOut, requestedFlavour = "uv",
        noGit = true, root = env.dataDir)
    check pyRes.flavour == "uv"
    check fileExists(pyOut / "pyproject.toml")

  test "install custom template from folder with Lua filter":
    let env = newTestEnv("tpl-custom")
    defer: env.cleanup()

    let custom = env.root / "custom-tpl"
    createDir(custom)
    writeFile(custom / "template.lua", """
local temp = require("temp")
temp.template("custom", { description = "Custom", language = "zig" })
""")
    writeFile(custom / "init.lua", """
local temp = require("temp")
temp.on.file(function(ctx)
  if ctx.rel == "secret.txt" then return { skip = true } end
end)
""")
    writeFile(custom / "hello.txt", "Hello {{name}} ({{PascalName}})!\n")
    writeFile(custom / "secret.txt", "should be skipped\n")

    let installed = installTemplate(custom, root = env.dataDir)
    check installed == @["custom"]

    let outDir = env.root / "demo_proj"
    discard applyTemplate("custom", outDir, noGit = true, root = env.dataDir)
    check fileExists(outDir / "hello.txt")
    check readFile(outDir / "hello.txt") == "Hello demo_proj (DemoProj)!\n"
    check not fileExists(outDir / "secret.txt")

  test "CLI temp new and template apply scaffold":
    let env = newTestEnv("tpl-new")
    defer: env.cleanup()

    let fixtures = env.root / "fixtures"
    makeFixtureTemplates(fixtures)
    discard installTemplate(fixtures / "nim", root = env.dataDir)
    discard installTemplate(fixtures / "python", root = env.dataDir)

    let target = env.root / "new_nim_tool"
    let res = env.runTemp(["new", "nim", target, "--no-git"])
    check res.code == 0
    check fileExists(target / "new_nim_tool.nimble")

    let pyTarget = env.root / "py_demo"
    let pyRes = env.runTemp(["template", "apply", "python", pyTarget, "--no-git"])
    check pyRes.code == 0
    check fileExists(pyTarget / "pyproject.toml")

  test "default_flavour does not break flavourless or mismatched templates":
    let env = newTestEnv("tpl-default-flavour")
    defer: env.cleanup()
    let fixtures = env.root / "fixtures"
    makeFixtureTemplates(fixtures)
    discard installTemplate(fixtures / "nim", root = env.dataDir)
    discard installTemplate(fixtures / "c", root = env.dataDir)

    createDir(env.configDir / "temp")
    writeFile(env.configDir / "temp" / "init.lua", """
local temp = require("temp")
temp.default_flavour = "nix"
""")
    let nimOut = env.root / "flavourless_nim"
    let r1 = env.runTemp(["new", "nim", nimOut, "--no-git"])
    check r1.code == 0
    check fileExists(nimOut / "flavourless_nim.nimble")

    let cOut = env.root / "mismatched_c"
    let r2 = env.runTemp(["new", "c", cOut, "--no-git"])
    check r2.code == 0

  test "symlinks, ctx.file/ctx.path, absolute dir, and path traversal guard":
    let env = newTestEnv("tpl-security")
    defer: env.cleanup()

    let extTpl = env.root / "ext-tpl"
    createDir(extTpl)
    writeFile(extTpl / "keep.txt", "kept\n")
    writeFile(extTpl / "drop.txt", "dropped\n")
    createSymlink("keep.txt", extTpl / "link.txt")

    let hookOut = env.root / "hook-path.txt"
    createDir(env.configDir / "temp")
    writeFile(env.configDir / "temp" / "init.lua",
        """
local temp = require("temp")
temp.template("ext", { description = "External", dir = """ & "\"" & extTpl &
        "\"" &
        """ })
temp.on.file(function(ctx)
  if ctx.file == "drop.txt" then return { skip = true } end
end)
temp.on.apply(function(ctx)
  local f = io.open(""" & "\"" & hookOut & "\"" & """, "w")
  f:write(ctx.path)
  f:close()
end)
""")

    let out1 = env.root / "out1"
    let blocked = env.runTemp(["new", "ext", out1, "--no-git"])
    check blocked.code != 0

    let out2 = env.root / "out2"
    let allowed = env.runTemp(["template", "apply", "ext", out2,
        "--allow-symlinks", "--no-git"])
    check allowed.code == 0
    check fileExists(out2 / "keep.txt")
    check not fileExists(out2 / "drop.txt")
    check symlinkExists(out2 / "link.txt")
    check readFile(hookOut) == out2

    let badRm = env.runTemp(["template", "rm", "../escape"])
    check badRm.code != 0

  test "--lib (default) and --bin layering orthogonal to flavours":
    let env = newTestEnv("tpl-kinds")
    defer: env.cleanup()

    let tpl = env.root / "kind-tpl"
    createDir(tpl / "base")
    createDir(tpl / "kinds" / "lib")
    createDir(tpl / "kinds" / "bin")
    createDir(tpl / "flavours" / "cmake" / "lib")
    createDir(tpl / "flavours" / "cmake" / "bin")
    writeFile(tpl / "template.lua", """
local temp = require("temp")
temp.template("demo", {
  description = "Kind + flavour test",
  language = "c",
  default_flavour = "cmake",
  flavours = { { name = "cmake" } },
})
""")
    writeFile(tpl / "base" / "shared.txt", "kind={{builtin_kind}}\n")
    writeFile(tpl / "kinds" / "lib" / "lib.c", "int lib_fn(void) { return 1; }\n")
    writeFile(tpl / "kinds" / "bin" / "main.c", "int main(void) { return 0; }\n")
    writeFile(tpl / "flavours" / "cmake" / "common.cmake", "# shared cmake\n")
    writeFile(tpl / "flavours" / "cmake" / "lib" / "CMakeLists.txt", "add_library(demo)\n")
    writeFile(tpl / "flavours" / "cmake" / "bin" / "CMakeLists.txt", "add_executable(demo)\n")
    discard installTemplate(tpl, root = env.dataDir)

    let libOut = env.root / "out_lib"
    let rLib = env.runTemp(["new", "demo", libOut, "--no-git"],
        extraEnv = @[("TEMP_DATA", env.dataDir)])
    check rLib.code == 0
    check fileExists(libOut / "lib.c")
    check not fileExists(libOut / "main.c")
    check fileExists(libOut / "common.cmake")
    check "add_library" in readFile(libOut / "CMakeLists.txt")
    check "kind=lib" in readFile(libOut / "shared.txt")

    let binOut = env.root / "out_bin"
    let rBin = env.runTemp(["new", "demo", binOut, "--bin", "--no-git"],
        extraEnv = @[("TEMP_DATA", env.dataDir)])
    check rBin.code == 0
    check fileExists(binOut / "main.c")
    check not fileExists(binOut / "lib.c")
    check "add_executable" in readFile(binOut / "CMakeLists.txt")
    check "kind=bin" in readFile(binOut / "shared.txt")

    let bothOut = env.root / "out_both"
    let rBoth = env.runTemp(["new", "demo", bothOut, "--lib", "--bin",
        "--no-git"], extraEnv = @[("TEMP_DATA", env.dataDir)])
    check rBoth.code != 0

    createDir(env.configDir / "temp")
    writeFile(env.configDir / "temp" / "init.lua",
        "local temp = require('temp')\ntemp.default_kind = 'bin'\n")
    let cfgBinOut = env.root / "out_cfg_bin"
    let rCfgBin = env.runTemp(["new", "demo", cfgBinOut, "--no-git"],
        extraEnv = @[("TEMP_DATA", env.dataDir)])
    check rCfgBin.code == 0
    check fileExists(cfgBinOut / "main.c")

    let cfgLibOverride = env.root / "out_cfg_lib"
    let rCfgLib = env.runTemp(["new", "demo", cfgLibOverride, "--lib",
        "--no-git"], extraEnv = @[("TEMP_DATA", env.dataDir)])
    check rCfgLib.code == 0
    check fileExists(cfgLibOverride / "lib.c")
