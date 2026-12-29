// MyIsland — native Dynamic Island pill + real menu bar status item.
// Two visually distinct modes:
//   normal     : app icon + window/web title, centred glass capsule
//   nowPlaying : artwork + track + prev / play-pause / next transport buttons
// Geometry is derived from measured content every pass: the window is re-centred
// from the screen midpoint and every subview is laid out inside the pill bounds.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <ApplicationServices/ApplicationServices.h>
#import <fcntl.h>
#import "MIMedia.h"
#import "MIGlow.h"

static const CGFloat kPillHeight = 34.0;
static const CGFloat kMediaPillHeight = 60.0;   // two rows: text + transport
static const CGFloat kPillRimInset = 1.0;
static const CGFloat kTextRowHeight = 30.0;
static const CGFloat kButtonSize = 22.0;
static const CGFloat kButtonGap = 10.0;
static const CGFloat kPillMaxWidth = 460.0;
static const CGFloat kPillMinWidth = 96.0;
static const CGFloat kPillHPadding = 16.0;
static NSString *const kAgentLabel = @"com.myisland.app";
static NSString *const kNotifFile = @"~/.config/sketchybar/plugins/island_notif.json";

static void MIApplyContinuousCorner(CALayer *layer, CGFloat radius) {
  if (!layer) return;
  layer.cornerRadius = radius;
  if (@available(macOS 10.15, *)) layer.cornerCurve = kCACornerCurveContinuous;
  layer.masksToBounds = YES;
}

// Apple 连续圆角：有效半径 = min(请求半径, 宽/2, 高/2)。
// 胶囊是请求半径达到短边一半时的特例。普通态和带控制的展开态高度都不够做成
// iPhone 那种近 100pt 的展开卡片，所以两端半径必须是当前高度的一半。
static CGFloat MIAppleCornerRadius(CGFloat requested, CGFloat width, CGFloat height) {
  CGFloat maxR = MIN(width, height) / 2.0;
  if (requested <= 0) return maxR;
  return MIN(requested, maxR);
}

static CGFloat MIPillRadius(CGFloat width, CGFloat height) {
  return MIAppleCornerRadius(height / 2.0, width, height);
}

// 同心圆角：内层半径 = 外层半径 - 内缩，再夹到内层短边一半。
static CGFloat MIInnerCornerRadius(CGFloat outerRadius, CGFloat inset, CGFloat width, CGFloat height) {
  return MIAppleCornerRadius(MAX(0, outerRadius - inset), width, height);
}

@interface MIPillPanel : NSPanel
@end
@implementation MIPillPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

// Non-activating panel: without this the first click is swallowed to activate
// the window instead of reaching the gesture recognizer.
@interface MIPillContentView : NSView
@end
@implementation MIPillContentView
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
@end

@interface MIPillButton : NSButton
@end
@implementation MIPillButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
@end

@interface MIAppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) MIPillPanel *pill;
@property(nonatomic, strong) NSTextField *label;
@property(nonatomic, strong) CAGradientLayer *rim;
@property(nonatomic, strong) NSView *glass;
@property(nonatomic, strong) NSImageView *artView;
@property(nonatomic, strong) NSButton *prevBtn, *playBtn, *nextBtn;
@property(nonatomic, strong) NSMenuItem *loginItem;
@property(nonatomic, strong) NSMenuItem *axItem;
@property(nonatomic, copy) NSString *lastNotifID;
@property(nonatomic, strong) NSTimer *notifTimer;
@property(nonatomic, strong) dispatch_source_t dirWatch;
@property(nonatomic, strong) NSMenu *sharedMenu;
@property(nonatomic, copy) NSString *windowTitle;
@property(nonatomic, strong) MIMedia *media;
@property(nonatomic, strong) MIGlow *glow;
@property(nonatomic, assign) NSSize laidOutSize;
@property(nonatomic, assign) BOOL lastLoggedMedia;
@property(nonatomic, copy) NSString *rimColorKey;
@property(nonatomic, assign) AXObserverRef axObserver;
@property(nonatomic, assign) pid_t observedPID;
- (void)updateWindowTitle;
- (void)observeFrontApp;
- (void)refreshContent;
- (void)applyPillShapeWidth:(CGFloat)width height:(CGFloat)height;
- (void)refreshRimColors;
- (void)updatePlayButton;
@end

static void MIAxCallback(AXObserverRef observer, AXUIElementRef element,
                         CFStringRef notification, void *refcon) {
  (void)observer; (void)element; (void)notification;
  MIAppDelegate *self = (__bridge MIAppDelegate *)refcon;
  dispatch_async(dispatch_get_main_queue(), ^{ [self updateWindowTitle]; });
}

@implementation MIAppDelegate

#pragma mark - Localization

- (BOOL)isChinese {
  return [NSLocale.preferredLanguages.firstObject ?: @"en" hasPrefix:@"zh"];
}
- (NSString *)textZh:(NSString *)zh en:(NSString *)en {
  return [self isChinese] ? zh : en;
}

#pragma mark - Geometry

// Menu bar height = top inset between frame and visibleFrame. Tracks notches,
// display scaling and per-display differences; no hard-coded model numbers.
- (CGFloat)menuBarHeightForScreen:(NSScreen *)screen {
  CGFloat inset = NSMaxY(screen.frame) - NSMaxY(screen.visibleFrame);
  return inset > 1.0 ? inset : 24.0;
}

- (NSAttributedString *)contentWithIcon:(NSImage *)icon title:(NSString *)title {
  NSMutableAttributedString *out = [NSMutableAttributedString new];
  if (icon) {
    NSTextAttachment *attachment = [NSTextAttachment new];
    attachment.image = icon;
    attachment.bounds = NSMakeRect(0, -3.0, 16, 16);
    [out appendAttributedString:[NSAttributedString attributedStringWithAttachment:attachment]];
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:@" "]];
  }
  [out appendAttributedString:[[NSAttributedString alloc]
      initWithString:title
          attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13.0
                                                          weight:NSFontWeightMedium],
                       NSForegroundColorAttributeName : NSColor.whiteColor}]];
  NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
  style.alignment = NSTextAlignmentCenter;
  style.lineBreakMode = NSLineBreakByTruncatingTail;
  [out addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, out.length)];
  return out;
}

// One layout pass for both modes. The window is re-centred from the screen
// midpoint every time, so a longer title can never push the pill off-centre.
// Media mode uses two rows: app icon + title on top, transport centred below.
- (void)layoutPill {
  NSScreen *screen = NSScreen.mainScreen;
  if (!screen) return;
  CGFloat mb = [self menuBarHeightForScreen:screen];
  BOOL media = self.media.mode != MIModeApp && !self.notifTimer;

  NSSize textSize = self.label.attributedStringValue.size;
  CGFloat textW = ceil(textSize.width) + 10.0;   // NSTextField inner insets
  CGFloat textH = ceil(textSize.height);

  CGFloat btnRowW = 3.0 * kButtonSize + 2.0 * kButtonGap;
  CGFloat width = textW + 2.0 * kPillHPadding;
  if (media) width = MAX(width, btnRowW + 2.0 * kPillHPadding + 12.0);
  width = MAX(kPillMinWidth, MIN(kPillMaxWidth, width));
  CGFloat height = media ? kMediaPillHeight : kPillHeight;

  NSRect f = NSMakeRect(0, 0, width, height);
  f.origin.x = round(NSMidX(screen.frame) - width / 2.0);
  f.origin.y = round(NSMaxY(screen.frame) - mb - height / 2.0);
  // Grow and shrink with a short spring; the light follows the same curve.
  BOOL resized = !NSEqualSizes(self.laidOutSize, f.size);
  NSTimeInterval duration = resized && self.laidOutSize.width > 0 && self.glow.animates ? 0.3 : 0;
  self.laidOutSize = f.size;
  if (duration > 0) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
      context.duration = duration;
      context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1.15];
      [(NSWindow *)self.pill.animator setFrame:f display:YES];
    } completionHandler:nil];
  } else {
    [self.pill setFrame:f display:YES animate:NO];
  }

  NSRect bounds = NSMakeRect(0, 0, width, height);
  self.rim.frame = bounds;
  [self applyPillShapeWidth:width height:height];
  [self.glow layoutForPillFrame:f radius:MIPillRadius(width, height) duration:duration];
  [self.glow setState:self.notifTimer ? MIGlowNotification
                      : (!media ? MIGlowApp
                         : (self.media.mode == MIModePlaying ? MIGlowPlaying : MIGlowPaused))];

  CGFloat labelW = MIN(textW, width - 2.0 * kPillHPadding);
  // Only truncate once the label really hits the width cap.
  self.label.cell.truncatesLastVisibleLine = (textW >= kPillMaxWidth - 2.0 * kPillHPadding);
  if (media) {
    self.label.frame = NSMakeRect(round((width - labelW) / 2.0),
                                  height - kTextRowHeight + round((kTextRowHeight - textH) / 2.0),
                                  labelW, textH + 2.0);
  } else {
    self.label.frame = NSMakeRect(round((width - labelW) / 2.0),
                                  round((height - textH) / 2.0) - 1.0,
                                  labelW, textH + 2.0);
  }

  self.artView.hidden = YES;   // artwork stays unavailable while Now Playing is gated
  self.prevBtn.hidden = !media || !self.media.canSkip;
  self.playBtn.hidden = !media || !self.media.canPlayPause;
  self.nextBtn.hidden = !media || !self.media.canSkip;
  if (media) {
    CGFloat btnY = round((height - kTextRowHeight - kButtonSize) / 2.0) + 1.0;
    CGFloat x = round((width - btnRowW) / 2.0);
    self.prevBtn.frame = NSMakeRect(x, btnY, kButtonSize, kButtonSize);
    self.playBtn.frame = NSMakeRect(x + kButtonSize + kButtonGap, btnY, kButtonSize, kButtonSize);
    self.nextBtn.frame = NSMakeRect(x + 2.0 * (kButtonSize + kButtonGap), btnY,
                                    kButtonSize, kButtonSize);
  }

  NSRect actual = self.pill.frame;
  if (media != self.lastLoggedMedia) {
    self.lastLoggedMedia = media;
    MILog(@"[MyIsland] mode=%@ size=%.0fx%.0f centreX=%.0f screenMid=%.0f",
          media ? @"media" : @"normal", actual.size.width, actual.size.height,
          NSMidX(actual), NSMidX(screen.frame));
  }
}

#pragma mark - Content

// Priority: notification > playback session > window (web page) title > app name.
- (void)refreshContent {
  if (self.notifTimer) return;  // a notification is on screen; don't cover it
  NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
  MISession *session = self.media.session;
  if (self.media.mode != MIModeApp) {
    NSRunningApplication *source = self.media.sourceApp;
    NSString *title = session.title.length ? session.title : (source.localizedName ?: @"Playing");
    if (session.title.length && session.artist.length)
      title = [NSString stringWithFormat:@"%@ • %@", session.title, session.artist];
    self.label.attributedStringValue =
        [self contentWithIcon:source.icon title:[@"🎵 " stringByAppendingString:title]];
  } else if (self.windowTitle.length) {
    self.label.attributedStringValue = [self contentWithIcon:front.icon title:self.windowTitle];
  } else {
    self.label.attributedStringValue =
        [self contentWithIcon:front.icon title:front.localizedName ?: @"MyIsland"];
  }
  [self updatePlayButton];
  [self refreshRimColors];
  [self layoutPill];
}

- (void)applyPillShapeWidth:(CGFloat)width height:(CGFloat)height {
  CGFloat radius = MIPillRadius(width, height);
  MIApplyContinuousCorner(self.pill.contentView.layer, radius);
  MIApplyContinuousCorner(self.rim, radius);
  NSRect glass = NSInsetRect(NSMakeRect(0, 0, width, height), kPillRimInset, kPillRimInset);
  self.glass.frame = glass;
  CGFloat inner = MIInnerCornerRadius(radius, kPillRimInset, glass.size.width, glass.size.height);
  if (@available(macOS 26.0, *)) {
    if ([self.glass isKindOfClass:NSGlassEffectView.class]) {
      ((NSGlassEffectView *)self.glass).cornerRadius = inner;
      return;
    }
  }
  MIApplyContinuousCorner(self.glass.layer, inner);
}

static CGFloat MIHueDistance(CGFloat a, CGFloat b) {
  CGFloat d = fabs(a - b);
  return MIN(d, 1.0 - d);
}

static CGFloat MIWrapHue(CGFloat hue) {
  hue = fmod(hue, 1.0);
  return hue < 0 ? hue + 1.0 : hue;
}

// Light that sits on glass: bright, but not poster-paint saturated.
static NSColor *MIGlowSwatch(CGFloat hue, CGFloat saturation, CGFloat brightness) {
  return [NSColor colorWithHue:MIWrapHue(hue)
                    saturation:MIN(0.70, MAX(0.38, saturation))
                    brightness:MIN(1.0, MAX(0.92, brightness))
                         alpha:1];
}

static NSColor *MIBlendHue(NSColor *from, NSColor *to, CGFloat t) {
  NSColor *a = [from colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: from;
  NSColor *b = [to colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: to;
  CGFloat h1 = 0, s1 = 0, v1 = 0, a1 = 0, h2 = 0, s2 = 0, v2 = 0, a2 = 0;
  [a getHue:&h1 saturation:&s1 brightness:&v1 alpha:&a1];
  [b getHue:&h2 saturation:&s2 brightness:&v2 alpha:&a2];
  CGFloat dh = h2 - h1;
  if (dh > 0.5) dh -= 1;
  if (dh < -0.5) dh += 1;
  // Smoothstep keeps the turn into the next colour from looking like a corner.
  CGFloat f = t * t * (3 - 2 * t);
  return MIGlowSwatch(h1 + dh * f, s1 + (s2 - s1) * f, v1 + (v2 - v1) * f);
}

// A closed ring of key colours, filled in so neighbouring stops stay close.
static NSArray *MIClosedGradient(NSArray<NSColor *> *keys) {
  if (keys.count < 2) return keys;
  NSMutableArray *stops = [NSMutableArray array];
  NSInteger steps = 3;
  for (NSUInteger i = 0; i < keys.count; i++) {
    NSColor *from = keys[i];
    NSColor *to = keys[(i + 1) % keys.count];
    for (NSInteger s = 0; s < steps; s++) {
      [stops addObject:(id)MIBlendHue(from, to, (CGFloat)s / steps).CGColor];
    }
  }
  [stops addObject:stops.firstObject];
  return stops;
}

// Soft iridescence: blue, violet, rose, warm light, then back.
// The path turns around instead of crossing green, so the ring never goes muddy.
// Rotated so the first colour sits near the icon's strongest hue.
static NSArray<NSColor *> *MIIridescentKeys(CGFloat anchor) {
  CGFloat hues[] = { 0.58, 0.66, 0.75, 0.91, 0.05, 0.91, 0.75, 0.66 };
  NSInteger best = 0;
  CGFloat bestDist = 1;
  for (NSInteger i = 0; i < 8; i++) {
    CGFloat d = MIHueDistance(hues[i], anchor);
    if (d < bestDist) { bestDist = d; best = i; }
  }
  NSMutableArray *keys = [NSMutableArray array];
  for (NSInteger n = 0; n < 8; n++) {
    CGFloat hue = hues[(best + n) % 8];
    [keys addObject:MIGlowSwatch(hue, 0.50, 0.98)];
  }
  return keys;
}

- (NSArray *)adaptiveRimColorsFromImage:(NSImage *)image {
  if (!image) return nil;
  // 48px keeps a small accent that 20px used to crush into black.
  const NSInteger side = 48;
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                               pixelsWide:side
                                                               pixelsHigh:side
                                                            bitsPerSample:8
                                                          samplesPerPixel:4
                                                                 hasAlpha:YES
                                                                 isPlanar:NO
                                                           colorSpaceName:NSCalibratedRGBColorSpace
                                                              bytesPerRow:0
                                                             bitsPerPixel:0];
  NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = ctx;
  [image drawInRect:NSMakeRect(0, 0, side, side)
           fromRect:NSZeroRect
          operation:NSCompositingOperationCopy
           fraction:1.0];
  [NSGraphicsContext restoreGraphicsState];

  CGFloat weight[12] = { 0 };
  CGFloat hueSum[12] = { 0 };
  CGFloat total = 0;
  for (NSInteger y = 0; y < side; y++) {
    for (NSInteger x = 0; x < side; x++) {
      NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.genericRGBColorSpace];
      if (!c || c.alphaComponent < 0.4) continue;
      CGFloat h = 0, s = 0, b = 0, a = 0;
      [c getHue:&h saturation:&s brightness:&b alpha:&a];
      if (b < 0.18 || s < 0.16) continue;
      NSInteger i = MIN(11, (NSInteger)(h * 12.0));
      CGFloat w = s * b;
      weight[i] += w;
      hueSum[i] += h * w;
      total += w;
    }
  }

  // Merge neighbouring hue bins into clusters, strongest first.
  NSInteger clusterBin[12];
  CGFloat clusterHue[12];
  CGFloat clusterWeight[12];
  NSInteger clusters = 0;
  for (NSInteger i = 0; i < 12; i++) {
    if (weight[i] < total * 0.08 || weight[i] < 1.2) continue;
    CGFloat hue = hueSum[i] / weight[i];
    NSInteger found = -1;
    for (NSInteger c = 0; c < clusters; c++) {
      if (MIHueDistance(clusterHue[c], hue) < 0.09) { found = c; break; }
    }
    if (found < 0) {
      clusterBin[clusters] = i;
      clusterHue[clusters] = hue;
      clusterWeight[clusters] = weight[i];
      clusters++;
    } else {
      clusterWeight[found] += weight[i];
      if (weight[i] > weight[clusterBin[found]]) {
        clusterBin[found] = i;
        clusterHue[found] = hue;
      }
    }
  }
  for (NSInteger i = 0; i < clusters; i++) {
    for (NSInteger j = i + 1; j < clusters; j++) {
      if (clusterWeight[j] > clusterWeight[i]) {
        CGFloat tw = clusterWeight[i]; clusterWeight[i] = clusterWeight[j]; clusterWeight[j] = tw;
        CGFloat th = clusterHue[i]; clusterHue[i] = clusterHue[j]; clusterHue[j] = th;
      }
    }
  }

  NSArray<NSColor *> *keys = nil;
  if (clusters == 0) {
    // Black, white, or grey icon: the soft spectrum, started from the icon's
    // own light and dark layout so two colourless apps do not match.
    CGFloat seed = 0;
    NSInteger seen = 0;
    for (NSInteger y = 0; y < side; y += 3) {
      for (NSInteger x = 0; x < side; x += 3) {
        NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.genericRGBColorSpace];
        if (!c || c.alphaComponent < 0.4) continue;
        seed += (c.redComponent * 0.3 + c.greenComponent * 0.5 + c.blueComponent * 0.2) * (x + 1);
        seen++;
      }
    }
    keys = MIIridescentKeys(seen ? fmod(seed / seen, 1.0) : 0.62);
  } else if (clusters == 1 || (clusters == 2 && MIHueDistance(clusterHue[0], clusterHue[1]) < 0.14)) {
    // One family: walk neighbouring hues so the ring stays in the same colour domain.
    CGFloat h = clusterHue[0];
    keys = @[
      MIGlowSwatch(h - 0.07, 0.50, 0.98),
      MIGlowSwatch(h - 0.02, 0.46, 1.00),
      MIGlowSwatch(h + 0.04, 0.52, 0.98),
      MIGlowSwatch(h + 0.08, 0.48, 0.96),
    ];
  } else if (clusters == 2) {
    // Two colours far enough apart: hold each on one side and bridge them softly.
    CGFloat h1 = clusterHue[0], h2 = clusterHue[1];
    CGFloat dh = h2 - h1;
    if (dh > 0.5) dh -= 1;
    if (dh < -0.5) dh += 1;
    CGFloat bridge = h1 + dh * 0.5;
    keys = @[
      MIGlowSwatch(h1, 0.54, 0.98),
      MIGlowSwatch(bridge, 0.40, 1.00),
      MIGlowSwatch(h2, 0.52, 0.98),
      MIGlowSwatch(bridge + 0.5, 0.38, 0.98),
    ];
  } else {
    // Many unrelated hues, like a browser icon: a designed iridescent set,
    // turned toward the strongest colour instead of stitching the raw swatches.
    keys = MIIridescentKeys(clusterHue[0]);
  }
  return MIClosedGradient(keys);
}

- (void)refreshRimColors {
  NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
  BOOL media = self.media.mode != MIModeApp;
  NSRunningApplication *source = media ? self.media.sourceApp : front;
  NSImage *image = (media ? self.media.artwork : nil) ?: source.icon;
  NSString *key = [NSString stringWithFormat:@"%d|%@|%@", media, source.bundleIdentifier,
                   media ? self.media.session.artworkPath : nil];
  if ([key isEqualToString:self.rimColorKey]) return;
  self.rimColorKey = key;
  NSArray *colors = [self adaptiveRimColorsFromImage:image];
  if (colors.count) self.rim.colors = colors;
  NSMutableArray<NSColor *> *palette = [NSMutableArray array];
  for (id cg in colors) [palette addObject:[NSColor colorWithCGColor:(__bridge CGColorRef)cg]];
  [self.glow setColors:palette.count ? palette : nil];
}

- (void)updateWindowTitle {
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  NSString *title = [self focusedWindowTitleForApp:app];
  if ([title isEqualToString:app.localizedName]) title = nil;  // no extra info
  if (![title isEqualToString:self.windowTitle]) MILog(@"[MyIsland] windowTitle=%@", title);
  self.windowTitle = title;
  [self refreshContent];
}

- (void)updateFrontApp:(NSNotification *)note {
  (void)note;
  [self observeFrontApp];
  [self updateWindowTitle];
}

#pragma mark - Accessibility (window / web page titles)

- (NSString *)focusedWindowTitleForApp:(NSRunningApplication *)app {
  if (!app || !AXIsProcessTrusted()) return nil;
  AXUIElementRef appEl = AXUIElementCreateApplication(app.processIdentifier);
  if (!appEl) return nil;
  // Chromium builds its accessibility tree only after this request.
  NSString *bid = app.bundleIdentifier ?: @"";
  if ([bid hasPrefix:@"com.google.Chrome"] || [bid hasPrefix:@"com.microsoft.edgemac"] ||
      [bid hasPrefix:@"com.brave.Browser"] || [bid isEqualToString:@"company.thebrowser.Browser"]) {
    AXUIElementSetAttributeValue(appEl, CFSTR("AXManualAccessibility"), kCFBooleanTrue);
  }
  CFTypeRef win = NULL;
  NSString *result = nil;
  if (AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute, &win) == kAXErrorSuccess && win) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue((AXUIElementRef)win, kAXTitleAttribute, &value) == kAXErrorSuccess && value) {
      result = [(__bridge NSString *)value copy];
    }
    if (value) CFRelease(value);
    CFRelease(win);
  }
  CFRelease(appEl);
  return result;
}

- (void)observeFrontApp {
  // Never prompt from here: this runs on every front-app change, and an
  // ad-hoc re-signed binary is treated as a new app by TCC, so prompting
  // repeatedly spams the user. The menu has an explicit grant entry instead.
  if (!AXIsProcessTrusted()) return;
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (!app || app.processIdentifier == self.observedPID) return;

  if (self.axObserver) {
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(self.axObserver), kCFRunLoopDefaultMode);
    CFRelease(self.axObserver);
    self.axObserver = NULL;
  }
  self.observedPID = app.processIdentifier;

  AXObserverRef observer = NULL;
  if (AXObserverCreate(app.processIdentifier, MIAxCallback, &observer) != kAXErrorSuccess) return;
  AXUIElementRef appEl = AXUIElementCreateApplication(app.processIdentifier);
  AXObserverAddNotification(observer, appEl, kAXFocusedWindowChangedNotification, (__bridge void *)self);
  AXObserverAddNotification(observer, appEl, kAXTitleChangedNotification, (__bridge void *)self);
  CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopDefaultMode);
  CFRelease(appEl);
  self.axObserver = observer;
}

#pragma mark - Transport

- (void)transportPrev:(id)sender { (void)sender; [self.media previous]; }
- (void)transportNext:(id)sender { (void)sender; [self.media next]; }

- (void)updatePlayButton {
  BOOL playing = self.media.mode == MIModePlaying;
  NSImage *img = [NSImage imageWithSystemSymbolName:playing ? @"pause.fill" : @"play.fill"
                          accessibilityDescription:nil];
  self.playBtn.image = [img imageWithSymbolConfiguration:
      [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold]];
  self.playBtn.toolTip = playing ? [self textZh:@"暂停" en:@"Pause"] : [self textZh:@"播放" en:@"Play"];
}

- (void)transportPlayPause:(id)sender {
  (void)sender;
  [self.media playPause];
}

#pragma mark - Notifications (state file written by plugins/notifier.sh)

- (void)showLatestNotification {
  NSData *data = [NSData dataWithContentsOfFile:[kNotifFile stringByExpandingTildeInPath]];
  if (!data) return;
  NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  NSString *recID = [obj[@"id"] description];
  NSString *title = obj[@"title"];
  if (!recID.length || !title.length || [recID isEqualToString:self.lastNotifID]) return;
  self.lastNotifID = recID;

  MILog(@"[MyIsland] notification %@", title);
  [self.notifTimer invalidate];
  self.label.attributedStringValue = [self contentWithIcon:nil title:[@"🔔 " stringByAppendingString:title]];
  [self layoutPill];

  __weak typeof(self) weakSelf = self;
  self.notifTimer = [NSTimer scheduledTimerWithTimeInterval:6.0 repeats:NO block:^(NSTimer *t) {
    (void)t;
    weakSelf.notifTimer = nil;
    [weakSelf refreshContent];
  }];
}

- (void)startNotificationWatch {
  NSString *dir = [[kNotifFile stringByExpandingTildeInPath] stringByDeletingLastPathComponent];
  int fd = open(dir.fileSystemRepresentation, O_EVTONLY);
  if (fd < 0) return;
  // Watch the directory, not the file: the notifier replaces it atomically.
  self.dirWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, DISPATCH_VNODE_WRITE,
                                         dispatch_get_main_queue());
  __weak typeof(self) weakSelf = self;
  dispatch_source_set_event_handler(self.dirWatch, ^{
    [weakSelf showLatestNotification];
  });
  dispatch_resume(self.dirWatch);
}

#pragma mark - Launch at Login (SMAppService — same switch as System Settings)

- (BOOL)launchAtLoginEnabled {
  if (@available(macOS 13.0, *)) {
    return SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
  }
  return NO;
}

- (void)toggleLaunchAtLogin:(id)sender {
  (void)sender;
  if (@available(macOS 13.0, *)) {
    NSError *error = nil;
    BOOL ok;
    if (SMAppService.mainAppService.status == SMAppServiceStatusEnabled) {
      ok = [SMAppService.mainAppService unregisterAndReturnError:&error];
    } else {
      ok = [SMAppService.mainAppService registerAndReturnError:&error];
    }
    MILog(@"[MyIsland] toggle login item: ok=%d error=%@ status=%ld", ok, error,
          (long)SMAppService.mainAppService.status);
  }
  [self refreshLoginState];
}

- (void)refreshLoginState {
  self.loginItem.state = [self launchAtLoginEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
}

// The old LaunchAgent duplicates what BTM does and would start the app twice.
// Only disable + delete the plist: bootout would kill this running process.
- (void)removeLegacyLaunchAgent {
  NSString *plist = [NSString stringWithFormat:@"%@/Library/LaunchAgents/%@.plist",
                                               NSHomeDirectory(), kAgentLabel];
  if (![NSFileManager.defaultManager fileExistsAtPath:plist]) return;
  NSTask *task = [NSTask new];
  task.launchPath = @"/bin/launchctl";
  task.arguments = @[ @"disable", [NSString stringWithFormat:@"gui/%d/%@", getuid(), kAgentLabel] ];
  @try { [task launch]; } @catch (NSException *e) { (void)e; }
  [NSFileManager.defaultManager removeItemAtPath:plist error:nil];
  MILog(@"[MyIsland] removed legacy LaunchAgent");
}

#pragma mark - Menu

- (NSMenu *)islandMenu {
  NSMenu *menu = [NSMenu new];
  self.loginItem = [[NSMenuItem alloc]
      initWithTitle:[self textZh:@"开机启动" en:@"Launch at Login"]
             action:@selector(toggleLaunchAtLogin:)
      keyEquivalent:@""];
  self.loginItem.target = self;
  [menu addItem:self.loginItem];

  NSMenuItem *ax = [[NSMenuItem alloc]
      initWithTitle:[self textZh:@"授权辅助功能…" en:@"Grant Accessibility…"]
             action:@selector(openAccessibilitySettings:)
      keyEquivalent:@""];
  ax.target = self;
  self.axItem = ax;
  [menu addItem:ax];

  [menu addItem:[NSMenuItem separatorItem]];

  NSMenuItem *quit = [[NSMenuItem alloc]
      initWithTitle:[self textZh:@"退出 MyIsland" en:@"Quit MyIsland"]
             action:@selector(quitMyIsland:)
      keyEquivalent:@""];
  quit.target = self;
  [menu addItem:quit];
  [self refreshLoginState];
  return menu;
}

- (void)menuWillOpen:(NSMenu *)menu {
  (void)menu;
  // Reflect the real state each time the menu opens; the checkbox is not a
  // one-shot action, it shows whether the grant is currently active.
  self.axItem.state = AXIsProcessTrusted() ? NSControlStateValueOn : NSControlStateValueOff;
  [self refreshLoginState];
}

- (void)openAccessibilitySettings:(id)sender {
  (void)sender;
  // Prompt once, on explicit user action. Without this call the app never
  // registers in the Accessibility list, so the checkbox had nothing to toggle.
  NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES };
  AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
  [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
      @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

- (void)quitMyIsland:(id)sender {
  (void)sender;
  [NSApp terminate:nil];
}

#pragma mark - Menu bar icon: the real product logo from the release bundle

- (NSImage *)menuBarIcon {
  NSImage *src = [NSImage imageNamed:@"myisland-icon"];
  if (!src) {
    NSString *path = [NSBundle.mainBundle pathForResource:@"myisland-icon" ofType:@"png"];
    if (path) src = [[NSImage alloc] initWithContentsOfFile:path];
  }
  if (!src) return nil;

  // The source PNG ships with a white margin around the rounded square.
  // Crop to the artwork and clip to its rounded shape: no white edges in the bar.
  // 源图已裁掉白边，直接整幅绘制。
  NSRect crop = NSMakeRect(0, 0, src.size.width, src.size.height);
  NSImage *icon = [NSImage imageWithSize:NSMakeSize(18, 18)
                                 flipped:NO
                          drawingHandler:^BOOL(NSRect dst) {
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:dst xRadius:4.5 yRadius:4.5];
    [clip addClip];
    [src drawInRect:dst fromRect:crop operation:NSCompositingOperationSourceOver fraction:1.0];
    return YES;
  }];
  icon.template = NO;
  return icon;
}

- (void)buildStatusItem {
  self.statusItem =
      [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
  NSImage *icon = [self menuBarIcon];
  if (icon) {
    self.statusItem.button.image = icon;
    self.statusItem.button.imagePosition = NSImageOnly;
  } else {
    self.statusItem.button.title = @"MyIsland";
  }
  self.statusItem.button.toolTip = @"MyIsland";
  self.statusItem.menu = self.sharedMenu;
}

#pragma mark - Pill

- (NSButton *)transportButton:(NSString *)symbol action:(SEL)action {
  MIPillButton *button = [MIPillButton new];
  button.bordered = NO;
  button.bezelStyle = NSBezelStyleRegularSquare;
  NSImage *img = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  button.image = [img imageWithSymbolConfiguration:
      [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightSemibold]];
  button.contentTintColor = NSColor.whiteColor;
  button.target = self;
  button.action = action;
  button.hidden = YES;
  return button;
}

- (void)buildPill {
  self.pill = [[MIPillPanel alloc]
      initWithContentRect:NSMakeRect(0, 0, kPillMinWidth, kPillHeight)
                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                  backing:NSBackingStoreBuffered
                    defer:NO];
  self.pill.opaque = NO;
  self.pill.backgroundColor = NSColor.clearColor;
  self.pill.hasShadow = NO;
  self.pill.level = NSStatusWindowLevel + 1;
  self.pill.ignoresMouseEvents = NO;
  self.pill.hidesOnDeactivate = NO;
  self.pill.collectionBehavior =
      NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
      NSWindowCollectionBehaviorFullScreenAuxiliary;
  self.pill.menu = self.sharedMenu;

  MIPillContentView *content =
      [[MIPillContentView alloc] initWithFrame:NSMakeRect(0, 0, kPillMinWidth, kPillHeight)];
  self.pill.contentView = content;
  content.wantsLayer = YES;
  MIApplyContinuousCorner(content.layer, kPillHeight / 2.0);

  self.rim = [CAGradientLayer layer];
  self.rim.colors = @[
    (id)[NSColor colorWithRed:0.35 green:0.62 blue:1.00 alpha:0.85].CGColor,
    (id)[NSColor colorWithRed:0.72 green:0.45 blue:1.00 alpha:0.85].CGColor,
    (id)[NSColor colorWithRed:1.00 green:0.45 blue:0.70 alpha:0.85].CGColor,
    (id)[NSColor colorWithRed:0.35 green:0.90 blue:0.75 alpha:0.85].CGColor
  ];
  self.rim.startPoint = CGPointMake(0, 0);
  self.rim.endPoint = CGPointMake(1, 1);
  self.rim.hidden = YES;  // replaced by the rim light in MIGlow
  [content.layer addSublayer:self.rim];

  // Liquid Glass on macOS 26+, behind-window blur before that, a solid fill when
  // the user asks for reduced transparency.
  NSView *host = content;
  NSRect glassFrame = NSInsetRect(content.bounds, 1.0, 1.0);
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency) {
    NSView *solid = [[NSView alloc] initWithFrame:glassFrame];
    solid.wantsLayer = YES;
    solid.layer.backgroundColor = [NSColor colorWithWhite:0.08 alpha:1].CGColor;
    self.glass = solid;
  } else if (@available(macOS 26.0, *)) {
    NSGlassEffectView *liquid = [[NSGlassEffectView alloc] initWithFrame:glassFrame];
    liquid.style = NSGlassEffectViewStyleRegular;
    liquid.cornerRadius = (kPillHeight - 2.0) / 2.0;
    liquid.tintColor = [NSColor colorWithWhite:0 alpha:0.25];
    MIPillContentView *inner =
        [[MIPillContentView alloc] initWithFrame:NSMakeRect(0, 0, glassFrame.size.width, glassFrame.size.height)];
    inner.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    liquid.contentView = inner;
    self.glass = liquid;
    host = inner;  // glass only guarantees z-order for its content view
  } else {
    NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:glassFrame];
    blur.material = NSVisualEffectMaterialHUDWindow;
    blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    blur.state = NSVisualEffectStateActive;
    blur.wantsLayer = YES;
    MIApplyContinuousCorner(blur.layer, (kPillHeight - 2.0) / 2.0);
    self.glass = blur;
  }
  [content addSubview:self.glass];

  self.label = [NSTextField labelWithString:@""];
  self.label.maximumNumberOfLines = 1;
  self.label.cell.usesSingleLineMode = YES;
  [host addSubview:self.label];

  self.artView = [NSImageView new];
  self.artView.hidden = YES;
  [host addSubview:self.artView];

  self.prevBtn = [self transportButton:@"backward.fill" action:@selector(transportPrev:)];
  self.playBtn = [self transportButton:@"pause.fill" action:@selector(transportPlayPause:)];
  self.nextBtn = [self transportButton:@"forward.fill" action:@selector(transportNext:)];
  self.prevBtn.toolTip = [self textZh:@"上一首" en:@"Previous"];
  self.nextBtn.toolTip = [self textZh:@"下一首" en:@"Next"];
  [host addSubview:self.prevBtn];
  [host addSubview:self.playBtn];
  [host addSubview:self.nextBtn];

  [self.pill orderFrontRegardless];
  self.glow = [[MIGlow alloc] initWithPill:self.pill];
}

#pragma mark - Launch

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  (void)note;
  self.sharedMenu = [self islandMenu];
  self.sharedMenu.delegate = self;
  [self buildPill];
  [self buildStatusItem];
  [self updateFrontApp:nil];
  [self startNotificationWatch];
  self.media = [MIMedia new];
  __weak typeof(self) weakSelf = self;
  self.media.onChange = ^{ [weakSelf refreshContent]; };
  [self.media start];
  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserver:self
         selector:@selector(updateFrontApp:)
             name:NSWorkspaceDidActivateApplicationNotification
           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(layoutPill)
                                             name:NSApplicationDidChangeScreenParametersNotification
                                           object:nil];
  [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self.media
                                                     selector:@selector(refresh)
                                                         name:NSWorkspaceDidWakeNotification
                                                       object:nil];
}

@end

int main(int argc, const char *argv[]) {
  (void)argc;
  (void)argv;
  @autoreleasepool {
    NSApplication *app = NSApplication.sharedApplication;
    MIAppDelegate *delegate = [MIAppDelegate new];
    app.delegate = delegate;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [app run];
  }
  return 0;
}
