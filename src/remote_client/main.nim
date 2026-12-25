## Phone remote client (compiled with `nim js`).
## Pure Nim UI construction via `dom` + small `importjs` API bindings (no handwritten JS source).
## Main view: AI chat dialog. Top-left hamburger opens a local projects drawer.
## Also provides agent/model pickers, image attachments, @file completion,
## background command runner cards, and completion reminders.

import dom
import std/[json, strutils, random, base64, math]
import ../remote_shared/ui_tokens
import md_render

type
  WsHandle = ref object of RootObj
  WsMsgEvent = ref object of RootObj

proc newWs(url: cstring): WsHandle {.importjs: "new WebSocket(#)".}
proc wsSend(ws: WsHandle, data: cstring) {.importjs: "#.send(#)".}
proc wsReadyState(ws: WsHandle): int {.importjs: "#.readyState".}
proc setWsOnOpen(ws: WsHandle, cb: proc() {.closure.}) {.importjs: "#.onopen = #".}
proc setWsOnClose(ws: WsHandle, cb: proc() {.closure.}) {.importjs: "#.onclose = #".}
proc setWsOnMessage(ws: WsHandle, cb: proc(e: WsMsgEvent) {.closure.}) {.importjs: "#.onmessage = #".}
proc evData(e: WsMsgEvent): cstring {.importjs: "#.data".}
proc jsSetTimeout(cb: proc() {.closure.}, ms: int) {.importjs: "setTimeout(#, #)".}
proc getElValue(el: Element): cstring {.importjs: "#.value".}
proc setElValue(el: Element, v: cstring) {.importjs: "#.value = #".}
proc elClick(el: Element) {.importjs: "#.click()".}
proc selStart(el: Element): int {.importjs: "#.selectionStart".}
proc setDocTitle(t: cstring) {.importjs: "document.title = #".}
proc playAudio(el: Element) {.importjs: "#.play()".}
proc fileCountOf(el: Element): int {.importjs: "#.files.length".}
proc fileAt(el: Element, idx: int): Blob {.importjs: "#.files[#]".}
proc blobSizeOf(b: Blob): int {.importjs: "#.size".}

proc appCss(): string =
  result = """
html, body { margin: 0; padding: 0; height: 100%; overflow: hidden; background: var(--surface, #20222d); }
* { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
#app { display: flex; flex-direction: column; height: 100vh; height: 100dvh;
  background: var(--surface, #20222d); color: var(--text, #d8dee9);
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "PingFang SC", "Helvetica Neue", sans-serif; }
.topbar { display: flex; align-items: center; gap: 8px; padding: 8px 12px;
  background: var(--surface); border-bottom: 1px solid var(--border); flex-shrink: 0; }
.composer-wrap { background: var(--surface); border-top: 1px solid var(--border); flex-shrink: 0; padding: 8px 10px 10px 10px; }
.composer-box { background: var(--bg); border: 1px solid var(--border); border-radius: 12px; padding: 6px 8px 7px 8px; }
.composer-box:focus-within { border-color: var(--accent); }
.composer-tools { display: flex; align-items: center; gap: 6px; margin-top: 4px; }
.pill { max-width: 36%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
  padding: 5px 9px; border-radius: 12px; border: 1px solid var(--border);
  background: var(--surface); color: var(--text); font-size: 11px; cursor: pointer; flex-shrink: 1; min-width: 0; }
.pill-label { color: var(--text-secondary); margin-right: 4px; font-size: 11px; }
.icon-btn { width: 38px; height: 38px; border: none; border-radius: 6px; background: transparent;
  color: var(--text); display: flex; align-items: center; justify-content: center;
  padding: 0; cursor: pointer; flex-shrink: 0; font-size: 14px; }
.icon-btn:active { background: var(--surface-hover); }
.dot { width: 9px; height: 9px; border-radius: 50%; flex-shrink: 0; background: var(--text-disabled); }
.title { font-size: 15px; font-weight: 600; color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.conn { margin-left: auto; font-size: 12px; color: var(--text-secondary); flex-shrink: 0; }
.page { flex: 1; min-height: 0; display: flex; flex-direction: column; }
.chat-list { flex: 1; overflow-y: auto; -webkit-overflow-scrolling: touch; padding: 12px;
  display: flex; flex-direction: column; gap: 8px; }
.empty-hint { margin: auto; text-align: center; color: var(--text-secondary); font-size: 13px; padding: 24px; line-height: 1.6; }
.msg { max-width: 88%; padding: 8px 12px; border-radius: 10px; font-size: 14px; line-height: 1.5;
  white-space: pre-wrap; word-break: break-word; border: 1px solid var(--border); color: var(--text); }
.msg.user { align-self: flex-end; background: var(--surface-hover); border-right: 3px solid var(--accent); }
.msg.assistant { align-self: flex-start; background: var(--bg); white-space: normal; width: 92%; max-width: 92%; }
.md-p { margin: 0 0 8px 0; white-space: pre-wrap; word-break: break-word; }
.md-p:last-child { margin-bottom: 0; }
.md-h { margin: 10px 0 6px 0; font-weight: 600; line-height: 1.35; color: var(--text); }
h1.md-h { font-size: 19px; } h2.md-h { font-size: 17px; } h3.md-h { font-size: 15.5px; }
h4.md-h, h5.md-h, h6.md-h { font-size: 14px; }
.md-code-wrap { margin: 6px 0; background: var(--surface); border: 1px solid var(--border); border-radius: 8px; overflow: hidden; }
.md-code-lang { padding: 4px 10px; font-size: 11px; color: var(--text-secondary); border-bottom: 1px solid var(--border); font-family: ui-monospace, monospace; }
.md-pre { margin: 0; padding: 10px; overflow-x: auto; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; line-height: 1.45; color: var(--text); }
.md-code { white-space: pre; font-family: inherit; }
.md-code-inline { font-family: ui-monospace, Menlo, monospace; font-size: 12.5px; background: var(--surface-hover); padding: 1px 4px; border-radius: 4px; }
.md-link { color: var(--accent); text-decoration: underline; }
.md-hr { border: none; border-top: 1px solid var(--border); margin: 10px 0; }
.md-list { margin: 4px 0 8px 0; padding-left: 20px; }
.md-li { margin: 3px 0; }
.md-task { color: var(--accent); margin-right: 4px; }
.md-task-li { list-style: none; margin-left: -18px; }
.md-quote { margin: 6px 0; padding: 4px 10px; border-left: 3px solid var(--accent); color: var(--text-secondary); white-space: pre-wrap; }
.md-table-wrap { overflow-x: auto; margin: 6px 0; border: 1px solid var(--border); border-radius: 6px; }
.md-table { border-collapse: collapse; width: 100%; font-size: 12.5px; }
.md-table th, .md-table td { border-bottom: 1px solid var(--border); border-right: 1px solid var(--border); padding: 6px 8px; text-align: left; word-break: break-word; }

.think-card { align-self: stretch; border: 1px dashed var(--border); border-radius: 8px; background: var(--surface); font-size: 12.5px; }
.think-card summary { padding: 6px 10px; color: var(--text-secondary); font-size: 12px; cursor: pointer; }
.think-body { padding: 0 10px 8px 10px; color: var(--text-secondary); white-space: pre-wrap; word-break: break-word; line-height: 1.45; }
.tool-card { align-self: stretch; background: var(--surface); border: 1px solid var(--border); border-radius: 8px; padding: 7px 10px; font-size: 12.5px; }
.tool-head { display: flex; align-items: flex-start; gap: 8px; color: var(--text); }
.tool-title { flex: 1; min-width: 0; font-weight: 600; word-break: break-word; }
.tool-status { font-size: 11px; flex-shrink: 0; color: var(--text-secondary); }
.tool-out { margin: 6px 0 0 0; font-family: ui-monospace, Menlo, monospace; font-size: 11.5px; color: var(--text-secondary); white-space: pre-wrap; word-break: break-word; max-height: 180px; overflow-y: auto; }
.plan-card { align-self: stretch; background: var(--surface); border: 1px solid var(--border); border-radius: 8px; padding: 8px 10px; font-size: 13px; }
.plan-title { font-weight: 600; margin-bottom: 4px; color: var(--text); }
.plan-row { display: flex; gap: 6px; padding: 3px 0; color: var(--text); line-height: 1.4; }
.plan-icon { flex-shrink: 0; width: 16px; color: var(--text-secondary); }
.perm-card { align-self: stretch; background: var(--surface); border: 1px solid var(--accent); border-radius: 10px; padding: 10px 12px; }
.perm-title { font-size: 13.5px; font-weight: 600; margin-bottom: 8px; color: var(--text); word-break: break-word; }
.perm-detail { margin: 0 0 10px 0; padding: 8px 10px; background: var(--bg); border: 1px solid var(--border); border-radius: 6px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11.5px; line-height: 1.4; color: var(--text); white-space: pre-wrap; word-break: break-word; max-height: 200px; overflow: auto; }
.usage-bar { padding: 0 14px 5px 14px; font-size: 11px; color: var(--text-secondary); text-align: right; }
.opt-section { padding: 10px 16px 4px 16px; font-size: 11px; font-weight: 600; color: var(--text-secondary); }
.perm-btns { display: flex; flex-wrap: wrap; gap: 8px; }
.perm-btn { padding: 7px 12px; border-radius: 8px; border: 1px solid var(--border); background: var(--surface-hover); color: var(--text); font-size: 13px; }
.perm-btn.allow { background: var(--accent); color: #ffffff; border-color: var(--accent); }
.perm-state { font-size: 12px; color: var(--text-secondary); }
.cmd-card { align-self: stretch; background: var(--bg); border: 1px solid var(--border);
  border-radius: 8px; overflow: hidden; font-size: 12px; }
.cmd-head { padding: 6px 10px; font-weight: 600; color: var(--text); border-bottom: 1px solid var(--border);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace; word-break: break-all; }
.cmd-body { margin: 0; padding: 8px 10px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 12px; line-height: 1.4; white-space: pre-wrap; word-break: break-all;
  max-height: 240px; overflow: auto; color: var(--text-secondary); }


.attach-bar { display: flex; gap: 10px; padding: 8px 10px 0 10px; background: var(--surface); flex-wrap: wrap; }
.thumb-wrap { position: relative; width: 54px; height: 54px; }
.thumb { width: 54px; height: 54px; object-fit: cover; border-radius: 6px; border: 1px solid var(--border); }
.thumb-del { position: absolute; top: -6px; right: -6px; width: 20px; height: 20px; border-radius: 50%;
  background: var(--error); color: #fff; border: none; font-size: 12px; line-height: 20px; text-align: center; padding: 0; }
.input { width: 100%; resize: none; border: none;
  background: transparent; color: var(--text); font-size: 16px; line-height: 1.35;
  padding: 4px 2px; height: 42px; max-height: 120px; font-family: inherit; outline: none; display: block; }
.btn { height: 36px; padding: 0 14px; border-radius: 18px; border: none;
  background: var(--accent); color: #ffffff; font-size: 13px; font-weight: 600; flex-shrink: 0; cursor: pointer; margin-left: auto; }
.btn.stop { background: var(--surface-hover); color: var(--text); border: 1px solid var(--border); }

.mention-pop { position: fixed; bottom: 122px; left: 10px; right: 10px; max-height: 210px; overflow-y: auto;
  background: var(--surface); border: 1px solid var(--border); border-radius: 8px; z-index: 45;
  box-shadow: 0 6px 20px rgba(0,0,0,0.3); }
.mention-row { padding: 8px 12px; border-bottom: 1px solid var(--border); cursor: pointer; }
.mention-row:active { background: var(--surface-hover); }

.sheet-mask { position: fixed; left: 0; top: 0; right: 0; bottom: 0; background: rgba(0,0,0,0.4);
  opacity: 0; pointer-events: none; transition: opacity 0.18s ease; z-index: 55; }
.sheet-mask.open { opacity: 1; pointer-events: auto; }
.sheet { position: fixed; left: 0; right: 0; bottom: 0; max-height: 72vh; background: var(--surface);
  border-top: 1px solid var(--border); border-radius: 14px 14px 0 0; z-index: 56;
  transform: translateY(105%); transition: transform 0.22s ease-out; display: flex; flex-direction: column; }
.sheet.open { transform: translateY(0); }
.sheet-header { display: flex; align-items: center; justify-content: space-between;
  padding: 10px 12px 10px 16px; border-bottom: 1px solid var(--border); flex-shrink: 0; }
.sheet-title { font-size: 15px; font-weight: 600; color: var(--text); }
.sheet-list { overflow-y: auto; -webkit-overflow-scrolling: touch; }
.opt-row { display: flex; align-items: center; gap: 10px; padding: 11px 16px; min-height: 48px;
  border-bottom: 1px solid var(--border); cursor: pointer; }
.opt-row:active { background: var(--surface-hover); }
.opt-main { flex: 1; min-width: 0; }
.opt-label { font-size: 14px; color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.opt-sub { font-size: 12px; color: var(--text-secondary); margin-top: 2px; }
.opt-check { font-size: 15px; color: var(--accent); font-weight: 600; }

.drawer-mask { position: fixed; left: 0; top: 0; right: 0; bottom: 0; background: rgba(0,0,0,0.45);
  opacity: 0; pointer-events: none; transition: opacity 0.22s ease; z-index: 40; }
.drawer-mask.open { opacity: 1; pointer-events: auto; }
.drawer { position: fixed; top: 0; left: 0; bottom: 0; width: 80%; max-width: 310px;
  background: var(--surface); border-right: 1px solid var(--border); z-index: 50;
  transform: translateX(-105%); transition: transform 0.22s ease-out;
  display: flex; flex-direction: column; box-shadow: 4px 0 24px rgba(0,0,0,0.3); }
.drawer.open { transform: translateX(0); }
.drawer-header { display: flex; align-items: center; justify-content: space-between;
  padding: 10px 10px 10px 16px; border-bottom: 1px solid var(--border); flex-shrink: 0; }
.drawer-title { font-size: 15px; font-weight: 600; color: var(--text); }
.drawer-list { flex: 1; overflow-y: auto; -webkit-overflow-scrolling: touch; background: var(--surface); }
.proj-row { display: flex; align-items: center; gap: 10px; padding: 11px 14px; min-height: 50px;
  border-bottom: 1px solid var(--border); cursor: pointer; position: relative; }
.proj-row:active { background: var(--surface-hover); }
.proj-row.active { background: var(--surface-hover); border-left: 3px solid var(--accent); padding-left: 11px; }
.proj-icon { width: 17px; height: 17px; color: var(--text-secondary); flex-shrink: 0; }
.proj-row.active .proj-icon { color: var(--accent); }
.proj-main { flex: 1; min-width: 0; }
.proj-name { font-size: 14px; color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.proj-sub { font-size: 12px; color: var(--text-secondary); overflow: hidden; text-overflow: ellipsis;
  white-space: nowrap; margin-top: 2px; }
.proj-badge { font-size: 11px; color: var(--accent); flex-shrink: 0; }
.proj-add { width: 34px; height: 34px; border-radius: 6px; border: 1px solid var(--border);
  background: var(--bg); color: var(--text-secondary); display: flex; align-items: center;
  justify-content: center; flex-shrink: 0; cursor: pointer; padding: 0; margin-left: 4px; }
.proj-add:active { background: var(--surface-hover); color: var(--accent); border-color: var(--accent); }

.alert-pill { position: fixed; bottom: 68px; left: 50%; transform: translateX(-50%);
  background: var(--accent); color: #fff; padding: 7px 14px; border-radius: 16px;
  font-size: 12px; font-weight: 600; z-index: 48; box-shadow: 0 4px 12px rgba(0,0,0,0.3); }
.hidden { display: none !important; }
.toast { position: fixed; top: 104px; left: 50%; transform: translateX(-50%);
  background: var(--surface-hover); color: var(--text); border: 1px solid var(--border);
  border-radius: 6px; padding: 8px 14px; font-size: 13px; max-width: 90%; z-index: 60;
  box-shadow: 0 4px 16px rgba(0,0,0,0.28); }
"""

var
  ws: WsHandle = nil
  isOpen = false
  reconnectMs = 1000
  reconnectPending = false
  clientId = ""
  streamText = ""
  curThoughtText = ""
  activeStreamBubble: Element = nil
  lastThinkBody: Element = nil
  lastThinkDetails: Element = nil
  openThinkDetails: seq[Element] = @[]
  toolIds: seq[string] = @[]
  toolTitleEls: seq[Element] = @[]
  toolStatusEls: seq[Element] = @[]
  toolOutEls: seq[Element] = @[]
  activePlanRowsEl: Element = nil
  permCardIds: seq[int] = @[]
  permCardBtns: seq[Element] = @[]
  permCardState: seq[Element] = @[]
  permChoiceKeys: seq[string] = @[]
  permChoiceLabels: seq[string] = @[]
  modesJson: JsonNode = newJArray()
  currentModeId = ""
  slashCommandsJson: JsonNode = newJArray()
  slashOpen = false
  streaming = false
  toastCounter = 0
  activeProjectPath = ""
  unreadAlert = false

  appRoot: Element
  statusDotEl: Element
  connLabelEl: Element
  agentPillEl: Element
  modelPillEl: Element
  chatListEl: Element
  sendBtnEl: Element
  inputEl: Element
  fileInputEl: Element
  attachBarEl: Element
  drawerEl: Element
  drawerMaskEl: Element
  drawerListEl: Element
  sheetEl: Element
  sheetMaskEl: Element
  sheetTitleEl: Element
  sheetListEl: Element
  mentionPopEl: Element
  alertPillEl: Element
  toastEl: Element
  usageLabelEl: Element
  audioEl: Element

  projNames: seq[string] = @[]
  projPaths: seq[string] = @[]
  projActive: seq[bool] = @[]

  agentsJson: JsonNode = newJArray()
  modelsJson: JsonNode = newJArray()
  sheetKind = ""  # "" | "agent" | "model"
  modelLoadingFlag = false

  pendingImages: seq[JsonNode] = @[]  # {mime, data, preview}

  mentionOpen = false
  mentionStart = -1
  lastMentionQuery = ""
  mentionItemsJson: JsonNode = newJArray()

  cmdIds: seq[int] = @[]
  cmdHeads: seq[Element] = @[]
  cmdBodies: seq[Element] = @[]
  audioUnlocked = false

proc mk(tag, cls, text: string): Element =
  result = document.createElement(tag.cstring)
  if cls.len > 0:
    result.setAttribute("class", cls.cstring)
  if text.len > 0:
    result.textContent = text.cstring

proc append(parent, child: Element) =
  parent.appendChild(child)

proc mkSvgIcon(pathData, cls: string): Element =
  let svg = document.createElementNS("http://www.w3.org/2000/svg", "svg")
  if cls.len > 0:
    svg.setAttribute("class", cls.cstring)
  svg.setAttribute("viewBox", "0 0 16 16".cstring)
  svg.setAttribute("fill", "currentColor".cstring)
  svg.setAttribute("width", "17".cstring)
  svg.setAttribute("height", "17".cstring)
  let pnode = document.createElementNS("http://www.w3.org/2000/svg", "path")
  pnode.setAttribute("d", pathData.cstring)
  svg.appendChild(pnode)
  result = svg

proc applyThemeColors(colors: JsonNode) =
  if colors.kind != JObject or appRoot.isNil:
    return
  for key, val in colors:
    if val.kind == JString:
      appRoot.style.setProperty(key.cstring, val.getStr().cstring)

proc isNearChatBottom(): bool =
  if chatListEl.isNil: return true
  result = (chatListEl.scrollHeight - chatListEl.scrollTop - chatListEl.clientHeight) < 120

proc scrollChatBottom() =
  if not chatListEl.isNil:
    chatListEl.scrollTop = chatListEl.scrollHeight

proc clearUnreadAlert() =
  unreadAlert = false
  setDocTitle("Drift Remote".cstring)
  if not alertPillEl.isNil:
    alertPillEl.setAttribute("class", "alert-pill hidden".cstring)

proc triggerCompletionAlert() =
  let hidden = ($document.visibilityState) == "hidden"
  if hidden or not isNearChatBottom():
    unreadAlert = true
    setDocTitle("[已完成] Drift".cstring)
    if not alertPillEl.isNil:
      alertPillEl.setAttribute("class", "alert-pill".cstring)
  if audioEl != nil and audioUnlocked:
    try:
      audioEl.removeAttribute("muted".cstring)
      playAudio(audioEl)
    except CatchableError:
      discard

proc putU16Le(buf: var string, v: int) =
  buf.add(char(v and 0xFF))
  buf.add(char((v shr 8) and 0xFF))

proc putU32Le(buf: var string, v: int) =
  for i in 0 ..< 4:
    buf.add(char((v shr (i * 8)) and 0xFF))

proc buildBeepWavUri(): string =
  let sampleRate = 16000
  let nSamples = 3200
  let dataBytes = nSamples * 2
  var header = ""
  header.add("RIFF")
  header.putU32Le(36 + dataBytes)
  header.add("WAVEfmt ")
  header.putU32Le(16)
  header.putU16Le(1)  # PCM
  header.putU16Le(1)  # mono
  header.putU32Le(sampleRate)
  header.putU32Le(sampleRate * 2)
  header.putU16Le(2)
  header.putU16Le(16)
  header.add("data")
  header.putU32Le(dataBytes)
  var pcm = ""
  for i in 0 ..< nSamples:
    let freq = if i < 1200: 880.0 else: (if i < 1400: 0.0 else: 1174.0)
    var amp = 0.0
    if freq > 0.0:
      amp = 8500.0
      if i < 80: amp = amp * float(i) / 80.0
    let sample = int(sin(2.0 * PI * freq * float(i) / float(sampleRate)) * amp)
    pcm.putU16Le(sample and 0xFFFF)
  return "data:audio/wav;base64," & base64.encode(header & pcm)

proc updateComposerButton() =
  if sendBtnEl.isNil: return
  if streaming:
    sendBtnEl.textContent = "停止".cstring
    sendBtnEl.setAttribute("class", "btn stop".cstring)
  else:
    sendBtnEl.textContent = "发送".cstring
    sendBtnEl.setAttribute("class", "btn".cstring)

proc updateConnectionUi(stateText: string, colorCss: string) =
  if not statusDotEl.isNil:
    statusDotEl.style.setProperty("background", colorCss.cstring)
  if not connLabelEl.isNil:
    connLabelEl.textContent = stateText.cstring

proc showToast(msg: string) =
  if toastEl.isNil: return
  inc toastCounter
  let myCount = toastCounter
  toastEl.textContent = msg.cstring
  toastEl.setAttribute("class", "toast".cstring)
  jsSetTimeout(proc() =
    if toastCounter == myCount and not toastEl.isNil:
      toastEl.setAttribute("class", "toast hidden".cstring)
  , 2200)

proc sendJson(j: JsonNode) =
  if ws != nil and isOpen and wsReadyState(ws) == 1:
    let payload = $j
    wsSend(ws, payload.cstring)

proc setDrawerOpen(opened: bool) =
  if drawerEl.isNil or drawerMaskEl.isNil: return
  if opened:
    drawerEl.setAttribute("class", "drawer open".cstring)
    drawerMaskEl.setAttribute("class", "drawer-mask open".cstring)
    sendJson(%*{"type": "projects.list"})
  else:
    drawerEl.setAttribute("class", "drawer".cstring)
    drawerMaskEl.setAttribute("class", "drawer-mask".cstring)

proc setSheetOpen(kind: string) =
  sheetKind = kind
  if sheetEl.isNil: return
  if kind.len == 0:
    sheetEl.setAttribute("class", "sheet".cstring)
    sheetMaskEl.setAttribute("class", "sheet-mask".cstring)
    return
  sheetEl.setAttribute("class", "sheet open".cstring)
  sheetMaskEl.setAttribute("class", "sheet-mask open".cstring)

proc makeAgentRowClick(aid: string): proc(ev: dom.Event) {.closure.}
proc makeModelRowClick(kind, idVal, prov: string): proc(ev: dom.Event) {.closure.}
proc makeProjectOpenClick(rowPath: string): proc(ev: dom.Event) {.closure.}
proc makeNewSessionClick(newSessionPath: string): proc(ev: dom.Event) {.closure.}
proc makeRemoveThumbClick(idxToRemove: int): proc(ev: dom.Event) {.closure.}
proc makeMentionPickClick(rel: string): proc(ev: dom.Event) {.closure.}
proc makeModeRowClick(modeId: string): proc(ev: dom.Event) {.closure.}
proc makeSlashPickClick(cmdName: string): proc(ev: dom.Event) {.closure.}

proc renderSheetList() =
  if sheetListEl.isNil: return
  sheetListEl.textContent = ""
  if sheetKind == "agent":
    if modesJson != nil and modesJson.kind == JArray and modesJson.len > 0:
      if not sheetTitleEl.isNil: sheetTitleEl.textContent = "Agent 与模式".cstring
      sheetListEl.appendChild(mk("div", "opt-section", "会话模式 (Session Mode)"))
      for m in modesJson:
        let mid = m.getOrDefault("id").getStr()
        let row = mk("div", "opt-row", "")
        let mainCol = mk("div", "opt-main", "")
        mainCol.appendChild(mk("div", "opt-label", m.getOrDefault("label").getStr()))
        let mdesc = m.getOrDefault("description").getStr()
        if mdesc.len > 0:
          mainCol.appendChild(mk("div", "opt-sub", mdesc))
        row.appendChild(mainCol)
        if mid == currentModeId:
          row.appendChild(mk("span", "opt-check", "✓"))
        row.onclick = makeModeRowClick(mid)
        sheetListEl.appendChild(row)
      sheetListEl.appendChild(mk("div", "opt-section", "AI Agent"))
    elif not sheetTitleEl.isNil:
      sheetTitleEl.textContent = "选择 AI Agent".cstring
    for item in agentsJson:
      let aid = item.getOrDefault("id").getStr()
      let row = mk("div", "opt-row", "")
      let mainCol = mk("div", "opt-main", "")
      mainCol.appendChild(mk("div", "opt-label", item.getOrDefault("label").getStr()))
      row.appendChild(mainCol)
      if item.getOrDefault("current").getBool(false):
        row.appendChild(mk("span", "opt-check", "✓"))
      row.onclick = makeAgentRowClick(aid)
      sheetListEl.appendChild(row)
  elif sheetKind == "model":
    if not sheetTitleEl.isNil: sheetTitleEl.textContent = "选择模型".cstring
    if modelLoadingFlag and modelsJson.len == 0:
      sheetListEl.appendChild(mk("div", "empty-hint", "正在从 Agent 加载模型列表..."))
      return
    for item in modelsJson:
      let kind = item.getOrDefault("kind").getStr()
      let idVal = item.getOrDefault("id").getStr()
      let prov = item.getOrDefault("provider").getStr()
      let labelText = item.getOrDefault("label").getStr()
      let subText = item.getOrDefault("sub").getStr()
      let row = mk("div", "opt-row", "")
      let mainCol = mk("div", "opt-main", "")
      mainCol.appendChild(mk("div", "opt-label", labelText))
      if subText.len > 0:
        mainCol.appendChild(mk("div", "opt-sub", subText))
      row.appendChild(mainCol)
      if item.getOrDefault("current").getBool(false):
        row.appendChild(mk("span", "opt-check", "✓"))
      row.onclick = makeModelRowClick(kind, idVal, prov)
      sheetListEl.appendChild(row)

proc makePermClick(pid: int, optId: string): proc(ev: dom.Event) {.closure.}

proc resetStreamGrouping() =
  activeStreamBubble = nil
  streamText = ""
  lastThinkBody = nil
  lastThinkDetails = nil
  curThoughtText = ""

proc makeThinkingCard(text: string, expanded: bool): tuple[card, body, details: Element] =
  result.card = mk("div", "think-card", "")
  result.details = document.createElement("details")
  if expanded:
    result.details.setAttribute("open", "".cstring)
  result.details.appendChild(mk("summary", "", "思考过程"))
  result.body = mk("div", "think-body", text)
  result.details.appendChild(result.body)
  result.card.appendChild(result.details)

proc appendThinkingBlock(text: string, expanded: bool): Element =
  let (card, body, details) = makeThinkingCard(text, expanded)
  if not chatListEl.isNil:
    append(chatListEl, card)
  result = body

proc appendBubble(role, text: string): Element =
  if role == "thinking":
    return appendThinkingBlock(text, false)
  let cls = if role == "user": "msg user" else: "msg assistant"
  result = mk("div", cls, "")
  if role == "user":
    result.textContent = text.cstring
  else:
    renderMarkdown(result, text)
  if not chatListEl.isNil:
    append(chatListEl, result)
  scrollChatBottom()

proc appendLiveThought(delta: string) =
  if delta.len == 0: return
  if lastThinkBody.isNil:
    let (card, body, details) = makeThinkingCard("", true)
    if not chatListEl.isNil:
      append(chatListEl, card)
    lastThinkBody = body
    lastThinkDetails = details
    curThoughtText = ""
    openThinkDetails.add(details)
  curThoughtText.add(delta)
  lastThinkBody.textContent = curThoughtText.cstring
  scrollChatBottom()

proc statusLabel(s: string): string =
  case s
  of "pending": "等待中"
  of "in_progress": "执行中"
  of "completed": "已完成"
  of "failed": "失败"
  else: s

proc statusColor(s: string): string =
  case s
  of "in_progress", "pending": "var(--accent)"
  of "completed": "var(--success)"
  of "failed": "var(--error)"
  else: "var(--text-secondary)"

proc upsertToolCard(j: JsonNode) =
  let tid = j.getOrDefault("id").getStr()
  let key = if tid.len > 0: tid else: j.getOrDefault("title").getStr()
  let title = j.getOrDefault("title").getStr()
  let st = j.getOrDefault("status").getStr()
  let outputText = j.getOrDefault("output").getStr()

  resetStreamGrouping()

  var idx = -1
  for i in 0 ..< toolIds.len:
    if toolIds[i] == key:
      idx = i
      break

  if idx < 0:
    let card = mk("div", "tool-card", "")
    let head = mk("div", "tool-head", "")
    let titleEl = mk("span", "tool-title", title)
    let statusEl = mk("span", "tool-status", statusLabel(st))
    statusEl.style.setProperty("color", statusColor(st).cstring)
    head.appendChild(titleEl)
    head.appendChild(statusEl)
    card.appendChild(head)
    let outEl = mk("pre", "tool-out hidden", "")
    card.appendChild(outEl)
    if not chatListEl.isNil:
      append(chatListEl, card)
    toolIds.add(key)
    toolTitleEls.add(titleEl)
    toolStatusEls.add(statusEl)
    toolOutEls.add(outEl)
    idx = toolIds.len - 1

  if title.len > 0:
    toolTitleEls[idx].textContent = title.cstring
  if st.len > 0:
    toolStatusEls[idx].textContent = statusLabel(st).cstring
    toolStatusEls[idx].style.setProperty("color", statusColor(st).cstring)
  if outputText.len > 0:
    toolOutEls[idx].textContent = outputText.cstring
    toolOutEls[idx].setAttribute("class", "tool-out".cstring)
  scrollChatBottom()

proc renderPlanCard(text: string) =
  var entries: JsonNode
  try:
    entries = parseJson(text)
  except CatchableError:
    return
  if entries.kind != JArray or entries.len == 0:
    return
  if activePlanRowsEl.isNil:
    let card = mk("div", "plan-card", "")
    card.appendChild(mk("div", "plan-title", "任务计划"))
    activePlanRowsEl = mk("div", "", "")
    card.appendChild(activePlanRowsEl)
    if not chatListEl.isNil:
      append(chatListEl, card)
  else:
    activePlanRowsEl.textContent = "".cstring
  for e in entries:
    let st = e.getOrDefault("status").getStr()
    let icon = if st == "completed": "✓" elif st == "in_progress": "▶" else: "○"
    let row = mk("div", "plan-row", "")
    let iconEl = mk("span", "plan-icon", icon)
    if st == "completed" or st == "in_progress":
      iconEl.style.setProperty("color", "var(--accent)".cstring)
    row.appendChild(iconEl)
    let body = mk("span", "", e.getOrDefault("content").getStr())
    if st == "completed":
      body.style.setProperty("color", "var(--text-secondary)".cstring)
    row.appendChild(body)
    activePlanRowsEl.appendChild(row)
  scrollChatBottom()

proc appendPermissionCard(permId: int, title, detail: string, options: JsonNode) =
  let card = mk("div", "perm-card", "")
  card.appendChild(mk("div", "perm-title", "权限请求：" & title))
  if detail.len > 0:
    card.appendChild(mk("pre", "perm-detail", detail))
  let btnBox = mk("div", "perm-btns", "")
  if options != nil and options.kind == JArray:
    for opt in options:
      let optId = opt.getOrDefault("optionId").getStr()
      let optName = opt.getOrDefault("name").getStr(optId)
      let kind = opt.getOrDefault("kind").getStr()
      let cls = if kind.startsWith("allow"): "perm-btn allow" else: "perm-btn"
      let btn = mk("button", cls, optName)
      btn.setAttribute("type", "button".cstring)
      permChoiceKeys.add($permId & ":" & optId)
      permChoiceLabels.add(optName)
      btn.onclick = makePermClick(permId, optId)
      btnBox.appendChild(btn)
  card.appendChild(btnBox)
  let stateEl = mk("div", "perm-state hidden", "")
  card.appendChild(stateEl)
  if not chatListEl.isNil:
    append(chatListEl, card)
  permCardIds.add(permId)
  permCardBtns.add(btnBox)
  permCardState.add(stateEl)
  unreadAlert = true
  setDocTitle("[待审批] Drift".cstring)
  if not alertPillEl.isNil:
    alertPillEl.setAttribute("class", "alert-pill".cstring)
  scrollChatBottom()

proc finishPermissionCard(permId: int, optionId: string) =
  var optLabel = optionId
  let lookupKey = $permId & ":" & optionId
  for i in 0 ..< permChoiceKeys.len:
    if permChoiceKeys[i] == lookupKey:
      optLabel = permChoiceLabels[i]
      break
  for i in 0 ..< permCardIds.len:
    if permCardIds[i] == permId:
      permCardBtns[i].setAttribute("class", "perm-btns hidden".cstring)
      let note = if optLabel.len > 0: "已选择：" & optLabel else: "已取消或超时（按默认策略处理）"
      permCardState[i].textContent = note.cstring
      permCardState[i].setAttribute("class", "perm-state".cstring)
  clearUnreadAlert()
  scrollChatBottom()

proc clearAllRemoteUi() =
  chatListEl.textContent = "".cstring
  resetStreamGrouping()
  openThinkDetails.setLen(0)
  toolIds.setLen(0)
  toolTitleEls.setLen(0)
  toolStatusEls.setLen(0)
  toolOutEls.setLen(0)
  activePlanRowsEl = nil
  permCardIds.setLen(0)
  permCardBtns.setLen(0)
  permCardState.setLen(0)
  permChoiceKeys.setLen(0)
  permChoiceLabels.setLen(0)

proc findCmdIdx(id: int): int =
  for i in 0 ..< cmdIds.len:
    if cmdIds[i] == id: return i
  return -1

proc appendCommandCard(id: int, command, bodyText: string, running: bool, code = 0) =
  let card = mk("div", "cmd-card", "")
  let headText = "$ " & command & (if running: "  (运行中...)" else: "  exit=" & $code)
  let head = mk("div", "cmd-head", headText)
  if not running:
    head.style.setProperty("color", (if code == 0: "var(--success)" else: "var(--error)").cstring)
  let body = mk("pre", "cmd-body", bodyText)
  card.appendChild(head)
  card.appendChild(body)
  if not chatListEl.isNil:
    append(chatListEl, card)
  cmdIds.add(id)
  cmdHeads.add(head)
  cmdBodies.add(body)
  scrollChatBottom()

proc renderProjectRows() =
  if drawerListEl.isNil: return
  drawerListEl.textContent = ""
  if projNames.len == 0:
    append(drawerListEl, mk("div", "empty-hint", "暂无本地项目\n在桌面打开文件夹后会出现在这里"))
    return
  for i in 0 ..< projNames.len:
    let isAct = if i < projActive.len: projActive[i] else: false
    let row = mk("div", if isAct: "proj-row active" else: "proj-row", "")
    let rowPath = projPaths[i]
    let rowName = projNames[i]
    row.onclick = makeProjectOpenClick(rowPath)
    row.appendChild(mkSvgIcon(FolderIconPath, "proj-icon"))
    let mainCol = mk("div", "proj-main", "")
    mainCol.appendChild(mk("div", "proj-name", rowName))
    mainCol.appendChild(mk("div", "proj-sub", rowPath))
    row.appendChild(mainCol)
    if isAct:
      row.appendChild(mk("span", "proj-badge", "当前"))
    let addBtn = mk("button", "proj-add", "")
    addBtn.setAttribute("type", "button".cstring)
    addBtn.setAttribute("aria-label", ("为 " & rowName & " 新建 AI 会话").cstring)
    addBtn.appendChild(mkSvgIcon(AddIconPath, ""))
    let newSessionPath = rowPath
    addBtn.onclick = makeNewSessionClick(newSessionPath)
    row.appendChild(addBtn)
    drawerListEl.appendChild(row)

proc updateProjectsFromJson(items: JsonNode) =
  projNames.setLen(0)
  projPaths.setLen(0)
  projActive.setLen(0)
  if items.kind != JArray:
    renderProjectRows()
    return
  for item in items:
    projNames.add(item.getOrDefault("name").getStr())
    let p = item.getOrDefault("path").getStr()
    projPaths.add(p)
    let act = item.getOrDefault("active").getBool(false)
    projActive.add(act)
    if act: activeProjectPath = p
  renderProjectRows()

proc renderAttachBar() =
  if attachBarEl.isNil: return
  attachBarEl.textContent = ""
  if pendingImages.len == 0:
    attachBarEl.setAttribute("class", "attach-bar hidden".cstring)
    return
  attachBarEl.setAttribute("class", "attach-bar".cstring)
  for idx in 0 ..< pendingImages.len:
    let wrap = mk("div", "thumb-wrap", "")
    let img = document.createElement("img")
    img.setAttribute("class", "thumb".cstring)
    img.setAttribute("src", pendingImages[idx].getOrDefault("preview").getStr().cstring)
    wrap.appendChild(img)
    let delBtn = mk("button", "thumb-del", "×")
    delBtn.setAttribute("type", "button".cstring)
    let idxCopy = idx
    delBtn.onclick = makeRemoveThumbClick(idxCopy)
    wrap.appendChild(delBtn)
    attachBarEl.appendChild(wrap)

proc hideMentionPopup() =
  mentionOpen = false
  slashOpen = false
  lastMentionQuery = ""
  if not mentionPopEl.isNil:
    mentionPopEl.setAttribute("class", "mention-pop hidden".cstring)

proc renderMentionItems() =
  if mentionPopEl.isNil: return
  if not mentionOpen:
    mentionPopEl.setAttribute("class", "mention-pop hidden".cstring)
    return
  mentionPopEl.textContent = ""
  mentionPopEl.setAttribute("class", "mention-pop".cstring)
  if mentionItemsJson.len == 0:
    mentionPopEl.appendChild(mk("div", "empty-hint", "搜索文件中..."))
    return
  for item in mentionItemsJson:
    let rel = item.getOrDefault("rel").getStr()
    let name = item.getOrDefault("name").getStr()
    let row = mk("div", "mention-row", "")
    row.appendChild(mk("div", "file-name", "@" & name))
    row.appendChild(mk("div", "opt-sub", rel))
    row.onclick = makeMentionPickClick(rel)
    mentionPopEl.appendChild(row)

proc updateMentionState() =
  let val = $getElValue(inputEl)
  var cursor = selStart(inputEl)
  if cursor < 0 or cursor > val.len: cursor = val.len
  var p = cursor - 1
  while p >= 0 and val[p] notin {' ', '\t', '\n', '\r'} and val[p] != '@':
    dec p
  if p >= 0 and val[p] == '@' and (p == 0 or val[p - 1] in {' ', '\n', '\t'}):
    var q = ""
    if cursor > p + 1:
      q = val[p + 1 ..< cursor]
    mentionOpen = true
    mentionStart = p
    if q != lastMentionQuery:
      lastMentionQuery = q
      if isOpen:
        sendJson(%*{"type": "file.suggest", "query": q})
    renderMentionItems()
    return

  # Agent-advertised slash command completion (not hardcoded presets).
  if slashCommandsJson != nil and slashCommandsJson.kind == JArray and slashCommandsJson.len > 0 and
     val.len > 1 and val[0] == '/':
    var hasSpace = false
    for idx in 1 ..< cursor:
      if val[idx] in {' ', '\t', '\n', '\r'}:
        hasSpace = true
        break
    if not hasSpace:
      let q = val[1 ..< cursor].toLowerAscii()
      var matches: seq[JsonNode] = @[]
      for c in slashCommandsJson:
        let nm = c.getOrDefault("name").getStr()
        if nm.toLowerAscii().startsWith(q):
          matches.add(c)
      if matches.len > 0 and not mentionPopEl.isNil:
        mentionPopEl.textContent = "".cstring
        for c in matches:
          let nm = c.getOrDefault("name").getStr()
          let row = mk("div", "mention-row", "")
          row.appendChild(mk("div", "opt-label", "/" & nm))
          let desc = c.getOrDefault("description").getStr()
          if desc.len > 0:
            row.appendChild(mk("div", "opt-sub", desc))
          row.onclick = makeSlashPickClick(nm)
          mentionPopEl.appendChild(row)
        mentionOpen = false
        slashOpen = true
        mentionPopEl.setAttribute("class", "mention-pop".cstring)
        return
  hideMentionPopup()

proc handleServerJson(text: string) =
  var j: JsonNode
  try:
    j = parseJson(text)
  except CatchableError:
    return
  if j.kind != JObject: return
  let mtype = j.getOrDefault("type").getStr()
  case mtype
  of "theme", "welcome":
    if j.hasKey("colors"):
      applyThemeColors(j["colors"])
    if mtype == "welcome":
      if j.hasKey("history") and j["history"].kind == JArray:
        clearAllRemoteUi()
        for item in j["history"]:
          discard appendBubble(item.getOrDefault("role").getStr(), item.getOrDefault("text").getStr())
        scrollChatBottom()
      if j.hasKey("streaming"):
        streaming = j["streaming"].getBool(false)
        updateComposerButton()
      if j.hasKey("activeProject"):
        activeProjectPath = j["activeProject"].getStr()
      if j.hasKey("projects") and j["projects"].kind == JArray:
        updateProjectsFromJson(j["projects"])
      if j.hasKey("usage") and not usageLabelEl.isNil:
        let uText = j["usage"].getStr("")
        usageLabelEl.textContent = uText.cstring
        usageLabelEl.setAttribute("class", if uText.len > 0: "usage-bar".cstring else: "usage-bar hidden".cstring)
  of "agentModel":
    agentsJson = j.getOrDefault("agents")
    modelsJson = j.getOrDefault("models")
    if agentsJson == nil: agentsJson = newJArray()
    if modelsJson == nil: modelsJson = newJArray()
    modelLoadingFlag = j.getOrDefault("modelLoading").getBool(false)
    modesJson = j.getOrDefault("modes")
    if modesJson == nil or modesJson.kind != JArray:
      modesJson = newJArray()
    currentModeId = j.getOrDefault("currentModeId").getStr()
    if not agentPillEl.isNil:
      agentPillEl.textContent = j.getOrDefault("agentLabel").getStr("Agent").cstring
    if not modelPillEl.isNil:
      let ml = j.getOrDefault("modelLabel").getStr()
      modelPillEl.textContent = (if ml.len > 0: ml else: "选择模型").cstring
    if sheetKind.len > 0:
      renderSheetList()
  of "projects.list":
    if j.hasKey("items"):
      updateProjectsFromJson(j["items"])
  of "project.opened":
    activeProjectPath = j.getOrDefault("path").getStr()
    for i in 0 ..< projPaths.len:
      if i < projActive.len:
        projActive[i] = projPaths[i] == activeProjectPath
    renderProjectRows()
    setDrawerOpen(false)
    showToast("已切换到项目: " & j.getOrDefault("name").getStr())
  of "project.sessionStarted":
    setDrawerOpen(false)
    showToast("已新建 AI 会话: " & j.getOrDefault("name").getStr())
  of "ai.cleared":
    clearAllRemoteUi()
    streaming = false
    updateComposerButton()
    clearUnreadAlert()
  of "ai.user":
    discard appendBubble("user", j.getOrDefault("text").getStr())
    resetStreamGrouping()
    activePlanRowsEl = nil
    streaming = true
    updateComposerButton()
  of "ai.thought":
    appendLiveThought(j.getOrDefault("text").getStr())
    if not streaming:
      streaming = true
      updateComposerButton()
  of "ai.chunk":
    if activeStreamBubble.isNil:
      activeStreamBubble = mk("div", "msg assistant", "")
      if not chatListEl.isNil:
        append(chatListEl, activeStreamBubble)
      streamText = ""
      lastThinkBody = nil
      lastThinkDetails = nil
      curThoughtText = ""
    streamText.add(j.getOrDefault("text").getStr())
    activeStreamBubble.textContent = "".cstring
    renderMarkdown(activeStreamBubble, streamText)
    scrollChatBottom()
    if not streaming:
      streaming = true
      updateComposerButton()
  of "ai.tool":
    upsertToolCard(j)
  of "ai.plan":
    renderPlanCard(j.getOrDefault("text").getStr())
  of "ai.permission":
    appendPermissionCard(j.getOrDefault("permId").getInt(),
      j.getOrDefault("title").getStr(), j.getOrDefault("detail").getStr(), j.getOrDefault("options"))
  of "ai.commands":
    slashCommandsJson = j.getOrDefault("commands")
    if slashCommandsJson == nil or slashCommandsJson.kind != JArray:
      slashCommandsJson = newJArray()
  of "ai.usage":
    if not usageLabelEl.isNil:
      let uText = j.getOrDefault("text").getStr()
      usageLabelEl.textContent = uText.cstring
      usageLabelEl.setAttribute("class", if uText.len > 0: "usage-bar".cstring else: "usage-bar hidden".cstring)
  of "ai.permissionDone":
    finishPermissionCard(j.getOrDefault("permId").getInt(), j.getOrDefault("optionId").getStr())
  of "ai.done":
    let wasStreaming = streaming
    for d in openThinkDetails:
      d.removeAttribute("open".cstring)
    openThinkDetails.setLen(0)
    resetStreamGrouping()
    activePlanRowsEl = nil
    streaming = false
    updateComposerButton()
    if wasStreaming:
      triggerCompletionAlert()
  of "ai.error":
    discard appendBubble("assistant", "Error: " & j.getOrDefault("message").getStr())
    resetStreamGrouping()
    streaming = false
    updateComposerButton()
  of "file.suggest":
    if mentionOpen and j.getOrDefault("query").getStr() == lastMentionQuery:
      mentionItemsJson = j.getOrDefault("items")
      if mentionItemsJson == nil: mentionItemsJson = newJArray()
      renderMentionItems()
  of "command.started":
    let idVal = j.getOrDefault("id").getInt()
    appendCommandCard(idVal, j.getOrDefault("command").getStr(), "执行中，等待输出...", true)
  of "commandOutput":
    let idVal = j.getOrDefault("id").getInt()
    let idx = findCmdIdx(idVal)
    let code = j.getOrDefault("exitCode").getInt(0)
    let outputText = j.getOrDefault("output").getStr()
    let shownOut = if outputText.len > 0: outputText else: "(命令无输出)"
    if idx >= 0:
      cmdBodies[idx].textContent = shownOut.cstring
      let headLabel = "$ " & j.getOrDefault("command").getStr() & "  exit=" & $code
      cmdHeads[idx].textContent = headLabel.cstring
      cmdHeads[idx].style.setProperty("color", (if code == 0: "var(--success)" else: "var(--error)").cstring)
      scrollChatBottom()
    else:
      appendCommandCard(idVal, j.getOrDefault("command").getStr(), shownOut, false, code)
    clearUnreadAlert()
  of "toast":
    showToast(j.getOrDefault("message").getStr())
  else:
    discard

proc queryToken(): string =
  let href = $window.location.href
  let idx = href.find("token=")
  if idx < 0: return ""
  var s = href[idx + 6 .. ^1]
  let amp = s.find('&')
  if amp >= 0: s = s[0 ..< amp]
  return s

proc connectWs() =
  reconnectPending = false
  let href = $window.location.href
  let scheme = if href.startsWith("https"): "wss://" else: "ws://"
  let url = scheme & $window.location.host & "/ws?token=" & queryToken()
  updateConnectionUi("连接中...", statusCssColor("connecting"))
  try:
    ws = newWs(url.cstring)
  except CatchableError:
    ws = nil
  if ws == nil:
    reconnectPending = true
    jsSetTimeout(proc() = connectWs(), reconnectMs)
    reconnectMs = min(5000, reconnectMs * 2)
    return

  setWsOnOpen(ws, proc() =
    isOpen = true
    reconnectMs = 1000
    updateConnectionUi("已连接", statusCssColor("connected"))
    sendJson(%*{"type": "hello", "clientId": clientId})
  )
  setWsOnClose(ws, proc() =
    isOpen = false
    streaming = false
    activeStreamBubble = nil
    updateComposerButton()
    updateConnectionUi("重连中...", statusCssColor("error"))
    if not reconnectPending:
      reconnectPending = true
      jsSetTimeout(proc() = connectWs(), reconnectMs)
      reconnectMs = min(5000, reconnectMs * 2)
  )
  setWsOnMessage(ws, proc(e: WsMsgEvent) =
    handleServerJson($evData(e))
  )

proc generateClientId(): string =
  try:
    let saved = window.localStorage.getItem("driftRemoteClientId")
    if saved.len > 0:
      return $saved
  except CatchableError:
    discard
  randomize()
  let hexChars = "0123456789abcdef"
  for i in 0 ..< 16:
    result.add(hexChars[rand(hexChars.len - 1)])
  try:
    window.localStorage.setItem("driftRemoteClientId", result.cstring)
  except CatchableError:
    discard

proc makePermClick(pid: int, optId: string): proc(ev: dom.Event) {.closure.} =
  return proc(ev: dom.Event) {.closure.} =
    sendJson(%*{"type": "permission.reply", "permId": pid, "optionId": optId})

proc makeModeRowClick(modeId: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    sendJson(%*{"type": "select.mode", "value": modeId})
    setSheetOpen("")

proc makeSlashPickClick(cmdName: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    stopPropagation(ev)
    setElValue(inputEl, ("/" & cmdName & " ").cstring)
    hideMentionPopup()

proc makeAgentRowClick(aid: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    sendJson(%*{"type": "select.agent", "id": aid})
    setSheetOpen("")
    showToast("正在切换 Agent...")

proc makeModelRowClick(kind, idVal, prov: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    var sel: JsonNode
    if kind == "model":
      sel = %*{"type": "select.model", "kind": "model", "provider": prov, "id": idVal}
    elif kind == "preset":
      sel = %*{"type": "select.model", "kind": "preset", "id": idVal}
    else:
      sel = %*{"type": "select.model", "kind": "acp", "id": idVal}
    sendJson(sel)
    setSheetOpen("")

proc makeProjectOpenClick(rowPath: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    sendJson(%*{"type": "project.open", "path": rowPath})

proc makeNewSessionClick(newSessionPath: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    stopPropagation(ev)
    sendJson(%*{"type": "project.newSession", "path": newSessionPath})

proc makeRemoveThumbClick(idxToRemove: int): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    stopPropagation(ev)
    if idxToRemove >= 0 and idxToRemove < pendingImages.len:
      pendingImages.delete(idxToRemove)
      renderAttachBar()

proc makeMentionPickClick(rel: string): proc(ev: dom.Event) {.closure.} =
  result = proc(ev: dom.Event) =
    stopPropagation(ev)
    let val = $getElValue(inputEl)
    var cursor = selStart(inputEl)
    if cursor < 0 or cursor > val.len: cursor = val.len
    if mentionStart < 0 or mentionStart > cursor:
      hideMentionPopup()
      return
    let before = val[0 ..< mentionStart]
    let after = if cursor < val.len: val[cursor .. ^1] else: ""
    let newVal = before & ("@" & rel & " ") & after
    setElValue(inputEl, newVal.cstring)
    hideMentionPopup()
    focus(inputEl)



proc buildUi() =
  let styleEl = document.createElement("style")
  styleEl.textContent = appCss().cstring
  document.head.appendChild(styleEl)

  appRoot = document.getElementById("app")
  appRoot.textContent = ""

  # Top bar: hamburger, status dot, title, connection label
  let topbar = mk("div", "topbar", "")
  let menuBtn = mk("button", "icon-btn", "")
  menuBtn.setAttribute("type", "button".cstring)
  menuBtn.setAttribute("aria-label", "项目列表".cstring)
  menuBtn.appendChild(mkSvgIcon(MenuIconPath, ""))
  menuBtn.onclick = proc(ev: dom.Event) =
    setDrawerOpen(true)
  append(topbar, menuBtn)
  statusDotEl = mk("span", "dot", "")
  append(topbar, statusDotEl)
  append(topbar, mk("span", "title", "Drift Remote"))
  connLabelEl = mk("span", "conn", "连接中...")
  append(topbar, connLabelEl)
  append(appRoot, topbar)

  # Main chat page
  let chatPage = mk("div", "page", "")
  chatListEl = mk("div", "chat-list", "")
  append(chatListEl, mk("div", "empty-hint", "连接后同步 AI 对话\n可以直接在手机上给 AI 发消息、发图片、@引用文件"))
  append(chatPage, chatListEl)

  # Bottom composer card: textarea + bottom tool row (attach, agent/model, send)
  let composerWrap = mk("div", "composer-wrap", "")
  attachBarEl = mk("div", "attach-bar hidden", "")
  append(composerWrap, attachBarEl)
  usageLabelEl = mk("div", "usage-bar hidden", "")
  append(composerWrap, usageLabelEl)
  let composerBox = mk("div", "composer-box", "")
  let composerTools = mk("div", "composer-tools", "")
  let attachBtn = mk("button", "icon-btn", "")
  attachBtn.setAttribute("type", "button".cstring)
  attachBtn.setAttribute("aria-label", "添加图片".cstring)
  attachBtn.appendChild(mkSvgIcon(FileMediaIconPath, ""))

  fileInputEl = document.createElement("input")
  fileInputEl.setAttribute("type", "file".cstring)
  fileInputEl.setAttribute("accept", "image/*".cstring)
  fileInputEl.setAttribute("style", "display:none".cstring)
  composerBox.appendChild(fileInputEl)

  fileInputEl.addEventListener("change", proc(ev: dom.Event) =
    if fileCountOf(fileInputEl) <= 0: return
    let blob = fileAt(fileInputEl, 0)
    let sz = blobSizeOf(blob)
    if sz <= 0 or sz > 6500000:
      showToast("图片过大或为空（请选择 6MB 以内的图片）")
      setElValue(fileInputEl, "")
      return
    let reader = newFileReader()
    let readerRef = reader
    reader.addEventListener("load", proc(ev: dom.Event) =
      let dataUrl = $readerRef.resultAsString()
      let commaIdx = dataUrl.find(',')
      if commaIdx <= 5:
        setElValue(fileInputEl, "")
        return
      let header = dataUrl[0 ..< commaIdx]
      let semiIdx = header.find(';')
      let mime = if semiIdx > 5: header[5 ..< semiIdx] else: "image/png"
      let b64 = dataUrl[commaIdx + 1 .. ^1]
      if pendingImages.len < 3:
        pendingImages.add(%*{"mime": mime, "data": b64, "preview": dataUrl})
        renderAttachBar()
      else:
        showToast("最多附带 3 张图片")
      setElValue(fileInputEl, "")
    )
    reader.readAsDataURL(blob)
  )

  attachBtn.onclick = proc(ev: dom.Event) =
    elClick(fileInputEl)


  inputEl = document.createElement("textarea")
  inputEl.setAttribute("class", "input".cstring)
  inputEl.setAttribute("rows", "1".cstring)
  inputEl.setAttribute("placeholder", "发消息，@ 引用文件，/ 斜杠命令...".cstring)
  inputEl.addEventListener("input", proc(ev: dom.Event) =
    updateMentionState()
  )

  sendBtnEl = mk("button", "btn", "发送")
  sendBtnEl.setAttribute("type", "button".cstring)
  sendBtnEl.onclick = proc(ev: dom.Event) =
    if streaming:
      sendJson(%*{"type": "ai.stop"})
    else:
      let txt = strip($getElValue(inputEl))
      var imgsOut = newJArray()
      for img in pendingImages:
        imgsOut.add(%*{"mime": img.getOrDefault("mime").getStr(),
                       "data": img.getOrDefault("data").getStr()})
      if txt.len == 0 and imgsOut.len == 0: return
      if not isOpen:
        showToast("连接尚未建立，请稍候...")
        return
      sendJson(%*{"type": "ai.prompt", "text": txt, "images": imgsOut})
      setElValue(inputEl, "")
      pendingImages.setLen(0)
      renderAttachBar()
      hideMentionPopup()
      clearUnreadAlert()
      streaming = true
      updateComposerButton()

  agentPillEl = mk("button", "pill", "Agent")
  agentPillEl.setAttribute("type", "button".cstring)
  agentPillEl.onclick = proc(ev: dom.Event) =
    setSheetOpen("agent")
    renderSheetList()
    sendJson(%*{"type": "get.agentModel"})
  modelPillEl = mk("button", "pill", "模型")
  modelPillEl.setAttribute("type", "button".cstring)
  modelPillEl.onclick = proc(ev: dom.Event) =
    setSheetOpen("model")
    renderSheetList()
    sendJson(%*{"type": "get.agentModel"})

  # Attach thumbnails bar sits above the rounded input box inside composer-wrap
  append(composerBox, inputEl)
  append(composerTools, attachBtn)
  append(composerTools, agentPillEl)
  append(composerTools, modelPillEl)
  append(composerTools, sendBtnEl)
  append(composerBox, composerTools)
  append(composerWrap, composerBox)
  append(chatPage, composerWrap)
  append(appRoot, chatPage)

  # Mention popup
  mentionPopEl = mk("div", "mention-pop hidden", "")
  append(appRoot, mentionPopEl)

  # Completion alert pill
  alertPillEl = mk("div", "alert-pill hidden", "收到新回复 · 点击查看")
  alertPillEl.onclick = proc(ev: dom.Event) =
    clearUnreadAlert()
    scrollChatBottom()
  append(appRoot, alertPillEl)

  # Bottom sheet for Agent / Model selection
  sheetMaskEl = mk("div", "sheet-mask", "")
  sheetMaskEl.onclick = proc(ev: dom.Event) =
    setSheetOpen("")
  append(appRoot, sheetMaskEl)

  sheetEl = mk("div", "sheet", "")
  let sheetHeader = mk("div", "sheet-header", "")
  sheetTitleEl = mk("span", "sheet-title", "选择")
  let sheetClose = mk("button", "icon-btn", "")
  sheetClose.setAttribute("type", "button".cstring)
  sheetClose.appendChild(mkSvgIcon(CloseIconPath, ""))
  sheetClose.onclick = proc(ev: dom.Event) =
    setSheetOpen("")
  append(sheetHeader, sheetTitleEl)
  append(sheetHeader, sheetClose)
  append(sheetEl, sheetHeader)
  sheetListEl = mk("div", "sheet-list", "")
  append(sheetEl, sheetListEl)
  append(appRoot, sheetEl)

  # Left slide drawer for projects
  drawerMaskEl = mk("div", "drawer-mask", "")
  drawerMaskEl.onclick = proc(ev: dom.Event) =
    setDrawerOpen(false)
  append(appRoot, drawerMaskEl)

  drawerEl = mk("div", "drawer", "")
  let drawerHeader = mk("div", "drawer-header", "")
  append(drawerHeader, mk("span", "drawer-title", "项目列表"))
  let closeBtn = mk("button", "icon-btn", "")
  closeBtn.setAttribute("type", "button".cstring)
  closeBtn.setAttribute("aria-label", "关闭".cstring)
  closeBtn.appendChild(mkSvgIcon(CloseIconPath, ""))
  closeBtn.onclick = proc(ev: dom.Event) =
    setDrawerOpen(false)
  append(drawerHeader, closeBtn)
  append(drawerEl, drawerHeader)
  drawerListEl = mk("div", "drawer-list", "")
  append(drawerEl, drawerListEl)
  append(appRoot, drawerEl)

  toastEl = mk("div", "toast hidden", "")
  append(document.body, toastEl)

  # Hidden audio element for completion chime (pure Nim generated WAV data URI)
  audioEl = document.createElement("audio")
  audioEl.setAttribute("src", buildBeepWavUri().cstring)
  audioEl.setAttribute("muted", "muted".cstring)
  append(document.body, audioEl)

  # Unlock audio on first user gesture, clear alert on visibility or interaction
  appRoot.addEventListener("click", proc(ev: dom.Event) =
    if not audioUnlocked and not audioEl.isNil:
      try:
        playAudio(audioEl)
      except CatchableError:
        discard
      audioUnlocked = true
  )
  document.addEventListener("visibilitychange", proc(ev: dom.Event) =
    if ($document.visibilityState) == "visible":
      clearUnreadAlert()
  )

proc main() =
  clientId = generateClientId()
  buildUi()
  updateComposerButton()
  connectWs()

main()
