## Verifies didChange wire payloads honor the server's textDocumentSync capability.

import std/[json, options, os, strutils, times]
import ../src/services/lsp_thread

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

let serverTemplate = """
import sys, json

log_path = '''__LOG_PATH__'''
sync_kind = __SYNC_KIND__
text = ""

def pos_to_index(s, pos):
    line = 0
    i = 0
    while i < len(s) and line < pos['line']:
        if s[i] == '\r':
            i += 2 if i + 1 < len(s) and s[i + 1] == '\n' else 1
            line += 1
        elif s[i] == '\n':
            i += 1
            line += 1
        else:
            i += 1
    units = 0
    while i < len(s) and units < pos['character'] and s[i] not in '\r\n':
        units += 2 if ord(s[i]) > 0xFFFF else 1
        i += 1
    return i

def read_msg():
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return None
        line = line.strip()
        if not line:
            break
        k, v = line.decode().split(':', 1)
        headers[k.lower()] = v.strip()
    n = int(headers.get('content-length', '0'))
    return json.loads(sys.stdin.buffer.read(n).decode())

def send(obj):
    b = json.dumps(obj).encode()
    sys.stdout.buffer.write(b'Content-Length: ' + str(len(b)).encode() + b'\r\n\r\n' + b)
    sys.stdout.buffer.flush()

while True:
    msg = read_msg()
    if msg is None:
        break
    method = msg.get('method')
    if method == 'initialize':
        sync_cap = {'openClose': True, 'change': sync_kind}
        send({'jsonrpc': '2.0', 'id': msg['id'], 'result': {'capabilities': {'textDocumentSync': sync_cap}}})
    elif method == 'shutdown':
        send({'jsonrpc': '2.0', 'id': msg['id'], 'result': None})
    elif method == 'exit':
        break
    elif method == 'textDocument/didOpen':
        text = msg['params']['textDocument']['text']
    elif method == 'textDocument/didChange':
        for change in msg['params']['contentChanges']:
            if 'range' in change:
                a = pos_to_index(text, change['range']['start'])
                b = pos_to_index(text, change['range']['end'])
                text = text[:a] + change['text'] + text[b:]
            else:
                text = change['text']
        with open(log_path, 'a') as f:
            f.write(json.dumps({'change': msg['params']['contentChanges'], 'state': text}) + '\n')
"""

proc runScenario(syncKind: int) =
  let tmpDir = getTempDir() / ("drift_lsp_inc_" & $syncKind & "_" & $getTime().toUnix)
  createDir(tmpDir)
  defer: removeDir(tmpDir)
  let logPath = tmpDir / "lsp_log.jsonl"
  let serverPath = tmpDir / "fake_lsp.py"
  let filePath = tmpDir / "sample.nim"

  writeFile(serverPath, "#!/usr/bin/env python3\n" &
    serverTemplate.replace("__LOG_PATH__", logPath).replace("__SYNC_KIND__", $syncKind))
  setFilePermissions(serverPath, {fpUserExec, fpUserWrite, fpUserRead, fpGroupRead, fpGroupExec, fpOthersRead, fpOthersExec})

  var initial = ""
  for i in 0 ..< 50:
    initial.add("let value" & $i & ": string = \"😀\"\n")
  let mid = initial.replace("let value20", "let valueTwenty")
  let next = mid.replace("let value21", "let valueTwentyOne")
  let finalText = next.replace("let value22", "let valueTwentyTwo")
  writeFile(filePath, initial)

  let thr = newLSPThread(serverPath, "nim")
  var ready = false
  for i in 0 ..< 200:
    let respOpt = thr.getResponse()
    if respOpt.isSome and respOpt.get().kind == lmkReady:
      ready = true
      break
    sleep(25)
  check(ready, "fake LSP thread should become ready")
  defer: thr.shutdown()

  thr.notifyDidOpen(filePath, initial)
  sleep(120)
  thr.notifyDidChange(filePath, mid)
  sleep(250)
  thr.notifyDidChange(filePath, next)
  sleep(20)
  thr.notifyDidChange(filePath, finalText)

  var entries: seq[JsonNode] = @[]
  var synced = false
  for attempt in 0 ..< 100:
    entries.setLen(0)
    if fileExists(logPath):
      for line in readFile(logPath).splitLines():
        if line.len > 0:
          entries.add(parseJson(line))
    if entries.len >= 2 and entries[^1]["state"].getStr() == finalText:
      synced = true
      break
    sleep(50)
  check(synced, "server state should converge to final text for syncKind " & $syncKind)
  check(entries[^1]["state"].getStr() == finalText, "last synced state mismatch")

  for e in entries:
    let changes = e["change"]
    check(changes.len > 0, "didChange must carry contentChanges")
    for change in changes:
      if syncKind == 2:
        check(change.hasKey("range"), "incremental server must receive range edits")
      else:
        check(not change.hasKey("range"), "full-sync server must not receive range edits")
        check(change.hasKey("text"), "full text field present")

  if syncKind == 2:
    var sawSmallPayload = false
    for e in entries:
      for change in e["change"]:
        if change["text"].getStr().len < initial.len div 4:
          sawSmallPayload = true
    check(sawSmallPayload, "incremental payload should be much smaller than full document")

runScenario(2)
runScenario(1)
echo "LSP incremental/full wire sync tests passed!"
