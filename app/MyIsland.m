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
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <fcntl.h>

static const CGFloat kPillHeight = 34.0;
static const CGFloat kMediaPillHeight = 60.0;   // two rows: text + transport
static const CGFloat kTextRowHeight = 30.0;
static const CGFloat kButtonSize = 22.0;
static const CGFloat kButtonGap = 10.0;
static const CGFloat kPillMaxWidth = 460.0;
static const CGFloat kPillMinWidth = 96.0;
static const CGFloat kPillHPadding = 16.0;
static const NSTimeInterval kMediaPauseHold = 300.0;  // 暂停后仍显示曲名，满 5 分钟再回到当前 App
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
@property(nonatomic, strong) NSVisualEffectView *glass;
@property(nonatomic, strong) NSImageView *artView;
@property(nonatomic, strong) NSButton *prevBtn, *playBtn, *nextBtn;
@property(nonatomic, strong) NSMenuItem *loginItem;
@property(nonatomic, strong) NSMenuItem *axItem;
@property(nonatomic, copy) NSString *lastNotifID;
@property(nonatomic, strong) NSTimer *notifTimer;
@property(nonatomic, strong) dispatch_source_t dirWatch;
@property(nonatomic, strong) NSMenu *sharedMenu;
@property(nonatomic, copy) NSString *windowTitle;
@property(nonatomic, copy) NSString *mediaTitle;
@property(nonatomic, assign) NSInteger mediaWindowID;
@property(nonatomic, assign) NSInteger mediaTabID;
@property(nonatomic, assign) NSTimeInterval mediaPausedAt;
@property(nonatomic, strong) NSTimer *mediaPauseTimer;
@property(nonatomic, copy) NSString *nowPlayingText;
@property(nonatomic, strong) NSImage *nowPlayingArtwork;
@property(nonatomic, assign) BOOL audioActive;
@property(nonatomic, assign) NSTimeInterval lastAudioAt;
@property(nonatomic, assign) BOOL titleMedia;
@property(nonatomic, assign) pid_t audioPID;
@property(nonatomic, strong) NSTimer *audioGraceTimer;
@property(nonatomic, strong) NSMutableSet<NSNumber *> *watchedAudioObjects;
@property(nonatomic, assign) BOOL nowPlayingActive;
@property(nonatomic, assign) BOOL nowPlayingPaused;
@property(nonatomic, assign) BOOL playbackPlaying;
@property(nonatomic, assign) NSTimeInterval lastManualToggleAt;
@property(nonatomic, assign) AXUIElementRef playerToggle;
@property(nonatomic, strong) NSTimer *playerStateTimer;
@property(nonatomic, assign) BOOL browserProbeRunning;
@property(nonatomic, assign) BOOL browserProbeTimedOut;
@property(nonatomic, strong) NSTask *browserProbeTask;
@property(nonatomic, assign) BOOL browserStateTrusted;
@property(nonatomic, assign) BOOL browserJSEnabling;
@property(nonatomic, assign) NSTimeInterval lastEnableAttemptAt;
// 页面真实媒体状态：0 = 当前标签没有媒体元素，1 = 有但暂停，2 = 正在播放。
@property(nonatomic, assign) NSInteger pageMediaState;
@property(nonatomic, assign) BOOL lastLoggedMedia;
@property(nonatomic, assign) AXObserverRef axObserver;
@property(nonatomic, assign) pid_t observedPID;
@property(nonatomic, assign) void *mrHandle;
@property(nonatomic, assign) void *mrGetInfo;
@property(nonatomic, assign) void *mrSendCommand;
- (void)updateWindowTitle;
- (void)observeFrontApp;
- (void)refreshContent;
- (NSString *)labelOf:(AXUIElementRef)el;
- (NSRunningApplication *)chromiumBrowser;
- (void)pollBrowserPlayback;
- (void)handleBrowserProbeOutput:(NSString *)out error:(NSString *)err;
- (void)refreshPlaybackState;
- (void)updatePlayerStateTimer;
- (BOOL)inMediaMode;
- (BOOL)browserWindowIsFront;
- (BOOL)togglePlaybackViaBrowser;
- (NSString *)browserPageProbeJS;
- (void)clearMediaSession;
- (void)armMediaPauseExpiry;
- (BOOL)enableBrowserAppleEventsJS;
- (AXUIElementRef)menuItemUnder:(AXUIElementRef)element titles:(NSArray<NSString *> *)titles;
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
  BOOL media = [self inMediaMode] && !self.notifTimer;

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
  [self.pill setFrame:f display:YES animate:NO];

  NSRect bounds = self.pill.contentView.bounds;
  self.rim.frame = bounds;
  self.rim.cornerRadius = height / 2.0;
  self.glass.layer.cornerRadius = (height - 2.0) / 2.0;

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
  self.prevBtn.hidden = !media;
  self.playBtn.hidden = !media;
  self.nextBtn.hidden = !media;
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
    MILog(@"[MyIsland] mode=%@ size=%.0fx%.0f centreX=%.0f screenMid=%.0f playing=%d",
          media ? @"media" : @"normal", actual.size.width, actual.size.height,
          NSMidX(actual), NSMidX(screen.frame), self.playbackPlaying);
  }
}

#pragma mark - Content

// Priority: notification > Now Playing > focused window (web page) title > app name.
- (void)refreshContent {
  if (self.notifTimer) return;  // a notification is on screen; don't cover it
  NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
  if ([self inMediaMode]) {
    // Media bead: source icon + title. System Now Playing is unavailable on this
    // macOS, so fall back to the page/window title (YouTube etc. put the track
    // name there) and finally to the source app name.
    // 后台播放时前台窗口标题已经是别的 App，不能拿来当曲名。
    // 曲名取播放页 document.title，不跟当前焦点窗口/标签走。
    NSRunningApplication *src = [self chromiumBrowser];
    if (!src && self.audioPID > 0)
      src = [NSRunningApplication runningApplicationWithProcessIdentifier:self.audioPID];
    if (!src) src = front;
    NSString *title = self.mediaTitle.length ? self.mediaTitle
                    : (self.nowPlayingText.length ? self.nowPlayingText
                    : (src.localizedName ?: @"Playing"));
    self.label.attributedStringValue =
        [self contentWithIcon:(src ?: front).icon
                        title:[@"🎵 " stringByAppendingString:title]];
  } else if (self.windowTitle.length) {
    self.label.attributedStringValue = [self contentWithIcon:front.icon title:self.windowTitle];
  } else {
    self.label.attributedStringValue =
        [self contentWithIcon:front.icon title:front.localizedName ?: @"MyIsland"];
  }
  [self layoutPill];
  [self updatePlayerStateTimer];
}

// 浏览器窗口是不是屏幕上最前面的普通窗口。NSWorkspace.frontmostApplication
// 在这种环境下不可靠（经常读到别的进程），直接用窗口栈判断。
- (BOOL)browserWindowIsFront {
  NSRunningApplication *browser = [self chromiumBrowser];
  if (!browser) return NO;
  CFArrayRef wins = CGWindowListCopyWindowInfo(
      kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
  if (!wins) return NO;
  pid_t top = 0;
  for (NSDictionary *w in (__bridge NSArray *)wins) {
    NSNumber *layer = w[(id)kCGWindowLayer];
    NSNumber *pid = w[(id)kCGWindowOwnerPID];
    if (layer.integerValue != 0 || !pid) continue;
    top = pid.intValue;
    break;
  }
  CFRelease(wins);
  return top == browser.processIdentifier;
}

// 媒体态跟播放会话走，不跟前台 App 走。
// - 正在播放：无论切到哪个应用都显示曲名和控制条。
// - 已暂停：继续显示，方便恢复；满 5 分钟再回到当前 App。
- (BOOL)inMediaMode {
  if (self.browserStateTrusted) {
    if (self.pageMediaState == 2) return YES;
    if (self.pageMediaState == 1) {
      if (self.mediaPausedAt <= 0) return YES;
      return ([NSDate timeIntervalSinceReferenceDate] - self.mediaPausedAt) < kMediaPauseHold;
    }
    return NO;
  }
  return self.audioActive || self.titleMedia;
}

- (void)clearMediaSession {
  self.pageMediaState = 0;
  self.mediaTitle = nil;
  self.mediaWindowID = 0;
  self.mediaTabID = 0;
  self.mediaPausedAt = 0;
  [self.mediaPauseTimer invalidate];
  self.mediaPauseTimer = nil;
}

- (void)armMediaPauseExpiry {
  [self.mediaPauseTimer invalidate];
  self.mediaPauseTimer = nil;
  if (self.mediaPausedAt <= 0) return;
  NSTimeInterval wait = kMediaPauseHold - ([NSDate timeIntervalSinceReferenceDate] - self.mediaPausedAt);
  if (wait < 0.5) wait = 0.5;
  __weak typeof(self) weakSelf = self;
  self.mediaPauseTimer = [NSTimer scheduledTimerWithTimeInterval:wait repeats:NO block:^(NSTimer *t) {
    (void)t;
    weakSelf.mediaPauseTimer = nil;
    MILog(@"[MyIsland] paused session expired, leave media mode");
    [weakSelf refreshContent];
  }];
}

// 媒体态轮询：进入媒体态就开始读页面播放状态，离开就停。
- (void)updatePlayerStateTimer {
  // 只在"可能正在放"时轮询：媒体态中、标题像媒体页、或有音频输出。
  BOOL media = ([self inMediaMode] || self.titleMedia || self.audioActive) && !self.notifTimer;
  if (media && !self.playerStateTimer) {
    self.playerStateTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES
                                                              block:^(NSTimer *t) {
      (void)t;
      [self refreshPlaybackState];
    }];
    [self refreshPlaybackState];
  } else if (!media && self.playerStateTimer) {
    [self.playerStateTimer invalidate];
    self.playerStateTimer = nil;
    if (self.playerToggle) { CFRelease(self.playerToggle); self.playerToggle = NULL; }
  }
}

// System Now Playing is gated on this macOS, and audio output misses muted or
// paused media. A media page title is a stable signal that costs nothing.
- (BOOL)titleLooksLikeMedia:(NSString *)title {
  if (!title.length) return NO;
  static NSArray<NSString *> *patterns;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    patterns = @[ @"youtube", @"哔哩哔哩", @"bilibili", @"netflix", @"spotify",
                  @"爱奇艺", @"腾讯视频", @"优酷", @"网易云音乐", @"qq音乐",
                  @"apple music", @"soundcloud", @"twitch", @"抖音", @"西瓜视频",
                  @"audio playing" ];
  });
  NSString *lower = title.lowercaseString;
  for (NSString *p in patterns) if ([lower containsString:p]) return YES;
  return NO;
}

- (void)updateWindowTitle {
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  NSString *title = [self focusedWindowTitleForApp:app];
  if ([title isEqualToString:app.localizedName]) title = nil;  // no extra info
  if (![title isEqualToString:self.windowTitle]) MILog(@"[MyIsland] windowTitle=%@", title);
  self.windowTitle = title;
  BOOL byTitle = [self titleLooksLikeMedia:title];
  if (byTitle != self.titleMedia) {
    MILog(@"[MyIsland] media page title=%d", byTitle);
    self.titleMedia = byTitle;
  }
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

// 浏览器媒体页面（尤其 YouTube）对普通字符快捷键有响应，且不依赖系统的
// Now Playing 路由；作为媒体键无效时的兜底。
- (void)postYouTubeKey:(NSString *)chars shift:(BOOL)shift {
  CGEventFlags flags = shift ? kCGEventFlagMaskShift : 0;
  for (NSUInteger i = 0; i < chars.length; i++) {
    unichar c = [chars characterAtIndex:i];
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, 0, true);
    CGEventKeyboardSetUnicodeString(down, 1, &c);
    CGEventSetFlags(down, flags);
    CGEventPost(kCGHIDEventTap, down);
    CFRelease(down);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, 0, false);
    CGEventKeyboardSetUnicodeString(up, 1, &c);
    CGEventSetFlags(up, flags);
    CGEventPost(kCGHIDEventTap, up);
    CFRelease(up);
  }
  MILog(@"[MyIsland] posted key '%@' shift=%d", chars, shift);
}

- (BOOL)frontAppIsBrowser {
  NSString *bid = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier ?: @"";
  for (NSString *b in @[ @"com.google.Chrome", @"com.apple.Safari", @"com.microsoft.edgemac",
                         @"org.mozilla.firefox", @"com.brave.Browser", @"com.google.Chrome.canary" ]) {
    if ([bid isEqualToString:b]) return YES;
  }
  return NO;
}

- (void)sendMediaCommand:(int)command {
  int key = (command == 2) ? 16 : (command == 4) ? 17 : 18;

  // 浏览器（尤其 YouTube）不吃系统媒体键——系统媒体路由里看不到 Chrome 的会话。
  // 页面快捷键才是可靠通道：k 播放/暂停，Shift+N 下一个，Shift+P 上一个。
  if ([self frontAppIsBrowser] && self.titleMedia && AXIsProcessTrusted()) {
    if (command == 2) [self postYouTubeKey:@"k" shift:NO];
    else if (command == 4) [self postYouTubeKey:@"n" shift:YES];
    else [self postYouTubeKey:@"p" shift:YES];
    MILog(@"[MyIsland] browser shortcut sent for command %d", command);
    return;
  }
  // Hardware media keys work with every player (Chrome included) but require
  // Accessibility trust; fall back to MediaRemote when that grant is missing.
  if (AXIsProcessTrusted()) {
    MIPostMediaKey(key, YES);
    MIPostMediaKey(key, NO);
    MILog(@"[MyIsland] media key %d posted (AX trusted)", key);
    return;
  }
  if (self.mrSendCommand) {
    Boolean (*send)(int, CFDictionaryRef) = self.mrSendCommand;
    Boolean ok = send(command, NULL);
    MILog(@"[MyIsland] MRMediaRemoteSendCommand(%d) -> %d (no AX trust)", command, (int)ok);
    if (ok) return;
  }
  MIPostMediaKey(key, YES);
  MIPostMediaKey(key, NO);
  MILog(@"[MyIsland] last-resort media key %d posted", key);
}

- (void)transportPrev:(id)sender { (void)sender; MILog(@"[MyIsland] prev pressed"); [self sendMediaCommand:5]; }
- (void)transportNext:(id)sender { (void)sender; MILog(@"[MyIsland] next pressed"); [self sendMediaCommand:4]; }

- (void)updatePlayButton {
  // 系统媒体键的语义：正在出声 -> 显示暂停图标；没有出声 -> 显示播放图标。
  NSString *symbol = self.playbackPlaying ? @"pause.fill" : @"play.fill";
  NSImage *img = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
  img = [img imageWithSymbolConfiguration:
             [NSImageSymbolConfiguration configurationWithPointSize:13
                                                            weight:NSFontWeightSemibold]];
  self.playBtn.image = img;
  self.playBtn.toolTip = self.playbackPlaying
      ? [self textZh:@"暂停" en:@"Pause"]
      : [self textZh:@"播放" en:@"Play"];
}

- (void)transportPlayPause:(id)sender {
  (void)sender;
  // 先翻转图标，保证点击一定有反馈；随后若能从页面读到真实状态再校正。
  self.playbackPlaying = !self.playbackPlaying;
  self.lastManualToggleAt = [NSDate timeIntervalSinceReferenceDate];
  [self updatePlayButton];
  [self layoutPill];
  MILog(@"[MyIsland] manual play/pause -> playing=%d", self.playbackPlaying);

  // 浏览器里直接驱动页面媒体元素：不要求浏览器在前台，也不受媒体键路由影响。
  if (self.browserStateTrusted && [self togglePlaybackViaBrowser]) {
    // 页面状态由轮询回填
  } else if (self.playerToggle && AXUIElementPerformAction(self.playerToggle, kAXPressAction) == kAXErrorSuccess) {
    MILog(@"[MyIsland] pressed AX player button");
  } else {
    [self sendMediaCommand:2];
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{ [self refreshPlaybackState]; });
}

// 在浏览器页面里直接切换起播/暂停；当前标签没有媒体元素时返回 NO 交给调用方兜底。
- (BOOL)togglePlaybackViaBrowser {
  NSRunningApplication *browser = [self chromiumBrowser];
  if (!browser) return NO;
  NSString *js = @"(function(){"
                  "function collect(r,a){if(!r||!r.querySelectorAll)return;"
                  "var n=r.querySelectorAll('video,audio');for(var i=0;i<n.length;i++)a.push(n[i]);"
                  "var all=r.querySelectorAll('*');for(var j=0;j<all.length;j++){if(all[j].shadowRoot)collect(all[j].shadowRoot,a);}}"
                  "function findBtn(r){if(!r||!r.querySelector)return null;"
                  "var b=r.querySelector('[data-testid=control-button-playpause],.ytp-play-button');if(b)return b;"
                  "var all=r.querySelectorAll('*');for(var j=0;j<all.length;j++){if(all[j].shadowRoot){var f=findBtn(all[j].shadowRoot);if(f)return f;}}return null;}"
                  "var m=[];collect(document,m);"
                  "for(var i=0;i<m.length;i++){if(!m[i].paused&&!m[i].ended){m[i].pause();return 'S'}}"
                  "if(m.length){for(var k=0;k<m.length;k++){if(!m[k].ended){m[k].play();return 'P'}}}"
                  "var btn=document.querySelector('[data-testid=control-button-playpause],.ytp-play-button')||findBtn(document);"
                  "if(!btn)return 'N';"
                  "var lab=((btn.getAttribute('aria-label')||btn.getAttribute('title')||'')+'').trim();"
                  "btn.click();"
                  "if(/^(pause|暂停|暫停)/i.test(lab))return 'S';"
                  "if(/^(play|播放)/i.test(lab))return 'P';"
                  "return 'S'})()";
  NSString *script = [NSString stringWithFormat:
    @"tell application \"%@\"\n"
     "  set js to \"%@\"\n"
     "  if %ld > 0 and %ld > 0 then\n"
     "    try\n"
     "      set r to (execute (tab id %ld of window id %ld) javascript js)\n"
     "      if r is not \"N\" then return r\n"
     "    end try\n"
     "  end if\n"
     "  repeat with w in windows\n"
     "    try\n"
     "      set r to (execute (active tab of w) javascript js)\n"
     "      if r is not \"N\" then return r\n"
     "    end try\n"
     "  end repeat\n"
     "  return \"N\"\n"
     "end tell",
     browser.localizedName ?: @"Google Chrome", js,
     (long)self.mediaWindowID, (long)self.mediaTabID,
     (long)self.mediaTabID, (long)self.mediaWindowID];
  NSTask *task = [NSTask new];
  task.launchPath = @"/usr/bin/osascript";
  task.arguments = @[ @"-e", script ];
  NSPipe *pipe = [NSPipe pipe];
  task.standardOutput = pipe;
  task.standardError = [NSPipe pipe];
  @try { [task launch]; } @catch (NSException *e) {
    MILog(@"[MyIsland] toggle osascript failed: %@", e.reason);
    return NO;
  }
  task.terminationHandler = ^(NSTask *t) {
    NSData *d = [pipe.fileHandleForReading readDataToEndOfFile];
    NSString *out = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    MILog(@"[MyIsland] page toggle -> %@", [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]);
    (void)t;
  };
  return YES;
}

#pragma mark - Audio output detection (CoreAudio, event driven)

// MediaRemote no longer returns Now Playing data on this macOS, so "is anything
// actually playing" comes from the HAL: a per-process object reports whether it
// is currently outputting audio. Verified: afplay flips its flag to 1 while
// playing and back to 0 when it stops.
- (void)startAudioMonitor {
  self.watchedAudioObjects = [NSMutableSet set];
  AudioObjectPropertyAddress list = {kAudioHardwarePropertyProcessObjectList,
                                     kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
  __weak typeof(self) weakSelf = self;
  OSStatus st = AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &list,
                                      dispatch_get_main_queue(),
                                      ^(UInt32 n, const AudioObjectPropertyAddress *a) {
    (void)n; (void)a;
    [weakSelf refreshAudioProcesses];
  });
  if (st != noErr) MILog(@"[MyIsland] audio list listener failed st=%d", (int)st);
  [self refreshAudioProcesses];
}

- (void)refreshAudioProcesses {
  AudioObjectPropertyAddress list = {kAudioHardwarePropertyProcessObjectList,
                                     kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
  UInt32 size = 0;
  if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &list, 0, NULL, &size) != noErr) return;
  int count = (int)(size / sizeof(AudioObjectID));
  if (count <= 0) return;
  AudioObjectID *objs = malloc(size);
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &list, 0, NULL, &size, objs) != noErr) {
    free(objs);
    return;
  }

  pid_t frontPID = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
  pid_t playingFront = 0, playingAny = 0;
  __weak typeof(self) weakSelf = self;

  for (int i = 0; i < count; i++) {
    AudioObjectID obj = objs[i];
    NSNumber *key = @(obj);
    if (![self.watchedAudioObjects containsObject:key]) {
      // Watch each process's output flag: changes arrive as events, never polled.
      AudioObjectPropertyAddress run = {kAudioProcessPropertyIsRunningOutput,
                                        kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain};
      OSStatus rst = AudioObjectAddPropertyListenerBlock(obj, &run, dispatch_get_main_queue(),
                                          ^(UInt32 n, const AudioObjectPropertyAddress *a) {
        (void)n; (void)a;
        [weakSelf refreshAudioProcesses];
      });
      if (rst != noErr) MILog(@"[MyIsland] audio run listener failed st=%d obj=%u", (int)rst, obj);
      [self.watchedAudioObjects addObject:key];
    }

    pid_t pid = 0;
    UInt32 ps = sizeof(pid);
    AudioObjectPropertyAddress pa = {kAudioProcessPropertyPID, kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(obj, &pa, 0, NULL, &ps, &pid) != noErr) continue;

    UInt32 run = 0, rs = sizeof(run);
    AudioObjectPropertyAddress ra = {kAudioProcessPropertyIsRunningOutput,
                                     kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(obj, &ra, 0, NULL, &rs, &run) != noErr) continue;

    if (run) {
      if (!playingAny) playingAny = pid;
      if (pid == frontPID) playingFront = pid;
    }
  }
  free(objs);

  pid_t chosen = playingFront ? playingFront : playingAny;
  NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
  if (chosen) self.lastAudioAt = now;

  // Audio counts as playing while output is live, or for 60s after it stopped so
  // pauses and track gaps do not drop the controls. Recomputed every pass, so a
  // stale flag can never keep the pill in media mode forever.
  BOOL active = (chosen != 0) || (self.lastAudioAt > 0 && now - self.lastAudioAt < 60.0);
  if (active != self.audioActive) {
    MILog(@"[MyIsland] audio active=%d pid=%d", active, (int)chosen);
  }
  self.audioActive = active;
  if (chosen) self.audioPID = chosen;
  else if (!active) self.audioPID = 0;
  // 手动点击后 2 秒内不用音频状态覆盖图标；页面 JS 可用时以页面真实状态为准
  // （Chrome 暂停后音频流不关，输出标志一直为 1，不能用来判断暂停）。
  BOOL playing = (chosen != 0);
  if (!self.browserStateTrusted &&
      [NSDate timeIntervalSinceReferenceDate] - self.lastManualToggleAt > 2.0 &&
      playing != self.playbackPlaying) {
    self.playbackPlaying = playing;
    [self updatePlayButton];
    [self layoutPill];
  }

  [self.audioGraceTimer invalidate];
  self.audioGraceTimer = nil;
  if (active && !chosen) {
    // One re-check when the grace window ends; no polling loop.
    NSTimeInterval wait = MAX(0.5, 60.0 - (now - self.lastAudioAt));
    __weak typeof(self) weakSelf = self;
    self.audioGraceTimer = [NSTimer scheduledTimerWithTimeInterval:wait repeats:NO
                                                             block:^(NSTimer *t) {
      (void)t;
      weakSelf.audioGraceTimer = nil;
      [weakSelf refreshAudioProcesses];
    }];
  }
  [self refreshContent];
}

#pragma mark - Diagnostic command file

#pragma mark - Browser playback state (AppleScript + page JavaScript)

// Chrome keeps its audio stream open while paused, so the HAL output flag cannot
// tell play from pause. The page itself knows: video.paused is authoritative, it
// costs nothing, and it does not care whether the system is muted.
- (NSRunningApplication *)chromiumBrowser {
  for (NSString *bid in @[ @"com.google.Chrome", @"com.google.Chrome.canary",
                           @"com.microsoft.edgemac", @"com.brave.Browser", @"company.thebrowser.Browser" ]) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:bid].firstObject;
    if (app) return app;
  }
  return nil;
}

- (NSString *)browserPageProbeJS {
  // YouTube 等站点把 <video> 放在文档里；Spotify Web Player 没有可查询的
  // video/audio，播放态只写在底部控制条的 aria-label（Pause=在播，Play=暂停）。
  // 曲名用 document.title，避免 Chrome 窗口名变成 Spotify MiniPlayer。
  return @"(function(){"
          "function mediaState(root){if(!root||!root.querySelectorAll)return '';"
          "var m=root.querySelectorAll('video,audio'),best=null;"
          "for(var i=0;i<m.length;i++){var e=m[i];"
          "if(e.ended)continue;"
          "if(!(e.readyState>0||e.duration>0))continue;"
          "if(!best||(e.duration||0)>(best.duration||0))best=e}"
          "if(!best)return '';"
          "if(best.duration>0&&best.duration<5)return 'N';"
          "return best.paused?'S':'P'}"
          "function btnState(root){if(!root||!root.querySelector)return '';"
          "var btn=root.querySelector('[data-testid=control-button-playpause],.ytp-play-button');"
          "if(!btn)return '';"
          "var lab=((btn.getAttribute('aria-label')||btn.getAttribute('title')||btn.getAttribute('data-title-no-tooltip')||'')+'').trim();"
          "if(/^(pause|暂停|暫停)/i.test(lab))return 'P';"
          "if(/^(play|播放)/i.test(lab))return 'S';"
          "return ''}"
          "function walk(root){var s=mediaState(root);if(s)return s;s=btnState(root);if(s)return s;"
          "if(!root||!root.querySelectorAll)return '';"
          "var all=root.querySelectorAll('*');"
          "for(var j=0;j<all.length;j++){if(all[j].shadowRoot){s=walk(all[j].shadowRoot);if(s)return s;}}"
          "return ''}"
          "function txt(sel){var n=document.querySelector(sel);return n?(n.textContent||'').trim():''}"
          "function pageTitle(){"
          "var name=txt('[data-testid=context-item-info-title]')||txt('[data-testid=context-item-link]');"
          "var by=txt('[data-testid=now-playing-widget-v2-byline]')||txt('[data-testid=context-item-info-subtitles]')||txt('[data-testid=context-item-info-artist]');"
          "if(name)return by?(name+' • '+by):name;"
          "return String(document.title||'')}"
          "var s=walk(document)||'N';"
          "if(s==='N')return 'N';"
          "return s+'\\t'+pageTitle().replace(/\\t/g,' ')})()";
}

- (void)pollBrowserPlayback {
  if (self.browserProbeRunning) return;
  NSRunningApplication *browser = [self chromiumBrowser];
  if (!browser) { self.browserStateTrusted = NO; return; }
  NSString *appName = browser.localizedName ?: @"Google Chrome";
  NSString *js = [self browserPageProbeJS];
  // 先问记住的播放标签，再问各窗口当前标签。禁止扫全部后台标签。
  // 其他窗口当前标签返回 N，不能结束仍活着的播放会话。
  NSString *script = [NSString stringWithFormat:
    @"tell application \"%@\"\n"
     "  set js to \"%@\"\n"
     "  set sep to ASCII character 9\n"
     "  if %ld > 0 and %ld > 0 then\n"
     "    try\n"
     "      set w to window id %ld\n"
     "      set t to tab id %ld of w\n"
     "      set r to (execute t javascript js)\n"
     "      if r starts with \"P\" or r starts with \"S\" then return r & sep & (id of w) & sep & (id of t)\n"
     "    end try\n"
     "  end if\n"
     "  set pausedPayload to \"\"\n"
     "  set miniPayload to \"\"\n"
     "  repeat with w in windows\n"
     "    try\n"
     "      set t to active tab of w\n"
     "      set r to (execute t javascript js)\n"
     "      set tabTitle to title of t\n"
     "      set isMini to tabTitle contains \"MiniPlayer\"\n"
     "      if r starts with \"P\" then\n"
     "        if isMini then\n"
     "          if miniPayload is \"\" then set miniPayload to r & sep & (id of w) & sep & (id of t)\n"
     "        else\n"
     "          return r & sep & (id of w) & sep & (id of t)\n"
     "        end if\n"
     "      else if r starts with \"S\" then\n"
     "        if isMini then\n"
     "          if miniPayload is \"\" then set miniPayload to r & sep & (id of w) & sep & (id of t)\n"
     "        else if pausedPayload is \"\" then\n"
     "          set pausedPayload to r & sep & (id of w) & sep & (id of t)\n"
     "        end if\n"
     "      end if\n"
     "    end try\n"
     "  end repeat\n"
     "  if pausedPayload is not \"\" then return pausedPayload\n"
     "  if miniPayload is not \"\" then return miniPayload\n"
     "  return \"N\"\n"
     "end tell",
     appName, js,
     (long)self.mediaWindowID, (long)self.mediaTabID,
     (long)self.mediaWindowID, (long)self.mediaTabID];

  NSTask *task = [NSTask new];
  task.launchPath = @"/usr/bin/osascript";
  task.arguments = @[ @"-e", script ];
  NSPipe *outPipe = [NSPipe pipe], *errPipe = [NSPipe pipe];
  task.standardOutput = outPipe;
  task.standardError = errPipe;
  self.browserProbeRunning = YES;
  __weak typeof(self) weakSelf = self;
  task.terminationHandler = ^(NSTask *t) {
    (void)t;
    NSData *od = [outPipe.fileHandleForReading readDataToEndOfFile];
    NSData *ed = [errPipe.fileHandleForReading readDataToEndOfFile];
    NSString *out = [[NSString alloc] initWithData:od encoding:NSUTF8StringEncoding] ?: @"";
    NSString *err = [[NSString alloc] initWithData:ed encoding:NSUTF8StringEncoding] ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{
      BOOL timedOut = weakSelf.browserProbeTimedOut;
      weakSelf.browserProbeRunning = NO;
      weakSelf.browserProbeTask = nil;
      weakSelf.browserProbeTimedOut = NO;
      // 超时被杀掉时 stdout 是空的，不能当成“页面没有媒体”或探测通道坏了。
      if (timedOut) return;
      [weakSelf handleBrowserProbeOutput:out error:err];
    });
  };
  @try { [task launch]; }
  @catch (NSException *e) {
    self.browserProbeRunning = NO;
    MILog(@"[MyIsland] osascript launch failed: %@", e.reason);
    return;
  }
  self.browserProbeTask = task;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    if (task.isRunning) {
      self.browserProbeTimedOut = YES;
      [task terminate];
      MILog(@"[MyIsland] browser probe timeout, terminated");
    }
  });
}

- (NSString *)cleanedMediaTitle:(NSString *)title {
  if (!title.length) return nil;
  NSString *t = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  for (NSString *suffix in @[ @" – Audio playing", @" - Audio playing",
                              @" – Google Chrome", @" - Google Chrome" ]) {
    if ([t hasSuffix:suffix]) t = [t substringToIndex:t.length - suffix.length];
  }
  t = [t stringByReplacingOccurrencesOfString:@"|" withString:@"·"];
  NSString *lower = t.lowercaseString;
  if ([lower isEqualToString:@"new tab"] || [lower isEqualToString:@"spotify"] ||
      [lower containsString:@"miniplayer"] ||
      [lower hasPrefix:@"spotify - web player"] ||
      [lower containsString:@"listen to music, podcasts"]) {
    return nil;
  }
  return t.length ? t : nil;
}

- (void)handleBrowserProbeOutput:(NSString *)out error:(NSString *)err {
  NSString *raw = [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"\t"];
  NSString *code = parts.firstObject ?: @"";
  NSString *tabTitle = parts.count > 1 ? parts[1] : nil;
  NSInteger windowID = parts.count > 2 ? parts[2].integerValue : 0;
  NSInteger tabID = parts.count > 3 ? parts[3].integerValue : 0;
  if ([code isEqualToString:@"P"] || [code isEqualToString:@"S"] || [code isEqualToString:@"N"]) {
    BOOL wasTrusted = self.browserStateTrusted;
    NSInteger previousState = self.pageMediaState;
    self.browserStateTrusted = YES;
    self.browserJSEnabling = NO;
    // 记住的播放标签和其他窗口当前标签都没有媒体，才结束会话。
    // 搜索结果页自己返回 N，不能把后台仍在播的会话清掉。
    if ([code isEqualToString:@"N"]) {
      BOOL hadSession = previousState != 0 || self.mediaTitle.length > 0;
      [self clearMediaSession];
      [self updatePlayButton];
      if (hadSession || !wasTrusted) {
        MILog(@"[MyIsland] page state=N");
        [self refreshContent];
      }
      return;
    }
    NSInteger state = [code isEqualToString:@"P"] ? 2 : 1;
    BOOL modeChanged = (state != previousState);
    self.pageMediaState = state;
    if (windowID > 0) self.mediaWindowID = windowID;
    if (tabID > 0) self.mediaTabID = tabID;
    if (modeChanged) MILog(@"[MyIsland] page state=%@", code);
    NSString *clean = [self cleanedMediaTitle:tabTitle];
    BOOL titleChanged = NO;
    if (clean.length && ![clean isEqualToString:self.mediaTitle]) {
      self.mediaTitle = clean;
      titleChanged = YES;
      MILog(@"[MyIsland] mediaTitle=%@", clean);
    }
    if (state == 2) {
      if (self.mediaPausedAt > 0) {
        self.mediaPausedAt = 0;
        [self.mediaPauseTimer invalidate];
        self.mediaPauseTimer = nil;
      }
    } else if (self.mediaPausedAt <= 0) {
      self.mediaPausedAt = [NSDate timeIntervalSinceReferenceDate];
      [self armMediaPauseExpiry];
    }
    BOOL playing = (state == 2);
    // 我们自己刚点过按钮时让乐观状态先落地，1.5s 后再交给页面真实状态。
    if ([NSDate timeIntervalSinceReferenceDate] - self.lastManualToggleAt > 1.5 &&
        playing != self.playbackPlaying) {
      self.playbackPlaying = playing;
      MILog(@"[MyIsland] page state=%@ -> playing=%d", code, playing);
    }
    [self updatePlayButton];
    if (modeChanged || !wasTrusted || titleChanged) [self refreshContent];
    return;
  }
  self.browserStateTrusted = NO;
  if ([err containsString:@"turned off"] || [err containsString:@"Allow JavaScript from Apple Events"]) {
    // Chrome 默认关掉了 Apple Events 执行 JS，打开一次即可长期生效。
    // 打不开（Chrome 不在前台等）时限流重试，避免每秒去动一次浏览器菜单。
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!self.browserJSEnabling && now - self.lastEnableAttemptAt > 30.0) {
      self.lastEnableAttemptAt = now;
      self.browserJSEnabling = YES;
      MILog(@"[MyIsland] enabling 'Allow JavaScript from Apple Events' via menu");
      BOOL ok = [self enableBrowserAppleEventsJS];
      MILog(@"[MyIsland] enable js menu -> %d", ok);
      if (!ok) self.browserJSEnabling = NO;
    }
    return;
  }
  if ([err containsString:@"Not authorized"] || [err containsString:@"-1743"]) {
    MILog(@"[MyIsland] Apple Events denied for browser (grant Automation once)");
    return;
  }
  if (err.length) MILog(@"[MyIsland] browser probe: %@", err);
}

- (void)refreshPlaybackState {
  if ([self chromiumBrowser]) { [self pollBrowserPlayback]; return; }
  [self refreshPlayerState];  // Safari / 原生播放器仍走 AX 标签
}

// Chrome 菜单「View > Developer > Allow JavaScript from Apple Events」默认关闭。
// MyIsland 已有辅助功能权限，替用户打开一次；只在确实未勾选时点，避免反向关掉。
- (AXUIElementRef)menuItemUnder:(AXUIElementRef)element titles:(NSArray<NSString *> *)titles {
  CFTypeRef kids = NULL;
  if (AXUIElementCopyAttributeValue(element, kAXChildrenAttribute, &kids) != kAXErrorSuccess || !kids) return NULL;
  AXUIElementRef found = NULL;
  for (id child in (__bridge NSArray *)kids) {
    AXUIElementRef c = (__bridge AXUIElementRef)child;
    NSString *t = [self labelOf:c];
    if (t.length && [titles containsObject:t]) { found = (AXUIElementRef)CFRetain(c); break; }
    CFTypeRef sub = NULL;
    if (AXUIElementCopyAttributeValue(c, kAXChildrenAttribute, &sub) == kAXErrorSuccess && sub) {
      for (id g in (__bridge NSArray *)sub) {
        AXUIElementRef gc = (__bridge AXUIElementRef)g;
        NSString *gt = [self labelOf:gc];
        if (gt.length && [titles containsObject:gt]) { found = (AXUIElementRef)CFRetain(gc); break; }
      }
      CFRelease(sub);
    }
    if (found) break;
  }
  CFRelease(kids);
  return found;
}

- (BOOL)enableBrowserAppleEventsJS {
  NSRunningApplication *browser = [self chromiumBrowser];
  BOOL trusted = AXIsProcessTrusted();
  MILog(@"[MyIsland] enable js: browser=%@ trusted=%d active=%d",
        browser.localizedName ?: @"-", (int)trusted, (int)browser.isActive);
  if (!browser || !trusted) return NO;
  AXUIElementRef app = AXUIElementCreateApplication(browser.processIdentifier);
  if (!app) return NO;
  CFTypeRef bar = NULL;
  BOOL ok = NO;
  if (AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute, &bar) == kAXErrorSuccess && bar) {
    CFTypeRef allItems = NULL;
    if (AXUIElementCopyAttributeValue((AXUIElementRef)bar, kAXChildrenAttribute, &allItems) == kAXErrorSuccess && allItems) {
      NSMutableString *titles = [NSMutableString string];
      for (id it in (__bridge NSArray *)allItems) {
        [titles appendFormat:@"%@|", [self labelOf:(__bridge AXUIElementRef)it] ?: @"?"];
      }
      MILog(@"[MyIsland] chrome menu bar: %@", titles);
      CFRelease(allItems);
    }
    AXUIElementRef viewItem = [self menuItemUnder:(AXUIElementRef)bar
                                           titles:@[ @"View", @"视图", @"檢視" ]];
    if (viewItem) {
      AXUIElementPerformAction(viewItem, kAXPressAction);   // 展开 View
      AXUIElementRef devItem = [self menuItemUnder:viewItem
                                            titles:@[ @"Developer", @"开发者", @"開發人員" ]];
      if (devItem) {
        AXUIElementPerformAction(devItem, kAXPressAction);   // 展开 Developer
        AXUIElementRef jsItem = [self menuItemUnder:devItem
            titles:@[ @"Allow JavaScript from Apple Events",
                      @"允许来自 Apple 事件的 JavaScript",
                      @"允許來自 Apple 事件的 JavaScript" ]];
        if (jsItem) {
          CFTypeRef mark = NULL;
          NSString *markStr = @"<none>";
          if (AXUIElementCopyAttributeValue(jsItem, CFSTR("AXMenuItemMarkChar"), &mark) == kAXErrorSuccess && mark) {
            markStr = [NSString stringWithFormat:@"'%@'len=%d",
                       (__bridge NSString *)mark, (int)[(__bridge NSString *)mark length]];
            CFRelease(mark);
          }
          MILog(@"[MyIsland] js item '%@' mark=%@", [self labelOf:jsItem], markStr);
          OSStatus pr = AXUIElementPerformAction(jsItem, kAXPressAction);
          ok = (pr == kAXErrorSuccess);
          MILog(@"[MyIsland] press js item -> %d", (int)pr);
          CFRelease(jsItem);
        }
        CFRelease(devItem);
      }
      CFRelease(viewItem);
    }
    CFRelease(bar);
  }
  CFRelease(app);
  return ok;
}

#pragma mark - Browser player state (AX)

// Chrome keeps its audio stream open while paused, so IsRunningOutput cannot tell
// play from pause. The player button's accessible label does: it reads "Pause (k)"
// while playing and "Play (k)" while paused.
static BOOL MIIsPauseLabel(NSString *s) {
  if (!s.length) return NO;
  return [s hasPrefix:@"Pause"] || [s hasPrefix:@"暂停"];
}
static BOOL MIIsPlayLabel(NSString *s) {
  if (!s.length) return NO;
  return [s hasPrefix:@"Play"] || [s hasPrefix:@"播放"];
}

- (NSString *)labelOf:(AXUIElementRef)el {
  for (NSString *attr in @[ (__bridge NSString *)kAXDescriptionAttribute,
                            (__bridge NSString *)kAXTitleAttribute,
                            (__bridge NSString *)kAXValueAttribute ]) {
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, (__bridge CFStringRef)attr, &v) == kAXErrorSuccess && v) {
      NSString *str = [(__bridge NSString *)v copy];
      CFRelease(v);
      if (str.length) return str;
    }
  }
  return nil;
}

// Bounded breadth-first walk: Chrome's tree is large, so stop early.
- (AXUIElementRef)findPlayerToggleBFS {
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (!app) return NULL;
  AXUIElementRef root = AXUIElementCreateApplication(app.processIdentifier);
  if (!root) return NULL;
  // Chromium 默认不构建完整的 AX 树，需要显式请求；这个私有属性是通行做法。
  OSStatus st1 = AXUIElementSetAttributeValue(root, CFSTR("AXManualAccessibility"), kCFBooleanTrue);
  OSStatus st2 = AXUIElementSetAttributeValue(root, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
  MILog(@"[MyIsland] AX enable set: manual=%d enhanced=%d", (int)st1, (int)st2);
  NSMutableArray *queue = [NSMutableArray arrayWithObject:(__bridge id)root];
  int visited = 0;
  AXUIElementRef found = NULL;
  while (queue.count && visited < 6000 && !found) {
    AXUIElementRef el = (__bridge AXUIElementRef)queue.firstObject;
    [queue removeObjectAtIndex:0];
    visited++;
    NSString *label = [self labelOf:el];
    if (MIIsPauseLabel(label) || MIIsPlayLabel(label)) {
      CFTypeRef role = NULL;
      BOOL actionable = YES;
      if (AXUIElementCopyAttributeValue(el, kAXRoleAttribute, &role) == kAXErrorSuccess && role) {
        NSString *r = (__bridge NSString *)role;
        // YouTube 的播放键可能落在 button / toggle / checkbox / 匿名容器上。
        actionable = [r containsString:@"Button"] || [r containsString:@"CheckBox"] ||
                     [r containsString:@"Group"] || [r containsString:@"Unknown"];
        CFRelease(role);
      }
      if (actionable) { found = (AXUIElementRef)CFRetain(el); break; }
    }
    CFTypeRef kids = NULL;
    if (AXUIElementCopyAttributeValue(el, kAXChildrenAttribute, &kids) == kAXErrorSuccess && kids) {
      for (id child in (__bridge NSArray *)kids) [queue addObject:child];
      CFRelease(kids);
    }
  }
  CFRelease(root);
  return found;
}

- (void)refreshPlayerState {
  if (!(self.titleMedia || self.audioActive) || !AXIsProcessTrusted()) return;
  if (self.playerToggle) {
    NSString *label = [self labelOf:self.playerToggle];
    if (label) {
      BOOL playing = MIIsPauseLabel(label);
      if (playing != self.playbackPlaying) {
        self.playbackPlaying = playing;
        [self updatePlayButton];
        [self layoutPill];
        MILog(@"[MyIsland] player label=%@ -> playing=%d", label, playing);
      }
      return;
    }
    CFRelease(self.playerToggle);
    self.playerToggle = NULL;
  }
  AXUIElementRef el = [self findPlayerToggleBFS];
  if (el) {
    self.playerToggle = el;
    NSString *label = [self labelOf:el];
    BOOL playing = MIIsPauseLabel(label);
    self.playbackPlaying = playing;
    [self updatePlayButton];
    [self layoutPill];
    MILog(@"[MyIsland] found player button label=%@ playing=%d", label, playing);
  } else {
    MILog(@"[MyIsland] player button not found");
  }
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

  [self.pill orderFrontRegardless];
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
  [self startNowPlaying];
  [self startAudioMonitor];
  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserver:self
         selector:@selector(updateFrontApp:)
             name:NSWorkspaceDidActivateApplicationNotification
           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(layoutPill)
                                             name:NSApplicationDidChangeScreenParametersNotification
                                           object:nil];

  // 先试读一次页面播放状态：JS 开关没打开时 handleBrowserProbeOutput 会自动打开，
  // 同时首次调用会触发系统对“控制浏览器”的一次性授权。
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    if (![self chromiumBrowser]) return;
    [self pollBrowserPlayback];
  });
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
