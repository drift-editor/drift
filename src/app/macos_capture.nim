## Save a PNG of the running Drift window (macOS only).

when defined(macosx):
  {.compile("macos_capture.m", "-fobjc-arc").}
  proc driftCaptureWindowPng(path: cstring; darkTitlebar: cint): cint
    {.importc: "drift_capture_window_png", cdecl.}

  proc captureWindowPng*(path: string; darkTitlebar = false): bool =
    driftCaptureWindowPng(path.cstring, darkTitlebar.cint) != 0
else:
  proc captureWindowPng*(path: string; darkTitlebar = false): bool =
    ## Window capture is currently implemented for the macOS Cocoa backend.
    false
