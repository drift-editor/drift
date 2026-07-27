# Rendering Performance & Scroll Smoothness

## Overview

This document analyzes why editor scrolling can feel choppy and identifies
where the rendering cost comes from. The findings are ordered by impact, from
largest to smallest.

> **Note (updated):** an earlier version of this document blamed the SDL
> driver's uncached text textures. That analysis was wrong for the actual
> build: on Windows, `uirelays/backend.nim` selects the **winapi (GDI)
> driver** (`drivers/winapi_driver.nim`), and drift's `config.nims` does not
> force `-d:sdl2` / `-d:sdl3`. The "no text caching, per-token drawing"
> conclusion still holds — it just happens through GDI, not SDL textures.

The `synedit` widget and the backend drivers live in the sibling `uirelays`
repository (`../uirelays/src`, wired in via `nimble.paths`), so most fixes
below are changes to that repo, not this one.

## 1. Root cause: uncached per-token GDI text drawing (largest impact)

SynEdit calls `drawText` once **per syntax token run, per visible line, per
frame** (`widgets/synedit.nim:2094`, inside `drawTextLine`), plus one call per
line number (`widgets/synedit.nim:2312`). A full screen of ~50 visible lines
with several colored tokens each means several hundred `drawText` calls per
frame.

On Windows each of those calls is **six GDI calls**
(`uirelays/drivers/winapi_driver.nim:856`, `winDrawText`):

```nim
let oldFont = SelectObject(gBackDC, cast[HGDIOBJ](hf))   # select font
discard SetBkMode(gBackDC, ...)                           # + SetBkColor if opaque
discard SetTextColor(gBackDC, rgb(fg))                    # set color
discard TextOutW(gBackDC, x.int32, y.int32, ...)          # draw
discard GetTextExtentPoint32W(gBackDC, ...)               # measure again
discard SelectObject(gBackDC, oldFont)                    # restore
```

That is thousands of unaccelerated GDI calls per frame, with no caching of
font selection, colors, or rendered glyphs. During a scroll (one frame per
wheel notch) this is the primary source of jank.

Compounding it, `winFillRect` (`winapi_driver.nim:882`) creates and destroys
a GDI brush on **every call**:

```nim
let brush = CreateSolidBrush(rgb(color))
discard FillRectGdi(gBackDC, addr wr, brush)
discard DeleteObject(cast[HGDIOBJ](brush))
```

The editor paints many rectangles per frame (backgrounds, selection, gutter),
so this adds hundreds of create/destroy cycles on top.

**Fixes (in `uirelays/drivers/winapi_driver.nim`):**
- Cache solid brushes in a table keyed by color instead of create/destroy per
  call.
- Track current DC state (selected font, text color, bk mode/color) and skip
  redundant `SelectObject` / `SetTextColor` / `SetBkMode` calls — consecutive
  token runs very often share font and colors.
- Drop the trailing `GetTextExtentPoint32W` in `winDrawText` (or cache
  measurements) when the caller ignores the returned extent.
- Bigger win, matching the original SDL suggestion: cache rendered text as
  bitmaps keyed by `(font, text, fg, bg)` and `BitBlt` the cached bitmap
  instead of re-rasterizing every frame.

## 2. Scrolling is discrete 3-line jumps (affects feel)

`widgets/synedit.nim:2498`:

```nim
of MouseWheelEvent:
  if focused:
    s.scrollLines(-e.y * 3)
```

Each wheel notch jumps a whole 3 lines. There is no pixel-level / sub-line
smooth scrolling and no inertia animation, so even with fast rendering the
motion looks stepped.

**Fix:** introduce a pixel-level scroll offset (SynEdit already tracks
`firstLineOffset`, which can drive sub-line rendering) or add scroll-position
animation/interpolation between frames.

## 3. Per-frame full redraw + blocking event loop (minor)

The main loop in `src/app/app.nim:694` (`run`) redraws everything each frame:
- full-screen background `fillRect` (`app.nim:710`)
- rebuilds the entire node tree via `buildNodeTree` (`app.nim:748`)
- renders every panel

`waitEvent(e, 500, ...)` (`app.nim:713`) blocks up to 500 ms when idle, so idle
CPU is fine. But during scroll one frame is produced per event; combined with
the uncached GDI cost above, the per-frame overhead becomes noticeable.

**Optional fix:** track a dirty flag and skip the redraw when nothing changed.

## What the app already does correctly

- Color scanning and line splitting are guarded by `cacheId`, so they only
  recompute when buffer contents change (`app.nim:1607`).
- Sticky-scroll line computation runs every frame (`app.nim:1627`) but operates
  on a small amount of data.
- SynEdit only draws visible lines via the `while dim.y + fontSize < endY` loop
  (`widgets/synedit.nim:2300`), so off-screen lines cost nothing.
- The winapi driver double-buffers: everything is drawn into `gBackDC` and
  blitted to the window in `WM_PAINT` via `BitBlt`
  (`winapi_driver.nim:571-575`), so there is no flicker on top of the jank.

## If the SDL backend is ever used

The SDL drivers have the same class of problem in a different shape:
`sdlDrawTextShaded` (`drivers/sdl2_driver.nim:89`, same in
`sdl3_driver.nim:121`) rasterizes glyphs to a surface, uploads a texture, and
destroys both on every `drawText` call, with no glyph/texture cache. If drift
is ever built with `-d:sdl2`/`-d:sdl3`, add a texture cache keyed by
`(font, text, fg, bg)` there as well.

## Recommended priority

1. **Optimize the winapi driver's text/rect drawing** — DC-state caching,
   brush cache, no redundant measure; ideally a rendered-text bitmap cache.
   One change that removes most of the per-frame cost.
2. **Implement sub-line / pixel-level smooth scrolling** in SynEdit.
3. (Optional) Reduce per-frame full-screen redraw / node-tree rebuild in the
   app loop.
