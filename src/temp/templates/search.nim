## Direct full-text search across the unified temp store.

import std/[algorithm, os, strutils]

import ../core/paths

type
  FileHit* = object
    kind*: string
    name*: string
    relPath*: string
    snippet*: string

  SearchResult* = object
    files*: seq[FileHit]

proc snippetFor(text, needle: string): string =
  let lower = text.toLowerAscii()
  let at = lower.find(needle)
  if at < 0:
    return ""
  let s = max(0, at - 30)
  let e = min(text.len, at + needle.len + 70)
  text[s ..< e].replace("\n", " ").replace("\r", "").strip()

proc scanFolder(kind, baseDir, needle: string; hits: var seq[FileHit]) =
  if not dirExists(baseDir):
    return
  var names: seq[string]
  for k, path in walkDir(baseDir):
    if k == pcDir and not extractFilename(path).startsWith("."):
      names.add(extractFilename(path))
  names.sort()
  for name in names:
    let dir = baseDir / name
    var files: seq[string]
    for path in walkDirRec(dir, relative = false, skipSpecial = true):
      files.add(path)
    files.sort()
    for path in files:
      let rel = relativePath(path, dir, '/')
      if rel.startsWith(".") or rel.endsWith(".keep"):
        continue
      let body = try: readFile(path) except CatchableError: ""
      if '\0' in body:
        continue
      if needle in name.toLowerAscii() or needle in rel.toLowerAscii() or
          needle in body.toLowerAscii():
        hits.add(FileHit(kind: kind, name: name, relPath: rel,
            snippet: snippetFor(body, needle)))

proc searchStore*(query: string; root = ""): SearchResult =
  let needle = query.strip().toLowerAscii()
  if needle.len == 0:
    return
  scanFolder("template", templatesDir(root), needle, result.files)
  scanFolder("agent", agentsDir(root), needle, result.files)
  scanFolder("skill", skillsDir(root), needle, result.files)
  scanFolder("rule", rulesDir(root), needle, result.files)
