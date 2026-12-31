## Drift Editor - Entry Point

import std/os
import app/app
import core/config
import core/cli
import core/env_guard
import core/path_env

proc printUsage() =
  echo "Drift Editor"
  echo "Usage: drift [options] [file|dir]"
  echo ""
  echo "Options:"
  echo "  -w, --width <px>         Window width (default: 1200)"
  echo "  -h, --height <px>        Window height (default: 800)"
  echo "  -t, --title <title>      Window title"
  echo "  --folder, --root <dir>   Workspace folder to show in the sidebar"
  echo "  --ai, --ai-panel         Open the AI chat panel at startup"
  echo "  --sidebar <panel>        Sidebar: explorer, search, git, debug, outline, none"
  echo "  --bottom-panel <panel>   Bottom panel: problems, terminal, pty, debug, none"
  echo "  --line <n>               Jump to 1-based line after opening a file"
  echo "  --col <n>                Jump to 1-based column (with --line)"
  echo "  --theme <name>           Override theme for this run"
  echo "  --screenshot <path>      Save a PNG of the window after startup and exit"
  echo "  --screenshot-delay <ms>  Wait before --screenshot capture (default: 1000)"
  echo "  -?, --help               Show this help"

proc main() =
  scrubDyldLibraryPathAndReexec()
  setupPath()
  var config = loadConfig()

  var args: seq[string] = @[]
  for i in 1 .. paramCount():
    args.add paramStr(i)
  let options = parseCli(args, config)
  for err in options.errors:
    stderr.writeLine(err)
  if options.showHelp:
    printUsage()
    return

  let app = createApp(config)
  app.init()

  var openedRoot = ""
  if options.folder.len > 0:
    let root = options.folder.absolutePath()
    if dirExists(root):
      app.openFolder(root)
      app.addRecentFolder(root)
      app.hideWelcome()
      openedRoot = root
    else:
      stderr.writeLine("Path does not exist: " & root)

  if options.positional.len > 0:
    let path = options.positional.absolutePath()
    if fileExists(path):
      discard app.openFile(path)
      if openedRoot.len == 0:
        let root = parentDir(path)
        if root.len > 0:
          app.openFolder(root)
          app.addRecentFolder(root)
          openedRoot = root
      app.hideWelcome()
      app.setStartupPosition(options.line, max(options.col, 1))
    elif dirExists(path):
      if openedRoot.len == 0:
        app.openFolder(path)
        app.addRecentFolder(path)
        openedRoot = path
      app.hideWelcome()
    else:
      stderr.writeLine("Path does not exist: " & path)

  app.configureStartupView(options.showAiPanel, options.sidebarPanel,
                           options.bottomPanel)
  app.run(options.screenshotPath, options.screenshotDelayMs)
  app.cleanup()

when isMainModule:
  main()
