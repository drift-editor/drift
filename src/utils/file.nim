import std/[os, strutils]

proc isImageFile*(path: string): bool =
  let ext = path.splitFile.ext.toLowerAscii()
  ext in [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".svg"]

proc isBinaryFile*(path: string): bool =
  if not fileExists(path):
    return false
  try:
    let f = open(path, fmRead)
    defer: f.close()
    var buf: array[8192, char]
    let read = f.readChars(toOpenArray(buf, 0, buf.len - 1))
    # UTF-16 files carry NUL bytes for ASCII text; the BOM marks them as text.
    if read >= 2:
      let b0 = ord(buf[0])
      let b1 = ord(buf[1])
      if (b0 == 0xFF and b1 == 0xFE) or (b0 == 0xFE and b1 == 0xFF):
        return false
    for i in 0 ..< read:
      if buf[i] == '\0':
        return true
    # Limitation: only the first 8KB is scanned; null bytes beyond this
    # point in very large files are not detected.
    false
  except IOError:
    false

proc languageIdFor*(path: string): string =
  if path.len == 0:
    return "nim"
  let ext = path.splitFile.ext.toLowerAscii()
  case ext
  of ".nim", ".nims": "nim"
  of ".py": "python"
  of ".js", ".jsx": "javascript"
  of ".ts", ".tsx": "typescript"
  of ".c", ".h": "c"
  of ".cpp", ".cc", ".cxx", ".hpp": "cpp"
  of ".cs": "csharp"
  of ".java": "java"
  of ".rs": "rust"
  of ".html", ".htm": "html"
  of ".xml", ".plist", ".xhtml", ".xsd", ".xsl", ".xslt": "xml"
  of ".md", ".markdown": "markdown"
  of ".sh", ".bash", ".zsh", ".ksh": "bash"
  of ".json", ".jsonc", ".json5": "json"
  else: ""

proc getUntrackedFileContent*(path, filePath: string): string =
  ## Read the full content of an untracked file for review.
  let fullPath = path / filePath
  if fileExists(fullPath):
    try: readFile(fullPath) except CatchableError: ""
  else: ""

proc pathStartsWith*(path, prefix: string): bool =
  let normPath = path.replace('\\', '/')
  let normPrefix = prefix.replace('\\', '/')
  normPath.startsWith(normPrefix & "/")
