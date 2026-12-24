## Atomic file I/O, path validation, git helpers, frontmatter, and timestamps.

import std/[json, os, osproc, strutils, times]

proc nowStamp*(): string =
  getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc displayStamp*(value: string): string =
  if value.len == 0: "unknown"
  else: value.replace("T", " ").replace("Z", " UTC")

proc dateOnly*(value: string): string =
  if value.len >= 10: value[0 .. 9] else: value

proc noneIfEmpty*(value: string): string =
  if value.len == 0: "None" else: value

proc unknownIfEmpty*(value: string): string =
  if value.len == 0: "unknown" else: value

proc thisMachine*(): string =
  try:
    result = readFile("/proc/sys/kernel/hostname").strip()
  except IOError:
    result = getEnv("HOSTNAME").strip()

proc validName*(name: string): bool =
  if name.len == 0 or name.len > 100:
    return false
  for c in name:
    if c notin {'A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'}:
      return false
  true

proc cleanRelPath*(path: string): string =
  var parts: seq[string]
  for seg in path.replace('\\', '/').split('/'):
    if seg.len == 0 or seg == ".":
      continue
    if seg == "..":
      raise newException(ValueError, "invalid relative path: " & path)
    parts.add(seg)
  if parts.len == 0:
    raise newException(ValueError, "empty relative path")
  parts.join("/")

proc atomicWriteFile*(path, content: string) =
  createDir(parentDir(path))
  let tmpPath = path & ".tmp." & $getCurrentProcessId()
  var file: File
  if not open(file, tmpPath, fmWrite):
    raise newException(IOError, "Unable to open temp file for write: " & tmpPath)
  try:
    file.write(content)
    file.flushFile()
    file.close()
    moveFile(tmpPath, path)
  except CatchableError:
    try: file.close()
    except CatchableError: discard
    if fileExists(tmpPath):
      removeFile(tmpPath)
    raise

proc ensureFile*(path, defaultContent: string) =
  createDir(parentDir(path))
  if (not fileExists(path)) or getFileSize(path) == 0:
    atomicWriteFile(path, defaultContent)

proc runGit*(dir: string; args: openArray[string]): tuple[output: string;
    exitCode: int] =
  var cmd = "GIT_TERMINAL_PROMPT=0 git -C " & quoteShell(dir)
  for a in args:
    cmd.add(" " & quoteShell(a))
  execCmdEx(cmd)

proc gitRemotes*(path: string): seq[tuple[name, url: string]] =
  if path.len == 0 or (not dirExists(path / ".git") and not fileExists(path / ".git")):
    return
  let (output, code) = runGit(path, ["remote", "-v"])
  if code != 0:
    return
  for line in output.splitLines():
    let fields = line.splitWhitespace()
    if fields.len >= 3 and fields[2] == "(fetch)":
      result.add((fields[0], fields[1]))

proc splitFrontmatter*(text: string): tuple[head, body: string;
    hasFront: bool] =
  let normalized = text.replace("\r\n", "\n")
  let lines = normalized.split('\n')
  if lines.len == 0 or lines[0].strip() != "---":
    return ("", normalized, false)
  for i in 1 ..< lines.len:
    if lines[i].strip() == "---":
      return (lines[1 ..< i].join("\n"), lines[i + 1 .. ^1].join("\n"), true)
  ("", normalized, false)

proc parseFrontmatter*(text: string): tuple[meta: JsonNode; body: string] =
  result.meta = newJObject()
  let (head, body, hasFront) = splitFrontmatter(text)
  result.body = body.strip(leading = false)
  if not hasFront:
    return
  for line in head.splitLines():
    let trimmed = line.strip()
    if trimmed.len == 0 or trimmed.startsWith("#"):
      continue
    let colon = trimmed.find(':')
    if colon <= 0:
      continue
    let key = trimmed[0 ..< colon].strip()
    var val = trimmed[colon + 1 .. ^1].strip()
    if val.len >= 2 and ((val[0] == '"' and val[^1] == '"') or
        (val[0] == '\'' and val[^1] == '\'')):
      val = val[1 ..< val.len - 1].replace("\\\"", "\"").replace("\\\\", "\\")
      result.meta[key] = %val
    elif val == "true":
      result.meta[key] = %true
    elif val == "false":
      result.meta[key] = %false
    else:
      try:
        result.meta[key] = %parseInt(val)
      except ValueError:
        result.meta[key] = %val

proc quoteYaml*(s: string): string =
  "\"" & s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ") & "\""

proc unquoteYaml*(s: string): string =
  let v = s.strip()
  if v.len >= 2 and ((v[0] == '"' and v[^1] == '"') or
      (v[0] == '\'' and v[^1] == '\'')):
    return v[1 ..< v.len - 1].replace("\\\"", "\"").replace("\\\\", "\\")
  v

proc openInEditor*(path, preferredEditor: string): bool =
  let chosen =
    if preferredEditor.len > 0: preferredEditor
    else:
      let envEd = getEnv("VISUAL", getEnv("EDITOR"))
      if envEd.len > 0: envEd else: "vi"
  execShellCmd(chosen & " " & quoteShell(path)) == 0

proc rotl32(x: uint32; n: int): uint32 {.inline.} =
  (x shl n) or (x shr (32 - n))

proc sha1Hex*(data: string): string =
  var h0 = 0x67452301'u32
  var h1 = 0xEFCDAB89'u32
  var h2 = 0x98BADCFE'u32
  var h3 = 0x10325476'u32
  var h4 = 0xC3D2E1F0'u32

  let origLen = data.len
  let bitLen = uint64(origLen) * 8'u64
  var padded = newSeq[byte](origLen + 1)
  for i in 0 ..< origLen:
    padded[i] = byte(data[i])
  padded[origLen] = 0x80'u8
  while (padded.len mod 64) != 56:
    padded.add(0'u8)
  for shift in countdown(56, 0, 8):
    padded.add(byte((bitLen shr shift) and 0xff'u64))

  var w: array[80, uint32]
  var off = 0
  while off < padded.len:
    for i in 0 ..< 16:
      let j = off + i * 4
      w[i] = (uint32(padded[j]) shl 24) or (uint32(padded[j + 1]) shl 16) or
             (uint32(padded[j + 2]) shl 8) or uint32(padded[j + 3])
    for i in 16 ..< 80:
      w[i] = rotl32(w[i - 3] xor w[i - 8] xor w[i - 14] xor w[i - 16], 1)

    var a = h0
    var b = h1
    var c = h2
    var d = h3
    var e = h4
    for i in 0 ..< 80:
      var f, k: uint32
      if i < 20:
        f = (b and c) or ((not b) and d)
        k = 0x5A827999'u32
      elif i < 40:
        f = b xor c xor d
        k = 0x6ED9EBA1'u32
      elif i < 60:
        f = (b and c) or (b and d) or (c and d)
        k = 0x8F1BBCDC'u32
      else:
        f = b xor c xor d
        k = 0xCA62C1D6'u32
      let tmp = rotl32(a, 5) + f + e + k + w[i]
      e = d
      d = c
      c = rotl32(b, 30)
      b = a
      a = tmp
    h0 += a
    h1 += b
    h2 += c
    h3 += d
    h4 += e
    off += 64

  toHex(h0, 8).toLowerAscii() & toHex(h1, 8).toLowerAscii() &
    toHex(h2, 8).toLowerAscii() & toHex(h3, 8).toLowerAscii() &
    toHex(h4, 8).toLowerAscii()

proc matchGlobImpl(pat, txt: string; pi, ti: int): bool =
  var p = pi
  var t = ti
  while p < pat.len:
    if p + 1 < pat.len and pat[p] == '*' and pat[p + 1] == '*':
      while p < pat.len and pat[p] == '*': inc p
      if p < pat.len and pat[p] == '/': inc p
      if p >= pat.len: return true
      var k = t
      while k <= txt.len:
        if matchGlobImpl(pat, txt, p, k): return true
        inc k
      return false
    elif pat[p] == '*':
      inc p
      var k = t
      while k <= txt.len:
        if matchGlobImpl(pat, txt, p, k): return true
        if k < txt.len and txt[k] == '/': break
        inc k
      return false
    elif pat[p] == '?':
      if t >= txt.len or txt[t] == '/': return false
      inc p
      inc t
    else:
      if t >= txt.len or pat[p] != txt[t]: return false
      inc p
      inc t
  t >= txt.len

proc globMatch*(pattern, text: string): bool =
  let pat = pattern.strip().replace('\\', '/')
  let txt = text.strip().replace('\\', '/').strip(chars = {'/'})
  if pat.len == 0:
    return false
  if pat.endsWith("/"):
    let base = pat[0 ..< pat.len - 1]
    return txt == base or txt.startsWith(base & "/") or
        matchGlobImpl(base & "/**", txt, 0, 0)
  if matchGlobImpl(pat, txt, 0, 0):
    return true
  if '/' notin pat and '/' in txt:
    return matchGlobImpl(pat, extractFilename(txt), 0, 0)
  false
