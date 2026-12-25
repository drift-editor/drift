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
createDir(root / ".github")
createDir(root / ".git")
writeFile(root / ".gitignore", "build/\n")
writeFile(root / ".hidden", "")
writeFile(root / ".DS_Store", "")
writeFile(root / "Thumbs.db", "")
writeFile(root / "desktop.ini", "")

var explorer = newFileExplorer()
explorer.setRootPath(root)
let bounds = rect(0, 0, 250, 400)

proc visibleNames(): seq[string] =
  for i in 0 ..< 20:
    let node = explorer.nodeAt(10, 38 + i * 24, bounds)
    if node == nil:
      break
    result.add(node.name)

assertEq(visibleNames(), @["src", "main.nim", "normal.dsym.txt"], "explorer hides metadata and dSYM bundles")

# Click the toggle button overlaid on the right side of the header
let toggleClick = Event(kind: MouseDownEvent, x: bounds.x + bounds.w - 17, y: bounds.y + 15, button: LeftButton)
assertEq(explorer.handleMouse(toggleClick, bounds), true, "toggle button consumes click")
assertEq(explorer.showHiddenFiles, true, "button enables showHiddenFiles")
assertEq(visibleNames(), @[".github", "src", ".DS_Store", ".gitignore", ".hidden", "main.nim", "normal.dsym.txt"], "toggle shows dotfiles and keeps .git hidden")

discard explorer.handleMouse(toggleClick, bounds)
assertEq(explorer.showHiddenFiles, false, "second click disables showHiddenFiles")
assertEq(visibleNames(), @["src", "main.nim", "normal.dsym.txt"], "toggle off restores hidden dotfiles")

removeDir(root)
echo "All file explorer tests passed!"
