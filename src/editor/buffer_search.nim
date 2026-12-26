## Buffer search model, adapted from Araq/focim (`src/focim/search.nim`, MIT).
##
## A search is scanned once and keeps its hit ranges and active index. Replacing
## a hit updates only the remaining offsets, so navigation and replacement do
## not rescan the buffer after every step.

import std/[strutils, nre, tables]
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
    pattern: Regex          ## non-nil for regex searches; used for $group expansion
    replacementTemplate: string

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

const DefaultRegexMatchLimit* = 500_000

proc buildSearchRegexPattern*(term: string; opts: SearchOptions;
                              matchLimit: int = DefaultRegexMatchLimit): string =
  ## Build a PCRE pattern string encoding case, whole-word, and match-limit options.
  result = "(*U)"
  if matchLimit > 0:
    result.add "(*LIMIT_MATCH=" & $matchLimit & ")"
  if ignoreCase in opts:
    result.add "(?i)"
  if wordBoundary in opts:
    result.add "(?<![\\w])(?:" & term & ")(?![\\w])"
  else:
    result.add term

proc compileSearchRegex*(term: string; opts: SearchOptions): Regex =
  ## Compile `term` for regex search. Raises nre `RegexError` on invalid syntax.
  re(buildSearchRegexPattern(term, opts))

proc expandReplacement*(m: RegexMatch; pattern: Regex; sub: string): string =
  ## Expand `$0`, `$1`.., `$name`, `${name}`, `${1}`, `$$` for one match without
  ## ever throwing nre's IndexDefect/KeyError defects on unmatched/unknown groups.
  var i = 0
  let maxGroup = pattern.captureCount
  let names = pattern.captureNameId
  while i < sub.len:
    if sub[i] == '$' and i + 1 < sub.len:
      if sub[i + 1] == '$':
        result.add '$'
        i += 2
        continue
      if sub[i + 1] == '{':
        let closeIdx = sub.find('}', i + 2)
        if closeIdx > i:
          let key = sub[i + 2 ..< closeIdx]
          if key.len > 0 and key.len <= 9 and key.allCharsInSet({'0'..'9'}):
            let n = parseInt(key)
            if n == 0:
              result.add m.match
            elif n >= 1 and n <= maxGroup and (n - 1) in m.captureBounds:
              result.add m.captures[n - 1]
            elif n < 0 or n > maxGroup:
              result.add "${" & key & "}"
          elif key in names:
            let idx = names[key]
            if idx in m.captureBounds:
              result.add m.captures[idx]
          else:
            result.add "${" & key & "}"
          i = closeIdx + 1
          continue
        else:
          result.add sub[i..^1]
          return
      elif sub[i + 1] in {'0'..'9'}:
        var j = i + 1
        while j < sub.len and sub[j] in {'0'..'9'}:
          inc j
        if j - (i + 1) <= 9:
          let n = parseInt(sub[i + 1 ..< j])
          if n == 0:
            result.add m.match
          elif n >= 1 and n <= maxGroup and (n - 1) in m.captureBounds:
            result.add m.captures[n - 1]
          elif n < 0 or n > maxGroup:
            result.add sub[i ..< j]
        else:
          result.add sub[i ..< j]
        i = j
        continue
      elif sub[i + 1] in {'a'..'z', 'A'..'Z', '_'}:
        var j = i + 2
        while j < sub.len and sub[j] in {'a'..'z', 'A'..'Z', '0'..'9', '_'}:
          inc j
        let key = sub[i + 1 ..< j]
        if key in names:
          let idx = names[key]
          if idx in m.captureBounds:
            result.add m.captures[idx]
        else:
          result.add sub[i ..< j]
        i = j
        continue
    result.add sub[i]
    inc i

proc findRegexHits*(text: string; pattern: Regex; replacement = ""): seq[SearchHit] =
  ## Find non-overlapping regex matches using a precompiled `pattern`.
  ## Zero-length matches are skipped; `matchBounds` from nre is already inclusive.
  result = @[]
  for m in text.findIter(pattern):
    let a = m.matchBounds.a
    let b = m.matchBounds.b
    if b < a or a < 0: continue
    result.add SearchHit(a: a, b: b, replacement: m.expandReplacement(pattern, replacement))

proc findHits*[T: SynEdit | string](ed: T; term: string; opts: SearchOptions;
                                    replacement = ""; pattern: Regex = nil): seq[SearchHit] =
  ## Find every non-overlapping occurrence of `term`, left to right.
  result = @[]
  if term.len == 0: return
  if useRegex in opts:
    let pat = if pattern != nil: pattern else: compileSearchRegex(term, opts)
    return findRegexHits(textOf(ed), pat, replacement)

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
          opts: SearchOptions; replacement = ""; pattern: Regex = nil) =
  ## Search `ed` and place the active hit on the first match at or after the
  ## cursor.
  if useRegex in opts:
    bs.pattern = if pattern != nil: pattern else: compileSearchRegex(term, opts)
  else:
    bs.pattern = nil
  bs.replacementTemplate = replacement
  bs.hits = findHits(ed, term, opts, replacement, bs.pattern)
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
  bs.pattern = nil
  bs.replacementTemplate = ""

proc stale*(bs: BufferSearch; ed: SynEdit): bool =
  bs.hits.len > 0 and bs.version != ed.textVersion

proc setReplacement*(bs: var BufferSearch; replacement: string) =
  bs.replacementTemplate = replacement
  if bs.pattern == nil:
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
    ed.gotoOffset(bs.hits[bs.active].a)

proc replaceActive*(bs: var BufferSearch; ed: var SynEdit): bool =
  ## Replace the active hit and adjust the remaining offsets in place.
  if bs.active < 0 or bs.active >= bs.hits.len or bs.stale(ed):
    return false
  let m = bs.hits[bs.active]
  var replacementText = bs.replacementTemplate
  if bs.pattern != nil:
    let mOpt = nre.match(textOf(ed), bs.pattern, start = m.a)
    if mOpt.isSome:
      replacementText = mOpt.get().expandReplacement(bs.pattern, bs.replacementTemplate)
    else:
      replacementText = m.replacement
  ed.replaceRange(m.a, m.b, replacementText)
  bs.hits.delete bs.active
  let delta = replacementText.len - (m.b - m.a + 1)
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
