import ../src/core/config
import ../src/core/cli

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

block:
  var cfg = defaultConfig()
  let opts = parseCli(["--width", "1600", "--height", "900", "--title", "Shot",
                       "--folder", ".", "--ai", "--sidebar", "git",
                       "--bottom-panel", "terminal", "--line", "42",
                       "--col", "7", "--theme", "catppuccin-mocha",
                       "--screenshot", "/tmp/shot.png", "--screenshot-delay", "1500",
                       "app.nim"],
                      cfg)
  check(opts.errors.len == 0, $opts.errors)
  check(cfg.windowWidth == 1600 and cfg.windowHeight == 900, "size parsed")
  check(cfg.windowTitle == "Shot", "title parsed")
  check(opts.folder == ".", "folder parsed")
  check(opts.showAiPanel, "ai panel flag parsed")
  check(opts.sidebarPanel == "git", "sidebar panel parsed")
  check(opts.bottomPanel == "terminal", "bottom panel parsed")
  check(opts.line == 42 and opts.col == 7, "line/col parsed")
  check(cfg.theme == "catppuccin-mocha", "theme override parsed")
  check(opts.screenshotPath == "/tmp/shot.png", "screenshot path parsed")
  check(opts.screenshotDelayMs == 1500, "screenshot delay parsed")
  check(opts.positional == "app.nim", "positional parsed")

block:
  var cfg = defaultConfig()
  let opts = parseCli(["--ai-panel", "--bottom", "PROBLEMS", "--root", "src"], cfg)
  check(opts.errors.len == 0, $opts.errors)
  check(opts.showAiPanel and opts.bottomPanel == "problems", "aliases and case normalize")
  check(opts.folder == "src", "root alias")

block:
  var cfg = defaultConfig()
  let opts = parseCli(["--bottom-panel", "wat", "--line", "x"], cfg)
  check(opts.errors.len == 2, $opts.errors)
  check(opts.bottomPanel.len == 0 and opts.line == 0, "invalid options ignored")

block:
  var cfg = defaultConfig()
  let opts = parseCli(["--help"], cfg)
  check(opts.showHelp, "help flag")

echo "All CLI option tests passed!"
