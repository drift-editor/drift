import std/[json, strutils]
import ../src/services/ai_thread

proc check(cond: bool, msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

# ACP tool_call / tool_call_update / plan session updates
let toolStart = %*{
  "sessionUpdate": "tool_call",
  "toolCallId": "tc1",
  "title": "Run nimble test",
  "kind": "execute",
  "status": "pending"
}
let s1 = parseAcpSessionUpdate(toolStart, false)
check(s1.len == 1 and s1[0].kind == amkToolCall, "tool_call emits amkToolCall")
check(s1[0].toolCallId == "tc1" and s1[0].toolTitle == "Run nimble test" and
      s1[0].toolKind == "execute" and s1[0].toolStatus == "pending", "tool_call fields preserved")

let toolDone = %*{
  "sessionUpdate": "tool_call_update",
  "toolCallId": "tc1",
  "status": "completed",
  "content": [
    {"type": "content", "content": {"type": "text", "text": "All tests passed!"}}
  ]
}
let s2 = parseAcpSessionUpdate(toolDone, false)
check(s2.len == 1 and s2[0].kind == amkToolCall and s2[0].toolCallId == "tc1" and
      s2[0].toolStatus == "completed" and s2[0].toolOutput == "All tests passed!",
      "tool_call_update extracts nested content text")

let toolDiff = %*{
  "sessionUpdate": "tool_call",
  "toolCallId": "tc2",
  "title": "Edit file",
  "content": [{"type": "diff", "path": "src/a.nim", "oldText": "a", "newText": "b\nc"}]
}
let diffOut = acpToolOutputText(toolDiff["content"])
check(diffOut.contains("src/a.nim") and diffOut.contains("b\nc"), "diff content summarized with path and newText")

let planUpd = %*{
  "sessionUpdate": "plan",
  "entries": [
    {"content": "Step 1", "status": "completed", "priority": "high"},
    {"content": "Step 2", "status": "pending", "priority": "low"}
  ]
}
let sp = parseAcpSessionUpdate(planUpd, false)
check(sp.len == 1 and sp[0].kind == amkPlan, "plan emits amkPlan")
let entries = parseJson(sp[0].text)
check(entries.len == 2 and entries[0]["content"].getStr() == "Step 1" and
      entries[1]["status"].getStr() == "pending", "plan entries serialized")

check(parseAcpSessionUpdate(%*{}, false).len == 0, "empty update produces no messages")
let thoughtCancelled = parseAcpSessionUpdate(
  %*{"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "hmm"}}, true)
check(thoughtCancelled.len == 0, "cancelled turns drop thought chunks")

# Permission policy & metadata
let allowOpts = %*{
  "permissionType": "read_file",
  "options": [
    {"optionId": "opt_allow_once_123", "name": "Allow once", "kind": "allow_once"},
    {"optionId": "opt_reject_once_456", "name": "Reject", "kind": "reject_once"}
  ]
}
let al = autoPermissionOutcome(allowOpts)
check(al.outcome["outcome"]["outcome"].getStr() == "selected" and
      al.outcome["outcome"]["optionId"].getStr() == "opt_allow_once_123" and not al.deniedExec,
      "non-exec auto policy selects real allow optionId")

let execToolCallOpts = %*{
  "toolCall": {"toolCallId": "t9", "title": "rm -rf build", "kind": "execute"},
  "options": [
    {"optionId": "proceed_abc", "name": "Allow", "kind": "allow_once"},
    {"optionId": "abort_xyz", "name": "Deny", "kind": "reject_once"}
  ]
}
let ex = autoPermissionOutcome(execToolCallOpts)
check(ex.deniedExec and ex.outcome["outcome"]["optionId"].getStr() == "abort_xyz",
      "exec auto-deny uses real reject optionId from toolCall.kind")
let meta = buildPermissionRequestPayload(execToolCallOpts)
check(meta.title == "rm -rf build" and meta.optionsJson.contains("abort_xyz"),
      "permission request payload carries toolCall title and options")
check(meta.detail.contains("Path:") == false and meta.kind == "execute",
      "permission payload carries kind")

let richPerm = %*{
  "toolCall": {
    "toolCallId": "t10", "title": "Run tests", "kind": "execute",
    "rawInput": {"command": "nimble test -r tests/test_a.nim", "cwd": "/proj"},
    "content": [{"type": "diff", "path": "src/a.nim", "oldText": "x = 1", "newText": "x = 2"}]
  },
  "options": [{"optionId": "ok1", "name": "Allow once", "kind": "allow_once"}]
}
let rmeta = buildPermissionRequestPayload(richPerm)
check(rmeta.detail.contains("$ nimble test -r tests/test_a.nim") and
      rmeta.detail.contains("Diff: src/a.nim") and rmeta.detail.contains("+ x = 2"),
      "permission detail includes command and diff preview")

let onlyAllowExec = %*{
  "permissionType": "execute_shell",
  "options": [{"optionId": "yes", "name": "Yes", "kind": "allow_once"}]
}
let ex2 = autoPermissionOutcome(onlyAllowExec)
check(ex2.deniedExec and ex2.outcome["outcome"]["outcome"].getStr() == "cancelled",
      "exec without reject option falls back to cancelled outcome instead of fake deny id")

echo "All ACP update tests passed!"

# Agent capabilities key, fs slice, terminal UTF-8 trim, modes/commands/usage updates
let stdInit = %*{"protocolVersion": 1, "agentCapabilities": {"promptCapabilities": {"image": true}}}
check(parseAcpImageCapSupported(stdInit), "image capability read from standard agentCapabilities")
let legacyInit = %*{"capabilities": {"promptCapabilities": {"image": true}}}
check(parseAcpImageCapSupported(legacyInit), "image capability legacy capabilities key fallback")

let fileTxt = "l1\nl2\nl3\nl4"
check(readTextFileSlice(fileTxt, 2, 2) == "l2\nl3", "readTextFileSlice line=2 limit=2")
check(readTextFileSlice(fileTxt, 1, 0) == fileTxt, "readTextFileSlice limit=0 returns whole file")
check(readTextFileSlice(fileTxt, 10, 2) == "", "readTextFileSlice line past EOF empty")
check(readTextFileSlice(fileTxt, 0, 1) == "l1", "readTextFileSlice line 0 clamped to 1")

var utfBuf = "ab" & "中文测试" & "cd"
# Force truncation inside a multibyte UTF-8 codepoint by picking odd byte limit.
discard trimTerminalBuffer(utfBuf, 7)
check(utfBuf.len > 0 and (ord(utfBuf[0]) and 0xC0) != 0x80,
      "trimTerminalBuffer starts on UTF-8 codepoint boundary")

let modeInfo = parseAcpModeState(%*{"currentModeId": "plan", "availableModes": [
  {"id": "code", "name": "Code"}, {"id": "plan", "name": "Plan", "description": "Read-only"}
]})
check(modeInfo.found and modeInfo.currentModeId == "plan" and modeInfo.options.len == 2,
      "parseAcpModeState parses modes")

let suMode = parseAcpSessionUpdate(%*{"sessionUpdate": "current_mode_update", "currentModeId": "code"}, false)
check(suMode.len == 1 and suMode[0].kind == amkModeChanged and suMode[0].text == "code",
      "current_mode_update parsed")

let suCmds = parseAcpSessionUpdate(%*{"sessionUpdate": "available_commands_update", "availableCommands": [
  {"name": "compact", "description": "Compact context"}, {"name": "review", "description": "Review code"}
]}, false)
check(suCmds.len == 1 and suCmds[0].kind == amkCommandsChanged and suCmds[0].text.contains("compact"),
      "available_commands_update parsed")

let suUsage = parseAcpSessionUpdate(%*{"sessionUpdate": "usage_update", "used": 42000, "size": 200000,
  "cost": {"amount": 0.123, "currency": "USD"}}, false)
check(suUsage.len == 1 and suUsage[0].kind == amkUsageUpdate and
      suUsage[0].text.contains("42.0k") and suUsage[0].text.contains("21%"),
      "usage_update formatted with context percentage")

echo "Extended ACP v1 tests passed!"
