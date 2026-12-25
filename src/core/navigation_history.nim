## Cross-file navigation history (issue #39).
##
## A single ordered list of visited locations plus a current index: entries
## before the index form the back stack, entries after it the forward stack.
## Browser-style semantics -- a new jump truncates the forward branch.
##
## Recording rules:
## - Identical consecutive locations dedupe (only the viewport is refreshed).
## - A `provisional` entry (a freshly opened buffer's arrival) may be refined
##   by a follow-up jump in the same file within `mergeWindowMs`, so
##   open-then-gotoLine lands as one history entry.
## - Non-forced records in the same file within `coalesceLines` lines update
##   the current entry instead of pushing (insignificant movements).
## - Everything else pushes a new entry and drops the forward branch.

import std/[options, times]

type
  NavLocation* = object
    path*: string
    line*: int       ## 0-based, matches SynEdit.currentLine
    col*: int        ## 0-based
    firstLine*: int  ## 0-based top of viewport, matches SynEdit.firstLine

  NavEntry = object
    loc: NavLocation
    tick: int64
    provisional: bool

  NavigationHistory* = ref object
    entries: seq[NavEntry]
    index: int
    capacity: int
    coalesceLines: int
    mergeWindowMs: int64

const
  DefaultCapacity* = 100
  DefaultCoalesceLines* = 5
  DefaultMergeWindowMs* = 500

proc newNavigationHistory*(capacity = DefaultCapacity): NavigationHistory =
  NavigationHistory(entries: @[], index: -1, capacity: max(1, capacity),
    coalesceLines: DefaultCoalesceLines, mergeWindowMs: DefaultMergeWindowMs)

proc samePlace(a, b: NavLocation): bool =
  a.path == b.path and a.line == b.line and a.col == b.col

proc nowMs(): int64 = int64(epochTime() * 1000.0)

proc record*(h: NavigationHistory; loc: NavLocation; force = false;
             provisional = false; now: int64 = -1) =
  ## Record a visited location. `force` bypasses the small-movement coalescing
  ## (semantic jumps); `provisional` marks an arrival that a same-file jump
  ## shortly after may refine (open buffer followed by gotoLine).
  if loc.path.len == 0:
    return
  let t = if now >= 0: now else: nowMs()
  if h.entries.len == 0:
    h.entries.add(NavEntry(loc: loc, tick: t, provisional: provisional))
    h.index = 0
    return
  let cur = addr h.entries[h.index]
  if samePlace(cur.loc, loc):
    cur.loc.firstLine = loc.firstLine
    cur.tick = t
    cur.provisional = false
    return
  if cur.provisional and cur.loc.path == loc.path and
     t - cur.tick < h.mergeWindowMs:
    cur.loc = loc
    cur.tick = t
    return
  if not force and cur.loc.path == loc.path and
     abs(loc.line - cur.loc.line) <= h.coalesceLines:
    cur.loc = loc
    cur.tick = t
    return
  h.entries.setLen(h.index + 1)
  h.entries.add(NavEntry(loc: loc, tick: t, provisional: provisional))
  h.index = h.entries.high
  if h.entries.len > h.capacity:
    h.entries.delete(0)
    dec h.index

proc canBack*(h: NavigationHistory): bool =
  h.index > 0

proc canForward*(h: NavigationHistory): bool =
  h.index >= 0 and h.index < h.entries.high

proc back*(h: NavigationHistory): Option[NavLocation] =
  if not h.canBack:
    return none(NavLocation)
  dec h.index
  some(h.entries[h.index].loc)

proc forward*(h: NavigationHistory): Option[NavLocation] =
  if not h.canForward:
    return none(NavLocation)
  inc h.index
  some(h.entries[h.index].loc)

proc current*(h: NavigationHistory): Option[NavLocation] =
  if h.index < 0: none(NavLocation) else: some(h.entries[h.index].loc)

proc len*(h: NavigationHistory): int = h.entries.len

proc clear*(h: NavigationHistory) =
  h.entries = @[]
  h.index = -1