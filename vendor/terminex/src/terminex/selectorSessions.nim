## Wait for terminal progress with the standard-library selector.

import std/[os, selectors, times]
import ./termsessions
import ./private/sessionreadiness

when defined(posix):
  import std/posix
elif defined(windows) and compileOption("threads"):
  import ./private/conpty

  proc triggerWakeup(data: pointer) {.gcsafe, raises: [].} =
    try:
      trigger(cast[SelectEvent](data))
    except CatchableError:
      discard

proc waitPoll*[Cell, Line, Scrollback](
    session: TerminexSession[Cell, Line, Scrollback],
    timeoutMilliseconds: Natural = 1000,
    timeBudget = initDuration(),
): TerminexPollResult =
  ## Poll immediately, then wait up to the given timeout if idle. Output, exit
  ## or newly writable input can wake the wait. Call on the session's owning
  ## thread. A timeout of zero only polls.
  let previousPending = session.pendingWriteBytes()
  result = session.poll(timeBudget)
  if timeoutMilliseconds == 0 or not session.waitingForProgress(result, previousPending):
    return
  if result.outputClosed:
    # A child can outlive its terminal output. Check its status without
    # repeatedly waiting on an already hung-up descriptor.
    sleep(min(timeoutMilliseconds, ClosedOutputPollMilliseconds))
  else:
    when defined(posix):
      let descriptor = session.duplicateReadDescriptor()
      if descriptor < 0:
        raise
          newException(TerminexSessionError, "duplicate PTY descriptor for selector")
      defer:
        discard posix.close(descriptor)
      let selector = newSelector[bool]()
      defer:
        selector.close()
      let events =
        if session.pendingWriteBytes() > 0:
          {Event.Read, Event.Write}
        else:
          {Event.Read}
      selector.registerHandle(descriptor, events, true)
      discard selector.select(timeoutMilliseconds)
    elif defined(windows) and compileOption("threads"):
      let selector = newSelector[bool]()
      defer:
        selector.close()
      let wakeup = newSelectEvent()
      defer:
        wakeup.close()
      let transport = session.windowsTransport()
      if not transport.registerWakeup(triggerWakeup, cast[pointer](wakeup)):
        raise
          newException(TerminexSessionError, "terminal already has a readiness waiter")
      defer:
        transport.unregisterWakeup(cast[pointer](wakeup))
      selector.registerEvent(wakeup, true)
      if session.pendingWriteBytes() != previousPending:
        wakeup.trigger()
      discard selector.select(timeoutMilliseconds)
  result = session.poll(timeBudget)
