## Tests for web_search tool — DuckDuckGo API integration.
import std/strutils
import ../src/services/builtin_ai

proc assertEq[T](a, b: T, msg: string = "") =
  if a != b:
    echo "FAIL: ", msg, " expected ", b, " got ", a
    quit(1)

# --- Basic webSearch returns non-empty result for a known topic ---
let result1 = webSearch("Nim programming language")
assertEq(result1.len > 0, true, "search for 'Nim programming language' should return results")
let lower = result1.toLowerAscii()
assertEq("nim" in lower, true, "Nim search should mention nim")

# --- Search with zero results fallback ---
let result2 = webSearch("xyzkkzzmnotarealthing2024")
assertEq("(no results found for:" in result2, true, "unknown query returns fallback message")

# --- Search with special characters (URL encoding) ---
let result3 = webSearch("C++ programming")
assertEq(result3.len > 0, true, "search with special characters should work")

# --- Search for a definition (DuckDuckGo instant answer) ---
let result4 = webSearch("define entropy")
assertEq(result4.len > 0, true, "define query should return results")

# --- Empty query is not tested here (validation is in executeBuiltinTool) ---

echo "All web_search tests passed!"
