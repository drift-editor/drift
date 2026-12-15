#!/usr/bin/env nim

mode = ScriptMode.Verbose

import std/[os, strformat]

const
  APP_DIR {.strdefine.} = ""
  APP_FORMAT {.strdefine.} = ""

echo "Build directory: " & APP_DIR

when defined(macosx):
  let resourcesDir = APP_DIR / "Contents" / "Resources" / "resources"
  mkDir(APP_DIR / "Contents" / "Resources")
  if dirExists("resources"):
    cpDir("resources", resourcesDir)
elif defined(windows):
  let resourcesDir = APP_DIR / "resources"
  mkDir(APP_DIR)
  if dirExists("resources"):
    cpDir("resources", resourcesDir)
elif defined(linux):
  let resourcesDir = APP_DIR / "usr" / "share" / "drift" / "resources"
  mkDir(APP_DIR / "usr" / "share" / "drift")
  if dirExists("resources"):
    cpDir("resources", resourcesDir)
