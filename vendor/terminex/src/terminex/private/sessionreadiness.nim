## Shared readiness rules for the two standard-library adapters.

import ../termsessions
when defined(posix) or (defined(windows) and compileOption("threads")):
  import std/importutils

const ClosedOutputPollMilliseconds* = 10

proc waitingForProgress*[Cell, Line, Scrollback](
    session: TerminexSession[Cell, Line, Scrollback],
    polled: TerminexPollResult,
    previousPending: int,
): bool =
  session.running() and polled.bytesRead == 0 and not polled.screenChanged and
    not polled.readPaused and session.pendingWriteBytes() == previousPending

when defined(posix):
  proc registerWriteWait*[Cell, Line, Scrollback](
      session: TerminexSession[Cell, Line, Scrollback],
      watchWritable: proc() {.closure, gcsafe.},
  ): bool =
    privateAccess(typeof(session[]))
    if session.xWatchWritable == nil:
      session.xWatchWritable = watchWritable
      result = true

  proc unregisterWriteWait*[Cell, Line, Scrollback](
      session: TerminexSession[Cell, Line, Scrollback]
  ) =
    privateAccess(typeof(session[]))
    session.xWatchWritable = nil

elif defined(windows) and compileOption("threads"):
  import ./conpty

  proc windowsTransport*[Cell, Line, Scrollback](
      session: TerminexSession[Cell, Line, Scrollback]
  ): WindowsTerminal =
    privateAccess(typeof(session[]))
    session.xConsole
