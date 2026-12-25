## Agent / external file reloads must notify the LSP server, and rapid
## consecutive didChange updates within the debounce window must not be dropped.

import std/[os, json, strutils, times]
include ../src/app/app
import ../src/core/config as config
import uirelays/screen as uiscreen

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

let tmpDir = getTempDir() / "drift_lsp_reload_" & $getTime().toUnix()
createDir(tmpDir)
let logPath = tmpDir / "lsp_log.jsonl"
let serverPath = tmpDir / "fake_lsp.py"
let nimPath = tmpDir / "sample.nim"

let serverScript = """
import sys, json

log_path = '''__LOG_PATH__'''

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
        send({'jsonrpc': '2.0', 'id': msg['id'], 'result': {'capabilities': {'textDocumentSync': 1}}})
    elif method == 'shutdown':
        send({'jsonrpc': '2.0', 'id': msg['id'], 'result': None})
    elif method == 'exit':
        break
    elif method in ('textDocument/didOpen', 'textDocument/didChange', 'textDocument/didClose'):
        with open(log_path, 'a') as f:
            f.write(json.dumps(msg) + '\n')
""".replace("__LOG_PATH__", logPath)

writeFile(serverPath, "#!/usr/bin/env python3\n" & serverScript)
setFilePermissions(serverPath, {fpUserExec, fpUserWrite, fpUserRead, fpGroupRead, fpGroupExec, fpOthersRead, fpOthersExec})

let initialText = "let a: int = \"bad\"\n"
let midText = "let a: int = 1\nlet b: int = \"bad\"\n"
let finalText = "let a: int = 1\n"
writeFile(nimPath, initialText)

fontRelays.getFontMetrics = proc(f: Font): FontMetrics =
  FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
fontRelays.measureText = proc(f: Font; text: string): TextExtent =
  TextExtent(w: text.len * 8, h: 16)
fontRelays.drawText = proc(f: Font; x, y: int; text: string;
                           fg, bg: uiscreen.Color): TextExtent =
  TextExtent(w: text.len * 8, h: 16)

var app = createApp(config.defaultConfig())
app.font = Font(1)
app.screen = asWorkspace
app.statusBar = newStatusBar()
app.gitPanel = newGitPanel()
app.diagPanel = newDiagnosticsPanel()
app.searchPanel = newSearchPanel(Font(0), FontMetrics(), app.config)
app.tooltip = newTooltip()

var ed = createSynEdit(app.font)
ed.setText(initialText)
let idx = app.addAppBuffer(Buffer(documentId: -1, ed: ed, path: nimPath))
app.currentBuffer = idx

let thr = newLSPThread(serverPath, "nim")
var ready = false
for i in 0 ..< 100:
  let respOpt = thr.getResponse()
  if respOpt.isSome and respOpt.get().kind == lmkReady:
    ready = true
    break
  sleep(50)
check(ready, "fake LSP thread should become ready")

app.lspThread = thr
app.lspLanguage = "nim"
app.lspServer = "minlsp"
thr.notifyDidOpen(nimPath, initialText)
sleep(200)

# Simulate agent edits on disk + reloads arriving within the debounce window.
writeFile(nimPath, midText)
check(app.reloadBufferFromDisk(idx, nimPath), "first agent reload succeeds")
sleep(40)
writeFile(nimPath, finalText)
check(app.reloadBufferFromDisk(idx, nimPath), "second agent reload succeeds")

proc readDidChanges(): seq[string] =
  if not fileExists(logPath): return @[]
  for line in readFile(logPath).splitLines():
    if line.len == 0: continue
    let m = parseJson(line)
    if m["method"].getStr() == "textDocument/didChange":
      result.add(m["params"]["contentChanges"][0]["text"].getStr())

var synced = false
for i in 0 ..< 60:
  let changes = readDidChanges()
  if changes.len > 0 and changes[^1] == finalText:
    synced = true
    break
  sleep(50)

thr.shutdown()
removeDir(tmpDir)

check(synced, "LSP server should receive didChange with the final reloaded content")
check(readDidChanges().countIt(it == initialText) == 0,
      "didChange should carry post-reload content")
echo "LSP reload sync tests passed!"
