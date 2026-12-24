import std/strutils
import ../src/ui/markdown_preview

proc testMarkdownPath() =
  doAssert isMarkdownPath("README.md")
  doAssert isMarkdownPath("/tmp/a/b.MARKDOWN")
  doAssert isMarkdownPath("notes.mdown")
  doAssert not isMarkdownPath("main.nim")
  doAssert not isMarkdownPath("README.txt")

proc testLocalPathFromUrl() =
  let base = "/work/project/docs"
  doAssert localPathFromUrl(base, "../assets/logo%20dark.png") == "/work/project/assets/logo dark.png"
  doAssert localPathFromUrl(base, "guide.md#usage") == "/work/project/docs/guide.md"
  doAssert localPathFromUrl(base, "https://example.com/a.png") == ""
  doAssert localPathFromUrl(base, "#section-1") == ""
  doAssert localPathFromUrl(base, "mailto:a@b.com") == ""
  doAssert localPathFromUrl("", "file:///tmp/a.md") == "/tmp/a.md"

proc runsPlainContains(it: PreviewListItem, needle: string): bool =
  for r in it.runs:
    if r.text.contains(needle): return true
  return false

proc testBasicBlocks() =
  let text = """# Title *one*

Some **bold** and *italic* and ~~gone~~ and `code` and [link](https://example.com) &amp; end.

## Sub heading

```nim
let x = 1
proc foo() = discard
```

> Quote line

- [ ] open task
- [x] done task
- plain bullet

1. first
2. second

![logo](assets/logo.png)
"""
  let blocks = parsePreviewBlocks(text)
  doAssert blocks.len >= 8

  # Heading 1
  doAssert blocks[0].kind == pbHeading
  doAssert blocks[0].level == 1
  var h0Text = ""
  for r in blocks[0].runs: h0Text.add r.text
  doAssert h0Text == "Title one", "heading text mismatch: " & h0Text

  # Paragraph runs: bold, italic, strike, code, link, entity
  let para = blocks[1]
  doAssert para.kind == pbParagraph
  var foundBold = false
  var foundCode = false
  var foundLink = false
  var foundStrike = false
  for r in para.runs:
    if r.style.bold and not r.style.code and r.text.contains("bold"): foundBold = true
    if r.style.code and r.text.contains("code"): foundCode = true
    if r.url == "https://example.com" and r.text.contains("link"): foundLink = true
    if r.style.strike and r.text.contains("gone"): foundStrike = true
  doAssert foundBold, "missing bold run"
  doAssert foundCode, "missing inline code run"
  doAssert foundLink, "missing link run"
  doAssert foundStrike, "missing strikethrough run"

  # Code block
  var foundCodeBlock = false
  var foundQuote = false
  var foundTask1 = false
  var foundTask2 = false
  var orderedMarkers: seq[string] = @[]
  var foundImg = false
  for b in blocks:
    case b.kind
    of pbCode:
      foundCodeBlock = b.codeInfo == "nim" and b.codeLines.len >= 2 and b.codeLines[0] == "let x = 1"
    of pbQuote:
      foundQuote = b.children.len > 0 and b.children[0].kind == pbParagraph
    of pbList:
      for it in b.items:
        if it.taskState == 1 and runsPlainContains(it, "open task"): foundTask1 = true
        if it.taskState == 2 and runsPlainContains(it, "done task"): foundTask2 = true
        if it.marker == "1." or it.marker == "2.": orderedMarkers.add it.marker
    of pbImage:
      if b.imageUrl == "assets/logo.png" and b.imageAlt == "logo": foundImg = true
    else: discard
  doAssert foundCodeBlock, "code block mismatch"
  doAssert foundQuote, "blockquote missing"
  doAssert foundTask1 and foundTask2, "task list items missing"
  doAssert orderedMarkers == @["1.", "2."], "ordered markers: " & $orderedMarkers
  doAssert foundImg, "hoisted image block missing"

proc testTable() =
  let md = """| Name | Value | Note |
|:-----|:-----:|-----:|
| a    | `1`   | x    |
| b    | **2** | y    |
"""
  let blocks = parsePreviewBlocks(md)
  doAssert blocks.len == 1
  doAssert blocks[0].kind == pbTable
  doAssert blocks[0].table.headers.len == 3
  doAssert blocks[0].table.aligns == @[0, 1, 2], "aligns: " & $blocks[0].table.aligns
  doAssert blocks[0].table.rows.len == 2

proc testEmpty() =
  doAssert parsePreviewBlocks("").len == 0


when isMainModule:
  testMarkdownPath()
  testLocalPathFromUrl()
  # resolve forward helper used inside loops above
  testBasicBlocks()
  testTable()
  testEmpty()
  echo "All markdown preview tests passed!"
