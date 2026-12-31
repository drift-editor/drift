## Command-line option parsing for the Drift entry point.

import std/strutils
import ./config

type
  CliOptions* = object
    positional*: string
    folder*: string
    showAiPanel*: bool
    sidebarPanel*: string    ## "", explorer, search, git, debug, outline, none
    bottomPanel*: string     ## "", problems, terminal, debug, none
    line*: int               ## 1-based, 0 when unset
    col*: int                ## 1-based, 0 when unset
    screenshotPath*: string
    screenshotDelayMs*: int
    showHelp*: bool
    errors*: seq[string]

proc parseIntOption(value, name: string; errors: var seq[string];
                    dest: var int) =
  try:
    dest = parseInt(value)
  except ValueError:
    errors.add("Invalid " & name & ": " & value)

proc normalizeSidebar(value: string; errors: var seq[string]): string =
  case value.toLowerAscii()
  of "explorer", "files", "file": "explorer"
  of "search", "find": "search"
  of "git": "git"
  of "debug": "debug"
  of "outline": "outline"
  of "none", "hidden", "off": "none"
  else:
    errors.add("Invalid sidebar panel: " & value & " (expected explorer|search|git|debug|outline|none)")
    ""

proc normalizeBottom(value: string; errors: var seq[string]): string =
  case value.toLowerAscii()
  of "problems", "problem": "problems"
  of "terminal", "term": "terminal"
  of "pty", "vterm": "vterm"
  of "debug": "debug"
  of "none", "hidden", "off": "none"
  else:
    errors.add("Invalid bottom panel: " & value & " (expected problems|terminal|pty|debug|none)")
    ""

proc parseCli*(args: openArray[string]; config: var AppConfig): CliOptions =
  result.screenshotDelayMs = 1000
  var i = 0
  while i < args.len:
    let arg = args[i]
    case arg
    of "--width", "-w":
      if i + 1 < args.len:
        parseIntOption(args[i + 1], "width", result.errors, config.windowWidth)
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--height", "-h":
      if i + 1 < args.len:
        parseIntOption(args[i + 1], "height", result.errors, config.windowHeight)
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--title", "-t":
      if i + 1 < args.len:
        config.windowTitle = args[i + 1]
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--folder", "--root":
      if i + 1 < args.len:
        result.folder = args[i + 1]
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--ai", "--ai-panel", "--show-ai":
      result.showAiPanel = true
    of "--sidebar", "--sidebar-panel":
      if i + 1 < args.len:
        result.sidebarPanel = normalizeSidebar(args[i + 1], result.errors)
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--bottom-panel", "--bottom":
      if i + 1 < args.len:
        result.bottomPanel = normalizeBottom(args[i + 1], result.errors)
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--line":
      if i + 1 < args.len:
        let before = result.errors.len
        parseIntOption(args[i + 1], "line", result.errors, result.line)
        if result.errors.len == before and result.line < 1:
          result.errors.add("Invalid line: " & args[i + 1])
          result.line = 0
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--col":
      if i + 1 < args.len:
        let before = result.errors.len
        parseIntOption(args[i + 1], "column", result.errors, result.col)
        if result.errors.len == before and result.col < 1:
          result.errors.add("Invalid column: " & args[i + 1])
          result.col = 0
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--theme":
      if i + 1 < args.len:
        config.theme = args[i + 1]
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--screenshot":
      if i + 1 < args.len:
        result.screenshotPath = args[i + 1]
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--screenshot-delay":
      if i + 1 < args.len:
        let before = result.errors.len
        parseIntOption(args[i + 1], "screenshot delay", result.errors,
                       result.screenshotDelayMs)
        if result.errors.len == before and result.screenshotDelayMs < 0:
          result.errors.add("Invalid screenshot delay: " & args[i + 1])
          result.screenshotDelayMs = 0
        inc i
      else:
        result.errors.add("Missing value for " & arg)
    of "--help", "-?":
      result.showHelp = true
      return
    else:
      if not arg.startsWith("-") and result.positional.len == 0:
        result.positional = arg
    inc i
