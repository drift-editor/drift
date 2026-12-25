import std/options
import ../src/core/navigation_history

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

proc loc(path: string; line: int; col = 0; firstLine = 0): NavLocation =
  NavLocation(path: path, line: line, col: col, firstLine: firstLine)

# --- empty history ---
var h = newNavigationHistory()
assertEq(h.len, 0, "empty len")
assertEq(h.canBack, false, "empty canBack")
assertEq(h.canForward, false, "empty canForward")
assertEq(h.back().isNone, true, "empty back")
assertEq(h.forward().isNone, true, "empty forward")
assertEq(h.current().isNone, true, "empty current")

# --- single entry ---
h.record(loc("a.nim", 10), now = 1000)
assertEq(h.len, 1, "one entry")
assertEq(h.canBack, false, "single canBack")
assertEq(h.canForward, false, "single canForward")
assertEq(h.current().get().line, 10, "current line")

# --- cross-file pushes and back/forward ---
h.record(loc("b.nim", 20), now = 2000)
h.record(loc("c.nim", 30), now = 3000)
assertEq(h.len, 3, "three entries")
assertEq(h.back().get().path, "b.nim", "back to b")
assertEq(h.back().get().path, "a.nim", "back to a")
assertEq(h.canBack, false, "at start cannot back")
assertEq(h.back().isNone, true, "back at start is none")
assertEq(h.forward().get().path, "b.nim", "forward to b")
assertEq(h.forward().get().path, "c.nim", "forward to c")
assertEq(h.canForward, false, "at end cannot forward")
assertEq(h.forward().isNone, true, "forward at end is none")

# --- dedupe identical place, refresh viewport ---
h = newNavigationHistory()
h.record(loc("a.nim", 10, 0, 5), now = 1000)
h.record(loc("a.nim", 10, 0, 8), now = 1100)
assertEq(h.len, 1, "dedupe same place")
assertEq(h.current().get().firstLine, 8, "viewport refreshed")

# --- small same-file movement coalesces (non-forced) ---
h = newNavigationHistory()
h.record(loc("a.nim", 10), now = 1000)
h.record(loc("a.nim", 12), now = 5000)
assertEq(h.len, 1, "small move coalesced")
assertEq(h.current().get().line, 12, "coalesced line updated")

# --- forced jump pushes even within coalesce distance ---
h.record(loc("a.nim", 14), force = true, now = 9000)
assertEq(h.len, 2, "forced push")

# --- large same-file movement pushes ---
h = newNavigationHistory()
h.record(loc("a.nim", 10), now = 1000)
h.record(loc("a.nim", 40), now = 5000)
assertEq(h.len, 2, "large move pushed")

# --- new jump truncates forward branch ---
h = newNavigationHistory()
h.record(loc("a.nim", 1), now = 1000)
h.record(loc("b.nim", 2), now = 2000)
h.record(loc("c.nim", 3), now = 3000)
discard h.back()
h.record(loc("d.nim", 4), now = 4000)
assertEq(h.len, 3, "forward truncated")
assertEq(h.canForward, false, "no forward after new jump")
assertEq(h.current().get().path, "d.nim", "current is new jump")
assertEq(h.back().get().path, "b.nim", "back skips truncated branch")

# --- provisional arrival refined by same-file jump within window ---
h = newNavigationHistory()
h.record(loc("a.nim", 1), provisional = true, now = 1000)
h.record(loc("a.nim", 50), force = true, now = 1100)
assertEq(h.len, 1, "open+gotoLine is one entry")
assertEq(h.current().get().line, 50, "arrival refined to jump target")

# --- provisional window expires ---
h = newNavigationHistory()
h.record(loc("a.nim", 1), provisional = true, now = 1000)
h.record(loc("a.nim", 50), force = true, now = 2000)
assertEq(h.len, 2, "expired provisional not merged")

# --- provisional does not merge across files ---
h = newNavigationHistory()
h.record(loc("a.nim", 1), provisional = true, now = 1000)
h.record(loc("b.nim", 5), force = true, now = 1100)
assertEq(h.len, 2, "cross-file always pushes")

# --- fixed entry is not refined by later same-file jump ---
h = newNavigationHistory()
h.record(loc("a.nim", 10), now = 1000)
h.record(loc("a.nim", 50), force = true, now = 1100)
assertEq(h.len, 2, "fixed entry kept")
assertEq(h.back().get().line, 10, "back returns to departure")

# --- re-recording the same place settles a provisional entry ---
h = newNavigationHistory()
h.record(loc("a.nim", 10), provisional = true, now = 1000)
h.record(loc("a.nim", 10), now = 1100)
h.record(loc("a.nim", 50), force = true, now = 1200)
assertEq(h.len, 2, "settled provisional not merged")

# --- capacity drops oldest ---
h = newNavigationHistory(capacity = 3)
h.record(loc("a.nim", 1), now = 1000)
h.record(loc("b.nim", 2), now = 2000)
h.record(loc("c.nim", 3), now = 3000)
h.record(loc("d.nim", 4), now = 4000)
assertEq(h.len, 3, "capacity enforced")
assertEq(h.current().get().path, "d.nim", "current after cap")
assertEq(h.back().get().path, "c.nim", "back after cap")
assertEq(h.back().get().path, "b.nim", "back twice after cap")
assertEq(h.canBack, false, "oldest dropped")

# --- untitled (empty path) ignored ---
h = newNavigationHistory()
h.record(loc("", 1), now = 1000)
assertEq(h.len, 0, "empty path ignored")

# --- location fields survive back/forward ---
h = newNavigationHistory()
h.record(loc("a.nim", 10, 3, 7), now = 1000)
h.record(loc("b.nim", 20, 4, 15), now = 2000)
let restored = h.back().get()
assertEq(restored.path, "a.nim", "restored path")
assertEq(restored.line, 10, "restored line")
assertEq(restored.col, 3, "restored col")
assertEq(restored.firstLine, 7, "restored viewport")

# --- clear ---
h.clear()
assertEq(h.len, 0, "clear len")
assertEq(h.canBack, false, "clear canBack")
assertEq(h.canForward, false, "clear canForward")

echo "OK: test_navigation_history"