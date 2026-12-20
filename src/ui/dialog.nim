## Dialog Component
## Modal dialogs for user confirmation and input (uirelays version)

import std/unicode
import uirelays
import uirelays/screen
import uirelays/input
import theme

type
  DialogResult* = enum
    drNone
    drOk
    drCancel
    drYes
    drNo
    drSave
    drDontSave

  DialogButton* = object
    label*: string
    result*: DialogResult
    isDefault*: bool
    isCancel*: bool

  Dialog* = ref object
    title*: string
    message*: string
    buttons*: seq[DialogButton]
    isVisible*: bool
    bounds*: Rect
    font*: Font
    onResult*: proc(result: DialogResult)

# Button Factory

proc newButton(label: string, btnResult: DialogResult, isDefault = false, isCancel = false): DialogButton =
  DialogButton(label: label, result: btnResult, isDefault: isDefault, isCancel: isCancel)

# Dialog Creation

proc newDialog*(title, message: string, font: Font): Dialog =
  Dialog(
    title: title,
    message: message,
    buttons: @[],
    isVisible: false,
    bounds: rect(0, 0, 400, 150),
    font: font,
    onResult: nil
  )

proc centerOnScreen*(dialog: Dialog, screenWidth, screenHeight: int) =
  dialog.bounds.x = (screenWidth - dialog.bounds.w) div 2
  dialog.bounds.y = (screenHeight - dialog.bounds.h) div 2

# Pre-configured Dialogs

proc newConfirmDialog*(title, message: string, font: Font, onResult: proc(result: DialogResult)): Dialog =
  let dialog = newDialog(title, message, font)
  dialog.buttons = @[
    newButton("Yes", drYes, isDefault = true),
    newButton("No", drNo),
    newButton("Cancel", drCancel, isCancel = true)
  ]
  dialog.onResult = onResult
  dialog

proc newOkCancelDialog*(title, message: string, font: Font, onResult: proc(result: DialogResult)): Dialog =
  let dialog = newDialog(title, message, font)
  dialog.buttons = @[
    newButton("OK", drOk, isDefault = true),
    newButton("Cancel", drCancel, isCancel = true)
  ]
  dialog.onResult = onResult
  dialog

proc newSaveDialog*(message: string, font: Font, onResult: proc(result: DialogResult)): Dialog =
  let dialog = newDialog("Unsaved Changes", message, font)
  dialog.buttons = @[
    newButton("Save", drSave, isDefault = true),
    newButton("Don't Save", drDontSave),
    newButton("Cancel", drCancel, isCancel = true)
  ]
  dialog.onResult = onResult
  dialog

# Show/Hide

proc show*(dialog: Dialog) =
  dialog.isVisible = true

proc hide*(dialog: Dialog) =
  dialog.isVisible = false

proc show*(dialog: Dialog, onResult: proc(result: DialogResult)) =
  dialog.onResult = onResult
  dialog.show()

# Input Handling

proc handleInput*(dialog: Dialog, event: Event): bool =
  if not dialog.isVisible:
    return false

  case event.kind
  of KeyDownEvent:
    case event.key
    of KeyEsc:
      for btn in dialog.buttons:
        if btn.isCancel:
          if dialog.onResult != nil:
            dialog.onResult(btn.result)
          dialog.hide()
          return true
    of KeyEnter:
      for btn in dialog.buttons:
        if btn.isDefault:
          if dialog.onResult != nil:
            dialog.onResult(btn.result)
          dialog.hide()
          return true
    else:
      discard

  of MouseDownEvent:
    if event.button == LeftButton:
      const
        ButtonWidth = 80
        ButtonHeight = 30
        ButtonSpacing = 10
      let totalWidth = dialog.buttons.len * (ButtonWidth + ButtonSpacing) - ButtonSpacing
      var buttonX = dialog.bounds.x + (dialog.bounds.w - totalWidth) div 2
      let buttonY = dialog.bounds.y + dialog.bounds.h - ButtonHeight - 20

      for btn in dialog.buttons:
        let btnBounds = rect(buttonX, buttonY, ButtonWidth, ButtonHeight)
        if event.x >= btnBounds.x and event.x < btnBounds.x + btnBounds.w and
           event.y >= btnBounds.y and event.y < btnBounds.y + btnBounds.h:
          if dialog.onResult != nil:
            dialog.onResult(btn.result)
          dialog.hide()
          return true
        buttonX += ButtonWidth + ButtonSpacing

      # Click outside dialog = cancel
      if event.x < dialog.bounds.x or event.x >= dialog.bounds.x + dialog.bounds.w or
         event.y < dialog.bounds.y or event.y >= dialog.bounds.y + dialog.bounds.h:
        for btn in dialog.buttons:
          if btn.isCancel:
            if dialog.onResult != nil:
              dialog.onResult(btn.result)
            dialog.hide()
            return true

  else:
    discard

  true  # Modal dialog captures all input

# Rendering

proc render*(dialog: Dialog, viewportW, viewportH: int) =
  if not dialog.isVisible:
    return

  # Dim background (cover entire screen)
  fillRect(rect(0, 0, viewportW, viewportH), color(0, 0, 0, 128))

  # Dialog background
  fillRect(dialog.bounds, currentTheme.getColor(tcSurface))

  # Border
  let b = dialog.bounds
  fillRect(rect(b.x,     b.y,      b.w, 2), currentTheme.getColor(tcBorder))
  fillRect(rect(b.x,     b.y + b.h - 2, b.w, 2), currentTheme.getColor(tcBorder))
  fillRect(rect(b.x,     b.y,      2, b.h), currentTheme.getColor(tcBorder))
  fillRect(rect(b.x + b.w - 2, b.y, 2, b.h), currentTheme.getColor(tcBorder))

  # Title
  discard drawText(dialog.font,
                   b.x + 16,
                   b.y + 12,
                   dialog.title,
                   currentTheme.getColor(tcText),
                   currentTheme.getColor(tcSurface))

  # Title separator
  fillRect(rect(b.x, b.y + 40, b.w, 1), currentTheme.getColor(tcBorder))

  # Message
  discard drawText(dialog.font,
                   b.x + 16,
                   b.y + 55,
                   dialog.message,
                   currentTheme.getColor(tcText),
                   currentTheme.getColor(tcSurface))

  # Buttons
  const
    ButtonWidth = 80
    ButtonHeight = 30
    ButtonSpacing = 10
  let totalWidth = dialog.buttons.len * (ButtonWidth + ButtonSpacing) - ButtonSpacing
  var buttonX = b.x + (b.w - totalWidth) div 2
  let buttonY = b.y + b.h - ButtonHeight - 20

  for btn in dialog.buttons:
    let btnBounds = rect(buttonX, buttonY, ButtonWidth, ButtonHeight)

    let bgColor = currentTheme.getColor(tcSurfaceHover)
    fillRect(btnBounds, bgColor)

    # Button border: accent for the default action, neutral otherwise.
    let borderColor = if btn.isDefault:
      currentTheme.getColor(tcAccent)
    else:
      currentTheme.getColor(tcBorder)
    fillRect(rect(btnBounds.x,     btnBounds.y,      btnBounds.w, 1), borderColor)
    fillRect(rect(btnBounds.x,     btnBounds.y + btnBounds.h - 1, btnBounds.w, 1), borderColor)
    fillRect(rect(btnBounds.x,     btnBounds.y,      1, btnBounds.h), borderColor)
    fillRect(rect(btnBounds.x + btnBounds.w - 1, btnBounds.y, 1, btnBounds.h), borderColor)

    let textColor = if btn.isDefault:
      currentTheme.getColor(tcAccent)
    else:
      currentTheme.getColor(tcText)

    let textWidth = btn.label.len * 7
    discard drawText(dialog.font,
                     btnBounds.x + (btnBounds.w - textWidth) div 2,
                     btnBounds.y + 7,
                     btn.label,
                     textColor,
                     bgColor)

    buttonX += ButtonWidth + ButtonSpacing

# Dialog Stack Manager

type
  DialogManager* = ref object
    dialogs*: seq[Dialog]

proc newDialogManager*(): DialogManager =
  DialogManager(dialogs: @[])

proc show*(manager: DialogManager, dialog: Dialog) =
  manager.dialogs.add(dialog)
  dialog.show()

proc hideTop*(manager: DialogManager) =
  if manager.dialogs.len > 0:
    let dialog = manager.dialogs.pop()
    dialog.hide()

proc hideAll*(manager: DialogManager) =
  for dialog in manager.dialogs:
    dialog.hide()
  manager.dialogs = @[]

proc handleInput*(manager: DialogManager, event: Event): bool =
  if manager.dialogs.len == 0:
    return false
  result = manager.dialogs[^1].handleInput(event)
  # A handled event may close the top dialog (Esc/Enter/button). Drop the
  # hidden dialog so isModalActive() returns false again; keep any dialog the
  # callback itself opened.
  if result:
    var i = 0
    while i < manager.dialogs.len:
      if not manager.dialogs[i].isVisible:
        manager.dialogs.delete(i)
      else:
        inc i

proc render*(manager: DialogManager, viewportW, viewportH: int) =
  for dialog in manager.dialogs:
    dialog.render(viewportW, viewportH)

proc isModalActive*(manager: DialogManager): bool =
  manager.dialogs.len > 0

# Text Input Dialog

type
  InputDialog* = ref object
    title*: string
    prompt*: string
    text*: string
    isVisible*: bool
    bounds*: Rect
    font*: Font
    onResult*: proc(confirmed: bool, text: string)
    cursorPos*: int
    selectionStart*: int
    selectionEnd*: int
    cursorVisible: bool
    lastBlinkTick: int
    selectionAnchor: int
    selecting: bool

proc newInputDialog*(title, prompt: string, font: Font): InputDialog =
  InputDialog(
    title: title,
    prompt: prompt,
    text: "",
    isVisible: false,
    bounds: rect(0, 0, 400, 140),
    font: font,
    onResult: nil,
    cursorPos: 0,
    selectionStart: 0,
    selectionEnd: 0,
    selectionAnchor: 0,
    selecting: false
  )

proc centerOnScreen*(dialog: InputDialog, screenWidth, screenHeight: int) =
  dialog.bounds.x = (screenWidth - dialog.bounds.w) div 2
  dialog.bounds.y = (screenHeight - dialog.bounds.h) div 2

proc show*(dialog: InputDialog) =
  dialog.isVisible = true
  dialog.cursorPos = dialog.text.len
  dialog.selectionStart = dialog.cursorPos
  dialog.selectionEnd = dialog.cursorPos
  dialog.selectionAnchor = dialog.cursorPos
  dialog.selecting = false
  dialog.cursorVisible = true
  dialog.lastBlinkTick = getTicks()

proc hide*(dialog: InputDialog) =
  dialog.isVisible = false
  dialog.selecting = false

proc hasSelection(dialog: InputDialog): bool =
  dialog.selectionStart < dialog.selectionEnd

proc resetBlink(dialog: InputDialog) =
  dialog.cursorVisible = true
  dialog.lastBlinkTick = getTicks()

proc setCursor(dialog: InputDialog, pos: int, extendSelection = false) =
  dialog.cursorPos = clamp(pos, 0, dialog.text.len)
  if extendSelection:
    dialog.selectionStart = min(dialog.selectionAnchor, dialog.cursorPos)
    dialog.selectionEnd = max(dialog.selectionAnchor, dialog.cursorPos)
  else:
    dialog.selectionAnchor = dialog.cursorPos
    dialog.selectionStart = dialog.cursorPos
    dialog.selectionEnd = dialog.cursorPos
  dialog.resetBlink()

proc previousRuneBoundary(text: string, bytePos: int): int =
  if bytePos <= 0:
    return 0
  var previous = 0
  var offset = 0
  for rune in text.toRunes():
    offset += ($rune).len
    if offset >= bytePos:
      return previous
    previous = offset
  previous

proc nextRuneBoundary(text: string, bytePos: int): int =
  if bytePos >= text.len:
    return text.len
  var offset = 0
  for rune in text.toRunes():
    offset += ($rune).len
    if offset > bytePos:
      return offset
  text.len

proc replaceSelection(dialog: InputDialog, text: string) =
  let start = dialog.selectionStart
  let newText = dialog.text[0 ..< start] & text & dialog.text[dialog.selectionEnd .. ^1]
  dialog.text = newText
  dialog.setCursor(start + text.len)

proc deleteSelection(dialog: InputDialog) =
  dialog.replaceSelection("")

proc inputRect(dialog: InputDialog): Rect =
  let titleH = measureText(dialog.font, dialog.title).h
  let promptH = measureText(dialog.font, dialog.prompt).h
  let inputY = dialog.bounds.y + 16 + titleH + 8 + promptH + 12
  rect(dialog.bounds.x + 16, inputY, dialog.bounds.w - 32, 28)

proc cursorAtX(dialog: InputDialog, x: int): int =
  let textX = dialog.inputRect.x + 4
  if x <= textX:
    return 0
  if x >= textX + measureText(dialog.font, dialog.text).w:
    return dialog.text.len
  var bytePos = 0
  for rune in dialog.text.toRunes():
    let nextPos = bytePos + ($rune).len
    let leftWidth = measureText(dialog.font, dialog.text[0 ..< bytePos]).w
    let rightWidth = measureText(dialog.font, dialog.text[0 ..< nextPos]).w
    if x - textX < (leftWidth + rightWidth) div 2:
      return bytePos
    bytePos = nextPos
  dialog.text.len

proc cancelPointerInteraction*(dialog: InputDialog) =
  dialog.selecting = false

proc handleInput*(dialog: InputDialog, event: Event): bool =
  if not dialog.isVisible:
    return false
  case event.kind
  of KeyDownEvent:
    let editMod = when defined(macosx): GuiPressed else: CtrlPressed
    case event.key
    of KeyEsc:
      if dialog.onResult != nil:
        dialog.onResult(false, dialog.text)
      dialog.hide()
      return true
    of KeyEnter:
      if dialog.onResult != nil:
        dialog.onResult(true, dialog.text)
      dialog.hide()
      return true
    of KeyA:
      if editMod in event.mods:
        dialog.selectionAnchor = 0
        dialog.cursorPos = dialog.text.len
        dialog.selectionStart = 0
        dialog.selectionEnd = dialog.text.len
        dialog.resetBlink()
        return true
    of KeyC:
      if editMod in event.mods:
        if dialog.hasSelection:
          putClipboardText(dialog.text[dialog.selectionStart ..< dialog.selectionEnd])
        return true
    of KeyX:
      if editMod in event.mods:
        if dialog.hasSelection:
          putClipboardText(dialog.text[dialog.selectionStart ..< dialog.selectionEnd])
          dialog.deleteSelection()
        return true
    of KeyV:
      if editMod in event.mods:
        var text = getClipboardText()
        while text.len > 0 and text[^1] == '\0':
          text.setLen(text.len - 1)
        if text.len > 0:
          dialog.replaceSelection(text)
        return true
    of KeyBackspace:
      if dialog.hasSelection:
        dialog.deleteSelection()
      elif dialog.cursorPos > 0:
        let start = previousRuneBoundary(dialog.text, dialog.cursorPos)
        dialog.selectionStart = start
        dialog.selectionEnd = dialog.cursorPos
        dialog.deleteSelection()
      return true
    of KeyDelete:
      if dialog.hasSelection:
        dialog.deleteSelection()
      elif dialog.cursorPos < dialog.text.len:
        dialog.selectionStart = dialog.cursorPos
        dialog.selectionEnd = nextRuneBoundary(dialog.text, dialog.cursorPos)
        dialog.deleteSelection()
      return true
    of KeyLeft:
      if ShiftPressed in event.mods:
        dialog.setCursor(previousRuneBoundary(dialog.text, dialog.cursorPos), true)
      elif dialog.hasSelection:
        dialog.setCursor(dialog.selectionStart)
      else:
        dialog.setCursor(previousRuneBoundary(dialog.text, dialog.cursorPos))
      return true
    of KeyRight:
      if ShiftPressed in event.mods:
        dialog.setCursor(nextRuneBoundary(dialog.text, dialog.cursorPos), true)
      elif dialog.hasSelection:
        dialog.setCursor(dialog.selectionEnd)
      else:
        dialog.setCursor(nextRuneBoundary(dialog.text, dialog.cursorPos))
      return true
    of KeyHome:
      dialog.setCursor(0, ShiftPressed in event.mods)
      return true
    of KeyEnd:
      dialog.setCursor(dialog.text.len, ShiftPressed in event.mods)
      return true
    else:
      discard
  of TextInputEvent:
    var text = ""
    for c in event.text:
      if c == '\0': break
      text.add(c)
    if text.len > 0 and text != "\b" and text != "\x7F":
      dialog.replaceSelection(text)
    return true
  of MouseDownEvent:
    if event.button == LeftButton:
      # Click outside = cancel
      if event.x < dialog.bounds.x or event.x >= dialog.bounds.x + dialog.bounds.w or
         event.y < dialog.bounds.y or event.y >= dialog.bounds.y + dialog.bounds.h:
        if dialog.onResult != nil:
          dialog.onResult(false, dialog.text)
        dialog.hide()
        return true
      let bounds = dialog.inputRect
      if event.x >= bounds.x and event.x < bounds.x + bounds.w and
         event.y >= bounds.y and event.y < bounds.y + bounds.h:
        dialog.setCursor(dialog.cursorAtX(event.x), ShiftPressed in event.mods)
        dialog.selecting = true
        return true
  of MouseMoveEvent:
    if dialog.selecting:
      dialog.setCursor(dialog.cursorAtX(event.x), true)
      return true
  of MouseUpEvent:
    if event.button == LeftButton:
      dialog.selecting = false
  else:
    discard
  true

proc render*(dialog: InputDialog, viewportW, viewportH: int) =
  if not dialog.isVisible:
    return
  fillRect(rect(0, 0, viewportW, viewportH), color(0, 0, 0, 128))
  fillRect(dialog.bounds, currentTheme.getColor(tcSurface))
  let borderC = currentTheme.getColor(tcBorder)
  fillRect(rect(dialog.bounds.x, dialog.bounds.y, dialog.bounds.w, 1), borderC)
  fillRect(rect(dialog.bounds.x, dialog.bounds.y + dialog.bounds.h - 1, dialog.bounds.w, 1), borderC)
  fillRect(rect(dialog.bounds.x, dialog.bounds.y, 1, dialog.bounds.h), borderC)
  fillRect(rect(dialog.bounds.x + dialog.bounds.w - 1, dialog.bounds.y, 1, dialog.bounds.h), borderC)
  let titleH = measureText(dialog.font, dialog.title).h
  discard drawText(dialog.font, dialog.bounds.x + 16, dialog.bounds.y + 12, dialog.title, currentTheme.getColor(tcText), color(0,0,0,0))
  discard drawText(dialog.font, dialog.bounds.x + 16, dialog.bounds.y + 16 + titleH + 8, dialog.prompt, currentTheme.getColor(tcTextSecondary), color(0,0,0,0))
  let bounds = dialog.inputRect
  let textX = bounds.x + 4
  let textY = bounds.y + 4
  let textH = measureText(dialog.font, "|").h
  fillRect(bounds, currentTheme.getColor(tcBackground))
  if dialog.hasSelection:
    let selectionX = textX + measureText(dialog.font, dialog.text[0 ..< dialog.selectionStart]).w
    let selectionEndX = textX + measureText(dialog.font, dialog.text[0 ..< dialog.selectionEnd]).w
    fillRect(rect(selectionX, textY, selectionEndX - selectionX, textH), currentTheme.getColor(tcSelection))
  discard drawText(dialog.font, textX, textY, dialog.text, currentTheme.getColor(tcText), color(0,0,0,0))
  let ticks = getTicks()
  if ticks - dialog.lastBlinkTick > 500:
    dialog.cursorVisible = not dialog.cursorVisible
    dialog.lastBlinkTick = ticks
  if dialog.cursorVisible and not dialog.hasSelection:
    let textW = measureText(dialog.font, dialog.text[0 ..< dialog.cursorPos]).w
    fillRect(rect(textX + textW, textY, 2, textH), currentTheme.getColor(tcText))
  let hint = "Press Enter to confirm, Esc to cancel"
  let hintH = measureText(dialog.font, hint).h
  discard drawText(dialog.font, dialog.bounds.x + 16, dialog.bounds.y + dialog.bounds.h - 12 - hintH, hint, currentTheme.getColor(tcTextSecondary), color(0,0,0,0))

# INTEGRATION_NOTES
# This module is a port of src_old_backup/ui/components/dialog.nim to uirelays.
# Changes made:
#   - Uses uirelays/screen.Rect (x,y,w,h as int) instead of float32-based Rect.
#   - Uses uirelays/screen.Color (uint8 r,g,b,a).
#   - Rendering uses global fillRect and drawText (with Font + fg/bg colors).
#   - handleInput uses uirelays/input.Event instead of the old InputEvent type.
#   - centerOnScreen takes int parameters instead of float32.
#   - Removed drawRectOutline; borders are drawn manually with fillRect.
# To integrate into src/app/app.nim:
#   - Import src/ui/dialog.
#   - Create dialogs with newDialog/newConfirmDialog/newSaveDialog and pass app.font.
#   - Before dispatching events to widgets, pass Event to dialogManager.handleInput(event).
#   - Render dialogs after widgets: dialogManager.render().
#   - Check dialogManager.isModalActive to skip widget input when a modal is open.
