## WCAG contrast checks for UI theme tokens and model-select selected row (#61).

import std/[os, strutils, math]
import uirelays/screen
import ../src/ui/theme
import ../src/ui/theme_loader
import ../src/utils/resources

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

proc approxEq(a, b: float; eps = 0.05): bool =
  abs(a - b) <= eps

let white = color(255, 255, 255, 255)
let black = color(0, 0, 0, 255)
check approxEq(contrastRatio(white, black), 21.0), "white/black ratio is 21:1"
check approxEq(contrastRatio(black, white), 21.0), "ratio symmetric"
check approxEq(contrastRatio(white, white), 1.0), "same color ratio is 1:1"

# Accent that already passes for white text stays untouched (e.g. light theme).
let darkBlue = color(0, 102, 204, 255)
check selectedRowBackground(darkBlue) == darkBlue, "already-accessible accent kept as-is"

# Accent from dark.yml (#4B92FF) is darkened to an opaque blue that passes AA.
let themed = loadThemeByName("dark")
let darkSelBg = selectedRowBackground(themed.getColor(tcAccent))
check darkSelBg.a == 255, "selected row bg is opaque"
check darkSelBg != themed.getColor(tcAccent), "dark theme accent darkened for selection"
check contrastRatio(white, darkSelBg) >= 4.5, "dark selected row white text >= 4.5"

let themesDir = resourceDir() / "themes"
check dirExists(themesDir), "themes dir found"
var checked = 0
for file in walkDir(themesDir):
  if file.kind != pcFile or not file.path.endsWith(".yml"): continue
  let t = loadThemeFromYaml(file.path)
  let sec = t.getColor(tcTextSecondary)
  let cSurf = contrastRatio(sec, t.getColor(tcSurface))
  let cBg = contrastRatio(sec, t.getColor(tcBackground))
  check cSurf >= 4.5 and cBg >= 4.5,
    extractFilename(file.path) & " textSecondary contrast surface=" & $cSurf & " bg=" & $cBg

  let selBg = selectedRowBackground(t.getColor(tcAccent))
  let badgeBg = selectedRowBadgeBackground(selBg)
  check selBg.a == 255 and badgeBg.a == 255, "selection colors opaque in " & extractFilename(file.path)
  check contrastRatio(white, selBg) >= 4.5,
    extractFilename(file.path) & " selected row white text >= 4.5"
  check contrastRatio(white, badgeBg) >= 4.5,
    extractFilename(file.path) & " selected badge white text >= 4.5"
  inc checked

check checked >= 8, "expected bundled themes to be checked"
echo "All UI theme contrast tests passed (", checked, " themes)!"
