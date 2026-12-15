import std/[os, json, strutils]
import chronos
import ../src/services/dap_client

proc readDapMessage(): JsonNode =
  var contentLength = 0
  while true:
    var line = ""
    if not stdin.readLine(line):
      return nil
    line = line.strip(trailing = true, chars = {'\r', '\n'})
    if line.len == 0:
      if contentLength > 0:
        break
      continue
    let lower = line.toLowerAscii()
    if lower.startsWith("content-length:"):
      try:
        contentLength = parseInt(line.split(':', 1)[1].strip())
      except ValueError:
        return nil
  if contentLength <= 0:
    return nil
  var body = newString(contentLength)
  var read = 0
  while read < contentLength:
    let n = stdin.readBuffer(addr body[read], contentLength - read)
    if n <= 0:
      return nil
    read += n
  try:
    result = parseJson(body)
  except JsonParsingError:
    result = nil

proc sendDapMessage(msg: JsonNode) =
  let data = $msg
  stdout.write("Content-Length: " & $data.len & "\r\n\r\n" & data)
  stdout.flushFile()

proc runFakeDapAdapter() =
  while true:
    let msg = readDapMessage()
    if msg == nil:
      break
    if msg.getOrDefault("type").getStr("") != "request":
      continue
    let seq = msg.getOrDefault("seq").getInt(0)
    let cmd = msg.getOrDefault("command").getStr("")
    sendDapMessage(%*{
      "type": "response",
      "request_seq": seq,
      "success": true,
      "command": cmd
    })
    if cmd == "initialize":
      sendDapMessage(%*{"type": "event", "event": "initialized", "seq": 0})

proc main() {.async.} =
  let adapterPath = getAppFilename()
  if not fileExists(adapterPath):
    stderr.writeLine("FAIL: fake adapter not found: " & adapterPath)
    quit(1)

  stderr.writeLine("[test] starting fake adapter: " & adapterPath)
  let client = await startDAP(adapterPath)
  if not client.isReady:
    stderr.writeLine("FAIL: client not ready: " & client.errorMsg())
    quit(1)

  client.ensureReadLoop()

  # The DAP spec says the adapter sends an `initialized` event after the
  # `initialize` response. The client must wait for this event before
  # sending setup requests such as `setBreakpoints` or `launch`.
  let initOk = await client.waitForInitialized(5.seconds)
  if not initOk:
    stderr.writeLine("FAIL: initialized event not received")
    quit(1)

  # Once initialized, setup requests should be accepted.
  try:
    discard await client.requestSetBreakpoints("/tmp/main.nim", @[1, 2, 3])
  except CatchableError as e:
    stderr.writeLine("FAIL: setBreakpoints failed: " & e.msg)
    quit(1)

  try:
    await client.requestLaunch("/tmp/main", cwd = "/tmp", stopOnEntry = false)
  except CatchableError as e:
    stderr.writeLine("FAIL: launch failed: " & e.msg)
    quit(1)

  if not client.isRunning:
    stderr.writeLine("FAIL: client should be running after launch")
    quit(1)

  await client.stopDAP()
  stderr.writeLine("All DAP lifecycle tests passed!")

if paramCount() >= 1 and paramStr(1) == "--stdio":
  runFakeDapAdapter()
else:
  waitFor main()
