import std/[random, strutils, typedthreads, unittest]
import thetos/atom
import ../../src/core/[types, document, errors]

proc refLineStart(text: string, line: int): int =
  var curLine = 0
  var i = 0
  while curLine < line and i < text.len:
    if text[i] == '\n':
      inc curLine
    inc i
  i

proc refOffset(text: string, pos: CursorPos): int =
  refLineStart(text, pos.line) + pos.col

type LoadArgs = tuple[a: AtomRef[DocSnapshot], expected: string]

proc workerLoads(args: LoadArgs) {.thread.} =
  let snap = args.a.load()
  assert snap.getFullText() == args.expected

suite "Persistent document snapshots":
  test "snapshots stay immutable across edits, undo, and threads":
    let doc = newDocument("hello\nworld")
    let first = doc.snapshot()
    let published = doc.snapshotAtom()
    discard doc.insertText(CursorPos(line: 1, col: 5), "!\nsecond")
    assert first.getFullText() == "hello\nworld"
    assert first.lineCount == 2
    assert first.getLine(1).value == "world"
    assert doc.getFullText() == "hello\nworld!\nsecond"
    assert not sameContent(first, doc.snapshot())

    let oldSnap = published.load()
    assert oldSnap.getFullText() == "hello\nworld!\nsecond"
    discard doc.deleteRange(CursorPos(line: 0, col: 1), CursorPos(line: 1, col: 3))
    var t: Thread[LoadArgs]
    createThread(t, workerLoads, (published, doc.getFullText()))
    joinThread(t)
    discard oldSnap

  test "undo and redo switch snapshots without reapplying inverse text":
    let doc = newDocument("abc\ndef")
    let pos = doc.insertText(CursorPos(line: 0, col: 3), "X\nY").value
    assert pos == CursorPos(line: 1, col: 1)
    assert doc.getFullText() == "abcX\nY\ndef"
    let afterInsert = doc.getFullText()

    assert doc.undo().isOk
    assert doc.getFullText() == "abc\ndef"
    assert doc.canRedo
    assert doc.redo().isOk
    assert doc.getFullText() == afterInsert

    let replaced = doc.replaceRange(CursorPos(line: 1, col: 0), CursorPos(line: 2, col: 1), "z")
    assert replaced.isOk and replaced.value == CursorPos(line: 1, col: 1)
    assert doc.getFullText() == "abcX\nzef"
    assert doc.undo().isOk
    assert doc.getFullText() == afterInsert
    assert doc.redo().isOk
    assert doc.getFullText() == "abcX\nzef"

  test "mixed line endings keep exact text and line lengths":
    let doc = newDocument("a\r\nb\rc\n", defaultMetadata())
    assert doc.lineCount == 4
    assert doc.totalLength == "a\r\nb\rc\n".len
    assert doc.getFullText() == "a\r\nb\rc\n"
    assert doc.getLine(0).value == "a"
    assert doc.getLine(1).value == "b"
    assert doc.getLine(2).value == "c"
    assert doc.getTextRange(CursorPos(line: 0, col: 1), CursorPos(line: 2, col: 1)).value == "\r\nb\rc"
    discard doc.replaceRange(CursorPos(line: 0, col: 1), CursorPos(line: 2, col: 1), "|")
    assert doc.getFullText() == "a|\n"
    assert doc.lineCount == 2
    assert doc.totalLength == 3
    assert doc.undo().isOk
    assert doc.getFullText() == "a\r\nb\rc\n"

  test "bounded undo deque drops oldest entries":
    let doc = newDocument("")
    doc.maxUndoSize = 3
    for i in 0 ..< 10:
      discard doc.insertText(CursorPos(line: 0, col: doc.lineLength(0)), $i)
    for i in 0 ..< 3:
      assert doc.undo().isOk
    assert not doc.canUndo
    assert doc.getFullText() == "0123456"

  test "randomized line edits match string model":
    var rng = initRand(12345)
    let alphabet = ["a", "b", "c", "\n", "xy"]
    for trial in 0 ..< 30:
      var model = "start\nline2"
      let doc = newDocument(model)
      for step in 0 ..< 150:
        let modelBefore = model
        let lines = model.split('\n')
        var lineA = rng.rand(lines.high)
        var colA = rng.rand(lines[lineA].len)
        var lineB = rng.rand(lines.high)
        var colB = rng.rand(lines[lineB].len)
        if (lineB < lineA) or (lineB == lineA and colB < colA):
          swap(lineA, lineB)
          swap(colA, colB)
        let op = rng.rand(8)
        case op
        of 0, 1:
          var text = ""
          for k in 0 ..< rng.rand(3):
            text.add alphabet[rng.rand(alphabet.high)]
          let res = doc.insertText(CursorPos(line: lineA, col: colA), text)
          doAssert res.isOk
          let p = CursorPos(line: lineA, col: colA)
          model = model[0 ..< refOffset(model, p)] & text & model[refOffset(model, p) .. ^1]
        of 2, 3, 4:
          let s = CursorPos(line: lineA, col: colA)
          let f = CursorPos(line: lineB, col: colB)
          let res = doc.deleteRange(s, f)
          doAssert res.isOk
          model = model[0 ..< refOffset(model, s)] & model[refOffset(model, f) .. ^1]
        of 5:
          var text = ""
          for k in 0 ..< rng.rand(3):
            text.add alphabet[rng.rand(alphabet.high)]
          let s = CursorPos(line: lineA, col: colA)
          let f = CursorPos(line: lineB, col: colB)
          let res = doc.replaceRange(s, f, text)
          doAssert res.isOk
          model = model[0 ..< refOffset(model, s)] & text & model[refOffset(model, f) .. ^1]
        of 6:
          let insertAt = rng.rand(lines.len)
          let content = alphabet[rng.rand(alphabet.high)].replace("\n", "")
          doAssert doc.insertLine(insertAt, content).isOk
          var modelLines = model.split('\n')
          modelLines.insert(content, insertAt)
          model = modelLines.join("\n")
        else:
          let deleteAt = rng.rand(lines.high)
          doAssert doc.deleteLine(deleteAt).isOk
          var modelLines = model.split('\n')
          modelLines.delete(deleteAt)
          if modelLines.len == 0:
            modelLines.add("")
          model = modelLines.join("\n")

        doAssert doc.getFullText() == model, "model mismatch at trial " & $trial & " step " & $step
        let expectedLines = model.split('\n')
        doAssert doc.lineCount == expectedLines.len, "lineCount mismatch trial=" & $trial & " step=" & $step & " op=" & $op & " model=" & $repr(model) & " docLines=" & $doc.lineCount & " expectedLines=" & $expectedLines.len
        doAssert doc.totalLength == model.len
        for lineIdx, expectedLine in expectedLines:
          doAssert doc.getLine(lineIdx).value == expectedLine
          doAssert doc.lineLength(lineIdx) == expectedLine.len

        if rng.rand(15) == 0 and model != modelBefore and doc.canUndo:
          doAssert doc.undo().isOk
          doAssert doc.getFullText() == modelBefore, "undo mismatch"
          doAssert doc.redo().isOk
          doAssert doc.getFullText() == model, "redo mismatch"
