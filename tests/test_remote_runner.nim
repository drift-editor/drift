import std/[os, strutils]
import ../src/services/remote_runner

proc check(cond: bool, msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

check(not startRemoteCommand(1, "c", "", getCurrentDir()), "empty command rejected")
let root = getTempDir()
check(startRemoteCommand(101, "clientA", "echo HELLO_RUNNER_OK", root), "echo command accepted")
check(startRemoteCommand(102, "clientA", "exit 7", root), "exit code command accepted")

var foundEcho = false
var foundExit = false
var waited = 0
while waited < 5000 and not (foundEcho and foundExit):
  for r in drainCommandResults():
    if r.id == 101 and r.clientId == "clientA" and r.exitCode == 0 and r.output.contains("HELLO_RUNNER_OK"):
      foundEcho = true
    if r.id == 102 and r.exitCode == 7:
      foundExit = true
  os.sleep(25)
  waited += 25
check(foundEcho and foundExit, "background commands returned output and exit codes, echo=" & $foundEcho & " exit7=" & $foundExit)

# Concurrency cap test with 3 short sleeps and 4th rejected
let before = activeCommandCount()
var acceptedCount = 0
for i in 0 ..< 4:
  if startRemoteCommand(200 + i, "c", "sleep 0.4", root):
    inc acceptedCount
check(acceptedCount <= 3, "at most 3 concurrent commands accepted, got " & $acceptedCount)

echo "All remote_runner tests passed!"
