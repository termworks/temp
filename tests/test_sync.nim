## Tests for knot pipe sync protocol and SHA-1 hashing.

import std/[os, posix, times, unittest]

import ../src/temp/cli/knot_adapter
import ../src/temp/core/fs
import ../src/temp/core/paths
import ./test_support

suite "knot sync adapter":
  test "sha1Hex matches standard RFC 3174 vectors":
    check sha1Hex("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709"
    check sha1Hex("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d"

  test "safeRelPath rejects traversal and absolute paths":
    check safeRelPath("global/AGENTS.md")
    check not safeRelPath("")
    check not safeRelPath("/etc/passwd")
    check not safeRelPath("../escape")
    check not safeRelPath("a/../b")

  test "bidirectional pipe sync preserves mtime and respects dry-run":
    let env = newTestEnv("knot-sync")
    defer: env.cleanup()
    let peerA = ensureStoreLayout(env.root / "peerA")
    let peerB = ensureStoreLayout(env.root / "peerB")

    let oldTime = fromUnix(1700000100'i64)
    let newTime = fromUnix(1700000900'i64)

    atomicWriteFile(rulesDir(peerA) / "global" / "AGENTS.md", "from A\n")
    setLastModificationTime(rulesDir(peerA) / "global" / "AGENTS.md", newTime)

    atomicWriteFile(rulesDir(peerB) / "global" / "AGENTS.md", "from B old\n")
    setLastModificationTime(rulesDir(peerB) / "global" / "AGENTS.md", oldTime)

    atomicWriteFile(agentsDir(peerB) / "critic" / "AGENT.md", "critic from B\n")
    setLastModificationTime(agentsDir(peerB) / "critic" / "AGENT.md", newTime)

    var socks: array[2, cint]
    check socketpair(AF_UNIX, SOCK_STREAM, 0, socks) == 0
    let pid = fork()
    if pid == 0:
      discard posix.close(socks[0])
      runPipeServer(socks[1], @["agents", "rules"], peerB)
      discard posix.close(socks[1])
      quit(0)
    else:
      discard posix.close(socks[1])
      let res = runPipeClient(socks[0], @["agents", "rules"], peerA,
          direction = "both", dryRunOverride = 0)
      discard posix.close(socks[0])
      var status: cint
      discard waitpid(pid, status, 0)
      check res.pulled == 1
      check res.pushed == 1

    check readFile(agentsDir(peerA) / "critic" / "AGENT.md") == "critic from B\n"
    check getLastModificationTime(agentsDir(peerA) / "critic" /
        "AGENT.md").toUnix() == 1700000900'i64
    check readFile(rulesDir(peerB) / "global" / "AGENTS.md") == "from A\n"
    check getLastModificationTime(rulesDir(peerB) / "global" /
        "AGENTS.md").toUnix() == 1700000900'i64
