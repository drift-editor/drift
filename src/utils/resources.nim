## Locate the resources directory at runtime (development tree or app bundle).

import std/os

proc resourceDir*(): string =
  ## The directory holding fonts, themes and icons. Check the layouts the app
  ## can be run from: next to the executable, inside a macOS app bundle, in a
  ## Linux installation, and finally the source tree used during development.
  let exeDir = getAppDir()
  let candidates = [
    exeDir / "resources",
    exeDir.parentDir / "resources",
    exeDir.parentDir / "Resources" / "resources",
    exeDir / "usr" / "share" / "drift" / "resources",
    exeDir.parentDir / "share" / "drift" / "resources",
    getCurrentDir() / "resources",
    currentSourcePath().parentDir.parentDir.parentDir / "resources"
  ]
  for candidate in candidates:
    if fileExists(candidate / "FiraCode-Regular.ttf") and
       dirExists(candidate / "themes") and dirExists(candidate / "icons"):
      return candidate
  result = exeDir / "resources"
