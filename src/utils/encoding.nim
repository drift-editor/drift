## Text encoding detection, strict decoding, and re-encoding.
##
## Supported encodings: UTF-8 (with/without BOM), UTF-16 LE/BE, Latin-1, GBK.
## Decoding and encoding return actionable error messages rather than silently
## replacing or dropping bytes.

import std/[strutils, unicode]
import std/encodings as charsets

type
  DecodedFile* = object
    text*: string
    encoding*: string
    error*: string
    binary*: bool

const
  SupportedEncodings* = ["UTF-8", "UTF-8 BOM", "UTF-16 LE", "UTF-16 BE",
                         "Latin-1", "GBK"]

proc normalizeEncodingName*(name: string): string =
  let n = name.strip().toLowerAscii()
  case n
  of "", "auto": "auto"
  of "utf-8", "utf8", "utf-8 no bom", "utf-8-nobom": "UTF-8"
  of "utf-8 bom", "utf-8-bom", "utf8bom", "utf-8 with bom": "UTF-8 BOM"
  of "utf-16 le", "utf-16le", "utf-16-le", "utf16le": "UTF-16 LE"
  of "utf-16 be", "utf-16be", "utf-16-be", "utf16be": "UTF-16 BE"
  of "latin-1", "latin1", "iso-8859-1", "iso8859-1", "iso_8859-1": "Latin-1"
  of "gbk", "gb2312", "cp936", "windows-936", "ms936": "GBK"
  else: name.strip()

proc isSupportedEncoding*(name: string): bool =
  normalizeEncodingName(name) in SupportedEncodings

proc utf8ErrorPos(s: string): int =
  ## Byte offset of the first invalid UTF-8 sequence, or -1 if valid.
  var i = 0
  while i < s.len:
    let b0 = ord(s[i])
    if b0 < 0x80:
      inc i
      continue
    var need = 0
    var cp = 0
    if b0 >= 0xC2 and b0 <= 0xDF:
      need = 1
      cp = b0 and 0x1F
    elif b0 >= 0xE0 and b0 <= 0xEF:
      need = 2
      cp = b0 and 0x0F
    elif b0 >= 0xF0 and b0 <= 0xF4:
      need = 3
      cp = b0 and 0x07
    else:
      return i
    if i + need >= s.len:
      return i
    for k in 1 .. need:
      let b = ord(s[i + k])
      if (b and 0xC0) != 0x80:
        return i
      cp = (cp shl 6) or (b and 0x3F)
    if need == 2:
      if cp < 0x800 or (cp >= 0xD800 and cp <= 0xDFFF):
        return i
    elif need == 3:
      if cp < 0x10000 or cp > 0x10FFFF:
        return i
    i += need + 1
  -1

proc isValidUtf8*(s: string): bool =
  utf8ErrorPos(s) < 0

proc addUtf8Rune(dst: var string; cp: uint32) =
  if cp <= 0x7F'u32:
    dst.add chr(cp)
  elif cp <= 0x7FF'u32:
    dst.add chr(0xC0'u32 or (cp shr 6))
    dst.add chr(0x80'u32 or (cp and 0x3F'u32))
  elif cp <= 0xFFFF'u32:
    dst.add chr(0xE0'u32 or (cp shr 12))
    dst.add chr(0x80'u32 or ((cp shr 6) and 0x3F'u32))
    dst.add chr(0x80'u32 or (cp and 0x3F'u32))
  else:
    dst.add chr(0xF0'u32 or (cp shr 18))
    dst.add chr(0x80'u32 or ((cp shr 12) and 0x3F'u32))
    dst.add chr(0x80'u32 or ((cp shr 6) and 0x3F'u32))
    dst.add chr(0x80'u32 or (cp and 0x3F'u32))

proc decodeUtf8Rune(s: string; i: int; cp: var uint32): int =
  let b0 = ord(s[i])
  if b0 < 0x80:
    cp = uint32(b0)
    return 1
  elif b0 >= 0xC2 and b0 <= 0xDF and i + 1 < s.len:
    cp = (uint32(b0 and 0x1F) shl 6) or uint32(ord(s[i + 1]) and 0x3F)
    return 2
  elif b0 >= 0xE0 and b0 <= 0xEF and i + 2 < s.len:
    cp = (uint32(b0 and 0x0F) shl 12) or
         (uint32(ord(s[i + 1]) and 0x3F) shl 6) or
         uint32(ord(s[i + 2]) and 0x3F)
    return 3
  elif b0 >= 0xF0 and b0 <= 0xF4 and i + 3 < s.len:
    cp = (uint32(b0 and 0x07) shl 18) or
         (uint32(ord(s[i + 1]) and 0x3F) shl 12) or
         (uint32(ord(s[i + 2]) and 0x3F) shl 6) or
         uint32(ord(s[i + 3]) and 0x3F)
    return 4
  cp = 0xFFFD'u32
  1

proc decodeUtf8Strict(raw: string): tuple[text, error: string] =
  let bad = utf8ErrorPos(raw)
  if bad >= 0:
    return ("", "Invalid UTF-8 byte sequence at byte " & $bad)
  (raw, "")

proc decodeUtf16Strict(raw: string; littleEndian: bool; start: int):
                      tuple[text, error: string] =
  result.text = newStringOfCap(raw.len)
  var i = start
  template unitAt(pos: int): uint16 =
    if littleEndian:
      uint16(ord(raw[pos])) or (uint16(ord(raw[pos + 1])) shl 8)
    else:
      (uint16(ord(raw[pos])) shl 8) or uint16(ord(raw[pos + 1]))
  while i + 1 < raw.len:
    let unitPos = i
    let u = unitAt(i)
    i += 2
    var cp: uint32
    if u >= 0xD800'u16 and u <= 0xDBFF'u16:
      if i + 1 >= raw.len:
        return ("", "Truncated UTF-16 surrogate pair at byte " & $unitPos)
      let u2 = unitAt(i)
      if u2 < 0xDC00'u16 or u2 > 0xDFFF'u16:
        return ("", "Invalid UTF-16 surrogate pair at byte " & $unitPos)
      cp = 0x10000'u32 + ((uint32(u - 0xD800'u16)) shl 10) +
           uint32(u2 - 0xDC00'u16)
      i += 2
    elif u >= 0xDC00'u16 and u <= 0xDFFF'u16:
      return ("", "Unexpected UTF-16 low surrogate at byte " & $unitPos)
    else:
      cp = uint32(u)
    addUtf8Rune(result.text, cp)
  if i < raw.len:
    return ("", "Truncated UTF-16 code unit at byte " & $i)
  (result.text, "")

proc encodeUtf16Strict(text: string; littleEndian: bool):
                       tuple[data, error: string] =
  let bad = utf8ErrorPos(text)
  if bad >= 0:
    return ("", "Invalid UTF-8 in buffer at byte " & $bad)
  result.data = newStringOfCap(text.len * 2)
  template addUnit(u: uint16) =
    if littleEndian:
      result.data.add chr(u and 0xFF'u16)
      result.data.add chr(u shr 8)
    else:
      result.data.add chr(u shr 8)
      result.data.add chr(u and 0xFF'u16)
  var i = 0
  while i < text.len:
    var cp: uint32
    i += decodeUtf8Rune(text, i, cp)
    if cp > 0xFFFF'u32:
      let v = cp - 0x10000'u32
      addUnit(uint16(0xD800'u32 + (v shr 10)))
      addUnit(uint16(0xDC00'u32 + (v and 0x3FF'u32)))
    else:
      addUnit(uint16(cp))
  (result.data, "")

proc decodeLatin1(raw: string): string =
  result = newStringOfCap(raw.len * 2)
  for c in raw:
    addUtf8Rune(result, uint32(ord(c)))

proc encodeLatin1(text: string): tuple[data, error: string] =
  let bad = utf8ErrorPos(text)
  if bad >= 0:
    return ("", "Invalid UTF-8 in buffer at byte " & $bad)
  result.data = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    let pos = i
    var cp: uint32
    i += decodeUtf8Rune(text, i, cp)
    if cp > 0xFF'u32:
      return ("", "Character U+" & toHex(cp, 4) &
        " at byte " & $pos & " cannot be represented in Latin-1")
    result.data.add chr(cp)
  (result.data, "")

proc gbkErrorPos(raw: string): int =
  ## Structural GBK validation (lead/trail byte ranges) before conversion.
  var i = 0
  while i < raw.len:
    let b = ord(raw[i])
    if b < 0x80:
      inc i
    elif b >= 0x81 and b <= 0xFE:
      if i + 1 >= raw.len:
        return i
      let trail = ord(raw[i + 1])
      if trail < 0x40 or trail > 0xFE or trail == 0x7F:
        return i
      i += 2
    else:
      return i
  -1

proc decodeGbkStrict(raw: string): tuple[text, error: string] =
  let bad = gbkErrorPos(raw)
  if bad >= 0:
    return ("", "Invalid GBK byte sequence at byte " & $bad)
  var text = ""
  try:
    text = charsets.convert(raw, "UTF-8", "GBK")
  except charsets.EncodingError, OSError:
    return ("", "GBK decoding failed: unsupported or invalid byte sequence")
  let badUtf8 = utf8ErrorPos(text)
  if badUtf8 >= 0:
    return ("", "GBK decoding produced invalid UTF-8 at byte " & $badUtf8)
  (text, "")

proc firstDifferingRune(a, b: string): tuple[index: int; cp: uint32] =
  let ar = a.toRunes()
  let br = b.toRunes()
  for i in 0 ..< max(ar.len, br.len):
    let ca = if i < ar.len: uint32(ar[i]) else: 0xFFFD'u32
    let cb = if i < br.len: uint32(br[i]) else: 0xFFFD'u32
    if ca != cb:
      return (i, ca)
  (-1, 0'u32)

proc encodeGbkStrict(text: string): tuple[data, error: string] =
  let bad = utf8ErrorPos(text)
  if bad >= 0:
    return ("", "Invalid UTF-8 in buffer at byte " & $bad)
  var encoded = ""
  try:
    encoded = charsets.convert(text, "GBK", "UTF-8")
  except charsets.EncodingError, OSError:
    return ("", "GBK encoding failed: characters cannot be represented in GBK")
  let roundtrip = decodeGbkStrict(encoded)
  if roundtrip.error.len > 0 or roundtrip.text != text:
    let diff = firstDifferingRune(text, roundtrip.text)
    if diff.index >= 0:
      return ("", "Character U+" & toHex(diff.cp, 4) &
        " at character " & $diff.index & " cannot be represented in GBK")
    return ("", "Text cannot be represented in GBK")
  (encoded, "")

proc containsNul(s: string): bool =
  let check = min(s.len, 8192)
  for i in 0 ..< check:
    if s[i] == '\0': return true
  false

proc decodeFileBytes*(raw: string; encoding = "auto"): DecodedFile =
  ## Decode raw file bytes using an explicit encoding or auto-detection.
  result.encoding = normalizeEncodingName(encoding)
  let requested = result.encoding
  var text = ""
  var actual = requested

  if requested == "auto":
    if raw.len >= 3 and ord(raw[0]) == 0xEF and ord(raw[1]) == 0xBB and
       ord(raw[2]) == 0xBF:
      let decoded = decodeUtf8Strict(raw[3 .. ^1])
      if decoded.error.len > 0:
        result.error = "UTF-8 BOM: " & decoded.error
        result.encoding = "UTF-8 BOM"
        return
      result.text = decoded.text
      result.encoding = "UTF-8 BOM"
      result.binary = containsNul(result.text)
      return
    if raw.len >= 2 and ord(raw[0]) == 0xFF and ord(raw[1]) == 0xFE:
      let decoded = decodeUtf16Strict(raw, littleEndian = true, start = 2)
      result.encoding = "UTF-16 LE"
      if decoded.error.len > 0:
        result.error = decoded.error
        return
      result.text = decoded.text
      result.binary = containsNul(result.text)
      return
    if raw.len >= 2 and ord(raw[0]) == 0xFE and ord(raw[1]) == 0xFF:
      let decoded = decodeUtf16Strict(raw, littleEndian = false, start = 2)
      result.encoding = "UTF-16 BE"
      if decoded.error.len > 0:
        result.error = decoded.error
        return
      result.text = decoded.text
      result.binary = containsNul(result.text)
      return
    if containsNul(raw):
      result.encoding = "UTF-8"
      result.binary = true
      return
    if utf8ErrorPos(raw) < 0:
      result.text = raw
      result.encoding = "UTF-8"
      return
    if gbkErrorPos(raw) < 0:
      let decoded = decodeGbkStrict(raw)
      if decoded.error.len == 0:
        result.text = decoded.text
        result.encoding = "GBK"
        result.binary = containsNul(result.text)
        return
    result.text = decodeLatin1(raw)
    result.encoding = "Latin-1"
    result.binary = containsNul(result.text)
    return

  case requested
  of "UTF-8":
    let decoded = decodeUtf8Strict(raw)
    if decoded.error.len > 0:
      result.error = decoded.error
      return
    text = decoded.text
  of "UTF-8 BOM":
    var body = raw
    if body.len >= 3 and ord(body[0]) == 0xEF and ord(body[1]) == 0xBB and
       ord(body[2]) == 0xBF:
      body = body[3 .. ^1]
    let decoded = decodeUtf8Strict(body)
    if decoded.error.len > 0:
      result.error = decoded.error
      return
    text = decoded.text
  of "UTF-16 LE":
    var start = 0
    if raw.len >= 2 and ord(raw[0]) == 0xFF and ord(raw[1]) == 0xFE:
      start = 2
    let decoded = decodeUtf16Strict(raw, littleEndian = true, start = start)
    if decoded.error.len > 0:
      result.error = decoded.error
      return
    text = decoded.text
  of "UTF-16 BE":
    var start = 0
    if raw.len >= 2 and ord(raw[0]) == 0xFE and ord(raw[1]) == 0xFF:
      start = 2
    let decoded = decodeUtf16Strict(raw, littleEndian = false, start = start)
    if decoded.error.len > 0:
      result.error = decoded.error
      return
    text = decoded.text
  of "Latin-1":
    text = decodeLatin1(raw)
  of "GBK":
    let decoded = decodeGbkStrict(raw)
    if decoded.error.len > 0:
      result.error = decoded.error
      return
    text = decoded.text
  else:
    result.error = "Unsupported encoding: " & encoding
    return

  result.text = text
  result.encoding = requested
  result.binary = containsNul(text)

proc encodeTextBytes*(text, encoding: string; eol = "\L"):
                      tuple[data, error: string] =
  ## Encode internal UTF-8 text using the selected encoding and line ending.
  let enc = normalizeEncodingName(encoding)
  if enc notin SupportedEncodings:
    return ("", "Unsupported encoding: " & encoding)
  let withEol = if eol.len > 0 and eol != "\L":
    text.replace("\L", eol)
  else:
    text
  case enc
  of "UTF-8":
    let bad = utf8ErrorPos(withEol)
    if bad >= 0:
      return ("", "Invalid UTF-8 in buffer at byte " & $bad)
    (withEol, "")
  of "UTF-8 BOM":
    let bad = utf8ErrorPos(withEol)
    if bad >= 0:
      return ("", "Invalid UTF-8 in buffer at byte " & $bad)
    ("\xEF\xBB\xBF" & withEol, "")
  of "UTF-16 LE":
    let encoded = encodeUtf16Strict(withEol, littleEndian = true)
    if encoded.error.len > 0:
      return ("", encoded.error)
    ("\xFF\xFE" & encoded.data, "")
  of "UTF-16 BE":
    let encoded = encodeUtf16Strict(withEol, littleEndian = false)
    if encoded.error.len > 0:
      return ("", encoded.error)
    ("\xFE\xFF" & encoded.data, "")
  of "Latin-1":
    encodeLatin1(withEol)
  of "GBK":
    encodeGbkStrict(withEol)
  else:
    ("", "Unsupported encoding: " & encoding)
