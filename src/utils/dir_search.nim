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
    col*: int              ## 0-based byte column
    matchLen*: int
    preview*: string       ## line text, capped at MaxLineChars

  DirSearch* = object
    active*: bool
    dir*: string
    term*: string
    opts*: SearchOptions
    excludes*: seq[string]
    exts*: seq[string]     ## whitelist without dots; empty means all files
    pending: seq[string]
    unsaved: Table[string, string]
    matches*: int          ## matching lines found so far
    files*: int            ## files with at least one match
    searched*: int         ## files examined
    truncated*: bool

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
                     exts: seq[string] = @[]): DirSearch =
  if useRegex in opts and term.len > 0:
    discard re(term)  # validate early; raises RegexError for bad pattern
  let absDir = normalizedPath(absolutePath(dir))
  result = DirSearch(
    active: term.len > 0 and dirExists(absDir),
    dir: absDir,
    term: term,
    opts: opts,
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

proc searchFile(s: var DirSearch; path: string; output: var seq[DirSearchMatch]) =
  var text = ""
  if not s.readText(path, text): return
  inc s.searched
  let hits = findHits(text, s.term, s.opts)
  if hits.len == 0: return
  inc s.files
  var line = 0
  var lineStart = 0
  var at = 0
  var lastLine = -1
  for h in hits:
    while at < h.a:
      if text[at] == '\n':
        inc line
        lineStart = at + 1
      inc at
    if line == lastLine: continue
    lastLine = line
    var lineEnd = lineStart
    while lineEnd < text.len and text[lineEnd] notin {'\n', '\r'}: inc lineEnd
    var shown = text[lineStart ..< lineEnd]
    if shown.len > MaxLineChars:
      shown = shown[0 ..< MaxLineChars] & "..."
    output.add DirSearchMatch(
      path: path,
      line: line,
      col: h.a - lineStart,
      matchLen: h.b - h.a + 1,
      preview: shown,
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
  if s.truncated:
    result.add "; stopped at " & $MaxSearchMatches & " -- narrow it down"
  elif stopped:
    result.add "; stopped"
