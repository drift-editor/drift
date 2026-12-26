## Platform-aware search engine helpers
## Chooses ripgrep (rg) when available, falls back to grep on Unix or
## findstr on Windows, and finally to a pure-Nim recursive fallback when no
## external tool is present.

import std/[os, strutils, osproc, re]

type
  SearchTool* = enum
    stRipgrep
    stGrep
    stFindstr
    stFallback

  WorkspaceSearchArgs* = object
    ## Input bundle passed to the background workspace-search thread.
    findText*: string
    workspaceRoot*: string
    caseSensitive*: bool
    useRegex*: bool
    excludedDirs*: seq[string]
    excludedExts*: seq[string]
    chan*: ptr Channel[string]

const
  DefaultExcludedDirs* = [".git", "node_modules", ".nimble", "dist", "build", ".cache"]
  DefaultExcludedExts* = [".exe", ".dll", ".so", ".dylib", ".png", ".jpg", ".jpeg",
                          ".gif", ".ico", ".woff", ".woff2", ".ttf", ".eot", ".mp3",
                          ".mp4", ".avi", ".mov", ".zip", ".tar", ".gz", ".rar",
                          ".7z", ".pdf", ".doc", ".docx", ".xls", ".xlsx"]

proc detectSearchTool*(): SearchTool =
  ## Pick the best available search tool for the current platform.
  if findExe("rg").len > 0:
    return stRipgrep
  when defined(windows):
    if findExe("findstr").len > 0:
      return stFindstr
  else:
    if findExe("grep").len > 0:
      return stGrep
  return stFallback

proc isExcludedDir(name: string; excludedDirs: openArray[string]): bool =
  for d in excludedDirs:
    if name == d:
      return true
  return false

proc isExcludedExt(path: string; excludedExts: openArray[string]): bool =
  let ext = path.splitFile.ext.toLowerAscii()
  for e in excludedExts:
    if ext == e:
      return true
  return false

proc shouldSkipPath(path: string; excludedDirs, excludedExts: openArray[string];
                    root = ""): bool =
  if path.len == 0: return false
  let rel = if root.len > 0: relativePath(path, root) else: path
  for part in rel.split({DirSep, AltSep}):
    if part.len > 0 and isExcludedDir(part, excludedDirs):
      return true
  if fileExists(path) and isExcludedExt(path, excludedExts):
    return true
  return false

proc buildSearchTextCmd*(pattern: string; workspaceRoot: string;
                         caseSensitive, useRegex: bool;
                         excludedDirs: openArray[string] = DefaultExcludedDirs;
                         excludedExts: openArray[string] = DefaultExcludedExts): string =
  ## Build a command that searches file contents and prints matches in the
  ## ``path:line:preview`` format. Returns "" if no external tool is available
  ## (caller should use the fallback).
  let tool = detectSearchTool()
  let quotedPattern = quoteShell(pattern)
  case tool
  of stRipgrep:
    var cmd = "rg -n --no-heading --color never"
    if not caseSensitive: cmd &= " -i"
    if not useRegex: cmd &= " -F"
    var excludeArg = ""
    for dir in excludedDirs:
      if excludeArg.len > 0: excludeArg.add(" ")
      excludeArg.add("--glob !*/" & dir & "/*")
    for ext in excludedExts:
      if excludeArg.len > 0: excludeArg.add(" ")
      excludeArg.add("--glob !*" & ext)
    cmd &= " " & excludeArg & " -- " & quotedPattern & " ."
    return cmd
  of stGrep:
    var cmd = "grep -rn"
    if not caseSensitive: cmd &= " -i"
    if not useRegex: cmd &= " -F"
    var excludeArg = ""
    for dir in excludedDirs:
      if excludeArg.len > 0: excludeArg.add(" ")
      excludeArg.add("--exclude-dir=" & quoteShell(dir))
    for ext in excludedExts:
      if excludeArg.len > 0: excludeArg.add(" ")
      excludeArg.add("--exclude=*" & ext)
    cmd &= " " & excludeArg & " -- " & quotedPattern & " ."
    return cmd
  of stFindstr:
    var cmd = "findstr /n /s"
    if not caseSensitive: cmd &= " /i"
    if useRegex: cmd &= " /r"
    else: cmd &= " /l"
    # findstr has limited exclusion support; skip extensions only via /c:path exclusions
    for ext in excludedExts:
      cmd &= " /c:" & quoteShell("*" & ext)
    cmd &= " " & quotedPattern & " *"
    return cmd
  of stFallback:
    return ""

proc buildFindFilesCmd*(pattern: string; workspaceRoot: string;
                        excludedDirs: openArray[string] = DefaultExcludedDirs;
                        excludedExts: openArray[string] = DefaultExcludedExts): string =
  ## Build a command that lists files matching a glob. Returns "" if no
  ## external tool is available.
  let tool = detectSearchTool()
  case tool
  of stRipgrep:
    return "rg --files -g " & quoteShell(pattern) & " ."
  of stGrep:
    # No native glob support; use shell find + grep as a reasonable fallback.
    return "find . -type f -print"
  of stFindstr:
    return "dir /s /b *"
  of stFallback:
    return ""

proc fallbackSearchText*(pattern, workspaceRoot: string;
                         caseSensitive, useRegex: bool;
                         excludedDirs: openArray[string] = DefaultExcludedDirs;
                         excludedExts: openArray[string] = DefaultExcludedExts): string =
  ## Pure-Nim recursive text search fallback. Returns output in
  ## ``path:line:preview`` format (1-based line numbers, matching rg/grep).
  result = ""
  if pattern.len == 0: return
  var rePat: Regex
  if useRegex:
    let flags = if caseSensitive: {reStudy} else: {reStudy, reIgnoreCase}
    try:
      rePat = re(pattern, flags)
    except RegexError:
      return "Error: invalid regex"
  let query = if caseSensitive: pattern else: pattern.toLowerAscii()
  var matches = 0
  const MaxMatches = 500
  for path in walkDirRec(workspaceRoot):
    if matches >= MaxMatches: break
    if shouldSkipPath(path, excludedDirs, excludedExts, workspaceRoot):
      continue
    if not fileExists(path):
      continue
    var content = ""
    try:
      content = readFile(path)
    except CatchableError:
      continue
    let relPath = relativePath(path, workspaceRoot)
    var pos = 0
    var lineNum = 1
    while pos <= content.len and matches < MaxMatches:
      var lineEnd = pos
      while lineEnd < content.len and content[lineEnd] notin {'\L', '\r'}:
        inc lineEnd
      let lineSlice = content[pos ..< lineEnd]
      var found = false
      if useRegex:
        let bounds = findBounds(lineSlice, rePat, 0)
        found = bounds.first >= 0
      else:
        let target = if caseSensitive: lineSlice else: lineSlice.toLowerAscii()
        found = target.find(query) >= 0
      if found:
        if result.len > 0: result.add("\n")
        result.add(relPath & ":" & $lineNum & ":" & lineSlice)
        inc matches
      if lineEnd >= content.len:
        break
      pos = lineEnd
      if content[pos] == '\r':
        inc pos
        if pos < content.len and content[pos] == '\n':
          inc pos
      elif content[pos] == '\n':
        inc pos
      inc lineNum

proc matchGlobPattern*(path, pattern: string): bool =
  ## Simple glob matcher supporting '*' and '?'.
  var i = 0
  var j = 0
  result = true
  while i < pattern.len and j < path.len:
    if pattern[i] == '*':
      inc i
      if i >= pattern.len:
        j = path.len
        break
      let next = pattern[i]
      while j < path.len and path[j] != next:
        inc j
      if j >= path.len:
        return false
    elif pattern[i] == '?':
      inc i
      inc j
    else:
      if pattern[i] != path[j]:
        return false
      inc i
      inc j
  if i < pattern.len and pattern[i] == '*':
    inc i
  return i == pattern.len and j == path.len

proc fallbackFindFiles*(pattern, workspaceRoot: string;
                        excludedDirs: openArray[string] = DefaultExcludedDirs;
                        excludedExts: openArray[string] = DefaultExcludedExts): string =
  ## Pure-Nim recursive file listing fallback using glob matching.
  result = ""
  if pattern.len == 0: return
  for path in walkDirRec(workspaceRoot):
    if shouldSkipPath(path, excludedDirs, excludedExts, workspaceRoot):
      continue
    if not fileExists(path):
      continue
    let relPath = relativePath(path, workspaceRoot)
    if relPath.matchGlobPattern(pattern):
      if result.len > 0: result.add("\n")
      result.add(relPath)

proc workspaceSearchThreadProc*(args: WorkspaceSearchArgs) {.thread.} =
  ## Runs the configured search command (or the pure-Nim fallback) in a
  ## background thread and sends the raw output back through ``args.chan``.
  let cmd = buildSearchTextCmd(args.findText, args.workspaceRoot,
                               args.caseSensitive, args.useRegex,
                               args.excludedDirs, args.excludedExts)
  var output = ""
  if cmd.len > 0:
    let (outStr, _) = execCmdEx(cmd, workingDir = args.workspaceRoot)
    output = outStr
  else:
    output = fallbackSearchText(args.findText, args.workspaceRoot,
                                args.caseSensitive, args.useRegex,
                                args.excludedDirs, args.excludedExts)
  args.chan[].send(output)
