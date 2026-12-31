## Ensure PATH includes user tool directories when launched from a GUI
## (Finder/Dock on macOS or desktop launchers pass only minimal system PATH).

import std/[os, osproc, strutils]

proc samePathEntry(a, b: string): bool =
  when defined(windows):
    result = a.cmpIgnoreCase(b) == 0
  else:
    result = a == b

proc mergePathEntries*(currentPath: string, additions: openArray[string]): string =
  ## Keep existing PATH order, appending only non-empty unseen directories.
  var seen: seq[string] = @[]
  var entries: seq[string] = @[]
  for entry in currentPath.split(PathSep):
    let dir = entry.strip()
    if dir.len == 0:
      continue
    var dup = false
    for s in seen:
      if samePathEntry(s, dir):
        dup = true
        break
    if not dup:
      seen.add dir
      entries.add dir
  for item in additions:
    let dir = item.strip()
    if dir.len == 0:
      continue
    var dup = false
    for s in seen:
      if samePathEntry(s, dir):
        dup = true
        break
    if not dup:
      seen.add dir
      entries.add dir
  result = entries.join($PathSep)

when not defined(windows):
  proc getLoginShellPath*(): string =
    let shell = getEnv("SHELL")
    let loginShell = if shell.len > 0: shell else: "/bin/sh"
    let beginMark = "__DRIFT_PATH_BEGIN__"
    let endMark = "__DRIFT_PATH_END__"
    let script = "printf '" & beginMark & "%s" & endMark & "' \"$PATH\""
    let cmd = quoteShell(loginShell) & " -l -c " & quoteShell(script)
    try:
      let (output, exitCode) = execCmdEx(cmd, options = {poStdErrToStdOut})
      if exitCode == 0:
        let first = output.rfind(beginMark)
        let last = output.rfind(endMark)
        if first >= 0 and last > first:
          let extracted = output[first + beginMark.len ..< last].strip()
          if extracted.contains("/"):
            return extracted
    except CatchableError:
      discard

proc setupPath*() =
  ## Augment process PATH so `findExe` and child processes spawned by servers
  ## (LSP/DAP/terminal) can locate user-installed tools.
  var additions: seq[string] = @[]
  let home = getHomeDir()
  when not defined(windows):
    let currentEntries = getEnv("PATH").split(PathSep)
    let nimbleBin = home / ".nimble" / "bin"
    let hasNimbleBin = nimbleBin in currentEntries
    let hasPkgBin = "/opt/homebrew/bin" in currentEntries or
                    "/usr/local/bin" in currentEntries
    if not (hasNimbleBin and hasPkgBin):
      let shellPath = getLoginShellPath()
      if shellPath.len > 0:
        additions.add shellPath.split(PathSep)
      for dir in [nimbleBin, home / ".cargo" / "bin", home / ".local" / "bin",
                  "/opt/homebrew/bin", "/usr/local/bin"]:
        additions.add dir
  else:
    for dir in [home / ".nimble" / "bin", home / ".cargo" / "bin",
                getEnv("APPDATA") / "npm", home / ".local" / "bin"]:
      if dir.len > 0 and dirExists(dir):
        additions.add dir

  if additions.len > 0:
    let merged = mergePathEntries(getEnv("PATH"), additions)
    if merged.len > 0 and merged != getEnv("PATH"):
      putEnv("PATH", merged)
