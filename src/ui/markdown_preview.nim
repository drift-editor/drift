## Markdown preview widget (VS Code style).
## Uses nim-markdown's GFM parser for AST and lays out positioned items in pure
## Nim using uirelays primitives, so it works on desktop backends without an
## embedded browser.

import std/[os, strutils, tables, uri]
import uirelays
import uirelays/[screen, input]
import markdown as mdlib except markdown
import theme
import ../utils/image_data

type
  InlineStyle* = object
    bold*, italic*, code*, strike*: bool

  InlineRun* = object
    text*: string
    style*: InlineStyle
    url*: string
    hardBreak*: bool

  PreviewBlockKind* = enum
    pbParagraph, pbHeading, pbCode, pbQuote, pbList, pbTable, pbRule, pbImage

  PreviewListItem* = object
    marker*: string
    indentLevel*: int
    taskState*: int  ## 0 = none, 1 = unchecked, 2 = checked
    runs*: seq[InlineRun]

  PreviewTable* = object
    aligns*: seq[int]  ## 0 left, 1 center, 2 right
    headers*: seq[seq[InlineRun]]
    rows*: seq[seq[seq[InlineRun]]]

  PreviewBlock* = object
    kind*: PreviewBlockKind
    runs*: seq[InlineRun]
    level*: int
    codeInfo*: string
    codeLines*: seq[string]
    children*: seq[PreviewBlock]
    items*: seq[PreviewListItem]
    table*: PreviewTable
    imageUrl*: string
    imageAlt*: string

  PreviewFonts* = object
    ui*: Font
    mono*: Font
    headings*: array[1..6, Font]

  PItemKind = enum
    piRect, piFrame, piText, piImage, piLine

  PositionedItem = object
    kind: PItemKind
    r: Rect
    color: Color
    borderW: int
    text: string
    font: Font

  LinkHit = object
    r: Rect
    url: string

  AnchorHit = object
    slug: string
    y: int

  PreviewColors = object
    bg, text, muted, accent, border, codeBg, inlineCodeBg: Color

  LayoutContext = object
    fonts: PreviewFonts
    colors: PreviewColors
    slugCounts: Table[string, int]

const
  ScrollbarW = 12
  ThumbW = 6
  TopPad = 16
  BottomPad = 32
  SidePad = 22
  MaxContentW = 960

proc clampInt(v, lo, hi: int): int = max(lo, min(hi, v))

# ---------------------------------------------------------------------------
# Pure helpers (no font/window required; unit-testable)
# ---------------------------------------------------------------------------

proc isMarkdownPath*(path: string): bool =
  let ext = path.splitFile.ext.toLowerAscii()
  ext in [".md", ".markdown", ".mdown", ".mkd", ".mkdn", ".mdwn"]

proc localPathFromUrl*(baseDir, url: string): string =
  ## Resolve a markdown link/image URL to a local filesystem path.
  ## Returns "" for remote, mailto, data or pure anchor URLs.
  var u = url.strip
  if u.len == 0: return ""
  if u.startsWith("<") and u.endsWith(">") and u.len >= 2:
    u = u[1 ..< ^1].strip
  let low = u.toLowerAscii()
  if low.startsWith("http://") or low.startsWith("https://") or
     low.startsWith("mailto:") or low.startsWith("data:") or low.startsWith("about:") or
     low.startsWith("#"):
    return ""
  if low.startsWith("file://"):
    u = u[7 .. ^1]
  else:
    let hashIdx = u.find('#')
    let qIdx = u.find('?')
    var cut = -1
    if hashIdx >= 0 and qIdx >= 0: cut = min(hashIdx, qIdx)
    elif hashIdx >= 0: cut = hashIdx
    elif qIdx >= 0: cut = qIdx
    if cut >= 0:
      u = u[0 ..< cut]
  if u.len == 0: return ""
  try:
    u = uri.decodeUrl(u)
  except ValueError:
    discard
  if u.startsWith("~"):
    u = expandTilde(u)
  if u.len >= 1 and u[0] == '/':
    return normalizedPath(u)
  if baseDir.len > 0:
    return normalizedPath(baseDir / u)
  return normalizedPath(u)

proc headingSlug(s: string): string =
  let t = s.strip.toLowerAscii()
  var i = 0
  var lastDash = false
  while i < t.len:
    let b = t[i]
    let ub = uint8(b)
    if ub >= 0x80:
      let n = if ub < 0xE0: 2 elif ub < 0xF0: 3 else: 4
      var k = 0
      while k < n and i < t.len:
        result.add t[i]
        inc i
        inc k
      lastDash = false
      continue
    if (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '_' or b == '-':
      result.add b
      lastDash = false
      inc i
    elif b in {' ', '\t', '\n'}:
      if result.len > 0 and not lastDash:
        result.add '-'
        lastDash = true
      inc i
    else:
      inc i
  while result.len > 0 and result.endsWith("-"):
    result.setLen(result.len - 1)

proc runsPlainText(runs: seq[InlineRun]): string =
  for r in runs:
    if not r.hardBreak:
      result.add r.text

# ---------------------------------------------------------------------------
# Markdown AST -> PreviewBlock tree (GFM)
# ---------------------------------------------------------------------------

proc appendRun(runs: var seq[InlineRun], text: string, st: InlineStyle, url: string) =
  if text.len == 0: return
  if runs.len > 0 and not runs[^1].hardBreak and
     runs[^1].url == url and runs[^1].style == st:
    runs[^1].text.add text
  else:
    runs.add InlineRun(text: text, style: st, url: url)

proc utf8FromCodepoint(code: int): string =
  if code < 0x80:
    result = $char(code)
  elif code < 0x800:
    result = $char(0xC0 or (code shr 6)) & $char(0x80 or (code and 0x3F))
  elif code < 0x10000:
    result = $char(0xE0 or (code shr 12)) & $char(0x80 or ((code shr 6) and 0x3F)) &
             $char(0x80 or (code and 0x3F))
  else:
    result = $char(0xF0 or (code shr 18)) & $char(0x80 or ((code shr 12) and 0x3F)) &
             $char(0x80 or ((code shr 6) and 0x3F)) & $char(0x80 or (code and 0x3F))

proc decodeEntities(s: string): string =
  if s.find('&') < 0: return s
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i and semi - i <= 12:
        let ent = s[i + 1 ..< semi]
        var rep = ""
        if ent.startsWith("#"):
          try:
            let code =
              if ent.len > 2 and (ent[1] == 'x' or ent[1] == 'X'):
                parseHexInt(ent[2 .. ^1])
              else:
                parseInt(ent[1 .. ^1])
            if code > 0 and code <= 0x10FFFF and not (code >= 0xD800 and code <= 0xDFFF):
              rep = utf8FromCodepoint(code)
          except ValueError:
            discard
        else:
          case ent
          of "amp": rep = "&"
          of "lt": rep = "<"
          of "gt": rep = ">"
          of "quot": rep = "\""
          of "apos": rep = "'"
          of "nbsp": rep = " "
          of "mdash": rep = "—"
          of "ndash": rep = "–"
          of "hellip": rep = "…"
          of "copy": rep = "©"
          of "reg": rep = "®"
          else: discard
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc htmlAttr(html, name: string): string =
  let low = html.toLowerAscii()
  var idx = low.find(name)
  while idx >= 0:
    let beforeOk = idx == 0 or low[idx - 1] in {' ', '\t', '\n', '\r', '<'}
    var p = idx + name.len
    while p < low.len and low[p] in {' ', '\t'}: inc p
    if beforeOk and p < low.len and low[p] == '=':
      inc p
      while p < low.len and low[p] in {' ', '\t'}: inc p
      if p < low.len and (low[p] == '"' or low[p] == '\''):
        let q = low[p]
        inc p
        let closeQ = low.find($q, p)
        if closeQ > p:
          return html[p ..< closeQ]
        return ""
      else:
        let startP = p
        while p < low.len and low[p] notin {' ', '>', '/', '\t', '\n'}: inc p
        return html[startP ..< p]
    idx = low.find(name, idx + name.len)
  ""

proc stripHtmlTags(s: string): string =
  var inTag = false
  for ch in s:
    if ch == '<': inTag = true
    elif ch == '>': inTag = false
    elif not inTag: result.add ch
  result = result.strip

proc imageNodeInfo(child: Token): tuple[isImg: bool, url: string, alt: string] =
  if child of mdlib.Image:
    let im = mdlib.Image(child)
    return (true, im.url, im.alt)
  if child of mdlib.InlineHtml:
    let raw = child.doc
    if raw.toLowerAscii().startsWith("<img"):
      return (true, htmlAttr(raw, "src"), htmlAttr(raw, "alt"))
  return (false, "", "")

proc collectInlineNode(child: Token, runs: var seq[InlineRun], st: InlineStyle,
                       linkUrl: string) =
  if child of mdlib.Text:
    appendRun(runs, Text(child).doc, st, linkUrl)
  elif child of mdlib.CodeSpan:
    var cs = st
    cs.code = true
    appendRun(runs, child.doc, cs, linkUrl)
  elif child of mdlib.Strong:
    var s2 = st
    s2.bold = true
    var n = child.children.head
    while n != nil:
      collectInlineNode(n.value, runs, s2, linkUrl)
      n = n.next
  elif child of mdlib.Em:
    var s2 = st
    s2.italic = true
    var n = child.children.head
    while n != nil:
      collectInlineNode(n.value, runs, s2, linkUrl)
      n = n.next
  elif child of mdlib.Strikethrough:
    var s2 = st
    s2.strike = true
    if child.children.head != nil:
      var n = child.children.head
      while n != nil:
        collectInlineNode(n.value, runs, s2, linkUrl)
        n = n.next
    else:
      appendRun(runs, child.doc, s2, linkUrl)
  elif child of mdlib.Link:
    let lnk = Link(child)
    let u = if lnk.url.len > 0: lnk.url else: lnk.text
    var n = child.children.head
    while n != nil:
      collectInlineNode(n.value, runs, st, u)
      n = n.next
    if child.children.head == nil and lnk.text.len > 0:
      appendRun(runs, lnk.text, st, u)
  elif child of mdlib.AutoLink:
    let a = AutoLink(child)
    appendRun(runs, a.text, st, a.url)
  elif child of mdlib.Image or child of mdlib.InlineHtml:
    let info = imageNodeInfo(child)
    if info.isImg:
      if info.alt.len > 0:
        appendRun(runs, info.alt, st, linkUrl)
      elif info.url.len > 0:
        appendRun(runs, "[" & info.url & "]", st, linkUrl)
    elif child of mdlib.InlineHtml:
      let raw = child.doc
      if raw.startsWith("<br"):
        runs.add InlineRun(hardBreak: true)
      elif not raw.startsWith("<img"):
        let txt = stripHtmlTags(raw)
        if txt.len > 0: appendRun(runs, txt, st, linkUrl)
  elif child of mdlib.SoftBreak:
    appendRun(runs, " ", st, linkUrl)
  elif child of mdlib.HardBreak:
    runs.add InlineRun(hardBreak: true)
  elif child of mdlib.Escape:
    appendRun(runs, child.doc, st, linkUrl)
  elif child of mdlib.HtmlEntity:
    appendRun(runs, decodeEntities(child.doc), st, linkUrl)
  else:
    if child.children.head != nil:
      var n = child.children.head
      while n != nil:
        collectInlineNode(n.value, runs, st, linkUrl)
        n = n.next
    elif child.doc.len > 0:
      appendRun(runs, child.doc, st, linkUrl)

proc collectInlineChildren(container: Token, runs: var seq[InlineRun]) =
  var n = container.children.head
  while n != nil:
    collectInlineNode(n.value, runs, InlineStyle(), "")
    n = n.next

proc inlineRunsOf(token: Token): seq[InlineRun] =
  collectInlineChildren(token, result)

proc cellInlineRuns(cellDoc: string): seq[InlineRun] =
  if cellDoc.strip.len == 0: return @[]
  var r = Document()
  try:
    discard mdlib.markdown(cellDoc, config = initGfmConfig(), root = r)
  except mdlib.MarkdownError:
    return @[InlineRun(text: cellDoc)]
  var node = r.children.head
  while node != nil:
    if node.value of mdlib.Paragraph:
      return inlineRunsOf(node.value)
    node = node.next
  result = inlineRunsOf(r)

proc alignCode(s: string): int =
  case s
  of "center": 1
  of "right": 2
  else: 0

proc detectTaskItem(runs: var seq[InlineRun]): int =
  for i in 0 ..< runs.len:
    if runs[i].hardBreak: continue
    if runs[i].style.code: return 0
    let t = runs[i].text
    if t.len < 4: return 0
    let prefix = t[0 ..< 4].toLowerAscii()
    if prefix == "[ ] ":
      runs[i].text = t[4 .. ^1]
      return 1
    elif prefix == "[x] ":
      runs[i].text = t[4 .. ^1]
      return 2
    return 0
  0

proc parseBlocks(container: Token, outBlocks: var seq[PreviewBlock]) =
  var node = container.children.head
  while node != nil:
    let child = node.value
    if child of mdlib.Paragraph:
      var pending: seq[InlineRun] = @[]
      template flushPending() =
        block:
          var nonWs = false
          for r in pending:
            if r.text.strip.len > 0: nonWs = true
          if nonWs:
            outBlocks.add PreviewBlock(kind: pbParagraph, runs: pending)
          pending.setLen(0)
      var c = child.children.head
      while c != nil:
        let info = imageNodeInfo(c.value)
        if info.isImg and info.url.len > 0:
          flushPending()
          outBlocks.add PreviewBlock(kind: pbImage, imageUrl: info.url, imageAlt: info.alt)
        else:
          collectInlineNode(c.value, pending, InlineStyle(), "")
        c = c.next
      flushPending()
    elif child of mdlib.Heading:
      let h = Heading(child)
      outBlocks.add PreviewBlock(kind: pbHeading, level: clampInt(h.level, 1, 6),
                                 runs: inlineRunsOf(child))
    elif child of mdlib.CodeBlock:
      let cb = CodeBlock(child)
      var lines: seq[string] = @[]
      if child.doc.len > 0:
        for l in child.doc.splitLines():
          lines.add l
      outBlocks.add PreviewBlock(kind: pbCode, codeInfo: cb.info.strip, codeLines: lines)
    elif child of mdlib.Blockquote:
      var sub: seq[PreviewBlock] = @[]
      parseBlocks(child, sub)
      if sub.len > 0:
        outBlocks.add PreviewBlock(kind: pbQuote, children: sub)
    elif child of mdlib.Ul or child of mdlib.Ol:
      var items: seq[PreviewListItem] = @[]
      proc walkList(lst: Token, level: int) =
        let ordered = lst of mdlib.Ol
        var num = if ordered: Ol(lst).start else: 1
        var n = lst.children.head
        while n != nil:
          let li = n.value
          if li of mdlib.Li:
            var itemRuns: seq[InlineRun] = @[]
            var nestedLists: seq[Token] = @[]
            var c = li.children.head
            while c != nil:
              let cv = c.value
              if cv of mdlib.Ul or cv of mdlib.Ol:
                nestedLists.add cv
              elif cv of mdlib.Paragraph:
                if itemRuns.len > 0:
                  itemRuns.add InlineRun(hardBreak: true)
                collectInlineChildren(cv, itemRuns)
              else:
                collectInlineNode(cv, itemRuns, InlineStyle(), "")
              c = c.next
            var liRuns = itemRuns
            let taskSt = detectTaskItem(liRuns)
            let marker =
              if taskSt > 0: ""
              elif ordered: $num & "."
              else: "•"
            items.add PreviewListItem(marker: marker, indentLevel: level,
                                      taskState: taskSt, runs: liRuns)
            inc num
            for nl in nestedLists:
              walkList(nl, level + 1)
          n = n.next
      walkList(child, 0)
      if items.len > 0:
        outBlocks.add PreviewBlock(kind: pbList, items: items)
    elif child of mdlib.HtmlTable:
      var tbl = PreviewTable()
      var n = child.children.head
      while n != nil:
        let sec = n.value
        if sec of mdlib.THead or sec of mdlib.TBody:
          var r = sec.children.head
          while r != nil:
            if r.value of mdlib.TableRow:
              var row: seq[seq[InlineRun]] = @[]
              var c = r.value.children.head
              while c != nil:
                let cell = c.value
                row.add cellInlineRuns(cell.doc)
                if tbl.aligns.len < row.len:
                  tbl.aligns.add alignCode(
                    if cell of mdlib.THeadCell: THeadCell(cell).align
                    elif cell of mdlib.TBodyCell: TBodyCell(cell).align
                    else: "")
                c = c.next
              if sec of mdlib.THead:
                if tbl.headers.len == 0: tbl.headers = row
              else:
                tbl.rows.add row
            r = r.next
        n = n.next
      if tbl.headers.len == 0 and tbl.rows.len > 0:
        tbl.headers = tbl.rows[0]
        tbl.rows.delete(0)
      if tbl.headers.len > 0:
        outBlocks.add PreviewBlock(kind: pbTable, table: tbl)
    elif child of mdlib.ThematicBreak:
      outBlocks.add PreviewBlock(kind: pbRule)
    elif child of mdlib.HtmlBlock:
      let doc = child.doc
      let low = doc.toLowerAscii()
      var pos = 0
      var foundImg = false
      while true:
        let idx = low.find("<img", pos)
        if idx < 0: break
        let closeIdx = low.find('>', idx)
        if closeIdx < 0: break
        let tag = doc[idx .. closeIdx]
        let src = htmlAttr(tag, "src")
        let alt = htmlAttr(tag, "alt")
        if src.len > 0:
          foundImg = true
          outBlocks.add PreviewBlock(kind: pbImage, imageUrl: src, imageAlt: alt)
        pos = closeIdx + 1
      if not foundImg:
        let txt = stripHtmlTags(doc)
        if txt.len > 0:
          outBlocks.add PreviewBlock(kind: pbParagraph, runs: @[InlineRun(text: txt)])
    else:
      if child.doc.len > 0:
        let txt = stripHtmlTags(child.doc)
        if txt.len > 0:
          outBlocks.add PreviewBlock(kind: pbParagraph, runs: @[InlineRun(text: txt)])
    node = node.next

proc parsePreviewBlocks*(text: string): seq[PreviewBlock] =
  ## Parse markdown text into preview blocks using GFM extensions. Pure (no fonts).
  result = @[]
  if text.len == 0:
    return
  var root = Document()
  try:
    discard mdlib.markdown(text, config = initGfmConfig(), root = root)
  except mdlib.MarkdownError:
    result.add PreviewBlock(kind: pbParagraph, runs: @[InlineRun(text: text)])
    return
  parseBlocks(root, result)

# ---------------------------------------------------------------------------
# Layout engine (content coordinates; requires fonts for measurement)
# ---------------------------------------------------------------------------

proc utf8CharLen(b: uint8): int =
  if b < 0x80: 1
  elif (b and 0xE0) == 0xC0: 2
  elif (b and 0xF0) == 0xE0: 3
  else: 4

proc runeCodepointAt(s: string, i, n: int): int =
  let b0 = uint8(s[i])
  case n
  of 2: result = (int(b0 and 0x1F) shl 6) or int(uint8(s[i + 1]) and 0x3F)
  of 3: result = (int(b0 and 0x0F) shl 12) or (int(uint8(s[i + 1]) and 0x3F) shl 6) or
                 int(uint8(s[i + 2]) and 0x3F)
  of 4: result = (int(b0 and 0x07) shl 18) or (int(uint8(s[i + 1]) and 0x3F) shl 12) or
                 (int(uint8(s[i + 2]) and 0x3F) shl 6) or int(uint8(s[i + 3]) and 0x3F)
  else: result = int(b0)

proc isCjkChar(cp: int): bool =
  (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0x3000 and cp <= 0x303F) or
  (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF) or
  (cp >= 0x20000 and cp <= 0x2FA1F)

proc styleFlags(st: InlineStyle): FontStyles =
  result = {}
  if st.bold: result.incl FontStyle.bold
  if st.italic: result.incl FontStyle.italics

proc runFont(fonts: PreviewFonts, base: Font, st: InlineStyle): Font =
  if st.code:
    return styledFont(fonts.mono, styleFlags(st))
  let s = styledFont(base, styleFlags(st))
  if s.int != 0: s else: base

type
  TextUnit = object
    text: string
    font: Font
    style: InlineStyle
    url: string
    w, ascent, lineH: int
    isSpace: bool
    isBreak: bool

proc splitRunToUnits(r: InlineRun, font: Font): seq[TextUnit] =
  result = @[]
  if r.hardBreak:
    result.add TextUnit(font: font, isBreak: true, url: r.url)
    return
  let s = r.text
  let fm = getFontMetrics(font)
  var i = 0
  while i < s.len:
    let ch = s[i]
    if ch in {' ', '\t', '\r', '\n'}:
      while i < s.len and s[i] in {' ', '\t', '\r', '\n'}: inc i
      let txt = " "
      result.add TextUnit(text: txt, font: font, style: r.style, url: r.url,
        w: font.measureText(txt).w, ascent: fm.ascent, lineH: fm.lineHeight, isSpace: true)
    else:
      let n = utf8CharLen(uint8(ch))
      let cp = if n == 1: int(uint8(ch)) elif i + n <= s.len: runeCodepointAt(s, i, n) else: 0
      if n > 1 and isCjkChar(cp):
        let txt = s[i ..< min(s.len, i + n)]
        result.add TextUnit(text: txt, font: font, style: r.style, url: r.url,
          w: font.measureText(txt).w, ascent: fm.ascent, lineH: fm.lineHeight)
        i += n
      else:
        let startI = i
        while i < s.len:
          if s[i] in {' ', '\t', '\r', '\n'}: break
          let nn = utf8CharLen(uint8(s[i]))
          if nn > 1 and i + nn <= s.len and isCjkChar(runeCodepointAt(s, i, nn)): break
          i += nn
        if i == startI: inc i
        let txt = s[startI ..< i]
        result.add TextUnit(text: txt, font: font, style: r.style, url: r.url,
          w: font.measureText(txt).w, ascent: fm.ascent, lineH: fm.lineHeight)

proc emitLine(units: var seq[TextUnit], originX, topY, lineW: int, align: int,
              minLineH: int, ctx: LayoutContext,
              items: var seq[PositionedItem], links: var seq[LinkHit]): int =
  while units.len > 0 and units[^1].isSpace:
    units.setLen(units.len - 1)
  if units.len == 0:
    return 0

  var contentW = 0
  var maxAscent = 0
  var maxDescent = 0
  var maxLineH = minLineH
  for u in units:
    contentW += u.w
    maxAscent = max(maxAscent, u.ascent)
    maxDescent = max(maxDescent, getFontMetrics(u.font).descent)
    maxLineH = max(maxLineH, u.lineH)
  let lineH = max(minLineH, max(maxLineH, maxAscent + maxDescent))
  let offsetX =
    case align
    of 1: (lineW - contentW) div 2
    of 2: lineW - contentW
    else: 0
  let baseY = topY + (lineH - (maxAscent + maxDescent)) div 2 + maxAscent

  var relX = 0
  var i = 0
  while i < units.len:
    let font = units[i].font
    let st = units[i].style
    let url = units[i].url
    var txt = units[i].text
    var w = units[i].w
    inc i
    while i < units.len and units[i].font.int == font.int and
          units[i].style == st and units[i].url == url and not units[i].isBreak:
      txt.add units[i].text
      w += units[i].w
      inc i
    let fm = getFontMetrics(font)
    let drawY = baseY - fm.ascent
    let px = originX + offsetX + relX
    if st.code:
      items.add PositionedItem(kind: piRect,
        r: rect(px - 3, drawY - 1, w + 6, fm.lineHeight + 2),
        color: ctx.colors.inlineCodeBg)
    items.add PositionedItem(kind: piText, r: rect(px, drawY, w, fm.lineHeight),
                             color: (if url.len > 0: ctx.colors.accent else: ctx.colors.text),
                             text: txt, font: font)
    if url.len > 0:
      if links.len > 0 and links[^1].url == url and
         links[^1].r.y == topY and
         abs((links[^1].r.x + links[^1].r.w) - px) <= 4:
        let endX = max(links[^1].r.x + links[^1].r.w, px + w)
        links[^1].r.w = endX - links[^1].r.x
      else:
        links.add LinkHit(r: rect(px, topY, w, lineH), url: url)
    if url.len > 0:
      items.add PositionedItem(kind: piRect, r: rect(px, baseY + 1, w, 1),
                               color: ctx.colors.accent)
    elif st.strike:
      items.add PositionedItem(kind: piRect, r: rect(px, baseY - fm.ascent div 2, w, 1),
                               color: ctx.colors.text)
    relX += w
  units.setLen(0)
  return lineH

proc layoutInline(runs: seq[InlineRun], baseFont: Font, originX, originY, width: int,
                  minLineH, gap: int, align: int, ctx: LayoutContext,
                  items: var seq[PositionedItem], links: var seq[LinkHit]): int =
  if width <= 0: return minLineH
  var units: seq[TextUnit] = @[]
  for r in runs:
    let f = runFont(ctx.fonts, baseFont, r.style)
    for u in splitRunToUnits(r, f):
      units.add u
  if units.len == 0:
    return 0

  var cur: seq[TextUnit] = @[]
  var curW = 0
  var yOff = 0
  var firstLine = true

  template flushCur(forceBlank: bool) =
    block:
      if cur.len > 0 or forceBlank:
        if not firstLine: yOff += gap
        let h = emitLine(cur, originX, originY + yOff, width, align, minLineH, ctx, items, links)
        yOff += (if h > 0: h else: minLineH)
        firstLine = false
      cur.setLen(0)
      curW = 0

  var idx = 0
  while idx < units.len:
    let u = units[idx]
    inc idx
    if u.isBreak:
      flushCur(true)
      continue
    if cur.len == 0 and u.isSpace:
      continue
    if curW + u.w <= width:
      cur.add u
      curW += u.w
    else:
      if u.isSpace:
        if cur.len > 0: flushCur(false)
        continue
      if cur.len > 0: flushCur(false)
      if u.w <= width:
        cur.add u
        curW = u.w
      else:
        # Split oversized token (e.g. long URL) on UTF-8 boundaries.
        var text = u.text
        while text.len > 0:
          var k = 0
          var accW = 0
          while k < text.len:
            let cl = utf8CharLen(uint8(text[k]))
            let piece = text[k ..< min(text.len, k + cl)]
            let pw = u.font.measureText(piece).w
            if k > 0 and accW + pw > width: break
            accW += pw
            k = min(text.len, k + max(1, cl))
          if k == 0: k = min(text.len, utf8CharLen(uint8(text[0])))
          var partU = u
          partU.text = text[0 ..< k]
          partU.w = u.font.measureText(partU.text).w
          text = text[k .. ^1]
          cur.add partU
          if text.len > 0:
            flushCur(false)
          else:
            curW = partU.w

  flushCur(false)
  result = max(minLineH, yOff)

proc runsNaturalWidth(runs: seq[InlineRun], baseFont: Font, ctx: LayoutContext): int =
  for r in runs:
    if r.hardBreak: continue
    let f = runFont(ctx.fonts, baseFont, r.style)
    result += f.measureText(r.text).w

proc headingFont(fonts: PreviewFonts, level: int): Font =
  let lv = clampInt(level, 1, 6)
  if fonts.headings[lv].int != 0:
    return fonts.headings[lv]
  return styledFont(fonts.ui, {FontStyle.bold})

proc layoutTable(tbl: PreviewTable, originX, originY, width: int,
                 bodyLineH: int, ctx: var LayoutContext,
                 items: var seq[PositionedItem], links: var seq[LinkHit]): int =
  var cols = tbl.headers.len
  for row in tbl.rows:
    cols = max(cols, row.len)
  if cols == 0: return 0
  let padX = 8
  let padY = 6
  var pref = newSeq[int](cols)
  for c in 0 ..< cols:
    var w = if c < tbl.headers.len: runsNaturalWidth(tbl.headers[c], ctx.fonts.ui, ctx) else: 0
    for row in tbl.rows:
      if c < row.len:
        w = max(w, runsNaturalWidth(row[c], ctx.fonts.ui, ctx))
    pref[c] = clampInt(w + padX * 2, 48, max(64, width))
  var totalPref = 0
  for w in pref: totalPref += w
  var colW = newSeq[int](cols)
  var sumW = 0
  for c in 0 ..< cols:
    colW[c] = max(20, pref[c] * width div max(1, totalPref))
    sumW += colW[c]
  var maxIdx = 0
  for c in 1 ..< cols:
    if colW[c] > colW[maxIdx]: maxIdx = c
  colW[maxIdx] = max(20, colW[maxIdx] + (width - sumW))

  var yOff = 0
  let headerOffset = if tbl.headers.len > 0: 1 else: 0
  let allRowsCount = headerOffset + tbl.rows.len
  for rowIdx in 0 ..< allRowsCount:
    let isHeader = rowIdx < headerOffset
    let row = if isHeader: tbl.headers else: tbl.rows[rowIdx - headerOffset]
    var cellItems = newSeq[seq[PositionedItem]](cols)
    var cellLinks = newSeq[seq[LinkHit]](cols)
    var rowContentH = bodyLineH
    for c in 0 ..< cols:
      if c < row.len:
        let align = if c < tbl.aligns.len: tbl.aligns[c] else: 0
        var runs = row[c]
        if isHeader:
          for k in 0 ..< runs.len: runs[k].style.bold = true
        let ch = layoutInline(runs, ctx.fonts.ui, 0, 0, max(20, colW[c] - padX * 2),
                              bodyLineH, 2, align, ctx, cellItems[c], cellLinks[c])
        rowContentH = max(rowContentH, ch)
    let rowH = rowContentH + padY * 2
    if isHeader:
      items.add PositionedItem(kind: piRect, r: rect(originX, originY + yOff, width, rowH),
                               color: ctx.colors.inlineCodeBg)
    items.add PositionedItem(kind: piRect,
      r: rect(originX, originY + yOff + rowH - 1, width, 1), color: ctx.colors.border)
    var cx = originX
    for c in 0 ..< cols:
      if c > 0:
        items.add PositionedItem(kind: piRect,
          r: rect(cx, originY + yOff, 1, rowH), color: ctx.colors.border)
      for it in cellItems[c]:
        var shifted = it
        shifted.r.x += cx + padX
        shifted.r.y += originY + yOff + padY
        items.add shifted
      for lk in cellLinks[c]:
        var shifted = lk
        shifted.r.x += cx + padX
        shifted.r.y += originY + yOff + padY
        links.add shifted
      cx += colW[c]
    yOff += rowH
  items.add PositionedItem(kind: piFrame,
    r: rect(originX, originY, width, yOff), color: ctx.colors.border, borderW: 1)
  return yOff

proc layoutBlocks(blocks: seq[PreviewBlock], originX, originY, width: int,
                  bodyLineH: int, baseDir: string,
                  imageCache: var Table[string, ImageData],
                  ctx: var LayoutContext,
                  items: var seq[PositionedItem], links: var seq[LinkHit],
                  anchors: var seq[AnchorHit]): int =
  var yOff = 0
  for b in blocks:
    case b.kind
    of pbParagraph:
      if yOff > 0: yOff += 10
      yOff += layoutInline(b.runs, ctx.fonts.ui, originX, originY + yOff, width,
                           bodyLineH, 3, 0, ctx, items, links)
    of pbHeading:
      if yOff > 0: yOff += (if b.level <= 2: 18 else: 14)
      let f = headingFont(ctx.fonts, b.level)
      let fm = getFontMetrics(f)
      let lineH = max(bodyLineH, fm.lineHeight + 2)
      var slug = headingSlug(runsPlainText(b.runs))
      if slug.len > 0:
        let seen = ctx.slugCounts.getOrDefault(slug, 0)
        ctx.slugCounts[slug] = seen + 1
        if seen > 0: slug = slug & "-" & $seen
        anchors.add AnchorHit(slug: slug, y: originY + yOff)
      yOff += layoutInline(b.runs, f, originX, originY + yOff, width, lineH, 2, 0, ctx, items, links)
      if b.level <= 2:
        yOff += 8
        items.add PositionedItem(kind: piRect, r: rect(originX, originY + yOff, width, 1),
                                 color: ctx.colors.border)
        yOff += 1
    of pbCode:
      if yOff > 0: yOff += 12
      let mfm = getFontMetrics(ctx.fonts.mono)
      let codeLineH = mfm.lineHeight + 2
      let padX = 12
      let padY = 8
      let info = b.codeInfo.split({' ', '\t'})[0]
      let stripH = if info.len > 0: mfm.lineHeight + 6 else: 0
      let nLines = max(1, b.codeLines.len)
      let cardH = stripH + padY * 2 + nLines * codeLineH
      items.add PositionedItem(kind: piRect, r: rect(originX, originY + yOff, width, cardH),
                               color: ctx.colors.codeBg)
      items.add PositionedItem(kind: piFrame, r: rect(originX, originY + yOff, width, cardH),
                               color: ctx.colors.border, borderW: 1)
      if info.len > 0:
        items.add PositionedItem(kind: piText,
          r: rect(originX + padX, originY + yOff + 4, width - padX * 2, mfm.lineHeight),
          color: ctx.colors.muted, text: info, font: ctx.fonts.mono)
        items.add PositionedItem(kind: piRect,
          r: rect(originX, originY + yOff + stripH, width, 1), color: ctx.colors.border)
      let topCodeY = originY + yOff + stripH + padY
      for i in 0 ..< nLines:
        let lineTxt = if b.codeLines.len == 0: "" else: b.codeLines[i].replace("\t", "  ")
        items.add PositionedItem(kind: piText,
          r: rect(originX + padX, topCodeY + i * codeLineH, width - padX * 2, mfm.lineHeight),
          color: ctx.colors.text, text: lineTxt, font: ctx.fonts.mono)
      yOff += cardH
    of pbQuote:
      if yOff > 0: yOff += 10
      let indent = 14
      let innerW = max(40, width - indent - 8)
      var subItems: seq[PositionedItem] = @[]
      var subLinks: seq[LinkHit] = @[]
      var subAnchors: seq[AnchorHit] = @[]
      let innerH = layoutBlocks(b.children, originX + indent, originY + yOff, innerW,
                                bodyLineH, baseDir, imageCache, ctx, subItems, subLinks, subAnchors)
      let qc = ctx.colors.inlineCodeBg
      items.add PositionedItem(kind: piRect,
        r: rect(originX, originY + yOff, width, innerH), color: color(qc.r, qc.g, qc.b, 90))
      items.add PositionedItem(kind: piRect,
        r: rect(originX, originY + yOff, 3, innerH), color: ctx.colors.accent)
      for it in subItems: items.add it
      for lk in subLinks: links.add lk
      for an in subAnchors: anchors.add an
      yOff += innerH
    of pbList:
      if yOff > 0: yOff += 8
      for item in b.items:
        let levelIndent = item.indentLevel * 20
        let markerColW = if item.taskState > 0: 24
                         else: max(22, ctx.fonts.ui.measureText(item.marker).w + 10)
        let textX = originX + levelIndent + markerColW
        let textW = max(40, width - levelIndent - markerColW)
        var itemItems: seq[PositionedItem] = @[]
        var itemLinks: seq[LinkHit] = @[]
        let h = layoutInline(item.runs, ctx.fonts.ui, textX, originY + yOff, textW,
                             bodyLineH, 3, 0, ctx, itemItems, itemLinks)
        if item.taskState > 0:
          let boxX = originX + levelIndent + 3
          let boxY = originY + yOff + max(0, (bodyLineH - 12) div 2)
          items.add PositionedItem(kind: piFrame, r: rect(boxX, boxY, 12, 12),
                                   color: (if item.taskState == 2: ctx.colors.accent else: ctx.colors.muted),
                                   borderW: 1)
          if item.taskState == 2:
            items.add PositionedItem(kind: piLine, r: rect(boxX + 2, boxY + 6, boxX + 5, boxY + 9),
                                     color: ctx.colors.accent)
            items.add PositionedItem(kind: piLine, r: rect(boxX + 5, boxY + 9, boxX + 10, boxY + 3),
                                     color: ctx.colors.accent)
        elif item.marker.len > 0:
          items.add PositionedItem(kind: piText,
            r: rect(originX + levelIndent + 2, originY + yOff, markerColW, bodyLineH),
            color: ctx.colors.muted, text: item.marker, font: ctx.fonts.ui)
        for it in itemItems: items.add it
        for lk in itemLinks: links.add lk
        yOff += max(h, bodyLineH) + 4
      yOff += 4
    of pbTable:
      if yOff > 0: yOff += 12
      yOff += layoutTable(b.table, originX, originY + yOff, width, bodyLineH, ctx, items, links)
      yOff += 2
    of pbRule:
      yOff += 12
      items.add PositionedItem(kind: piRect, r: rect(originX, originY + yOff, width, 1),
                               color: ctx.colors.border)
      yOff += 13
    of pbImage:
      if yOff > 0: yOff += 8
      let localPath = localPathFromUrl(baseDir, b.imageUrl)
      var handled = false
      if localPath.len > 0:
        if localPath notin imageCache:
          imageCache[localPath] = loadImageData(localPath)
        let img = imageCache.getOrDefault(localPath, nil)
        if img != nil and img.width > 0 and img.height > 0:
          let drawW = max(1, min(width, img.width))
          let drawH = max(1, int(img.height.float * (drawW.float / img.width.float)))
          let ix = originX + (width - drawW) div 2
          items.add PositionedItem(kind: piImage,
            r: rect(ix, originY + yOff, drawW, drawH), text: localPath)
          yOff += drawH + 6
          handled = true
      if not handled:
        let label =
          if b.imageAlt.len > 0 and localPath.len == 0: "[Image] " & b.imageAlt & " — " & b.imageUrl
          elif localPath.len > 0: "[Image unavailable] " & b.imageUrl
          else: "[Remote image] " & b.imageUrl
        let boxH = bodyLineH + 14
        items.add PositionedItem(kind: piFrame, r: rect(originX, originY + yOff, width, boxH),
                                 color: ctx.colors.border, borderW: 1)
        items.add PositionedItem(kind: piText,
          r: rect(originX + 8, originY + yOff + 7, width - 16, bodyLineH),
          color: ctx.colors.muted, text: label, font: ctx.fonts.ui)
        yOff += boxH + 6
      yOff += 2
  result = yOff

# ---------------------------------------------------------------------------
# Widget state, rendering and input
# ---------------------------------------------------------------------------

type
  MarkdownPreview* = ref object
    sourcePath*: string
    sourceTitle*: string
    sourceText*: string
    baseDir: string
    fonts: PreviewFonts
    blocks: seq[PreviewBlock]
    items: seq[PositionedItem]
    links: seq[LinkHit]
    anchors: seq[AnchorHit]
    contentHeight: int
    layoutW: int
    layoutBg, layoutFg: Color
    layoutValid: bool
    bounds*: Rect
    scrollY*: int
    contentX0, contentY0: int
    linkHovered: bool
    sbDragging: bool
    sbDragLastY: int
    imageCache: Table[string, ImageData]
    onOpenLink*: proc(url: string)

proc currentColors(): PreviewColors =
  let tc = currentTheme
  PreviewColors(
    bg: tc.getColor(tcBackground),
    text: tc.getColor(tcText),
    muted: tc.getColor(tcTextSecondary),
    accent: tc.getColor(tcAccent),
    border: tc.getColor(tcBorder),
    codeBg: tc.getColor(tcSurface),
    inlineCodeBg: tc.getColor(tcSurfaceHover)
  )

proc newMarkdownPreview*(fonts: PreviewFonts): MarkdownPreview =
  result = MarkdownPreview(fonts: fonts, sourceTitle: "untitled", baseDir: "")
  result.imageCache = initTable[string, ImageData]()

proc setBaseDir*(p: MarkdownPreview, dir: string) =
  if p.baseDir != dir:
    p.baseDir = dir
    p.layoutValid = false

proc setMarkdown*(p: MarkdownPreview, text: string) =
  if text == p.sourceText and p.layoutValid:
    return
  p.sourceText = text
  p.blocks = parsePreviewBlocks(text)
  p.layoutValid = false

proc clonePreview*(p: MarkdownPreview): MarkdownPreview =
  result = newMarkdownPreview(p.fonts)
  result.sourcePath = p.sourcePath
  result.sourceTitle = p.sourceTitle
  result.baseDir = p.baseDir
  result.blocks = p.blocks
  result.sourceText = p.sourceText
  result.onOpenLink = p.onOpenLink
  result.scrollY = p.scrollY

proc maxScrollFor(p: MarkdownPreview): int =
  max(0, p.contentHeight - p.bounds.h)

proc thumbGeom(p: MarkdownPreview): tuple[y, h: int] =
  let maxS = p.maxScrollFor()
  let th = max(24, min(p.bounds.h, if p.contentHeight > 0: p.bounds.h * p.bounds.h div p.contentHeight else: p.bounds.h))
  let travel = max(1, p.bounds.h - th)
  let ty = p.bounds.y + (if maxS > 0: int(travel.float * (p.scrollY.float / maxS.float)) else: 0)
  result = (ty, th)

proc rebuildLayout(p: MarkdownPreview, contentW: int, colors: PreviewColors) =
  p.items.setLen(0)
  p.links.setLen(0)
  p.anchors.setLen(0)
  var ctx = LayoutContext(fonts: p.fonts, colors: colors, slugCounts: initTable[string, int]())
  let bodyLineH = max(16, getFontMetrics(p.fonts.ui).lineHeight + 4)
  let baseDir = if p.baseDir.len > 0: p.baseDir
                elif p.sourcePath.len > 0: p.sourcePath.parentDir()
                else: ""
  p.contentHeight = layoutBlocks(p.blocks, 0, TopPad, contentW, bodyLineH, baseDir,
                                 p.imageCache, ctx, p.items, p.links, p.anchors) + BottomPad
  p.layoutW = contentW
  p.layoutBg = colors.bg
  p.layoutFg = colors.text
  p.layoutValid = true

proc ensureLayout(p: MarkdownPreview) =
  let colors = currentColors()
  let availW = max(40, p.bounds.w - ScrollbarW)
  let contentW = max(60, min(MaxContentW, availW - SidePad * 2))
  if not p.layoutValid or p.layoutW != contentW or
     p.layoutBg != colors.bg or p.layoutFg != colors.text:
    rebuildLayout(p, contentW, colors)

proc render*(p: MarkdownPreview, bounds: Rect, focused: bool) =
  p.bounds = bounds
  p.ensureLayout()
  let colors = currentColors()
  let maxS = p.maxScrollFor()
  p.scrollY = clampInt(p.scrollY, 0, maxS)

  let availW = max(40, bounds.w - ScrollbarW)
  let contentW = max(60, min(MaxContentW, availW - SidePad * 2))
  let x0 = bounds.x + max(SidePad div 2, (availW - contentW) div 2)
  p.contentX0 = x0
  p.contentY0 = bounds.y

  fillRect(bounds, colors.bg)
  let contentClip = rect(bounds.x, bounds.y, max(0, bounds.w - ScrollbarW), bounds.h)
  setClipRect(contentClip)

  for it in p.items:
    let sy = bounds.y + it.r.y - p.scrollY
    if it.kind != piLine:
      if sy + it.r.h < bounds.y or sy > bounds.y + bounds.h:
        continue
    let sx = x0 + it.r.x
    case it.kind
    of piRect:
      fillRect(rect(sx, sy, it.r.w, it.r.h), it.color)
    of piFrame:
      drawFrame(rect(sx, sy, it.r.w, it.r.h), it.color, max(1, it.borderW))
    of piText:
      if it.text.len > 0 and it.font.int != 0:
        discard it.font.drawText(sx, sy, it.text, it.color, color(0, 0, 0, 0))
    of piImage:
      let img = p.imageCache.getOrDefault(it.text, nil)
      if img != nil:
        discard drawImageData(img, rect(sx, sy, it.r.w, it.r.h))
    of piLine:
      drawLine(sx, sy, x0 + it.r.w, bounds.y + it.r.h - p.scrollY, it.color)

  # Restore an unclipped region for subsequent widgets.
  setClipRect(rect(0, 0, 100000, 100000))

  if p.sourceText.strip.len == 0:
    if p.fonts.ui.int != 0:
      discard p.fonts.ui.drawText(x0, bounds.y + TopPad, "Empty markdown document",
                                  colors.muted, color(0, 0, 0, 0))
  elif maxS > 0:
    let tg = p.thumbGeom()
    let trackX = bounds.x + bounds.w - ScrollbarW
    let thumbC = if p.sbDragging: colors.accent else: colors.muted
    fillRect(rect(trackX + 3, tg.y, ThumbW, tg.h), thumbC)
  discard focused

proc linkUrlAt*(p: MarkdownPreview, x, y: int): string =
  let areaW = max(0, p.bounds.w - ScrollbarW)
  if x < p.bounds.x or x >= p.bounds.x + areaW or
     y < p.contentY0 or y >= p.contentY0 + p.bounds.h:
    return ""
  let lx = x - p.contentX0
  let ly = y - p.contentY0 + p.scrollY
  for lk in p.links:
    if lk.r.contains(point(lx, ly)):
      return lk.url
  return ""

proc cursorKindAt*(p: MarkdownPreview, x, y: int): CursorKind =
  if p.bounds.w <= 0: return curDefault
  if linkUrlAt(p, x, y).len > 0:
    return curHand
  return curDefault

proc openLink(p: MarkdownPreview, url: string) =
  if url.len == 0: return
  if url.startsWith("#") and url.len > 1:
    let frag = url[1 .. ^1].toLowerAscii()
    var decoded = frag
    try:
      decoded = uri.decodeUrl(url[1 .. ^1]).toLowerAscii()
    except ValueError:
      discard
    for a in p.anchors:
      if a.slug == frag or a.slug == decoded:
        p.scrollY = clampInt(a.y - TopPad, 0, p.maxScrollFor())
        return
  if p.onOpenLink != nil:
    p.onOpenLink(url)

proc handleMouse*(p: MarkdownPreview, e: Event): bool =
  if p.bounds.w <= 0 or p.bounds.h <= 0:
    return false
  case e.kind
  of MouseWheelEvent:
    if not p.bounds.contains(point(e.x, e.y)):
      return false
    p.scrollY = clampInt(p.scrollY - e.y * 48, 0, p.maxScrollFor())
    return true
  of MouseMoveEvent:
    if p.sbDragging:
      let tg = p.thumbGeom()
      let travel = max(1, p.bounds.h - tg.h)
      let deltaY = e.y - p.sbDragLastY
      p.sbDragLastY = e.y
      p.scrollY = clampInt(p.scrollY + int(deltaY.float / travel.float * p.maxScrollFor().float),
                           0, p.maxScrollFor())
      return true
    p.linkHovered = linkUrlAt(p, e.x, e.y).len > 0
    return p.bounds.contains(point(e.x, e.y))
  of MouseDownEvent:
    if e.button != LeftButton or not p.bounds.contains(point(e.x, e.y)):
      return false
    if e.x >= p.bounds.x + p.bounds.w - ScrollbarW:
      let tg = p.thumbGeom()
      if e.y >= tg.y and e.y <= tg.y + tg.h:
        p.sbDragging = true
        p.sbDragLastY = e.y
      else:
        let pageStep = max(40, p.bounds.h - 40)
        if e.y < tg.y: p.scrollY -= pageStep else: p.scrollY += pageStep
        p.scrollY = clampInt(p.scrollY, 0, p.maxScrollFor())
      return true
    let u = linkUrlAt(p, e.x, e.y)
    if u.len > 0:
      p.openLink(u)
    return true
  of MouseUpEvent:
    if e.button == LeftButton and p.sbDragging:
      p.sbDragging = false
      return true
    return false
  else:
    return false

proc handleKey*(p: MarkdownPreview, e: Event): bool =
  if e.mods != {}:
    return false
  let lineStep = max(16, getFontMetrics(p.fonts.ui).lineHeight + 4)
  let pageStep = max(40, p.bounds.h - lineStep * 2)
  var delta = 0
  case e.key
  of KeyUp: delta = -lineStep
  of KeyDown: delta = lineStep
  of KeyPageUp: delta = -pageStep
  of KeyPageDown: delta = pageStep
  of KeyHome: delta = -p.maxScrollFor() - p.scrollY
  of KeyEnd: delta = p.maxScrollFor() - p.scrollY
  else: return false
  p.scrollY = clampInt(p.scrollY + delta, 0, p.maxScrollFor())
  return true
