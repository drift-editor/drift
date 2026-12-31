## Ensure PATH includes user tool directories when launched from a GUI
## (Finder/Dock on macOS or desktop launchers pass only minimal system PATH).
## Like Zed, terminal launches (stdout is a TTY) keep their inherited PATH untouched.

import std/[os, osproc, strutils]

when not defined(windows):
  import std/posix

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
      let (output, _) = execCmdEx(cmd, options = {poStdErrToStdOut})
      let first = output.rfind(beginMark)
      let last = output.rfind(endMark)
      if first >= 0 and last > first:
        let extracted = output[first + beginMark.len ..< last].strip()
        if extracted.contains("/"):
          return extracted
    except CatchableError:
      discard

proc augmentPathFromShell*() =
  ## Merge login-shell PATH and common tool directories into process PATH.
  var additions: seq[string] = @[]
  let home = getHomeDir()
  when not defined(windows):
    let shellPath = getLoginShellPath()
    if shellPath.len > 0:
      additions.add shellPath.split(PathSep)
    for dir in [home / ".nimble" / "bin", home / ".cargo" / "bin",
                home / ".local" / "bin", "/opt/homebrew/bin", "/usr/local/bin"]:
      additions.add dir
  else:
    for dir in [home / ".nimble" / "bin", home / ".cargo" / "bin",
                getEnv("APPDATA") / "npm", home / ".local" / "bin"]:
      if dir.len > 0 and dirExists(dir):
        additions.add dir

  if additions.len > 0:
    let current = getEnv("PATH")
    let merged = mergePathEntries(current, additions)
    if merged.len > 0 and merged != current:
      putEnv("PATH", merged)

proc setupPath*() =
  when not defined(windows):
    if isatty(cint(1)) != 0:
      return
    let currentEntries = getEnv("PATH").split(PathSep)
    let hasNimbleBin = (getHomeDir() / ".nimble" / "bin") in currentEntries
    let hasPkgBin = "/opt/homebrew/bin" in currentEntries or
                    "/usr/local/bin" in currentEntries
    if hasNimbleBin and hasPkgBin:
      return
  augmentPathFromShell()
