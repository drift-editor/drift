## Document Model
## Persistent text storage and immutable snapshots backed by thetos.

import std/[strutils, strformat, deques]
import thetos/[flexstr, measuredvec, atom]
import types, errors
import ../utils/text
export errors.Result, errors.ok, errors.err, errors.isOk, errors.isErr
export flexstr, atom

type
  LineSpan = object
    contentBytes: int
    endingBytes: int

  LineMeasure = object
    bytes: int
    characters: int
    lines: int

  DocSnapshot* = object
    rope: FlexStr
    index: MeasuredVec[LineSpan, LineMeasure]
    revision: int

  EditTransition = object
    before: DocSnapshot
    after: DocSnapshot
    beforeCursor: CursorPos
    afterCursor: CursorPos
    beforeModified: bool

  Document* = ref object
    current: DocSnapshot
    metadata*: DocumentMetadata
    undoStack: Deque[EditTransition]
    redoStack: Deque[EditTransition]
    maxUndoSize*: int
    isModified*: bool
    version*: int
    hasTrailingNewline*: bool
    textCache: string
    textCacheValid: bool
    published: AtomRef[DocSnapshot]

proc `+`(a, b: LineMeasure): LineMeasure =
  LineMeasure(
    bytes: a.bytes + b.bytes,
    characters: a.characters + b.characters,
    lines: a.lines + b.lines
  )

proc measure(span: LineSpan): LineMeasure =
  LineMeasure(
    bytes: span.contentBytes + span.endingBytes,
    characters: span.contentBytes,
    lines: 1
  )

proc lineEndingText(ending: LineEnding): string =
  case ending
  of leLf: "\n"
  of leCrLf: "\r\n"
  of leCr: "\r"

proc spansFromText(text: string, hasFollowingLine: bool = false): seq[LineSpan] =
  result = @[]
  var i = 0
  var lineStart = 0
  while i < text.len:
    if text[i] == '\n':
      result.add(LineSpan(contentBytes: i - lineStart, endingBytes: 1))
      inc i
      lineStart = i
    elif text[i] == '\r':
      if i + 1 < text.len and text[i + 1] == '\n':
        result.add(LineSpan(contentBytes: i - lineStart, endingBytes: 2))
        i += 2
      else:
        result.add(LineSpan(contentBytes: i - lineStart, endingBytes: 1))
        inc i
      lineStart = i
    else:
      inc i
  if text.len > lineStart or not hasFollowingLine:
    result.add(LineSpan(contentBytes: text.len - lineStart, endingBytes: 0))

proc buildSnapshot(text: string, revision: int): DocSnapshot =
  DocSnapshot(
    rope: toFlexStr(text),
    index: toMeasuredVec[LineSpan, LineMeasure](spansFromText(text)),
    revision: revision
  )

proc lineStartOffset(index: MeasuredVec[LineSpan, LineMeasure], lineNum: int): int =
  index.sumBefore(lineNum).bytes

proc lineStartOffset(snap: DocSnapshot, lineNum: int): int =
  lineStartOffset(snap.index, lineNum)

proc lineAtByteOffset(snap: DocSnapshot, byteOffset: int): int =
  let found = snap.index.seek(proc(sum: LineMeasure): bool = sum.bytes > byteOffset)
  min(found.index, snap.index.len - 1)

proc isValidPosition*(snap: DocSnapshot, pos: CursorPos): bool =
  pos.line >= 0 and pos.line < snap.index.len and
    pos.col >= 0 and pos.col <= snap.index[pos.line].contentBytes

proc lineCount*(snap: DocSnapshot): int =
  snap.index.len

proc lineLength*(snap: DocSnapshot, lineNum: int): int =
  if lineNum >= 0 and lineNum < snap.index.len:
    snap.index[lineNum].contentBytes
  else:
    0

proc totalLength*(snap: DocSnapshot): int =
  snap.rope.len

proc text*(snap: DocSnapshot): FlexStr =
  snap.rope

proc getFullText*(snap: DocSnapshot): string =
  $snap.rope

proc getLine*(snap: DocSnapshot, lineNum: int): Result[string] =
  if lineNum < 0 or lineNum >= snap.index.len:
    return err[string](newError(ecLineOutOfBounds,
      &"Line {lineNum} out of bounds (0..{snap.index.len-1})"))
  let start = lineStartOffset(snap.index, lineNum)
  let length = snap.index[lineNum].contentBytes
  if length == 0:
    return ok("")
  ok($snap.rope[start ..< start + length])

proc offsetAt(snap: DocSnapshot, pos: CursorPos): int =
  lineStartOffset(snap.index, pos.line) + pos.col

proc getTextRange*(snap: DocSnapshot, start, finish: CursorPos): Result[string] =
  if not snap.isValidPosition(start) or not snap.isValidPosition(finish):
    return err[string](invalidPosition((start, finish)))
  let (s, f) = if finish < start: (finish, start) else: (start, finish)
  let firstByte = snap.offsetAt(s)
  let lastByte = snap.offsetAt(f)
  if firstByte == lastByte:
    return ok("")
  ok($snap.rope[firstByte ..< lastByte])

proc version*(snap: DocSnapshot): int =
  snap.revision

proc sameContent*(a, b: DocSnapshot): bool =
  a.rope == b.rope

proc lineCount*(doc: Document): int = doc.current.lineCount()

proc totalLength*(doc: Document): int = doc.current.totalLength()

proc isEmpty*(doc: Document): bool =
  doc.current.rope.len == 0

proc lineLength*(doc: Document, lineNum: int): int =
  doc.current.lineLength(lineNum)

proc getLine*(doc: Document, lineNum: int): Result[string] =
  doc.current.getLine(lineNum)

proc isValidPosition*(doc: Document, pos: CursorPos): bool =
  doc.current.isValidPosition(pos)

proc getTextRange*(doc: Document, start, finish: CursorPos): Result[string] =
  doc.current.getTextRange(start, finish)

proc getFullText*(doc: Document): string =
  if not doc.textCacheValid:
    doc.textCache = doc.current.getFullText()
    doc.textCacheValid = true
  doc.textCache

proc getCharacterCount*(doc: Document): int =
  doc.current.index.total.characters

proc getWordCount*(doc: Document): int =
  let text = doc.getFullText()
  var count = 0
  var inWord = false
  for c in text:
    if c.isAlphaNumeric:
      if not inWord:
        count.inc()
        inWord = true
    else:
      inWord = false
  count

proc snapshot*(doc: Document): DocSnapshot =
  doc.current

proc snapshotAtom*(doc: Document): AtomRef[DocSnapshot] =
  ## Handle for lock-free cross-thread loads; workers must not touch `doc` itself.
  doc.published

proc syncPublished(doc: Document) =
  doc.hasTrailingNewline = doc.current.rope.len > 0 and
    (doc.current.rope[^1] == '\n' or doc.current.rope[^1] == '\r')
  doc.textCacheValid = false
  doc.published.store(doc.current)

proc applySnapshot(doc: Document, snap: DocSnapshot, modified: bool) =
  doc.current = snap
  doc.isModified = modified
  doc.version.inc()
  doc.current.revision = doc.version
  doc.syncPublished()

proc commitTransition(doc: Document, before: DocSnapshot, beforeCursor: CursorPos,
                      afterRope: FlexStr, afterIndex: MeasuredVec[LineSpan, LineMeasure],
                      afterCursor: CursorPos) =
  let transition = EditTransition(
    before: before,
    after: DocSnapshot(rope: afterRope, index: afterIndex, revision: doc.version + 1),
    beforeCursor: beforeCursor,
    afterCursor: afterCursor,
    beforeModified: doc.isModified
  )
  doc.undoStack.addLast(transition)
  while doc.undoStack.len > max(0, doc.maxUndoSize):
    discard doc.undoStack.popFirst()
  doc.redoStack.clear()
  doc.isModified = true
  doc.version.inc()
  doc.current = transition.after
  doc.current.revision = doc.version
  doc.syncPublished()

proc rebuildLineSpan(snap: DocSnapshot, startByte, endByte: int,
                     newRope: FlexStr, replacementLen: int):
                     MeasuredVec[LineSpan, LineMeasure] =
  let firstLine = snap.lineAtByteOffset(startByte)
  let lastLine = snap.lineAtByteOffset(endByte)
  let spanStart = snap.lineStartOffset(firstLine)
  let spanEnd = if lastLine + 1 < snap.index.len:
      snap.lineStartOffset(lastLine + 1)
    else:
      snap.rope.len
  let newSpanEnd = spanEnd + replacementLen - (endByte - startByte)
  let spanText = if newSpanEnd > spanStart:
      $newRope[spanStart ..< newSpanEnd]
    else:
      ""
  let replacementSpans = spansFromText(spanText, lastLine + 1 < snap.index.len)
  result = snap.index.splice(firstLine, lastLine - firstLine + 1, replacementSpans)

proc applyByteEdit(doc: Document, startByte, endByte: int, text: string,
                   undoCursor, redoCursor: CursorPos): string =
  let before = doc.current
  result = if endByte > startByte:
      $before.rope[startByte ..< endByte]
    else:
      ""
  let newRope = before.rope.replace(startByte ..< endByte, text)
  let rebuilt = before.rebuildLineSpan(startByte, endByte, newRope, text.len)
  doc.commitTransition(before, undoCursor, newRope, rebuilt, redoCursor)

proc newDocument*(content: string = "", metadata: DocumentMetadata = defaultMetadata()): Document =
  result = Document(
    current: buildSnapshot(content, 0),
    metadata: metadata,
    undoStack: initDeque[EditTransition](),
    redoStack: initDeque[EditTransition](),
    maxUndoSize: 1000,
    isModified: false,
    version: 0
  )
  result.published = newAtomRef(result.current)
  result.hasTrailingNewline = content.len > 0 and (content[^1] == '\n' or content[^1] == '\r')

proc newDocumentFromLines*(lines: seq[string], metadata: DocumentMetadata = defaultMetadata()): Document =
  let source = if lines.len == 0: "" else: lines.join(metadata.lineEnding.lineEndingText)
  newDocument(source, metadata)

proc insertText*(doc: Document, pos: CursorPos, text: string): Result[CursorPos] =
  if not doc.isValidPosition(pos):
    return err[CursorPos](invalidPosition(pos))
  if text.len == 0:
    return ok(pos)
  let startByte = doc.current.offsetAt(pos)
  let insertedLines = text.splitLinesKeep()
  let finalPos = if insertedLines.len == 1:
      CursorPos(line: pos.line, col: pos.col + text.len)
    else:
      CursorPos(line: pos.line + insertedLines.len - 1, col: insertedLines[^1].len)
  discard doc.applyByteEdit(startByte, startByte, text, pos, finalPos)
  ok(finalPos)

proc deleteRange*(doc: Document, start, finish: CursorPos): Result[string] =
  if not doc.isValidPosition(start) or not doc.isValidPosition(finish):
    return err[string](invalidPosition((start, finish)))
  let (s, f) = if finish < start: (finish, start) else: (start, finish)
  let firstByte = doc.current.offsetAt(s)
  let lastByte = doc.current.offsetAt(f)
  if firstByte == lastByte:
    return ok("")
  let deleted = doc.applyByteEdit(firstByte, lastByte, "", s, s)
  ok(deleted)

proc replaceRange*(doc: Document, start, finish: CursorPos, text: string): Result[CursorPos] =
  if not doc.isValidPosition(start) or not doc.isValidPosition(finish):
    return err[CursorPos](invalidPosition((start, finish)))
  let (s, f) = if finish < start: (finish, start) else: (start, finish)
  let firstByte = doc.current.offsetAt(s)
  let lastByte = doc.current.offsetAt(f)
  let insertedLines = text.splitLinesKeep()
  let finalPos = if insertedLines.len == 1:
      CursorPos(line: s.line, col: s.col + text.len)
    else:
      CursorPos(line: s.line + insertedLines.len - 1, col: insertedLines[^1].len)
  if firstByte == lastByte and text.len == 0:
    return ok(s)
  discard doc.applyByteEdit(firstByte, lastByte, text, s, finalPos)
  ok(finalPos)

proc insertLine*(doc: Document, lineNum: int, content: string = ""): Result[bool] =
  if lineNum < 0 or lineNum > doc.lineCount:
    return err[bool](invalidPosition(CursorPos(line: lineNum, col: 0)))
  let sep = doc.metadata.lineEnding.lineEndingText
  if lineNum < doc.lineCount:
    let startByte = doc.current.lineStartOffset(lineNum)
    discard doc.applyByteEdit(startByte, startByte, content & sep,
      CursorPos(line: lineNum, col: 0), CursorPos(line: lineNum, col: 0))
  else:
    let startByte = doc.current.rope.len
    discard doc.applyByteEdit(startByte, startByte, sep & content,
      CursorPos(line: max(0, doc.lineCount - 1), col: 0),
      CursorPos(line: lineNum, col: content.len))
  ok(true)

proc deleteLine*(doc: Document, lineNum: int): Result[string] =
  if lineNum < 0 or lineNum >= doc.lineCount:
    return err[string](newError(ecLineOutOfBounds, &"Cannot delete line {lineNum}"))
  let content = doc.getLine(lineNum).value
  var firstByte, lastByte: int
  if lineNum < doc.lineCount - 1:
    firstByte = doc.current.lineStartOffset(lineNum)
    lastByte = doc.current.lineStartOffset(lineNum + 1)
  elif lineNum > 0:
    let prevLine = lineNum - 1
    firstByte = doc.current.lineStartOffset(prevLine) +
      doc.current.index[prevLine].contentBytes
    lastByte = doc.current.lineStartOffset(lineNum) +
      doc.current.index[lineNum].contentBytes
  else:
    firstByte = 0
    lastByte = doc.current.index[0].contentBytes
  let undoCursor = if lineNum < doc.lineCount - 1 or lineNum == 0:
      CursorPos(line: lineNum, col: 0)
    else:
      CursorPos(line: lineNum - 1, col: doc.lineLength(lineNum - 1))
  discard doc.applyByteEdit(firstByte, lastByte, "",
    undoCursor, undoCursor)
  ok(content)

proc canUndo*(doc: Document): bool = doc.undoStack.len > 0
proc canRedo*(doc: Document): bool = doc.redoStack.len > 0

proc undo*(doc: Document): Result[CursorPos] =
  if not doc.canUndo:
    return err[CursorPos](newError(ecInvalidState, "Nothing to undo"))
  let transition = doc.undoStack.popLast()
  doc.redoStack.addLast(transition)
  doc.applySnapshot(transition.before, transition.beforeModified)
  ok(transition.beforeCursor)

proc redo*(doc: Document): Result[CursorPos] =
  if not doc.canRedo:
    return err[CursorPos](newError(ecInvalidState, "Nothing to redo"))
  let transition = doc.redoStack.popLast()
  doc.undoStack.addLast(transition)
  doc.applySnapshot(transition.after, true)
  ok(transition.afterCursor)

proc getWordAt*(doc: Document, pos: CursorPos): tuple[start, finish: CursorPos, word: string] =
  let lineResult = doc.getLine(pos.line)
  if lineResult.isErr:
    return (pos, pos, "")

  let line = lineResult.value
  if pos.col < 0 or pos.col > line.len:
    return (pos, pos, "")

  var startCol = pos.col
  var endCol = pos.col

  const WordChars = {'a'..'z', 'A'..'Z', '0'..'9', '_'}

  while startCol > 0 and line[startCol - 1] in WordChars:
    startCol.dec()

  while endCol < line.len and line[endCol] in WordChars:
    endCol.inc()

  let word = line[startCol ..< endCol]
  let startPos = CursorPos(line: pos.line, col: startCol)
  let endPos = CursorPos(line: pos.line, col: endCol)

  (startPos, endPos, word)

proc getLineIndent*(doc: Document, lineNum: int): int =
  let lineResult = doc.getLine(lineNum)
  if lineResult.isErr:
    return 0

  let line = lineResult.value
  var indent = 0
  for c in line:
    if c == ' ':
      indent.inc()
    elif c == '\t':
      indent += doc.metadata.tabSize
    else:
      break
  indent

proc getStats*(doc: Document): DocumentStats =
  DocumentStats(
    lineCount: doc.lineCount(),
    characterCount: doc.getCharacterCount(),
    wordCount: doc.getWordCount(),
    nonWhitespaceCharCount: doc.getCharacterCount()
  )
