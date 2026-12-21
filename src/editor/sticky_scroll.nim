## Sticky scroll computation and rendering for Nim-like indentation-based languages

import std/strutils
import uirelays
import ../widgets/theme as synTheme
import nim_highlighter

const
  StickyEllipsis* = "\xE2\x80\xA6"
  StickyTextPadX = 4

type
  StickyLine* = object
    line*: int
    text*: string

proc leadingSpaces(line: string): int =
  for c in line:
    if c == ' ': inc result
    elif c == '\t': inc result, 2
    else: break

proc isScopeHeader(line: string): bool =
  let s = line.strip(leading = true, trailing = false)
  if s.len == 0: return false
  if s.startsWith("#"): return false
  const keywords = ["proc ", "func ", "macro ", "template ", "iterator ",
                    "method ", "converter ", "type ", "var ", "let ",
                    "const ", "when ", "if ", "elif ", "else", "case ",
                    "of ", "while ", "for ", "block",
                    "try", "except",
                    "finally", "enum ", "object ", "concept ",
                    "mixin ", "bind "]
  for k in keywords:
    if s.startsWith(k):
      # Guard against identifier prefixes (e.g. "elsewhere" matching "else")
      if s.len == k.len or s[k.len] notin {'a'..'z', 'A'..'Z', '0'..'9', '_'}:
        return true
  if s.endsWith("=") or s.endsWith("=>"): return true
  false

proc computeStickyLines*(lines: seq[string], firstLine: int, maxLines: int = 5): seq[StickyLine] =
  if lines.len == 0 or firstLine >= lines.len or firstLine < 0:
    return
  var targetIndent = leadingSpaces(lines[firstLine])
  var tmp: seq[StickyLine] = @[]
  for i in countdown(firstLine - 1, 0):
    let indent = leadingSpaces(lines[i])
    if indent < targetIndent:
      if isScopeHeader(lines[i]):
        tmp.add(StickyLine(line: i, text: lines[i].strip(trailing = true)))
        targetIndent = indent
        if tmp.len >= maxLines: break
  for i in countdown(tmp.high, 0):
    result.add(tmp[i])

proc fitStickyText*(font: Font; text: string; maxWidth: int): string =
  ## Fit one sticky scope header into `maxWidth` pixels.
  ##
  ## A sticky row stays on one line: wrapping it would hide code beneath it and
  ## letting it run on would paint over the pane to the right. When the header
  ## does not fit it is cut at a UTF-8 boundary and marked with an ellipsis.
  ## Returns "" when not even the ellipsis fits.
  if text.len == 0 or maxWidth <= 0:
    return ""
  if measureText(font, text).w <= maxWidth:
    return text
  if measureText(font, StickyEllipsis).w > maxWidth:
    return ""
  var cut = text.len
  while cut > 0:
    dec cut
    while cut > 0 and (text[cut].ord and 0xC0) == 0x80:
      dec cut
    let candidate = text[0 ..< cut].strip(leading = false, trailing = true) &
                    StickyEllipsis
    if measureText(font, candidate).w <= maxWidth:
      return candidate
  StickyEllipsis

proc drawStickyScroll*(font: Font; bounds: Rect; gutterW, rightInset: int;
                       showLineNumbers: bool; sticky: seq[StickyLine];
                       lineNumColor, textColor, bgColor, borderColor: Color) =
  ## Paint sticky scope rows over the top of an editor pane.
  ##
  ## `rightInset` is everything the text must stay clear of on the right: the
  ## pane's inner padding plus its vertical scrollbar, when shown. Rows are
  ## shortened to that width and clipped to the pane, so a long proc signature
  ## cannot spill into the pane next to it.
  if sticky.len == 0 or bounds.w <= 0 or bounds.h <= 0:
    return
  let lineH = fontLineSkip(font)
  if lineH <= 0:
    return
  let rows = min(sticky.len, max(1, bounds.h div lineH))
  let textX = bounds.x + gutterW + StickyTextPadX
  let textMaxW = max(0, bounds.x + bounds.w - rightInset - textX)
  let clipH = rows * lineH
  saveState()
  setClipRect(rect(bounds.x, bounds.y, bounds.w, clipH))
  for i in 0 ..< rows:
    let sl = sticky[i]
    let y = bounds.y + i * lineH
    fillRect(rect(bounds.x, y, bounds.w, lineH), bgColor)
    fillRect(rect(bounds.x, y + lineH - 1, bounds.w, 1), borderColor)
    if showLineNumbers:
      discard drawText(font, bounds.x + 2, y + 2, $(sl.line + 1), lineNumColor,
                       color(0, 0, 0, 0))
    let shown = fitStickyText(font, sl.text, textMaxW)
    if shown.len > 0:
      drawHighlightedNimLine(font, textX, y + 2, shown, color(0, 0, 0, 0))
  restoreState()

proc drawHighlightedLine*(font: Font; x, y: int; text: string; theme: synTheme.Theme; defaultColor: Color) =
  ## Draw a line with Nim syntax highlighting
  ## Delegates to the shared nim_highlighter module
  drawHighlightedNimLine(font, x, y, text, color(0, 0, 0, 0))
