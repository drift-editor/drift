## AI Service Thread
## Communicates with Kimi Code CLI via ACP (Agent Communication Protocol)
## ACP is JSON-RPC 2.0 over stdio.

import std/[options, json, os, osproc, strutils, strtabs, streams, atomics, cmdline, times, tables]
when defined(windows):
  import std/winlean
else:
  import std/posix
import ../channel_spsc
import ../core/config
import ../utils/search_engine
import builtin_ai
import prompt_complexity
import git as gitcmd

type
  AIMessageKind* = enum
    amkSendMessage
    amkResponseChunk
    amkResponseDone
    amkError
    amkReady
    amkThinking
    amkFileChanged
    amkEditPreview       ## Sent from AI thread to UI: show diff, wait for confirm
    amkEditConfirm       ## Sent from UI to AI thread: accept (text="ok") or reject (text="reject")
    amkNewSession
    amkClearSession
    amkShutdown
    amkCancel
    amkTogglePlanMode
    amkSetModel          ## UI -> thread: switch ACP model (text=value, configId=option id or "" for set_model)
    amkModelsChanged     ## thread -> UI: full ACP model list (modelOptions, text=current value, configId)
    amkModelChanged      ## thread -> UI: current ACP model changed (text=current value)
    amkModelError        ## thread -> UI: non-fatal model switch failure (error)
    amkTurnError         ## thread -> UI: prompt turn failed, session still usable (error)
    amkToolCall          ## thread -> UI: ACP tool call lifecycle update
    amkPlan              ## thread -> UI: ACP plan update (text = JSON array of entries)
    amkPermissionRequest ## thread -> UI: agent requests permission (permId, toolTitle, text=options JSON)
    amkPermissionReply   ## UI -> thread: permission decision (permId, text=optionId or "" to cancel)
    amkPermissionDone    ## thread -> UI: permission resolved (permId, text=chosen optionId or "")
    amkSetMode           ## UI -> thread: switch ACP session mode (text=modeId)
    amkModesChanged      ## thread -> UI: full ACP mode list (modeOptions, text=currentModeId)
    amkModeChanged       ## thread -> UI: current ACP mode changed (text=currentModeId)
    amkCommandsChanged   ## thread -> UI: agent slash commands (text=JSON array of {name, description})
    amkUsageUpdate       ## thread -> UI: context/cost usage summary (text=formatted label)

  AcpModelOption* = object
    value*: string        ## modelId or config option value
    label*: string        ## Display name
    description*: string

  AcpImagePart* = object
    mimeType*: string
    data*: string         ## base64-encoded image bytes

  AcpModeOption* = object
    id*: string
    label*: string
    description*: string

  AcpTerminal* = ref object
    p: Process
    output: string
    truncated: bool
    maxBytes: int

  AIMessage* = object
    kind*: AIMessageKind
    text*: string
    error*: string
    images*: seq[AcpImagePart]
    imagePaths*: seq[string]
    configId*: string
    modelOptions*: seq[AcpModelOption]
    previewPath*: string    ## For amkEditPreview: the file path
    previewOld*: string     ## For amkEditPreview: original content
    previewNew*: string     ## For amkEditPreview: proposed new content
    previewSummary*: string ## For amkEditPreview: human-readable summary
    toolCallId*: string     ## For amkToolCall: ACP toolCallId
    toolTitle*: string      ## For amkToolCall / amkPermissionRequest: display title
    toolKind*: string       ## For amkToolCall: read/edit/execute/etc.
    toolStatus*: string     ## For amkToolCall: pending/in_progress/completed/failed
    toolOutput*: string     ## For amkToolCall: textual content summary
    permId*: int            ## For permission request/reply/done correlation
    permDetail*: string     ## For amkPermissionRequest: command/path/diff detail text
    modeOptions*: seq[AcpModeOption]  ## For amkModesChanged: available ACP session modes

  AIThread* = ref object
    reqChan: SPSChannel[AIMessage]
    respChan: SPSChannel[AIMessage]
    permChan: SPSChannel[AIMessage]
    permCounter: int
    thread: Thread[AIThread]
    isReady*: Atomic[bool]
    workspaceRoot*: string
    config*: AppConfig
    shuttingDown*: Atomic[bool]
    remoteApproval*: Atomic[bool]
    cancelFlag*: Atomic[bool]
    terminals: Table[string, AcpTerminal]
    nextTermId: int
    history: seq[ChatTurn]   ## Multi-turn conversation memory (built-in HTTP agent)
    planMode*: bool          ## Plan mode: generate plan before executing

const
  MaxHistoryTurns* = 20   ## Cap conversation history to bound memory growth.
  MaxAgenticIterations* = 100  ## Max tool-call rounds per built-in agent turn.

  PlanModePrompt* = """
Plan mode is active. You MUST NOT make any edits or execute any changes yet.

Your task is to create a detailed implementation plan. Follow this structure:

### Phase 1: Initial Understanding
- Read and understand the relevant code
- Ask clarifying questions if needed
- Identify files that need to be modified

### Phase 2: Design
- Describe the implementation approach
- List all files to be modified or created
- Identify dependencies and edge cases

### Phase 3: Final Plan
Write your plan as a markdown checklist:
- [ ] Step 1: Description
- [ ] Step 2: Description
- ...

Include file paths and specific code references. Be concise but actionable.

After writing the plan, tell the user: "Plan ready. Switch to Build mode to execute."
"""

proc sendResponse(t: AIThread, msg: AIMessage) {.inline.} =
  if t.respChan.isClosed or t.shuttingDown.load(moAcquire):
    return
  var retries = 0
  while not channel_spsc.trySend(t.respChan, msg):
    if t.respChan.isClosed or t.shuttingDown.load(moAcquire):
      return
    if retries < 100:
      sleep(1)
      inc retries
    else:
      stderr.writeLine("[ai-thread] WARNING: dropped response, channel full after 100ms")
      break

proc blockingRead(fd: FileHandle): string =
  var buf: array[4096, char]
  when defined(windows):
    var bytesRead: DWORD
    if winlean.readFile(fd, addr buf[0], 4096.DWORD, addr bytesRead, nil).bool and bytesRead > 0:
      result = newString(bytesRead.int)
      copyMem(addr result[0], addr buf[0], bytesRead.int)
  else:
    while true:
      let n = posix.read(fd.int32, addr buf[0], 4096)
      if n > 0:
        result = newString(n)
        copyMem(addr result[0], addr buf[0], n)
        return
      elif n == 0:
        return ""
      else:
        let err = errno
        if err == EAGAIN or err == EINTR:
          continue
        stderr.writeLine("[ai-thread] read error, errno=" & $err)
        return ""

type
  ReaderThreadArgs = object
    fd: FileHandle
    chan: SPSChannel[string]

proc readerProc(args: ReaderThreadArgs) {.thread.} =
  while true:
    let data = blockingRead(args.fd)
    while not channel_spsc.trySend(args.chan, data):
      if args.chan.isClosed:
        return
      sleep(1)
    if data.len == 0:
      break

proc sendJsonRpc(p: Process, id: int, rpcMethod: string, params: JsonNode): int =
  let msg = %*{"jsonrpc": "2.0", "id": id, "method": rpcMethod, "params": params}
  try:
    p.inputStream.writeLine($msg)
    p.inputStream.flush()
  except CatchableError as e:
    stderr.writeLine("[ai-thread] failed to send " & rpcMethod & ": " & e.msg)
  return id + 1

proc sendJsonRpcNotification(p: Process, rpcMethod: string, params: JsonNode) =
  let msg = %*{"jsonrpc": "2.0", "method": rpcMethod, "params": params}
  try:
    p.inputStream.writeLine($msg)
    p.inputStream.flush()
  except CatchableError as e:
    stderr.writeLine("[ai-thread] failed to send notification " & rpcMethod & ": " & e.msg)

proc sendJsonRpcResponse(p: Process, id: int, result: JsonNode) =
  let msg = %*{"jsonrpc": "2.0", "id": id, "result": result}
  p.inputStream.writeLine($msg)
  p.inputStream.flush()

proc sendJsonRpcError(p: Process, id: int, code: int, message: string) =
  let msg = %*{"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}
  p.inputStream.writeLine($msg)
  p.inputStream.flush()

proc canonicalPathForCheck(path: string): string =
  ## Best-effort canonical absolute path, resolving symlinks where possible.
  if fileExists(path) or dirExists(path):
    try:
      return expandFilename(path)
    except CatchableError:
      discard
  result = normalizePathEnd(absolutePath(path), trailingSep = false)

proc isPathInsideWorkspace*(path, root: string): bool =
  ## Robust workspace containment check using normalized canonical paths.
  let absPath = canonicalPathForCheck(path)
  let normRoot = normalizePathEnd(canonicalPathForCheck(root), trailingSep = true)
  if absPath.len < normRoot.len:
    return false
  return absPath.startsWith(normRoot)

proc resolveWorkspacePath*(path, root: string): string =
  ## Resolve a relative path against the workspace root (not CWD).
  ## Absolute paths are canonicalized directly.
  if path.isAbsolute: canonicalPathForCheck(path)
  else: canonicalPathForCheck(root / path)

const MaxFileWriteSize* = 10_000_000  ## 10 MB per-file write cap for ACP agents.
const MaxFileReadSize* = 10_000_000   ## 10 MB read cap for ACP fs/read_text_file.

proc readTextFileSlice*(content: string, line, limit: int): string =
  ## Slice text by ACP line/limit (line is 1-based; limit <= 0 means all remaining
  ## lines). Preserves original line endings by splitting on '\n' only.
  if line <= 1 and limit <= 0:
    return content
  let lines = content.split('\n')
  let startIdx = max(0, line - 1)
  if startIdx >= lines.len:
    return ""
  let endIdx = if limit > 0: min(lines.len, startIdx + limit) else: lines.len
  result = lines[startIdx ..< endIdx].join("\n")

proc trimTerminalBuffer*(buf: var string, maxBytes: int): bool =
  ## Truncate from the beginning on a UTF-8 codepoint boundary per ACP spec.
  if maxBytes < 0 or buf.len <= maxBytes:
    return false
  if maxBytes == 0:
    buf.setLen(0)
    return true
  var startIdx = buf.len - maxBytes
  while startIdx < buf.len and (ord(buf[startIdx]) and 0xC0) == 0x80:
    inc startIdx
  buf = buf.substr(startIdx)
  return true

proc drainAcpTerminal(term: AcpTerminal) =
  if term == nil or term.p == nil:
    return
  let stream = term.p.outputStream()
  if stream == nil:
    return
  while term.p.hasData():
    var chunk = newString(16384)
    let n = stream.readDataStr(chunk, 0 ..< 16384)
    if n <= 0:
      break
    if n < chunk.len:
      chunk.setLen(n)
    term.output.add(chunk)
    if term.output.len > term.maxBytes:
      discard trimTerminalBuffer(term.output, term.maxBytes)
      term.truncated = true

proc terminalExitCode(term: AcpTerminal): int =
  if term == nil or term.p == nil: return -1
  peekExitCode(term.p)

proc terminalExitStatusJson(term: AcpTerminal): JsonNode =
  let code = terminalExitCode(term)
  if code == -1:
    return newJNull()
  result = %*{"exitCode": code, "signal": newJNull()}

proc closeAcpTerminals(t: AIThread, killRunning = true) =
  for _, term in t.terminals.mpairs:
    if term == nil or term.p == nil: continue
    drainAcpTerminal(term)
    if killRunning and terminalExitCode(term) == -1:
      try: term.p.terminate() except CatchableError: discard
    try: term.p.close() except CatchableError: discard
  t.terminals.clear()

proc permissionCancelledOutcome(): JsonNode =
  %*{"outcome": {"outcome": "cancelled"}}

proc permissionSelectedOutcome(optionId: string): JsonNode =
  %*{"outcome": {"outcome": "selected", "optionId": optionId}}

proc autoPermissionOutcome*(params: JsonNode): tuple[outcome: JsonNode, deniedExec: bool] =
  ## Fallback policy used when interactive approval is unavailable or times out:
  ## auto-allow non-exec requests, auto-deny exec requests using real option IDs.
  let permType = params{"permissionType"}.getStr("")
  let toolKind = params{"toolCall"}{"kind"}.getStr("")
  let isExec = permType.contains("execute") or permType.contains("run") or permType.contains("shell") or
               toolKind == "execute"
  if not params.hasKey("options") or params["options"].kind != JArray or params["options"].len == 0:
    return (permissionCancelledOutcome(), false)
  if isExec:
    for opt in params["options"]:
      let kind = opt{"kind"}.getStr("").toLowerAscii()
      let oid = opt{"optionId"}.getStr("")
      if kind.startsWith("reject") or oid.toLowerAscii().contains("reject") or oid.toLowerAscii().contains("deny"):
        return (permissionSelectedOutcome(oid), true)
    return (permissionCancelledOutcome(), true)
  for opt in params["options"]:
    if opt{"kind"}.getStr("").startsWith("allow"):
      return (permissionSelectedOutcome(opt{"optionId"}.getStr("")), false)
  return (permissionSelectedOutcome(params["options"][0]{"optionId"}.getStr("")), false)

proc buildPermissionRequestPayload*(params: JsonNode):
    tuple[title, detail, kind, optionsJson: string] =
  ## Build UI-ready permission summary including rawInput (command/paths) and diff.
  var opts = newJArray()
  if params.hasKey("options") and params["options"].kind == JArray:
    for opt in params["options"]:
      opts.add(%*{
        "optionId": opt{"optionId"}.getStr(""),
        "name": opt{"name"}.getStr(opt{"optionId"}.getStr("")),
        "kind": opt{"kind"}.getStr("")
      })
  result.optionsJson = $opts
  let tc = params{"toolCall"}
  result.title = tc{"title"}.getStr("")
  if result.title.len == 0:
    result.title = params{"permissionType"}.getStr("")
  if result.title.len == 0:
    result.title = "Tool permission"
  result.kind = tc{"kind"}.getStr(params{"permissionType"}.getStr(""))

  var lines: seq[string] = @[]
  var shownRawKeys: seq[string] = @[]
  let rawInput = if tc != nil: tc{"rawInput"} else: nil
  if rawInput != nil and rawInput.kind == JString and rawInput.getStr().len > 0:
    lines.add(rawInput.getStr())
  elif rawInput != nil and rawInput.kind == JObject:
    let cmdNode = (if rawInput.hasKey("command"): rawInput{"command"} else: rawInput{"cmd"})
    if cmdNode != nil:
      if cmdNode.kind == JString and cmdNode.getStr().len > 0:
        lines.add("$ " & cmdNode.getStr())
        shownRawKeys.add("command")
        shownRawKeys.add("cmd")
      elif cmdNode.kind == JArray:
        var parts: seq[string] = @[]
        for p in cmdNode:
          if p.kind == JString: parts.add(p.getStr())
        if parts.len > 0:
          lines.add("$ " & parts.join(" "))
          shownRawKeys.add("command")
    for pathKey in ["file_path", "filePath", "path"]:
      let pNode = rawInput{pathKey}
      if pNode != nil and pNode.kind == JString and pNode.getStr().len > 0:
        lines.add("Path: " & pNode.getStr())
        shownRawKeys.add(pathKey)
    for urlKey in ["url", "query"]:
      let uNode = rawInput{urlKey}
      if uNode != nil and uNode.kind == JString and uNode.getStr().len > 0:
        lines.add(urlKey.capitalizeAscii() & ": " & uNode.getStr())
        shownRawKeys.add(urlKey)
    if lines.len == 0:
      let compact = $rawInput
      lines.add(if compact.len > 3000: compact.substr(0, 3000) & "..." else: compact)
    elif rawInput.len > shownRawKeys.len:
      # Include remaining fields (e.g. timeout, cwd, description) compactly.
      var extra = newJObject()
      for k, v in rawInput:
        if k notin shownRawKeys:
          extra[k] = v
      let extraStr = $extra
      if extraStr.len <= 1000:
        lines.add(extraStr)

  if tc != nil and tc.hasKey("locations") and tc["locations"].kind == JArray:
    for loc in tc["locations"]:
      let p = loc{"path"}.getStr("")
      if p.len > 0:
        let ln = loc{"line"}.getInt(0)
        lines.add("Location: " & (if ln > 0: p & ":" & $ln else: p))

  if tc != nil and tc.hasKey("content") and tc["content"].kind == JArray:
    for item in tc["content"]:
      let t = item{"type"}.getStr("")
      if t == "diff":
        let p = item{"path"}.getStr("")
        if p.len > 0: lines.add("Diff: " & p)
        let oldT = item{"oldText"}.getStr("")
        let newT = item{"newText"}.getStr("")
        var oldLines = oldT.split('\n')
        if oldLines.len > 12: oldLines = oldLines[0 ..< 12] & @["..."]
        var newLines = newT.split('\n')
        if newLines.len > 20: newLines = newLines[0 ..< 20] & @["..."]
        for l in oldLines:
          if l.len > 0: lines.add("- " & l)
        for l in newLines:
          if l.len > 0: lines.add("+ " & l)
      elif t == "content":
        let txt = item{"content"}{"text"}.getStr("")
        if txt.len > 0:
          lines.add(if txt.len > 2000: txt.substr(0, 2000) & "..." else: txt)

  result.detail = lines.join("\n")
  if result.detail.len > 6000:
    result.detail = result.detail.substr(0, 6000) & "\n..."

proc resolvePermission(t: AIThread, params: JsonNode): JsonNode =
  ## Ask connected phones (when remote approval is enabled) and fall back to the
  ## automatic policy on timeout/cancel. Never emits amkError, which tears down
  ## the whole AI thread on the desktop.
  if params.hasKey("options") and params["options"].kind == JArray and params["options"].len > 0 and
     t.remoteApproval.load(moAcquire):
    inc t.permCounter
    let pid = t.permCounter
    let meta = buildPermissionRequestPayload(params)
    t.sendResponse(AIMessage(kind: amkPermissionRequest, permId: pid,
      toolTitle: meta.title, toolKind: meta.kind, permDetail: meta.detail, text: meta.optionsJson))

    const MaxWaitMs = 90000
    var waitedMs = 0
    var decided = false
    var chosenOpt = ""
    while waitedMs < MaxWaitMs and not decided:
      if t.shuttingDown.load(moAcquire) or t.cancelFlag.load(moAcquire):
        break
      var reply: AIMessage
      while channel_spsc.tryReceive(t.permChan, reply):
        if reply.permId == pid:
          chosenOpt = reply.text
          decided = true
          break
      if decided:
        break
      sleep(30)
      waitedMs += 30

    if decided and chosenOpt.len > 0:
      t.sendResponse(AIMessage(kind: amkPermissionDone, permId: pid, text: chosenOpt))
      return permissionSelectedOutcome(chosenOpt)

    t.sendResponse(AIMessage(kind: amkPermissionDone, permId: pid))
    if t.cancelFlag.load(moAcquire) or t.shuttingDown.load(moAcquire):
      return permissionCancelledOutcome()
    let fb = autoPermissionOutcome(params)
    return fb.outcome

  let fb = autoPermissionOutcome(params)
  if fb.deniedExec:
    let permType = params{"permissionType"}.getStr("")
    t.sendResponse(AIMessage(kind: amkThinking,
      text: "\n[Permission] Execution denied (" & permType & ").\n"))
  return fb.outcome

proc handleAgentRequest(t: AIThread, p: Process, j: JsonNode) =
  let reqId = j["id"].getInt()
  let rpcMethod = j["method"].getStr()
  let params = if j.hasKey("params"): j["params"] else: newJObject()

  case rpcMethod
  of "fs/read_text_file":
    let path = params{"path"}.getStr()
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      sendJsonRpcError(p, reqId, -32000, "Access denied: path outside workspace")
    elif fileExists(absPath):
      try:
        let size = getFileSize(absPath)
        if size > MaxFileReadSize:
          sendJsonRpcError(p, reqId, -32000, "File too large (max " & $MaxFileReadSize & " bytes)")
        else:
          let line = if params.hasKey("line") and params["line"].kind == JInt:
              max(1, params["line"].getInt())
            else: 1
          let limit = if params.hasKey("limit") and params["limit"].kind == JInt:
              params["limit"].getInt()
            else: 0
          let content = readFile(absPath)
          sendJsonRpcResponse(p, reqId, %*{"content": readTextFileSlice(content, line, limit)})
      except CatchableError as e:
        sendJsonRpcError(p, reqId, -32000, "Failed to read file: " & e.msg)
    else:
      sendJsonRpcError(p, reqId, -32000, "File not found: " & absPath)

  of "fs/write_text_file":
    let path = params{"path"}.getStr()
    let content = params{"content"}.getStr()
    if content.len > MaxFileWriteSize:
      sendJsonRpcError(p, reqId, -32000, "Content too large (max " & $MaxFileWriteSize & " bytes)")
      return
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      sendJsonRpcError(p, reqId, -32000, "Access denied: path outside workspace")
    else:
      try:
        writeFile(absPath, content)
        sendJsonRpcResponse(p, reqId, newJObject())
        t.sendResponse(AIMessage(kind: amkFileChanged, text: absPath))
      except CatchableError as e:
        sendJsonRpcError(p, reqId, -32000, "Failed to write file: " & e.msg)

  of "fs/list_directory":
    let path = params{"path"}.getStr()
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      sendJsonRpcError(p, reqId, -32000, "Access denied: path outside workspace")
    elif dirExists(absPath):
      try:
        var entries: seq[JsonNode]
        for kind, entryPath in walkDir(absPath):
          let name = extractFilename(entryPath)
          let entryType = case kind
            of pcFile, pcLinkToFile: "file"
            of pcDir, pcLinkToDir: "directory"
          entries.add(%*{ "name": name, "type": entryType })
        sendJsonRpcResponse(p, reqId, %*{"entries": entries})
      except CatchableError as e:
        sendJsonRpcError(p, reqId, -32000, "Failed to list directory: " & e.msg)
    else:
      sendJsonRpcError(p, reqId, -32000, "Directory not found: " & absPath)

  of "fs/delete":
    let filePath = params{"path"}.getStr()
    let absPath = resolveWorkspacePath(filePath, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      sendJsonRpcError(p, reqId, -32000, "Access denied: path outside workspace")
    elif sameFile(absPath, t.workspaceRoot) or absPath == t.workspaceRoot:
      sendJsonRpcError(p, reqId, -32000, "Refused: cannot delete workspace root")
    elif dirExists(absPath):
      var nonEmpty = false
      try:
        for _, _ in walkDir(absPath):
          nonEmpty = true
          break
        if nonEmpty:
          sendJsonRpcError(p, reqId, -32000, "Directory not empty; delete contents first or use fs/delete_dir")
          return
      except CatchableError:
        sendJsonRpcError(p, reqId, -32000, "Failed to read directory: " & absPath)
        return
      try:
        removeDir(absPath)
        sendJsonRpcResponse(p, reqId, %*{"success": true, "message": "Deleted directory: " & filePath})
        t.sendResponse(AIMessage(kind: amkFileChanged, text: absPath))
      except CatchableError as e:
        sendJsonRpcError(p, reqId, -32000, "Failed to delete directory: " & e.msg)
    elif fileExists(absPath):
      try:
        removeFile(absPath)
        sendJsonRpcResponse(p, reqId, %*{"success": true, "message": "Deleted file: " & filePath})
        t.sendResponse(AIMessage(kind: amkFileChanged, text: absPath))
      except CatchableError as e:
        sendJsonRpcError(p, reqId, -32000, "Failed to delete file: " & e.msg)
    else:
      sendJsonRpcError(p, reqId, -32000, "Path not found: " & filePath)

  of "fs/delete_dir":
    let filePath = params{"path"}.getStr()
    let absPath = resolveWorkspacePath(filePath, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      sendJsonRpcError(p, reqId, -32000, "Access denied: path outside workspace")
    elif sameFile(absPath, t.workspaceRoot) or absPath == t.workspaceRoot:
      sendJsonRpcError(p, reqId, -32000, "Refused: cannot delete workspace root")
    elif dirExists(absPath):
      try:
        removeDir(absPath)
        sendJsonRpcResponse(p, reqId, %*{"success": true, "message": "Deleted directory: " & filePath})
        t.sendResponse(AIMessage(kind: amkFileChanged, text: absPath))
      except CatchableError as e:
        sendJsonRpcError(p, reqId, -32000, "Failed to delete directory: " & e.msg)
    else:
      sendJsonRpcError(p, reqId, -32000, "Directory not found: " & filePath)

  of "terminal/create":
    let cmd = params{"command"}.getStr("")
    if cmd.len == 0:
      sendJsonRpcError(p, reqId, -32000, "terminal/create requires command")
      return
    var cmdArgs: seq[string] = @[]
    if params.hasKey("args") and params["args"].kind == JArray:
      for a in params["args"]:
        if a.kind == JString: cmdArgs.add(a.getStr())
    var workDir = params{"cwd"}.getStr("")
    if workDir.len == 0 or not dirExists(workDir):
      workDir = t.workspaceRoot
    var envTbl = newStringTable()
    for k, v in envPairs():
      envTbl[k] = v
    if params.hasKey("env") and params["env"].kind == JArray:
      for kv in params["env"]:
        let k = kv{"name"}.getStr("")
        if k.len > 0: envTbl[k] = kv{"value"}.getStr("")
    let maxBytes = if params.hasKey("outputByteLimit") and params["outputByteLimit"].kind == JInt:
        max(0, params["outputByteLimit"].getInt())
      else: 1_000_000
    try:
      let procHandle = startProcess(cmd, workingDir = workDir, args = cmdArgs,
        options = {poUsePath, poStdErrToStdOut}, env = envTbl)
      # ACP has no terminal input method; close stdin so commands reading stdin get EOF.
      try: procHandle.inputStream().close() except CatchableError: discard
      inc t.nextTermId
      let tid = "drift-term-" & $t.nextTermId
      t.terminals[tid] = AcpTerminal(p: procHandle, output: "", truncated: false, maxBytes: maxBytes)
      sendJsonRpcResponse(p, reqId, %*{"terminalId": tid})
    except CatchableError as e:
      sendJsonRpcError(p, reqId, -32000, "Failed to start terminal: " & e.msg)

  of "terminal/output", "terminal/wait_for_exit", "terminal/kill", "terminal/release":
    let tid = params{"terminalId"}.getStr("")
    if not t.terminals.hasKey(tid):
      sendJsonRpcError(p, reqId, -32000, "Unknown terminal: " & tid)
      return
    let term = t.terminals[tid]
    case rpcMethod
    of "terminal/output":
      drainAcpTerminal(term)
      sendJsonRpcResponse(p, reqId, %*{
        "output": term.output,
        "truncated": term.truncated,
        "exitStatus": terminalExitStatusJson(term)
      })
    of "terminal/wait_for_exit":
      var waitedMs = 0
      const MaxTermWaitMs = 300_000
      while waitedMs < MaxTermWaitMs:
        drainAcpTerminal(term)
        if terminalExitCode(term) != -1:
          break
        if t.shuttingDown.load(moAcquire) or t.cancelFlag.load(moAcquire):
          try: term.p.terminate() except CatchableError: discard
          break
        sleep(20)
        waitedMs += 20
      # Drain remaining pipe bytes after process exit.
      for _ in 0 ..< 20:
        let before = term.output.len
        drainAcpTerminal(term)
        if term.output.len == before:
          break
        sleep(5)
      let code = terminalExitCode(term)
      sendJsonRpcResponse(p, reqId, %*{
        "exitCode": (if code == -1: newJNull() else: newJInt(code)),
        "signal": newJNull()
      })
    of "terminal/kill":
      drainAcpTerminal(term)
      if terminalExitCode(term) == -1:
        try: term.p.terminate() except CatchableError: discard
      sendJsonRpcResponse(p, reqId, newJObject())
    else:  # terminal/release
      if terminalExitCode(term) == -1:
        try: term.p.terminate() except CatchableError: discard
      drainAcpTerminal(term)
      try: term.p.close() except CatchableError: discard
      t.terminals.del(tid)
      sendJsonRpcResponse(p, reqId, newJObject())

  of "tools/list":
    let tools = %*[
      { "name": "fs/read_text_file",
        "description": "Read the contents of a text file",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to the file (relative to workspace or absolute)" }
          },
          "required": ["path"]
        }
      },
      { "name": "fs/write_text_file",
        "description": "Write content to a text file (max 10 MB)",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to the file (relative to workspace or absolute)" },
            "content": { "type": "string", "description": "Content to write" }
          },
          "required": ["path", "content"]
        }
      },
      { "name": "fs/list_directory",
        "description": "List files and directories in a path",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to the directory (relative to workspace or absolute)" }
          },
          "required": ["path"]
        }
      },
      { "name": "fs/delete",
        "description": "Delete a file or empty directory",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to delete (relative to workspace or absolute)" }
          },
          "required": ["path"]
        }
      },
      { "name": "fs/delete_dir",
        "description": "Delete a directory and all its contents (recursive)",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to the directory (relative to workspace or absolute)" }
          },
          "required": ["path"]
        }
      },
      { "name": "git/get_file_diff",
        "description": "Get git diff for a specific file (staged and unstaged)",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to the file (repo root is auto-detected)" }
          },
          "required": ["path"]
        }
      },
      { "name": "git/get_diff",
        "description": "Get full working tree diff (HEAD vs working tree)",
        "inputSchema": {
          "type": "object",
          "properties": {
            "path": { "type": "string", "description": "Path to a file or directory in the repo (repo root is auto-detected)" }
          },
          "required": ["path"]
        }
      }
    ]
    sendJsonRpcResponse(p, reqId, %*{"tools": tools})

  of "git/get_file_diff":
    let filePath = params{"path"}.getStr()
    let repoRoot = gitcmd.getRepoRoot(filePath)
    if repoRoot.len == 0:
      sendJsonRpcError(p, reqId, -32000, "Not a git repository: " & filePath)
    else:
      let relPath = relativePath(filePath, repoRoot)
      let staged = gitcmd.getFileDiff(repoRoot, relPath, staged = true)
      let unstaged = gitcmd.getFileDiff(repoRoot, relPath, staged = false)
      var result = newJObject()
      if staged.len > 0: result["staged"] = %staged
      if unstaged.len > 0: result["unstaged"] = %unstaged
      if result.len == 0:
        result["unstaged"] = %""  # No changes
      sendJsonRpcResponse(p, reqId, result)

  of "git/get_diff":
    let filePath = params{"path"}.getStr()
    let repoRoot = gitcmd.getRepoRoot(filePath)
    if repoRoot.len == 0:
      sendJsonRpcError(p, reqId, -32000, "Not a git repository: " & filePath)
    else:
      let diff = gitcmd.getAllLocalDiff(repoRoot)
      sendJsonRpcResponse(p, reqId, %*{"diff": diff, "repoRoot": repoRoot})

  of "session/request_permission":
    if params.hasKey("options") and params["options"].kind == JArray and params["options"].len > 0:
      let outcome = t.resolvePermission(params)
      sendJsonRpcResponse(p, reqId, outcome)
    else:
      sendJsonRpcResponse(p, reqId, permissionCancelledOutcome())

  else:
    stderr.writeLine("[ai-thread] unhandled agent request: " & rpcMethod)
    sendJsonRpcError(p, reqId, -32601, "Method not found: " & rpcMethod)

# ---------------------------------------------------------------------------
#  Templates / helpers shared by init, session creation, and the main loop
# ---------------------------------------------------------------------------

const MaxLineBuffer = 1_000_000

template drainReader(chan: SPSChannel[string], buf: var string, body: untyped) =
  ## Read everything currently waiting on ``chan``, split into lines, and
  ## execute ``body`` for each complete line (``j`` is injected as the parsed
  ## JsonNode).
  var data: string
  while channel_spsc.tryReceive(chan, data):
    if data.len == 0: continue
    buf &= data
    if buf.len > MaxLineBuffer:
      # Find the last newline within the safe window so we don't split mid-line
      let lastNl = buf.rfind('\n', 0, MaxLineBuffer - 1)
      if lastNl >= 0:
        let safe = buf[0..lastNl]
        buf = buf[lastNl + 1..^1]
        var lines = safe.split('\n')
        # safe ends with '\n', so pop() yields "" which we discard
        discard lines.pop()
        for line in lines:
          if line.len == 0: continue
          try:
            let j {.inject.} = parseJson(line)
            body
          except CatchableError as e:
            stderr.writeLine("[ai-thread] parse error: " & e.msg & " | line: " & line[0..min(80, line.len-1)])
      else:
        # No newline found in first 1MB — runaway line. Log and discard head.
        stderr.writeLine("[ai-thread] WARNING: runaway line exceeds " & $MaxLineBuffer & " bytes, discarding head")
        buf = buf[MaxLineBuffer..^1]
    else:
      var lines = buf.split('\n')
      buf = lines.pop()
      for line in lines:
        if line.len == 0: continue
        try:
          let j {.inject.} = parseJson(line)
          body
        except CatchableError as e:
          stderr.writeLine("[ai-thread] parse error: " & e.msg & " | line: " & line[0..min(80, line.len-1)])

proc isTransientAcpError*(msg: string): bool =
  ## Errors ACP agents (notably OpenCode) return while their background
  ## service is still starting or briefly unavailable.
  let m = msg.toLowerAscii()
  "service failure" in m or "service unavailable" in m or
  "internal service failure" in m or "temporarily unavailable" in m or
  "connection refused" in m or "econnrefused" in m or "timeout" in m

proc parseAcpSteeringSupported*(initResult: JsonNode): bool =
  ## Whether the ACP agent advertised `_meta.steering.supported` at initialize.
  if initResult.isNil or initResult.kind != JObject:
    return false
  let meta = initResult{"_meta"}
  if meta.isNil or meta.kind != JObject:
    return false
  let steering = meta{"steering"}
  if steering.isNil or steering.kind != JObject:
    return false
  result = steering{"supported"}.getBool(false)

proc appendConfigOptionEntries(items: JsonNode, options: var seq[AcpModelOption]) =
  if items.isNil or items.kind != JArray:
    return
  for entry in items:
    if entry.isNil or entry.kind != JObject:
      continue
    if entry.hasKey("options") and entry["options"].kind == JArray:
      appendConfigOptionEntries(entry["options"], options)
      continue
    let value = entry{"value"}.getStr("")
    if value.len == 0:
      continue
    var label = entry{"name"}.getStr("")
    if label.len == 0:
      label = value
    options.add(AcpModelOption(value: value, label: label,
                               description: entry{"description"}.getStr("")))

proc parseAcpConfigModels*(configOptions: JsonNode):
    tuple[found: bool, configId: string, currentValue: string, options: seq[AcpModelOption]] =
  ## Extract the model selector from ACP configOptions (Kimi, OpenCode, etc.).
  if configOptions.isNil or configOptions.kind != JArray:
    return
  for opt in configOptions:
    if opt.isNil or opt.kind != JObject:
      continue
    let category = opt{"category"}.getStr("")
    let id = opt{"id"}.getStr("")
    if category != "model" and id != "model":
      continue
    if not opt.hasKey("options"):
      continue
    result.configId = if id.len > 0: id else: "model"
    result.currentValue = opt{"currentValue"}.getStr("")
    appendConfigOptionEntries(opt["options"], result.options)
    result.found = result.options.len > 0
    return

proc parseAcpSessionModels*(modelsNode: JsonNode):
    tuple[found: bool, currentValue: string, options: seq[AcpModelOption]] =
  ## Extract available models from the ACP session/new `models` block (e.g. Gemini).
  if modelsNode.isNil or modelsNode.kind != JObject:
    return
  result.currentValue = modelsNode{"currentModelId"}.getStr("")
  let available = modelsNode{"availableModels"}
  if available.isNil or available.kind != JArray:
    return
  for item in available:
    if item.isNil or item.kind != JObject:
      continue
    let value = item{"modelId"}.getStr("")
    if value.len == 0:
      continue
    var label = item{"name"}.getStr("")
    if label.len == 0:
      label = value
    result.options.add(AcpModelOption(value: value, label: label,
                                      description: item{"description"}.getStr("")))
  result.found = result.options.len > 0

proc parseAcpImageCapSupported*(initResult: JsonNode): bool =
  ## ACP v1 InitializeResponse carries `agentCapabilities` (older drafts used
  ## `capabilities`); check spec field first and keep fallback for compatibility.
  if initResult == nil or initResult.kind != JObject: return false
  var caps: JsonNode = nil
  if initResult.hasKey("agentCapabilities"): caps = initResult["agentCapabilities"]
  elif initResult.hasKey("capabilities"): caps = initResult["capabilities"]
  if caps.isNil or caps.kind != JObject or not caps.hasKey("promptCapabilities"): return false
  let pc = caps["promptCapabilities"]
  if pc.kind != JObject or not pc.hasKey("image"): return false
  result = pc["image"].getBool(false)

proc buildAcpPromptBlocks*(text: string, images: seq[AcpImagePart],
                           allowImage: bool): JsonNode {.gcsafe.} =
  result = newJArray()
  result.add(%*{"type": "text", "text": text})
  if allowImage:
    for img in images:
      if img.data.len > 0:
        result.add(%*{"type": "image", "data": img.data, "mimeType": img.mimeType})

proc textWithImageFallback*(text: string, imagePaths: seq[string]): string {.gcsafe.} =
  result = text
  if imagePaths.len == 0:
    return
  if result.len == 0:
    result = "Please look at and analyze the attached image(s)."
  result.add("\n\n[User attached image file(s) saved locally; please view them:]")
  for p in imagePaths:
    result.add("\n- " & p)

proc createAcpSession(p: Process; readerChan: SPSChannel[string];
                      lineBuffer: var string; nextId: var int;
                      workspaceRoot: string; maxAttempts = 4):
                     tuple[sessionId, error: string, payload: JsonNode] =
  ## Request a new ACP session, retrying transient service failures with
  ## backoff. Returns either a sessionId or the last error message, plus the
  ## raw session/new result payload (which may carry models/configOptions).
  var attempts = 0
  while attempts < maxAttempts:
    inc attempts
    let reqId = nextId
    nextId = sendJsonRpc(p, nextId, "session/new",
      %*{"cwd": workspaceRoot, "mcpServers": []})
    var done = false
    var retry = false
    while not done and not retry:
      drainReader(readerChan, lineBuffer):
        if j.hasKey("id") and j["id"].kind == JInt and
           j["id"].getInt() == reqId:
          if j.hasKey("result") and j["result"].hasKey("sessionId"):
            result.sessionId = j["result"]["sessionId"].getStr()
            result.payload = j["result"]
            done = true
          elif j.hasKey("error"):
            let errMsg = j["error"]["message"].getStr()
            if isTransientAcpError(errMsg) and attempts < maxAttempts:
              stderr.writeLine("[ai-thread] session/new attempt " & $attempts &
                " failed (" & errMsg & "); retrying")
              retry = true
            else:
              result.error = errMsg
              return
      if done:
        break
      if retry:
        break
      if peekExitCode(p) != -1:
        result.error = "agent process exited during session creation"
        return
      sleep(1)
    if done:
      return
    if retry:
      sleep(250 * attempts)
  if result.error.len == 0:
    result.error = "ACP session creation failed after " & $attempts & " attempts"

proc acpContentText(node: JsonNode): string =
  ## ACP content can be a plain string or a ContentBlock object
  ## ({"type":"text","text":"..."}); support both shapes.
  if node.kind == JString:
    return node.getStr()
  if node.kind == JObject:
    for key in ["text", "content", "message"]:
      if node.hasKey(key) and node[key].kind == JString:
        return node[key].getStr()
  if node.kind == JArray:
    for item in node:
      result.add acpContentText(item)

proc acpToolOutputText*(node: JsonNode): string =
  ## Extract readable text from ACP ToolCallContent[] ({type:"content", content:...},
  ## {type:"diff", path, oldText, newText}, or plain text/string). Capped to keep
  ## per-turn message traffic bounded.
  if node.isNil: return ""
  case node.kind
  of JString:
    result = node.getStr()
  of JObject:
    if node.hasKey("text") and node["text"].kind == JString:
      result = node["text"].getStr()
    elif node.hasKey("path"):
      result = node{"path"}.getStr("")
      if node.hasKey("newText"):
        let nt = node{"newText"}.getStr("")
        if nt.len > 0: result &= (if result.len > 0: "\n" else: "") & nt
    elif node.hasKey("content"):
      result = acpToolOutputText(node["content"])
    else:
      for key in ["message"]:
        if node.hasKey(key) and node[key].kind == JString:
          return node[key].getStr()
  of JArray:
    for item in node:
      let s = acpToolOutputText(item)
      if s.len > 0:
        if result.len > 0: result.add('\n')
        result.add(s)
        if result.len >= 8000:
          result = result.substr(0, 8000)
          return
  else:
    discard

proc parseAcpModeState*(modes: JsonNode):
    tuple[found: bool, currentModeId: string, options: seq[AcpModeOption]] =
  if modes.isNil or modes.kind != JObject: return
  result.currentModeId = modes{"currentModeId"}.getStr("")
  let avail = modes{"availableModes"}
  if avail.isNil or avail.kind != JArray: return
  for m in avail:
    let mid = m{"id"}.getStr("")
    if mid.len == 0: continue
    var label = m{"name"}.getStr("")
    if label.len == 0: label = mid
    result.options.add(AcpModeOption(id: mid, label: label,
      description: m{"description"}.getStr("")))
  result.found = result.options.len > 0

proc formatTokenCount(n: int): string =
  if n >= 1_000_000: result = $(float(n) / 1_000_000.0).formatFloat(ffDecimal, 1) & "M"
  elif n >= 1_000: result = $(float(n) / 1_000.0).formatFloat(ffDecimal, 1) & "k"
  else: result = $n

proc formatAcpUsage*(used, size: int, costAmount = 0.0, currency = ""): string =
  var parts: seq[string] = @[]
  if size > 0:
    let pct = min(100, max(0, int(used * 100 div max(1, size))))
    parts.add("上下文 " & formatTokenCount(used) & " / " & formatTokenCount(size) & " (" & $pct & "%)")
  elif used > 0:
    parts.add("已用 token " & formatTokenCount(used))
  if costAmount > 0:
    let cur = if currency.len == 0: "USD" else: currency
    parts.add(if cur == "USD": "$" & $costAmount.formatFloat(ffDecimal, 3) else: $costAmount.formatFloat(ffDecimal, 2) & " " & cur)
  result = parts.join(" · ")

proc parseAcpSessionUpdate*(update: JsonNode, cancelled: bool): seq[AIMessage] =
  ## Pure translation of an ACP session/update payload into AIMessage events.
  if update.isNil or update.kind != JObject:
    return @[]
  result = @[]
  let updateType = update{"sessionUpdate"}.getStr("")
  case updateType
  of "agent_message_chunk":
    if not cancelled and update.hasKey("content"):
      let text = acpContentText(update["content"])
      if text.len > 0:
        result.add(AIMessage(kind: amkResponseChunk, text: text))
  of "agent_thought_chunk":
    if not cancelled and update.hasKey("content"):
      let text = acpContentText(update["content"])
      if text.len > 0:
        result.add(AIMessage(kind: amkThinking, text: text))
  of "tool_call", "tool_call_start":
    let tid = update{"toolCallId"}.getStr(update{"id"}.getStr(""))
    let title = update{"title"}.getStr(update{"name"}.getStr(""))
    result.add(AIMessage(kind: amkToolCall, toolCallId: tid, toolTitle: title,
      toolKind: update{"kind"}.getStr(""), toolStatus: update{"status"}.getStr("pending"),
      toolOutput: acpToolOutputText(update{"content"})))
  of "tool_call_update", "tool_call_progress":
    result.add(AIMessage(kind: amkToolCall, toolCallId: update{"toolCallId"}.getStr(update{"id"}.getStr("")),
      toolTitle: update{"title"}.getStr(""),
      toolKind: update{"kind"}.getStr(""),
      toolStatus: update{"status"}.getStr(""),
      toolOutput: acpToolOutputText(update{"content"})))
  of "plan":
    var entries = newJArray()
    if update.hasKey("entries") and update["entries"].kind == JArray:
      for e in update["entries"]:
        entries.add(%*{
          "content": e{"content"}.getStr(""),
          "status": e{"status"}.getStr("pending")
        })
    if entries.len > 0:
      result.add(AIMessage(kind: amkPlan, text: $entries))
  of "config_option_update":
    if update.hasKey("configOptions"):
      let parsed = parseAcpConfigModels(update["configOptions"])
      if parsed.found:
        result.add(AIMessage(kind: amkModelsChanged,
          modelOptions: parsed.options, text: parsed.currentValue,
          configId: parsed.configId))
  of "current_model_update":
    let modelId = update{"modelId"}.getStr("")
    if modelId.len > 0:
      result.add(AIMessage(kind: amkModelChanged, text: modelId))
  of "current_mode_update":
    let modeId = update{"currentModeId"}.getStr("")
    if modeId.len > 0:
      result.add(AIMessage(kind: amkModeChanged, text: modeId))
  of "available_commands_update":
    var cmds = newJArray()
    if update.hasKey("availableCommands") and update["availableCommands"].kind == JArray:
      for c in update["availableCommands"]:
        let nm = c{"name"}.getStr("")
        if nm.len == 0: continue
        cmds.add(%*{"name": nm, "description": c{"description"}.getStr("")})
    result.add(AIMessage(kind: amkCommandsChanged, text: $cmds))
  of "usage_update":
    let used = update{"used"}.getInt(0)
    let size = update{"size"}.getInt(0)
    var cost = 0.0
    var cur = ""
    if update.hasKey("cost") and update["cost"].kind == JObject:
      cost = update["cost"]{"amount"}.getFloat(0.0)
      cur = update["cost"]{"currency"}.getStr("")
    let label = formatAcpUsage(used, size, cost, cur)
    if label.len > 0:
      result.add(AIMessage(kind: amkUsageUpdate, text: label))
  else:
    discard

proc handleAgentJson(t: AIThread, p: Process, j: JsonNode,
                     sessionId: var string, sessionDone: var bool,
                     pendingTurnId: var int, cancelled: bool) =
  ## Dispatch JSON-RPC messages that arrive during the main conversation loop.
  if j.hasKey("result") and j.hasKey("id"):
    if not sessionDone and j["result"].hasKey("sessionId"):
      sessionId = j["result"]["sessionId"].getStr()
      sessionDone = true
    elif j["id"].getInt() == pendingTurnId:
      pendingTurnId = -1
      if not cancelled:
        let stopReason = j["result"]{"stopReason"}.getStr("")
        if stopReason in ["max_tokens", "max_turn_requests", "refusal"]:
          t.sendResponse(AIMessage(kind: amkThinking, text: "\n[Turn stopped: " & stopReason & "]\n"))
        t.sendResponse(AIMessage(kind: amkResponseDone))
  elif j.hasKey("error") and j.hasKey("id"):
    if j["id"].getInt() == pendingTurnId:
      pendingTurnId = -1
      if not cancelled:
        t.sendResponse(AIMessage(kind: amkTurnError, error: j["error"]["message"].getStr()))
  elif j.hasKey("method") and j.hasKey("id"):
    t.handleAgentRequest(p, j)
  elif j.hasKey("method") and not j.hasKey("id"):
    let rpcMethod = j["method"].getStr()
    if rpcMethod == "session/update":
      for m in parseAcpSessionUpdate(j["params"]["update"], cancelled):
        t.sendResponse(m)

proc cancelAndDrainTurn(t: AIThread, p: Process,
                        readerChan: SPSChannel[string],
                        lineBuffer: var string,
                        sessionId: var string,
                        sessionDone: var bool,
                        pendingTurnId: var int,
                        cancelled: var bool) =
  ## Cancel the active prompt and wait until its session/prompt request resolves.
  ## ACP agents (notably OpenCode) reject a new prompt until the cancelled turn
  ## has terminated. Reads through `lineBuffer` so partial JSON lines and agent
  ## requests are never discarded mid-frame.
  if t.terminals.len > 0:
    closeAcpTerminals(t, killRunning = true)
  if pendingTurnId < 0 or sessionId.len == 0:
    pendingTurnId = -1
    cancelled = false
    return
  let oldTurnId = pendingTurnId
  sendJsonRpcNotification(p, "session/cancel", %*{"sessionId": sessionId})
  var done = false
  var waitedMs = 0
  const CancelTimeoutMs = 5000
  while not done and waitedMs < CancelTimeoutMs:
    drainReader(readerChan, lineBuffer):
      if j.hasKey("id") and j["id"].kind == JInt and j["id"].getInt() == oldTurnId and
         (j.hasKey("result") or j.hasKey("error")):
        done = true
      elif j.hasKey("method") and j.hasKey("id"):
        if j["method"].getStr() == "session/request_permission":
          # Never auto-approve new tool executions while cancelling the turn.
          sendJsonRpcResponse(p, j["id"].getInt(),
            %*{"outcome": {"outcome": "cancelled"}})
        else:
          t.handleAgentRequest(p, j)
      elif j.hasKey("method") and j["method"].getStr() == "session/update":
        # Late chunks from the cancelled turn are dropped so they cannot bleed
        # into the next turn; forward non-stream model/config updates.
        let update = j["params"]{"update"}
        let updateType = if update != nil and update.kind == JObject:
            update{"sessionUpdate"}.getStr("")
          else: ""
        if updateType == "config_option_update" or updateType == "current_model_update":
          handleAgentJson(t, p, j, sessionId, sessionDone, pendingTurnId, cancelled)
      elif j.hasKey("id"):
        handleAgentJson(t, p, j, sessionId, sessionDone, pendingTurnId, cancelled)
    if done:
      break
    if t.shuttingDown.load(moAcquire) or peekExitCode(p) != -1:
      break
    sleep(5)
    waitedMs += 5
  pendingTurnId = -1
  cancelled = false

proc emitModelsFromSessionResult(t: AIThread, payload: JsonNode): string =
  ## Publish ACP model state carried by a session/new result. Returns the
  ## reported current model value (or "" when the agent exposes no model list).
  if payload.isNil or payload.kind != JObject:
    return ""
  if payload.hasKey("configOptions"):
    let parsed = parseAcpConfigModels(payload["configOptions"])
    if parsed.found:
      t.sendResponse(AIMessage(kind: amkModelsChanged, modelOptions: parsed.options,
                               text: parsed.currentValue, configId: parsed.configId))
      return parsed.currentValue
  if payload.hasKey("models"):
    let parsed = parseAcpSessionModels(payload["models"])
    if parsed.found:
      t.sendResponse(AIMessage(kind: amkModelsChanged, modelOptions: parsed.options,
                               text: parsed.currentValue, configId: ""))
      return parsed.currentValue
  return ""

proc emitModesFromSessionResult(t: AIThread, payload: JsonNode) =
  if payload.isNil or payload.kind != JObject: return
  if payload.hasKey("modes"):
    let parsed = parseAcpModeState(payload["modes"])
    if parsed.found:
      t.sendResponse(AIMessage(kind: amkModesChanged,
        modeOptions: parsed.options, text: parsed.currentModeId))

proc callAcpRpc(t: AIThread, p: Process, readerChan: SPSChannel[string],
                lineBuffer: var string, nextId: var int,
                sessionId: var string, sessionDone: var bool,
                pendingTurnId: var int, cancelled: bool,
                rpcMethod: string, params: JsonNode, timeoutSec = 15.0):
               tuple[result: JsonNode, error: string] =
  ## Send a JSON-RPC request and pump incoming traffic until its response arrives,
  ## so streaming chunks or permission requests are not dropped while waiting.
  let reqId = nextId
  nextId = sendJsonRpc(p, nextId, rpcMethod, params)
  var done = false
  var rpcResult: JsonNode = nil
  var rpcError = ""
  let deadline = epochTime() + timeoutSec
  while not done and epochTime() < deadline:
    drainReader(readerChan, lineBuffer):
      if j.hasKey("id") and j["id"].kind == JInt and j["id"].getInt() == reqId:
        if j.hasKey("result"):
          rpcResult = j["result"]
          done = true
        elif j.hasKey("error"):
          rpcError = j["error"]{"message"}.getStr("RPC error")
          done = true
      else:
        handleAgentJson(t, p, j, sessionId, sessionDone, pendingTurnId, cancelled)
    if done:
      break
    if t.shuttingDown.load(moAcquire):
      return (nil, "agent shutting down")
    if peekExitCode(p) != -1:
      return (nil, "agent process exited")
    sleep(5)
  if not done:
    return (nil, rpcMethod & " timed out")
  if rpcError.len > 0:
    return (nil, rpcError)
  return (rpcResult, "")

proc applyAcpModelSelection(t: AIThread, p: Process, readerChan: SPSChannel[string],
                            lineBuffer: var string, nextId: var int,
                            sessionId: var string, sessionDone: var bool,
                            pendingTurnId: var int, cancelled: bool,
                            value, configId: string): tuple[ok: bool, error: string] =
  if sessionId.len == 0:
    return (false, "no active ACP session")
  var res: tuple[result: JsonNode, error: string]
  if configId.len > 0:
    res = callAcpRpc(t, p, readerChan, lineBuffer, nextId, sessionId, sessionDone,
      pendingTurnId, cancelled, "session/set_config_option",
      %*{"sessionId": sessionId, "configId": configId, "value": value})
  else:
    res = callAcpRpc(t, p, readerChan, lineBuffer, nextId, sessionId, sessionDone,
      pendingTurnId, cancelled, "session/set_model",
      %*{"sessionId": sessionId, "modelId": value})
  if res.error.len > 0:
    return (false, res.error)
  if res.result != nil and res.result.kind == JObject and res.result.hasKey("configOptions"):
    let parsed = parseAcpConfigModels(res.result["configOptions"])
    if parsed.found:
      t.sendResponse(AIMessage(kind: amkModelsChanged, modelOptions: parsed.options,
                               text: parsed.currentValue, configId: parsed.configId))
      return (true, "")
  t.sendResponse(AIMessage(kind: amkModelChanged, text: value))
  return (true, "")

# ---------------------------------------------------------------------------
#  Main thread procedure
# ---------------------------------------------------------------------------

proc defaultAgentSearchDirs*(): seq[string] =
  ## Directories where agent CLIs commonly live but GUI-launched apps often do
  ## not have in PATH (Finder-launched macOS apps get a minimal PATH).
  let home = getHomeDir()
  result = @[
    home / ".local" / "bin",
    home / ".kimi-code" / "bin",
    home / ".volta" / "bin",
    home / ".opencode" / "bin",
    home / ".bun" / "bin",
    home / "Library" / "pnpm",
    home / ".npm-global" / "bin",
    "/opt/homebrew/bin",
    "/usr/local/bin"
  ]
  let appData = getEnv("APPDATA")
  if appData.len > 0:
    result.add appData / "npm"
    result.add home / ".bun" / "bin"

proc findOnPathRaw(command: string): string =
  ## Search PATH without resolving symlinks. `findExe` resolves a Volta shim
  ## such as `~/.volta/bin/gemini` to `volta-shim`, and invoking that target
  ## directly fails ("volta-shim should not be called directly").
  when defined(windows):
    var names = @[command]
    if splitFile(command).ext.len == 0:
      for ext in getEnv("PATHEXT").split(';'):
        if ext.len > 0:
          names.add command & ext
    for dir in getEnv("PATH").split(PathSep):
      let d = dir.strip(chars = {'"'})
      if d.len == 0: continue
      for name in names:
        let candidate = d / name
        if fileExists(candidate):
          return candidate
  else:
    for dir in getEnv("PATH").split(PathSep):
      if dir.len == 0: continue
      let candidate = dir / command
      if fileExists(candidate):
        return candidate
  ""

proc resolveAgentBinary*(command: string; searchDirs: seq[string] = @[];
                         envOverride = ""): string =
  ## Locate an agent executable. Checks an optional environment override, the
  ## PATH (preserving symlink names), and then the common per-tool install
  ## directories.
  if command.len == 0:
    return ""
  if envOverride.len > 0:
    let override = getEnv(envOverride).strip()
    if override.len > 0 and fileExists(override):
      return override
  let exeName = if command.endsWith(ExeExt): command else: command & ExeExt
  if command.contains(DirSep) or command.contains(AltSep) or command.isAbsolute:
    return (if fileExists(command): command else: "")
  let rawPath = findOnPathRaw(command)
  if rawPath.len > 0:
    return rawPath
  let onPath = findExe(command)
  if onPath.len > 0:
    return onPath
  let dirs = if searchDirs.len > 0: searchDirs else: defaultAgentSearchDirs()
  for dir in dirs:
    let candidate = dir / exeName
    if fileExists(candidate):
      return candidate
  ""

proc requireAgentBinary(command, envOverride, installHint: string): tuple[cmd, error: string] =
  let found = resolveAgentBinary(command, envOverride = envOverride)
  if found.len > 0:
    return (found, "")
  ("", command & " not found. " & installHint)

proc parseCommandLine(command: string): seq[string] =
  if command.strip().len == 0:
    return @[]
  try:
    result = parseCmdLine(command)
  except ValueError:
    result = command.splitWhitespace()

proc buildAICommand*(config: AppConfig): tuple[cmd: string, args: seq[string], error: string] =
  ## Build the ACP-compatible command for the configured AI provider.
  ## Falls back to config.aiCommand for unknown providers or custom setups.
  let provider = config.aiAgent.toLowerAscii()

  case provider
  of "", "kimi":
    let bin = requireAgentBinary("kimi", "KIMI_BIN",
      "Install Kimi Code CLI and ensure `kimi` is in PATH or ~/.kimi-code/bin.")
    if bin.error.len > 0:
      return ("", @[], bin.error)
    result.args = @["acp"]
    if config.aiModel.len > 0:
      result.args = @["--model", config.aiModel, "acp"]
    result.cmd = bin.cmd
  of "claude":
    # Requires the claude-code-acp bridge (e.g. npm install -g @anthropic-ai/claude-code-acp)
    let bin = requireAgentBinary("claude-code-acp", "CLAUDE_CODE_ACP_BIN",
      "Install the Claude ACP bridge with: npm install -g @anthropic-ai/claude-code-acp")
    if bin.error.len > 0:
      return ("", @[], bin.error)
    result.cmd = bin.cmd
    result.args = @[]
  of "opencode":
    let localBin = resolveAgentBinary("opencode", envOverride = "OPENCODE_BIN")
    if localBin.len > 0:
      result.cmd = localBin
      result.args = @["acp"]
    else:
      # Fallback for machines without the OpenCode CLI installed.
      let npxBin = resolveAgentBinary("npx", envOverride = "NPX_BIN")
      if npxBin.len == 0:
        return ("", @[],
          "OpenCode CLI and npx were not found. Install OpenCode or add " &
          "`opencode` to PATH.")
      result.cmd = npxBin
      result.args = @["-y", "opencode-ai", "acp"]
  of "gemini":
    # Requires the Gemini CLI with ACP support (e.g. gemini --acp)
    let bin = requireAgentBinary("gemini", "GEMINI_BIN",
      "Install Gemini CLI with ACP support and ensure `gemini` is in PATH.")
    if bin.error.len > 0:
      return ("", @[], bin.error)
    result.cmd = bin.cmd
    result.args = @["--acp"]
  of "codex":
    # Requires the OpenAI Codex CLI with ACP support (e.g. codex acp)
    let bin = requireAgentBinary("codex", "CODEX_BIN",
      "Install Codex CLI with ACP support and ensure `codex` is in PATH.")
    if bin.error.len > 0:
      return ("", @[], bin.error)
    result.cmd = bin.cmd
    result.args = @["acp"]
  of "cursor":
    # Requires the Cursor CLI/agent with ACP support (e.g. cursor-agent acp)
    let bin = requireAgentBinary("cursor-agent", "CURSOR_AGENT_BIN",
      "Install Cursor CLI (cursor-agent) and ensure it is in PATH.")
    if bin.error.len > 0:
      return ("", @[], bin.error)
    result.cmd = bin.cmd
    result.args = @["acp"]
  of "custom":
    if config.aiCommand.len == 0:
      return ("", @[], "Custom AI provider requires aiCommand")
    let parts = parseCommandLine(config.aiCommand)
    if parts.len == 0:
      return ("", @[], "Custom AI provider aiCommand is empty")
    let resolved = resolveAgentBinary(parts[0])
    result.cmd = if resolved.len > 0: resolved else: parts[0]
    result.args = if parts.len > 1: parts[1..^1] else: @[]
  else:
    if isHttpAgent(provider):
      return ("", @[], provider.capitalizeAscii() & " is a built-in HTTP provider; set aiBaseUrl and aiApiKey")
    if config.aiCommand.len > 0:
      let parts = parseCommandLine(config.aiCommand)
      if parts.len == 0:
        return ("", @[], "aiCommand is empty")
      let resolved = resolveAgentBinary(parts[0])
      result.cmd = if resolved.len > 0: resolved else: parts[0]
      result.args = if parts.len > 1: parts[1..^1] else: @[]
    else:
      return ("", @[], "Unsupported AI provider: " & config.aiAgent & "; set aiCommand or choose a built-in provider")

proc shutdownAIProcess(p: Process, readerChan: var SPSChannel[string],
                       readerThread: var Thread[ReaderThreadArgs]) =
  try:
    sendJsonRpcNotification(p, "session/close", newJObject())
  except CatchableError:
    discard
  var waited = 0
  while waited < 300:
    if peekExitCode(p) != -1:
      break
    sleep(1)
    inc waited
  try:
    if peekExitCode(p) == -1:
      p.terminate()
    p.close()
  except CatchableError:
    discard
  readerChan.close()
  joinThread(readerThread)

# ---------------------------------------------------------------------------
#  Direct file-operation execution (built-in HTTP agent)
# ---------------------------------------------------------------------------
# The built-in HTTP agent has no tool-use / function-calling capability, so it
# cannot mutate the filesystem through the LLM. Instead we detect clear
# imperative file-operation commands with deterministic pattern matching and
# execute them directly — the same "agentic" pattern used for git auto-commit.
# This is intentionally NOT an LLM classifier: destructive operations must be
# triggered deterministically to avoid false-positive data loss.

type
  FileOpKind* = enum
    fokNone
    fokDelete
    fokCreate
    fokMove

  FileOpIntent* = object
    kind*: FileOpKind
    path*: string       # target path (delete / create / move source)
    destPath*: string   # destination (move only)

proc stripLeadingArticleAndQualifiers(s: string): string =
  ## Strip leading articles ("the", "a", "an") always.
  ## Strip trailing type qualifiers ("directory", "folder", "file", "dir")
  ## only when the remaining text contains a path separator — "remove the
  ## docs/superpowers directory" → "docs/superpowers" but "remove the config
  ## file" is left alone to fail isPathLike, avoiding false positives.
  result = s.strip()
  for art in ["the ", "a ", "an "]:
    if result.toLowerAscii().startsWith(art):
      result = result[art.len..^1].strip()
      break
  for qual in [" directory", " folder", " file", " dir"]:
    let hasSep = result.contains('/') or result.contains('\\')
    if not hasSep: break
    if result.toLowerAscii().endsWith(qual):
      result = result[0..<(result.len - qual.len)].strip()
      break

proc unquote(s: string): string =
  ## Strip surrounding double or single quotes.
  result = s.strip()
  if result.len >= 2:
    if (result[0] == '"' and result[^1] == '"') or
       (result[0] == '\'' and result[^1] == '\''):
      result = result[1..^2]

proc isPathLike(s: string): bool =
  ## Heuristic: the string looks like a file/directory path rather than
  ## conversational text. Requires at least one of: path separator, file
  ## extension, quoted text was handled before this check.
  ## Multi-word results without path separators are rejected as ambiguous.
  if s.len == 0: return false
  if s.contains('/') or s.contains('\\'): return true
  let lower = s.toLowerAscii()
  if lower.contains(' ') or lower.contains('\t'): return false
  if s.contains('.'): return true
  for common in ["it", "me", "us", "all", "that", "this", "them", "what",
                  "which", "where", "when", "how", "why", "who", "any",
                  "some", "more", "less", "only", "just", "now", "then",
                  "here", "there", "back", "out", "in", "on", "at", "up"]:
    if lower == common: return false
  return true

proc detectFileOp*(prompt: string): FileOpIntent =
  ## Detect a clear imperative file-operation command via pattern matching.
  ## Returns fokNone if the prompt is not a direct file command.
  result = FileOpIntent(kind: fokNone)
  let p = prompt.strip()
  if p.len == 0: return
  let lower = p.toLowerAscii()

  # --- Delete / remove ---
  for verb in ["remove ", "delete ", "rm ", "del "]:
    if lower.startsWith(verb):
      let rest = stripLeadingArticleAndQualifiers(p[verb.len..^1])
      let wasQuoted = rest.strip().len >= 2 and
        ((rest.strip()[0] == '"' and rest.strip()[^1] == '"') or
         (rest.strip()[0] == '\'' and rest.strip()[^1] == '\''))
      let pathStr = unquote(rest)
      if pathStr.len > 0 and (wasQuoted or isPathLike(pathStr)):
        return FileOpIntent(kind: fokDelete, path: pathStr)
      return FileOpIntent(kind: fokNone)

  # --- Create file ---
  for verb in ["create file ", "make file ", "new file ", "touch "]:
    if lower.startsWith(verb):
      let pathStr = unquote(stripLeadingArticleAndQualifiers(p[verb.len..^1]))
      if pathStr.len > 0 and isPathLike(pathStr):
        return FileOpIntent(kind: fokCreate, path: pathStr)
      return FileOpIntent(kind: fokNone)

  # --- Move / rename ---
  for verb in ["move ", "rename ", "mv "]:
    if lower.startsWith(verb):
      let rest = p[verb.len..^1]
      let toIdx = rest.toLowerAscii().find(" to ")
      if toIdx > 0:
        let src = unquote(stripLeadingArticleAndQualifiers(rest[0..<toIdx]))
        let dst = unquote(stripLeadingArticleAndQualifiers(rest[toIdx+4..^1]))
        if src.len > 0 and dst.len > 0 and isPathLike(src) and isPathLike(dst):
          return FileOpIntent(kind: fokMove, path: src, destPath: dst)
      return FileOpIntent(kind: fokNone)

proc executeFileOp*(t: AIThread, intent: FileOpIntent): tuple[ok: bool, msg: string, paths: seq[string]] =
  ## Execute a file operation with workspace containment validation.
  result = (false, "", @[])
  if intent.kind == fokNone: return
  let absPath = if intent.path.isAbsolute: intent.path else: t.workspaceRoot / intent.path
  case intent.kind
  of fokDelete:
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return (false, "Refused: '" & intent.path & "' is outside the workspace.", @[])
    if sameFile(absPath, t.workspaceRoot) or absPath == t.workspaceRoot:
      return (false, "Refused: cannot delete the workspace root.", @[])
    if dirExists(absPath):
      try:
        removeDir(absPath)
        return (true, "Deleted directory: " & intent.path, @[absPath])
      except CatchableError as e:
        return (false, "Failed to delete directory: " & e.msg, @[])
    elif fileExists(absPath):
      try:
        removeFile(absPath)
        return (true, "Deleted file: " & intent.path, @[absPath])
      except CatchableError as e:
        return (false, "Failed to delete file: " & e.msg, @[])
    else:
      return (false, "Path not found: " & intent.path, @[])
  of fokCreate:
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return (false, "Refused: '" & intent.path & "' is outside the workspace.", @[])
    if fileExists(absPath) or dirExists(absPath):
      return (false, "Already exists: " & intent.path, @[])
    try:
      let parent = absPath.parentDir()
      if parent.len > 0 and not dirExists(parent): createDir(parent)
      writeFile(absPath, "")
      return (true, "Created file: " & intent.path, @[absPath])
    except CatchableError as e:
      return (false, "Failed to create file: " & e.msg, @[])
  of fokMove:
    let absDst = if intent.destPath.isAbsolute: intent.destPath else: t.workspaceRoot / intent.destPath
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return (false, "Refused: source '" & intent.path & "' is outside the workspace.", @[])
    if not isPathInsideWorkspace(absDst, t.workspaceRoot):
      return (false, "Refused: destination '" & intent.destPath & "' is outside the workspace.", @[])
    if not fileExists(absPath) and not dirExists(absPath):
      return (false, "Source not found: " & intent.path, @[])
    if fileExists(absDst) or dirExists(absDst):
      return (false, "Destination already exists: " & intent.destPath, @[])
    try:
      let parent = absDst.parentDir()
      if parent.len > 0 and not dirExists(parent): createDir(parent)
      moveFile(absPath, absDst)
      return (true, "Moved " & intent.path & " to " & intent.destPath, @[absPath, absDst])
    except CatchableError:
      try:
        copyFile(absPath, absDst)
        removeFile(absPath)
        return (true, "Moved (copy) " & intent.path & " to " & intent.destPath, @[absPath, absDst])
      except CatchableError as e:
        return (false, "Failed to move: " & e.msg, @[])
  of fokNone:
    discard

# ---------------------------------------------------------------------------
#  Agentic tool loop (built-in HTTP agent)
# ---------------------------------------------------------------------------
# Unlike the deterministic file-op shortcut above, this path gives the LLM real
# function-calling: it can read/list/write/edit files through workspace-sandboxed
# tools and iterate until it produces a final answer. All file access reuses the
# same containment checks (`resolveWorkspacePath` / `isPathInsideWorkspace`) and
# size cap (`MaxFileWriteSize`) as the ACP agent handlers.

const MaxToolResultChars = 60_000  ## Cap tool output fed back to the model.

proc capToolOutput(output: string; context = "tool output"): string =
  ## Truncate tool output so it fits back into the model context. Keeps the
  ## existing truncation pattern consistent across read_file, git_diff, and
  ## search tools.
  if output.len <= MaxToolResultChars:
    return output
  return output[0..<MaxToolResultChars] & "\n... (truncated; " & context & " is " & $output.len & " bytes)"

proc summarizeToolCall(name: string, args: JsonNode): string =
  ## Short human-readable label shown in the thinking area for a tool call.
  let path = args{"path"}.getStr()
  case name
  of "read_file":
    let startLine = args{"start_line"}.getInt(0)
    let endLine = args{"end_line"}.getInt(0)
    if startLine > 0 or endLine > 0:
      "Reading " & path & " (lines " & $startLine & "-" & $endLine & ")"
    else:
      "Reading " & path
  of "list_directory": "Listing " & path
  of "create_directory": "Creating directory " & path
  of "search_text":
    if path.len > 0: "Searching for '" & args{"pattern"}.getStr() & "' in " & path
    else: "Searching for '" & args{"pattern"}.getStr() & "'"
  of "find_files":
    if path.len > 0: "Finding files matching '" & args{"pattern"}.getStr() & "' in " & path
    else: "Finding files matching '" & args{"pattern"}.getStr() & "'"
  of "write_file": "Writing " & path
  of "edit_file": "Editing " & path
  of "git_status": "Checking git status"
  of "git_diff":
    if path.len > 0: "Diffing " & path else: "Reading git diff"
  of "web_search": "Searching web for '" & args{"query"}.getStr() & "'"
  else:
    if path.len > 0: name & " " & path else: name

proc executeBuiltinTool(t: AIThread, name: string, args: JsonNode,
                        previewMode: bool = false): tuple[content: string, changed: seq[string],
                          needsPreview: bool, previewOld: string, previewNew: string, previewPath: string] =
  ## Execute one built-in tool call inside the workspace sandbox.
  ## When previewMode is true, destructive tools (write_file, edit_file) compute
  ## the result but do NOT write to disk — they set needsPreview=true and
  ## populate previewOld/previewNew so the caller can show a diff before
  ## confirming. When previewMode is false, writes happen immediately (legacy
  ## behavior for ACP agents).
  result = ("", @[], false, "", "", "")
  let path = args{"path"}.getStr()
  case name
  of "read_file":
    if path.len == 0: return ("Error: 'path' is required.", @[], false, "", "", "")
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return ("Error: path is outside the workspace.", @[], false, "", "", "")
    if not fileExists(absPath):
      return ("Error: file not found: " & path, @[], false, "", "", "")
    try:
      var content = readFile(absPath)
      # Line-range support: extract lines start_line..end_line (1-based, inclusive).
      let startLine = args{"start_line"}.getInt(0)
      let endLine = args{"end_line"}.getInt(0)
      if startLine > 0 or endLine > 0:
        let lines = content.splitLines()
        let s = if startLine > 0: startLine.int - 1 else: 0
        let e = if endLine > 0: min(endLine.int, lines.len) else: lines.len
        if s >= lines.len:
          return ("Error: start_line " & $startLine & " exceeds file length (" & $lines.len & " lines).", @[], false, "", "", "")
        content = lines[s..<e].join("\n")
      if content.len > MaxToolResultChars:
        content = content[0..<MaxToolResultChars] &
          "\n... (truncated; file is " & $content.len & " bytes)"
      return (content, @[], false, "", "", "")
    except CatchableError as e:
      return ("Error reading file: " & e.msg, @[], false, "", "", "")

  of "list_directory":
    if path.len == 0: return ("Error: 'path' is required.", @[], false, "", "", "")
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return ("Error: path is outside the workspace.", @[], false, "", "", "")
    if not dirExists(absPath):
      return ("Error: directory not found: " & path, @[], false, "", "", "")
    try:
      var lines: seq[string]
      for kind, entryPath in walkDir(absPath):
        let nm = extractFilename(entryPath)
        case kind
        of pcDir, pcLinkToDir: lines.add(nm & "/")
        else: lines.add(nm)
      if lines.len == 0: return ("(empty directory)", @[], false, "", "", "")
      return (lines.join("\n"), @[], false, "", "", "")
    except CatchableError as e:
      return ("Error listing directory: " & e.msg, @[], false, "", "", "")

  of "create_directory":
    if path.len == 0: return ("Error: 'path' is required.", @[], false, "", "", "")
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return ("Error: path is outside the workspace.", @[], false, "", "", "")
    if dirExists(absPath):
      return ("Directory already exists: " & path, @[], false, "", "", "")
    if fileExists(absPath):
      return ("Error: a file already exists at: " & path, @[], false, "", "", "")
    try:
      createDir(absPath)
      return ("Created directory: " & path, @[absPath], false, "", "", "")
    except CatchableError as e:
      return ("Error creating directory: " & e.msg, @[], false, "", "", "")

  of "write_file":
    if path.len == 0: return ("Error: 'path' is required.", @[], false, "", "", "")
    let content = args{"content"}.getStr()
    if content.len > MaxFileWriteSize:
      return ("Error: content too large (max " & $MaxFileWriteSize & " bytes).", @[], false, "", "", "")
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return ("Error: path is outside the workspace.", @[], false, "", "", "")
    if not previewMode:
      try:
        let parent = absPath.parentDir()
        if parent.len > 0 and not dirExists(parent): createDir(parent)
        writeFile(absPath, content)
        return ("Wrote " & $content.len & " bytes to " & path, @[absPath], false, "", "", "")
      except CatchableError as e:
        return ("Error writing file: " & e.msg, @[], false, "", "", "")
    # Built-in agent path: compute preview, defer the actual write.
    var oldContent = ""
    if fileExists(absPath):
      try:
        oldContent = readFile(absPath)
      except CatchableError:
        discard
    return ("(preview)", @[], true, oldContent, content, absPath)

  of "edit_file":
    if path.len == 0: return ("Error: 'path' is required.", @[], false, "", "", "")
    let oldStr = args{"old_string"}.getStr()
    let newStr = args{"new_string"}.getStr()
    let replaceAll = args{"replace_all"}.getBool(false)
    if oldStr.len == 0:
      return ("Error: 'old_string' must not be empty.", @[], false, "", "", "")
    let absPath = resolveWorkspacePath(path, t.workspaceRoot)
    if not isPathInsideWorkspace(absPath, t.workspaceRoot):
      return ("Error: path is outside the workspace.", @[], false, "", "", "")
    if not fileExists(absPath):
      return ("Error: file not found: " & path, @[], false, "", "", "")
    try:
      let original = readFile(absPath)
      let occurrences = original.count(oldStr)
      if occurrences == 0:
        return ("Error: old_string not found in " & path &
          ". Read the file and match the text exactly.", @[], false, "", "", "")
      if occurrences > 1 and not replaceAll:
        return ("Error: old_string is not unique (" & $occurrences & " matches) in " &
          path & ". Add surrounding context or set replace_all=true.", @[], false, "", "", "")
      let updated = original.replace(oldStr, newStr)
      if updated.len > MaxFileWriteSize:
        return ("Error: resulting file too large (max " & $MaxFileWriteSize & " bytes).", @[], false, "", "", "")
      if not previewMode:
        writeFile(absPath, updated)
        let cnt = if replaceAll: occurrences else: 1
        return ("Edited " & path & " (" & $cnt & " replacement" &
          (if cnt == 1: "" else: "s") & ")", @[absPath], false, "", "", "")
      return ("(preview)", @[], true, original, updated, absPath)
    except CatchableError as e:
      return ("Error editing file: " & e.msg, @[], false, "", "", "")

  of "git_status":
    let repoRoot = gitcmd.getRepoRoot(t.workspaceRoot)
    if repoRoot.len == 0:
      return ("Error: this workspace is not a git repository.", @[], false, "", "", "")
    let branch = gitcmd.getCurrentBranch(repoRoot)
    var lines: seq[string]
    for f in gitcmd.parseGitStatus(repoRoot):
      var parts: seq[string]
      if f.stagedStatus != gfsUnmodified: parts.add("staged")
      if f.workingStatus != gfsUnmodified:
        if f.workingStatus == gfsUntracked: parts.add("new")
        else: parts.add("unstaged")
      if parts.len > 0:
        lines.add("- " & f.path & " (" & parts.join(", ") & ")")
    var outp = "Branch: " & branch & "\n"
    if lines.len == 0: outp.add("No local changes.")
    else: outp.add("Changed files:\n" & lines.join("\n"))
    return (outp, @[], false, "", "", "")

  of "git_diff":
    let repoRoot = gitcmd.getRepoRoot(t.workspaceRoot)
    if repoRoot.len == 0:
      return ("Error: this workspace is not a git repository.", @[], false, "", "", "")
    var diff: string
    if path.len > 0:
      let absPath = resolveWorkspacePath(path, t.workspaceRoot)
      let relPath = relativePath(absPath, repoRoot)
      let staged = gitcmd.getFileDiff(repoRoot, relPath, staged = true)
      let unstaged = gitcmd.getFileDiff(repoRoot, relPath, staged = false)
      diff = staged
      if staged.len > 0 and unstaged.len > 0: diff.add("\n")
      diff.add(unstaged)
    else:
      diff = gitcmd.getAllLocalDiff(repoRoot)
    if diff.strip().len == 0:
      return ("(no local changes)", @[], false, "", "", "")
    if diff.len > MaxToolResultChars:
      diff = diff[0..<MaxToolResultChars] & "\n... (diff truncated)"
    return (diff, @[], false, "", "", "")

  of "search_text":
    let pattern = args{"pattern"}.getStr()
    if pattern.len == 0: return ("Error: 'pattern' is required.", @[], false, "", "", "")
    let subPath = args{"path"}.getStr()
    var searchRoot = t.workspaceRoot
    if subPath.len > 0:
      let absPath = resolveWorkspacePath(subPath, t.workspaceRoot)
      if not isPathInsideWorkspace(absPath, t.workspaceRoot):
        return ("Error: path is outside the workspace.", @[], false, "", "", "")
      searchRoot = absPath
    let caseSensitive = args{"case_sensitive"}.getBool(false)
    let isRegex = args{"is_regex"}.getBool(false)
    let cmd = buildSearchTextCmd(pattern, searchRoot, caseSensitive, isRegex)
    var output = ""
    if cmd.len > 0:
      try:
        (output, _) = execCmdEx(cmd, workingDir = searchRoot)
      except CatchableError as e:
        return ("Error running search: " & e.msg, @[], false, "", "", "")
    else:
      output = fallbackSearchText(pattern, searchRoot, caseSensitive, isRegex)
    if output.strip().len == 0:
      return ("(no matches)", @[], false, "", "", "")
    return (capToolOutput(output), @[], false, "", "", "")

  of "find_files":
    let pattern = args{"pattern"}.getStr()
    if pattern.len == 0: return ("Error: 'pattern' is required.", @[], false, "", "", "")
    let subPath = args{"path"}.getStr()
    var searchRoot = t.workspaceRoot
    if subPath.len > 0:
      let absPath = resolveWorkspacePath(subPath, t.workspaceRoot)
      if not isPathInsideWorkspace(absPath, t.workspaceRoot):
        return ("Error: path is outside the workspace.", @[], false, "", "", "")
      searchRoot = absPath
    let cmd = buildFindFilesCmd(pattern, searchRoot)
    var output = ""
    if cmd.len > 0:
      try:
        (output, _) = execCmdEx(cmd, workingDir = searchRoot)
      except CatchableError as e:
        return ("Error finding files: " & e.msg, @[], false, "", "", "")
    else:
      output = fallbackFindFiles(pattern, searchRoot)
    if output.strip().len == 0:
      return ("(no files matched)", @[], false, "", "", "")
    return (capToolOutput(output), @[], false, "", "", "")

  of "web_search":
    let query = args{"query"}.getStr()
    if query.len == 0: return ("Error: 'query' is required.", @[], false, "", "", "")
    try:
      let searchOut = webSearch(query)
      return (capToolOutput(searchOut, "web search results"), @[], false, "", "", "")
    except CatchableError as e:
      return ("Error: web search failed: " & e.msg, @[], false, "", "", "")

  else:
    return ("Error: unknown tool '" & name & "'.", @[], false, "", "", "")

proc checkCancelled(t: AIThread): bool =
  ## Non-blocking check for amkCancel or shutdown. Drains a pending cancel from
  ## reqChan and returns true if the agentic loop should stop. Keeps the same
  ## semantics as waitForEditConfirmation.
  if t.shuttingDown.load(moAcquire) or t.reqChan.isClosed:
    return true
  var msg: AIMessage
  if channel_spsc.tryReceive(t.reqChan, msg):
    case msg.kind
    of amkShutdown, amkCancel:
      return true
    of amkEditConfirm:
      # Should not arrive here; swallow to avoid confusing the main loop.
      return false
    else:
      # Other request (new message, etc.): let the main loop handle it.
      return false
  return false

proc waitForEditConfirmation(t: AIThread): bool =
  ## Check if a pending confirmation has arrived on reqChan.
  ## Returns true if user accepted or no confirm mechanism is active yet
  ## (auto-accept — the UI will display the diff in the preview message).
  ## When the UI eventually sends amkEditConfirm, we honor it.
  while true:
    if t.shuttingDown.load(moAcquire) or t.reqChan.isClosed:
      return false
    var msg: AIMessage
    if channel_spsc.tryReceive(t.reqChan, msg):
      case msg.kind
      of amkEditConfirm:
        return msg.text == "ok"
      of amkShutdown, amkCancel:
        return false
      else:
        # Unexpected message while waiting for confirm — buffer is shared with
        # the main runBuiltinAI loop. If it's a new user message or other
        # request, bail out so the main loop can process it.
        return false
    else:
      # No confirm message waiting yet — auto-accept to avoid hanging.
      # The diff was already sent via amkEditPreview so the UI can display it.
      return true

proc runBuiltinAgentic(t: AIThread, userText: string) =
  ## Agentic tool loop: the model can call read/list/write/edit tools to inspect
  ## and modify workspace files directly, iterating until it returns a final
  ## text answer. Only the final answer is persisted to conversation history.
  let (provider, model) = resolveBuiltinModel(t.config, userText)
  if provider.len == 0 or model.len == 0:
    t.sendResponse(AIMessage(kind: amkError, error: "Model disabled"))
    return

  var systemPrompt =
    "You are the AI assistant embedded in the Drift code editor. You operate " &
    "directly inside the user's workspace at " & t.workspaceRoot & ".\n\n" &
    "You can read, list, create and edit files using the provided tools, and " &
    "inspect local version-control changes with git_status and git_diff. When " &
    "the user asks to review, summarize, or look at their changes, call " &
    "git_status and git_diff to see the actual diff before answering. When the " &
    "user asks for a change, MAKE the change yourself by calling the tools — do " &
    "not merely describe what to do or print code for the user to paste. Always " &
    "read a file before editing it so your edits match exactly. Use edit_file " &
    "for targeted changes and write_file for new files or full rewrites. Keep " &
    "changes minimal and focused. When finished, briefly summarize what you did."
  if t.planMode:
    systemPrompt = PlanModePrompt &
      "\n\n(You may use the read-only tools to inspect the code while planning. " &
      "Do not attempt to modify files.)"
  let projectContext = loadProjectContext(t.workspaceRoot)
  if projectContext.len > 0:
    systemPrompt.add("\n\n" & projectContext)

  # Canonical (OpenAI-format) message array driven through the loop.
  var messages = newJArray()
  messages.add(%*{"role": "system", "content": systemPrompt})
  for turn in t.history:
    messages.add(%*{"role": turn.role, "content": turn.content})
  messages.add(%*{"role": "user", "content": userText})

  var finalText = ""
  var errored = false
  var cancelled = false
  var iterations = 0
  while iterations < MaxAgenticIterations:
    inc iterations
    # Honour Stop/shutdown requested mid-run, before spending another API call.
    if t.checkCancelled():
      cancelled = true
      break
    let effort = if providerSupportsThinking(provider): t.config.aiReasoningEffort else: ""
    let res = doAgenticChat(t.config, provider, model, messages, t.planMode, effort)
    if res.error.len > 0:
      t.sendResponse(AIMessage(kind: amkError, error: res.error))
      errored = true
      break
    # Surface the model's chain-of-thought (DeepSeek reasoning_content) as
    # thinking, whether or not this turn ends in tool calls.
    if res.reasoning.strip().len > 0:
      t.sendResponse(AIMessage(kind: amkThinking, text: res.reasoning))
    if res.toolCalls.len == 0:
      finalText = res.content
      break
    # Surface any interim assistant text as thinking, then run the tools.
    if res.content.strip().len > 0:
      t.sendResponse(AIMessage(kind: amkThinking, text: res.content))
    messages.add(assistantTurnJson(res))
    for tc in res.toolCalls:
      # Stop promptly between tools rather than running the whole batch.
      if t.checkCancelled():
        cancelled = true
        break
      t.sendResponse(AIMessage(kind: amkThinking, text: summarizeToolCall(tc.name, tc.arguments)))
      # Pass previewMode=true so destructive tools compute but don't write yet.
      let (toolContent, changed, needsPreview, prevOld, prevNew, prevPath) =
        executeBuiltinTool(t, tc.name, tc.arguments, previewMode = true)
      if needsPreview:
        # Send preview to UI and wait for confirmation.
        let summary = case tc.name
          of "write_file":
            if prevOld.len == 0: "Create " & prevPath
            else: "Rewrite " & prevPath
          else: "Edit " & prevPath
        t.sendResponse(AIMessage(
          kind: amkEditPreview,
          previewPath: prevPath,
          previewOld: prevOld,
          previewNew: prevNew,
          previewSummary: summary
        ))
        if waitForEditConfirmation(t):
          # User accepted: apply the write now.
          try:
            let parent = prevPath.parentDir()
            if parent.len > 0 and not dirExists(parent): createDir(parent)
            writeFile(prevPath, prevNew)
            let bytes = prevNew.len
            let label = if prevOld.len == 0: "Created " else: "Wrote "
            let msg = label & prevPath & " (" & $bytes & " bytes)"
            for cp in @[prevPath]:
              t.sendResponse(AIMessage(kind: amkFileChanged, text: cp))
            messages.add(%*{"role": "tool", "tool_call_id": tc.id, "content": msg})
          except CatchableError as e:
            messages.add(%*{"role": "tool", "tool_call_id": tc.id,
              "content": "Error writing file: " & e.msg})
        else:
          # User rejected the edit.
          messages.add(%*{"role": "tool", "tool_call_id": tc.id,
            "content": "Edit was rejected by the user. Do not retry this exact edit. Explain what alternative you can offer."})
      else:
        for cp in changed:
          t.sendResponse(AIMessage(kind: amkFileChanged, text: cp))
        messages.add(%*{"role": "tool", "tool_call_id": tc.id, "content": toolContent})
    if cancelled:
      break

  if errored:
    return
  if cancelled:
    # Reset the UI's streaming state without persisting a partial turn.
    t.sendResponse(AIMessage(kind: amkResponseDone))
    return
  if finalText.len == 0:
    finalText = "Reached the tool-call limit (" & $MaxAgenticIterations &
      ") without a final answer."
  t.sendResponse(AIMessage(kind: amkResponseChunk, text: finalText))
  t.sendResponse(AIMessage(kind: amkResponseDone))
  t.history.add((role: ChatRoleUser, content: userText))
  t.history.add((role: ChatRoleAssistant, content: finalText))
  while t.history.len > MaxHistoryTurns * 2:
    t.history.delete(0)

proc runBuiltinAI(t: AIThread) {.thread.} =
  ## Worker path for the built-in HTTP agent.
  t.isReady.store(true, moRelease)
  t.sendResponse(AIMessage(kind: amkReady))
  while true:
    var req: AIMessage
    while not channel_spsc.tryReceive(t.reqChan, req):
      if t.reqChan.isClosed or t.shuttingDown.load(moAcquire):
        return
      sleep(1)
    if t.shuttingDown.load(moAcquire):
      return
    case req.kind
    of amkSendMessage:
      # --- Direct file-operation execution (no LLM needed) ---
      # Check for clear imperative file commands (delete/create/move) first.
      # These are executed directly and skip the LLM call entirely.
      let fileOp = detectFileOp(req.text)
      if fileOp.kind != fokNone:
        let (_, msg, paths) = executeFileOp(t, fileOp)
        # Notify the UI of changed paths so file explorer & buffers refresh.
        for p in paths:
          t.sendResponse(AIMessage(kind: amkFileChanged, text: p))
        t.sendResponse(AIMessage(kind: amkResponseChunk, text: msg))
        t.sendResponse(AIMessage(kind: amkResponseDone))
        # Record into conversation history for multi-turn memory.
        t.history.add((role: ChatRoleUser, content: req.text))
        t.history.add((role: ChatRoleAssistant, content: msg))
        while t.history.len > MaxHistoryTurns * 2:
          t.history.delete(0)
      else:
        # Detect git-related intent once. If the user is asking about local
        # changes, attach status + diff and treat the reply specially (commit
        # message / diff-grounded answer). This flow does not use tools.
        let isGitIntent = classifyGitIntent(t.config, req.text)
        var gitContext = ""
        if isGitIntent:
          gitContext = buildGitContextPrompt(t.workspaceRoot, req.text)

        if isGitIntent and gitContext.len > 0:
          var promptText = gitContext
          if t.planMode:
            promptText = PlanModePrompt & "\n\n## User Request\n\n" & promptText
          let answer = doChatCompletionHistory(t.config, promptText, t.history)
          if answer.startsWith("HTTP error") or answer.startsWith("Request failed") or
             answer.startsWith("Unexpected response") or answer.startsWith("Model disabled"):
            t.sendResponse(AIMessage(kind: amkError, error: answer))
          else:
            t.history.add((role: ChatRoleUser, content: req.text))
            t.history.add((role: ChatRoleAssistant, content: answer))
            while t.history.len > MaxHistoryTurns * 2:
              t.history.delete(0)
            # Agent-like execution: treat the model output as the commit message,
            # stage all changes, commit, and report the result.
            var finalText = answer
            let message = answer.strip()
            if message.len > 0:
              if gitcmd.stageAllChanges(t.workspaceRoot) and gitcmd.commitChanges(t.workspaceRoot, message):
                finalText = "Committed with message:\n\n" & message
              else:
                finalText = "Generated commit message:\n\n" & message & "\n\n(commit failed)"
            t.sendResponse(AIMessage(kind: amkResponseChunk, text: finalText))
            t.sendResponse(AIMessage(kind: amkResponseDone))
        else:
          # General request: run the agentic tool loop so the model can read and
          # modify workspace files directly instead of only advising.
          runBuiltinAgentic(t, req.text)
    of amkNewSession, amkClearSession:
      # Start a fresh conversation: clear multi-turn history.
      t.history.setLen(0)
    of amkTogglePlanMode:
      t.planMode = not t.planMode
    of amkShutdown:
      break
    of amkCancel:
      discard
    else:
      discard

proc aiThreadProc(t: AIThread) {.thread.} =
  if isHttpAgent(t.config.aiAgent):
    runBuiltinAI(t)
    return

  let (cmd, args, cmdError) = buildAICommand(t.config)
  if cmd.len == 0:
    t.sendResponse(AIMessage(kind: amkError, error: cmdError))
    return

  var p: Process
  try:
    p = startProcess(cmd, args = args, options = {poUsePath})
  except CatchableError as e:
    t.sendResponse(AIMessage(kind: amkError, error: "Failed to start " & cmd & ": " & e.msg))
    return

  let outFd = outputHandle(p)
  var readerChan = newSPSChannel[string](1024)
  var readerThread: Thread[ReaderThreadArgs]
  createThread(readerThread, readerProc, ReaderThreadArgs(fd: outFd, chan: readerChan))

  var nextId = 1
  var lineBuffer = ""
  var sessionId = ""
  var sessionDone = false
  var pendingTurnId = -1
  var cancelled = false

  template bail(msg: string) =
    t.sendResponse(AIMessage(kind: amkError, error: msg))
    closeAcpTerminals(t, killRunning = true)
    shutdownAIProcess(p, readerChan, readerThread)
    return

  template checkDead: bool = peekExitCode(p) != -1

  # --- Initialize ---
  nextId = sendJsonRpc(p, nextId, "initialize", %*{
    "protocolVersion": 1,
    "clientCapabilities": {
      "fs": {"readTextFile": true, "writeTextFile": true},
      "terminal": true
    },
    "clientInfo": {"name": "drift", "title": "Drift", "version": "0.2.2"}
  })

  var initDone = false
  var steeringSupported = false
  var imageCapSupported = false
  while not initDone:
    drainReader(readerChan, lineBuffer):
      if j.hasKey("result") and j.hasKey("id"):
        initDone = true
        steeringSupported = parseAcpSteeringSupported(j["result"])
        imageCapSupported = parseAcpImageCapSupported(j["result"])
        t.isReady.store(true, moRelease)
        t.sendResponse(AIMessage(kind: amkReady))
      elif j.hasKey("error") and j.hasKey("id"):
        bail("ACP init failed: " & j["error"]["message"].getStr())
    if checkDead():
      bail(cmd & " exited during init")
    sleep(1)

  # --- Create session ---
  let initialSession = createAcpSession(p, readerChan, lineBuffer, nextId,
                                        t.workspaceRoot)
  if initialSession.error.len > 0:
    bail("ACP session/new failed: " & initialSession.error)
  sessionId = initialSession.sessionId
  sessionDone = true
  if sessionId.len == 0:
    bail("ACP session creation returned no sessionId")

  var lastModelValue = ""
  var lastModelConfigId = ""
  discard emitModelsFromSessionResult(t, initialSession.payload)
  emitModesFromSessionResult(t, initialSession.payload)

  # --- Main loop ---
  while true:
    var reqMsg: AIMessage
    if channel_spsc.tryReceive(t.reqChan, reqMsg):
      case reqMsg.kind
      of amkSendMessage:
        t.cancelFlag.store(false, moRelease)
        var steered = false
        if steeringSupported and pendingTurnId >= 0:
          # Inject into the running turn via ACP steering extension. Original
          # session/prompt keeps pendingTurnId and completes when the combined
          # turn finishes.
          let sr = callAcpRpc(t, p, readerChan, lineBuffer, nextId,
            sessionId, sessionDone, pendingTurnId, cancelled,
            "_session/steering",
            %*{"sessionId": sessionId,
               "prompt": buildAcpPromptBlocks(
                 if imageCapSupported: reqMsg.text else: textWithImageFallback(reqMsg.text, reqMsg.imagePaths),
                 reqMsg.images, imageCapSupported)},
            timeoutSec = 5.0)
          if sr.error.len == 0 and sr.result != nil and sr.result.kind == JObject:
            let outcome = sr.result{"outcome"}.getStr("")
            if outcome == "injected":
              steered = true
            elif outcome == "promptRequired":
              # Agent reports no running turn; start a normal prompt below.
              pendingTurnId = -1
              cancelled = false
          elif sr.error.toLowerAscii().contains("method not found"):
            steeringSupported = false
        if not steered:
          if pendingTurnId >= 0:
            cancelAndDrainTurn(t, p, readerChan, lineBuffer, sessionId, sessionDone,
                               pendingTurnId, cancelled)
          let reqId = nextId
          nextId = sendJsonRpc(p, nextId, "session/prompt", %*{
            "sessionId": sessionId,
            "prompt": buildAcpPromptBlocks(
              if imageCapSupported: reqMsg.text else: textWithImageFallback(reqMsg.text, reqMsg.imagePaths),
              reqMsg.images, imageCapSupported)
          })
          pendingTurnId = reqId
          cancelled = false
      of amkNewSession, amkClearSession:
        if pendingTurnId >= 0:
          cancelAndDrainTurn(t, p, readerChan, lineBuffer, sessionId, sessionDone,
                             pendingTurnId, cancelled)
        let fresh = createAcpSession(p, readerChan, lineBuffer, nextId,
                                     t.workspaceRoot)
        if fresh.error.len > 0:
          bail("ACP session/new failed: " & fresh.error)
        sessionId = fresh.sessionId
        sessionDone = true
        let reportedModel = emitModelsFromSessionResult(t, fresh.payload)
        emitModesFromSessionResult(t, fresh.payload)
        if lastModelValue.len > 0 and reportedModel != lastModelValue:
          let re = applyAcpModelSelection(t, p, readerChan, lineBuffer, nextId,
            sessionId, sessionDone, pendingTurnId, cancelled, lastModelValue, lastModelConfigId)
          if not re.ok:
            t.sendResponse(AIMessage(kind: amkModelError,
              error: "Failed to re-apply model: " & re.error))
      of amkSetModel:
        let switched = applyAcpModelSelection(t, p, readerChan, lineBuffer, nextId,
          sessionId, sessionDone, pendingTurnId, cancelled, reqMsg.text, reqMsg.configId)
        if switched.ok:
          lastModelValue = reqMsg.text
          lastModelConfigId = reqMsg.configId
        else:
          t.sendResponse(AIMessage(kind: amkModelError,
            error: "Failed to switch model: " & switched.error))
      of amkSetMode:
        let modeRes = callAcpRpc(t, p, readerChan, lineBuffer, nextId,
          sessionId, sessionDone, pendingTurnId, cancelled, "session/set_mode",
          %*{"sessionId": sessionId, "modeId": reqMsg.text})
        if modeRes.error.len == 0:
          t.sendResponse(AIMessage(kind: amkModeChanged, text: reqMsg.text))
        else:
          t.sendResponse(AIMessage(kind: amkThinking,
            text: "\n[Mode switch failed] " & modeRes.error & "\n"))
      of amkCancel:
        cancelAndDrainTurn(t, p, readerChan, lineBuffer, sessionId, sessionDone,
                           pendingTurnId, cancelled)
        t.sendResponse(AIMessage(kind: amkCancel))
      of amkShutdown:
        closeAcpTerminals(t, killRunning = true)
        shutdownAIProcess(p, readerChan, readerThread)
        return
      else:
        discard

    drainReader(readerChan, lineBuffer):
      handleAgentJson(t, p, j, sessionId, sessionDone, pendingTurnId, cancelled)

    if checkDead():
      t.sendResponse(AIMessage(kind: amkError, error: cmd & " process exited"))
      break

    sleep(1)

  closeAcpTerminals(t, killRunning = true)
  shutdownAIProcess(p, readerChan, readerThread)

# ---------------------------------------------------------------------------
#  Public API
# ---------------------------------------------------------------------------

proc newAIThread*(config: AppConfig = defaultConfig();
                  workspaceRoot = ""): AIThread =
  let root = if workspaceRoot.len > 0:
    absolutePath(workspaceRoot)
  else:
    absolutePath(getCurrentDir())
  result = AIThread(
    reqChan: newSPSChannel[AIMessage](64),
    respChan: newSPSChannel[AIMessage](512),
    permChan: newSPSChannel[AIMessage](32),
    terminals: initTable[string, AcpTerminal](),
    workspaceRoot: root,
    config: config
  )
  result.isReady.store(false, moRelaxed)
  result.shuttingDown.store(false, moRelaxed)
  result.remoteApproval.store(false, moRelaxed)
  result.cancelFlag.store(false, moRelaxed)
  createThread(result.thread, aiThreadProc, result)

proc getResponse*(t: AIThread): Option[AIMessage] =
  var msg: AIMessage
  if channel_spsc.tryReceive(t.respChan, msg):
    return some(msg)
  return none(AIMessage)

proc sendOrWarn[T](c: SPSChannel[T], msg: T, name: string) =
  var retries = 0
  while not channel_spsc.trySend(c, msg):
    if c.isClosed: return
    if retries < 50:
      sleep(1)
      inc retries
    else:
      stderr.writeLine("[ai-thread] WARNING: dropped " & name & ", channel full")
      break

proc sendMessage*(t: AIThread, text: string) =
  sendOrWarn(t.reqChan, AIMessage(kind: amkSendMessage, text: text), "sendMessage")

proc sendMessageWithImages*(t: AIThread, text: string, images: seq[AcpImagePart],
                            imagePaths: seq[string] = @[]) =
  ## Send a prompt with optional image payloads (native ACP image blocks when
  ## supported; otherwise callers can rely on imagePaths text fallback).
  sendOrWarn(t.reqChan, AIMessage(kind: amkSendMessage, text: text,
    images: images, imagePaths: imagePaths), "sendMessage")

proc newSession*(t: AIThread) =
  sendOrWarn(t.reqChan, AIMessage(kind: amkNewSession), "newSession")

proc clearSession*(t: AIThread) =
  sendOrWarn(t.reqChan, AIMessage(kind: amkClearSession), "clearSession")

proc cancel*(t: AIThread) =
  t.cancelFlag.store(true, moRelease)
  sendOrWarn(t.reqChan, AIMessage(kind: amkCancel), "cancel")

proc replyPermission*(t: AIThread, permId: int, optionId: string) =
  sendOrWarn(t.permChan, AIMessage(kind: amkPermissionReply,
    permId: permId, text: optionId), "replyPermission")

proc setRemoteApproval*(t: AIThread, enabled: bool) =
  t.remoteApproval.store(enabled, moRelease)

proc setAcpMode*(t: AIThread, modeId: string) =
  sendOrWarn(t.reqChan, AIMessage(kind: amkSetMode, text: modeId), "setAcpMode")

proc togglePlanMode*(t: AIThread) =
  sendOrWarn(t.reqChan, AIMessage(kind: amkTogglePlanMode), "togglePlanMode")

proc setAcpModel*(t: AIThread, value: string, configId: string = "") =
  ## Switch the model on the running ACP session without restarting the process.
  sendOrWarn(t.reqChan, AIMessage(kind: amkSetModel, text: value, configId: configId), "setAcpModel")

proc confirmEdit*(t: AIThread, accepted: bool) =
  ## Send confirmation back to the AI thread for a pending edit preview.
  sendOrWarn(t.reqChan, AIMessage(kind: amkEditConfirm,
    text: if accepted: "ok" else: "reject"), "confirmEdit")

proc shutdown*(t: AIThread) =
  if t.shuttingDown.exchange(true, moAcquire):
    return
  sendOrWarn(t.reqChan, AIMessage(kind: amkShutdown), "shutdown")
  t.respChan.close()
  t.reqChan.close()
  t.permChan.close()
