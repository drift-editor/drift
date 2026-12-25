## Embedded phone remote server on chronos (StreamServer).
## Serves token-gated HTML shell + embedded Nim->JS bundle on HTTP, and upgrades
## /ws to WebSocket (RFC 6455) for realtime bidirectional messaging.

import std/[json, locks, monotimes, net, os, random, strutils, tables, uri]
import chronos
import chronos/[transports/stream, transports/common]
import ../utils/ws_frames

type
  RemoteInboundMsg* = object
    clientId*: string
    payload*: string

  OutboxMsg = tuple[target: string, json: string]

  RemoteSharedObj = object
    lock: Lock
    stopFlag: bool
    bindPort: int
    boundPort: int
    state: int  # 0 stopped, 1 starting, 2 running, 3 failed
    token: string
    themeCss: string
    inbox: seq[RemoteInboundMsg]
    outbox: seq[OutboxMsg]
    activeClients: Table[string, int]

  RemoteServer* = ref object
    shared: ptr RemoteSharedObj
    thread: Thread[ptr RemoteSharedObj]
    threadActive: bool
    token*: string
    port*: int
    lanIp*: string

type WsSession = ref object
  id: int
  transp: StreamTransport
  clientId: string
  registered: bool
  closed: bool
  connectTick: int64
  wireQueue: seq[string]

var
  gSessions: seq[WsSession] = @[]
  gNextSessionId = 1

proc nowMs(): int64 {.inline.} =
  getMonoTime().ticks div 1_000_000

const EmbeddedClientJs = staticRead("../../resources/remote/client.js")

proc httpResponse(statusCode: string, contentType: string, body: string): string =
  "HTTP/1.1 " & statusCode & "\r\n" &
  "Content-Type: " & contentType & "\r\n" &
  "Content-Length: " & $body.len & "\r\n" &
  "Cache-Control: no-store\r\n" &
  "Connection: close\r\n\r\n" & body

proc buildHtmlShell(themeCss, token: string): string =
  "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">" &
  "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover\">" &
  "<title>Drift Remote</title><style>" & themeCss & "</style></head>" &
  "<body><div id=\"app\"></div>" &
  "<script src=\"/client.js?token=" & token & "\"></script></body></html>"

proc tokenFromTarget(target: string): string =
  let qIdx = target.find('?')
  if qIdx < 0:
    return ""
  for (k, v) in decodeQuery(target[qIdx + 1 .. ^1]):
    if k == "token":
      return v
  return ""

proc targetPath(target: string): string =
  let qIdx = target.find('?')
  if qIdx >= 0: target[0 ..< qIdx] else: target

proc wsAcceptResponse(clientKey: string): string =
  "HTTP/1.1 101 Switching Protocols\r\n" &
  "Upgrade: websocket\r\n" &
  "Connection: Upgrade\r\n" &
  "Sec-WebSocket-Accept: " & wsAcceptKey(clientKey) & "\r\n\r\n"

proc removeSession(sess: WsSession, sh: ptr RemoteSharedObj) {.gcsafe.} =
  {.cast(gcsafe).}:
    var kept: seq[WsSession] = @[]
    for item in gSessions:
      if item.id != sess.id:
        kept.add(item)
    gSessions = kept
  if sess.registered:
    withLock sh.lock:
      if sess.clientId in sh.activeClients:
        let c = sh.activeClients[sess.clientId] - 1
        if c <= 0: sh.activeClients.del(sess.clientId)
        else: sh.activeClients[sess.clientId] = c
      sess.registered = false
  sess.closed = true

proc sessionWriterLoop(sess: WsSession, sh: ptr RemoteSharedObj) {.async.} =
  while true:
    if sess.wireQueue.len > 0:
      let frame = sess.wireQueue[0]
      sess.wireQueue.delete(0)
      try:
        discard await sess.transp.write(frame)
      except CatchableError:
        break
    else:
      var stopped = false
      withLock(sh.lock): stopped = sh.stopFlag
      if stopped or sess.closed:
        break
      await sleepAsync(milliseconds(10))

proc pushInbound(sh: ptr RemoteSharedObj, msg: RemoteInboundMsg) =
  withLock sh.lock:
    if sh.inbox.len < 1000:
      sh.inbox.add(msg)

proc handleWsFrame(sess: WsSession, frame: WsParsedFrame, sh: ptr RemoteSharedObj): bool =
  ## Returns false when the session should close.
  case frame.opcode
  of 0x8:  # close
    sess.wireQueue.add(encodeWsFrame(0x8, ""))
    return false
  of 0x9:  # ping -> pong
    sess.wireQueue.add(encodeWsFrame(0xA, frame.payload))
    return true
  of 0xA:  # pong
    return true
  of 0x1:  # text
    if not sess.registered:
      try:
        let j = parseJson(frame.payload)
        if j.kind == JObject and j.getOrDefault("type").getStr() == "hello":
          let cid = j.getOrDefault("clientId").getStr()
          if cid.len > 0 and cid.len <= 128:
            sess.clientId = cid
            sess.registered = true
            withLock sh.lock:
              sh.activeClients[cid] = sh.activeClients.getOrDefault(cid, 0) + 1
            pushInbound(sh, RemoteInboundMsg(clientId: cid, payload: frame.payload))
            return true
        # Not a valid hello before registration: ignore quietly.
        return true
      except CatchableError:
        return true
    else:
      # Only forward JSON-ish object payloads to main thread.
      if frame.payload.len > 0 and frame.payload[0] == '{':
        pushInbound(sh, RemoteInboundMsg(clientId: sess.clientId, payload: frame.payload))
      return true
  else:
    return true

proc runWsSession(sess: WsSession, sh: ptr RemoteSharedObj, initialBytes: string) {.async.} =
  var frameBuf = initialBytes
  try:
    var chunk = newString(8192)
    var running = true
    while running and not sess.closed:
      # Process all complete frames currently buffered first.
      while frameBuf.len > 0 and running:
        let parsed = nextWsFrame(frameBuf)
        case parsed.status
        of wpsNeedMore: break
        of wpsOk:
          if parsed.opcode == 0x1 and not parsed.fin:
            running = false
            break
          running = handleWsFrame(sess, parsed, sh)
        of wpsProtocolError, wpsTooLarge:
          sess.wireQueue.add(encodeWsFrame(0x8, ""))
          running = false
      if not running or sess.closed:
        break
      # Enforce maximum idle unauthenticated handshake window (5s).
      let now = nowMs()
      if not sess.registered and now - sess.connectTick > 5000:
        break
      if frameBuf.len > WsMaxPayload + 64:
        break
      let n = await sess.transp.readOnce(addr chunk[0], chunk.len)
      if n <= 0:
        break
      frameBuf.add(chunk[0 ..< n])
  except CatchableError:
    discard
  finally:
    removeSession(sess, sh)
    try:
      await sess.transp.closeWait()
    except CatchableError:
      discard

proc pumpOutboundLoop(sh: ptr RemoteSharedObj) {.async.} =
  while true:
    var batch: seq[OutboxMsg] = @[]
    var stopped = false
    withLock sh.lock:
      batch = sh.outbox
      sh.outbox = @[]
      stopped = sh.stopFlag

    if stopped:
      {.cast(gcsafe).}:
        for s in gSessions:
          s.closed = true
          try: close(s.transp) except CatchableError: discard
      break

    for item in batch:
      let frame = encodeWsFrame(0x1, item.json)
      {.cast(gcsafe).}:
        for s in gSessions:
          if s.registered and not s.closed:
            if item.target.len == 0 or s.clientId == item.target:
              if s.wireQueue.len < 2000:
                s.wireQueue.add(frame)

    # Drop unregistered sockets that never sent hello within 5s.
    let now = nowMs()
    {.cast(gcsafe).}:
      var stale: seq[WsSession] = @[]
      for s in gSessions:
        if not s.registered and now - s.connectTick > 5000:
          stale.add(s)
      for s in stale:
        s.closed = true
        try: close(s.transp) except CatchableError: discard
      var keptSessions: seq[WsSession] = @[]
      for item in gSessions:
        if item.registered or not item.closed:
          keptSessions.add(item)
      gSessions = keptSessions

    await sleepAsync(milliseconds(15))

proc handleHttpOrUpgrade(sh: ptr RemoteSharedObj, transp: StreamTransport) {.async.} =
  var headerBuf = newStringOfCap(4096)
  var chunk = newString(2048)
  var headerEnd = -1
  try:
    while headerEnd < 0 and headerBuf.len < 32768:
      let n = await transp.readOnce(addr chunk[0], chunk.len)
      if n <= 0:
        return
      headerBuf.add(chunk[0 ..< n])
      headerEnd = headerBuf.find("\r\n\r\n")
    if headerEnd < 0:
      discard await transp.write(httpResponse("431 Request Header Fields Too Large", "text/plain; charset=utf-8", "Headers too large"))
      try: await transp.closeWait() except CatchableError: discard
      return
  except CatchableError:
    try: close(transp) except CatchableError: discard
    return

  let rawHeaders = headerBuf[0 ..< headerEnd]
  var restBytes = ""
  if headerBuf.len > headerEnd + 4:
    restBytes = headerBuf[headerEnd + 4 .. ^1]
  var lines = rawHeaders.split("\r\n")
  if lines.len == 0:
    try: close(transp) except CatchableError: discard
    return
  let reqParts = lines[0].split(' ')
  if reqParts.len < 2:
    try: close(transp) except CatchableError: discard
    return
  let target = reqParts[1]
  let path = targetPath(target)
  var headers = initTable[string, string]()
  for i in 1 ..< lines.len:
    let colonIdx = lines[i].find(':')
    if colonIdx > 0:
      headers[lines[i][0 ..< colonIdx].toLowerAscii().strip()] =
        lines[i][colonIdx + 1 .. ^1].strip()

  var token = ""
  var expectedToken = ""
  withLock sh.lock:
    token = tokenFromTarget(target)
    expectedToken = sh.token
  let authed = token.len > 0 and token == expectedToken

  if path == "/ws" and authed and
     headers.getOrDefault("upgrade", "").toLowerAscii() == "websocket" and
     headers.hasKey("sec-websocket-key"):
    try:
      discard await transp.write(wsAcceptResponse(headers["sec-websocket-key"]))
      inc gNextSessionId
      let sess = WsSession(
        id: gNextSessionId,
        transp: transp,
        clientId: "",
        registered: false,
        closed: false,
        connectTick: nowMs(),
        wireQueue: @[]
      )
      {.cast(gcsafe).}:
        gSessions.add(sess)
      asyncSpawn sessionWriterLoop(sess, sh)
      await runWsSession(sess, sh, restBytes)
      return
    except CatchableError:
      try: close(transp) except CatchableError: discard
      return

  var statusCode = "403 Forbidden"
  var contentType = "text/plain; charset=utf-8"
  var body = "Forbidden: invalid token"
  if not authed:
    discard
  elif path == "/" or path == "/index.html":
    statusCode = "200 OK"
    contentType = "text/html; charset=utf-8"
    var themeCss = ""
    withLock(sh.lock): themeCss = sh.themeCss
    body = buildHtmlShell(themeCss, expectedToken)
  elif path == "/client.js":
    statusCode = "200 OK"
    contentType = "application/javascript; charset=utf-8"
    body = EmbeddedClientJs
  elif path == "/favicon.ico":
    statusCode = "204 No Content"
    body = ""
  else:
    statusCode = "404 Not Found"
    body = "Not found"

  try:
    discard await transp.write(httpResponse(statusCode, contentType, body))
    await transp.closeWait()
  except CatchableError:
    try: close(transp) except CatchableError: discard


proc runServerLoop(sh: ptr RemoteSharedObj) {.async.} =
  var bindP = 0
  withLock(sh.lock): bindP = sh.bindPort
  var server: StreamServer = nil
  try:
    server = createStreamServer(initTAddress("0.0.0.0", bindP), flags = {ReuseAddr})
  except CatchableError:
    withLock(sh.lock): sh.state = 3
    return

  var boundP = bindP
  try:
    let local = server.localAddress()
    boundP = int(local.port)
  except CatchableError:
    discard

  withLock sh.lock:
    sh.boundPort = boundP
    sh.state = 2

  {.cast(gcsafe).}:
    gSessions = @[]
  asyncSpawn pumpOutboundLoop(sh)

  try:
    while true:
      var stop = false
      withLock(sh.lock): stop = sh.stopFlag
      if stop: break
      try:
        let acceptFut = server.accept()
        if await withTimeout(acceptFut, 200.milliseconds):
          let clientTransp = acceptFut.read()
          asyncSpawn handleHttpOrUpgrade(sh, clientTransp)
        else:
          await acceptFut.cancelAndWait()
      except CatchableError:
        await sleepAsync(milliseconds(10))
  except CatchableError:
    discard

  try: close(server) except CatchableError: discard
  {.cast(gcsafe).}:
    for s in gSessions:
      s.closed = true
      try: close(s.transp) except CatchableError: discard
  await sleepAsync(milliseconds(60))
  {.cast(gcsafe).}:
    gSessions = @[]
  withLock(sh.lock): sh.state = 0

proc serverThreadMain(sh: ptr RemoteSharedObj) {.thread.} =
  try:
    waitFor runServerLoop(sh)
  except CatchableError:
    withLock(sh.lock): sh.state = 3

proc getLanIp*(): string =
  try:
    let ip = $getPrimaryIPAddr()
    if ip.len > 0 and ':' notin ip and ip != "127.0.0.1":
      return ip
  except CatchableError:
    discard
  return "127.0.0.1"

proc generateToken(): string =
  try:
    let f = open("/dev/urandom", fmRead)
    if f != nil:
      var buf: array[12, uint8]
      let n = f.readBytes(buf, 0, 12)
      f.close()
      if n == 12:
        for b in buf:
          result.add(toHex(int(b), 2).toLowerAscii())
        return
  except CatchableError:
    discard
  randomize()
  let hexChars = "0123456789abcdef"
  for i in 0 ..< 24:
    result.add(hexChars[rand(hexChars.len - 1)])

proc newRemoteServer*(): RemoteServer =
  result = RemoteServer(shared: cast[ptr RemoteSharedObj](allocShared0(sizeof(RemoteSharedObj))),
                        token: "", port: 0, lanIp: "")
  initLock(result.shared.lock)
  result.shared.activeClients = initTable[string, int]()

proc isRunning*(srv: RemoteServer): bool =
  if srv == nil: return false
  var running = false
  withLock(srv.shared.lock):
    running = srv.threadActive and srv.shared.state == 2
  return running

proc url*(srv: RemoteServer): string =
  if not srv.isRunning(): return ""
  "http://" & srv.lanIp & ":" & $srv.port & "/?token=" & srv.token

proc connectedClients*(srv: RemoteServer): int =
  if not srv.isRunning(): return 0
  withLock(srv.shared.lock):
    result = srv.shared.activeClients.len

proc pushRemoteOutbound*(srv: RemoteServer, json: string, targetClientId = "") =
  if not srv.isRunning(): return
  withLock srv.shared.lock:
    if srv.shared.outbox.len < 4000:
      srv.shared.outbox.add((target: targetClientId, json: json))

proc drainRemoteInbound*(srv: RemoteServer): seq[RemoteInboundMsg] =
  result = @[]
  if not srv.isRunning(): return
  withLock srv.shared.lock:
    result = srv.shared.inbox
    srv.shared.inbox = @[]

proc setRemoteThemeCss*(srv: RemoteServer, css: string) =
  if srv == nil: return
  withLock srv.shared.lock:
    srv.shared.themeCss = css

proc start*(srv: RemoteServer; preferredPort = 0): bool =
  if srv.isRunning(): return true
  if srv.threadActive:
    withLock(srv.shared.lock): srv.shared.stopFlag = true
    joinThread(srv.thread)
    srv.threadActive = false
  let tok = generateToken()
  withLock srv.shared.lock:
    srv.shared.token = tok
    srv.shared.inbox = @[]
    srv.shared.outbox = @[]
    srv.shared.activeClients = initTable[string, int]()
    srv.shared.stopFlag = false
    srv.shared.bindPort = preferredPort
    srv.shared.state = 1
  srv.token = tok
  srv.lanIp = getLanIp()
  createThread(srv.thread, serverThreadMain, srv.shared)
  srv.threadActive = true
  for i in 0 ..< 150:
    var st = 0
    withLock(srv.shared.lock): st = srv.shared.state
    if st == 2:
      withLock(srv.shared.lock): srv.port = srv.shared.boundPort
      return true
    if st == 3:
      break
    sleep(10)
  return false

proc stop*(srv: RemoteServer) =
  if srv == nil: return
  if srv.threadActive:
    withLock(srv.shared.lock): srv.shared.stopFlag = true
    joinThread(srv.thread)
    srv.threadActive = false
  withLock srv.shared.lock:
    srv.shared.state = 0
    srv.shared.activeClients = initTable[string, int]()
  srv.port = 0
