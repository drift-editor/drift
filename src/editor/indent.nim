## Language-aware smart indentation hook for SynEdit.
##
## SynEdit invokes this when Enter is pressed and smartIndent is enabled.
## Keeping the policy here lets Drift evolve per-language rules without
## changing the editor widget.

import std/strutils
import ../widgets/synedit

const OutdentKeywords = ["return", "break", "continue", "raise"]

proc leadingWhitespace(line: string): string =
  for c in line:
    if c == ' ' or c == '\t': result.add c
    else: break

proc firstWord(line: string): string =
  let stripped = line.strip(leading = true, trailing = false)
  for c in stripped:
    if c.isAlphaNumeric or c == '_': result.add c
    else: break

proc computeDriftIndent*(ctx: IndentContext): string =
  result = leadingWhitespace(ctx.lineText)
  let limit = clamp(ctx.cursorOffset, 0, ctx.lineText.len)
  let beforeCursor = ctx.lineText[0 ..< limit]
  if beforeCursor.strip().len == 0:
    return result

  # Outdent after control-flow transfer statements in indentation languages.
  if ctx.lang in {langNim, langPython} and
     firstWord(ctx.lineText) in OutdentKeywords:
    if result.endsWith("\t"):
      result.setLen(result.len - 1)
    elif result.len >= ctx.tabSize:
      result.setLen(result.len - ctx.tabSize)
    else:
      result.setLen(0)

  var last = beforeCursor.len - 1
  while last >= 0 and beforeCursor[last] in {' ', '\t'}: dec last
  if last < 0:
    return result
  let ch = beforeCursor[last]
  let opens = case ctx.lang
    of langNim: ch in {':', '(', '[', '{', '='}
    of langPython: ch == ':'
    of langXml, langHtml: ch == '>'
    of langCpp, langCsharp, langC, langJava, langJs, langRust, langJson:
      ch in {'(', '[', '{'}
    else: false
  if opens:
    for _ in 1 .. ctx.tabSize:
      result.add ' '

proc driftIndentHook*(ctx: IndentContext): string =
  computeDriftIndent(ctx)
