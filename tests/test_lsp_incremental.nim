import std/[json, options, random, strutils, unittest]
import ../src/services/lsp_client
import ../src/core/types

proc byteOffsetAtLspPosition(text: string, pos: LSPPosition): int =
  var i = 0
  var line = 0
  var units = 0
  while i < text.len and line < pos.line:
    if text[i] == '\r':
      if i + 1 < text.len and text[i + 1] == '\n': i += 2 else: inc i
      inc line
      units = 0
    elif text[i] == '\n':
      inc i
      inc line
      units = 0
    else:
      inc i
  while i < text.len and units < pos.character and text[i] != '\n' and text[i] != '\r':
    let b = uint8(text[i])
    let width = if b < 0x80'u8: 1 elif b < 0xE0'u8: 2 elif b < 0xF0'u8: 3 else: 4
    units += (if width == 4: 2 else: 1)
    i += min(width, text.len - i)
  i

proc applyChange(text: string, edit: LSPTextEdit): string =
  let startByte = byteOffsetAtLspPosition(text, edit.range.start)
  let endByte = byteOffsetAtLspPosition(text, edit.range.`end`)
  doAssert startByte <= endByte and endByte <= text.len
  text[0 ..< startByte] & edit.newText & text[endByte .. ^1]

suite "LSP incremental sync":
  test "parses numeric and object textDocumentSync capabilities":
    assert parseTextDocumentSyncKind(%*{"textDocumentSync": 0}) == 0
    assert parseTextDocumentSyncKind(%*{"textDocumentSync": 1}) == 1
    assert parseTextDocumentSyncKind(%*{"textDocumentSync": 2}) == 2
    assert parseTextDocumentSyncKind(%*{"textDocumentSync": {"openClose": true, "change": 2}}) == 2
    assert parseTextDocumentSyncKind(%*{"textDocumentSync": {"openClose": true, "change": 1}}) == 1
    assert parseTextDocumentSyncKind(newJObject()) == 1

  test "computes minimal UTF-16 ranges and preserves CRLF":
    let identical = incrementalContentChange("same\n", "same\n")
    assert identical.isNone

    let inserted = incrementalContentChange("hello\nworld", "hello, world\nworld")
    assert inserted.isSome
    assert inserted.get().newText == ", world"
    assert applyChange("hello\nworld", inserted.get()) == "hello, world\nworld"
    assert inserted.get().range.start.line == 0
    assert inserted.get().range.start.character == 5

    let utf16 = incrementalContentChange("a😀b", "a😀Xb")
    assert utf16.isSome
    assert utf16.get().range.start.character == 3
    assert applyChange("a😀b", utf16.get()) == "a😀Xb"

    let crlf = incrementalContentChange("a\r\nb\r\nc", "a\r\nX\r\nc")
    assert crlf.isSome
    assert applyChange("a\r\nb\r\nc", crlf.get()) == "a\r\nX\r\nc"

  test "random Unicode and line-ending changes round-trip through range application":
    let pieces = ["a", "b", "\r\n", "\n", "\r", "é", "😀", "ĉ", "ũ", "¢", "€"]
    var rng = initRand(90210)
    for trial in 0 ..< 5000:
      var oldText = ""
      for k in 0 ..< rng.rand(12):
        oldText.add pieces[rng.rand(pieces.high)]
      var newText = oldText
      for editCount in 0 ..< rng.rand(3):
        let at = rng.rand(newText.len)
        var sliceStart = at
        while sliceStart > 0 and sliceStart < newText.len and (uint8(newText[sliceStart]) and 0xC0'u8) == 0x80'u8:
          dec sliceStart
        var sliceEnd = min(newText.len, sliceStart + rng.rand(5))
        while sliceEnd < newText.len and (uint8(newText[sliceEnd]) and 0xC0'u8) == 0x80'u8:
          inc sliceEnd
        let ins = pieces[rng.rand(pieces.high)]
        newText = newText[0 ..< sliceStart] & ins & newText[sliceEnd .. ^1]

      let editOpt = incrementalContentChange(oldText, newText)
      if oldText == newText:
        doAssert editOpt.isNone
      else:
        doAssert editOpt.isSome
        doAssert applyChange(oldText, editOpt.get()) == newText, "old=" & escape(oldText) & " new=" & escape(newText) & " applied=" & escape(applyChange(oldText, editOpt.get())) & " edit=" & $editOpt.get()
