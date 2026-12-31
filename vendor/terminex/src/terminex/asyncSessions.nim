## Await terminal progress on a standard-library async dispatcher.

import std/[asyncdispatch, times]
import ./termsessions
import ./private/sessionreadiness

when defined(posix):
  import std/posix
elif defined(windows) and compileOption("threads"):
  import std/atomics
  import ./private/conpty

  type AsyncWakeup = object
    event: AsyncEvent
    signaled: Atomic[bool]

  proc triggerWakeup(data: pointer) {.gcsafe, raises: [].} =
    let wakeup = cast[ptr AsyncWakeup](data)
    if not wakeup.signaled.exchange(true):
      try:
        wakeup.event.trigger()
      except CatchableError:
        discard

proc pollAsync*[Cell, Line, Scrollback](
    session: TerminexSession[Cell, Line, Scrollback],
    timeoutMilliseconds: Natural = 1000,
    timeBudget = initDuration(),
): Future[TerminexPollResult] {.async.} =
  ## Poll immediately and otherwise await activity on the owning dispatcher.
  ## Await each call before starting another poll or restarting the session.
  ## A timeout of zero only polls.
  let previousPending = session.pendingWriteBytes()
  result = session.poll(timeBudget)
  if timeoutMilliseconds == 0 or not session.waitingForProgress(result, previousPending):
    return
  if result.outputClosed:
    await sleepAsync(min(timeoutMilliseconds, ClosedOutputPollMilliseconds))
  else:
    when defined(posix):
      let descriptor = session.duplicateReadDescriptor()
      if descriptor < 0:
        raise newException(
          TerminexSessionError, "duplicate PTY descriptor for async dispatcher"
        )
      defer:
        discard posix.close(descriptor)
      let fd = AsyncFD(descriptor)
      register(fd)
      defer:
        unregister(fd)
      let ready = newFuture[void]("Terminex session readiness")
      proc onReady(_: AsyncFD): bool {.gcsafe.} =
        if not ready.finished:
          ready.complete()
        true

      var watchingWrites: bool
      proc watchWritable() {.gcsafe.} =
        if not watchingWrites and not ready.finished:
          addWrite(fd, onReady)
          watchingWrites = true

      if not session.registerWriteWait(watchWritable):
        raise
          newException(TerminexSessionError, "terminal already has a readiness waiter")
      defer:
        session.unregisterWriteWait()
      addRead(fd, onReady)
      if session.pendingWriteBytes() > 0:
        watchWritable()
      discard await withTimeout(ready, timeoutMilliseconds)
    elif defined(windows) and compileOption("threads"):
      var wakeup = AsyncWakeup(event: newAsyncEvent())
      defer:
        wakeup.event.close()
      let transport = session.windowsTransport()
      if not transport.registerWakeup(triggerWakeup, addr wakeup):
        raise
          newException(TerminexSessionError, "terminal already has a readiness waiter")
      defer:
        if session.windowsTransport() == transport:
          transport.unregisterWakeup(addr wakeup)
      let ready = newFuture[void]("Terminex ConPTY readiness")
      wakeup.event.addEvent proc(_: AsyncFD): bool {.gcsafe.} =
        ready.complete()
        true
      if session.pendingWriteBytes() != previousPending:
        triggerWakeup(addr wakeup)
      if not await withTimeout(ready, timeoutMilliseconds):
        # Let the dispatcher remove its Windows wait callback before closing
        # the event, even when the timeout wins.
        triggerWakeup(addr wakeup)
        await ready
  result = session.poll(timeBudget)
