# Plan: GDI Rendering Optimization (winapi driver)

## Goal

Make scrolling smooth by cutting per-frame GDI call count and eliminating
redundant text measurement. Work happens mostly in the sibling `uirelays`
repo (`C:/Users/crc32/Documents/nim_works/uirelays`), which drift compiles
from source via `nimble.paths`.

## Verified facts (from code reading)

- SynEdit already draws maximal same-style runs (`widgets/synedit.nim:2169`
  accumulates chars while `cell.s == tokenClass and getBg == styleBg`).
  ~50 visible lines x several runs = a few hundred `drawText` calls/frame.
- Each run is measured **3x**: `drawToken` (`synedit.nim:2103`),
  `drawSubtoken` (`synedit.nim:2036`), and `GetTextExtentPoint32W` inside
  `winDrawText` (`drivers/winapi_driver.nim:872`).
- Each `winDrawText` makes ~7 GDI calls; font/bkmode/colors are re-set even
  when unchanged between consecutive runs.
- `winFillRect` (`winapi_driver.nim:882`) does `CreateSolidBrush` /
  `DeleteObject` per call.
- All drawing goes through the driver-owned `gBackDC` (double buffer),
  blitted in `WM_PAINT` (`winapi_driver.nim:571-575`) — so caching DC state
  in the driver is safe; nothing else touches that DC.
- `winDrawText` already draws opaque backgrounds via `SetBkMode(OPAQUE)`;
  ExtTextOutW is only a minor cleanup, not a priority.

## Step 0 — Measurement baseline (drift repo)

Add optional frame timing to the main loop in `src/app/app.nim` (around
line 694, `run`), behind `-d:frameStats`: accumulate frame durations and
print avg/max every 60 frames. Use it to record a before/after number while
scrolling a large file. Remove or keep behind the define at the end.

## Step 1 — Driver: brush cache (uirelays, low risk)

In `drivers/winapi_driver.nim`:
- Add `var brushCache: Table[uint32, HBRUSH]` (key = packed COLORREF).
- `winFillRect` looks up the cache; only calls `CreateSolidBrush` on miss.
  Never delete brushes during the frame loop; free them all at shutdown
  (or just let the process exit clean them up — bounded by theme colors).

## Step 2 — Driver: DC-state caching (uirelays, low risk)

In `winDrawText` (`winapi_driver.nim:856`) and `winMeasureText`:
- Track `curFont: HGDIOBJ`, `curTextColor`, `curBkColor`, `curBkMode` in
  driver globals.
- Only call `SelectObject` / `SetTextColor` / `SetBkColor` / `SetBkMode`
  when the value actually changes. Consecutive runs usually share the font
  and often share colors, so this removes 2-4 calls per run.
- Since only this driver uses `gBackDC`, no invalidation hooks are needed.

## Step 3 — Driver: text-extent cache (uirelays, biggest win)

- Add `var extentCache: Table[(int, string), TextExtent]` (key = font id +
  text), capped (e.g. 8192 entries; clear when full — simple and bounded).
- `winMeasureText` checks the cache before `GetTextExtentPoint32W`.
- `winDrawText` uses the same cached measurement for its returned extent
  instead of calling `GetTextExtentPoint32W` unconditionally.
- Same code lines repeat every frame while scrolling, so the hit rate
  should approach 100% after the first frame.

This single step removes ~2 of the 3 measurements per run, including the
kernel round-trip inside the draw call.

## Step 4 — Widget: stop double-measuring (uirelays, low risk) — DONE

In `widgets/synedit.nim`:
- `drawToken` already computes `ext` (line 2103); pass the width into
  `drawSubtoken` (or set a `db` field) so `drawSubtoken` doesn't re-measure
  the identical string (line 2036).
- Wrapping path (`drawToken` lines 2108-2132) measures substrings
  incrementally — leave it; the extent cache from Step 3 makes it cheap.

Implemented: `drawSubtoken` now takes `ext: TextExtent` as a parameter and
no longer calls `measureText`; both call sites pass extents they already
had (non-wrap: the token-level `ext`; wrap: `TextExtent(w: ext2, h: ext.h)`).
Verified with `nim check src/drift.nim` (clean, only pre-existing warnings).

## Step 5 — Optional cleanups (only if Steps 1-4 aren't enough)

- Switch `winDrawText` to `ExtTextOutW` with `ETO_OPAQUE | ETO_CLIPPED`
  (exact bg rect + clipping in one call).
- Cursor/click/probe hit-testing in `drawSubtoken` rebuilds prefix strings
  per char (O(n^2) per run); only runs on the cursor line or during mouse
  interaction. Optimize with per-char widths only if profiling shows it.
- Per-font ASCII char-width array for the monospaced fast path.

## Out of scope (explicitly)

- Token-run merging — already done by `drawTextLine`.
- DirectWrite/Direct2D backend — large effort, revisit only if the GDI
  optimizations above prove insufficient.
- SDL backend — has the same no-cache problem in a different shape
  (`sdl2_driver.nim:89`); switching backends is not a fix.
- Sub-line smooth scrolling — separate feel improvement, tracked in
  `docs/rendering_performance.md` item 2.

## Verification

1. Build drift (`nimble build` or the project's usual build command) and
   confirm it runs.
2. With `-d:frameStats`, scroll a large file (e.g. `src/app/app.nim`,
   ~1800 lines) before and after; compare avg frame time.
3. Visual check: syntax colors, selection, cursor, line numbers, wrapped
   lines, and links (underline path) all render identically.
4. Run the project's existing test suite to catch regressions.

## Expected result

Per run: from ~7 GDI calls + 3 measurements to ~1-2 GDI calls + ~0
measurements (cache hits). Per rect: 0 brush create/destroy. Should take
scroll frame time from janky to comfortably under 16 ms on typical hardware.
