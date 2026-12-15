import std/strutils
import uirelays/screen
import ../src/widgets/theme

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

check contrast(color(0, 0, 0), color(255, 255, 255)) == 2100, "black/white contrast"
check ratioText(2100) == "21.0:1", "ratio text"
check contrast(color(30, 30, 46), color(30, 30, 46)) == 100, "same color contrast"
check contrastProblem(defaultTheme()).len == 0, contrastProblem(defaultTheme())
check contrastProblem(goldenDusk()).len == 0, contrastProblem(goldenDusk())
check contrastProblem(catppuccinMocha()).len == 0, contrastProblem(catppuccinMocha())
check contrastProblem(morningPaper()).len == 0, contrastProblem(morningPaper())
var t: Theme
check findTheme("mocha", t), "find mocha theme"
check not findTheme("missing", t), "unknown theme rejected"
check themeNames().contains("dusk") and themeNames().contains("paper"), "theme names"
echo "All theme contrast tests passed!"
