## Locate the resources directory at runtime (development tree or app bundle).

import std/os

when defined(macosx):
  import std/strutils
  import darwin/foundation/[nsbundle, nsstring]

when defined(macosx):
  proc isRunningInBundle(): bool =
    let mainBundle = NSBundle.mainBundle()
    if mainBundle == nil:
      return false
    result = ".app" in $mainBundle.bundlePath()

proc resourceDir*(): string =
  ## The directory holding fonts, themes and icons.
  when defined(macosx):
    if isRunningInBundle():
      result = getAppDir() / ".." / "Resources" / "resources"
    else:
      result = getCurrentDir() / "resources"
  elif defined(linux):
    when defined(release):
      if existsEnv("APPDIR"):
        result = getEnv("APPDIR") / "usr" / "share" / "drift" / "resources"
      else:
        result = "/usr/share/drift/resources"
    else:
      result = getCurrentDir() / "resources"
  else:
    result = getCurrentDir() / "resources"
