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
#import <dlfcn.h>
#import <fcntl.h>

static const CGFloat kPillHeight = 34.0;
static const CGFloat kPillMaxWidth = 460.0;
static const CGFloat kPillMinWidth = 96.0;
static const CGFloat kPillHPadding = 16.0;
static NSString *const kAgentLabel = @"com.myisland.app";
static NSString *const kNotifFile = @"~/.config/sketchybar/plugins/island_notif.json";

static void MILog(NSString *fmt, ...) {
  va_list ap; va_start(ap, fmt);
  NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  NSLog(@"%@", msg);
  NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
  NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
  NSString *path = @"/tmp/myisland-app.log";
  NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
  if (!fh) { [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
             fh = [NSFileHandle fileHandleForWritingAtPath:path]; }
  [fh seekToEndOfFile];
  [fh writeData:data];
  [fh closeFile];
}

@interface MIPillPanel : NSPanel
@end
@implementation MIPillPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface MIAppDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) MIPillPanel *pill;
@property(nonatomic, strong) NSTextField *label;
@property(nonatomic, strong) CAGradientLayer *rim;
@property(nonatomic, strong) NSVisualEffectView *glass;
@property(nonatomic, strong) NSImageView *artView;
@property(nonatomic, strong) NSButton *prevBtn, *playBtn, *nextBtn;
@property(nonatomic, strong) NSMenuItem *loginItem;
@property(nonatomic, strong) NSMenuItem *mediaItem;
@property(nonatomic, copy) NSString *lastNotifID;
@property(nonatomic, strong) NSTimer *notifTimer;
@property(nonatomic, strong) dispatch_source_t dirWatch;
@property(nonatomic, strong) NSMenu *sharedMenu;
@property(nonatomic, copy) NSString *windowTitle;
@property(nonatomic, copy) NSString *nowPlayingText;
@property(nonatomic, strong) NSImage *nowPlayingArtwork;
@property(nonatomic, assign) BOOL nowPlayingActive;
@property(nonatomic, assign) BOOL nowPlayingPaused;
@property(nonatomic, assign) BOOL forceControls;
@property(nonatomic, assign) AXObserverRef axObserver;
@property(nonatomic, assign) pid_t observedPID;
@property(nonatomic, assign) void *mrHandle;
@property(nonatomic, assign) void *mrGetInfo;
@property(nonatomic, assign) void *mrSendCommand;
- (void)updateWindowTitle;
- (void)observeFrontApp;
- (void)refreshContent;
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

// One layout pass for both modes. Window is re-centred from the screen midpoint
// on every change, so a longer string can never leave the pill off-centre.
- (void)layoutPill {
  NSScreen *screen = NSScreen.mainScreen;
  if (!screen) return;
  CGFloat mb = [self menuBarHeightForScreen:screen];
  BOOL media = (self.forceControls || (self.nowPlayingActive && self.nowPlayingText.length > 0)) && !self.notifTimer;

  NSSize textSize = self.label.attributedStringValue.size;
  // +10: NSTextField keeps inner text-container insets; measuring the string
  // alone makes the field narrower than its content and truncates the tail.
  CGFloat textW = ceil(textSize.width) + 10.0;
  CGFloat textH = ceil(textSize.height);
  CGFloat side = 24.0;             // artwork / button slot
  CGFloat gap = 6.0;
  CGFloat width = textW + 2.0 * kPillHPadding;
  if (media) width += side + gap + 3.0 * side + 2.0 * gap + 8.0;
  width = MAX(kPillMinWidth, MIN(kPillMaxWidth, width));

  NSRect f = NSMakeRect(0, 0, width, kPillHeight);
  f.origin.x = round(NSMidX(screen.frame) - width / 2.0);
  f.origin.y = round(NSMaxY(screen.frame) - mb - kPillHeight / 2.0);
  [self.pill setFrame:f display:YES animate:NO];

  NSRect bounds = self.pill.contentView.bounds;
  self.rim.frame = bounds;
  self.rim.cornerRadius = kPillHeight / 2.0;

  // Label: explicit frame, vertically and horizontally centred inside its slot.
  CGFloat labelX, labelW;
  if (media) {
    labelX = kPillHPadding + side + gap;
    labelW = MIN(textW, width - labelX - (3.0 * side + 2.0 * gap + kPillHPadding));
  } else {
    labelW = MIN(textW, width - 2.0 * kPillHPadding);
    labelX = round((width - labelW) / 2.0);
  }
  // Only truncate when we really hit the width cap, never on short labels.
  self.label.cell.truncatesLastVisibleLine = (textW >= kPillMaxWidth - 2.0 * kPillHPadding);
  self.label.frame = NSMakeRect(labelX, round((kPillHeight - textH) / 2.0) - 1.0, labelW, textH + 2.0);

  self.artView.hidden = !media;
  self.prevBtn.hidden = !media;
  self.playBtn.hidden = !media;
  self.nextBtn.hidden = !media;
  if (media) {
    CGFloat btnY = round((kPillHeight - side) / 2.0);
    self.artView.frame = NSMakeRect(kPillHPadding, btnY, side, side);
    CGFloat bx = width - kPillHPadding - side;
    self.nextBtn.frame = NSMakeRect(bx, btnY, side, side);
    self.playBtn.frame = NSMakeRect(bx - side - gap, btnY, side, side);
    self.prevBtn.frame = NSMakeRect(bx - 2.0 * (side + gap), btnY, side, side);
  }

  NSRect actual = self.pill.frame;
  MILog(@"[MyIsland] mode=%@ screen=%.0fx%.0f scale=%.0f menuBar=%.0f width=%.0f centreX=%.0f screenMid=%.0f centreY=%.0f menuBarBottom=%.0f",
        media ? @"media" : @"normal", screen.frame.size.width, screen.frame.size.height,
        screen.backingScaleFactor, mb, actual.size.width,
        NSMidX(actual), NSMidX(screen.frame), NSMidY(actual), NSMaxY(screen.frame) - mb);
}

#pragma mark - Content

// Priority: notification > Now Playing > focused window (web page) title > app name.
- (void)refreshContent {
  if (self.notifTimer) return;  // a notification is on screen; don't cover it
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (self.nowPlayingActive && self.nowPlayingText.length) {
    self.label.attributedStringValue = [self contentWithIcon:nil title:self.nowPlayingText];
  } else if (self.windowTitle.length) {
    self.label.attributedStringValue = [self contentWithIcon:app.icon title:self.windowTitle];
  } else {
    self.label.attributedStringValue =
        [self contentWithIcon:app.icon title:app.localizedName ?: @"MyIsland"];
  }
  [self layoutPill];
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

#pragma mark - Now Playing (MediaRemote)

- (void)startNowPlaying {
  self.mrHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
  if (!self.mrHandle) { MILog(@"[MyIsland] MediaRemote unavailable"); return; }
  self.mrGetInfo = dlsym(self.mrHandle, "MRMediaRemoteGetNowPlayingInfo");
  self.mrSendCommand = dlsym(self.mrHandle, "MRMediaRemoteSendCommand");
  void (*reg)(dispatch_queue_t) = dlsym(self.mrHandle, "MRMediaRemoteRegisterForNowPlayingNotifications");
  if (!self.mrGetInfo || !reg) { MILog(@"[MyIsland] MediaRemote symbols missing"); return; }
  reg(dispatch_get_main_queue());
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(fetchNowPlaying)
                                             name:@"kMRMediaRemoteNowPlayingInfoDidChangeNotification"
                                           object:nil];
  [self fetchNowPlaying];
}

- (void)fetchNowPlaying {
  if (!self.mrGetInfo) return;
  void (*getInfo)(dispatch_queue_t, void (^)(CFDictionaryRef)) = self.mrGetInfo;
  getInfo(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
    NSDictionary *dict = (__bridge NSDictionary *)info;
    NSString *title = dict[@"kMRMediaRemoteNowPlayingInfoTitle"];
    NSString *artist = dict[@"kMRMediaRemoteNowPlayingInfoArtist"];
    double rate = [dict[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
    self.nowPlayingActive = title.length > 0;
    self.nowPlayingPaused = rate <= 0.01;
    self.nowPlayingText = (artist.length && title.length)
        ? [NSString stringWithFormat:@"%@ — %@", artist, title]
        : title;
    NSData *art = dict[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    self.nowPlayingArtwork = art.length ? [[NSImage alloc] initWithData:art] : nil;
    self.artView.image = self.nowPlayingArtwork;
    [self updatePlayButton];
    MILog(@"[MyIsland] nowPlaying active=%d rate=%.2f art=%d %@ — %@",
          self.nowPlayingActive, rate, (int)art.length, artist, title);
    [self refreshContent];
  });
}

// Hardware media keys need no MediaRemote read entitlement and drive whatever
// is currently playing (including YouTube in Chrome).
// 16 = play/pause, 17 = next, 18 = previous (IOKit HID usage ids).
static void MIPostMediaKey(int key, BOOL down) {
  NSEvent *event = [NSEvent otherEventWithType:NSEventTypeSystemDefined
                                      location:NSZeroPoint
                                 modifierFlags:0
                                     timestamp:0
                                  windowNumber:0
                                       context:nil
                                       subtype:8
                                         data1:(key << 16) | ((down ? 0xA : 0xB) << 8)
                                         data2:-1];
  CGEventPost(kCGHIDEventTap, event.CGEvent);
}

- (void)sendMediaCommand:(int)command {
  int key = (command == 2) ? 16 : (command == 4) ? 17 : 18;
  MIPostMediaKey(key, YES);
  MIPostMediaKey(key, NO);
  MILog(@"[MyIsland] media key %d posted", key);
}

- (void)transportPrev:(id)sender { (void)sender; [self sendMediaCommand:5]; }          // kMRPreviousTrack
- (void)transportPlayPause:(id)sender { (void)sender; [self sendMediaCommand:2]; }     // kMRTogglePlayPause
- (void)transportNext:(id)sender { (void)sender; [self sendMediaCommand:4]; }          // kMRNextTrack

- (void)updatePlayButton {
  NSString *symbol = self.nowPlayingPaused ? @"play.fill" : @"pause.fill";
  self.playBtn.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  self.playBtn.toolTip = [self textZh:@"播放 / 暂停" en:@"Play / Pause"];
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
  [menu addItem:ax];

  // Manual entry (spec §4.3): the only way to reveal media controls when the
  // system will not tell us what is playing. Never triggered by pill clicks.
  self.mediaItem = [[NSMenuItem alloc]
      initWithTitle:[self textZh:@"媒体控制" en:@"Media Controls"]
             action:@selector(toggleControlsFromMenu:)
      keyEquivalent:@""];
  self.mediaItem.target = self;
  self.mediaItem.state = NSControlStateValueOff;
  [menu addItem:self.mediaItem];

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

// Manual entry only: media controls must never appear from clicking the pill
// while it is showing an ordinary app (REQUIREMENTS_v5.0 §3 状态机).
- (void)toggleControlsFromMenu:(id)sender {
  self.forceControls = !self.forceControls;
  self.mediaItem.state = self.forceControls ? NSControlStateValueOn : NSControlStateValueOff;
  MILog(@"[MyIsland] menu media controls=%d", self.forceControls);
  [self refreshContent];
}

- (void)openAccessibilitySettings:(id)sender {
  (void)sender;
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
  NSRect crop = NSInsetRect(NSMakeRect(0, 0, src.size.width, src.size.height),
                            src.size.width * 0.145, src.size.height * 0.145);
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
  NSButton *button = [NSButton new];
  button.bordered = NO;
  button.bezelStyle = NSBezelStyleRegularSquare;
  button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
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

  NSView *content = self.pill.contentView;
  content.wantsLayer = YES;
  content.layer.cornerRadius = kPillHeight / 2.0;
  content.layer.masksToBounds = YES;

  self.rim = [CAGradientLayer layer];
  self.rim.colors = @[
    (id)[NSColor colorWithRed:0.35 green:0.62 blue:1.00 alpha:0.85].CGColor,
    (id)[NSColor colorWithRed:0.72 green:0.45 blue:1.00 alpha:0.85].CGColor,
    (id)[NSColor colorWithRed:1.00 green:0.45 blue:0.70 alpha:0.85].CGColor,
    (id)[NSColor colorWithRed:0.35 green:0.90 blue:0.75 alpha:0.85].CGColor
  ];
  self.rim.startPoint = CGPointMake(0, 0);
  self.rim.endPoint = CGPointMake(1, 1);
  [content.layer addSublayer:self.rim];

  self.glass = [[NSVisualEffectView alloc] initWithFrame:NSInsetRect(content.bounds, 1.0, 1.0)];
  self.glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  self.glass.material = NSVisualEffectMaterialPopover;
  self.glass.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  self.glass.state = NSVisualEffectStateActive;
  self.glass.wantsLayer = YES;
  self.glass.layer.cornerRadius = (kPillHeight - 2.0) / 2.0;
  self.glass.layer.masksToBounds = YES;
  [content addSubview:self.glass];

  self.label = [NSTextField labelWithString:@""];
  self.label.maximumNumberOfLines = 1;
  self.label.cell.usesSingleLineMode = YES;
  [content addSubview:self.label];

  self.artView = [NSImageView new];
  self.artView.imageScaling = NSImageScaleAxesIndependently;
  self.artView.wantsLayer = YES;
  self.artView.layer.cornerRadius = 6.0;
  self.artView.layer.masksToBounds = YES;
  self.artView.hidden = YES;
  [content addSubview:self.artView];

  self.prevBtn = [self transportButton:@"backward.fill" action:@selector(transportPrev:)];
  self.playBtn = [self transportButton:@"pause.fill" action:@selector(transportPlayPause:)];
  self.nextBtn = [self transportButton:@"forward.fill" action:@selector(transportNext:)];
  self.prevBtn.toolTip = [self textZh:@"上一首" en:@"Previous"];
  self.nextBtn.toolTip = [self textZh:@"下一首" en:@"Next"];
  [content addSubview:self.prevBtn];
  [content addSubview:self.playBtn];
  [content addSubview:self.nextBtn];

  // No click gesture: clicking an ordinary-app pill must do nothing
  // (REQUIREMENTS_v5.0 §3 / §8). Media controls only via the menu.
  [self.pill orderFrontRegardless];
}

#pragma mark - Launch

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  (void)note;
  self.sharedMenu = [self islandMenu];
  [self buildPill];
  [self buildStatusItem];
  [self updateFrontApp:nil];
  [self startNotificationWatch];
  [self startNowPlaying];
  [self removeLegacyLaunchAgent];
  if (@available(macOS 13.0, *)) {
    MILog(@"[MyIsland] login item status=%ld", (long)SMAppService.mainAppService.status);
  }

  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserver:self
         selector:@selector(updateFrontApp:)
             name:NSWorkspaceDidActivateApplicationNotification
           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(layoutPill)
                                             name:NSApplicationDidChangeScreenParametersNotification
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
