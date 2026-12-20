## Encoding detection, decoding, conversion, and error handling tests.
import std/[os, times, strutils]
import uirelays/screen
import ../src/utils/encoding
import ../src/widgets/synedit

proc check(cond: bool; msg: string) =
  if not cond:
    echo "FAIL: ", msg
    quit(1)

# --- names ---
check normalizeEncodingName("utf8") == "UTF-8", "utf8 alias"
check normalizeEncodingName("UTF-8-BOM") == "UTF-8 BOM", "utf-8 bom alias"
check normalizeEncodingName("utf16le") == "UTF-16 LE", "utf16le alias"
check normalizeEncodingName("iso-8859-1") == "Latin-1", "latin1 alias"
check normalizeEncodingName("cp936") == "GBK", "gbk alias"
check normalizeEncodingName("auto") == "auto", "auto name"
check isSupportedEncoding("GBK") and not isSupportedEncoding("EBCDIC"), "supported list"

# --- UTF-8 BOM ---
block:
  const raw = "\xEF\xBB\xBFhello\r\n"
  let decoded = decodeFileBytes(raw, "auto")
  check decoded.error.len == 0, "UTF-8 BOM decodes"
  check decoded.text == "hello\r\n", "UTF-8 BOM stripped"
  check decoded.encoding == "UTF-8 BOM", "UTF-8 BOM recognized"
  let encoded = encodeTextBytes("hello\n", "UTF-8 BOM", "\r\n")
  check encoded.error.len == 0 and encoded.data == raw, "UTF-8 BOM round-trip"

# --- UTF-16 LE/BE and strict errors ---
block:
  const leBytes = "\xFF\xFE\x41\x00\x2D\x4E\x0D\x00\x0A\x00"  # A中\r\n
  let le = decodeFileBytes(leBytes, "auto")
  check le.error.len == 0 and le.text == "A中\r\n" and le.encoding == "UTF-16 LE",
        "UTF-16 LE decode"
  let leOut = encodeTextBytes("A中\n", "UTF-16 LE", "\r\n")
  check leOut.error.len == 0 and leOut.data == leBytes, "UTF-16 LE round-trip"

  const beBytes = "\xFE\xFF\x00\x41\x4E\x2D\x00\x0D\x00\x0A"  # A中\r\n
  let be = decodeFileBytes(beBytes, "auto")
  check be.error.len == 0 and be.text == "A中\r\n" and be.encoding == "UTF-16 BE",
        "UTF-16 BE decode"
  let beOut = encodeTextBytes("A中\n", "UTF-16 BE", "\r\n")
  check beOut.error.len == 0 and beOut.data == beBytes, "UTF-16 BE round-trip"

  let truncated = decodeFileBytes("\xFF\xFE\x41", "UTF-16 LE")
  check truncated.error.contains("Truncated UTF-16"), "odd UTF-16 bytes report error"
  let badSurrogate = decodeFileBytes("\xFF\xFE\x00\xD8\x41\x00", "UTF-16 LE")
  check badSurrogate.error.contains("surrogate"), "invalid surrogate reports error"

# --- Latin-1 ---
block:
  const raw = "caf\xE9\r\n"
  let decoded = decodeFileBytes(raw, "auto")
  check decoded.error.len == 0 and decoded.text == "café\r\n",
        "Latin-1 fallback decodes bytes"
  check decoded.encoding == "Latin-1", "Latin-1 fallback encoding recorded"
  let encoded = encodeTextBytes("café\n", "Latin-1", "\r\n")
  check encoded.error.len == 0 and encoded.data == raw, "Latin-1 round-trip"
  let unmappable = encodeTextBytes("中文", "Latin-1")
  check unmappable.error.contains("Latin-1") and unmappable.error.contains("U+"),
        "unmappable Latin-1 character reports actionable error"

# --- GBK ---
block:
  const gbkBytes = "\xD6\xD0\xCE\xC4"  # 中文
  let decoded = decodeFileBytes(gbkBytes, "GBK")
  check decoded.error.len == 0 and decoded.text == "中文", "explicit GBK decode"
  let auto = decodeFileBytes(gbkBytes, "auto")
  check auto.error.len == 0 and auto.text == "中文" and auto.encoding == "GBK",
        "GBK auto-detected for non-UTF-8 Chinese bytes"
  let encoded = encodeTextBytes("中文", "GBK")
  check encoded.error.len == 0 and encoded.data == gbkBytes, "GBK encode round-trip"
  let invalid = decodeFileBytes("\xD6\xD0\xCE", "GBK")
  check invalid.error.contains("Invalid GBK") and invalid.error.contains("byte"),
        "invalid GBK reports byte offset"
  let unmappable = encodeTextBytes("😀", "GBK")
  check unmappable.error.contains("GBK") and unmappable.error.contains("U+"),
        "unmappable GBK character reports actionable error"

# --- invalid UTF-8 BOM reports position ---
block:
  let bad = decodeFileBytes("\xEF\xBB\xBF\xFF", "auto")
  check bad.error.contains("Invalid UTF-8") and bad.error.contains("byte 0"),
        "invalid UTF-8 after BOM reports byte offset"
  let explicit = decodeFileBytes("\xC3\x28", "UTF-8")
  check explicit.error.contains("Invalid UTF-8") and explicit.error.contains("byte 0"),
        "strict UTF-8 reload error"

# --- SynEdit save/convert ---
block:
  let tmpDir = getTempDir() / "drift_encoding_test_" & $getTime().toUnix()
  createDir(tmpDir)
  let path = tmpDir / "sample.txt"
  const gbkBytes = "\xD6\xD0\xCE\xC4"
  writeFile(path, gbkBytes)

  var ed = createSynEdit(Font(1))
  ed.loadFromFile(path)
  check ed.fullText == "中文" and ed.encoding == "GBK", "SynEdit loads GBK file"

  # Encoding conversion must not touch the file until save; failures keep both
  # buffer and file intact.
  ed.encoding = "UTF-8"
  ed.saveToFile(path)
  check readFile(path) == "中文", "save writes UTF-8"

  ed.setText("中文")
  let convErr = ed.convertEncoding("Latin-1")
  check convErr.len > 0 and ed.encoding == "UTF-8",
        "failed conversion leaves encoding unchanged"
  check ed.convertEncoding("GBK") == "" and ed.encoding == "GBK",
        "conversion to GBK succeeds for Chinese text"
  ed.saveToFile(path)
  check readFile(path) == gbkBytes, "save after conversion writes GBK bytes"

  # Save failure (unmappable char) leaves the existing file untouched.
  writeFile(path, gbkBytes)
  ed.encoding = "Latin-1"
  var failed = false
  try:
    ed.saveToFile(path)
  except ValueError:
    failed = true
  check failed, "saving unmappable text raises ValueError"
  check readFile(path) == gbkBytes, "failed save does not modify target file"
  removeDir(tmpDir)

echo "All encoding tests passed!"
