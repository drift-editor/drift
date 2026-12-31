## Windows pseudoconsole handles and bounded, independently serviced pipes.

import std/[algorithm, locks, os, strtabs, strutils, widestrs, winlean]

const
  PipeChunk = 16 * 1024
  PipeBuffer = 64 * 1024
  ProcThreadAttributePseudoconsole = 0x00020016
  ExtendedStartupInfoPresent = 0x00080000'i32
  ErrorBrokenPipe = 109'i32
  ErrorNoData = 232'i32

type
  PseudoConsole = distinct Handle
  Coord {.bycopy.} = object
    x, y: int16

  StartupInfoEx {.bycopy.} = object
    startup: STARTUPINFO
    attributes: pointer

  PseudoConsoleApi = object
    create: proc(
      size: Coord, input, output: Handle, flags: int32, console: var PseudoConsole
    ): int32 {.stdcall, gcsafe, raises: [].}
    resize:
      proc(console: PseudoConsole, size: Coord): int32 {.stdcall, gcsafe, raises: [].}
    close: proc(console: PseudoConsole) {.stdcall, gcsafe, raises: [].}

  PipeBufferState = object
    data: array[PipeBuffer, char]
    head, count: int

  TerminalWakeup* = proc(data: pointer) {.nimcall, gcsafe, raises: [].}

  ConPty = object
    api: PseudoConsoleApi
    console: PseudoConsole
    input, output, process, stopEvent: Handle
    lock: Lock
    writeReady, readSpace: Cond
    inputQueue, outputQueue: PipeBufferState
    writing: int
    exited, readerDone, writerDone, stopping: bool
    code: int
    readError, writeError: int32
    wakeup: TerminalWakeup
    wakeupData: pointer
    reader, writer, monitor: Thread[ptr ConPty]
    readerStarted, writerStarted, monitorStarted: bool

  WindowsTerminal* = ptr ConPty

proc getKernelModule(
  name: WideCString
): Handle {.stdcall, dynlib: "kernel32", importc: "GetModuleHandleW".}

proc getKernelProc(
  module: Handle, name: cstring
): pointer {.stdcall, dynlib: "kernel32", importc: "GetProcAddress".}

proc initializeProcThreadAttributeList(
  list: pointer, count, flags: int32, size: var csize_t
): WINBOOL {.stdcall, dynlib: "kernel32", importc: "InitializeProcThreadAttributeList".}

proc updateProcThreadAttribute(
  list: pointer,
  flags: int32,
  attribute: uint,
  value: pointer,
  size: csize_t,
  previous, returned: pointer,
): WINBOOL {.stdcall, dynlib: "kernel32", importc: "UpdateProcThreadAttribute".}

proc deleteProcThreadAttributeList(
  list: pointer
) {.stdcall, dynlib: "kernel32", importc: "DeleteProcThreadAttributeList".}

proc loadPseudoConsoleApi(): PseudoConsoleApi =
  # Keep the parser and sessions usable on Windows versions predating ConPTY.
  let kernel = getKernelModule(newWideCString("kernel32.dll"))
  result.create =
    cast[typeof(result.create)](getKernelProc(kernel, "CreatePseudoConsole"))
  result.resize =
    cast[typeof(result.resize)](getKernelProc(kernel, "ResizePseudoConsole"))
  result.close = cast[typeof(result.close)](getKernelProc(kernel, "ClosePseudoConsole"))

proc push(queue: var PipeBufferState, source: pointer, count: int) =
  let
    tail = (queue.head + queue.count) mod PipeBuffer
    first = min(count, PipeBuffer - tail)
  copyMem(addr queue.data[tail], source, first)
  if first < count:
    let bytes = cast[ptr UncheckedArray[char]](source)
    copyMem(addr queue.data[0], addr bytes[first], count - first)
  queue.count += count

proc pop(queue: var PipeBufferState, target: pointer, count: int) =
  let first = min(count, PipeBuffer - queue.head)
  copyMem(target, addr queue.data[queue.head], first)
  if first < count:
    let bytes = cast[ptr UncheckedArray[char]](target)
    copyMem(addr bytes[first], addr queue.data[0], count - first)
  queue.head = (queue.head + count) mod PipeBuffer
  queue.count -= count

proc notify(terminal: WindowsTerminal) =
  # Registration and notification share this lock. Registration can be removed
  # before the adapter closes its event even while workers are active.
  if terminal.wakeup != nil:
    terminal.wakeup(terminal.wakeupData)

proc readOutput(terminal: WindowsTerminal) {.thread.} =
  var
    buffer: array[PipeChunk, char]
    count: int32
    error: int32
  while true:
    if readFile(terminal.output, addr buffer[0], buffer.len.int32, addr count, nil) == 0:
      error = getLastError()
      break
    if count == 0:
      break
    withLock terminal.lock:
      while not terminal.stopping and terminal.outputQueue.count > PipeBuffer - count.int:
        wait(terminal.readSpace, terminal.lock)
      if not terminal.stopping:
        terminal.outputQueue.push(addr buffer[0], count.int)
        terminal.notify()
  discard closeHandle(terminal.output)
  withLock terminal.lock:
    terminal.readerDone = true
    if error notin [0'i32, ErrorBrokenPipe, ErrorNoData]:
      terminal.readError = error
    terminal.notify()

proc readInput(terminal: WindowsTerminal, buffer: pointer): int =
  withLock terminal.lock:
    while terminal.inputQueue.count == 0 and not (terminal.stopping or terminal.exited):
      wait(terminal.writeReady, terminal.lock)
    if not (terminal.stopping or terminal.exited):
      result = min(PipeChunk, terminal.inputQueue.count)
      terminal.inputQueue.pop(buffer, result)
      terminal.writing = result

proc writeInput(terminal: WindowsTerminal) {.thread.} =
  var
    buffer: array[PipeChunk, char]
    error: int32
  while true:
    let count = terminal.readInput(addr buffer[0])
    if count == 0:
      break
    var offset = 0
    while offset < count:
      var written: int32
      if writeFile(
        terminal.input, addr buffer[offset], (count - offset).int32, addr written, nil
      ) == 0:
        error = getLastError()
        break
      if written == 0:
        error = ErrorNoData
        break
      offset += written.int
    if error != 0:
      break
    withLock terminal.lock:
      terminal.writing = 0
      terminal.notify()
  discard closeHandle(terminal.input)
  withLock terminal.lock:
    terminal.writerDone = true
    terminal.inputQueue.count = 0
    terminal.writing = 0
    if error notin [0'i32, ErrorBrokenPipe, ErrorNoData]:
      terminal.writeError = error
    terminal.notify()

proc finishConsole(terminal: WindowsTerminal) =
  var
    code = -1'i32
    console: PseudoConsole
  if terminal.process != 0:
    discard getExitCodeProcess(terminal.process, code)
  withLock terminal.lock:
    terminal.exited = true
    terminal.code = code.int
    console = terminal.console
    terminal.console = PseudoConsole(0)
    signal(terminal.writeReady)
    terminal.notify()
  if Handle(console) != 0:
    # Older Windows can block here while ConPTY writes its final frame. The
    # reader keeps draining, even when explicit teardown no longer needs output.
    terminal.api.close(console)

proc monitorProcess(terminal: WindowsTerminal) {.thread.} =
  var handles: WOHandleArray
  handles[0] = terminal.stopEvent
  handles[1] = terminal.process
  let ready = waitForMultipleObjects(2, addr handles, 0, INFINITE)
  if ready != WAIT_OBJECT_0 + 1:
    discard terminateProcess(terminal.process, 1)
    discard waitForSingleObject(terminal.process, INFINITE)
  terminal.finishConsole()

proc close*(terminal: WindowsTerminal) {.raises: [].} =
  if terminal == nil:
    return
  withLock terminal.lock:
    terminal.stopping = true
    terminal.notify()
    signal(terminal.writeReady)
    signal(terminal.readSpace)
  if terminal.monitorStarted:
    discard setEvent(terminal.stopEvent)
    joinThread(terminal.monitor)
  else:
    # Unwind partial startup without asking ConPTY to write to an undrained pipe.
    if not terminal.readerStarted and terminal.output != 0:
      discard closeHandle(terminal.output)
    if terminal.process != 0:
      discard terminateProcess(terminal.process, 1)
      discard waitForSingleObject(terminal.process, INFINITE)
    terminal.finishConsole()
  if terminal.readerStarted:
    joinThread(terminal.reader)
  if terminal.writerStarted:
    joinThread(terminal.writer)
  elif terminal.input != 0:
    discard closeHandle(terminal.input)
  if terminal.process != 0:
    discard closeHandle(terminal.process)
  if terminal.stopEvent != 0:
    discard closeHandle(terminal.stopEvent)
  deinitCond(terminal.readSpace)
  deinitCond(terminal.writeReady)
  deinitLock(terminal.lock)
  deallocShared(terminal)

proc coordinate(columns, rows: int): Coord =
  Coord(
    x: clamp(columns, 1, high(int16).int).int16,
    y: clamp(rows, 1, high(int16).int).int16,
  )

proc spawnChild(
    terminal: WindowsTerminal, shell, command, directory, environment: string
): Handle =
  let executable = newWideCString(shell)
  var commandLine = quoteShellWindows(shell)
  if command.len != 0:
    case shell.extractFilename.toLowerAscii
    of "cmd", "cmd.exe":
      commandLine.add(" /d /s /c \"" & command & "\"")
    of "pwsh", "pwsh.exe", "powershell", "powershell.exe":
      commandLine.add(" -NoLogo -Command " & quoteShellWindows(command))
    else:
      commandLine.add(" -lc " & quoteShellWindows(command))
  var
    line = newWideCString(commandLine)
    cwd =
      if directory.len != 0:
        newWideCString(directory)
      else:
        default(WideCStringObj)
    env = newWideCString(environment)
    # Explicit null standard handles let ConPTY supply its console handles
    # even when the host's input or output is redirected.
    startup = StartupInfoEx(
      startup:
        STARTUPINFO(cb: sizeof(StartupInfoEx).int32, dwFlags: STARTF_USESTDHANDLES)
    )
    process: PROCESS_INFORMATION
    size: csize_t
  discard initializeProcThreadAttributeList(nil, 1, 0, size)
  if size == 0:
    raiseOSError(osLastError(), "size ConPTY process attributes")
  startup.attributes = alloc0(size)
  defer:
    dealloc(startup.attributes)
  if initializeProcThreadAttributeList(startup.attributes, 1, 0, size) == 0:
    raiseOSError(osLastError(), "initialize ConPTY process attributes")
  defer:
    deleteProcThreadAttributeList(startup.attributes)
  if updateProcThreadAttribute(
    startup.attributes,
    0,
    ProcThreadAttributePseudoconsole,
    cast[pointer](Handle(terminal.console)),
    sizeof(PseudoConsole).csize_t,
    nil,
    nil,
  ) == 0:
    raiseOSError(osLastError(), "attach ConPTY to child")
  if createProcessW(
    executable,
    line,
    nil,
    nil,
    0,
    ExtendedStartupInfoPresent or CREATE_UNICODE_ENVIRONMENT,
    env,
    cwd,
    startup.startup,
    process,
  ) == 0:
    raiseOSError(osLastError(), "start ConPTY child")
  discard closeHandle(process.hThread)
  process.hProcess

proc childEnvironment*(
    overrides: openArray[tuple[name, value: string]], omitTermProgram: bool
): string =
  let env = newStringTable(modeCaseInsensitive)
  for name, value in envPairs():
    if name.len == 0:
      # Windows also passes per-drive working directories as =X:=path.
      result.add("=" & value & '\0')
    else:
      env[name] = value
  if omitTermProgram:
    env.del("TERM_PROGRAM")
  for (name, value) in overrides:
    if name.len != 0 and '=' notin name and '\0' notin name and '\0' notin value:
      env[name] = value
  var names: seq[string]
  for name in env.keys:
    names.add(name)
  names.sort(cmpIgnoreCase)
  for name in names:
    result.add(name & "=" & env[name] & '\0')
  result.add('\0')

proc startWindowsTerminal*(
    shell, command, directory, environment: string, columns, rows: int
): WindowsTerminal =
  let api = loadPseudoConsoleApi()
  if api.create == nil or api.resize == nil or api.close == nil:
    raise newException(OSError, "ConPTY requires Windows 10 version 1809 or later")
  let executable = findExe(shell)
  if executable.len == 0:
    raise newException(OSError, "terminal shell not found: " & shell)
  let terminal = cast[WindowsTerminal](allocShared0(sizeof(ConPty)))
  initLock(terminal.lock)
  initCond(terminal.writeReady)
  initCond(terminal.readSpace)
  var started = false
  defer:
    if not started:
      terminal.close()
  terminal.api = api
  terminal.stopEvent = createEvent(nil, 1, 0, nil)
  if terminal.stopEvent == 0:
    raiseOSError(osLastError(), "create ConPTY stop event")
  block:
    var
      childInput, childOutput: Handle
      attrs = SECURITY_ATTRIBUTES(nLength: sizeof(SECURITY_ATTRIBUTES).int32)
    defer:
      if childInput != 0:
        discard closeHandle(childInput)
      if childOutput != 0:
        discard closeHandle(childOutput)
    if createPipe(childInput, terminal.input, attrs, 0) == 0 or
        createPipe(terminal.output, childOutput, attrs, 0) == 0:
      raiseOSError(osLastError(), "create ConPTY pipes")
    let status = terminal.api.create(
      coordinate(columns, rows), childInput, childOutput, 0, terminal.console
    )
    if status < 0:
      raise newException(OSError, "create ConPTY: HRESULT 0x" & status.toHex())
    terminal.process = terminal.spawnChild(executable, command, directory, environment)

  createThread(terminal.reader, readOutput, terminal)
  terminal.readerStarted = true
  createThread(terminal.writer, writeInput, terminal)
  terminal.writerStarted = true
  createThread(terminal.monitor, monitorProcess, terminal)
  terminal.monitorStarted = true
  started = true
  terminal

proc read*(terminal: WindowsTerminal, maximum: int): string =
  withLock terminal.lock:
    let count = min(maximum, terminal.outputQueue.count)
    if count != 0:
      result = newString(count)
      terminal.outputQueue.pop(addr result[0], count)
      signal(terminal.readSpace)

proc outputClosed*(terminal: WindowsTerminal): bool =
  withLock terminal.lock:
    result = terminal.readerDone and terminal.outputQueue.count == 0

proc exitCode*(terminal: WindowsTerminal, code: var int): bool =
  withLock terminal.lock:
    if terminal.exited and terminal.readerDone and terminal.outputQueue.count == 0:
      code = terminal.code
      result = true

proc pipeError*(terminal: WindowsTerminal): string =
  withLock terminal.lock:
    if terminal.readError != 0:
      result = "read ConPTY: " & osErrorMsg(OSErrorCode(terminal.readError))
    elif terminal.writeError != 0:
      result = "write ConPTY: " & osErrorMsg(OSErrorCode(terminal.writeError))

proc pendingInput*(terminal: WindowsTerminal): int =
  if terminal != nil:
    withLock terminal.lock:
      result = terminal.inputQueue.count + terminal.writing

proc queueInput*(terminal: WindowsTerminal, data: string): int =
  ## Return the bytes accepted or -1 when the input pipe is closed.
  withLock terminal.lock:
    if terminal.writerDone or terminal.exited:
      return -1
    result = min(data.len, PipeBuffer - terminal.inputQueue.count)
    if result != 0:
      terminal.inputQueue.push(unsafeAddr data[0], result)
      signal(terminal.writeReady)

proc resize*(terminal: WindowsTerminal, columns, rows: int): string =
  withLock terminal.lock:
    if Handle(terminal.console) != 0:
      let status = terminal.api.resize(terminal.console, coordinate(columns, rows))
      if status < 0:
        result = "resize ConPTY: HRESULT 0x" & status.toHex()

proc terminate*(terminal: WindowsTerminal): bool =
  terminateProcess(terminal.process, 1) != 0

proc registerWakeup*(
    terminal: WindowsTerminal, wakeup: TerminalWakeup, data: pointer
): bool =
  withLock terminal.lock:
    if terminal.wakeup != nil:
      return false
    terminal.wakeup = wakeup
    terminal.wakeupData = data
    # Latch notifications that preceded registration. An idle pipe with
    # pending writes will be signaled by its writer when it frees capacity.
    if terminal.outputQueue.count > 0 or terminal.readerDone:
      terminal.notify()
    result = true

proc unregisterWakeup*(terminal: WindowsTerminal, data: pointer) =
  withLock terminal.lock:
    if terminal.wakeupData == data:
      terminal.wakeup = nil
      terminal.wakeupData = nil
