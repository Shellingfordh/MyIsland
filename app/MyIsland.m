// MyIsland — native Dynamic Island pill + real menu bar status item.
// Event driven only: no timers polling the UI. Notifications arrive through a
// vnode watch on the notifier's state file; the menu is localized to the system language.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <fcntl.h>
#import <ServiceManagement/ServiceManagement.h>
#import <ApplicationServices/ApplicationServices.h>
#import <dlfcn.h>

static const CGFloat kPillHeight = 32.0;
static const CGFloat kPillMaxWidth = 380.0;
static const CGFloat kPillMinWidth = 96.0;
static const CGFloat kPillHPadding = 18.0;
static NSString *const kAgentLabel = @"com.myisland.app";

// Always log to a file as well: when LaunchServices starts the app there is no
// LaunchAgent stdout redirection, so NSLog alone would leave no trace.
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
static NSString *const kNotifFile = @"~/.config/sketchybar/plugins/island_notif.json";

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
@property(nonatomic, strong) NSMenuItem *loginItem;
@property(nonatomic, copy) NSString *lastNotifID;
@property(nonatomic, strong) NSTimer *notifTimer;
@property(nonatomic, strong) dispatch_source_t dirWatch;
@property(nonatomic, strong) NSMenu *sharedMenu;
@property(nonatomic, copy) NSString *windowTitle;
@property(nonatomic, copy) NSString *nowPlayingText;
@property(nonatomic, assign) BOOL nowPlayingActive;
@property(nonatomic, assign) AXObserverRef axObserver;
@property(nonatomic, assign) pid_t observedPID;
@property(nonatomic, assign) void *mrHandle;
@property(nonatomic, assign) void *mrGetInfo;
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
  NSString *lang = NSLocale.preferredLanguages.firstObject ?: @"en";
  return [lang hasPrefix:@"zh"];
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
    attachment.bounds = NSMakeRect(0, -3.5, 16, 16);  // optically centred on the text line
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

// Pill vertical centre == menu bar bottom edge; content centred as one unit.
- (void)layoutPill {
  NSScreen *screen = NSScreen.mainScreen;
  if (!screen) return;
  CGFloat mb = [self menuBarHeightForScreen:screen];

  CGFloat contentWidth = ceil(self.label.attributedStringValue.size.width);
  CGFloat width = MAX(kPillMinWidth, MIN(kPillMaxWidth, contentWidth + 2.0 * kPillHPadding));

  NSRect f = NSMakeRect(0, 0, width, kPillHeight);
  f.origin.x = round(NSMidX(screen.frame) - width / 2.0);
  f.origin.y = round(NSMaxY(screen.frame) - mb - kPillHeight / 2.0);
  [self.pill setFrame:f display:YES animate:NO];

  self.rim.frame = self.pill.contentView.bounds;
  self.rim.cornerRadius = kPillHeight / 2.0;

  MILog(@"[MyIsland] screen=%.0fx%.0f scale=%.0f menuBar=%.0f pill=(%.0f, %.0f, %.0f, %.0f) centreY=%.0f menuBarBottom=%.0f",
        screen.frame.size.width, screen.frame.size.height, screen.backingScaleFactor, mb,
        f.origin.x, f.origin.y, f.size.width, f.size.height,
        NSMidY(f), NSMaxY(screen.frame) - mb);
}

// Priority: notification > Now Playing > focused window (web page) title > app name.
- (void)refreshContent {
  if (self.notifTimer) return;  // a notification is on screen; don't cover it
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  NSString *title;
  if (self.nowPlayingActive && self.nowPlayingText.length) {
    title = [@"🎵 " stringByAppendingString:self.nowPlayingText];
  } else if (self.windowTitle.length) {
    title = self.windowTitle;
  } else {
    title = app.localizedName ?: @"MyIsland";
  }
  self.label.attributedStringValue = [self contentWithIcon:app.icon title:title];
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
  if (!AXIsProcessTrusted()) {
    // Ask once; without this the pill can only show app names.
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{
      (__bridge id)kAXTrustedCheckOptionPrompt : @YES
    });
    return;
  }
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
    self.nowPlayingActive = rate > 0.01 && title.length > 0;
    self.nowPlayingText = (artist.length && title.length)
        ? [NSString stringWithFormat:@"%@ — %@", artist, title]
        : title;
    if (title.length) MILog(@"[MyIsland] nowPlaying rate=%.2f %@ — %@", rate, artist, title);
    [self refreshContent];
  });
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
    [weakSelf updateFrontApp:nil];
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

// launchctl's disabled flag is NOT the user-facing setting: macOS 13+ keeps
// "Login Items & Background Items" in BackgroundTaskManagement. Only
// SMAppService reflects what System Settings actually shows.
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
- (void)removeLegacyLaunchAgent {
  NSString *plist = [NSString stringWithFormat:@"%@/Library/LaunchAgents/%@.plist",
                                               NSHomeDirectory(), kAgentLabel];
  if (![NSFileManager.defaultManager fileExistsAtPath:plist]) return;
  NSTask *task = [NSTask new];
  task.launchPath = @"/bin/launchctl";
  task.arguments = @[ @"disable", [NSString stringWithFormat:@"gui/%d/%@", getuid(), kAgentLabel] ];
  @try { [task launch]; } @catch (NSException *e) { (void)e; }
  [NSFileManager.defaultManager removeItemAtPath:plist error:nil];
  MILog(@"[MyIsland] removed legacy LaunchAgent, login is managed by the system login item now");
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

  // Gradient rim in the product colours; the glass sits 1px inside it,
  // so only a hairline gradient ring is visible around the pill.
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

  NSVisualEffectView *glass =
      [[NSVisualEffectView alloc] initWithFrame:NSInsetRect(content.bounds, 1.0, 1.0)];
  glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  glass.material = NSVisualEffectMaterialPopover;
  glass.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  glass.state = NSVisualEffectStateActive;
  glass.wantsLayer = YES;
  glass.layer.cornerRadius = (kPillHeight - 2.0) / 2.0;
  glass.layer.masksToBounds = YES;
  [content addSubview:glass];

  self.label = [NSTextField labelWithString:@""];
  self.label.translatesAutoresizingMaskIntoConstraints = NO;
  self.label.maximumNumberOfLines = 1;
  self.label.cell.usesSingleLineMode = YES;
  [content addSubview:self.label];
  [NSLayoutConstraint activateConstraints:@[
    [self.label.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
    [self.label.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
    [self.label.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor
                                                   multiplier:1.0
                                                     constant:-2.0 * kPillHPadding]
  ]];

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
