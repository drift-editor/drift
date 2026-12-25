## Minimal RFC 6455 server-side WebSocket framing helpers (pure, socket-free).
## Client-to-server frames must be masked; server-to-client frames are unmasked.

{.push warning[Deprecated]: off.}
import std/[sha1, base64]
{.pop.}

const
  WsGuid* = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
  WsMaxPayload* = 12 * 1024 * 1024

type
  WsParseStatus* = enum
    wpsNeedMore
    wpsOk
    wpsProtocolError
    wpsTooLarge

  WsParsedFrame* = object
    status*: WsParseStatus
    opcode*: int
    fin*: bool
    payload*: string

proc wsAcceptKey*(clientKey: string): string =
  let digest = secureHash(clientKey & WsGuid)
  let rawBytes = cast[Sha1Digest](digest)
  var raw = ""
  raw.setLen(20)
  for i in 0 ..< 20:
    raw[i] = char(rawBytes[i])
  result = base64.encode(raw)

proc encodeWsFrame*(opcode: int, payload: string): string =
  result.add(char(0x80 or (opcode and 0x0F)))
  let n = payload.len
  if n <= 125:
    result.add(char(n))
  elif n <= 65535:
    result.add(char(126))
    result.add(char((n shr 8) and 0xFF))
    result.add(char(n and 0xFF))
  else:
    result.add(char(127))
    let nn = int64(n)
    for shift in countdown(56, 0, 8):
      result.add(char(int((nn shr shift) and 0xFF)))
  result.add(payload)

proc nextWsFrame*(buf: var string): WsParsedFrame =
  result = WsParsedFrame(status: wpsNeedMore, opcode: 0, fin: false, payload: "")
  if buf.len < 2:
    return
  let b0 = ord(buf[0])
  let b1 = ord(buf[1])
  let fin = (b0 and 0x80) != 0
  let opcode = b0 and 0x0F
  let masked = (b1 and 0x80) != 0
  if (b0 and 0x70) != 0 or not masked:
    result.status = wpsProtocolError
    return

  var payloadLen = b1 and 0x7F
  var headerLen = 2
  if payloadLen == 126:
    if buf.len < 4:
      return
    payloadLen = (ord(buf[2]) shl 8) or ord(buf[3])
    headerLen = 4
  elif payloadLen == 127:
    if buf.len < 10:
      return
    var big = int64(0)
    for i in 0 ..< 8:
      let octet = ord(buf[2 + i])
      if i == 0 and (octet and 0x80) != 0:
        result.status = wpsProtocolError
        return
      big = (big shl 8) or int64(octet)
      if big > int64(WsMaxPayload):
        result.status = wpsTooLarge
        return
    payloadLen = int(big)
    headerLen = 10

  if payloadLen > WsMaxPayload:
    result.status = wpsTooLarge
    return
  if opcode >= 8 and (not fin or payloadLen > 125):
    result.status = wpsProtocolError
    return
  if opcode notin {0x0, 0x1, 0x2, 0x8, 0x9, 0xA}:
    result.status = wpsProtocolError
    return

  let totalLen = headerLen + 4 + payloadLen
  if buf.len < totalLen:
    return

  let maskStart = headerLen
  let dataStart = headerLen + 4
  result.payload = newStringOfCap(payloadLen)
  result.payload.setLen(payloadLen)
  for i in 0 ..< payloadLen:
    let m = ord(buf[maskStart + (i and 3)])
    result.payload[i] = char(ord(buf[dataStart + i]) xor m)
  result.opcode = opcode
  result.fin = fin
  result.status = wpsOk
  if totalLen < buf.len:
    buf = buf[totalLen .. ^1]
  else:
    buf.setLen(0)
