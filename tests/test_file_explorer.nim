import std/os
import ../src/ui/file_explorer
import uirelays

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

let root = getTempDir() / "drift_file_explorer_filter_test"
removeDir(root)
createDir(root / "src")
createDir(root / "Example.app.dSYM")
writeFile(root / "main.nim", "echo \"test\"\n")
writeFile(root / "normal.dsym.txt", "visible\n")
writeFile(root / ".DS_Store", "")
writeFile(root / "Thumbs.db", "")
writeFile(root / "desktop.ini", "")

var explorer = newFileExplorer()
explorer.setRootPath(root)
let bounds = rect(0, 0, 250, 400)
var names: seq[string]
for i in 0 ..< 10:
  let node = explorer.nodeAt(10, 38 + i * 24, bounds)
  if node == nil:
    break
  names.add(node.name)

assertEq(names, @["src", "main.nim", "normal.dsym.txt"], "explorer hides metadata and dSYM bundles")

removeDir(root)
echo "All file explorer tests passed!"
