import std/[os, strutils, tables, unittest, unicode, nre]
import uirelays/screen
import ../src/utils/dir_search
import ../src/ui/search_panel
import ../src/editor/buffer_search

proc makeTree(root: string) =
  if dirExists(root): removeDir(root)
  createDir(root / "src")
  createDir(root / "node_modules")
  createDir(root / "skipdir")
  createDir(root / ".git")
  writeFile(root / "src" / "a.nim", "needle one\nsecond needle line\n")
  writeFile(root / "src" / "b.txt", "needle in text\n")
  writeFile(root / "src" / "unsaved.nim", "clean on disk\n")
  writeFile(root / "node_modules" / "dep.nim", "needle dependency\n")
  writeFile(root / "skipdir" / "x.nim", "needle skipped\n")
  writeFile(root / ".git" / "config", "needle git\n")
  writeFile(root / "src" / "binary.dat", "abc\0needle\n")

proc runAll(s: var DirSearch): seq[DirSearchMatch] =
  result = @[]
  while s.active:
    for m in s.step(1): result.add m

suite "dir search":
  test "glob and exclusion rules":
    check globMatch("*.c", "x.c")
    check not globMatch("*.c", "x.h")
    check globMatch("a*", "a")
    check globMatch("?.nim", "a.nim")
    check not globMatch("?.nim", "ab.nim")
    check globMatch("src/*.nim", "src/x.nim")

  test "finds matches with line, column, preview and filters":
    let root = getTempDir() / "drift_dir_search_test"
    makeTree(root)
    defer:
      if dirExists(root): removeDir(root)
    var s = startDirSearch(root, "needle", {ignoreCase},
                           @["*.txt", "skipdir", "node_modules"], initTable[string, string]())
    let hits = runAll(s)
    var paths: seq[string] = @[]
    for m in hits:
      paths.add relativePath(m.path, root)
    check "src/a.nim" in paths
    check "src/b.txt" notin paths
    check "src/binary.dat" notin paths
    check "node_modules/dep.nim" notin paths
    check "skipdir/x.nim" notin paths
    check ".git/config" notin paths
    let first = hits[0]
    check first.line == 0
    check first.col == 0
    check first.preview == "needle one"
    check s.files == 1
    check s.matches == 2
    check s.summary(false).contains("2 lines in 1 files")
    check s.summary(false).contains("files searched in")

  test "extension whitelist and unsaved buffer content":
    let root = getTempDir() / "drift_dir_search_test2"
    makeTree(root)
    defer:
      if dirExists(root): removeDir(root)
    let unsavedPath = root / "src" / "unsaved.nim"
    var unsaved = initTable[string, string]()
    unsaved[unsavedPath] = "prefix needle here\n"
    var s = startDirSearch(root, "needle", {ignoreCase}, @[],
                           unsaved, @["nim"])
    let hits = runAll(s)
    var foundUnsaved = false
    for m in hits:
      check m.path.endsWith(".nim")
      if m.path == unsavedPath:
        foundUnsaved = true
        check m.line == 0
        check m.col == 7
        check m.matchLen == 6
    check foundUnsaved
    check s.summary(false).contains("*.nim")

  test "match cap reports truncated state":
    let root = getTempDir() / "drift_dir_search_cap"
    if dirExists(root): removeDir(root)
    createDir(root)
    defer:
      if dirExists(root): removeDir(root)
    var content = ""
    for i in 0 ..< MaxSearchMatches + 20:
      content.add "needle\n"
    writeFile(root / "big.txt", content)
    var s = startDirSearch(root, "needle", {ignoreCase}, @[],
                           initTable[string, string]())
    let hits = runAll(s)
    check hits.len == MaxSearchMatches
    check s.truncated
    check not s.active
    check s.summary(false).contains("stopped at")

  test "invalid regex raises early":
    let root = getTempDir() / "drift_dir_search_regex"
    if dirExists(root): removeDir(root)
    createDir(root)
    defer:
      if dirExists(root): removeDir(root)
    expect RegexError:
      discard startDirSearch(root, "[", {useRegex}, @[],
                             initTable[string, string]())

  test "search panel streams workspace results with unsaved buffers":
    let root = getTempDir() / "drift_dir_search_panel"
    makeTree(root)
    defer:
      if dirExists(root): removeDir(root)
    let unsavedPath = root / "src" / "unsaved.nim"
    var panel = newSearchPanel(Font(0), FontMetrics())
    panel.mode = smWorkspace
    panel.workspaceRoot = root
    panel.findText = "needle"
    panel.onCollectUnsaved = proc(): seq[tuple[path: string, text: string]] =
      @[(unsavedPath, "prefix needle here\n")]
    panel.findAll(nil)
    var guard = 0
    while panel.workspaceSearchInProgress and guard < 1000:
      panel.pollWorkspaceSearch()
      inc guard
    check not panel.workspaceSearchInProgress
    check panel.errorText == ""
    var unsavedMatch = false
    for m in panel.workspaceMatches:
      if m.path == unsavedPath:
        unsavedMatch = true
        check m.line == 0
        check m.col == 7
        check m.matchLen == 6
    check unsavedMatch
    check panel.workspaceSummary.contains("lines in")

  test "far-right match preview window includes the match and valid UTF-8":
    let root = getTempDir() / "drift_dir_search_preview_win"
    if dirExists(root): removeDir(root)
    createDir(root)
    defer:
      if dirExists(root): removeDir(root)
    writeFile(root / "long.txt", "é".repeat(100) & "needle" & " tail\n")
    var s = startDirSearch(root, "needle", {ignoreCase}, @[],
                           initTable[string, string]())
    let hits = runAll(s)
    check hits.len == 1
    let m = hits[0]
    check m.col == 200  # byte column in original line (100 two-byte runes)
    check m.preview.startsWith("...")
    check m.previewCol >= 3
    check m.previewCol + 6 <= m.preview.len
    check m.preview[m.previewCol ..< m.previewCol + 6] == "needle"
    check validateUtf8(m.preview) == -1

  test "regex workspace search skips non-UTF8 files without aborting":
    let root = getTempDir() / "drift_dir_search_nonutf8"
    if dirExists(root): removeDir(root)
    createDir(root)
    defer:
      if dirExists(root): removeDir(root)
    writeFile(root / "good.txt", "needle here\n")
    writeFile(root / "bad.bin", "\xff\xfe\xfa" & "needle\n")
    var s = startDirSearch(root, "needl.", {useRegex}, @[],
                           initTable[string, string]())
    let hits = runAll(s)
    check hits.len == 1
    check hits[0].path.endsWith("good.txt")
    check not s.limitHit
