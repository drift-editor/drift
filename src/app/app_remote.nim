## Remote access wiring for App (status bar icon, dialog, WS bridge).

import std/[base64, strutils]
import ../remote_shared/ui_tokens

proc hexForTokenKey(key: string): string =
  var c = currentTheme.getColor(tcBackground)
  case key
  of "tcBackground": c = currentTheme.getColor(tcBackground)
  of "tcSurface": c = currentTheme.getColor(tcSurface)
  of "tcSurfaceHover": c = currentTheme.getColor(tcSurfaceHover)
  of "tcBorder": c = currentTheme.getColor(tcBorder)
  of "tcText": c = currentTheme.getColor(tcText)
  of "tcTextSecondary": c = currentTheme.getColor(tcTextSecondary)
  of "tcTextDisabled": c = currentTheme.getColor(tcTextDisabled)
  of "tcAccent": c = currentTheme.getColor(tcAccent)
  of "tcAccentHover": c = currentTheme.getColor(tcAccentHover)
  of "tcSuccess": c = currentTheme.getColor(tcSuccess)
  of "tcWarning": c = currentTheme.getColor(tcWarning)
  of "tcError": c = currentTheme.getColor(tcError)
  of "tcLineNumber": c = currentTheme.getColor(tcLineNumber)
  else: discard
  if int(c.a) < 255:
    result = "rgba(" & $int(c.r) & "," & $int(c.g) & "," & $int(c.b) & "," &
             formatFloat(float(c.a) / 255.0, ffDecimal, 3) & ")"
  else:
    result = "#" & toHex(int(c.r), 2).toLowerAscii() &
                     toHex(int(c.g), 2).toLowerAscii() &
                     toHex(int(c.b), 2).toLowerAscii()

proc remoteThemeColorsJson(): JsonNode =
  result = newJObject()
  for pair in ThemeTokenPairs:
    result[pair.cssVar] = newJString(hexForTokenKey(pair.tokenKey))

proc remoteThemeCssText(): string =
  result = ":root{"
  for pair in ThemeTokenPairs:
    result.add(pair.cssVar & ":" & hexForTokenKey(pair.tokenKey) & ";")
  result.add("}")

var remoteThemeCheckTick = 0

proc refreshRemoteDialog(app: App) =
  if app.remoteDialog == nil or app.remoteServer == nil:
    return
  let running = app.remoteServer.isRunning()
  app.remoteDialog.updateState(
    running,
    if running: app.remoteServer.url() else: "",
    "",
    if running: app.remoteServer.connectedClients() else: 0
  )

proc toggleRemoteServer(app: App) =
  initRemoteRunner()
  if app.remoteServer == nil:
    app.remoteServer = newRemoteServer()
  if app.remoteServer.isRunning():
    app.remoteServer.stop()
  else:
    app.remoteServer.setRemoteThemeCss(remoteThemeCssText())
    if not app.remoteServer.start(preferredPort = 8765):
      discard app.remoteServer.start(preferredPort = 0)
    if not app.remoteServer.isRunning():
      discard app.notificationManager.error("Failed to start remote server")
  app.refreshRemoteDialog()

proc openRemoteDialog(app: App) =
  if app.remoteDialog == nil:
    return
  app.refreshRemoteDialog()
  app.remoteDialog.show(app.width, app.height)

proc pushRemoteJson(app: App, j: JsonNode, targetClientId = "") =
  if app.remoteServer == nil or not app.remoteServer.isRunning():
    return
  app.remoteServer.pushRemoteOutbound($j, targetClientId)

proc pushAiToRemote(app: App, j: JsonNode) =
  if app.remoteServer != nil and app.remoteServer.isRunning():
    app.remoteServer.pushRemoteOutbound($j, "")

proc currentWorkspacePath(app: App): string =
  let w = app.workspaceRoot()
  if w.len > 0 and dirExists(w):
    return w
  return ""

proc addUniqueProjectPath(seen: var seq[string], p: string) =
  if p.len == 0 or not dirExists(p): return
  for s in seen:
    if s == p: return
  seen.add(p)

proc buildRemoteProjectsJson(app: App): JsonNode =
  result = newJArray()
  let current = currentWorkspacePath(app)
  var seen: seq[string] = @[]
  if current.len > 0:
    addUniqueProjectPath(seen, current)
  for entry in app.recentFiles:
    if entry.isFolder:
      addUniqueProjectPath(seen, entry.path)
  if seen.len == 0:
    for entry in app.recentFiles:
      addUniqueProjectPath(seen, entry.path)
  for p in seen:
    let nm = p.extractFilename()
    result.add(%*{
      "name": (if nm.len > 0: nm else: p),
      "path": p,
      "active": p == current
    })

proc isAllowedRemoteProject(app: App, path: string): bool =
  if path.len == 0 or not dirExists(path):
    return false
  if path == currentWorkspacePath(app):
    return true
  for entry in app.recentFiles:
    if entry.isFolder and entry.path == path:
      return true
  false

proc buildAgentModelJson(app: App): JsonNode =
  let isBuiltin = isHttpAgent(app.config.aiAgent)
  var modelLabel = app.aiPanel.activeModelName
  let curPreset = app.config.aiModelPreset.toLowerAscii()
  var models = newJArray()
  if isBuiltin:
    for preset in ["auto", "lightweight", "heavyweight"]:
      let labelText = case preset
        of "auto": "Auto (自动路由 preset)"
        of "lightweight": "Lightweight (轻量 preset)"
        else: "Heavyweight (重型 preset)"
      models.add(%*{"kind": "preset", "id": preset, "label": labelText,
                    "sub": "", "current": curPreset == preset})
    let (effProv, effModel) = cfg.effectiveModel(app.config)
    for m in allBuiltinModels(app.config):
      let key = m.providerId & "/" & m.model
      if app.config.aiEnabledModels.len > 0 and key notin app.config.aiEnabledModels:
        continue
      let isCur = effProv == m.providerId and effModel == m.model
      models.add(%*{"kind": "model", "provider": m.providerId, "id": m.model,
                    "label": m.label, "sub": m.providerId, "current": isCur})
    if modelLabel.len == 0:
      modelLabel = effModel
  else:
    for opt in app.acpModelOptions:
      models.add(%*{"kind": "acp", "id": opt.value, "label": opt.label,
                    "sub": opt.description, "current": opt.value == app.acpCurrentModelValue})
    if app.acpCurrentModelValue.len > 0:
      modelLabel = app.acpCurrentModelValue
  var agents = newJArray()
  for a in CommonAgents:
    if a.id == "custom" and app.config.aiCommand.len == 0:
      continue
    agents.add(%*{"id": a.id, "label": a.label, "current": a.id == app.config.aiAgent})
  var modesArr = newJArray()
  var modeLabel = ""
  for m in app.acpModes:
    modesArr.add(%*{"id": m.id, "label": m.label, "description": m.description})
    if m.id == app.acpCurrentModeId:
      modeLabel = m.label
  result = %*{
    "type": "agentModel",
    "currentAgent": app.config.aiAgent,
    "agentLabel": agentLabel(app.config.aiAgent),
    "agents": agents,
    "isBuiltin": isBuiltin,
    "modelLabel": modelLabel,
    "modelLoading": (not isBuiltin and not app.acpModelsReported and app.acpModelOptions.len == 0),
    "models": models,
    "modes": modesArr,
    "currentModeId": app.acpCurrentModeId,
    "modeLabel": modeLabel
  }

proc pushAgentModel(app: App, targetClientId: string = "") =
  pushRemoteJson(app, buildAgentModelJson(app), targetClientId)

proc sendRemoteSnapshot(app: App, targetClientId: string) =
  var history = newJArray()
  for m in app.aiPanel.messages:
    if m.role == "user" or m.role == "assistant":
      if m.thinking.len > 0:
        history.add(%*{"role": "thinking", "text": m.thinking})
      if m.content.len > 0:
        history.add(%*{"role": m.role, "text": m.content})
  let w = %*{
    "type": "welcome",
    "colors": remoteThemeColorsJson(),
    "history": history,
    "streaming": app.aiPanel.isStreaming,
    "activeProject": currentWorkspacePath(app),
    "projects": buildRemoteProjectsJson(app)
  }
  pushRemoteJson(app, w, targetClientId)
  pushAgentModel(app, targetClientId)
  if app.acpCommandsJson.len > 0:
    var cmdArr = newJArray()
    try: cmdArr = parseJson(app.acpCommandsJson)
    except CatchableError: discard
    pushRemoteJson(app, %*{"type": "ai.commands", "commands": cmdArr}, targetClientId)
  if app.acpUsageText.len > 0:
    pushRemoteJson(app, %*{"type": "ai.usage", "text": app.acpUsageText}, targetClientId)


proc relPathInWorkspace(root, path: string): string =
  if root.len > 0 and path.startsWith(root & "/") and path.len > root.len + 1:
    return path[root.len + 1 .. ^1]
  return path

proc buildFileSuggestJson(app: App, query: string): JsonNode =
  result = newJArray()
  let q = query.toLowerAscii()
  let root = currentWorkspacePath(app)
  var count = 0
  for it in app.buildQuickOpenFiles():
    if it.path.len == 0: continue
    if q.len > 0 and not it.name.toLowerAscii().contains(q) and
       not it.path.toLowerAscii().contains(q):
      continue
    result.add(%*{"name": it.name, "rel": relPathInWorkspace(root, it.path), "path": it.path})
    inc count
    if count >= 15: break

proc expandMentionedFiles(app: App, text: string): string =
  result = text
  var extra = ""
  let root = currentWorkspacePath(app)
  var seen: seq[string] = @[]
  for tok in text.splitWhitespace():
    if tok.len <= 1 or tok.len > 220 or tok[0] != '@': continue
    var cand = tok[1 .. ^1]
    if cand.len >= 2 and cand[0] == '"' and cand[^1] == '"':
      cand = cand[1 .. ^2]
    let fp = if (cand.startsWith('/') or (cand.len > 1 and cand[1] == ':')): cand else: root / cand
    var already = false
    for s in seen:
      if s == fp: already = true
    if already: continue
    if not fileExists(fp): continue
    try:
      let sz = getFileSize(fp)
      if sz < 0 or sz > 65536: continue
      let content = readFile(fp)
      if content.len == 0: continue
      let checkLen = min(content.len, 512)
      if '\0' in content[0 ..< checkLen]: continue
      seen.add(fp)
      let snippet = content[0 ..< min(content.len, 20000)]
      extra.add("\n\nReferenced file (" & cand & "):\n```\n" & snippet & "\n```")
      if extra.len >= 48000:
        extra = extra[0 ..< 48000]
        break
    except CatchableError:
      discard
  result.add(extra)

proc saveRemoteImages(j: JsonNode): tuple[parts: seq[AcpImagePart], paths: seq[string]] =
  result = (parts: @[], paths: @[])
  if j.kind != JArray: return
  let dir = getTempDir() / "drift_remote_uploads"
  try: createDir(dir) except CatchableError: discard
  var count = 0
  for item in j:
    if count >= 3: break
    let b64 = item.getOrDefault("data").getStr()
    if b64.len == 0 or b64.len > 9_000_000: continue
    let mime = item.getOrDefault("mime").getStr("image/png")
    try:
      let raw = base64.decode(b64)
      if raw.len == 0 or raw.len > 6_500_000: continue
      var ext = ".png"
      if mime.contains("jpeg") or mime.contains("jpg"): ext = ".jpg"
      elif mime.contains("gif"): ext = ".gif"
      elif mime.contains("webp"): ext = ".webp"
      let fname = dir / ("img_" & $getMonoTime().ticks & "_" & $count & ext)
      writeFile(fname, raw)
      result.parts.add(AcpImagePart(mimeType: mime, data: b64))
      result.paths.add(fname)
      inc count
    except CatchableError:
      discard

proc sendRemotePrompt(app: App, displayText, modelText: string,
                      parts: seq[AcpImagePart], paths: seq[string]) =
  var bubbleTxt = displayText
  if parts.len > 0:
    let tag = "[图片 x" & $parts.len & "]"
    bubbleTxt = if displayText.len > 0: displayText & "\n" & tag else: tag
  app.aiPanel.messages.add(ChatMessage(role: "user", content: bubbleTxt))
  while app.aiPanel.messages.len > 200:
    app.aiPanel.messages.delete(0)
  app.aiPanel.inputText = ""
  app.aiPanel.invalidateBubbleCache()
  app.aiPanel.isStreaming = true
  try:
    if app.aiThread == nil:
      app.aiThread = newAIThread(app.config, aiWorkspaceRoot(app))
    app.aiThread.setRemoteApproval(true)
  except CatchableError as e:
    app.aiPanel.isStreaming = false
    pushRemoteJson(app, %*{"type": "ai.error", "message": "启动 AI 失败: " & e.msg})
    pushRemoteJson(app, %*{"type": "ai.done"})
    return
  let modelPrompt = app.buildAiPrompt(modelText)
  if isHttpAgent(app.config.aiAgent):
    app.aiThread.sendMessage(textWithImageFallback(modelPrompt, paths))
  else:
    app.aiThread.sendMessageWithImages(modelPrompt, parts, paths)
  pushRemoteJson(app, %*{"type": "ai.user", "text": bubbleTxt})

proc handleAgentModelSelect(app: App, j: JsonNode) =
  let kind = j.getOrDefault("kind").getStr()
  case kind
  of "preset":
    let p = j.getOrDefault("id").getStr()
    if p in ["auto", "lightweight", "heavyweight"]:
      app.selectPreset(p)
  of "model":
    let provider = j.getOrDefault("provider").getStr()
    let model = j.getOrDefault("id").getStr()
    if provider.len > 0 and model.len > 0:
      let curP = app.config.aiModelPreset.toLowerAscii()
      let targetP = if curP in ["auto", "lightweight", "heavyweight"]: curP else: "lightweight"
      app.selectModelForPreset(targetP, provider, model)
      app.selectPreset(targetP)
  of "acp":
    let val = j.getOrDefault("id").getStr()
    if val.len > 0 and app.aiThread != nil:
      app.aiThread.setAcpModel(val, app.acpModelConfigId)
  else:
    discard

proc pollRemoteBridge(app: App) =
  if app.remoteServer == nil or not app.remoteServer.isRunning():
    return

  # Sync theme CSS for HTML and push live theme changes (checked at ~2Hz).
  let nowTick = getTicks()
  if nowTick - remoteThemeCheckTick > 500:
    remoteThemeCheckTick = nowTick
    let css = remoteThemeCssText()
    app.remoteServer.setRemoteThemeCss(css)

  for r in drainCommandResults():
    pushRemoteJson(app, %*{"type": "commandOutput", "command": r.command,
                          "id": r.id, "output": r.output, "exitCode": r.exitCode}, r.clientId)

  let incoming = app.remoteServer.drainRemoteInbound()
  var handled = 0
  for msg in incoming:
    inc handled
    if handled > 60:
      break
    var j: JsonNode
    try:
      j = parseJson(msg.payload)
    except CatchableError:
      continue
    if j.kind != JObject:
      continue
    let mtype = j.getOrDefault("type").getStr()
    case mtype
    of "hello", "status.get":
      sendRemoteSnapshot(app, msg.clientId)
    of "ai.prompt":
      let txt = j.getOrDefault("text").getStr().strip()
      let savedImgs = saveRemoteImages(j.getOrDefault("images"))
      if txt.len > 0 or savedImgs.parts.len > 0:
        let expanded = expandMentionedFiles(app, txt)
        sendRemotePrompt(app, txt, expanded, savedImgs.parts, savedImgs.paths)
    of "file.suggest":
      let q = j.getOrDefault("query").getStr()
      pushRemoteJson(app, %*{"type": "file.suggest", "query": q,
                            "items": buildFileSuggestJson(app, q)}, msg.clientId)
    of "get.agentModel":
      pushAgentModel(app, msg.clientId)
      if not isHttpAgent(app.config.aiAgent) and app.acpModelOptions.len == 0 and
         not app.acpModelsReported:
        if app.aiThread == nil:
          try:
            app.aiThread = newAIThread(app.config, aiWorkspaceRoot(app))
          except CatchableError:
            discard
        pushAgentModel(app, msg.clientId)
    of "select.agent":
      let aid = j.getOrDefault("id").getStr()
      var validAgent = false
      for a in CommonAgents:
        if a.id == aid and not (a.id == "custom" and app.config.aiCommand.len == 0):
          validAgent = true
      if validAgent:
        app.selectAgent(aid)
        pushAgentModel(app)
        sendRemoteSnapshot(app, msg.clientId)
    of "select.model":
      handleAgentModelSelect(app, j)
      pushAgentModel(app)
    of "run.command":
      let cmd = j.getOrDefault("command").getStr().strip()
      var root = currentWorkspacePath(app)
      if root.len == 0: root = getCurrentDir()
      if cmd.len > 0:
        let cid = j.getOrDefault("id").getInt()
        pushRemoteJson(app, %*{"type": "command.started", "id": cid, "command": cmd}, msg.clientId)
        if not startRemoteCommand(cid, msg.clientId, cmd, root):
          pushRemoteJson(app, %*{"type": "commandOutput", "command": cmd,
            "id": cid, "output": "未执行：同时运行的命令过多或命令为空（最多同时 3 个）。", "exitCode": -1},
            msg.clientId)
    of "ai.stop":
      if app.aiPanel.onStop != nil:
        app.aiPanel.onStop()
    of "permission.reply":
      if app.aiThread != nil:
        let pid = j.getOrDefault("permId").getInt()
        let optId = j.getOrDefault("optionId").getStr()
        app.aiThread.replyPermission(pid, optId)
    of "select.mode":
      if app.aiThread != nil:
        let modeVal = j.getOrDefault("value").getStr()
        if modeVal.len > 0:
          app.aiThread.setAcpMode(modeVal)
    of "projects.list":
      pushRemoteJson(app, %*{"type": "projects.list", "items": buildRemoteProjectsJson(app)},
                     msg.clientId)
    of "project.open":
      let p = j.getOrDefault("path").getStr()
      if isAllowedRemoteProject(app, p):
        app.openFolder(p)
        app.addRecentFolder(p)
        pushRemoteJson(app, %*{"type": "project.opened", "path": p, "name": p.extractFilename},
                       msg.clientId)
      else:
        pushRemoteJson(app, %*{"type": "toast", "message": "该项目不在本地项目列表中"},
                       msg.clientId)
    of "project.newSession":
      let p = j.getOrDefault("path").getStr()
      if isAllowedRemoteProject(app, p):
        app.openFolder(p)
        app.addRecentFolder(p)
        if app.aiPanel.onNewChat != nil:
          app.aiPanel.onNewChat()
        # Broadcast fresh snapshot (empty history, updated active project) to all phones.
        sendRemoteSnapshot(app, "")
        pushRemoteJson(app, %*{"type": "project.sessionStarted", "path": p, "name": p.extractFilename},
                       msg.clientId)
      else:
        pushRemoteJson(app, %*{"type": "toast", "message": "该项目不在本地项目列表中"},
                       msg.clientId)
    else:
      discard
