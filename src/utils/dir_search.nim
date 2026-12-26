## Incremental directory search, adapted from Araq/focim
## (`src/focim/dirsearch.nim`, MIT), with Drift's regex/whole-word options and
## structured results. A job is advanced in small steps so the UI stays
## responsive; working-tree buffers can be searched from memory via `unsaved`.

import std/[os, strutils, algorithm, tables, nre]
import ../editor/buffer_search

const
  MaxSearchMatches* = 1000
  MaxFileBytes = 4 * 1024 * 1024
  MaxLineChars = 160
  AlwaysExcluded = [".git", ".hg", ".svn"]

type
  DirSearchMatch* = object
    path*: string          ## absolute path
    line*: int             ## 0-based line
    col*: int              ## 0-based byte column within the line
    matchLen*: int
    preview*: string       ## windowed line text, capped near MaxLineChars
    previewCol*: int       ## byte offset of match start within `preview`

  DirSearch* = object
    active*: bool
    dir*: string
    term*: string
    opts*: SearchOptions
    pattern*: Regex        ## precompiled regex when `useRegex` in `opts`
    excludes*: seq[string]
    exts*: seq[string]     ## whitelist without dots; empty means all files
    pending: seq[string]
    unsaved: Table[string, string]
    matches*: int          ## matching lines found so far
    files*: int            ## files with at least one match
    searched*: int         ## files examined
    truncated*: bool
    limitHit*: bool        ## a regex match limit or per-file limit stopped scanning

proc globMatch*(pat, s: string): bool =
  ## `*` matches any run, `?` one character, everything else itself.
  var p = 0
  var i = 0
  var star = -1
  var mark = 0
  while i < s.len:
    if p < pat.len and (pat[p] == '?' or pat[p] == s[i]):
      inc p
      inc i
    elif p < pat.len and pat[p] == '*':
      star = p
      mark = i
      inc p
    elif star >= 0:
      p = star + 1
      inc mark
      i = mark
    else:
      return false
  while p < pat.len and pat[p] == '*': inc p
  p == pat.len

proc excluded*(s: DirSearch; rel: string): bool =
  let name = rel.extractFilename
  if name in AlwaysExcluded: return true
  let unix = rel.replace('\\', '/')
  for p in s.excludes:
    if '/' in p:
      if globMatch(p.strip(chars = {'/'}), unix): return true
    elif globMatch(p, name):
      return true

proc wantedExt*(s: DirSearch; path: string): bool =
  if s.exts.len == 0: return true
  var e = path.splitFile.ext
  if e.len < 2: return false
  e = e[1 .. ^1]
  for x in s.exts:
    var want = x
    if want.startsWith("."): want = want[1 .. ^1]
    if cmpIgnoreCase(e, want) == 0: return true

proc pushDir(s: var DirSearch; dir: string) =
  var entries: seq[string] = @[]
  try:
    for kind, path in walkDir(dir):
      if kind in {pcFile, pcLinkToFile, pcDir}:
        if kind != pcDir and not s.wantedExt(path): continue
        if not s.excluded(relativePath(path, s.dir)):
          entries.add normalizedPath(path)
  except IOError, OSError:
    return
  entries.sort(proc (a, b: string): int = cmp(b, a))
  s.pending.add entries

proc startDirSearch*(dir, term: string; opts: SearchOptions;
                     excludes: seq[string];
                     unsaved: Table[string, string];
                     exts: seq[string] = @[]; pattern: Regex = nil): DirSearch =
  var compiledPattern = pattern
  if useRegex in opts and term.len > 0 and compiledPattern == nil:
    compiledPattern = compileSearchRegex(term, opts)
  let absDir = normalizedPath(absolutePath(dir))
  result = DirSearch(
    active: term.len > 0 and dirExists(absDir),
    dir: absDir,
    term: term,
    opts: opts,
    pattern: compiledPattern,
    exts: exts,
  )
  for path, text in unsaved:
    result.unsaved[normalizedPath(absolutePath(path))] = text
  for e in excludes:
    for p in e.split(','):
      if p.len > 0: result.excludes.add p
  if result.active: result.pushDir(absDir)

proc readText(s: DirSearch; path: string; text: var string): bool =
  if path in s.unsaved:
    text = s.unsaved[path]
    return true
  try:
    if getFileSize(path) > MaxFileBytes: return false
    text = readFile(path)
  except IOError, OSError:
    return false
  for i in 0 ..< min(text.len, 2000):
    if text[i] == '\0': return false
  result = true

proc snapBoundary(text: string; lineStart, lineEnd, pos: int): int =
  ## Snap an absolute byte offset to a UTF-8 rune start within `[lineStart, lineEnd]`.
  result = clamp(pos, lineStart, lineEnd)
  while result > lineStart and result < lineEnd and
      (ord(text[result]) and 0xC0) == 0x80:
    dec result

proc searchFile(s: var DirSearch; path: string; output: var seq[DirSearchMatch]) =
  var text = ""
  if not s.readText(path, text): return
  inc s.searched
  var hits: seq[SearchHit]
  try:
    hits = if useRegex in s.opts and s.pattern != nil:
      findRegexHits(text, s.pattern)
    else:
      findHits(text, s.term, s.opts)
  except InvalidUnicodeError:
    # Binary or non-UTF-8 file that slipped past the NUL-byte check; skip it.
    return
  except RegexInternalError:
    s.limitHit = true
    s.active = false
    return
  if hits.len == 0: return
  inc s.files
  var line = 0
  var lineStart = 0
  var at = 0
  var lastLine = -1
  for h in hits:
    while at < h.a and at < text.len:
      if text[at] == '\n':
        inc line
        lineStart = at + 1
      inc at
    if line == lastLine: continue
    lastLine = line
    var lineEnd = lineStart
    while lineEnd < text.len and text[lineEnd] notin {'\n', '\r'}: inc lineEnd
    let colInLine = h.a - lineStart
    let lineLen = lineEnd - lineStart
    var windowStart = 0
    if lineLen > MaxLineChars:
      windowStart = clamp(colInLine - MaxLineChars div 3, 0, lineLen - MaxLineChars)
    windowStart = snapBoundary(text, lineStart, lineEnd, lineStart + windowStart) - lineStart
    var windowEnd = min(lineLen, windowStart + MaxLineChars)
    if windowEnd < lineLen:
      windowEnd = snapBoundary(text, lineStart, lineEnd, lineStart + windowEnd) - lineStart
    let prefix = if windowStart > 0: "..." else: ""
    let suffix = if windowEnd < lineLen: "..." else: ""
    let bodyStart = lineStart + windowStart
    let bodyLen = max(0, windowEnd - windowStart)
    output.add DirSearchMatch(
      path: path,
      line: line,
      col: colInLine,
      matchLen: h.b - h.a + 1,
      preview: prefix & (if bodyLen > 0: text[bodyStart ..< bodyStart + bodyLen] else: "") & suffix,
      previewCol: prefix.len + max(0, colInLine - windowStart),
    )
    inc s.matches
    if s.matches >= MaxSearchMatches:
      s.truncated = true
      s.active = false
      return

proc step*(s: var DirSearch; files: int = 16): seq[DirSearchMatch] =
  ## Examine up to `files` more files and return newly found matches.
  result = @[]
  var n = 0
  while s.active and n < files:
    if s.pending.len == 0:
      s.active = false
      break
    let path = s.pending.pop()
    if dirExists(path) and not symlinkExists(path):
      s.pushDir(path)
    elif fileExists(path):
      s.searchFile(path, result)
      inc n

proc stop*(s: var DirSearch) =
  s.active = false
  s.pending.setLen(0)

proc summary*(s: DirSearch; stopped: bool): string =
  result =
    if s.matches == 0: "no match for '" & s.term & "'"
    else: $s.matches & " lines in " & $s.files & " files"
  let kinds = if s.exts.len == 0: "" else: "*." & s.exts.join(", *.") & " "
  result.add " (" & $s.searched & " " & kinds & "files searched in " & s.dir & ")"
  if s.limitHit:
    result.add "; regex match limit reached -- simplify pattern"
  elif s.truncated:
    result.add "; stopped at " & $MaxSearchMatches & " -- narrow it down"
  elif stopped:
    result.add "; stopped"
