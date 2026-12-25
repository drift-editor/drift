## Asynchronous shell command runner for phone remote requests.
## Runs commands on background worker threads in the workspace root so the
## main UI thread never blocks; finished results are pulled via a lock queue.

import std/[locks, osproc, strutils]

type
  CommandResult* = object
    id*: int
    clientId*: string
    command*: string
    output*: string
    exitCode*: int

  CmdJobRef = ref object
    id: int
    clientId: string
    command: string
    root: string
    thread: Thread[CmdJobRef]

const MaxConcurrentCmds = 3

var
  runnerLock: Lock
  runnerInit = false
  pendingResults: seq[CommandResult] = @[]
  activeJobs = 0
  jobRefs: seq[CmdJobRef] = @[]  # keeps each ref and embedded Thread struct stable

proc initRemoteRunner*() =
  if not runnerInit:
    initLock(runnerLock)
    runnerInit = true

proc commandWorker(job: CmdJobRef) {.thread.} =
  var output = ""
  var code = -1
  try:
    {.cast(gcsafe).}:
      let r = execCmdEx(job.command, workingDir = job.root,
                        options = {poStdErrToStdOut, poUsePath, poEvalCommand})
      output = r.output
      code = r.exitCode
  except CatchableError as e:
    output = "Command execution failed: " & e.msg
  if output.len > 65536:
    output = "[...output truncated to last 64KB...]\n" & output[output.len - 65536 .. ^1]
  {.cast(gcsafe).}:
    withLock runnerLock:
      pendingResults.add(CommandResult(id: job.id, clientId: job.clientId, command: job.command,
                                       output: output, exitCode: code))
      dec activeJobs

proc startRemoteCommand*(id: int, clientId, command, root: string): bool =
  if not runnerInit: initRemoteRunner()
  let cmd = command.strip()
  if cmd.len == 0: return false
  withLock runnerLock:
    if activeJobs >= MaxConcurrentCmds:
      return false
    inc activeJobs
  let job = CmdJobRef(id: id, clientId: clientId, command: cmd, root: root)
  withLock runnerLock:
    jobRefs.add(job)
  # createThread stores addr(job.thread) inside the worker; keep it on the heap
  # and never copy the Thread value after spawning.
  createThread(job.thread, commandWorker, job)
  result = true

proc drainCommandResults*(): seq[CommandResult] =
  if not runnerInit: initRemoteRunner()
  withLock runnerLock:
    result = pendingResults
    pendingResults = @[]

proc activeCommandCount*(): int =
  if not runnerInit: initRemoteRunner()
  withLock runnerLock:
    result = activeJobs
