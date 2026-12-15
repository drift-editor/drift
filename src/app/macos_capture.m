#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

typedef CGImageRef (*DriftCreateImageFn)(CGRect, CGWindowListOption,
                                        CGWindowID, CGWindowImageOption);

/* Capture this process's own window, including its title bar and shadow.
 * Screen Recording permission is not needed for a process to capture its own
 * window. CGWindowListCreateImage is called through dlsym because newer SDKs
 * mark the C API unavailable in favour of ScreenCaptureKit. */
int drift_capture_window_png(const char *path, int darkTitlebar) {
  @autoreleasepool {
    if (!path) return 0;
    NSWindow *win = [NSApp keyWindow] ?: [NSApp mainWindow];
    if (!win) {
      for (NSWindow *w in [NSApp windows]) {
        if ([w isVisible]) { win = w; break; }
      }
    }
    if (!win) return 0;
    CGWindowID wid = (CGWindowID)[win windowNumber];
    if (wid == 0) return 0;

    DriftCreateImageFn createImage =
      (DriftCreateImageFn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    if (!createImage) return 0;

    if (darkTitlebar) {
      [win setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
    [win displayIfNeeded];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    CGImageRef img = createImage(CGRectNull, kCGWindowListOptionIncludingWindow,
                                 wid, kCGWindowImageDefault);
    if (!img) return 0;

    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(
      (__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    if (!dest) {
      CGImageRelease(img);
      return 0;
    }
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return ok ? 1 : 0;
  }
}
