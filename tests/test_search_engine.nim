import std/[os, strutils]
import ../src/utils/search_engine

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

# --- Tool detection should not crash ---
let tool = detectSearchTool()
echo "Detected search tool: ", tool
assertEq(tool in {stRipgrep, stGrep, stFindstr, stFallback}, true, "tool is valid")

# --- Command builders should produce non-empty strings when an external tool is present ---
if tool != stFallback:
  let textCmd = buildSearchTextCmd("hello", "/tmp", true, false)
  assertEq(textCmd.len > 0, true, "search text command should not be empty")
  let findCmd = buildFindFilesCmd("*.nim", "/tmp")
  assertEq(findCmd.len > 0, true, "find files command should not be empty")

# --- Fallback text search (self-contained fixture) ---
let root = getTempDir() / "drift_se_test"
if dirExists(root): removeDir(root)
createDir(root / "src")
createDir(root / ".git")
writeFile(root / "src" / "hello.nim", "hello world\nsecond line\nHELLO again\n")
writeFile(root / "src" / "world.nim", "nothing here\n")
writeFile(root / ".git" / "ignored.nim", "hello in git\n")

let textResult = fallbackSearchText("hello", root, true, false)
assertEq(textResult.contains("src/hello.nim"), true, "fallback should find hello.nim")
assertEq(textResult.contains("src/world.nim"), false, "fallback should not find world.nim")
assertEq(textResult.contains(".git"), false, "fallback excludes .git directory")

# --- Fallback is case-insensitive when requested ---
let textResultCi = fallbackSearchText("HELLO", root, false, false)
assertEq(textResultCi.contains("src/hello.nim"), true, "fallback case-insensitive search should work")

# --- Fallback regex search preserves pattern case and escapes ---
let reCs = fallbackSearchText("HELLO", root, true, true)
assertEq(reCs.contains(":3:HELLO again"), true, "regex case-sensitive matches line 3")
assertEq(reCs.contains("src/hello.nim:1:"), false, "regex case-sensitive skips line 1")
let reCi = fallbackSearchText("hello", root, false, true)
assertEq(reCi.contains(":1:hello world"), true, "regex case-insensitive matches line 1")
assertEq(reCi.contains(":3:HELLO again"), true, "regex case-insensitive matches line 3")
let reClass = fallbackSearchText("[A-Z]+", root, true, true)
assertEq(reClass.contains("src/hello.nim"), true, "regex character class not corrupted by lowercasing")
let reBad = fallbackSearchText("[", root, true, true)
assertEq(reBad, "Error: invalid regex", "invalid fallback regex returns error string")

# --- Fallback file search ---
let fileResult = fallbackFindFiles("*.nim", root)
assertEq(fileResult.contains("src/hello.nim"), true, "fallback should find *.nim files")
assertEq(fileResult.contains(".git"), false, "fallback should exclude .git dir")

# --- Glob pattern matching ---
assertEq(matchGlobPattern("src/hello.nim", "*.nim"), true, "glob match *.nim")
assertEq(matchGlobPattern("src/hello.txt", "*.nim"), false, "glob mismatch *.nim")
assertEq(matchGlobPattern("src/a.nim", "src/*.nim"), true, "glob match src/*.nim")
assertEq(matchGlobPattern("a.nim", "?.*"), true, "glob ?.* match")
assertEq(matchGlobPattern("x.nim", "?.*"), true, "glob ?.* match x")
assertEq(matchGlobPattern(".nim", "?.*"), false, "glob ?.* requires char before dot")

removeDir(root)
echo "All search engine tests passed!"
