import std/[os, strutils]

productName = "Drift"
appId = staticRead(getCurrentDir() / "APPID.txt").strip()

bundleIdentifier = "com.drift.editor"
copyright = "Copyright © 2026 DriftTeam"
minimumSystemVersion = "11.0"
macosCategory = "public.app-category.developer-tools"
appUsesNonExemptEncryption = false
useZopfli = true

maintainer = "DriftTeam"
homepage = "https://github.com/drift-editor/drift"
linuxCategories = @["Development", "TextEditor"]
