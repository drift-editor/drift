## Startup environment cleanup.
##
## On macOS a globally exported DYLD_LIBRARY_PATH (commonly
## `/opt/homebrew/lib`) shadows the system codec libraries used by ImageIO.
## Loading a mismatched libpng crashes inside PNGReadPlugin with SIGBUS
## (see issue #53). dyld resolves the search path once when the process
## starts, so unsetenv() after launch is too late: sanitize the environment
## and re-exec before any image decoding happens.

when defined(macosx):
  import std/[envvars, os, posix]

  const PreserveLibraryPathEnv* = "DRIFT_PRESERVE_DYLD_LIBRARY_PATH"

  proc sanitizedEnv*(): seq[string] =
    ## Current environment without DYLD_LIBRARY_PATH.
    for key, value in envPairs():
      if key != "DYLD_LIBRARY_PATH":
        result.add key & "=" & value

  proc scrubDyldLibraryPathAndReexec*() =
    ## Re-exec this executable with DYLD_LIBRARY_PATH removed from its
    ## environment. A no-op when the variable is unset or the user opted out.
    if not existsEnv("DYLD_LIBRARY_PATH"):
      return
    let preserve = getEnv(PreserveLibraryPathEnv)
    if preserve.len > 0 and preserve != "0":
      return

    let exe = getAppFilename()
    if exe.len == 0:
      return
    var args = @[exe]
    for i in 1 .. paramCount():
      args.add paramStr(i)
    let argv = allocCStringArray(args)
    let envp = allocCStringArray(sanitizedEnv())
    discard execve(exe.cstring, argv, envp)
    # execve only returns on failure. Keep running with the original
    # environment rather than blocking startup, but make the failure visible.
    let err = osErrorMsg(osLastError())
    stderr.writeLine("drift: failed to sanitize DYLD_LIBRARY_PATH: " & err)
    deallocCStringArray(argv)
    deallocCStringArray(envp)

else:
  proc scrubDyldLibraryPathAndReexec*() =
    discard
