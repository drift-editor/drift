## Low-level input routing helpers.
##
## Global priority, pointer capture and interaction lifecycle live in
## InteractionController / app_interaction.nim. This module only translates an
## input event into propagation over the hit node chain.

import uirelays/input
import ../ui/node

proc mouseKind*(e: Event): MouseEventKind =
  case e.kind
  of MouseDownEvent: mkDown
  of MouseMoveEvent: mkMove
  of MouseUpEvent: mkUp
  of MouseWheelEvent: mkWheel
  else: mkDown

proc dispatchToHit*(hit: HitResult; e: Event): bool =
  if not hit.valid or hit.node == nil:
    return false
  bubbleMouse(hit.node, e, mouseKind(e))
