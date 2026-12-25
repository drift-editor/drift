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

let onlyAllowExec = %*{
  "permissionType": "execute_shell",
  "options": [{"optionId": "yes", "name": "Yes", "kind": "allow_once"}]
}
let ex2 = autoPermissionOutcome(onlyAllowExec)
check(ex2.deniedExec and ex2.outcome["outcome"]["outcome"].getStr() == "cancelled",
      "exec without reject option falls back to cancelled outcome instead of fake deny id")

echo "All ACP update tests passed!"
