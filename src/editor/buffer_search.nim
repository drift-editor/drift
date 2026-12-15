## Buffer search model, adapted from Araq/focim (`src/focim/search.nim`, MIT).
##
## A search is scanned once and keeps its hit ranges and active index. Replacing
## a hit updates only the remaining offsets, so navigation and replacement do
## not rescan the buffer after every step.

import std/[strutils, nre]
import ../widgets/synedit
from uirelays/screen import Color

export synedit

const
  Letters = {'a'..'z', 'A'..'Z', '0'..'9', '_', '\128'..'\255'}
  SearchOptionLetters* = {'i', 'I', 'y', 'Y', 'w', 'W', 'b', 'B', 's', 'S',
                          'p', 'P', 'c', 'C', 'f', 'F'}

type
  SearchOption* = enum
    ignoreCase
    wordBoundary
    currentFileOnly
    useRegex

  SearchOptions* = set[SearchOption]

  SearchHit* = object
    a*, b*: int          ## inclusive matched range
    replacement*: string

  BufferSearch* = object
    hits*: seq[SearchHit]
    active*: int
    version*: int

proc isWordChar(c: char): bool {.inline.} =
  c in Letters

proc parseSearchOptions*(s: string): SearchOptions =
  result = {ignoreCase}
  for c in s:
    case c
    of 'i', 'I', 'y', 'Y': result.incl ignoreCase
    of 'w', 'W', 'b', 'B': result.incl wordBoundary
    of 's', 'S': result.excl wordBoundary
    of 'p', 'P', 'c', 'C': result.excl ignoreCase
    of 'f', 'F': result.incl currentFileOnly
    else: discard

proc conv(c: char; opts: SearchOptions): char {.inline.} =
  if ignoreCase in opts: c.toLowerAscii else: c

proc textOf[T](ed: T): string =
  when T is SynEdit:
    ed.fullText()
  else:
    ed

proc findHits*[T: SynEdit | string](ed: T; term: string; opts: SearchOptions;
                                    replacement = ""): seq[SearchHit] =
  ## Find every non-overlapping occurrence of `term`, left to right.
  result = @[]
  if term.len == 0: return
  let opts = opts + (if term.len == 1 and term[0] in Letters and
                        useRegex notin opts: {wordBoundary} else: {})
  if useRegex in opts:
    let text = textOf(ed)
    let pattern = re(term)
    for m in text.findIter(pattern):
      let a = m.matchBounds.a
      let b = m.matchBounds.b - 1
      if b < a: continue
      if wordBoundary in opts:
        let before = if a > 0: text[a - 1] else: '\0'
        let after = if b + 1 < text.len: text[b + 1] else: '\0'
        if isWordChar(before) or isWordChar(after):
          continue
      result.add SearchHit(a: a, b: b, replacement: replacement)
    return

  var i = 0
  while i + term.len <= ed.len:
    var k = 0
    while k < term.len and conv(term[k], opts) == conv(ed[i + k], opts):
      inc k
    if k < term.len:
      inc i
      continue
    let last = i + term.len - 1
    if wordBoundary notin opts or
       ((i == 0 or ed[i - 1] notin Letters) and
        (last + 1 >= ed.len or ed[last + 1] notin Letters)):
      result.add SearchHit(a: i, b: last, replacement: replacement)
    i = last + 1

proc run*(bs: var BufferSearch; ed: SynEdit; term: string;
          opts: SearchOptions; replacement = "") =
  ## Search `ed` and place the active hit on the first match at or after the
  ## cursor.
  bs.hits = findHits(ed, term, opts, replacement)
  bs.version = ed.textVersion
  bs.active = 0
  if bs.hits.len > 0:
    let cursor = ed.cursor
    for j in 0 ..< bs.hits.len:
      if bs.hits[j].a >= cursor:
        bs.active = j
        break

proc clear*(bs: var BufferSearch) =
  bs.hits.setLen(0)
  bs.active = 0
  bs.version = 0

proc stale*(bs: BufferSearch; ed: SynEdit): bool =
  bs.hits.len > 0 and bs.version != ed.textVersion

proc setReplacement*(bs: var BufferSearch; replacement: string) =
  for h in bs.hits.mitems:
    h.replacement = replacement

proc step*(bs: var BufferSearch; backwards: bool): bool =
  if bs.hits.len == 0: return false
  let n = bs.active + (if backwards: -1 else: 1)
  if n < 0 or n >= bs.hits.len: return false
  bs.active = n
  result = true

proc done*(bs: BufferSearch): bool =
  bs.active >= bs.hits.len

proc skipActive*(bs: var BufferSearch) =
  if bs.active < bs.hits.len: inc bs.active

proc rewind*(bs: var BufferSearch; toLast: bool) =
  bs.active = if toLast: max(0, bs.hits.high) else: 0

proc gotoActive*(bs: BufferSearch; ed: var SynEdit) =
  if bs.active >= 0 and bs.active < bs.hits.len:
    ed.gotoPos(bs.hits[bs.active].a)

proc replaceActive*(bs: var BufferSearch; ed: var SynEdit): bool =
  ## Replace the active hit and adjust the remaining offsets in place.
  if bs.active < 0 or bs.active >= bs.hits.len or bs.stale(ed):
    return false
  let m = bs.hits[bs.active]
  ed.replaceRange(m.a, m.b, m.replacement)
  bs.hits.delete bs.active
  let delta = m.replacement.len - (m.b - m.a + 1)
  if delta != 0:
    for i in bs.active ..< bs.hits.len:
      bs.hits[i].a += delta
      bs.hits[i].b += delta
  bs.version = ed.textVersion
  result = true

proc mark*(bs: BufferSearch; ed: var SynEdit; hitBg, activeBg: Color) =
  ## Paint all hits; the active hit first so its color wins on overlap.
  ed.clearMarkers()
  if bs.active >= 0 and bs.active < bs.hits.len:
    let h = bs.hits[bs.active]
    ed.addMarker(h.a, h.b, activeBg)
  for i, h in bs.hits:
    if i != bs.active:
      ed.addMarker(h.a, h.b, hitBg)
