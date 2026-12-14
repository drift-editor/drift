## Event-based filesystem watcher backed by dmon-nim.

import std/[os, locks, tables, strutils]
import dmon

type
  FileWatcher* = object
    watchDirs*: seq[string]
    watchIds*: seq[WatchId]

  FileEvent* = object
    path*: string
    kind*: FileEventKind

  FileEventKind* = enum
    feCreated
    feModified
    feDeleted

const
  MaxQueuedEvents = 4096

var
  queueLock: Lock
  pendingEvents: OrderedTable[string, FileEventKind]
  watchRoots: Table[uint32, string]
  queueLockInitialized = false
  dmonReady = false

proc enqueueEvent(path: string; kind: FileEventKind) =
  if path.len == 0: return
  withLock queueLock:
    if path in pendingEvents:
      pendingEvents[path] = kind
    elif pendingEvents.len < MaxQueuedEvents:
      pendingEvents[path] = kind

proc fullPath(root, rel: string): string =
  if rel.len == 0:
    return normalizedPath(root)
  let joined =
    if rel.isAbsolute:
      rel
    elif root.len > 0 and root[^1] in {'/', '\\'}:
      root & rel
    else:
      root / rel
  normalizedPath(joined)

proc mappedRoot(watchId: WatchId; fallback: string): string =
  withLock queueLock:
    result = watchRoots.getOrDefault(uint32(watchId), fallback)

proc eventPath(watchId: WatchId; rootDir, filepath: string): string =
  let root = mappedRoot(watchId, rootDir)
  if filepath.isAbsolute:
    let normRoot = normalizedPath(rootDir)
    let normFile = normalizedPath(filepath)
    if root.len > 0 and normRoot.len > 0:
      let prefix = if normRoot.endsWith("/"): normRoot else: normRoot & "/"
      if normFile.startsWith(prefix):
        return fullPath(root, normFile[prefix.len .. ^1])
    return normFile
  fullPath(root, filepath)

proc eventKindForPath(path: string; fallback: FileEventKind): FileEventKind =
  ## dmon-macos can report coarse/combined FSEvents flags. Use the path's
  ## current state to make sure deletes never look like existing files and
  ## creates never look like deletions.
  let exists = fileExists(path) or dirExists(path)
  case fallback
  of feCreated, feModified:
    if exists: fallback else: feDeleted
  of feDeleted:
    if exists: feModified else: feDeleted

proc onDmonEvent(watchId: WatchId; action: DmonAction;
                 rootDir, filepath, oldFilepath: string;
                 userData: pointer) =
  case action
  of Create:
    let p = eventPath(watchId, rootDir, filepath)
    enqueueEvent(p, eventKindForPath(p, feCreated))
  of Modify:
    let p = eventPath(watchId, rootDir, filepath)
    enqueueEvent(p, eventKindForPath(p, feModified))
  of Delete:
    let p = eventPath(watchId, rootDir, filepath)
    enqueueEvent(p, eventKindForPath(p, feDeleted))
  of Move:
    let p = eventPath(watchId, rootDir, filepath)
    let oldP =
      if oldFilepath.len > 0: eventPath(watchId, rootDir, oldFilepath)
      else: ""
    if oldP.len > 0 and oldP != p:
      enqueueEvent(p, eventKindForPath(p, feModified))
      enqueueEvent(oldP, eventKindForPath(oldP, feDeleted))
    else:
      enqueueEvent(p, eventKindForPath(p, feModified))

proc newFileWatcher*(): FileWatcher =
  if not dmonReady:
    if not queueLockInitialized:
      initLock(queueLock)
      queueLockInitialized = true
    pendingEvents = initOrderedTable[string, FileEventKind]()
    watchRoots = initTable[uint32, string]()
    initDmon()
    startDmonThread()
    dmonReady = true
  result = FileWatcher(watchDirs: @[], watchIds: @[])

proc addDir*(fw: var FileWatcher; dir: string) =
  if not dir.dirExists: return
  let absDir = normalizedPath(absolutePath(dir))
  if absDir in fw.watchDirs: return
  try:
    let id = watch(absDir, onDmonEvent, {Recursive}, nil)
    if uint32(id) != 0:
      withLock queueLock:
        watchRoots[uint32(id)] = absDir
      fw.watchDirs.add(absDir)
      fw.watchIds.add(id)
  except KeyError, ValueError, OSError:
    stderr.writeLine("[file-watcher] failed to watch " & absDir & ": " &
                     getCurrentExceptionMsg())

proc pollEvents*(fw: var FileWatcher; maxEvents = 50): seq[FileEvent] =
  result = @[]
  if not dmonReady or maxEvents <= 0:
    return
  withLock queueLock:
    if pendingEvents.len == 0:
      return
    var keys: seq[string] = @[]
    for path in pendingEvents.keys:
      keys.add(path)
      if keys.len >= maxEvents:
        break
    for path in keys:
      result.add(FileEvent(path: path, kind: pendingEvents[path]))
      pendingEvents.del(path)

proc closeWatcher*(fw: var FileWatcher) =
  if dmonReady:
    for id in fw.watchIds:
      if uint32(id) != 0:
        withLock queueLock:
          watchRoots.del(uint32(id))
        unwatch(id)
    fw.watchIds.setLen(0)
    fw.watchDirs.setLen(0)
    deinitDmon()
    if queueLockInitialized:
      withLock queueLock:
        pendingEvents.clear()
      deinitLock(queueLock)
      queueLockInitialized = false
    dmonReady = false
  else:
    fw.watchIds.setLen(0)
    fw.watchDirs.setLen(0)
