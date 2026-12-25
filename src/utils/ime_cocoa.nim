## IME integration helpers. On macOS this installs a runtime method patch on
## uirelays' Cocoa view so marked-text previews, candidate-window placement and
## IME key ownership work without modifying uirelays sources. KeyDown and
## TextInput events are merged into one FIFO exposed through `inputRelays`.

when defined(macosx):
  import uirelays/input

  {.compile("ime_cocoa.m", "-fobjc-arc").}
  proc cInstallImeShim(keyCb: proc (kind, key, mods: cint, text: cstring) {.cdecl.},
                       compCb: proc (utf8: cstring) {.cdecl.}) {.importc: "drift_ime_install", cdecl.}
  proc cSetImeCaretRect(x, y, w, h: cint) {.importc: "drift_ime_set_caret_rect", cdecl.}

  var
    compQueue: seq[string] = @[]
    keyQueue: seq[Event] = @[]
    keyQueueHead = 0
    installed = false
    origPollEvent: proc (e: var Event; flags: set[InputFlag]): bool {.nimcall.}
    origWaitEvent: proc (e: var Event; timeoutMs: int;
                         flags: set[InputFlag]): bool {.nimcall.}

  proc decodeMods(m: cint): set[Modifier] =
    if (m and 1) != 0: result.incl ShiftPressed
    if (m and 2) != 0: result.incl CtrlPressed
    if (m and 4) != 0: result.incl AltPressed
    if (m and 8) != 0: result.incl GuiPressed

  proc onImeKey(kind, key, mods: cint, text: cstring) {.cdecl.} =
    case kind
    of 0:
      keyQueue.add(Event(kind: KeyDownEvent, key: KeyCode(key), mods: decodeMods(mods)))
    of 1:
      var arr = [char(0), char(0), char(0), char(0)]
      if text != nil:
        var i = 0
        while text[i] != '\0' and i < 4:
          arr[i] = text[i]
          inc i
      keyQueue.add(Event(kind: TextInputEvent, text: arr))
    else:
      discard

  proc onImeComposition(utf8: cstring) {.cdecl.} =
    compQueue.add(if utf8 != nil: $utf8 else: "")

  proc popFromKeyQueue(e: var Event): bool =
    if keyQueueHead >= keyQueue.len:
      keyQueue.setLen(0)
      keyQueueHead = 0
      return false
    e = keyQueue[keyQueueHead]
    inc keyQueueHead
    if keyQueueHead >= 64 and keyQueueHead * 2 >= keyQueue.len:
      keyQueue = keyQueue[keyQueueHead .. ^1]
      keyQueueHead = 0
    result = true

  proc wrappedPollEvent(e: var Event; flags: set[InputFlag]): bool {.nimcall.} =
    if popFromKeyQueue(e):
      return true
    result = origPollEvent(e, flags)

  proc wrappedWaitEvent(e: var Event; timeoutMs: int;
                        flags: set[InputFlag]): bool {.nimcall.} =
    if popFromKeyQueue(e):
      return true
    let got = origWaitEvent(e, timeoutMs, flags)
    if not got and popFromKeyQueue(e):
      return true
    result = got

  proc installImeShim*() =
    if installed:
      return
    installed = true
    origPollEvent = inputRelays.pollEvent
    origWaitEvent = inputRelays.waitEvent
    cInstallImeShim(onImeKey, onImeComposition)
    inputRelays.pollEvent = wrappedPollEvent
    inputRelays.waitEvent = wrappedWaitEvent

  proc popImeCompositions*(): seq[string] =
    result = compQueue
    compQueue.setLen(0)

  proc updateImeCaretRect*(x, y, w, h: int) =
    cSetImeCaretRect(x.cint, y.cint, w.cint, h.cint)
else:
  proc installImeShim*() = discard
  proc popImeCompositions*(): seq[string] = @[]
  proc updateImeCaretRect*(x, y, w, h: int) = discard
