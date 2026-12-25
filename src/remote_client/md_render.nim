## Lightweight Markdown -> DOM renderer for the phone client (Nim -> JS, no innerHTML).

import std/[dom, strutils]

proc el(tag, cls: string, text = ""): Element =
  result = document.createElement(tag.cstring)
  if cls.len > 0:
    result.setAttribute("class".cstring, cls.cstring)
  if text.len > 0:
    result.textContent = text.cstring

proc isHttpUrl(s: string): bool =
  s.startsWith("https://") or s.startsWith("http://")

proc addInline(parent: Element, text: string) =
  var buf = ""
  proc flushBuf() =
    if buf.len > 0:
      parent.appendChild(el("span", "", buf))
      buf.setLen(0)

  var i = 0
  while i < text.len:
    if text[i] == '\\' and i + 1 < text.len and text[i + 1] in {'`', '*', '_', '[', ']', '\\'}:
      buf.add(text[i + 1])
      i += 2
      continue
    if text[i] == '`':
      let closeIdx = text.find('`', i + 1)
      if closeIdx > i + 1:
        flushBuf()
        parent.appendChild(el("code", "md-code-inline", text.substr(i + 1, closeIdx - 1)))
        i = closeIdx + 1
        continue
    if i + 1 < text.len and text[i] == '*' and text[i + 1] == '*':
      let closeIdx = text.find("**", i + 2)
      if closeIdx > i + 2:
        flushBuf()
        let strongEl = el("strong", "md-strong")
        addInline(strongEl, text.substr(i + 2, closeIdx - 1))
        parent.appendChild(strongEl)
        i = closeIdx + 2
        continue
    if text[i] == '*':
      let closeIdx = text.find('*', i + 1)
      if closeIdx > i + 1 and text[i + 1] notin {' ', '\n'}:
        flushBuf()
        let emEl = el("em", "md-em")
        addInline(emEl, text.substr(i + 1, closeIdx - 1))
        parent.appendChild(emEl)
        i = closeIdx + 1
        continue
    if text[i] == '[':
      let midIdx = text.find("](", i + 1)
      if midIdx > i + 1:
        let endIdx = text.find(')', midIdx + 2)
        if endIdx > midIdx + 2:
          let label = text.substr(i + 1, midIdx - 1)
          let url = text.substr(midIdx + 2, endIdx - 1)
          flushBuf()
          if isHttpUrl(url):
            let aEl = el("a", "md-link")
            aEl.setAttribute("href".cstring, url.cstring)
            aEl.setAttribute("target".cstring, "_blank".cstring)
            aEl.setAttribute("rel".cstring, "noopener noreferrer".cstring)
            addInline(aEl, label)
            parent.appendChild(aEl)
          else:
            parent.appendChild(el("span", "", label))
          i = endIdx + 1
          continue
    buf.add(text[i])
    inc i
  flushBuf()

proc stripPipes(s: string): string =
  result = s.strip()
  while result.len > 0 and result[0] == '|': result = result[1 .. ^1].strip()
  while result.len > 0 and result[^1] == '|': result = result[0 ..< result.len - 1].strip()

proc parseRowCells(s: string): seq[string] =
  for part in stripPipes(s).split('|'):
    result.add(part.strip())

proc isTableSep(s: string): bool =
  let t = stripPipes(s)
  if t.len == 0 or '-' notin t: return false
  for part in t.split('|'):
    let c = part.strip()
    if c.len == 0: return false
    for ch in c:
      if ch notin {'-', ':', ' '}: return false
  return true

proc orderedContent(s: string, content: var string): bool =
  var i = 0
  while i < s.len and s[i] in {'0'..'9'}:
    inc i
  if i > 0 and i + 1 < s.len and s[i] == '.' and s[i + 1] == ' ':
    content = s.substr(i + 2)
    return true
  return false

proc isUnordered(s: string): bool =
  s.startsWith("- ") or s.startsWith("* ") or s.startsWith("+ ")

proc isHr(s: string): bool =
  s == "---" or s == "***" or s == "___"

proc isFence(s: string): bool =
  s.startsWith("```") or s.startsWith("~~~")

proc isHeading(s: string, level: var int, body: var string): bool =
  var n = 0
  while n < s.len and s[n] == '#':
    inc n
  if n >= 1 and n <= 6 and n < s.len and s[n] == ' ':
    level = n
    body = s.substr(n + 1).strip()
    return true
  return false

proc isBlockStart(lines: seq[string], idx: int): bool =
  let s = lines[idx].strip()
  var lvl = 0
  var body = ""
  var dummy = ""
  result = s.len == 0 or isFence(s) or isHr(s) or isUnordered(s) or
           orderedContent(s, dummy) or s.startsWith(">") or
           isHeading(s, lvl, body) or
           (s.startsWith("|") and idx + 1 < lines.len and isTableSep(lines[idx + 1]))

proc renderMarkdown*(parent: Element, text: string) =
  ## Renders markdown into `parent` (caller should clear `parent` first).
  var norm = text.replace("\r\n", "\n").replace('\r', '\n')
  let lines = norm.split('\n')
  var i = 0
  while i < lines.len:
    let s = lines[i].strip()
    if s.len == 0:
      inc i
      continue

    if isFence(s):
      let marker = s.substr(0, 2)
      let lang = s.substr(3).strip()
      inc i
      var codeLines: seq[string] = @[]
      while i < lines.len and not lines[i].strip().startsWith(marker):
        codeLines.add(lines[i])
        inc i
      if i < lines.len:
        inc i  # skip closing fence
      let codeText = codeLines.join("\n")
      let wrap = el("div", "md-code-wrap")
      if lang.len > 0:
        wrap.appendChild(el("div", "md-code-lang", lang))
      let preEl = el("pre", "md-pre")
      preEl.appendChild(el("code", "md-code", codeText))
      wrap.appendChild(preEl)
      parent.appendChild(wrap)
      continue

    if s.startsWith("|") and i + 1 < lines.len and isTableSep(lines[i + 1]):
      let wrap = el("div", "md-table-wrap")
      let tbl = el("table", "md-table")
      let thead = el("thead", "")
      let headTr = el("tr", "")
      for cell in parseRowCells(s):
        let th = el("th", "")
        addInline(th, cell)
        headTr.appendChild(th)
      thead.appendChild(headTr)
      tbl.appendChild(thead)
      let tbody = el("tbody", "")
      i += 2
      while i < lines.len and lines[i].strip().startsWith("|"):
        let tr = el("tr", "")
        for cell in parseRowCells(lines[i]):
          let td = el("td", "")
          addInline(td, cell)
          tr.appendChild(td)
        tbody.appendChild(tr)
        inc i
      tbl.appendChild(tbody)
      wrap.appendChild(tbl)
      parent.appendChild(wrap)
      continue

    var level = 0
    var body = ""
    if isHeading(s, level, body):
      let hEl = el("h" & $level, "md-h")
      addInline(hEl, body)
      parent.appendChild(hEl)
      inc i
      continue

    if isHr(s):
      parent.appendChild(el("hr", "md-hr"))
      inc i
      continue

    if s.startsWith(">"):
      var quoteLines: seq[string] = @[]
      while i < lines.len and lines[i].strip().startsWith(">"):
        var q = lines[i].strip().substr(1).strip(leading = true, trailing = false)
        if q.startsWith(" "): q = q.substr(1)
        quoteLines.add(q)
        inc i
      let bq = el("blockquote", "md-quote")
      addInline(bq, quoteLines.join("\n"))
      parent.appendChild(bq)
      continue

    if isUnordered(s):
      let ul = el("ul", "md-list")
      while i < lines.len and isUnordered(lines[i].strip()):
        var item = lines[i].strip().substr(2).strip(leading = true, trailing = false)
        var prefix = ""
        if item.startsWith("[ ] "):
          prefix = "☐ "
          item = item.substr(4)
        elif item.startsWith("[x] ") or item.startsWith("[X] "):
          prefix = "☑ "
          item = item.substr(4)
        let li = el("li", if prefix.len > 0: "md-li md-task-li" else: "md-li")
        if prefix.len > 0:
          li.appendChild(el("span", "md-task", prefix))
        addInline(li, item)
        ul.appendChild(li)
        inc i
      parent.appendChild(ul)
      continue

    var dummy = ""
    if orderedContent(s, dummy):
      let ol = el("ol", "md-list md-ol")
      while i < lines.len and orderedContent(lines[i].strip(), body):
        let li = el("li", "md-li")
        addInline(li, body)
        ol.appendChild(li)
        inc i
      parent.appendChild(ol)
      continue

    var paraLines: seq[string] = @[]
    while i < lines.len and not isBlockStart(lines, i):
      paraLines.add(lines[i].strip())
      inc i
    if paraLines.len == 0:
      inc i
      continue
    let pEl = el("p", "md-p")
    addInline(pEl, paraLines.join("\n"))
    parent.appendChild(pEl)
