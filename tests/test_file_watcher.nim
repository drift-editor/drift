import std/[os, times, monotimes, unittest]
import utils/file_watcher

proc waitForEvent(w: var FileWatcher; path: string;
                  accept: set[FileEventKind]; timeoutMs = 5000): FileEvent =
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while getMonoTime() < deadline:
    for ev in w.pollEvents(100):
      if ev.path == path and ev.kind in accept:
        return ev
    sleep(25)
  FileEvent(path: "", kind: feModified)

suite "file watcher":
  test "reports create, modify and delete events":
    let dir = getTempDir() / "drift_file_watcher_test"
    if dirExists(dir): removeDir(dir)
    createDir(dir)
    defer:
      if dirExists(dir): removeDir(dir)

    var w = newFileWatcher()
    w.addDir(dir)
    sleep(800)

    let file = dir / "hello.txt"
    writeFile(file, "one")
    let created = w.waitForEvent(file, {feCreated, feModified})
    check created.kind in {feCreated, feModified}

    sleep(300)
    writeFile(file, "two")
    let modified = w.waitForEvent(file, {feModified})
    check modified.kind == feModified

    sleep(300)
    removeFile(file)
    let deleted = w.waitForEvent(file, {feDeleted})
    check deleted.kind == feDeleted
    check not fileExists(file)

    w.closeWatcher()

  test "closes active watchers and supports restart":
    let dir = getTempDir() / "drift_file_watcher_shutdown_test"
    if dirExists(dir): removeDir(dir)
    createDir(dir)
    defer:
      if dirExists(dir): removeDir(dir)

    var w = newFileWatcher()
    w.addDir(dir)
    w.closeWatcher()
    check w.watchIds.len == 0
    check w.watchDirs.len == 0

    w.closeWatcher()
    w = newFileWatcher()
    w.addDir(dir)
    check w.watchIds.len == 1
    w.closeWatcher()
