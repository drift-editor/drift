## Remote WebSocket/HTTP server and RemoteDialog tests.

import std/[httpclient, json, net, strutils, sequtils, os]
import uirelays/[screen, coords]
import uirelays/input
import ../src/services/remote_server
import ../src/ui/remote_dialog

type
  FillRec = tuple[r: Rect; c: Color]
  TextRec = tuple[x, y: int; text: string]

var fills: seq[FillRec] = @[]
var drawn: seq[TextRec] = @[]

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    Font(1),
  openFontFace: nil,
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: screen.Color): TextExtent =
    drawn.add((x, y, text))
    TextExtent(w: text.len * 8, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: coords.Rect; color: screen.Color) = fills.add((r, color)),
  drawLine: proc (x1, y1, x2, y2: int; color: screen.Color) = discard,
  drawPoint: proc (x, y: int; color: screen.Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: coords.Rect) = discard)

windowRelays.saveState = proc () = discard
windowRelays.restoreState = proc () = discard
windowRelays.setClipRect = proc (r: coords.Rect) = discard
clipboardRelays.putText = proc (text: string) = discard
clipboardRelays.getText = proc (): string = ""
inputRelays.getTicks = proc (): int = 10000

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

proc httpGetStatus(url: string): tuple[code: int; body: string] =
  let client = newHttpClient(timeout = 3000)
  defer: client.close()
  try:
    let resp = client.request(url)
    result = (int(resp.code), resp.body)
  except CatchableError as e:
    result = (0, e.msg)

proc clientMaskedFrame(opcode: int, payload: string): string =
  result.add(char(0x80 or opcode))
  let mask = [0x21, 0x43, 0x65, 0x87]
  let n = payload.len
  if n <= 125:
    result.add(char(0x80 or n))
  elif n <= 65535:
    result.add(char(0x80 or 126))
    result.add(char((n shr 8) and 0xFF))
    result.add(char(n and 0xFF))
  else:
    result.add(char(0x80 or 127))
    let nn = int64(n)
    for shift in countdown(56, 0, 8):
      result.add(char(int((nn shr shift) and 0xFF)))
  for m in mask:
    result.add(char(m))
  for i in 0 ..< n:
    result.add(char(ord(payload[i]) xor mask[i and 3]))

proc recvExact(sock: Socket, n: int): string =
  result = newStringOfCap(n)
  while result.len < n:
    let chunk = sock.recv(n - result.len, timeout = 2500)
    if chunk.len == 0:
      break
    result.add(chunk)

proc readServerFrame(sock: Socket): tuple[opcode: int; payload: string] =
  result = (opcode: -1, payload: "")
  let hdr = sock.recvExact(2)
  if hdr.len < 2: return
  let b0 = ord(hdr[0])
  let b1 = ord(hdr[1])
  result.opcode = b0 and 0x0F
  var plen = b1 and 0x7F
  if plen == 126:
    let ext = sock.recvExact(2)
    if ext.len < 2: return
    plen = (ord(ext[0]) shl 8) or ord(ext[1])
  elif plen == 127:
    let ext = sock.recvExact(8)
    if ext.len < 8: return
    plen = 0
    for ch in ext: plen = (plen shl 8) or ord(ch)
  result.payload = sock.recvExact(plen)

type WsTestConn = object
  sock: Socket

proc openWs(port: int, token: string, expectOk = true): WsTestConn =
  result.sock = newSocket()
  var hdr = ""
  try:
    result.sock.connect("127.0.0.1", Port(port))
    let req = "GET /ws?token=" & token & " HTTP/1.1\r\n" &
              "Host: 127.0.0.1:" & $port & "\r\n" &
              "Upgrade: websocket\r\n" &
              "Connection: Upgrade\r\n" &
              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" &
              "Sec-WebSocket-Version: 13\r\n\r\n"
    result.sock.send(req)
    var line = ""
    for i in 0 ..< 30:
      result.sock.readLine(line, timeout = 2500)
      hdr.add(line & "\n")
      if line.strip().len == 0: break
    if expectOk:
      check(hdr.contains("101 Switching Protocols"), "WS handshake returns 101, got: " & hdr)
      check(hdr.contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="), "WS handshake returns expected accept key")
    else:
      check(hdr.contains("403"), "WS handshake with bad token rejected: " & hdr)
  except CatchableError as e:
    if expectOk:
      check(false, "openWs failed: " & e.msg & " hdrSoFar=[" & hdr & "]")
    try: result.sock.close() except CatchableError: discard

proc sendWsText(c: WsTestConn, text: string) =
  c.sock.send(clientMaskedFrame(0x1, text))

proc sendHello(c: WsTestConn, cid: string) =
  sendWsText(c, $ %*{"type": "hello", "clientId": cid})

proc waitFor(cond: proc(): bool, timeoutMs = 2000): bool =
  var waited = 0
  while waited <= timeoutMs:
    if cond(): return true
    os.sleep(25)
    waited += 25
  result = cond()

block ws_server_and_bridge_end_to_end:
  let srv = newRemoteServer()
  srv.setRemoteThemeCss(":root{--bg:#112233;--surface:#223344;}")
  check(srv.start(preferredPort = 0), "chronos WS server starts on auto port")
  check(srv.isRunning() and srv.port > 0, "server running with assigned port " & $srv.port)

  # Use loopback for local HTTP checks so hairpin-to-LAN-IP routes intercepted by
  # transparent proxies on the host cannot hang the client.
  let baseOrigin = "http://127.0.0.1:" & $srv.port & "/"
  let u = baseOrigin & "?token=" & srv.token
  let qIdx = u.find('?')

  # HTTP auth checks
  check(httpGetStatus(baseOrigin).code == 403, "HTTP root without token returns 403")
  check(httpGetStatus(baseOrigin & "client.js").code == 403, "client.js without token returns 403")

  let page = httpGetStatus(u)
  check(page.code == 200 and page.body.contains("id=\"app\""), "HTML shell served with #app")
  check(page.body.contains("--surface:#223344;"), "HTML shell embeds theme CSS variables")
  check(page.body.contains("<script src=\"/client.js?token="), "HTML shell loads bundle via script src")

  let jsUrl = baseOrigin & "client.js?" & u[qIdx + 1 .. ^1]
  let jsResp2 = httpGetStatus(jsUrl)
  check(jsResp2.code == 200 and jsResp2.body.contains("WebSocket") and jsResp2.body.len > 50000,
        "embedded Nim->JS client bundle served (len " & $jsResp2.body.len & ")")

  # Invalid WS token rejected
  discard openWs(srv.port, "badtoken", expectOk = false)

  # Client 1 connects and says hello
  var c1 = openWs(srv.port, srv.token)
  check(srv.connectedClients() == 0, "no devices counted before hello")
  c1.sendHello("phone-A")
  check(waitFor(proc(): bool = srv.connectedClients() == 1), "one device counted after hello")
  # Drain the hello message from inbox
  var gotHello = false
  discard waitFor(proc(): bool =
    for m in srv.drainRemoteInbound():
      if m.clientId == "phone-A" and m.payload.contains("\"hello\""):
        gotHello = true
    gotHello
  , 500)
  check(gotHello, "hello forwarded to main-thread inbox")

  # Bridge outbound targeted to client 1
  srv.pushRemoteOutbound("{\"type\":\"toast\",\"message\":\"hi-from-bridge\"}", "phone-A")
  var recvFrame = readServerFrame(c1.sock)
  check(recvFrame.opcode == 1 and recvFrame.payload.contains("hi-from-bridge"),
        "targeted outbound JSON delivered over WS, got " & recvFrame.payload)

  # Ping/pong control frame over WS
  c1.sock.send(clientMaskedFrame(0x9, "abc-ping"))
  let pong = readServerFrame(c1.sock)
  check(pong.opcode == 0xA and pong.payload == "abc-ping", "WS ping receives matching pong")

  # Inbound bridge relay (phone -> main thread inbox)
  c1.sendWsText($ %*{"type": "projects.list", "query": "main"})
  var gotFilesQuery = false
  discard waitFor(proc(): bool =
    for m in srv.drainRemoteInbound():
      if m.clientId == "phone-A" and m.payload.contains("projects.list"):
        gotFilesQuery = true
    gotFilesQuery
  , 500)
  check(gotFilesQuery, "files.list command relayed to inbox with session clientId")

  # Same phone reconnects / opens another socket with same clientId -> count stays 1
  var c1b = openWs(srv.port, srv.token)
  c1b.sendHello("phone-A")
  os.sleep(150)
  check(srv.connectedClients() == 1, "same clientId over second connection still counts as 1 device")

  # An idle unauthenticated WS connection must not inflate device count
  var cIdle = openWs(srv.port, srv.token)
  os.sleep(80)
  check(srv.connectedClients() == 1, "unregistered WS connection not counted as device")

  # Second phone -> 2 devices; closing second phone drops back to 1
  var c2 = openWs(srv.port, srv.token)
  c2.sendHello("phone-B")
  check(waitFor(proc(): bool = srv.connectedClients() == 2), "second phone raises count to 2")
  c2.sock.close()
  check(waitFor(proc(): bool = srv.connectedClients() == 1), "closing phone-B socket returns count to 1")

  # Broadcast reaches both sockets of phone-A (count still 1)
  srv.pushRemoteOutbound("{\"type\":\"broadcast-check\"}")
  let b1 = readServerFrame(c1.sock)
  let b2 = readServerFrame(c1b.sock)
  check(b1.payload.contains("broadcast-check") and b2.payload.contains("broadcast-check"),
        "broadcast delivered to active sessions")

  cIdle.sock.close()
  c1.sock.close()
  c1b.sock.close()
  check(waitFor(proc(): bool = srv.connectedClients() == 0), "all sockets closed -> 0 devices")

  srv.stop()
  check(not srv.isRunning(), "server stops cleanly with previous WS clients")
  check(srv.start(preferredPort = 0), "server restarts cleanly")
  srv.stop()

block dialog_render_still_works:
  var m: FontMetrics
  let font = openFont("", 13, m)
  let dlg = newRemoteDialog(font)
  var toggles = 0
  dlg.onToggleServer = proc() = inc toggles
  dlg.show(1200, 800)
  dlg.updateState(true, "http://192.168.1.50:8765/?token=abcdef1234567890abcdef", "", 1)
  fills.setLen 0; drawn.setLen 0
  dlg.render(1200, 800)
  var darkModules = 0
  for f in fills:
    if f.c == color(20, 20, 25, 255): inc darkModules
  check(darkModules > 100, "dialog renders QR modules")
  check(drawn.anyIt(it.text.contains("Devices connected: 1")), "dialog shows connected device count 1")
  discard dlg.handleInput(Event(kind: KeyDownEvent, key: KeyEsc))
  check(not dlg.isVisible, "Esc closes dialog")

echo "All remote server and dialog tests passed!"
