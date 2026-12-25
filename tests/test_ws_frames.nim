## RFC 6455 frame helpers unit tests.

import std/[strutils]
import ../src/utils/ws_frames

proc check(cond: bool, msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

proc clientMaskedFrame(opcode: int, payload: string, fin = true, mask: array[4, int] = [0x11, 0x22, 0x33, 0x44]): string =
  result.add(char((if fin: 0x80 else: 0) or opcode))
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

check(wsAcceptKey("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=",
      "RFC 6455 sample handshake accept key")

block short_frame_roundtrip:
  var buf = clientMaskedFrame(0x1, "hello")
  let f = nextWsFrame(buf)
  check(f.status == wpsOk and f.opcode == 0x1 and f.fin and f.payload == "hello",
        "short masked text frame decoded")
  check(buf.len == 0, "consumed frame removed from buffer")

block medium_and_large_frames:
  let medium = repeat('a', 300)
  var buf1 = clientMaskedFrame(0x1, medium)
  let f1 = nextWsFrame(buf1)
  check(f1.status == wpsOk and f1.payload == medium, "16-bit extended length frame")

  let large = repeat('b', 70000)
  var buf2 = clientMaskedFrame(0x1, large)
  let f2 = nextWsFrame(buf2)
  check(f2.status == wpsOk and f2.payload.len == large.len and f2.payload == large,
        "64-bit extended length frame")

block partial_and_multiple_frames:
  let one = clientMaskedFrame(0x1, "one")
  let two = clientMaskedFrame(0x1, "two-two")
  var buf = (one & two)[0 ..< 3]
  check(nextWsFrame(buf).status == wpsNeedMore, "incomplete header reports need more")
  buf.add((one & two)[3 .. ^1])
  let p1 = nextWsFrame(buf)
  let p2 = nextWsFrame(buf)
  check(p1.status == wpsOk and p1.payload == "one", "first concatenated frame")
  check(p2.status == wpsOk and p2.payload == "two-two", "second concatenated frame")
  check(nextWsFrame(buf).status == wpsNeedMore, "empty buffer need more")

block protocol_and_size_limits:
  # Unmasked client frame must be rejected.
  var rawUnmasked = "\x81\x02hi"
  check(nextWsFrame(rawUnmasked).status == wpsProtocolError, "unmasked client frame rejected")

  # Control frame with extended length (>125 payload) is invalid.
  var bigControl = clientMaskedFrame(0x9, repeat('x', 130))
  check(nextWsFrame(bigControl).status == wpsProtocolError, "control frame >125 payload rejected")

  # Non-FIN control frame rejected.
  var fragPing = clientMaskedFrame(0x9, "a", fin = false)
  check(nextWsFrame(fragPing).status == wpsProtocolError, "fragmented control frame rejected")

  # Oversized declared length rejected without allocating body.
  var hugeHeader = "\x81\xFF\x00\x00\x00\x00\x02\x00\x00\x00"
  check(nextWsFrame(hugeHeader).status == wpsTooLarge, "oversized 64-bit frame length rejected")

block server_frame_encoding_lengths:
  for n in [0, 5, 125, 126, 300, 66000]:
    let text = repeat('z', n)
    let encoded = encodeWsFrame(0x1, text)
    check(ord(encoded[0]) == 0x81, "server frame FIN + text opcode")
    check((ord(encoded[1]) and 0x80) == 0, "server frame is unmasked")
    var expectedHdr = 2
    if n > 65535: expectedHdr = 10
    elif n > 125: expectedHdr = 4
    check(encoded.len == expectedHdr + n, "encoded frame length for payload " & $n)

echo "All ws_frames tests passed!"
