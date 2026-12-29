import std/[strutils, unicode]
import ../src/ui/ai_panel
import ../src/utils/md_segments
import uirelays
import uirelays/screen

proc fail(msg: string) =
  echo "FAIL: ", msg
  quit(1)

proc check(cond: bool; msg: string) =
  if not cond: fail(msg)

proc mockRuneWidth(s: string, at: int): tuple[w: int, next: int] =
  let b = ord(s[at])
  let len = if b < 0x80: 1 elif (b and 0xE0) == 0xC0: 2 elif (b and 0xF0) == 0xE0: 3 else: 4
  (w: (if len == 1: 8 else: 14), next: at + len)

proc mockMeasure(f: Font; text: string): TextExtent {.nimcall.} =
  # Match CoreText behavior: invalid UTF-8 yields zero measured width.
  if validateUtf8(text) >= 0:
    return TextExtent(w: 0, h: 16)
  var i = 0
  var w = 0
  while i < text.len:
    let r = mockRuneWidth(text, i)
    w += r.w
    i = r.next
  TextExtent(w: w, h: 16)

fontRelays.getFontMetrics = proc(f: Font): FontMetrics {.nimcall.} =
  FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
fontRelays.measureText = mockMeasure

var messagesBounds = rect(0, 0, 0, 0)
var currentClip = rect(0, 0, 100000, 100000)
var inBubbleClip = false
var bubbleTextDraws = 0

windowRelays.setClipRect = proc(r: Rect) {.nimcall.} =
  currentClip = r
  inBubbleClip = r.w < messagesBounds.w and r.y >= messagesBounds.y and
    r.y + r.h <= messagesBounds.y + messagesBounds.h

fontRelays.drawText = proc(f: Font; x, y: int; text: string;
                          fg, bg: Color): TextExtent {.nimcall.} =
  let ext = mockMeasure(f, text)
  if inBubbleClip and text.len > 0:
    inc bubbleTextDraws
    check(validateUtf8(text) == -1, "bubble drew invalid UTF-8: " & repr(text))
    check(x >= currentClip.x, "bubble text drew left of clip: x=" & $x & " clip=" & $currentClip)
    check(x + ext.w <= currentClip.x + currentClip.w,
          "bubble text overflowed clip horizontally: text=" & text &
          " x=" & $x & " w=" & $ext.w & " clip=" & $currentClip)
  ext

let font = Font(1)
let codeFont = Font(2)
let maxW = 173

# Unspaced CJK text must wrap on rune boundaries with zero character loss.
block:
  let cjk = "人工智能正在改变软件开发的方式，也让编辑器需要更稳健地处理多字节文本。".repeat(12)
  let lines = wrapTextToWidth(cjk, font, maxW)
  check(lines.len > 10, "long CJK text should wrap into many lines")
  check(lines.join("") == cjk, "CJK wrapping must preserve every character")
  for line in lines:
    check(validateUtf8(line) == -1, "wrapped CJK line must be valid UTF-8")
    check(font.measureText(line).w <= maxW, "wrapped CJK line must fit maxW")

# Long URLs and mixed Chinese/English without spaces also stay within maxW.
block:
  let mixed = "请参考https://example.com/api/v1/users/very/long/identifier/that/cannot/be/broken/at/spaces进行排查，" &
              "https://other.example.org/" & "a".repeat(150)
  for line in wrapTextToWidth(mixed, font, 200):
    check(validateUtf8(line) == -1, "URL wrapping keeps UTF-8 valid")
    check(font.measureText(line).w <= 200, "URL token line exceeds maxW")

# Code wrapping preserves leading indentation instead of collapsing spaces.
block:
  let codeLines = wrapTextToWidth("  let   x = 12345678901234567890", codeFont, 90, preserveSpaces = true)
  check(codeLines.len > 1, "long code line wraps")
  check(codeLines[0].startsWith("  "), "code leading indentation preserved")
  for line in codeLines:
    check(validateUtf8(line) == -1 and font.measureText(line).w <= 90, "code line fits width")

# Every markdown visual line, including indent and quote bar gap, fits maxW.
block:
  let segments = @[
    MdSegment(kind: mskText, text: "中文开头的长回答没有空格也能正常换行并且不会溢出气泡边界"),
    MdSegment(kind: mskStrong, text: "加粗的部分也包含中文字符需要一起参与行宽计算"),
    MdSegment(kind: mskCode, text: "veryLongInlineCodeIdentifierWithUTF8中文后缀"),
    MdSegment(kind: mskBreak),
    MdSegment(kind: mskBlockquote, level: 6, text: "引用块里的中文内容需要扣除竖条和缩进之后再换行".repeat(4)),
    MdSegment(kind: mskListItem, level: 5, text: "- " & "列表项里也是连续中文没有空格".repeat(5)),
    MdSegment(kind: mskCodeBlock, text: "    indented_code_with_long_identifier_1234567890 = true"),
    MdSegment(kind: mskBreak)
  ]
  for line in wrapMdSegments(segments, font, codeFont, maxW):
    let startOffset = line.indent + (if line.leftBar: 8 else: 0)
    var textW = 0
    for chunk in line.chunks:
      check(validateUtf8(chunk.text) == -1, "md chunk is valid UTF-8")
      let cf = if chunk.kind in {mskCode, mskCodeBlock}: codeFont else: font
      textW += cf.measureText(chunk.text).w
    check(startOffset + textW <= maxW,
          "md line total width exceeds maxW: " & $(startOffset + textW) & " > " & $maxW)

# End-to-end panel render: all bubble text draw calls stay inside bubble clip.
block:
  let bounds = rect(40, 60, 300, 640)
  currentClip = rect(0, 0, 100000, 100000)
  inBubbleClip = false
  bubbleTextDraws = 0

  var panel = newAIPanel()
  messagesBounds = panel.messagesAreaBounds(bounds)
  panel.codeFont = codeFont
  let answer = "这是一个没有空格的长中文回答，用来验证聊天面板在渲染多行中文时不会横向溢出气泡。".repeat(8) &
    "\n\n**加粗中文片段** 和 `inline_code_identifier_with_chinese_中文` 混合排版。\n\n" &
    "```nim\n    let value = \"带缩进的代码行与一个很长的标识符_identifier_1234567890\"\n```\n\n" &
    "> 引用里的长中文内容也需要正确换行，不能在右边越过气泡。".repeat(3)
  panel.appendText(answer)
  panel.finalizeMessage()
  panel.render(font, bounds)
  check(bubbleTextDraws > 20, "render drew assistant bubble text (" & $bubbleTextDraws & " runs)")

# Narrow panel and deeply indented blocks still stay inside bubble clip.
block:
  let bounds = rect(0, 0, 170, 520)
  currentClip = rect(0, 0, 100000, 100000)
  inBubbleClip = false
  bubbleTextDraws = 0

  var panel = newAIPanel()
  messagesBounds = panel.messagesAreaBounds(bounds)
  panel.messages.add(ChatMessage(
    role: "assistant",
    content: "短面板测试",
    segments: @[
      MdSegment(kind: mskBlockquote, level: 10, text: "深层引用".repeat(20)),
      MdSegment(kind: mskListItem, level: 12, text: "深层列表".repeat(20)),
      MdSegment(kind: mskText, text: "普通中文长段落".repeat(20))
    ]))
  panel.render(font, bounds)
  check(bubbleTextDraws > 10, "narrow panel drew bubble text")

echo "AI panel text wrap tests passed!"
