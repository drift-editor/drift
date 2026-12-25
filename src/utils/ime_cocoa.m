/* Runtime IME patch for uirelays' NimEditView (ObjC method swizzling).
 * Does not modify or link against uirelays internals; only uses Cocoa runtime
 * and uirelays' exported cocoa_postWake() wakeup helper. */

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

extern void cocoa_postWake(void);

/* Callback kinds: 0 = KeyDown(key ordinal, mods bitmask), 1 = TextInput(UTF-8 rune) */
typedef void (*DriftKeyCb)(int kind, int key, int mods, const char *text);
typedef void (*DriftCompCb)(const char *utf8);

static DriftKeyCb g_keyCb = NULL;
static DriftCompCb g_compCb = NULL;

static NSString * __strong g_markedStr = nil;
static NSRect g_imeCaretRect = {{0, 0}, {2, 20}};

static BOOL inKeyInterpret = NO;
static BOOL didSetMarked = NO;
static int commandKey = 0;
static int commandExtraMods = 0;

static char pendingUtf8[512][8];
static int pendingUtf8Count = 0;


@interface NSObject (DriftHasMarkedSetter)
- (void)setHasMarkedText:(BOOL)b;
@end

static int translateModifiersMask(NSEventModifierFlags flags) {
  int m = 0;
  if (flags & NSEventModifierFlagShift) m |= 1;
  if (flags & NSEventModifierFlagControl) m |= 2;
  if (flags & NSEventModifierFlagOption) m |= 4;
  if (flags & NSEventModifierFlagCommand) m |= 8;
  return m;
}

/* KeyCode ordinals matching uirelays/input.nim. */
static int translateKeyCode(unsigned short kc) {
  switch (kc) {
    case 0x00: return 1;   case 0x0B: return 2;   case 0x08: return 3;
    case 0x02: return 4;   case 0x0E: return 5;   case 0x03: return 6;
    case 0x05: return 7;   case 0x04: return 8;   case 0x22: return 9;
    case 0x26: return 10;  case 0x28: return 11;  case 0x25: return 12;
    case 0x2E: return 13;  case 0x2D: return 14;  case 0x1F: return 15;
    case 0x23: return 16;  case 0x0C: return 17;  case 0x0F: return 18;
    case 0x01: return 19;  case 0x11: return 20;  case 0x20: return 21;
    case 0x09: return 22;  case 0x0D: return 23;  case 0x07: return 24;
    case 0x10: return 25;  case 0x06: return 26;
    case 0x12: return 28;  case 0x13: return 29;  case 0x14: return 30;
    case 0x15: return 31;  case 0x17: return 32;  case 0x16: return 33;
    case 0x1A: return 34;  case 0x1C: return 35;  case 0x19: return 36;
    case 0x1D: return 27;
    case 0x7A: return 37;  case 0x78: return 38;  case 0x63: return 39;
    case 0x76: return 40;  case 0x60: return 41;  case 0x61: return 42;
    case 0x62: return 43;  case 0x64: return 44;  case 0x65: return 45;
    case 0x6D: return 46;  case 0x67: return 47;  case 0x6F: return 48;
    case 0x24: return 49;  case 0x31: return 50;  case 0x35: return 51;
    case 0x30: return 52;  case 0x33: return 53;  case 0x75: return 54;
    case 0x72: return 55;  case 0x7B: return 56;  case 0x7C: return 57;
    case 0x7E: return 58;  case 0x7D: return 59;  case 0x74: return 60;
    case 0x79: return 61;  case 0x73: return 62;  case 0x77: return 63;
    case 0x39: return 64;  case 0x2B: return 65;  case 0x2F: return 66;
    case 0x2C: return 67;  case 0x1B: return 68;  case 0x18: return 69;
    default:   return 0;
  }
}

static int translateKeyEvent(NSEvent *event) {
  NSString *chars = [event charactersIgnoringModifiers];
  if (chars.length == 1) {
    unichar c = [chars characterAtIndex:0];
    if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    if (c >= 'a' && c <= 'z') return 1 + (c - 'a');
    if (c == '0') return 27;
    if (c >= '1' && c <= '9') return 28 + (c - '1');
    switch (c) {
      case ',': return 65;  case '.': return 66;  case '/': return 67;
      case '-': return 68;  case '=': return 69;  case '+': return 70;
    }
  }
  return translateKeyCode(event.keyCode);
}

static void queuePendingText(NSString *s) {
  const char *utf8 = [s UTF8String];
  if (!utf8) return;
  NSUInteger len = strlen(utf8);
  NSUInteger i = 0;
  while (i < len && pendingUtf8Count < 512) {
    unsigned char c = (unsigned char)utf8[i];
    int cpLen = 1;
    if (c >= 0xF0) cpLen = 4;
    else if (c >= 0xE0) cpLen = 3;
    else if (c >= 0xC0) cpLen = 2;
    if (i + cpLen > len) cpLen = 1;
    memset(pendingUtf8[pendingUtf8Count], 0, 8);
    memcpy(pendingUtf8[pendingUtf8Count], utf8 + i, cpLen);
    pendingUtf8Count++;
    i += cpLen;
  }
}

static void flushPendingText(void) {
  if (g_keyCb) {
    for (int i = 0; i < pendingUtf8Count; i++) {
      g_keyCb(1, 0, 0, pendingUtf8[i]);
    }
  }
  pendingUtf8Count = 0;
}

static void emitKeyDown(int key, int mods) {
  if (g_keyCb) g_keyCb(0, key, mods, "");
}

static void pushCompString(const char *u) {
  if (g_compCb) g_compCb(u ? u : "");
}

static void shim_keyDown(id self, SEL _cmd, NSEvent *event) {
  int m = translateModifiersMask([event modifierFlags]);

  if ((m & (2 | 8)) != 0) {
    /* Ctrl/Cmd shortcuts never go to IME text handling. */
    emitKeyDown(translateKeyEvent(event), m);
    cocoa_postWake();
    return;
  }

  BOOL hadMarked = g_markedStr != nil && [g_markedStr length] > 0;
  didSetMarked = NO;
  commandKey = 0;
  commandExtraMods = 0;
  pendingUtf8Count = 0;

  inKeyInterpret = YES;
  [self interpretKeyEvents:@[event]];
  inKeyInterpret = NO;

  if (hadMarked || didSetMarked || g_markedStr != nil) {
    /* IME owns this key: deliver any committed text, never a command key. */
    flushPendingText();
  } else {
    int keyOrd = translateKeyEvent(event);
    if (pendingUtf8Count > 0) {
      /* Keep original uirelays order: KeyDown then TextInput. */
      emitKeyDown(keyOrd, m);
      flushPendingText();
    } else if (commandKey != 0) {
      emitKeyDown(commandKey, m | commandExtraMods);
    } else {
      emitKeyDown(keyOrd, m);
    }
  }
  cocoa_postWake();
}

static void shim_doCommandBySelector(id self, SEL _cmd, SEL selector) {
  /* Swallows NSBeep like the original, but records movement/editing commands
     so interpretKeyEvents during keyDown can deliver them as KeyDown events. */
  const char *name = sel_getName(selector);
  if (!name) return;

  if (inKeyInterpret) {
    if (strcmp(name, "insertNewline:") == 0 ||
        strcmp(name, "insertNewlineIgnoringFieldEditor:") == 0 ||
        strcmp(name, "insertLineBreak:") == 0) {
      commandKey = 49;
    } else if (strcmp(name, "deleteBackward:") == 0) {
      commandKey = 53;
    } else if (strcmp(name, "deleteForward:") == 0) {
      commandKey = 54;
    } else if (strcmp(name, "deleteWordBackward:") == 0 ||
               strcmp(name, "deleteToBeginningOfLine:") == 0) {
      commandKey = 53; commandExtraMods = 4;
    } else if (strcmp(name, "deleteWordForward:") == 0) {
      commandKey = 54; commandExtraMods = 4;
    } else if (strcmp(name, "moveLeft:") == 0) { commandKey = 56;
    } else if (strcmp(name, "moveLeftAndModifySelection:") == 0) { commandKey = 56; commandExtraMods = 1;
    } else if (strcmp(name, "moveRight:") == 0) { commandKey = 57;
    } else if (strcmp(name, "moveRightAndModifySelection:") == 0) { commandKey = 57; commandExtraMods = 1;
    } else if (strcmp(name, "moveUp:") == 0) { commandKey = 58;
    } else if (strcmp(name, "moveUpAndModifySelection:") == 0) { commandKey = 58; commandExtraMods = 1;
    } else if (strcmp(name, "moveDown:") == 0) { commandKey = 59;
    } else if (strcmp(name, "moveDownAndModifySelection:") == 0) { commandKey = 59; commandExtraMods = 1;
    } else if (strcmp(name, "moveWordLeft:") == 0) { commandKey = 56; commandExtraMods = 4;
    } else if (strcmp(name, "moveWordLeftAndModifySelection:") == 0) { commandKey = 56; commandExtraMods = 5;
    } else if (strcmp(name, "moveWordRight:") == 0) { commandKey = 57; commandExtraMods = 4;
    } else if (strcmp(name, "moveWordRightAndModifySelection:") == 0) { commandKey = 57; commandExtraMods = 5;
    } else if (strcmp(name, "moveToBeginningOfLine:") == 0 ||
               strcmp(name, "moveToLeftEndOfLine:") == 0) { commandKey = 62;
    } else if (strcmp(name, "moveToBeginningOfLineAndModifySelection:") == 0 ||
               strcmp(name, "moveToLeftEndOfLineAndModifySelection:") == 0) { commandKey = 62; commandExtraMods = 1;
    } else if (strcmp(name, "moveToEndOfLine:") == 0 ||
               strcmp(name, "moveToRightEndOfLine:") == 0) { commandKey = 63;
    } else if (strcmp(name, "moveToEndOfLineAndModifySelection:") == 0 ||
               strcmp(name, "moveToRightEndOfLineAndModifySelection:") == 0) { commandKey = 63; commandExtraMods = 1;
    } else if (strcmp(name, "moveToBeginningOfDocument:") == 0) { commandKey = 62; commandExtraMods = 8;
    } else if (strcmp(name, "moveToBeginningOfDocumentAndModifySelection:") == 0) { commandKey = 62; commandExtraMods = 9;
    } else if (strcmp(name, "moveToEndOfDocument:") == 0) { commandKey = 63; commandExtraMods = 8;
    } else if (strcmp(name, "moveToEndOfDocumentAndModifySelection:") == 0) { commandKey = 63; commandExtraMods = 9;
    } else if (strcmp(name, "pageUp:") == 0) { commandKey = 60;
    } else if (strcmp(name, "pageUpAndModifySelection:") == 0) { commandKey = 60; commandExtraMods = 1;
    } else if (strcmp(name, "pageDown:") == 0) { commandKey = 61;
    } else if (strcmp(name, "pageDownAndModifySelection:") == 0) { commandKey = 61; commandExtraMods = 1;
    } else if (strcmp(name, "cancelOperation:") == 0) { commandKey = 51;
    } else if (strcmp(name, "insertTab:") == 0 ||
               strcmp(name, "insertTabIgnoringFieldEditor:") == 0) { commandKey = 52;
    } else if (strcmp(name, "insertBacktab:") == 0) { commandKey = 52; commandExtraMods = 1;
    }
  }
}

static void shim_insertText(id self, SEL _cmd, id string, NSRange replacementRange) {
  NSString *s = ([string isKindOfClass:[NSAttributedString class]])
    ? [(NSAttributedString *)string string] : (NSString *)string;

  if (inKeyInterpret) {
    queuePendingText(s);
  } else {
    if (g_keyCb) {
      const char *utf8 = [s UTF8String];
      if (utf8) {
        NSUInteger len = strlen(utf8), i = 0;
        while (i < len) {
          unsigned char c = (unsigned char)utf8[i];
          int cpLen = (c >= 0xF0) ? 4 : (c >= 0xE0) ? 3 : (c >= 0xC0) ? 2 : 1;
          if (i + cpLen > len) cpLen = 1;
          char buf[8] = {0};
          memcpy(buf, utf8 + i, cpLen);
          g_keyCb(1, 0, 0, buf);
          i += cpLen;
        }
      }
    }
  }

  BOOL hadMarked = g_markedStr != nil;
  g_markedStr = nil;
  [(NSObject *)self setHasMarkedText:NO];
  if (hadMarked) pushCompString("");
  cocoa_postWake();
}

static void shim_setMarkedText(id self, SEL _cmd, id string,
                               NSRange selectedRange, NSRange replacementRange) {
  NSString *s = ([string isKindOfClass:[NSAttributedString class]])
    ? [(NSAttributedString *)string string] : (NSString *)string;
  if ([s length] == 0) {
    g_markedStr = nil;
  } else {
    g_markedStr = [s copy];
  }
  if (inKeyInterpret) didSetMarked = YES;
  [(NSObject *)self setHasMarkedText:(g_markedStr != nil)];
  pushCompString(g_markedStr ? [g_markedStr UTF8String] : "");
  [[NSTextInputContext currentInputContext] invalidateCharacterCoordinates];
  cocoa_postWake();
}

static void shim_unmarkText(id self, SEL _cmd) {
  BOOL hadMarked = g_markedStr != nil;
  g_markedStr = nil;
  [(NSObject *)self setHasMarkedText:NO];
  if (inKeyInterpret) didSetMarked = YES;
  if (hadMarked) pushCompString("");
  cocoa_postWake();
}

static NSRange shim_markedRange(id self, SEL _cmd) {
  return g_markedStr ? NSMakeRange(0, [g_markedStr length])
                     : NSMakeRange(NSNotFound, 0);
}

static NSRect shim_firstRect(id self, SEL _cmd, NSRange range, NSRangePointer actual) {
  if (actual) *actual = range;
  if (![self isKindOfClass:[NSView class]]) return g_imeCaretRect;
  NSRect inWindow = [(NSView *)self convertRect:g_imeCaretRect toView:nil];
  NSWindow *w = [(NSView *)self window];
  return w ? [w convertRectToScreen:inWindow] : inWindow;
}

void drift_ime_install(DriftKeyCb keyCb, DriftCompCb compCb) {
  g_keyCb = keyCb;
  g_compCb = compCb;
  Class cls = NSClassFromString(@"NimEditView");
  if (!cls) return;

  method_setImplementation(
    class_getInstanceMethod(cls, @selector(keyDown:)), (IMP)shim_keyDown);
  method_setImplementation(
    class_getInstanceMethod(cls, @selector(insertText:replacementRange:)),
    (IMP)shim_insertText);
  method_setImplementation(
    class_getInstanceMethod(cls, @selector(setMarkedText:selectedRange:replacementRange:)),
    (IMP)shim_setMarkedText);
  method_setImplementation(
    class_getInstanceMethod(cls, @selector(unmarkText)), (IMP)shim_unmarkText);
  method_setImplementation(
    class_getInstanceMethod(cls, @selector(markedRange)), (IMP)shim_markedRange);
  method_setImplementation(
    class_getInstanceMethod(cls, @selector(firstRectForCharacterRange:actualRange:)),
    (IMP)shim_firstRect);
  method_setImplementation(
    class_getInstanceMethod(cls, @selector(doCommandBySelector:)),
    (IMP)shim_doCommandBySelector);
}

void drift_ime_set_caret_rect(int x, int y, int w, int h) {
  g_imeCaretRect = NSMakeRect(x, y, w, h);
}
