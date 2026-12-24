## Pure KNOT_PIPE_FD peer-to-peer sync for `temp sync` over `knot` QUIC pipes.

import std/[base64, json, os, osproc, posix, strutils, tables, times]

import ../core/fs
import ../core/paths
import ../core/ui

const SupportedScopes* = [
  "templates", "agents", "skills", "rules"
]

type
  FileEntry = object
    scope: string
    id: string
    hash: string
    mtime: int64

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

proc safeRelPath*(rel: string): bool =
  if rel.len == 0 or rel.startsWith("/") or rel.startsWith("\\"):
    return false
  for seg in rel.split({'/', '\\'}):
    if seg == ".." or seg == "." or seg.len == 0:
      return false
  true

proc scopeDir(scope: string; root = ""): string =
  let base = ensureStoreLayout(root)
  case scope
  of "templates": templatesDir(base)
  of "agents": agentsDir(base)
  of "skills": skillsDir(base)
  of "rules": rulesDir(base)
  else: base / scope

proc writeAllFd(fd: cint; data: openArray[byte]): bool =
  var off = 0
  while off < data.len:
    let n = posix.write(fd, unsafeAddr data[off], data.len - off)
    if n < 0:
      if errno == EINTR: continue
      return false
    if n == 0: return false
    off += n
  true

proc readExactFd(fd: cint; dst: var openArray[byte]): bool =
  var off = 0
  while off < dst.len:
    let n = posix.read(fd, addr dst[off], dst.len - off)
    if n < 0:
      if errno == EINTR: continue
      return false
    if n == 0: return false
    off += n
  true

proc sendFrame(fd: cint; payload: string): bool =
  var hdr: array[4, byte]
  let n = uint32(payload.len)
  hdr[0] = byte((n shr 24) and 0xff'u32)
  hdr[1] = byte((n shr 16) and 0xff'u32)
  hdr[2] = byte((n shr 8) and 0xff'u32)
  hdr[3] = byte(n and 0xff'u32)
  if not writeAllFd(fd, hdr): return false
  if payload.len == 0: return true
  writeAllFd(fd, payload.toOpenArrayByte(0, payload.high))

proc recvFrame(fd: cint; outMsg: var string): bool =
  var hdr: array[4, byte]
  if not readExactFd(fd, hdr): return false
  let size = (uint32(hdr[0]) shl 24) or (uint32(hdr[1]) shl 16) or
             (uint32(hdr[2]) shl 8) or uint32(hdr[3])
  if size > 32'u32 * 1024'u32 * 1024'u32: return false
  outMsg = newString(int(size))
  if size == 0: return true
  readExactFd(fd, outMsg.toOpenArrayByte(0, outMsg.high))

proc activeScopes(): seq[string] =
  let raw = getEnv("KNOT_SCOPES").strip()
  if raw.len == 0:
    return @SupportedScopes
  for part in raw.split(','):
    let s = part.strip()
    if s in SupportedScopes and s notin result:
      result.add(s)
  if result.len == 0:
    result = @SupportedScopes

proc collectLocalFiles(scopes: seq[string]; root = ""): Table[string, FileEntry] =
  result = initTable[string, FileEntry]()
  for scope in scopes:
    let dir = scopeDir(scope, root)
    if not dirExists(dir):
      continue
    for path in walkDirRec(dir, yieldFilter = {pcFile}):
      let rel = relativePath(path, dir).replace("\\", "/")
      if not safeRelPath(rel):
        continue
      let raw = readFile(path)
      let h = sha1Hex(raw)
      let mt = getLastModificationTime(path).toUnix()
      result[scope & "/" & rel] = FileEntry(scope: scope, id: rel, hash: h, mtime: mt)

proc applySyncedFile(full, data: string; mt: int64) =
  atomicWriteFile(full, data)
  if mt > 0:
    try:
      setLastModificationTime(full, fromUnix(mt))
    except OSError:
      discard

proc runPipeServer*(fd: cint; scopes: seq[string]; root = "") =
  let local = collectLocalFiles(scopes, root)
  var items = newJArray()
  for _, e in local:
    items.add(%*{"scope": e.scope, "id": e.id, "hash": e.hash,
        "mtime": e.mtime})
  if not sendFrame(fd, $(%*{"op": "manifest", "items": items})):
    return

  var raw: string
  while recvFrame(fd, raw):
    let req = try: parseJson(raw) except CatchableError:
      discard sendFrame(fd, $(%*{"ok": false, "error": "invalid json"}))
      continue
    let op = req.getOrDefault("op").getStr()
    case op
    of "get":
      let scope = req.getOrDefault("scope").getStr()
      let id = req.getOrDefault("id").getStr()
      if scope notin SupportedScopes or not safeRelPath(id):
        discard sendFrame(fd, $(%*{"ok": false, "error": "invalid path"}))
        continue
      let full = scopeDir(scope, root) / id
      if not fileExists(full):
        discard sendFrame(fd, $(%*{"ok": false, "error": "not found"}))
        continue
      let data = readFile(full)
      let mt = getLastModificationTime(full).toUnix()
      discard sendFrame(fd, $(%*{"ok": true, "mtime": mt, "data_b64": encode(data)}))
    of "put":
      let scope = req.getOrDefault("scope").getStr()
      let id = req.getOrDefault("id").getStr()
      if scope notin SupportedScopes or not safeRelPath(id):
        discard sendFrame(fd, $(%*{"ok": false, "error": "invalid path"}))
        continue
      let data = try: decode(req.getOrDefault("data_b64").getStr())
        except CatchableError:
          discard sendFrame(fd, $(%*{"ok": false, "error": "invalid base64"}))
          continue
      let mt = req.getOrDefault("mtime").getBiggestInt()
      let full = scopeDir(scope, root) / id
      applySyncedFile(full, data, mt)
      discard sendFrame(fd, $(%*{"ok": true}))
    of "done":
      discard sendFrame(fd, $(%*{"ok": true}))
      break
    else:
      discard sendFrame(fd, $(%*{"ok": false, "error": "unknown op"}))

proc runPipeClient*(fd: cint; scopes: seq[string]; root = "";
    direction = ""; dryRunOverride = -1): tuple[pulled, pushed: int] =
  let dirEnv = (if direction.len > 0: direction else: getEnv("KNOT_DIRECTION",
      "both")).toLowerAscii()
  let allowPull = dirEnv == "both" or dirEnv == "pull"
  let allowPush = dirEnv == "both" or dirEnv == "push"
  let dryRun = if dryRunOverride >= 0: dryRunOverride != 0 else: getEnv(
      "KNOT_DRY_RUN", "0") == "1"

  var raw: string
  if not recvFrame(fd, raw):
    die("temp pipe sync: failed reading peer manifest", 1)
  let msg = try: parseJson(raw)
    except CatchableError:
      die("temp pipe sync: invalid peer manifest", 1)
      newJObject()
  var remote = initTable[string, FileEntry]()
  for item in msg.getOrDefault("items"):
    let sc = item.getOrDefault("scope").getStr()
    let id = item.getOrDefault("id").getStr()
    if sc in SupportedScopes and safeRelPath(id):
      remote[sc & "/" & id] = FileEntry(
        scope: sc,
        id: id,
        hash: item.getOrDefault("hash").getStr(),
        mtime: item.getOrDefault("mtime").getBiggestInt(),
      )

  let local = collectLocalFiles(scopes, root)
  var pulled = 0
  var pushed = 0

  if allowPull:
    for key, rem in remote:
      let needPull =
        if not local.hasKey(key): true
        else: local[key].hash != rem.hash and rem.mtime > local[key].mtime
      if not needPull: continue
      if dryRun:
        inc pulled
        continue
      if not sendFrame(fd, $(%*{"op": "get", "scope": rem.scope,
          "id": rem.id})):
        break
      var respRaw: string
      if not recvFrame(fd, respRaw): break
      let resp = try: parseJson(respRaw) except CatchableError: continue
      if resp.getOrDefault("ok").getBool(false):
        let data = try: decode(resp.getOrDefault("data_b64").getStr())
          except CatchableError: continue
        let mt = resp.getOrDefault("mtime").getBiggestInt(rem.mtime)
        let full = scopeDir(rem.scope, root) / rem.id
        applySyncedFile(full, data, mt)
        inc pulled

  if allowPush:
    for key, loc in local:
      let needPush =
        if not remote.hasKey(key): true
        elif remote[key].hash == loc.hash: false
        elif loc.mtime > remote[key].mtime: true
        else: loc.mtime == remote[key].mtime and loc.hash > remote[key].hash
      if not needPush: continue
      if dryRun:
        inc pushed
        continue
      let full = scopeDir(loc.scope, root) / loc.id
      let payload = encode(readFile(full))
      if not sendFrame(fd, $(%*{"op": "put", "scope": loc.scope, "id": loc.id,
          "mtime": loc.mtime, "data_b64": payload})):
        break
      var respRaw: string
      if not recvFrame(fd, respRaw): break
      let resp = try: parseJson(respRaw) except CatchableError: continue
      if resp.getOrDefault("ok").getBool(false):
        inc pushed

  discard sendFrame(fd, $(%*{"op": "done"}))
  var ack: string
  discard recvFrame(fd, ack)

  result = (pulled, pushed)
  if root.len == 0:
    let tag = if dryRun: " (dry-run)" else: ""
    echo "  temp: +" & $pulled & " pulled, ↑" & $pushed & " pushed" & tag

proc handleSync*(args: seq[string]) =
  if getEnv("KNOT_PROTO") == "knot-pipe/1":
    let side = getEnv("KNOT_SIDE", "client")
    let fdStr = getEnv("KNOT_PIPE_FD", "")
    delEnv("KNOT_PROTO")
    delEnv("KNOT_PIPE_FD")
    delEnv("KNOT_SIDE")
    let fd =
      if fdStr.len > 0:
        try: cint(parseInt(fdStr))
        except ValueError: cint(-1)
      else: cint(-1)
    if fd < 3:
      die("temp pipe sync requires KNOT_PIPE_FD >= 3", 1)
    let scopes = activeScopes()
    if side == "server":
      runPipeServer(fd, scopes)
    else:
      discard runPipeClient(fd, scopes)
    return

  let knotBin = findExe("knot")
  if knotBin.len == 0:
    die("`knot` binary not found on PATH — install knot to sync temp", 1)
  var cmdArgs = @["sync", "temp"]
  for a in args:
    cmdArgs.add(a)
  let code = execCmd(quoteShellCommand(@[knotBin] & cmdArgs))
  if code != 0:
    quit(code)
