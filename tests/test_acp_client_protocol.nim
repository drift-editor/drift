## Offline end-to-end test of Drift's ACP client protocol handlers using a fake
## ACP agent child process speaking NDJSON JSON-RPC over stdio.

import std/[json, os, options, strutils, times]
import ../src/core/config
import ../src/services/ai_thread

proc fail(msg: string, code = 1) {.noreturn.} =
  stderr.writeLine("FAIL: " & msg)
  quit(code)

proc childWrite(j: JsonNode) =
  stdout.writeLine($j)
  stdout.flushFile()

proc childReadJson(): JsonNode =
  while true:
    var line = ""
    try:
      line = stdin.readLine()
    except CatchableError as e:
      quit(91)
    if line.strip().len == 0:
      continue
    try:
      return parseJson(line)
    except CatchableError as e:
      quit(92)

proc rpcCall(id: int, methodName: string, params: JsonNode): JsonNode =
  childWrite(%*{"jsonrpc": "2.0", "id": id, "method": methodName, "params": params})
  while true:
    let j = childReadJson()
    if j.hasKey("id") and j["id"].getInt() == id:
      if j.hasKey("error"):
        fail("rpcCall " & methodName & " returned error: " & $j["error"], 20)
      return j["result"]

proc rpcExpectError(id: int, methodName: string, params: JsonNode) =
  childWrite(%*{"jsonrpc": "2.0", "id": id, "method": methodName, "params": params})
  while true:
    let j = childReadJson()
    if j.hasKey("id") and j["id"].getInt() == id:
      if not j.hasKey("error"):
        fail("expected JSON-RPC error from " & methodName, 21)
      return

proc runFakeAgentChild() {.noreturn.} =
  try:
    let initReq = childReadJson()
    if initReq{"method"}.getStr() != "initialize":
      fail("first request is not initialize", 10)
    let cc = initReq{"params"}{"clientCapabilities"}
    if not cc{"fs"}{"readTextFile"}.getBool(false) or
       not cc{"fs"}{"writeTextFile"}.getBool(false) or
       not cc{"terminal"}.getBool(false):
      fail("clientCapabilities missing fs/terminal flags", 11)
    childWrite(%*{
      "jsonrpc": "2.0", "id": initReq["id"],
      "result": {
        "protocolVersion": 1,
        "agentCapabilities": {"promptCapabilities": {"image": true}},
        "authMethods": []
      }
    })

    var newReq = childReadJson()
    while newReq{"method"}.getStr() != "session/new":
      newReq = childReadJson()
    childWrite(%*{
      "jsonrpc": "2.0", "id": newReq["id"],
      "result": {
        "sessionId": "sess-1",
        "modes": {
          "currentModeId": "code",
          "availableModes": [
            {"id": "code", "name": "Code"},
            {"id": "plan", "name": "Plan"}
          ]
        }
      }
    })

    var promptReq = childReadJson()
    while promptReq{"method"}.getStr() != "session/prompt":
      promptReq = childReadJson()
    let samplePath = paramStr(2)

    let r1 = rpcCall(9001, "fs/read_text_file", %*{
      "sessionId": "sess-1", "path": samplePath, "line": 2, "limit": 2
    })
    if not r1.hasKey("content") or r1.hasKey("text") or r1["content"].getStr() != "beta\ngamma":
      fail("fs/read_text_file line/limit/content mismatch: " & $r1, 30)

    when not defined(windows):
      let r2 = rpcCall(9002, "terminal/create", %*{
        "sessionId": "sess-1", "command": "/bin/sh",
        "args": ["-c", "printf 'one\\ntwo\\n'"]
      })
      let tid = r2{"terminalId"}.getStr("")
      if tid.len == 0:
        fail("terminal/create returned no terminalId", 31)
      let r3 = rpcCall(9003, "terminal/wait_for_exit", %*{
        "sessionId": "sess-1", "terminalId": tid
      })
      if r3{"exitCode"}.getInt(-1) != 0:
        fail("terminal/wait_for_exit exitCode != 0: " & $r3, 32)
      let r4 = rpcCall(9004, "terminal/output", %*{
        "sessionId": "sess-1", "terminalId": tid
      })
      if r4{"output"}.getStr() != "one\ntwo\n" or r4{"truncated"}.getBool(true) or
         r4{"exitStatus"}{"exitCode"}.getInt(-1) != 0:
        fail("terminal/output mismatch: " & $r4, 33)
      discard rpcCall(9005, "terminal/release", %*{"sessionId": "sess-1", "terminalId": tid})
      rpcExpectError(9006, "terminal/output", %*{"sessionId": "sess-1", "terminalId": tid})

      let r7 = rpcCall(9007, "terminal/create", %*{
        "sessionId": "sess-1", "command": "/bin/sh",
        "args": ["-c", "printf 'abcdefghijklmnop'"], "outputByteLimit": 12
      })
      let tid2 = r7["terminalId"].getStr()
      discard rpcCall(9008, "terminal/wait_for_exit", %*{"sessionId": "sess-1", "terminalId": tid2})
      let r9 = rpcCall(9009, "terminal/output", %*{"sessionId": "sess-1", "terminalId": tid2})
      if not r9{"truncated"}.getBool(false) or r9{"output"}.getStr().len > 12 or
         not r9{"output"}.getStr().endsWith("mnop"):
        fail("terminal output truncation mismatch: " & $r9, 34)
      discard rpcCall(9010, "terminal/release", %*{"sessionId": "sess-1", "terminalId": tid2})

    childWrite(%*{
      "jsonrpc": "2.0", "method": "session/update",
      "params": {
        "sessionId": "sess-1",
        "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "PROTOCOL_OK"}}
      }
    })
    childWrite(%*{"jsonrpc": "2.0", "id": promptReq["id"], "result": {"stopReason": "end_turn"}})
  except CatchableError as e:
    fail("child unhandled exception: " & e.msg & " stack: " & getStackTrace(e), 98)

  while true:
    try:
      discard stdin.readLine()
    except CatchableError:
      break
  quit(0)

if paramCount() >= 2 and paramStr(1) == "--child":
  runFakeAgentChild()

let tmpDir = "/tmp/drift-acp-proto-" & $getCurrentProcessId()
try: createDir(tmpDir) except CatchableError: discard
let sampleFile = tmpDir / "sample.txt"
writeFile(sampleFile, "alpha\nbeta\ngamma\ndelta\n")

var cfg = defaultConfig()
cfg.aiAgent = "custom"
cfg.aiModel = ""
cfg.aiCommand = quoteShell(getAppFilename()) & " --child " & quoteShell(sampleFile)

let t = newAIThread(cfg, tmpDir)
t.setRemoteApproval(true)

var ready = false
let t0 = epochTime()
while epochTime() - t0 < 15.0 and not ready:
  let r = t.getResponse()
  if r.isSome:
    if r.get.kind == amkError:
      t.shutdown()
      fail("thread error before ready: " & r.get.error)
    if r.get.kind == amkReady:
      ready = true
  else:
    sleep(20)
if not ready:
  t.shutdown()
  fail("timed out waiting for ACP thread ready")

t.sendMessage("Run protocol self-test")

var sawChunk = false
var sawDone = false
var sawModes = false
let t1 = epochTime()
while epochTime() - t1 < 30.0 and not (sawChunk and sawDone):
  let r = t.getResponse()
  if r.isSome:
    let m = r.get()
    case m.kind
    of amkResponseChunk:
      if m.text.contains("PROTOCOL_OK"): sawChunk = true
    of amkResponseDone:
      sawDone = true
    of amkModesChanged:
      if m.modeOptions.len == 2 and m.text == "code":
        sawModes = true
    of amkError, amkTurnError:
      t.shutdown()
      fail("turn failed: " & m.error)
    else:
      discard
  else:
    sleep(20)

t.shutdown()
try: removeDir(tmpDir) except CatchableError: discard

if not sawModes:
  fail("modes from session/new not emitted")
if not (sawChunk and sawDone):
  fail("self-test prompt did not complete with PROTOCOL_OK")

echo "All ACP client protocol (fs + terminal + capabilities) tests passed!"
