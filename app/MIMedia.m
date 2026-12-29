#import "MIMedia.h"
#import <ApplicationServices/ApplicationServices.h>
#import <CoreAudio/CoreAudio.h>

void MILog(NSString *fmt, ...) {
  va_list ap; va_start(ap, fmt);
  NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  NSLog(@"%@", msg);
  NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
  NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
  NSString *path = @"/tmp/myisland-app.log";
  NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
  if (!fh) {
    [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    fh = [NSFileHandle fileHandleForWritingAtPath:path];
  }
  [fh seekToEndOfFile];
  [fh writeData:data];
  [fh closeFile];
}

static NSTimeInterval MINow(void) { return NSDate.timeIntervalSinceReferenceDate; }

static BOOL MIIsChromium(NSString *bid) {
  for (NSString *b in @[ @"com.google.Chrome", @"com.google.Chrome.canary", @"com.microsoft.edgemac",
                         @"com.brave.Browser", @"company.thebrowser.Browser" ]) {
    if ([bid isEqualToString:b] || [bid hasPrefix:[b stringByAppendingString:@"."]]) return YES;
  }
  return NO;
}

@interface MIMedia ()
@property(nonatomic, strong) MIArbiter *arbiter;
@property(nonatomic, assign, readwrite) MIMode mode;
@property(nonatomic, strong, readwrite) MISession *session;
@property(nonatomic, strong, readwrite) NSImage *artwork;
@property(nonatomic, copy) NSString *artworkPath;
@property(nonatomic, copy) NSString *publishedKey;
@property(nonatomic, strong) NSTimer *deadlineTimer;

// Now Playing stream
@property(nonatomic, strong) NSTask *stream;
@property(nonatomic, strong) NSFileHandle *streamInput;
@property(nonatomic, strong) NSMutableData *streamBuffer;
@property(nonatomic, assign) NSTimeInterval streamStartedAt;
@property(nonatomic, assign) NSTimeInterval restartDelay;
@property(nonatomic, strong) MISession *system;
// Apps that report to the system themselves never use the audio fallback.
@property(nonatomic, strong) NSMutableSet<NSString *> *registered;

// CoreAudio
@property(nonatomic, strong) NSMutableSet<NSNumber *> *watchedAudioObjects;
@property(nonatomic, copy) NSSet<NSString *> *audible;

// Web page probe
@property(nonatomic, strong) NSTimer *probeTimer;
@property(nonatomic, strong) NSRunningApplication *probeBrowser;
@property(nonatomic, assign) BOOL probeRunning;
@property(nonatomic, assign) NSInteger probeMisses;
@property(nonatomic, assign) NSInteger mediaWindowID;
@property(nonatomic, assign) NSInteger mediaTabID;
@property(nonatomic, assign) NSTimeInterval lastEnableAttemptAt;
@end

@implementation MIMedia

- (instancetype)init {
  if ((self = [super init])) {
    _arbiter = [MIArbiter new];
    _registered = [NSMutableSet set];
    _watchedAudioObjects = [NSMutableSet set];
    _audible = [NSSet set];
    _restartDelay = 1.0;
  }
  return self;
}

- (void)start {
  signal(SIGPIPE, SIG_IGN);
  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserver:self
         selector:@selector(appTerminated:)
             name:NSWorkspaceDidTerminateApplicationNotification
           object:nil];
  [self startStream];
  [self startAudioMonitor];
}

- (void)refresh {
  [self send:@"refresh"];
  [self refreshAudio];
  [self publish];
}

#pragma mark - Publishing

- (void)publish {
  MISession *picked = nil;
  NSTimeInterval deadline = 0;
  MIMode mode = [self.arbiter modeAt:MINow() session:&picked nextDeadline:&deadline];

  [self.deadlineTimer invalidate];
  self.deadlineTimer = nil;
  if (deadline > 0) {
    __weak typeof(self) weakSelf = self;
    self.deadlineTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(0.05, deadline - MINow() + 0.02)
                                                         repeats:NO
                                                           block:^(NSTimer *t) {
      (void)t;
      [weakSelf publish];
    }];
  }

  NSString *key = [NSString stringWithFormat:@"%ld|%@|%d|%@|%@|%@|%d|%d",
                   (long)mode, picked.bundle, picked.pid, picked.title, picked.artist,
                   picked.artworkPath, picked.playing, [self.arbiter isSystemSession:picked]];
  self.mode = mode;
  self.session = picked;
  if (![picked.artworkPath isEqualToString:self.artworkPath]) {
    self.artworkPath = picked.artworkPath;
    self.artwork = picked.artworkPath
        ? [[NSImage alloc] initWithData:[NSData dataWithContentsOfFile:picked.artworkPath] ?: [NSData data]]
        : nil;
  }
  if ([key isEqualToString:self.publishedKey]) return;
  self.publishedKey = key;
  MILog(@"[MyIsland] state mode=%@ source=%@ title=%@",
        mode == MIModeApp ? @"app" : (mode == MIModePlaying ? @"playing" : @"paused"),
        picked.bundle, picked.title);
  if (self.onChange) self.onChange();
}

- (NSRunningApplication *)sourceApp {
  MISession *s = self.session;
  if (!s) return nil;
  NSRunningApplication *app =
      [NSRunningApplication runningApplicationsWithBundleIdentifier:s.bundle ?: @""].firstObject;
  if (app) return app;
  return s.pid > 0 ? [NSRunningApplication runningApplicationWithProcessIdentifier:s.pid] : nil;
}

- (void)appTerminated:(NSNotification *)note {
  NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
  if (!app.bundleIdentifier) return;
  [self.arbiter sourceTerminated:app.bundleIdentifier];
  [self updateFallback];
  [self publish];
}

#pragma mark - Transport

- (BOOL)canPlayPause {
  return [self.arbiter isSystemSession:self.session] || MIIsChromium(self.session.bundle);
}

- (BOOL)canSkip {
  return [self.arbiter isSystemSession:self.session];
}

- (void)playPause {
  if ([self.arbiter isSystemSession:self.session]) [self send:@"toggle"];
  else if (MIIsChromium(self.session.bundle)) [self toggleInBrowser];
}

- (void)next { [self skip:@"next"]; }
- (void)previous { [self skip:@"prev"]; }

- (void)skip:(NSString *)command {
  if (!self.canSkip) return;
  [self.arbiter noteUserSkipAt:MINow()];
  [self send:command];
}

#pragma mark - Now Playing stream

- (void)startStream {
  NSString *script = [NSBundle.mainBundle pathForResource:@"nowplaying" ofType:@"pl"];
  if (!script) { MILog(@"[MyIsland] nowplaying.pl missing"); return; }
  NSString *art = [NSTemporaryDirectory() stringByAppendingPathComponent:@"com.myisland.art"];
  [NSFileManager.defaultManager removeItemAtPath:art error:nil];
  [NSFileManager.defaultManager createDirectoryAtPath:art withIntermediateDirectories:YES
                                           attributes:nil error:nil];

  NSTask *task = [NSTask new];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/perl"];
  task.arguments = @[ script ];
  NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
  env[@"MYISLAND_ART_DIR"] = art;
  task.environment = env;
  NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
  task.standardInput = input;
  task.standardOutput = output;
  task.standardError = [NSFileHandle fileHandleWithNullDevice];

  self.streamBuffer = [NSMutableData data];
  __weak typeof(self) weakSelf = self;
  output.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
    NSData *data = handle.availableData;
    if (!data.length) { handle.readabilityHandler = nil; return; }
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf consume:data]; });
  };
  task.terminationHandler = ^(NSTask *t) {
    int status = t.terminationStatus;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf streamEnded:status]; });
  };

  NSError *error = nil;
  if (![task launchAndReturnError:&error]) {
    MILog(@"[MyIsland] now playing stream failed: %@", error.localizedDescription);
    return;
  }
  self.stream = task;
  self.streamInput = input.fileHandleForWriting;
  self.streamStartedAt = MINow();
}

- (void)streamEnded:(int)status {
  self.stream = nil;
  self.streamInput = nil;
  // A stream that ran for a while earns a quick restart; a crash loop backs off.
  if (MINow() - self.streamStartedAt > 60.0) self.restartDelay = 1.0;
  MILog(@"[MyIsland] now playing stream ended status=%d, restart in %.0fs", status, self.restartDelay);
  __weak typeof(self) weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.restartDelay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{ [weakSelf startStream]; });
  self.restartDelay = MIN(self.restartDelay * 2.0, 60.0);
}

- (void)send:(NSString *)command {
  @try {
    [self.streamInput writeData:[[command stringByAppendingString:@"\n"]
                                    dataUsingEncoding:NSUTF8StringEncoding]];
  } @catch (NSException *e) {
    MILog(@"[MyIsland] stream write failed: %@", e.reason);
  }
}

- (void)consume:(NSData *)data {
  [self.streamBuffer appendData:data];
  while (YES) {
    const char *bytes = self.streamBuffer.bytes;
    const char *newline = memchr(bytes, '\n', self.streamBuffer.length);
    if (!newline) return;
    NSUInteger length = (NSUInteger)(newline - bytes);
    NSData *line = [self.streamBuffer subdataWithRange:NSMakeRange(0, length)];
    [self.streamBuffer replaceBytesInRange:NSMakeRange(0, length + 1) withBytes:NULL length:0];
    NSDictionary *event = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if ([event isKindOfClass:NSDictionary.class]) [self handleEvent:event];
  }
}

- (void)handleEvent:(NSDictionary *)event {
  MISession *s = nil;
  if ([event[@"active"] boolValue]) {
    s = [MISession new];
    s.pid = [event[@"pid"] intValue];
    // Safari plays through a WebKit process: the parent is the app, the bundle
    // is what CoreAudio sees.
    NSString *bundle = event[@"bundle"], *parent = event[@"parent"];
    if (!bundle.length && s.pid > 0)
      bundle = [NSRunningApplication runningApplicationWithProcessIdentifier:s.pid].bundleIdentifier;
    s.bundle = parent.length ? parent : (bundle ?: [NSString stringWithFormat:@"pid:%d", s.pid]);
    s.audioBundle = bundle;
    s.playing = [event[@"playing"] boolValue];
    s.hasInfo = [event[@"info"] boolValue];
    s.title = event[@"title"];
    s.artist = event[@"artist"];
    s.artworkPath = event[@"artwork"];
    [self.registered addObject:s.bundle];
  }
  self.system = s;
  [self.arbiter reportSystem:s at:MINow()];
  [self updateFallback];
  [self publish];
}

#pragma mark - Audio output (CoreAudio, event driven)

static AudioObjectPropertyAddress MIAddress(AudioObjectPropertySelector selector) {
  AudioObjectPropertyAddress a = {selector, kAudioObjectPropertyScopeGlobal,
                                  kAudioObjectPropertyElementMain};
  return a;
}

- (void)startAudioMonitor {
  AudioObjectPropertyAddress list = MIAddress(kAudioHardwarePropertyProcessObjectList);
  __weak typeof(self) weakSelf = self;
  OSStatus st = AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &list,
      dispatch_get_main_queue(), ^(UInt32 n, const AudioObjectPropertyAddress *a) {
    (void)n; (void)a;
    [weakSelf refreshAudio];
  });
  if (st != noErr) MILog(@"[MyIsland] audio list listener failed st=%d", (int)st);
  [self refreshAudio];
}

- (void)refreshAudio {
  AudioObjectPropertyAddress list = MIAddress(kAudioHardwarePropertyProcessObjectList);
  UInt32 size = 0;
  if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &list, 0, NULL, &size) != noErr) return;
  NSMutableData *buffer = [NSMutableData dataWithLength:size];
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &list, 0, NULL, &size,
                                 buffer.mutableBytes) != noErr) return;
  const AudioObjectID *objects = buffer.bytes;

  NSMutableSet<NSString *> *audible = [NSMutableSet set];
  NSMutableSet<NSNumber *> *present = [NSMutableSet set];
  __weak typeof(self) weakSelf = self;
  for (UInt32 i = 0; i < size / sizeof(AudioObjectID); i++) {
    AudioObjectID object = objects[i];
    [present addObject:@(object)];
    AudioObjectPropertyAddress running = MIAddress(kAudioProcessPropertyIsRunningOutput);
    if (![self.watchedAudioObjects containsObject:@(object)]) {
      AudioObjectAddPropertyListenerBlock(object, &running, dispatch_get_main_queue(),
          ^(UInt32 n, const AudioObjectPropertyAddress *a) {
        (void)n; (void)a;
        [weakSelf refreshAudio];
      });
    }
    UInt32 run = 0, runSize = sizeof(run);
    if (AudioObjectGetPropertyData(object, &running, 0, NULL, &runSize, &run) != noErr || !run) continue;
    AudioObjectPropertyAddress bundleAddress = MIAddress(kAudioProcessPropertyBundleID);
    CFStringRef bundle = NULL;
    UInt32 bundleSize = sizeof(bundle);
    if (AudioObjectGetPropertyData(object, &bundleAddress, 0, NULL, &bundleSize, &bundle) == noErr && bundle) {
      NSString *name = CFBridgingRelease(bundle);
      if (name.length) [audible addObject:name];
    }
  }
  self.watchedAudioObjects = present;

  if ([audible isEqualToSet:self.audible]) return;
  self.audible = audible;
  [self.arbiter reportAudio:audible at:MINow()];
  [self updateFallback];
  [self publish];
}

#pragma mark - Fallback for sources the system does not report

// Only apps that declare themselves as music or video players. Calls, meetings,
// games and notification sounds stay out of media mode.
- (BOOL)isMediaApp:(NSRunningApplication *)app {
  if ([app.bundleIdentifier isEqualToString:@"com.apple.podcasts"]) return YES;
  if (!app.bundleURL) return NO;
  NSString *category =
      [NSBundle bundleWithURL:app.bundleURL].infoDictionary[@"LSApplicationCategoryType"];
  return [@[ @"public.app-category.music", @"public.app-category.video",
             @"public.app-category.entertainment" ] containsObject:category ?: @""];
}

- (NSRunningApplication *)appOwningAudio:(NSString *)audioBundle {
  NSArray<NSString *> *parts = [audioBundle componentsSeparatedByString:@"."];
  for (NSUInteger n = parts.count; n >= 2; n--) {
    NSString *candidate = [[parts subarrayWithRange:NSMakeRange(0, n)] componentsJoinedByString:@"."];
    for (NSRunningApplication *app in
         [NSRunningApplication runningApplicationsWithBundleIdentifier:candidate]) {
      if (app.activationPolicy == NSApplicationActivationPolicyRegular) return app;
    }
  }
  return nil;
}

- (void)updateFallback {
  NSRunningApplication *browser = nil, *player = nil;
  for (NSString *audioBundle in self.audible) {
    NSRunningApplication *app = [self appOwningAudio:audioBundle];
    if (!app) continue;
    if (MIIsChromium(app.bundleIdentifier)) browser = app;
    else if (![self.registered containsObject:app.bundleIdentifier] && [self isMediaApp:app]) player = app;
  }

  // The page probe is only needed while a browser is audible and the system has
  // neither a playing session nor that browser's session.
  BOOL needProbe = browser && !self.system.playing && !MIIsChromium(self.system.bundle);
  if (needProbe) {
    self.probeBrowser = browser;
    if (!self.probeTimer) [self scheduleProbe:0.5];
  } else {
    [self.probeTimer invalidate];
    self.probeTimer = nil;
    self.probeMisses = 0;
  }

  if (player) {
    MISession *s = [MISession new];
    s.bundle = player.bundleIdentifier;
    s.pid = player.processIdentifier;
    s.title = [self windowTitleOf:player] ?: player.localizedName;
    s.playing = YES;
    s.hasInfo = YES;
    [self.arbiter reportFallback:s at:MINow()];
  } else if (!needProbe) {
    [self.arbiter reportFallback:nil at:MINow()];
  }
}

- (NSString *)windowTitleOf:(NSRunningApplication *)app {
  if (!AXIsProcessTrusted()) return nil;
  AXUIElementRef element = AXUIElementCreateApplication(app.processIdentifier);
  if (!element) return nil;
  CFTypeRef window = NULL, value = NULL;
  NSString *title = nil;
  if (AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute, &window) == kAXErrorSuccess && window &&
      AXUIElementCopyAttributeValue((AXUIElementRef)window, kAXTitleAttribute, &value) == kAXErrorSuccess && value) {
    title = [(__bridge NSString *)value copy];
  }
  if (value) CFRelease(value);
  if (window) CFRelease(window);
  CFRelease(element);
  return title.length ? title : nil;
}

#pragma mark - Web page probe (fallback only)

- (void)scheduleProbe:(NSTimeInterval)delay {
  [self.probeTimer invalidate];
  __weak typeof(self) weakSelf = self;
  self.probeTimer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *t) {
    (void)t;
    [weakSelf probeBrowserPage];
  }];
}

// Playing media elements win; the play button label covers players whose audio
// elements stay paused. Muted elements and live call streams are ignored.
static NSString *const kProbeJS =
    @"(function(){"
     "function scan(r,a){if(!r||!r.querySelectorAll)return;var m=r.querySelectorAll('video,audio');"
     "for(var i=0;i<m.length;i++){var e=m[i];if(e.ended||e.srcObject||e.muted||e.volume===0)continue;"
     "if(!(e.readyState>0||e.duration>0))continue;if(e.duration>0&&e.duration<5)continue;"
     "if(!e.paused)a.playing=true;else a.paused=true}"
     "var all=r.querySelectorAll('*');for(var j=0;j<all.length;j++){if(all[j].shadowRoot)scan(all[j].shadowRoot,a)}}"
     "function btn(){var b=document.querySelector('[data-testid=control-button-playpause],.ytp-play-button');"
     "if(!b)return '';var l=((b.getAttribute('aria-label')||b.getAttribute('title')||'')+'').trim();"
     "if(/^(pause|暂停|暫停)/i.test(l))return 'P';if(/^(play|播放)/i.test(l))return 'S';return ''}"
     "function txt(s){var n=document.querySelector(s);return n?(n.textContent||'').trim():''}"
     "var a={playing:false,paused:false};scan(document,a);"
     "var s=a.playing?'P':(btn()||(a.paused?'S':'N'));if(s==='N')return 'N';"
     "var name=txt('[data-testid=context-item-info-title]');"
     "var by=txt('[data-testid=context-item-info-artist]');"
     "var t=name?(by?name+' • '+by:name):String(document.title||'');"
     "return s+'\\t'+t.replace(/\\t/g,' ')})()";

// Remembered tab first, then each window's active tab. Never every background tab.
- (NSString *)probeScriptFor:(NSString *)appName js:(NSString *)js {
  return [NSString stringWithFormat:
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
     "  repeat with w in windows\n"
     "    try\n"
     "      set t to active tab of w\n"
     "      set r to (execute t javascript js)\n"
     "      if r starts with \"P\" then return r & sep & (id of w) & sep & (id of t)\n"
     "      if r starts with \"S\" and pausedPayload is \"\" then set pausedPayload to r & sep & (id of w) & sep & (id of t)\n"
     "    end try\n"
     "  end repeat\n"
     "  if pausedPayload is not \"\" then return pausedPayload\n"
     "  return \"N\"\n"
     "end tell",
     appName, js, (long)self.mediaWindowID, (long)self.mediaTabID,
     (long)self.mediaWindowID, (long)self.mediaTabID];
}

- (void)runScript:(NSString *)script completion:(void (^)(NSString *out, NSString *err))completion {
  NSTask *task = [NSTask new];
  task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
  task.arguments = @[ @"-e", script ];
  NSPipe *out = [NSPipe pipe], *err = [NSPipe pipe];
  task.standardOutput = out;
  task.standardError = err;
  task.terminationHandler = ^(NSTask *t) {
    (void)t;
    NSString *o = [[NSString alloc] initWithData:[out.fileHandleForReading readDataToEndOfFile]
                                        encoding:NSUTF8StringEncoding] ?: @"";
    NSString *e = [[NSString alloc] initWithData:[err.fileHandleForReading readDataToEndOfFile]
                                        encoding:NSUTF8StringEncoding] ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{ completion(o, e); });
  };
  NSError *error = nil;
  if (![task launchAndReturnError:&error]) {
    completion(@"", error.localizedDescription ?: @"launch failed");
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    if (task.isRunning) [task terminate];
  });
}

- (void)probeBrowserPage {
  NSRunningApplication *browser = self.probeBrowser;
  if (self.probeRunning || !browser || browser.terminated) return;
  self.probeRunning = YES;
  NSString *script = [self probeScriptFor:browser.localizedName ?: @"Google Chrome" js:kProbeJS];
  __weak typeof(self) weakSelf = self;
  [self runScript:script completion:^(NSString *out, NSString *err) {
    weakSelf.probeRunning = NO;
    if (!weakSelf.probeTimer) return;  // no longer needed
    [weakSelf handleProbe:out error:err browser:browser];
  }];
}

- (void)handleProbe:(NSString *)out error:(NSString *)err browser:(NSRunningApplication *)browser {
  NSString *raw = [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"\t"];
  NSString *code = parts.firstObject ?: @"";
  if ([code isEqualToString:@"P"] || [code isEqualToString:@"S"]) {
    self.probeMisses = 0;
    if (parts.count > 3) {
      self.mediaWindowID = parts[2].integerValue;
      self.mediaTabID = parts[3].integerValue;
    }
    MISession *s = [MISession new];
    s.bundle = browser.bundleIdentifier;
    s.pid = browser.processIdentifier;
    s.title = parts.count > 1 && parts[1].length ? parts[1] : browser.localizedName;
    s.playing = [code isEqualToString:@"P"];
    s.hasInfo = YES;
    [self.arbiter reportFallback:s at:MINow()];
  } else if ([code isEqualToString:@"N"]) {
    self.probeMisses++;
    self.mediaWindowID = self.mediaTabID = 0;
    [self.arbiter reportFallback:nil at:MINow()];
  } else {
    self.probeMisses++;
    [self handleProbeError:err browser:browser];
  }
  [self publish];
  [self scheduleProbe:self.probeMisses > 2 ? 15.0 : 3.0];
}

- (void)handleProbeError:(NSString *)err browser:(NSRunningApplication *)browser {
  if ([err containsString:@"turned off"] || [err containsString:@"Allow JavaScript from Apple Events"]) {
    if (MINow() - self.lastEnableAttemptAt < 300.0) return;
    self.lastEnableAttemptAt = MINow();
    MILog(@"[MyIsland] enabling 'Allow JavaScript from Apple Events' -> %d",
          [self enableAppleEventsJS:browser]);
  } else if (err.length) {
    MILog(@"[MyIsland] browser probe: %@", err);
  }
}

- (void)toggleInBrowser {
  NSString *js =
      @"(function(){var b=document.querySelector('[data-testid=control-button-playpause],.ytp-play-button');"
       "if(b){b.click();return 'T'}var m=document.querySelectorAll('video,audio'),p=false;"
       "for(var i=0;i<m.length;i++){if(!m[i].paused&&!m[i].muted){m[i].pause();p=true}}if(p)return 'S';"
       "for(var k=0;k<m.length;k++){if(!m[k].ended&&m[k].currentTime>0){m[k].play();return 'P'}}return 'N'})()";
  NSString *script = [self probeScriptFor:self.sourceApp.localizedName ?: @"Google Chrome" js:js];
  // The toggle result starts with T, S or P; reuse the tab search, stop at the first hit.
  script = [script stringByReplacingOccurrencesOfString:@"r starts with \"P\" or r starts with \"S\""
                                             withString:@"r is not \"N\""];
  script = [script stringByReplacingOccurrencesOfString:@"if r starts with \"P\" then"
                                             withString:@"if r is not \"N\" then"];
  __weak typeof(self) weakSelf = self;
  [self runScript:script completion:^(NSString *out, NSString *err) {
    (void)out; (void)err;
    if (weakSelf.probeTimer) [weakSelf scheduleProbe:0.3];
  }];
}

#pragma mark - Chrome "Allow JavaScript from Apple Events"

- (NSString *)labelOf:(AXUIElementRef)element {
  for (NSString *attribute in @[ @"AXDescription", @"AXTitle", @"AXValue" ]) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, (__bridge CFStringRef)attribute, &value) == kAXErrorSuccess && value) {
      id object = CFBridgingRelease(value);
      if ([object isKindOfClass:NSString.class] && [object length]) return object;
    }
  }
  return nil;
}

// Searches children and grandchildren; the returned element is retained.
- (AXUIElementRef)menuItemUnder:(AXUIElementRef)element titles:(NSArray<NSString *> *)titles {
  CFTypeRef kids = NULL;
  if (AXUIElementCopyAttributeValue(element, kAXChildrenAttribute, &kids) != kAXErrorSuccess || !kids) return NULL;
  AXUIElementRef found = NULL;
  for (id child in (__bridge NSArray *)kids) {
    AXUIElementRef c = (__bridge AXUIElementRef)child;
    if ([titles containsObject:[self labelOf:c] ?: @""]) { found = (AXUIElementRef)CFRetain(c); break; }
    CFTypeRef sub = NULL;
    if (AXUIElementCopyAttributeValue(c, kAXChildrenAttribute, &sub) == kAXErrorSuccess && sub) {
      for (id grandchild in (__bridge NSArray *)sub) {
        AXUIElementRef g = (__bridge AXUIElementRef)grandchild;
        if ([titles containsObject:[self labelOf:g] ?: @""]) { found = (AXUIElementRef)CFRetain(g); break; }
      }
      CFRelease(sub);
    }
    if (found) break;
  }
  CFRelease(kids);
  return found;
}

- (BOOL)enableAppleEventsJS:(NSRunningApplication *)browser {
  if (!browser || !AXIsProcessTrusted()) return NO;
  AXUIElementRef app = AXUIElementCreateApplication(browser.processIdentifier);
  if (!app) return NO;
  CFTypeRef bar = NULL;
  BOOL ok = NO;
  if (AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute, &bar) == kAXErrorSuccess && bar) {
    AXUIElementRef view = [self menuItemUnder:(AXUIElementRef)bar titles:@[ @"View", @"视图", @"檢視" ]];
    if (view) {
      AXUIElementPerformAction(view, kAXPressAction);
      AXUIElementRef developer = [self menuItemUnder:view titles:@[ @"Developer", @"开发者", @"開發人員" ]];
      if (developer) {
        AXUIElementPerformAction(developer, kAXPressAction);
        AXUIElementRef item = [self menuItemUnder:developer titles:@[
            @"Allow JavaScript from Apple Events", @"允许来自 Apple 事件的 JavaScript",
            @"允許來自 Apple 事件的 JavaScript" ]];
        if (item) {
          ok = AXUIElementPerformAction(item, kAXPressAction) == kAXErrorSuccess;
          CFRelease(item);
        }
        CFRelease(developer);
      }
      CFRelease(view);
    }
    CFRelease(bar);
  }
  CFRelease(app);
  return ok;
}

@end
