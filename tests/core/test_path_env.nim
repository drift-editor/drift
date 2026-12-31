import std/[unittest, os, strutils]
import ../../src/core/path_env

suite "path_env":
  test "mergePathEntries preserves order and appends missing dirs":
    let merged = mergePathEntries("/usr/bin:/bin", @["/opt/homebrew/bin", "/usr/bin", "/Users/x/.nimble/bin"])
    check merged == "/usr/bin:/bin:/opt/homebrew/bin:/Users/x/.nimble/bin"

  test "mergePathEntries skips empty entries":
    let merged = mergePathEntries("::/bin:", @["", "  ", "/bin", "/usr/bin"])
    check merged == "/bin:/usr/bin"

  test "augmentPathFromShell adds nimble bin to minimal GUI PATH":
    when not defined(windows):
      let oldPath = getEnv("PATH")
      defer: putEnv("PATH", oldPath)
      putEnv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
      augmentPathFromShell()
      check (getHomeDir() / ".nimble" / "bin") in getEnv("PATH").split(PathSep)
