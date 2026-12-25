## Syntax highlighting: token classification across languages, the theme
## mapping each token class gets, and the language/extension lookup.
import std/strutils
import uirelays/[screen, coords, input]
import ../src/widgets/[synedit, theme]
import ../src/ui/theme as uiTheme
import ../src/ui/theme_loader as themeLoader

fontRelays = FontRelays(
  openFont: proc (path: string; size: int; style: FontStyles;
                  metrics: var FontMetrics): Font =
    metrics = FontMetrics(ascent: 12, descent: 4, lineHeight: 16)
    Font(1),
  closeFont: proc (f: Font) = discard,
  getFontMetrics: proc (f: Font): FontMetrics =
    FontMetrics(ascent: 12, descent: 4, lineHeight: 16),
  measureText: proc (f: Font; text: string): TextExtent =
    TextExtent(w: text.len * 8, h: 16),
  drawText: proc (f: Font; x, y: int; text: string;
                  fg, bg: Color): TextExtent =
    TextExtent(w: text.len * 8, h: 16))

drawRelays = DrawRelays(
  fillRect: proc (r: Rect; color: Color) = discard,
  drawLine: proc (x1, y1, x2, y2: int; color: Color) = discard,
  drawPoint: proc (x, y: int; color: Color) = discard,
  loadImage: proc (path: string): Image = Image(0),
  freeImage: proc (img: Image) = discard,
  drawImage: proc (img: Image; src, dst: Rect) = discard)

var m: FontMetrics
let font = openFont("", 16, m)
var failures = 0

proc check(name: string; cond: bool; detail = "") =
  if cond:
    echo "  PASS  ", name
  else:
    inc failures
    echo "  FAIL  ", name, (if detail.len > 0: "  -- " & detail else: "")

proc classAt(ed: SynEdit; text, needle: string; at = 0;
             start = 0): TokenClass =
  let i = text.find(needle, start)
  doAssert i >= 0, needle
  ed.tokenClassAt(i + at)

proc expect(ed: SynEdit; text, needle: string; want: TokenClass;
            at = 0; start = 0) =
  let got = ed.classAt(text, needle, at, start)
  check(needle & " -> " & $want, got == want,
        "got " & $got & " at " & $text.find(needle, start))

proc highlighted(lang: SourceLanguage; text: string): SynEdit =
  result = createSynEdit(font, defaultTheme())
  result.lang = lang
  result.setText(text)

echo "Nim tokens:"

block:
  let text = "type Foo* = object\n  count*: int\nproc bar*(x: MyType): seq[string] =\n  if x > 0: return result\n  foo(x)\n  let a = a * b\n  # comment\n  discard \"s\"\n"
  let ed = highlighted(langNim, text)
  expect(ed, text, "type", TokenClass.Keyword)
  expect(ed, text, "Foo", TokenClass.Type)
  expect(ed, text, "*", TokenClass.ExportMark)
  expect(ed, text, "object", TokenClass.Keyword)
  expect(ed, text, "count", TokenClass.Identifier)
  expect(ed, text, "*", TokenClass.ExportMark, start = text.find("count"))
  expect(ed, text, "int", TokenClass.Builtin)
  expect(ed, text, "proc", TokenClass.Keyword)
  expect(ed, text, "bar", TokenClass.ProcName)
  expect(ed, text, "*", TokenClass.ExportMark, start = text.find("bar"))
  expect(ed, text, "MyType", TokenClass.Type)
  expect(ed, text, "seq", TokenClass.Builtin)
  expect(ed, text, "string", TokenClass.Builtin)
  expect(ed, text, "if", TokenClass.ControlFlow)
  expect(ed, text, "return", TokenClass.ControlFlow)
  expect(ed, text, "result", TokenClass.ControlFlow)
  expect(ed, text, "foo", TokenClass.ProcName)
  expect(ed, text, "*", TokenClass.Operator, start = text.find("a = a"))
  expect(ed, text, "comment", TokenClass.Comment)
  expect(ed, text, "\"s\"", TokenClass.StringLit)

block:
  let text = "let x: openArray[int] = @[]\nlet y: uint64 = 1'u64\nlet f = 1.5\n"
  let ed = highlighted(langNim, text)
  expect(ed, text, "let", TokenClass.Keyword)
  expect(ed, text, "x", TokenClass.Identifier)
  expect(ed, text, "openArray", TokenClass.Builtin)
  expect(ed, text, "int", TokenClass.Builtin)
  expect(ed, text, "uint64", TokenClass.Builtin)
  expect(ed, text, "1'u64", TokenClass.DecNumber)
  expect(ed, text, "1.5", TokenClass.FloatNumber)

block:
  let text = "#[ block ]#\n##[ doc ]##\nlet s = \"a\\nb\"\n"
  let ed = highlighted(langNim, text)
  expect(ed, text, "#[ block ]#", TokenClass.LongComment)
  expect(ed, text, "##[ doc ]##", TokenClass.LongComment)
  expect(ed, text, "\\n", TokenClass.EscapeSequence)

echo "C-like, Python, Rust tokens:"

block:
  let cText = "int main(void) { if (x) return 0; char c = 'a'; }\nstruct Foo { bool ok; };\n"
  let ed = highlighted(langC, cText)
  expect(ed, ed.fullText, "int", TokenClass.Keyword)
  expect(ed, ed.fullText, "if", TokenClass.ControlFlow)
  expect(ed, ed.fullText, "return", TokenClass.ControlFlow)
  expect(ed, ed.fullText, "char", TokenClass.Keyword)
  expect(ed, ed.fullText, "'a'", TokenClass.CharLit)
  expect(ed, ed.fullText, "Foo", TokenClass.Type)
  expect(ed, ed.fullText, "bool", TokenClass.Builtin)

block:
  let text = "class Foo { int x; };\n#include <stdio.h>\n"
  let ed = highlighted(langCpp, text)
  expect(ed, text, "class", TokenClass.Keyword)
  expect(ed, text, "Foo", TokenClass.Type)
  expect(ed, text, "#include", TokenClass.Preprocessor)

block:
  let pyText = "def greet(name: str) -> int:\n    if name: return len(name)\nclass Foo:\n    pass\n"
  let ed = highlighted(langPython, pyText)
  expect(ed, pyText, "def", TokenClass.Keyword)
  expect(ed, pyText, "str", TokenClass.Builtin)
  expect(ed, pyText, "int", TokenClass.Builtin)
  expect(ed, pyText, "if", TokenClass.ControlFlow)
  expect(ed, pyText, "return", TokenClass.ControlFlow)
  expect(ed, pyText, "len", TokenClass.Builtin)
  expect(ed, pyText, "class", TokenClass.Keyword)
  expect(ed, pyText, "Foo", TokenClass.Type)

block:
  let rsText = "fn main() { let x: Vec<i32> = Vec::new(); if x.len() > 0 { return; } }\n"
  let ed = highlighted(langRust, rsText)
  expect(ed, rsText, "fn", TokenClass.Keyword)
  expect(ed, rsText, "Vec", TokenClass.Builtin)
  expect(ed, rsText, "i32", TokenClass.Builtin)
  expect(ed, rsText, "if", TokenClass.ControlFlow)
  expect(ed, rsText, "return", TokenClass.ControlFlow)

block:
  let jsText = "function foo(x) { const s = new String(x); return x; }\nclass Foo {}\n"
  let ed = highlighted(langJs, jsText)
  expect(ed, jsText, "function", TokenClass.Keyword)
  expect(ed, jsText, "const", TokenClass.Keyword)
  expect(ed, jsText, "String", TokenClass.Builtin)
  expect(ed, jsText, "return", TokenClass.ControlFlow)
  expect(ed, jsText, "Foo", TokenClass.Type)

block:
  let csText = "public class Foo { private string name; public bool Ok() { return true; } }\n"
  let ed = highlighted(langCsharp, csText)
  expect(ed, csText, "public", TokenClass.Keyword)
  expect(ed, csText, "class", TokenClass.Keyword)
  expect(ed, csText, "Foo", TokenClass.Type)
  expect(ed, csText, "string", TokenClass.Builtin)
  expect(ed, csText, "bool", TokenClass.Builtin)
  expect(ed, csText, "return", TokenClass.ControlFlow)

echo "Bash tokens:"

block:
  let text = "#!/usr/bin/env bash\nset -euo pipefail\nname=\"world\"\nage=42\nif [ -f \"$name\" ]; then\n  echo \"hello $name\" > out.txt\nfi\n" &
             "greet() {\n  echo 'hi' # note\n}\nfunction build {\n  cp $src ${DEST:-/tmp} && exit 0\n}\n"
  let ed = highlighted(langBash, text)
  expect(ed, text, "#!/usr/bin/env bash", TokenClass.Comment)
  expect(ed, text, "set", TokenClass.Builtin)
  expect(ed, text, "name", TokenClass.Reference)
  expect(ed, text, "\"world\"", TokenClass.StringLit)
  expect(ed, text, "42", TokenClass.DecNumber)
  expect(ed, text, "if", TokenClass.ControlFlow)
  expect(ed, text, "then", TokenClass.ControlFlow)
  expect(ed, text, "echo", TokenClass.Builtin, start = text.find("echo", text.find("then")))
  expect(ed, text, "\"hello $name\"", TokenClass.StringLit, at = 1)
  expect(ed, text, ">", TokenClass.Operator, start = text.find("> out"))
  expect(ed, text, "fi", TokenClass.ControlFlow)
  expect(ed, text, "greet", TokenClass.ProcName)
  expect(ed, text, "echo", TokenClass.Builtin, start = text.find("echo", text.find("greet")))
  expect(ed, text, "'hi'", TokenClass.RawData)
  expect(ed, text, "note", TokenClass.Comment)
  expect(ed, text, "build", TokenClass.ProcName)
  expect(ed, text, "$src", TokenClass.Reference)
  expect(ed, text, "${DEST:-/tmp}", TokenClass.Reference)
  expect(ed, text, "&&", TokenClass.Operator)

block:
  let text = "msg=\"line\\nnext\"\nfoo#bar\nvar=1\n"
  let ed = highlighted(langBash, text)
  expect(ed, text, "\\n", TokenClass.EscapeSequence)
  expect(ed, text, "#", TokenClass.Identifier, start = text.find("foo"))
  expect(ed, text, "var", TokenClass.Reference, start = text.find("var="))

block:
  let md = "```bash\nif [ -f \"$x\" ]; then\n  echo hi\nfi\n```\n"
  let ed = highlighted(langMarkdown, md)
  expect(ed, md, "bash", TokenClass.MarkdownLanguage, start = md.find("```"))
  expect(ed, md, "if", TokenClass.ControlFlow)
  expect(ed, md, "echo", TokenClass.Builtin)

block:
  # Multi-line quoted strings keep their state on the next line.
  let text = "msg='first\nsecond'\ndq=\"alpha\nbeta\"\n"
  let ed = highlighted(langBash, text)
  expect(ed, text, "second", TokenClass.RawData)
  expect(ed, text, "beta", TokenClass.StringLit)

echo "JSON tokens:"

block:
  let text = "{\n  \"name\": \"drift\",\n  \"version\": 1.2,\n  \"count\": -3,\n" &
             "  \"exp\": 1e10,\n  \"ok\": true,\n  \"none\": null,\n" &
             "  \"path\": \"a\\\"b\",\n  \"arr\": [1, 2]\n}\n"
  let ed = highlighted(langJson, text)
  expect(ed, text, "\"name\"", TokenClass.Key)
  expect(ed, text, "\"drift\"", TokenClass.StringLit)
  expect(ed, text, "1.2", TokenClass.FloatNumber)
  expect(ed, text, "-3", TokenClass.DecNumber)
  expect(ed, text, "1e10", TokenClass.FloatNumber)
  expect(ed, text, "true", TokenClass.Builtin)
  expect(ed, text, "null", TokenClass.Builtin)
  expect(ed, text, "\"path\"", TokenClass.Key)
  expect(ed, text, "\"a\\\"b\"", TokenClass.StringLit)
  expect(ed, text, "{", TokenClass.Punctuation)
  expect(ed, text, "[", TokenClass.Punctuation)

block:
  let text = "// header\n{\n  \"a\": 1 /* inline */\n  /* multi\n     line */\n  \"b\" : 2\n}\n"
  let ed = highlighted(langJson, text)
  expect(ed, text, "header", TokenClass.Comment)
  expect(ed, text, "/* inline */", TokenClass.LongComment)
  expect(ed, text, "line", TokenClass.LongComment)
  expect(ed, text, "\"b\"", TokenClass.Key)

block:
  let md = "```json\n{\"a\": 1}\n```\n"
  let ed = highlighted(langMarkdown, md)
  expect(ed, md, "json", TokenClass.MarkdownLanguage, start = md.find("```"))
  expect(ed, md, "\"a\"", TokenClass.Key)

echo "Dockerfile tokens:"

block:
  let text = "# syntax=docker/dockerfile:1\n" &
             "# build stage\n" &
             "  FROM node:20-alpine AS build\n" &
             "WORKDIR /app\n" &
             "ENV NODE_ENV=production GREETING=\"hello $USER\"\n" &
             "ARG VERSION=${BUILD_VERSION:-1.0}\n" &
             "COPY --chown=app:app --from=build /src /dst\n" &
             "RUN echo 'hi' && echo \"$NODE_ENV\" # tail\n" &
             "CMD [\"node\", \"server.js\"]\n" &
             "HEALTHCHECK --interval=30s CMD curl -f http://localhost\n" &
             "EXPOSE 8080\n" &
             "STOPSIGNAL SIGTERM\n"
  let ed = highlighted(langDockerfile, text)
  expect(ed, text, "# syntax=docker/dockerfile:1", TokenClass.Directive)
  expect(ed, text, "# build stage", TokenClass.Comment)
  expect(ed, text, "FROM", TokenClass.Keyword)
  expect(ed, text, "AS", TokenClass.Keyword)
  expect(ed, text, "node", TokenClass.None)
  expect(ed, text, "20", TokenClass.DecNumber)
  expect(ed, text, "WORKDIR", TokenClass.Keyword)
  expect(ed, text, "ENV", TokenClass.Keyword)
  expect(ed, text, "NODE_ENV", TokenClass.Key, start = text.find("ENV") + 4)
  expect(ed, text, "GREETING", TokenClass.Key)
  expect(ed, text, "\"hello ", TokenClass.StringLit)
  expect(ed, text, "$USER", TokenClass.Reference)
  expect(ed, text, "ARG", TokenClass.Keyword)
  expect(ed, text, "VERSION", TokenClass.Key)
  expect(ed, text, "${BUILD_VERSION:-1.0}", TokenClass.Reference)
  expect(ed, text, "COPY", TokenClass.Keyword)
  expect(ed, text, "--chown", TokenClass.Key)
  expect(ed, text, "--from", TokenClass.Key)
  expect(ed, text, "RUN", TokenClass.Keyword)
  expect(ed, text, "'hi'", TokenClass.RawData)
  expect(ed, text, "\"", TokenClass.StringLit, start = text.find("&&"))
  expect(ed, text, "$NODE_ENV", TokenClass.Reference)
  expect(ed, text, "# tail", TokenClass.None)
  expect(ed, text, "CMD", TokenClass.Keyword)
  expect(ed, text, "[", TokenClass.Punctuation)
  expect(ed, text, "\"node\"", TokenClass.StringLit)
  expect(ed, text, ",", TokenClass.Punctuation)
  expect(ed, text, "HEALTHCHECK", TokenClass.Keyword)
  expect(ed, text, "--interval", TokenClass.Key)
  expect(ed, text, "30", TokenClass.DecNumber)
  expect(ed, text, "CMD", TokenClass.Keyword, start = text.find("HEALTHCHECK") + 12)
  expect(ed, text, "EXPOSE", TokenClass.Keyword)
  expect(ed, text, "8080", TokenClass.DecNumber)
  expect(ed, text, "STOPSIGNAL", TokenClass.Keyword)

block:
  # Lowercase instructions, AS outside FROM, and mid-line '#' handling.
  let text = "from alpine as builder\nrun echo as as#tag $HOME\n"
  let ed = highlighted(langDockerfile, text)
  expect(ed, text, "from", TokenClass.Keyword)
  expect(ed, text, "as", TokenClass.Keyword)
  expect(ed, text, "run", TokenClass.Keyword)
  expect(ed, text, "as", TokenClass.None, start = text.find("echo") + 5)
  expect(ed, text, "#", TokenClass.None, start = text.find("as#"))
  expect(ed, text, "$HOME", TokenClass.Reference)

block:
  # Multi-line string state survives the newline cell.
  let text = "ENV MSG=\"line1\nline2\" RAW='one\ntwo'\n"
  let ed = highlighted(langDockerfile, text)
  expect(ed, text, "ENV", TokenClass.Keyword)
  expect(ed, text, "MSG", TokenClass.Key)
  expect(ed, text, "line1", TokenClass.StringLit)
  expect(ed, text, "line2", TokenClass.StringLit)
  expect(ed, text, "RAW", TokenClass.Key)
  expect(ed, text, "one", TokenClass.RawData)
  expect(ed, text, "two", TokenClass.RawData)

block:
  let md = "```dockerfile\nFROM alpine\nRUN echo hi\n```\n"
  let ed = highlighted(langMarkdown, md)
  expect(ed, md, "dockerfile", TokenClass.MarkdownLanguage, start = md.find("```"))
  expect(ed, md, "FROM", TokenClass.Keyword)
  expect(ed, md, "RUN", TokenClass.Keyword)

echo "XML/HTML and Markdown tokens:"

block:
  let text = "<!-- note -->\n<div class=\"hero\">Hello &amp; bye</div>\n<br/>\n<?xml version=\"1.0\"?>\n"
  let ed = highlighted(langHtml, text)
  expect(ed, text, "<!-- note -->", TokenClass.LongComment)
  expect(ed, text, "<div", TokenClass.TagStart)
  expect(ed, text, "class", TokenClass.Key)
  expect(ed, text, "\"hero\"", TokenClass.StringLit)
  expect(ed, text, "Hello", TokenClass.Text)
  expect(ed, text, "&amp;", TokenClass.Value)
  expect(ed, text, "</div", TokenClass.TagEnd)
  expect(ed, text, "<br", TokenClass.TagStart, start = text.find("<br"))
  expect(ed, text, "/>", TokenClass.TagStandalone, start = text.find("<br"))
  expect(ed, text, "<?xml", TokenClass.Directive)

block:
  let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" &
             "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" " &
             "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n" &
             "<plist version=\"1.0\">\n<dict>\n" &
             "  <key>CFBundleName</key>\n  <string>Drift</string>\n" &
             "  <key>Enabled</key>\n  <true/>\n" &
             "  <key>Count</key>\n  <integer>3</integer>\n" &
             "  <data><![CDATA[line1\nline2 > AQID]]></data>\n" &
             "</dict>\n</plist>\n"
  let ed = highlighted(langXml, text)
  expect(ed, text, "<?xml", TokenClass.Directive)
  expect(ed, text, "<!DOCTYPE", TokenClass.Directive, start = text.find("<!DOCTYPE"))
  expect(ed, text, "<plist", TokenClass.TagStart)
  expect(ed, text, "version", TokenClass.Key, start = text.find("<plist"))
  expect(ed, text, "\"1.0\"", TokenClass.StringLit, start = text.find("<plist"))
  expect(ed, text, "<key", TokenClass.TagStart)
  expect(ed, text, "CFBundleName", TokenClass.Text)
  expect(ed, text, "</key", TokenClass.TagEnd)
  expect(ed, text, "<true", TokenClass.TagStart, start = text.find("<true"))
  expect(ed, text, "/>", TokenClass.TagStandalone, start = text.find("<true"))
  expect(ed, text, "<![CDATA[line1", TokenClass.RawData)
  expect(ed, text, "line2 > AQID", TokenClass.RawData)

block:
  let text = "# Title\nA [link](https://example.com) and `code`.\n```nim\nlet x: int = 1\n```\n"
  let ed = highlighted(langMarkdown, text)
  expect(ed, text, "Title", TokenClass.Keyword)
  expect(ed, text, "link", TokenClass.Link)
  expect(ed, text, "code", TokenClass.StringLit)
  expect(ed, text, "nim", TokenClass.MarkdownLanguage, start = text.find("```"))
  expect(ed, text, "let", TokenClass.Keyword)
  expect(ed, text, "int", TokenClass.Builtin)

echo "Language lookup:"

block:
  check("uppercase nim extension", fileExtToLanguage(".NIM") == langNim)
  check("nimble is Nim", fileExtToLanguage(".nimble") == langNim)
  check("tsx is highlighted as JS", fileExtToLanguage(".TSX") == langJs)
  check("cc is C++", fileExtToLanguage(".cc") == langCpp)
  check("fence ts maps to JS", strToLanguage("typescript") == langJs)
  check("sh is Bash", fileExtToLanguage(".SH") == langBash)
  check("bash is Bash", fileExtToLanguage(".bash") == langBash)
  check("zsh is Bash", fileExtToLanguage(".zsh") == langBash)
  check("fence bash maps to Bash", strToLanguage("bash") == langBash)
  check("fence sh maps to Bash", strToLanguage("sh") == langBash)
  check("json is JSON", fileExtToLanguage(".JSON") == langJson)
  check("jsonc is JSON", fileExtToLanguage(".jsonc") == langJson)
  check("fence json maps to JSON", strToLanguage("json") == langJson)
  check("plist is XML", fileExtToLanguage(".PLIST") == langXml)
  check("xhtml is XML", fileExtToLanguage(".xhtml") == langXml)
  check("fence plist maps to XML", strToLanguage("plist") == langXml)
  check("unknown stays plain", fileExtToLanguage(".zzz") == langNone)
  check("dockerfile extension", fileExtToLanguage(".DOCKERFILE") == langDockerfile)
  check("fence dockerfile maps to Dockerfile", strToLanguage("dockerfile") == langDockerfile)
  check("fence docker maps to Dockerfile", strToLanguage("docker") == langDockerfile)
  check("bare Dockerfile path", filePathToLanguage("Dockerfile") == langDockerfile)
  check("full Dockerfile path", filePathToLanguage("/repo/sub/Dockerfile") == langDockerfile)
  check("Windows Dockerfile path", filePathToLanguage("C:\\repo\\Dockerfile.dev") == langDockerfile)
  check("suffixed Dockerfile path", filePathToLanguage("Dockerfile.prod") == langDockerfile)
  check("prefixed dockerfile path", filePathToLanguage("api.dockerfile") == langDockerfile)
  check("lowercase dockerfile", filePathToLanguage("dockerfile") == langDockerfile)
  check("Containerfile path", filePathToLanguage("Containerfile") == langDockerfile)
  check("plain script path via filePathToLanguage", filePathToLanguage("bin/run.sh") == langBash)
  check("non-Dockerfile name stays plain", filePathToLanguage("notes.txt") == langNone)

echo "Theme token colors:"

block:
  var st = uiTheme.driftSyneditTheme()
  let defaultC = uiTheme.currentTheme.getSyntaxColor(uiTheme.synDefault)
  check("Type uses the type color",
        st.fg[TokenClass.Type] == uiTheme.currentTheme.getSyntaxColor(uiTheme.synType))
  check("Builtin uses the builtin color",
        st.fg[TokenClass.Builtin] == uiTheme.currentTheme.getSyntaxColor(uiTheme.synBuiltin))
  check("Type differs from default text", st.fg[TokenClass.Type] != defaultC)
  check("Builtin differs from default text", st.fg[TokenClass.Builtin] != defaultC)
  check("ProcName uses the proc name color",
        st.fg[TokenClass.ProcName] == uiTheme.currentTheme.getSyntaxColor(uiTheme.synProcName))
  check("ControlFlow uses the control flow color",
        st.fg[TokenClass.ControlFlow] == uiTheme.currentTheme.getSyntaxColor(uiTheme.synControlFlow))
  check("ExportMark uses the export mark color",
        st.fg[TokenClass.ExportMark] == uiTheme.currentTheme.getSyntaxColor(uiTheme.synExportMark))
  check("Escape sequences are not default text",
        st.fg[TokenClass.EscapeSequence] != defaultC)
  check("Preprocessor is not default text",
        st.fg[TokenClass.Preprocessor] != defaultC)
  check("Markdown links are not default text",
        st.fg[TokenClass.Link] != defaultC)
  check("Tags are not default text",
        st.fg[TokenClass.TagStart] != defaultC)

block:
  # Every shipped YAML theme must define colors that separate types, builtins
  # and the other highlighter tokens from ordinary text.
  let names = themeLoader.listAvailableThemes()
  check("themes found", names.len > 0)
  for name in names:
    let t = themeLoader.loadThemeByName(name)
    let d = t.getSyntaxColor(synDefault)
    check(name & " type color", t.getSyntaxColor(synType) != d)
    check(name & " builtin color", t.getSyntaxColor(synBuiltin) != d)
    check(name & " controlFlow color", t.getSyntaxColor(synControlFlow) != d)
    check(name & " procName color", t.getSyntaxColor(synProcName) != d)
    check(name & " exportMark color", t.getSyntaxColor(synExportMark) != d)
    check(name & " markdownFence color", t.getSyntaxColor(synMarkdownFence) != d)

echo ""
if failures == 0:
  echo "All syntax highlighting tests passed!"
else:
  echo failures, " failure(s)"
  quit 1
