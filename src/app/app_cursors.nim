## Central cursor presentation for the app.
##
## This file is included into app.nim. It derives the OS cursor solely from
## the interaction controller's active interaction state and the current hit
## target. No widget or render path calls setCursor directly.

proc resolveCursor*(app: App; hit: HitResult): CursorKind =
  let targetCursor = if hit.valid: hit.target.cursor else: curDefault
  app.interaction.resolveCursor(hit, targetCursor)

proc syncCursor*(app: App; hit: HitResult) =
  let desired = app.resolveCursor(hit)
  app.interaction.applyCursor(desired)
