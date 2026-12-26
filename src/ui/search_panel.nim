## Search/Replace Panel - Sidebar and inline editor search
import std/[os, nre, tables, sequtils]
import uirelays
import uirelays/[coords, screen, input]
import ../widgets/synedit
import ../widgets/widgets
import theme, icons
import ../utils/dir_search
import ../core/config
import ../editor/buffer_search

const
  HEADER_HEIGHT = 28
  INPUT_HEIGHT = 26
  TOGGLE_SIZE = 20
  PADDING = 8
  MODE_TAB_H = 22
  ACTION_BTN_H = 24
  FILE_GROUP_H = 22
  RESULT_ITEM_HEIGHT = 22
  SCROLLBAR_WIDTH = 8
  InlineSearchHeight* = 38

type
  SearchMode* = enum
    smCurrentFile
    smWorkspace

  FileMatch* = object
    a*, b*: int            # character positions in current file

  WorkspaceMatch* = object
    path*: string
    line*: int             # 0-based
    col*: int              # 0-based byte column in the original line
    matchLen*: int
    preview*: string
    previewCol*: int       # byte offset of match start within `preview`

  WorkspaceFileGroup* = object
    path*: string
    matchIndices*: seq[int]
    expanded*: bool

  SearchPanel* = object
    font*: Font
    fm*: FontMetrics
    mode*: SearchMode = smCurrentFile
    findText*: string = ""
    replaceText*: string = ""
    caseSensitive*: bool = false
    useRegex*: bool = false
    wholeWord*: bool = false
    isVisible*: bool = false
    inline*: bool = false
    # current file search state
    currentMatchIndex*: int = -1
    matches*: seq[FileMatch] = @[]
    bufferSearch: BufferSearch
    # workspace search state
    workspaceMatches*: seq[WorkspaceMatch] = @[]
    workspaceGroups*: seq[WorkspaceFileGroup] = @[]
    workspaceRoot*: string = ""
    workspaceSearchInProgress*: bool = false
    workspaceSummary*: string = ""
    dirSearch: DirSearch
    onCollectUnsaved*: proc(): seq[tuple[path: string, text: string]]
    # shared UI state
    focus*: int = 0
    findCursor*: int = 0
    replaceCursor*: int = 0
    resultScroll*: int = 0
    resultMaxScroll*: int = 0
    errorText*: string = ""
    statusText*: string = ""
    workspaceSearchPending*: bool = false
    workspaceSearchDueTick*: int = 0
    altToggleTick*: int = -1
    # transient mouse state
    hoveredButton*: int = -1
    hoverInput*: bool = false
    hoveredResult*: int = -1
    hoveredGroupIndex*: int = -1
    # Cached text and line-start offsets (computed once per buffer version)
    lastText*: string = ""
    lastCacheId*: int = -1
    lineOffsets*: seq[int] = @[0]
    lineOffsetsCacheId*: int = -1
    bounds*: Rect
    # cursor blink
    cursorVisible*: bool = true
    lastBlinkTick*: int = 0
    # search history
    searchHistory*: seq[string] = @[]
    historyIndex*: int = 0
    # callback
    onWorkspaceResultClick*: proc(path: string; line, col: int)

  OnWorkspaceResultClick* = proc(path: string; line, col: int)
    ## Callback type invoked when the user selects a workspace search result.

const markerBg = color(55, 60, 45, 255)
const matchHighlightColor = color(234, 154, 40, 255)

# Exclusions for workspace search
const ExcludedDirs = [".git", "node_modules", ".nimble", "dist", "build", ".cache"]
const ExcludedExts = [".exe", ".dll", ".so", ".dylib", ".png", ".jpg", ".jpeg",
                      ".gif", ".ico", ".woff", ".woff2", ".ttf", ".eot", ".mp3",
                      ".mp4", ".avi", ".mov", ".zip", ".tar", ".gz", ".rar",
                      ".7z", ".pdf", ".doc", ".docx", ".xls", ".xlsx"]


# Initialization

proc newSearchPanel*(font: Font; fm: FontMetrics): SearchPanel =
  result = SearchPanel(
    font: font,
    fm: fm,
    mode: smCurrentFile,
    currentMatchIndex: -1,
    hoveredButton: -1,
    hoveredResult: -1,
    hoveredGroupIndex: -1,
    cursorVisible: true,
    historyIndex: 0
  )

proc loadSearchState*(panel: var SearchPanel; config: AppConfig) =
  ## Populate search options and initial query from ``config``.
  panel.caseSensitive = config.searchCaseSensitive
  panel.useRegex = config.searchUseRegex
  panel.wholeWord = config.searchWholeWord
  if config.searchHistory.len > 0:
    panel.searchHistory = config.searchHistory
    panel.historyIndex = panel.searchHistory.high
  if config.searchRememberOptions and panel.searchHistory.len > 0:
    panel.findText = panel.searchHistory[^1]
    panel.findCursor = panel.findText.len

proc saveSearchState*(panel: SearchPanel; config: var AppConfig) =
  ## Write current search options and history back to ``config``.
  config.searchCaseSensitive = panel.caseSensitive
  config.searchUseRegex = panel.useRegex
  config.searchWholeWord = panel.wholeWord
  config.searchHistory = panel.searchHistory

proc newSearchPanel*(font: Font; fm: FontMetrics; config: AppConfig): SearchPanel =
  result = newSearchPanel(font, fm)
  loadSearchState(result, config)

proc pushSearchHistory*(panel: var SearchPanel; text: string) =
  ## Add ``text`` to search history, removing duplicates and capping at 20.
  if text.len == 0:
    return
  # Remove existing duplicate so the entry is moved to the end.
  panel.searchHistory.keepItIf(it != text)
  panel.searchHistory.add(text)
  if panel.searchHistory.len > 20:
    panel.searchHistory.delete(0)
  panel.historyIndex = panel.searchHistory.len

proc formatSearchCounter*(panel: SearchPanel): string =
  ## Return the counter string currently shown for the active search mode.
  if panel.errorText.len > 0:
    result = panel.errorText
  elif panel.mode == smCurrentFile:
    result = $(panel.currentMatchIndex + 1) & "/" & $panel.matches.len
  elif panel.mode == smWorkspace:
    result = $panel.workspaceMatches.len & " results"

proc buildWorkspaceGroups(panel: var SearchPanel)
proc findAll*(panel: var SearchPanel; ed: ptr SynEdit)

proc stopWorkspaceSearch*(panel: var SearchPanel) =
  panel.workspaceSearchPending = false
  if panel.workspaceSearchInProgress or panel.dirSearch.active:
    panel.dirSearch.stop()
  panel.workspaceSearchInProgress = false

proc finishWorkspaceSearch(panel: var SearchPanel; stopped: bool) =
  panel.workspaceSearchPending = false
  if panel.dirSearch.active:
    panel.dirSearch.stop()
  panel.workspaceSearchInProgress = false
  panel.workspaceSummary = panel.dirSearch.summary(stopped)
  panel.buildWorkspaceGroups()
  panel.statusText = if panel.dirSearch.limitHit: "Match limit reached" else: ""
  panel.errorText = ""

proc pollWorkspaceSearch*(panel: var SearchPanel) =
  ## Fire any debounced workspace query and advance directory search a bounded slice.
  if panel.workspaceSearchPending and getTicks() >= panel.workspaceSearchDueTick:
    panel.workspaceSearchPending = false
    panel.findAll(nil)
  if not panel.workspaceSearchInProgress:
    return
  if not panel.dirSearch.active:
    panel.finishWorkspaceSearch(false)
    return
  let deadline = getTicks() + 8
  var added = false
  while panel.dirSearch.active and getTicks() < deadline:
    for m in panel.dirSearch.step(16):
      panel.workspaceMatches.add WorkspaceMatch(
        path: m.path,
        line: m.line,
        col: m.col,
        matchLen: m.matchLen,
        preview: m.preview,
        previewCol: m.previewCol,
      )
      added = true
  if added:
    panel.buildWorkspaceGroups()
  panel.workspaceSummary = panel.dirSearch.summary(false)
  if not panel.dirSearch.active:
    panel.finishWorkspaceSearch(false)

# Workspace Group Building

proc buildWorkspaceGroups(panel: var SearchPanel) =
  panel.workspaceGroups.setLen(0)
  var pathToGroup = initTable[string, int]()
  for i, m in panel.workspaceMatches:
    if m.path notin pathToGroup:
      pathToGroup[m.path] = panel.workspaceGroups.len
      panel.workspaceGroups.add(WorkspaceFileGroup(
        path: m.path,
        matchIndices: @[],
        expanded: true
      ))
    let gi = pathToGroup[m.path]
    panel.workspaceGroups[gi].matchIndices.add(i)

# Search Logic

proc searchOptions(panel: SearchPanel): SearchOptions =
  if not panel.caseSensitive:
    result.incl ignoreCase
  if panel.wholeWord:
    result.incl wordBoundary
  if panel.useRegex:
    result.incl useRegex

proc syncBufferSearch(panel: var SearchPanel) =
  panel.matches.setLen(0)
  for h in panel.bufferSearch.hits:
    panel.matches.add(FileMatch(a: h.a, b: h.b))
  if panel.bufferSearch.hits.len > 0 and
     panel.bufferSearch.active >= 0 and
     panel.bufferSearch.active < panel.bufferSearch.hits.len:
    panel.currentMatchIndex = panel.bufferSearch.active
  else:
    panel.currentMatchIndex = -1

proc selectMatch(panel: var SearchPanel; idx: int) =
  panel.currentMatchIndex = idx
  if idx >= 0 and idx < panel.bufferSearch.hits.len:
    panel.bufferSearch.active = idx

proc invalidateStaleSearch(panel: var SearchPanel; ed: ptr SynEdit) =
  if ed != nil and panel.bufferSearch.stale(ed[]):
    panel.bufferSearch.clear()
    panel.matches.setLen(0)
    panel.currentMatchIndex = -1
    ed[].clearMarkers()

proc updateMarkers(panel: var SearchPanel; ed: ptr SynEdit) =
  if ed == nil:
    return
  ed[].clearMarkers()
  if panel.currentMatchIndex >= 0 and panel.currentMatchIndex < panel.matches.len:
    let current = panel.matches[panel.currentMatchIndex]
    ed[].addMarker(current.a, current.b, matchHighlightColor)
  for i, match in panel.matches:
    if i != panel.currentMatchIndex:
      ed[].addMarker(match.a, match.b, markerBg)

proc goToCurrentMatch(panel: var SearchPanel; ed: ptr SynEdit) =
  panel.updateMarkers(ed)
  if ed != nil and panel.currentMatchIndex >= 0 and panel.currentMatchIndex < panel.matches.len:
    ed[].gotoOffset(panel.matches[panel.currentMatchIndex].a)

proc findAll*(panel: var SearchPanel; ed: ptr SynEdit) =
  if ed != nil:
    panel.lastCacheId = ed[].cacheId
  panel.stopWorkspaceSearch()
  panel.errorText = ""
  panel.statusText = ""
  panel.matches.setLen(0)
  panel.bufferSearch.clear()
  panel.workspaceMatches.setLen(0)
  panel.workspaceGroups.setLen(0)
  panel.workspaceSummary = ""
  panel.currentMatchIndex = -1
  panel.hoveredResult = -1
  panel.hoveredGroupIndex = -1

  if panel.findText.len == 0:
    if ed != nil:
      ed[].clearMarkers()
    return

  var regexPat: nre.Regex = nil
  if panel.useRegex:
    try:
      regexPat = compileSearchRegex(panel.findText, panel.searchOptions())
    except RegexError:
      if ed != nil: ed[].clearMarkers()
      panel.errorText = "Invalid regex"
      return

  case panel.mode
  of smCurrentFile:
    if ed == nil:
      return
    ed[].clearMarkers()
    try:
      panel.bufferSearch.run(ed[], panel.findText, panel.searchOptions(),
                             panel.replaceText, regexPat)
    except RegexError:
      panel.bufferSearch.clear()
      panel.matches.setLen(0)
      panel.currentMatchIndex = -1
      panel.errorText = "Regex search failed (pattern too complex or invalid text)"
      return
    panel.syncBufferSearch()
    panel.goToCurrentMatch(ed)

  of smWorkspace:
    if panel.workspaceRoot.len == 0 or not dirExists(panel.workspaceRoot):
      panel.errorText = "No workspace open"
      return

    var unsaved = initTable[string, string]()
    if panel.onCollectUnsaved != nil:
      for item in panel.onCollectUnsaved():
        if item.path.len > 0:
          unsaved[item.path] = item.text
    var excludes = @ExcludedDirs
    for ext in ExcludedExts:
      excludes.add("*" & ext)
    try:
      panel.dirSearch = startDirSearch(
        panel.workspaceRoot, panel.findText, panel.searchOptions(),
        excludes, unsaved, pattern = regexPat)
    except RegexError:
      panel.errorText = "Invalid regex"
      panel.workspaceSearchInProgress = false
      return
    panel.workspaceSearchInProgress = panel.dirSearch.active
    if panel.workspaceSearchInProgress:
      panel.statusText = "Searching..."
      panel.workspaceSummary = ""
    else:
      panel.finishWorkspaceSearch(false)

proc cycleSearchHistory*(panel: var SearchPanel; ed: ptr SynEdit; direction: int) =
  ## Replace ``findText`` with the previous (direction < 0) or next
  ## (direction > 0) history entry and rerun the search.
  if panel.searchHistory.len == 0:
    return
  var idx = panel.historyIndex + direction
  idx = clamp(idx, 0, panel.searchHistory.high)
  panel.historyIndex = idx
  panel.findText = panel.searchHistory[idx]
  panel.findCursor = panel.findText.len
  panel.findAll(ed)

proc findNext*(panel: var SearchPanel; ed: ptr SynEdit) =
  if panel.mode != smCurrentFile: return
  if ed == nil: return
  panel.invalidateStaleSearch(ed)
  if panel.matches.len == 0:
    panel.findAll(ed)
    return
  let n = panel.bufferSearch.hits.len
  if n == 0:
    panel.findAll(ed)
    return
  panel.bufferSearch.active = (max(panel.bufferSearch.active, 0) + 1) mod n
  panel.syncBufferSearch()
  panel.goToCurrentMatch(ed)

proc findPrevious*(panel: var SearchPanel; ed: ptr SynEdit) =
  if panel.mode != smCurrentFile: return
  if ed == nil: return
  panel.invalidateStaleSearch(ed)
  if panel.matches.len == 0:
    panel.findAll(ed)
    return
  let n = panel.bufferSearch.hits.len
  if n == 0:
    panel.findAll(ed)
    return
  panel.bufferSearch.active = (max(panel.bufferSearch.active, 0) - 1 + n) mod n
  panel.syncBufferSearch()
  panel.goToCurrentMatch(ed)

# Replace Logic (current file only)

proc replaceAll*(panel: var SearchPanel; ed: ptr SynEdit): int =
  ## Replace all matches in the current file and return the number of replacements made.
  if panel.mode != smCurrentFile: return 0
  if ed == nil: return 0
  panel.invalidateStaleSearch(ed)
  if panel.matches.len == 0:
    panel.findAll(ed)
  if panel.bufferSearch.hits.len == 0:
    return 0
  panel.bufferSearch.setReplacement(panel.replaceText)
  result = 0
  panel.bufferSearch.rewind(toLast = false)
  try:
    while panel.bufferSearch.replaceActive(ed[]):
      inc result
  except RegexError:
    panel.errorText = "Regex replace failed"
  if result > 0:
    ed[].markChanged()
  panel.bufferSearch.clear()
  panel.syncBufferSearch()
  panel.updateMarkers(ed)

proc replaceCurrent*(panel: var SearchPanel; ed: ptr SynEdit): bool =
  if panel.mode != smCurrentFile: return false
  if ed == nil: return false
  panel.invalidateStaleSearch(ed)
  if panel.matches.len == 0:
    panel.findAll(ed)
  if panel.bufferSearch.hits.len == 0:
    return false
  panel.bufferSearch.setReplacement(panel.replaceText)
  try:
    if not panel.bufferSearch.replaceActive(ed[]):
      return false
  except RegexError:
    panel.errorText = "Regex replace failed"
    return false
  ed[].markChanged()
  panel.syncBufferSearch()
  panel.goToCurrentMatch(ed)
  true

# Show / Hide

proc show*(panel: var SearchPanel; ed: ptr SynEdit; focusReplace: bool = false) =
  panel.isVisible = true
  panel.inline = false
  panel.focus = if focusReplace: 1 else: 0
  panel.currentMatchIndex = -1
  panel.resultScroll = 0
  panel.cursorVisible = true
  panel.lastBlinkTick = getTicks()
  if panel.findText.len > 0:
    panel.findAll(ed)

proc showInline*(panel: var SearchPanel; ed: ptr SynEdit) =
  let useEditorSelection = not (panel.isVisible and panel.inline)
  panel.isVisible = true
  panel.inline = true
  panel.mode = smCurrentFile
  panel.focus = 0
  panel.resultScroll = 0
  panel.cursorVisible = true
  panel.lastBlinkTick = getTicks()
  if ed != nil and useEditorSelection:
    let selected = ed[].getSelectedText()
    if selected.len > 0 and not selected.contains('\L'):
      panel.findText = selected
      panel.findCursor = selected.len
  panel.findAll(ed)

proc hide*(panel: var SearchPanel; ed: ptr SynEdit) =
  panel.stopWorkspaceSearch()
  panel.statusText = ""
  panel.errorText = ""
  panel.isVisible = false
  panel.inline = false
  panel.focus = -1
  if ed != nil:
    ed[].clearMarkers()
  panel.matches.setLen(0)
  panel.bufferSearch.clear()
  panel.workspaceMatches.setLen(0)
  panel.workspaceGroups.setLen(0)
  panel.currentMatchIndex = -1
  panel.resultScroll = 0

# Helpers

proc snapRuneStart(s: string; pos: int): int =
  result = clamp(pos, 0, s.len)
  while result > 0 and result < s.len and (ord(s[result]) and 0xC0) == 0x80:
    dec result

proc truncateTextToWidth(text: string; font: Font; maxWidth: int): string =
  result = fitTextToWidth(font, text, maxWidth)

proc prevRuneBoundary(s: string; pos: int): int =
  result = clamp(pos, 0, s.len)
  if result > 0:
    dec result
    while result > 0 and (ord(s[result]) and 0xC0) == 0x80:
      dec result

proc nextRuneBoundary(s: string; pos: int): int =
  result = clamp(pos, 0, s.len)
  if result < s.len:
    inc result
    while result < s.len and (ord(s[result]) and 0xC0) == 0x80:
      inc result

proc insertAtCursor(text: var string; cursor: var int; insertStr: string) =
  let cp = clamp(cursor, 0, text.len)
  text = text[0 ..< cp] & insertStr & text[cp .. ^1]
  cursor = cp + insertStr.len

proc singleLineText(s: string): string =
  for c in s:
    if c notin {'\r', '\L'}:
      result.add c

proc scheduleSearch(panel: var SearchPanel; ed: ptr SynEdit) =
  ## Run current-file search immediately; debounce directory walks on typing.
  if panel.mode == smWorkspace:
    panel.workspaceSearchPending = true
    panel.workspaceSearchDueTick = getTicks() + 250
  else:
    panel.findAll(ed)

proc buildLineOffsets(text: string): seq[int] =
  result = @[0]
  for i in 0 ..< text.len:
    if text[i] == '\L':
      result.add i + 1

proc lineIndexForOffset(offsets: seq[int]; pos: int): int =
  var lo = 0
  var hi = offsets.len - 1
  result = 0
  while lo <= hi:
    let mid = (lo + hi) div 2
    if offsets[mid] <= pos:
      result = mid
      lo = mid + 1
    else:
      hi = mid - 1

type
  SidebarSearchLayout* = object
    header*: Rect
    headerClear*: Rect
    headerRefresh*: Rect
    modeRow*: Rect
    fileTab*: Rect
    wsTab*: Rect
    findInput*: Rect
    findClear*: Rect
    caseToggle*: Rect
    regexToggle*: Rect
    wordToggle*: Rect
    replaceInput*: Rect
    prevBtn*: Rect
    nextBtn*: Rect
    replaceBtn*: Rect
    replaceAllBtn*: Rect
    results*: Rect

proc findInputBox(panel: SearchPanel): InputBox =
  InputBox(text: panel.findText, placeholder: "Find", icon: iiSearch,
           focused: panel.focus == 0, showClear: panel.findText.len > 0,
           cursorPos: panel.findCursor)

proc replaceInputBox(panel: SearchPanel): InputBox =
  InputBox(text: panel.replaceText, placeholder: "Replace", icon: iiEdit,
           focused: panel.focus == 1, showClear: false,
           cursorPos: panel.replaceCursor)

proc sidebarLayout*(panel: SearchPanel; bounds: Rect): SidebarSearchLayout =
  let rightEdge = bounds.x + bounds.w - PADDING
  result.header = rect(bounds.x, bounds.y, bounds.w, HEADER_HEIGHT)
  let headerBtnY = bounds.y + (HEADER_HEIGHT - TOGGLE_SIZE) div 2
  result.headerRefresh = rect(rightEdge - TOGGLE_SIZE, headerBtnY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.headerClear = rect(rightEdge - TOGGLE_SIZE * 2 - 4, headerBtnY, TOGGLE_SIZE, TOGGLE_SIZE)

  var y = bounds.y + HEADER_HEIGHT + 8
  result.modeRow = rect(bounds.x + PADDING, y, bounds.w - PADDING * 2, MODE_TAB_H)
  let fileTabW = measureText(panel.font, "File").w + 16
  let wsTabW = measureText(panel.font, "Workspace").w + 16
  result.fileTab = rect(bounds.x + PADDING, y, fileTabW, MODE_TAB_H)
  result.wsTab = rect(result.fileTab.x + fileTabW + 4, y, wsTabW, MODE_TAB_H)
  y += MODE_TAB_H + 8

  let inputW = bounds.w - PADDING * 2
  result.findInput = rect(bounds.x + PADDING, y, inputW, INPUT_HEIGHT)
  let toggleY = result.findInput.y + (INPUT_HEIGHT - TOGGLE_SIZE) div 2
  result.wordToggle = rect(result.findInput.x + result.findInput.w - TOGGLE_SIZE - 4, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.regexToggle = rect(result.wordToggle.x - TOGGLE_SIZE - 2, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.caseToggle = rect(result.regexToggle.x - TOGGLE_SIZE - 2, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.findClear = inputClearRect(result.findInput, result.findInput.x + result.findInput.w - result.caseToggle.x + 4)
  y += INPUT_HEIGHT + 6

  if panel.mode == smCurrentFile:
    result.replaceInput = rect(bounds.x + PADDING, y, inputW, INPUT_HEIGHT)
    y += INPUT_HEIGHT + 8

  result.prevBtn = rect(bounds.x + PADDING, y, ACTION_BTN_H, ACTION_BTN_H)
  result.nextBtn = rect(result.prevBtn.x + ACTION_BTN_H + 4, y, ACTION_BTN_H, ACTION_BTN_H)
  let bx = result.nextBtn.x + ACTION_BTN_H + 8
  if panel.mode == smCurrentFile:
    result.replaceBtn = rect(bx, y, actionButtonWidth(panel.font, "Replace"), ACTION_BTN_H)
    result.replaceAllBtn = rect(result.replaceBtn.x + result.replaceBtn.w + 6, y,
                                actionButtonWidth(panel.font, "Replace All"), ACTION_BTN_H)
  else:
    result.replaceBtn = rect(0, 0, 0, 0)
    result.replaceAllBtn = rect(0, 0, 0, 0)

  let dividerY = y + ACTION_BTN_H + 8
  result.results = rect(bounds.x, dividerY + 1, bounds.w, max(0, bounds.y + bounds.h - (dividerY + 1)))

proc findInputRightInset(L: SidebarSearchLayout): int =
  L.findInput.x + L.findInput.w - L.caseToggle.x + 4

proc drawSearchToggles(panel: SearchPanel; font: Font; caseR, regexR, wordR: Rect;
                      accent, bgHover, textC: Color) =
  var caseToggle = Toggle(active: panel.caseSensitive, icon: iiCaseSensitive)
  caseToggle.render(font, caseR, "", panel.hoveredButton == 6, accent, color(0, 0, 0, 0), bgHover, textC)
  var regexToggle = Toggle(active: panel.useRegex)
  regexToggle.render(font, regexR, ".*", panel.hoveredButton == 7, accent, color(0, 0, 0, 0), bgHover, textC)
  var wordToggle = Toggle(active: panel.wholeWord)
  wordToggle.render(font, wordR, "W", panel.hoveredButton == 8, accent, color(0, 0, 0, 0), bgHover, textC)

# Input Handling

proc handleInput*(panel: var SearchPanel; ed: ptr SynEdit; e: Event): bool =
  if not panel.isVisible:
    return false

  case e.kind
  of KeyDownEvent:
    let editMod = when defined(macosx): GuiPressed else: CtrlPressed
    case e.key
    of KeyEsc:
      panel.hide(ed)
      return true
    of KeyF3:
      if ShiftPressed in e.mods:
        panel.findPrevious(ed)
      else:
        panel.findNext(ed)
      return true
    of KeyG:
      if editMod in e.mods:
        if ShiftPressed in e.mods:
          panel.findPrevious(ed)
        else:
          panel.findNext(ed)
        return true
    of KeyC:
      if AltPressed in e.mods:
        panel.caseSensitive = not panel.caseSensitive
        panel.altToggleTick = getTicks()
        panel.findAll(ed)
        return true
    of KeyR:
      if AltPressed in e.mods:
        panel.useRegex = not panel.useRegex
        panel.altToggleTick = getTicks()
        panel.findAll(ed)
        return true
    of KeyW:
      if AltPressed in e.mods:
        panel.wholeWord = not panel.wholeWord
        panel.altToggleTick = getTicks()
        panel.findAll(ed)
        return true
    of KeyUp:
      if AltPressed in e.mods and panel.focus == 0:
        panel.cycleSearchHistory(ed, -1)
        return true
      return false
    of KeyDown:
      if AltPressed in e.mods and panel.focus == 0:
        panel.cycleSearchHistory(ed, 1)
        return true
      return false
    of KeyV:
      let pasteMod = when defined(macosx): GuiPressed else: CtrlPressed
      if pasteMod in e.mods:
        let clipText = getClipboardText()
        if clipText.len > 0 and panel.focus >= 0:
          let text = singleLineText(clipText)
          if panel.focus == 0:
            insertAtCursor(panel.findText, panel.findCursor, text)
            panel.scheduleSearch(ed)
          else:
            insertAtCursor(panel.replaceText, panel.replaceCursor, text)
          panel.cursorVisible = true
          panel.lastBlinkTick = getTicks()
          return true
      return false
    of KeyEnter:
      if panel.focus == 0:
        panel.pushSearchHistory(panel.findText)
      if panel.mode == smCurrentFile:
        if ShiftPressed in e.mods:
          panel.findPrevious(ed)
        else:
          panel.findNext(ed)
      else:
        panel.findAll(ed)
      return true
    of KeyTab:
      if panel.mode == smCurrentFile:
        if panel.focus < 0:
          panel.focus = 0
        else:
          panel.focus = if panel.focus == 0: 1 else: 0
      else:
        panel.focus = 0
      return true
    of KeyBackspace:
      if panel.focus >= 0:
        if panel.focus == 0:
          if panel.findText.len > 0:
            let cp = clamp(panel.findCursor, 0, panel.findText.len)
            let prevCp = prevRuneBoundary(panel.findText, cp)
            if cp > prevCp:
              panel.findText = panel.findText[0..<prevCp] & panel.findText[cp..^1]
              panel.findCursor = prevCp
            panel.scheduleSearch(ed)
        else:
          if panel.replaceText.len > 0:
            let cp = clamp(panel.replaceCursor, 0, panel.replaceText.len)
            let prevCp = prevRuneBoundary(panel.replaceText, cp)
            if cp > prevCp:
              panel.replaceText = panel.replaceText[0..<prevCp] & panel.replaceText[cp..^1]
              panel.replaceCursor = prevCp
        panel.cursorVisible = true
        panel.lastBlinkTick = getTicks()
        return true
      return false
    of KeyLeft:
      if panel.focus >= 0:
        if panel.focus == 0:
          panel.findCursor = prevRuneBoundary(panel.findText, panel.findCursor)
        else:
          panel.replaceCursor = prevRuneBoundary(panel.replaceText, panel.replaceCursor)
        panel.cursorVisible = true
        panel.lastBlinkTick = getTicks()
        return true
      return false
    of KeyRight:
      if panel.focus >= 0:
        if panel.focus == 0:
          panel.findCursor = nextRuneBoundary(panel.findText, panel.findCursor)
        else:
          panel.replaceCursor = nextRuneBoundary(panel.replaceText, panel.replaceCursor)
        panel.cursorVisible = true
        panel.lastBlinkTick = getTicks()
        return true
      return false
    else:
      return false
  of TextInputEvent:
    if panel.focus >= 0:
      if AltPressed in e.mods or CtrlPressed in e.mods or GuiPressed in e.mods:
        return true
      if panel.altToggleTick >= 0:
        let elapsed = getTicks() - panel.altToggleTick
        panel.altToggleTick = -1
        if elapsed >= 0 and elapsed < 200:
          # Swallow the dead-key glyph (ç/®/∑) Cocoa emits for Option+C/R/W.
          return true
      var s = ""
      for c in e.text:
        if c == '\0': break
        s.add(c)
      if panel.focus == 0:
        insertAtCursor(panel.findText, panel.findCursor, s)
        panel.scheduleSearch(ed)
      else:
        insertAtCursor(panel.replaceText, panel.replaceCursor, s)
      panel.cursorVisible = true
      panel.lastBlinkTick = getTicks()
      return true
    return false
  else:
    discard
  false

# Mouse Handling

proc handleMouse*(panel: var SearchPanel; ed: ptr SynEdit; e: Event; bounds: Rect;
                  onNotification: proc(msg: string) = nil): bool =
  if not panel.isVisible:
    return false

  if e.kind == MouseWheelEvent:
    panel.resultScroll = clamp(panel.resultScroll - e.y * RESULT_ITEM_HEIGHT, 0, panel.resultMaxScroll)
    return true

  let mx = e.x
  let my = e.y
  if not bounds.contains(point(mx, my)):
    panel.hoveredButton = -1
    panel.hoverInput = false
    panel.hoveredResult = -1
    panel.hoveredGroupIndex = -1
    return false

  let pos = point(mx, my)
  let L = sidebarLayout(panel, bounds)

  panel.hoveredButton = -1
  panel.hoverInput = false
  panel.hoveredResult = -1
  panel.hoveredGroupIndex = -1

  # Header hit-test
  if L.headerRefresh.contains(pos):
    panel.hoveredButton = 11
    if e.kind == MouseDownEvent:
      panel.pushSearchHistory(panel.findText)
      panel.findAll(ed)
    return true
  if L.headerClear.contains(pos):
    panel.hoveredButton = 12
    if e.kind == MouseDownEvent:
      panel.findText = ""
      panel.findCursor = 0
      panel.findAll(ed)
    return true
  if L.header.contains(pos):
    return false

  # Mode tab hit-test
  if L.fileTab.contains(pos):
    panel.hoveredButton = 9
    if e.kind == MouseDownEvent and panel.mode != smCurrentFile:
      panel.mode = smCurrentFile
      panel.findAll(ed)
    return true
  if L.wsTab.contains(pos):
    panel.hoveredButton = 10
    if e.kind == MouseDownEvent and panel.mode != smWorkspace:
      panel.mode = smWorkspace
      panel.findAll(ed)
    return true

  # Find input hit-test
  if panel.findText.len > 0 and L.findClear.contains(pos):
    panel.hoveredButton = 5
    if e.kind == MouseDownEvent:
      panel.findText = ""
      panel.findCursor = 0
      panel.findAll(ed)
    return true
  if L.wordToggle.contains(pos):
    panel.hoveredButton = 8
    if e.kind == MouseDownEvent:
      panel.wholeWord = not panel.wholeWord
      if panel.findText.len > 0:
        panel.findAll(ed)
    return true
  if L.regexToggle.contains(pos):
    panel.hoveredButton = 7
    if e.kind == MouseDownEvent:
      panel.useRegex = not panel.useRegex
      if panel.findText.len > 0:
        panel.findAll(ed)
    return true
  if L.caseToggle.contains(pos):
    panel.hoveredButton = 6
    if e.kind == MouseDownEvent:
      panel.caseSensitive = not panel.caseSensitive
      if panel.findText.len > 0:
        panel.findAll(ed)
    return true
  if L.findInput.contains(pos):
    panel.hoverInput = true
    if e.kind == MouseDownEvent:
      panel.focus = 0
      panel.findCursor = findInputBox(panel).inputCursorIndexAt(panel.font, L.findInput, mx, findInputRightInset(L))
    return true

  # Replace input hit-test
  if panel.mode == smCurrentFile and L.replaceInput.contains(pos):
    panel.hoverInput = true
    if e.kind == MouseDownEvent:
      panel.focus = 1
      panel.replaceCursor = replaceInputBox(panel).inputCursorIndexAt(panel.font, L.replaceInput, mx)
    return true

  # Action row hit-test
  if L.prevBtn.contains(pos):
    panel.hoveredButton = 0
    if e.kind == MouseDownEvent:
      panel.pushSearchHistory(panel.findText)
      if panel.mode == smCurrentFile:
        panel.findPrevious(ed)
      else:
        panel.findAll(ed)
    return true
  if L.nextBtn.contains(pos):
    panel.hoveredButton = 1
    if e.kind == MouseDownEvent:
      panel.pushSearchHistory(panel.findText)
      if panel.mode == smCurrentFile:
        panel.findNext(ed)
      else:
        panel.findAll(ed)
    return true
  if panel.mode == smCurrentFile:
    if L.replaceBtn.contains(pos):
      panel.hoveredButton = 2
      if e.kind == MouseDownEvent:
        discard panel.replaceCurrent(ed)
      return true
    if L.replaceAllBtn.contains(pos):
      panel.hoveredButton = 3
      if e.kind == MouseDownEvent:
        let count = panel.replaceAll(ed)
        if count > 0 and onNotification != nil:
          onNotification("Replaced " & $count & " occurrence" & (if count > 1: "s" else: ""))
      return true

  # Results hit-test
  if L.results.contains(pos):
    case panel.mode
    of smCurrentFile:
      if panel.matches.len > 0:
        let itemIdx = (my - L.results.y + panel.resultScroll) div RESULT_ITEM_HEIGHT
        if itemIdx >= 0 and itemIdx < panel.matches.len:
          panel.hoveredResult = itemIdx
          if e.kind == MouseDownEvent:
            panel.selectMatch(itemIdx)
            panel.goToCurrentMatch(ed)
          return true
    of smWorkspace:
      if panel.workspaceGroups.len > 0:
        var sy = L.results.y - panel.resultScroll
        for gi, group in panel.workspaceGroups:
          # Group header
          if my >= sy and my < sy + FILE_GROUP_H:
            panel.hoveredGroupIndex = gi
            if e.kind == MouseDownEvent:
              panel.workspaceGroups[gi].expanded = not panel.workspaceGroups[gi].expanded
            return true
          sy += FILE_GROUP_H
          if group.expanded:
            for mi in group.matchIndices:
              if my >= sy and my < sy + RESULT_ITEM_HEIGHT:
                panel.hoveredResult = mi
                if e.kind == MouseDownEvent:
                  let m = panel.workspaceMatches[mi]
                  if panel.onWorkspaceResultClick != nil:
                    panel.onWorkspaceResultClick(m.path, m.line, m.col)
                return true
              sy += RESULT_ITEM_HEIGHT

  false

type
  InlineSearchLayout = object
    input: Rect
    caseToggle: Rect
    regexToggle: Rect
    wordToggle: Rect
    previous: Rect
    next: Rect
    close: Rect
    countX: int

proc inlineLayout(bounds: Rect): InlineSearchLayout =
  let inputW = clamp(bounds.w - 230, 80, 320)
  result.input = rect(bounds.x + PADDING, bounds.y + 6, inputW, INPUT_HEIGHT)
  let toggleY = result.input.y + (INPUT_HEIGHT - TOGGLE_SIZE) div 2
  result.wordToggle = rect(result.input.x + result.input.w - TOGGLE_SIZE - 4, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.regexToggle = rect(result.wordToggle.x - TOGGLE_SIZE - 2, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.caseToggle = rect(result.regexToggle.x - TOGGLE_SIZE - 2, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.close = rect(bounds.x + bounds.w - PADDING - TOGGLE_SIZE, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.next = rect(result.close.x - TOGGLE_SIZE - 4, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.previous = rect(result.next.x - TOGGLE_SIZE - 4, toggleY, TOGGLE_SIZE, TOGGLE_SIZE)
  result.countX = result.input.x + result.input.w + 8

proc handleInlineMouse*(panel: var SearchPanel; ed: ptr SynEdit; e: Event; bounds: Rect): bool =
  if not panel.isVisible or not panel.inline:
    return false
  if not bounds.contains(point(e.x, e.y)):
    panel.hoveredButton = -1
    panel.hoverInput = false
    return false

  let layout = inlineLayout(bounds)
  panel.hoveredButton = -1
  panel.hoverInput = false
  if layout.previous.contains(point(e.x, e.y)):
    panel.hoveredButton = 0
    if e.kind == MouseDownEvent:
      panel.findPrevious(ed)
  elif layout.next.contains(point(e.x, e.y)):
    panel.hoveredButton = 1
    if e.kind == MouseDownEvent:
      panel.findNext(ed)
  elif layout.close.contains(point(e.x, e.y)):
    panel.hoveredButton = 12
    if e.kind == MouseDownEvent:
      panel.hide(ed)
  elif layout.caseToggle.contains(point(e.x, e.y)):
    panel.hoveredButton = 6
    if e.kind == MouseDownEvent:
      panel.caseSensitive = not panel.caseSensitive
      panel.findAll(ed)
  elif layout.regexToggle.contains(point(e.x, e.y)):
    panel.hoveredButton = 7
    if e.kind == MouseDownEvent:
      panel.useRegex = not panel.useRegex
      panel.findAll(ed)
  elif layout.wordToggle.contains(point(e.x, e.y)):
    panel.hoveredButton = 8
    if e.kind == MouseDownEvent:
      panel.wholeWord = not panel.wholeWord
      panel.findAll(ed)
  elif layout.input.contains(point(e.x, e.y)):
    panel.hoverInput = true
    if e.kind == MouseDownEvent:
      panel.focus = 0
      let inset = layout.input.x + layout.input.w - layout.caseToggle.x + 4
      panel.findCursor = findInputBox(panel).inputCursorIndexAt(panel.font, layout.input, e.x, inset)
  true

# Rendering Helpers

proc drawMatchText(font: Font; x, y: int; text: string; matchStart, matchLen: int;
                   textC, matchC, bg: Color) =
  # Draw text with highlighted match
  if matchStart < 0 or matchLen <= 0 or matchStart >= text.len:
    discard drawText(font, x, y, text, textC, bg)
    return
  let before = text[0 ..< matchStart]
  let mat = text[matchStart ..< min(matchStart + matchLen, text.len)]
  let after = if matchStart + matchLen < text.len: text[(matchStart + matchLen) .. ^1] else: ""

  var cx = x
  if before.len > 0:
    discard drawText(font, cx, y, before, textC, bg)
    cx += measureText(font, before).w
  if mat.len > 0:
    discard drawText(font, cx, y, mat, matchC, bg)
    cx += measureText(font, mat).w
  if after.len > 0:
    discard drawText(font, cx, y, after, textC, bg)

# Rendering

proc renderInline*(panel: var SearchPanel; ed: ptr SynEdit; bounds: Rect) =
  if not panel.isVisible or not panel.inline:
    return
  if ed != nil and ed[].cacheId != panel.lastCacheId:
    panel.findAll(ed)

  let ticks = getTicks()
  if ticks - panel.lastBlinkTick > 500:
    panel.cursorVisible = not panel.cursorVisible
    panel.lastBlinkTick = ticks

  let
    surface = currentTheme.getColor(tcSurface)
    bg = currentTheme.getColor(tcBackground)
    borderC = currentTheme.getColor(tcBorder)
    textC = currentTheme.getColor(tcText)
    textSecondary = currentTheme.getColor(tcTextSecondary)
    accent = currentTheme.getColor(tcAccent)
    bgHover = currentTheme.getColor(tcSurfaceHover)
    errorColor = currentTheme.getColor(tcError)
  fillRect(bounds, surface)
  fillRect(rect(bounds.x, bounds.y + bounds.h - 1, bounds.w, 1), borderC)

  let layout = inlineLayout(bounds)
  var findBox = InputBox(text: panel.findText, placeholder: "Find in file", icon: iiSearch,
                         focused: panel.focus == 0, showClear: false,
                         cursorPos: panel.findCursor)
  let rightInset = layout.input.x + layout.input.w - layout.caseToggle.x + 4
  findBox.render(panel.font, layout.input, false, panel.cursorVisible, panel.findCursor,
                 accent, bg, borderC, textC, textSecondary, rightInset)

  drawSearchToggles(panel, panel.font, layout.caseToggle, layout.regexToggle, layout.wordToggle,
                    accent, bgHover, textC)

  let countText = if panel.findText.len > 0: panel.formatSearchCounter() else: ""
  if countText.len > 0:
    let maxCountW = layout.previous.x - 4 - layout.countX
    let displayCount = truncateTextToWidth(countText, panel.font, maxCountW)
    let countW = measureText(panel.font, displayCount).w
    if maxCountW > 0 and displayCount.len > 0:
      let countH = measureText(panel.font, displayCount).h
      let countColor = if panel.errorText.len > 0: errorColor else: textSecondary
      discard drawText(panel.font, layout.countX + max(0, maxCountW - countW) div 2,
                       bounds.y + (bounds.h - countH) div 2,
                       displayCount, countColor, color(0, 0, 0, 0))

  var previousButton = newIconButton(iiArrowUp)
  previousButton.render(layout.previous, panel.hoveredButton == 0, bgHover)
  var nextButton = newIconButton(iiArrowDown)
  nextButton.render(layout.next, panel.hoveredButton == 1, bgHover)
  var closeButton = newIconButton(iiClose)
  closeButton.render(layout.close, panel.hoveredButton == 12, bgHover)

proc render*(panel: var SearchPanel; ed: ptr SynEdit; bounds: Rect) =
  panel.bounds = bounds
  let
    bg = currentTheme.getColor(tcBackground)
    surface = currentTheme.getColor(tcSurface)
    borderC = currentTheme.getColor(tcBorder)
    textC = currentTheme.getColor(tcText)
    textSecondary = currentTheme.getColor(tcTextSecondary)
    accent = currentTheme.getColor(tcAccent)
    bgHover = currentTheme.getColor(tcSurfaceHover)
    errorColor = currentTheme.getColor(tcError)

  if not panel.isVisible:
    return

  # Cursor blink
  var blink = false
  let ticks = getTicks()
  if ticks - panel.lastBlinkTick > 500:
    panel.cursorVisible = not panel.cursorVisible
    panel.lastBlinkTick = ticks
  blink = panel.cursorVisible

  # Background
  fillRect(bounds, surface)
  fillRect(rect(bounds.x + bounds.w - 1, bounds.y, 1, bounds.h), borderC)

  let L = sidebarLayout(panel, bounds)

  # Header
  drawIcon(iiSearch, L.header.x + PADDING, L.header.y + (HEADER_HEIGHT - 16) div 2)
  let headerTextH = measureText(panel.font, "Search").h
  discard drawText(panel.font, L.header.x + PADDING + 20, L.header.y + (HEADER_HEIGHT - headerTextH) div 2,
                   "Search", textC, color(0, 0, 0, 0))
  fillRect(rect(L.header.x, L.header.y + L.header.h - 1, L.header.w, 1), borderC)

  var clearBtn = newIconButton(iiClose)
  clearBtn.render(L.headerClear, panel.hoveredButton == 12, bgHover)
  var refreshBtn = newIconButton(iiRefresh)
  refreshBtn.render(L.headerRefresh, panel.hoveredButton == 11, bgHover)

  # Mode tabs
  for modeInfo in [(panel.mode == smCurrentFile, 9, "File", L.fileTab),
                   (panel.mode == smWorkspace, 10, "Workspace", L.wsTab)]:
    let (isActive, hoverId, label, tabRect) = modeInfo
    if not isActive and panel.hoveredButton == hoverId:
      fillRect(tabRect, bgHover)
    let labelColor = if isActive: textC else: textSecondary
    let ext = measureText(panel.font, label)
    discard drawText(panel.font, tabRect.x + (tabRect.w - ext.w) div 2,
                     tabRect.y + (tabRect.h - ext.h) div 2 - 1, label, labelColor, color(0, 0, 0, 0))
    if isActive:
      fillRect(rect(tabRect.x, tabRect.y + tabRect.h - 2, tabRect.w, 2), accent)

  # Find input and toggles
  var findBox = findInputBox(panel)
  findBox.render(panel.font, L.findInput, panel.hoveredButton == 5, blink, panel.findCursor,
                 accent, bg, borderC, textC, textSecondary, findInputRightInset(L))
  drawSearchToggles(panel, panel.font, L.caseToggle, L.regexToggle, L.wordToggle, accent, bgHover, textC)

  # Replace input
  if panel.mode == smCurrentFile:
    var replaceBox = replaceInputBox(panel)
    replaceBox.render(panel.font, L.replaceInput, false, blink, panel.replaceCursor,
                      accent, bg, borderC, textC, textSecondary)

  # Action row
  var prevBtn = newIconButton(iiArrowUp)
  prevBtn.render(L.prevBtn, panel.hoveredButton == 0, bgHover)
  var nextBtn = newIconButton(iiArrowDown)
  nextBtn.render(L.nextBtn, panel.hoveredButton == 1, bgHover)

  var lastBtnRight = L.nextBtn.x + L.nextBtn.w
  if panel.mode == smCurrentFile:
    var replaceBtn = newActionButton("Replace")
    replaceBtn.render(panel.font, L.replaceBtn, panel.hoveredButton == 2, bg, bgHover, textC)
    var replaceAllBtn = newActionButton("Replace All")
    replaceAllBtn.render(panel.font, L.replaceAllBtn, panel.hoveredButton == 3, bg, bgHover, textC)
    lastBtnRight = L.replaceAllBtn.x + L.replaceAllBtn.w

  # Match count / status / error
  let countText = if panel.errorText.len > 0: panel.errorText
                  elif panel.statusText.len > 0: panel.statusText
                  elif panel.findText.len > 0: panel.formatSearchCounter()
                  else: ""
  if countText.len > 0:
    let maxCountW = bounds.x + bounds.w - PADDING - (lastBtnRight + 8)
    let displayCount = truncateTextToWidth(countText, panel.font, maxCountW)
    if maxCountW > 0 and displayCount.len > 0:
      let countW = measureText(panel.font, displayCount).w
      let countH = measureText(panel.font, displayCount).h
      let countColor = if panel.errorText.len > 0: errorColor else: textSecondary
      discard drawText(panel.font, bounds.x + bounds.w - PADDING - countW,
                       L.prevBtn.y + (ACTION_BTN_H - countH) div 2,
                       displayCount, countColor, color(0, 0, 0, 0))

  # Divider above results
  fillRect(rect(L.results.x, L.results.y - 1, L.results.w, 1), borderC)

  # Results List
  let resultsY = L.results.y
  let resultsH = L.results.h
  if resultsH > 0:
    saveState()
    setClipRect(L.results)

    let rowTextYOff = (RESULT_ITEM_HEIGHT - measureText(panel.font, "M").h) div 2

    case panel.mode
    of smCurrentFile:
      panel.resultMaxScroll = max(0, panel.matches.len * RESULT_ITEM_HEIGHT - resultsH)
      panel.resultScroll = clamp(panel.resultScroll, 0, panel.resultMaxScroll)
      var itemY = resultsY - panel.resultScroll

      var text = ""
      if ed != nil:
        if ed[].cacheId != panel.lineOffsetsCacheId:
          panel.lastText = ed[].fullText()
          panel.lineOffsets = buildLineOffsets(panel.lastText)
          panel.lineOffsetsCacheId = ed[].cacheId
        text = panel.lastText

      for i, m in panel.matches:
        let rowBounds = rect(bounds.x, itemY, bounds.w, RESULT_ITEM_HEIGHT)
        if rowBounds.y + rowBounds.h > resultsY and rowBounds.y < resultsY + resultsH:
          let isCurrent = i == panel.currentMatchIndex
          if isCurrent:
            fillRect(rowBounds, currentTheme.getColor(tcSelection))
            fillRect(rect(rowBounds.x, rowBounds.y, 2, rowBounds.h), accent)
          elif i == panel.hoveredResult:
            fillRect(rowBounds, bgHover)

          let lineNum = if panel.lineOffsets.len > 0: lineIndexForOffset(panel.lineOffsets, m.a) else: 0
          let lineStart = clamp(panel.lineOffsets[min(lineNum, panel.lineOffsets.high)], 0, text.len)
          var lineEnd = lineStart
          while lineEnd < text.len and text[lineEnd] != '\L': inc lineEnd
          let lineContent = text[lineStart ..< lineEnd]
          let lineNumStr = $(lineNum + 1) & ": "
          let numW = measureText(panel.font, lineNumStr).w
          discard drawText(panel.font, bounds.x + PADDING, itemY + rowTextYOff, lineNumStr,
                           textSecondary, color(0, 0, 0, 0))

          let maxTextW = bounds.w - PADDING * 2 - numW - SCROLLBAR_WIDTH
          let matchColInLine = m.a - lineStart
          let matchLenInLine = m.b - m.a + 1
          let wStart = snapRuneStart(lineContent, max(0, matchColInLine - 60))
          let prefix = if wStart > 0: "..." else: ""
          let displayText = truncateTextToWidth(prefix & lineContent[wStart .. ^1], panel.font, maxTextW)
          var hlStart = prefix.len + (matchColInLine - wStart)
          var hlLen = matchLenInLine
          if hlStart < 0: hlStart = 0
          if hlStart + hlLen > displayText.len:
            hlLen = max(0, displayText.len - hlStart)
          if hlStart >= displayText.len:
            hlLen = 0
          drawMatchText(panel.font, bounds.x + PADDING + numW, itemY + rowTextYOff,
                        displayText, hlStart, hlLen, textC, accent, color(0, 0, 0, 0))
        itemY += RESULT_ITEM_HEIGHT

    of smWorkspace:
      # Calculate scroll height
      var totalContentH = 0
      for group in panel.workspaceGroups:
        totalContentH += FILE_GROUP_H
        if group.expanded:
          totalContentH += group.matchIndices.len * RESULT_ITEM_HEIGHT
      panel.resultMaxScroll = max(0, totalContentH - resultsH)
      panel.resultScroll = clamp(panel.resultScroll, 0, panel.resultMaxScroll)
      var itemY = resultsY - panel.resultScroll

      for gi, group in panel.workspaceGroups:
        # File group header
        let groupBounds = rect(bounds.x, itemY, bounds.w, FILE_GROUP_H)
        if groupBounds.y + groupBounds.h > resultsY and groupBounds.y < resultsY + resultsH:
          if gi == panel.hoveredGroupIndex:
            fillRect(groupBounds, bgHover)

          let arrowIcon = if group.expanded: iiChevronDown else: iiChevronRight
          drawIcon(arrowIcon, bounds.x + PADDING, itemY + (FILE_GROUP_H - 16) div 2)

          let fileName = extractFilename(group.path)
          let rel = relativePath(group.path, panel.workspaceRoot)
          let displayPath = if rel.len > 0 and rel.len < group.path.len: rel else: fileName
          let groupText = displayPath & " (" & $group.matchIndices.len & ")"
          let groupTextH = measureText(panel.font, groupText).h
          discard drawText(panel.font, bounds.x + PADDING + 20, itemY + (FILE_GROUP_H - groupTextH) div 2,
                           groupText, textC, color(0, 0, 0, 0))
        itemY += FILE_GROUP_H

        if group.expanded:
          for mi in group.matchIndices:
            let m = panel.workspaceMatches[mi]
            let rowBounds = rect(bounds.x, itemY, bounds.w, RESULT_ITEM_HEIGHT)
            if rowBounds.y + rowBounds.h > resultsY and rowBounds.y < resultsY + resultsH:
              if mi == panel.hoveredResult:
                fillRect(rowBounds, bgHover)

              let lineNumStr = $(m.line + 1) & ": "
              let numW = measureText(panel.font, lineNumStr).w
              let contentX = bounds.x + PADDING + 20
              discard drawText(panel.font, contentX, itemY + rowTextYOff, lineNumStr,
                               textSecondary, color(0, 0, 0, 0))

              let maxPreviewW = bounds.w - PADDING * 2 - 20 - numW - SCROLLBAR_WIDTH
              var displayPreview = m.preview
              displayPreview = truncateTextToWidth(displayPreview, panel.font, maxPreviewW)
              # Highlight match at its offset within the windowed preview
              var hlStart = m.previewCol
              var hlLen = m.matchLen
              if hlStart < 0: hlStart = 0
              if hlStart + hlLen > displayPreview.len:
                hlLen = max(0, displayPreview.len - hlStart)
              if hlStart >= displayPreview.len: hlLen = 0
              drawMatchText(panel.font, contentX + numW, itemY + rowTextYOff,
                            displayPreview, hlStart, hlLen, textC, accent, color(0, 0, 0, 0))
            itemY += RESULT_ITEM_HEIGHT

    # Scrollbar
    let totalItems = case panel.mode
      of smCurrentFile: panel.matches.len
      of smWorkspace:
        var n = 0
        for g in panel.workspaceGroups:
          n += 1
          if g.expanded: n += g.matchIndices.len
        n
    if panel.resultMaxScroll > 0 and totalItems > 0:
      let trackY = resultsY
      let trackH = resultsH
      let scrollX = bounds.x + bounds.w - SCROLLBAR_WIDTH
      fillRect(rect(scrollX, trackY, SCROLLBAR_WIDTH, trackH), bg)
      let totalH = totalItems * RESULT_ITEM_HEIGHT
      let gripH = max(20, int(trackH.float * trackH.float / max(1, totalH).float))
      let gripY = trackY + int(panel.resultScroll.float / panel.resultMaxScroll.float * (trackH - gripH).float)
      fillRect(rect(scrollX + 2, gripY, SCROLLBAR_WIDTH - 4, gripH), textSecondary)

    restoreState()

# Bottom results panel renderer

proc renderBottomResults*(panel: var SearchPanel; font: Font; bounds: Rect;
                          onClick: OnWorkspaceResultClick) =
  ## Render workspace search results in a wide bottom-panel area with more
  ## context per match. The supplied ``onClick`` callback is stored on the
  ## panel for callers that wire up mouse selection later.
  if onClick != nil:
    panel.onWorkspaceResultClick = onClick

  let
    bg = currentTheme.getColor(tcBackground)
    surface = currentTheme.getColor(tcSurface)
    borderC = currentTheme.getColor(tcBorder)
    textC = currentTheme.getColor(tcText)
    textSecondary = currentTheme.getColor(tcTextSecondary)

  fillRect(bounds, surface)
  fillRect(rect(bounds.x, bounds.y, bounds.w, 1), borderC)

  var itemY = bounds.y + PADDING
  saveState()
  setClipRect(bounds)

  for group in panel.workspaceGroups:
    if itemY > bounds.y + bounds.h:
      break

    # File header with more context than the sidebar view.
    let rel = relativePath(group.path, panel.workspaceRoot)
    let fileName = extractFilename(group.path)
    let headerText = if rel.len > 0: rel else: fileName
    let headerH = max(FILE_GROUP_H, measureText(font, headerText).h + 6)
    let groupBounds = rect(bounds.x, itemY, bounds.w, headerH)
    fillRect(groupBounds, bg)
    drawIcon(iiChevronDown, bounds.x + PADDING, itemY + (headerH - 16) div 2)
    discard drawText(font, bounds.x + PADDING + 20, itemY + 3, headerText, textC, color(0, 0, 0, 0))
    itemY += headerH

    if itemY > bounds.y + bounds.h:
      break

    for mi in group.matchIndices:
      let m = panel.workspaceMatches[mi]
      let rowBounds = rect(bounds.x, itemY, bounds.w, RESULT_ITEM_HEIGHT)
      if rowBounds.y >= bounds.y + bounds.h:
        break

      let metaText = "  line " & $(m.line + 1) & ", col " & $(m.col + 1) & "  "
      let metaW = measureText(font, metaText).w
      let contentX = bounds.x + PADDING + 20

      discard drawText(font, contentX, itemY + 4, metaText, textSecondary, color(0, 0, 0, 0))

      let maxPreviewW = bounds.w - PADDING * 2 - 20 - metaW - SCROLLBAR_WIDTH
      var displayPreview = m.preview
      displayPreview = truncateTextToWidth(displayPreview, font, maxPreviewW)
      var hlStart = m.previewCol
      var hlLen = m.matchLen
      if hlStart < 0: hlStart = 0
      if hlStart + hlLen > displayPreview.len:
        hlLen = max(0, displayPreview.len - hlStart)
      if hlStart >= displayPreview.len: hlLen = 0
      drawMatchText(font, contentX + metaW, itemY + 4,
                    displayPreview, hlStart, hlLen, textC,
                    currentTheme.getColor(tcAccent), color(0, 0, 0, 0))
      itemY += RESULT_ITEM_HEIGHT

  restoreState()
