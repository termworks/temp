## Tests for unified templates: seed, flavours, Lua hooks, apply, install, and `temp new`.

import std/[os, unittest]

import ../src/temp/templates/templates
import ./test_support

suite "templates":
  test "seed, list, apply nim and python flavour":
    let env = newTestEnv("templates")
    defer: env.cleanup()

    let seeded = seedTemplates(root = env.dataDir)
    check seeded.added >= 10
    let specs = listTemplates(env.dataDir)
    check specs.len >= 10

    let nimOut = env.root / "my_nim_app"
    let applied = applyTemplate("nim", nimOut, noGit = true, root = env.dataDir)
    check applied.effectiveName == "my_nim_app"
    check fileExists(nimOut / "my_nim_app.nimble")

    let pyOut = env.root / "py_uv_app"
    let pyRes = applyTemplate("python", pyOut, requestedFlavour = "uv",
        noGit = true, root = env.dataDir)
    check pyRes.flavour == "uv"
    check dirExists(pyOut)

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

  test "CLI temp new and fol template scaffold":
    let env = newTestEnv("tpl-new")
    defer: env.cleanup()
    let target = env.root / "new_zig_tool"
    let res = env.runTemp(["new", "zig", target, "--no-git"])
    check res.code == 0
    check fileExists(target / "build.zig")

    let folTarget = env.root / "fol_demo"
    let folRes = env.runTemp(["template", "apply", "fol", folTarget, "--no-git"])
    check folRes.code == 0
    check fileExists(folTarget / "build.fol")

  test "default_flavour does not break flavourless or mismatched templates":
    let env = newTestEnv("tpl-default-flavour")
    defer: env.cleanup()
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
