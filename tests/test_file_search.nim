import std/[os, strutils, algorithm, unittest]
import ../src/utils/file_search

proc makeTree(root: string) =
  if dirExists(root): removeDir(root)
  createDir(root / ".git")
  writeFile(root / "proj.nimble", "")
  createDir(root / "src" / "hexer")
  createDir(root / "src" / "other")
  createDir(root / "src" / "feature")
  createDir(root / "src" / "nimcache")
  createDir(root / "src" / "node_modules" / "pkg")
  createDir(root / "vendor" / "deep" / "src" / "hexer")
  writeFile(root / "src" / "hexer" / "xelim.nim", "")
  writeFile(root / "src" / "hexer" / "helper.nim", "")
  writeFile(root / "src" / "other" / "util.nim", "")
  writeFile(root / "src" / "feature" / "util.nim", "")
  writeFile(root / "src" / "feature" / "foo.nim", "")
  writeFile(root / "src" / "feature" / "foo.rc", "")
  writeFile(root / "src" / "feature" / "foo.ico", "")
  writeFile(root / "src" / "feature" / "foo.ppu", "")
  writeFile(root / "src" / "feature" / ".hidden.nim", "")
  writeFile(root / "src" / "feature" / "noext", "")
  writeFile(root / "src" / "nimcache" / "cache.nim", "")
  writeFile(root / "src" / "node_modules" / "pkg" / "index.nim", "")
  writeFile(root / "vendor" / "deep" / "src" / "hexer" / "xelim.nim", "")

suite "file search":
  test "project root detection and bounds":
    let root = getTempDir() / "drift_file_search_test"
    let loose = getTempDir() / "drift_file_search_loose"
    makeTree(root)
    if dirExists(loose): removeDir(loose)
    createDir(loose / "sub")
    defer:
      if dirExists(root): removeDir(root)
      if dirExists(loose): removeDir(loose)
    check searchRoot(root / "src" / "hexer") == root
    check searchRoot(loose / "sub") == loose / "sub"
    check searchRoot(getHomeDir()) == ""
    check searchRoot($DirSep) == ""

  test "matching and deterministic ranking":
    let root = getTempDir() / "drift_file_search_test2"
    makeTree(root)
    defer:
      if dirExists(root): removeDir(root)
    var truncated = false
    check findInTrees(@[root], @[root], "xelim.nim", truncated) ==
      root / "src" / "hexer" / "xelim.nim"
    check not truncated
    check findInTrees(@[root], @[root], "xelim", truncated).endsWith("src/hexer/xelim.nim")
    check findInTrees(@[root], @[root], "xel", truncated).endsWith("src/hexer/xelim.nim")
    check findInTrees(@[root], @[root], "foo", truncated).endsWith("src/feature/foo.nim")
    check findInTrees(@[root], @[root / "src" / "other"], "util.nim", truncated) ==
      root / "src" / "other" / "util.nim"
    check findInTrees(@[root], @[root / "src" / "feature"], "util.nim", truncated) ==
      root / "src" / "feature" / "util.nim"
    check findInTrees(@[root], @[root], "not/here/helper.nim", truncated) == ""
    check findInTrees(@[root], @[root], "helper.nim", truncated, maxVisited = 1) == ""
    check truncated

  test "walk project files skips hidden and build artifacts":
    let root = getTempDir() / "drift_file_search_test3"
    makeTree(root)
    defer:
      if dirExists(root): removeDir(root)
    var truncated = false
    let files = walkProjectFiles(root, truncated)
    check not truncated
    check root / "src" / "hexer" / "xelim.nim" in files
    check root / "src" / "feature" / "foo.nim" in files
    check root / "src" / "feature" / "foo.ppu" notin files
    check root / "src" / "feature" / ".hidden.nim" notin files
    check root / "src" / "feature" / "noext" notin files
    check root / "src" / "nimcache" / "cache.nim" notin files
    check root / "src" / "node_modules" / "pkg" / "index.nim" notin files
    var sorted = files
    sorted.sort()
    check files == sorted
    var trunc2 = false
    discard walkProjectFiles(root, trunc2, maxVisited = 2)
    check trunc2

  test "smart file resolution and explicit path behavior":
    let root = getTempDir() / "drift_file_search_test4"
    makeTree(root)
    defer:
      if dirExists(root): removeDir(root)
    var truncated = false
    check findFileSmart(@[root], root / "src" / "hexer", "xelim.nim", truncated) ==
      root / "src" / "hexer" / "xelim.nim"
    check findFileSmart(@[root], root, "helper.nim", truncated) ==
      root / "src" / "hexer" / "helper.nim"
    check findFileSmart(@[root], root, "hexer/helper.nim", truncated) ==
      root / "src" / "hexer" / "helper.nim"
    check findFileSmart(@[root], root, "missing.nim", truncated) == ""
    check findFileSmart(@[root], root, root / "missing.nim", truncated) == ""
    check findFileSmart(@[root], root, "not/there/helper.nim", truncated) == ""
    check findFileSmart(@[root], root, "src/hexer/xelim.nim", truncated) ==
      root / "src" / "hexer" / "xelim.nim"

  test "ignored path helper":
    check isIgnoredRelPath(".git/config")
    check isIgnoredRelPath("src/node_modules/pkg/index.nim")
    check isIgnoredRelPath("nimcache_win/foo.c")
    check isIgnoredRelPath("build/foo.ppu")
    check not isIgnoredRelPath("src/hexer/xelim.nim")
