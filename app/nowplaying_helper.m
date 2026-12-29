// Long-running Now Playing event stream, hosted by /usr/bin/perl so MediaRemote
// treats the client as com.apple.perl (macOS 15.4+ ignores other processes).
//
// nowplaying.pl loads this dylib and then calls mi_stream(). Nothing runs from a
// constructor: a run loop inside dlopen would hold the loader lock and stall the
// MediaRemote callbacks. Approach after ungive/mediaremote-adapter (BSD-3).
//
// stdout: one JSON object per line, only when something changes.
//   {"active":false}
//   {"active":true,"pid":1,"bundle":"..","parent":"..","playing":true,
//    "title":"..","artist":"..","artwork":"/path"}
// stdin:  "toggle" | "next" | "prev" | "refresh". EOF ends the process.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>

typedef void (*MIRegisterFn)(dispatch_queue_t);
typedef void (*MIGetPIDFn)(dispatch_queue_t, void (^)(int));
typedef void (*MIGetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MIGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MIGetClientFn)(dispatch_queue_t, void (^)(id));
typedef Boolean (*MISendFn)(int, CFDictionaryRef);

static dispatch_queue_t gQueue;
static MIGetPIDFn gGetPID;
static MIGetPlayingFn gGetPlaying;
static MIGetInfoFn gGetInfo;
static MIGetClientFn gGetClient;
static MISendFn gSend;
static NSString *gArtDir;
static NSString *gLastLine;
static NSString *gArtPath;
static NSString *gArtTrack;
static NSUInteger gSequence;
static BOOL gRefreshPending;

static void MIWriteLine(NSDictionary *object) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                 options:NSJSONWritingSortedKeys
                                                   error:nil];
  if (!data) return;
  NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  if ([line isEqualToString:gLastLine]) return;
  gLastLine = line;
  fprintf(stdout, "%s\n", line.UTF8String);
  fflush(stdout);
}

// Artwork travels as a file, not through the pipe. The name carries a content
// hash so the app can tell a new cover from the same one.
static NSString *MIStoreArtwork(NSData *art) {
  if (!art.length || !gArtDir.length) return nil;
  const uint8_t *bytes = art.bytes;
  uint64_t hash = 1469598103934665603ULL;
  for (NSUInteger i = 0; i < art.length; i++) hash = (hash ^ bytes[i]) * 1099511628211ULL;
  NSString *path = [gArtDir stringByAppendingPathComponent:
      [NSString stringWithFormat:@"art-%016llx", hash]];
  if (![path isEqualToString:gArtPath]) {
    if (![art writeToFile:path atomically:YES]) return nil;
    if (gArtPath) [NSFileManager.defaultManager removeItemAtPath:gArtPath error:nil];
    gArtPath = path;
  }
  return path;
}

static void MIRefresh(void) {
  NSUInteger sequence = ++gSequence;
  __block int pid = -1;          // -1 = no answer yet
  __block int playing = -1;
  __block BOOL gotInfo = NO, done = NO;
  __block NSDictionary *info = nil;
  __block NSString *bundle = nil, *parent = nil;
  dispatch_group_t group = dispatch_group_create();

  if (gGetPID) {
    dispatch_group_enter(group);
    gGetPID(gQueue, ^(int value) { pid = value; dispatch_group_leave(group); });
  }
  if (gGetPlaying) {
    dispatch_group_enter(group);
    gGetPlaying(gQueue, ^(Boolean value) { playing = value ? 1 : 0; dispatch_group_leave(group); });
  }
  if (gGetInfo) {
    dispatch_group_enter(group);
    gGetInfo(gQueue, ^(CFDictionaryRef ref) {
      info = [(__bridge NSDictionary *)ref copy];
      gotInfo = YES;
      dispatch_group_leave(group);
    });
  }
  if (gGetClient) {
    dispatch_group_enter(group);
    gGetClient(gQueue, ^(id client) {
      @try {
        if ([client respondsToSelector:NSSelectorFromString(@"bundleIdentifier")])
          bundle = [client valueForKey:@"bundleIdentifier"];
        if ([client respondsToSelector:NSSelectorFromString(@"parentApplicationBundleIdentifier")])
          parent = [client valueForKey:@"parentApplicationBundleIdentifier"];
      } @catch (NSException *e) { (void)e; }
      dispatch_group_leave(group);
    });
  }

  void (^emit)(void) = ^{
    if (done || sequence != gSequence) return;
    done = YES;
    if (pid < 0) return;  // no definitive answer: keep the previous state
    if (pid == 0) {
      MIWriteLine(@{ @"active" : @NO });
      return;
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"active"] = @YES;
    out[@"pid"] = @(pid);
    if (bundle.length) out[@"bundle"] = bundle;
    if (parent.length) out[@"parent"] = parent;
    double rate = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
    out[@"playing"] = @(playing >= 0 ? playing == 1 : rate > 0.01);
    // Info that never came back must not wipe the title the app already has.
    out[@"info"] = @(gotInfo);
    NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
    NSString *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
    if (title.length) out[@"title"] = title;
    if (artist.length) out[@"artist"] = artist;
    if (gotInfo) {
      NSString *track = [NSString stringWithFormat:@"%d|%@|%@", pid, title ?: @"", artist ?: @""];
      NSString *path = MIStoreArtwork(info[@"kMRMediaRemoteNowPlayingInfoArtworkData"]);
      if (path) {
        gArtTrack = track;
        out[@"artwork"] = path;
      } else if ([track isEqualToString:gArtTrack] && gArtPath) {
        out[@"artwork"] = gArtPath;  // MediaRemote drops and reloads covers
      }
    }
    MIWriteLine(out);
  };
  dispatch_group_notify(group, gQueue, emit);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), gQueue, emit);
}

// Bursts of notifications collapse into one read.
static void MIScheduleRefresh(void) {
  dispatch_async(gQueue, ^{
    if (gRefreshPending) return;
    gRefreshPending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), gQueue, ^{
      gRefreshPending = NO;
      MIRefresh();
    });
  });
}

static void MIHandleCommand(NSString *command) {
  int code = -1;
  if ([command isEqualToString:@"toggle"]) code = 2;
  else if ([command isEqualToString:@"next"]) code = 4;
  else if ([command isEqualToString:@"prev"]) code = 5;
  if (code >= 0 && gSend) gSend(code, NULL);
  MIScheduleRefresh();
}

__attribute__((visibility("default")))
void mi_stream(void) {
  @autoreleasepool {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) exit(1);
    MIRegisterFn reg = (MIRegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    gGetPID = (MIGetPIDFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
    gGetPlaying = (MIGetPlayingFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    gGetInfo = (MIGetInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    gGetClient = (MIGetClientFn)dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    gSend = (MISendFn)dlsym(mr, "MRMediaRemoteSendCommand");
    if (!reg || !gGetPID) exit(1);

    const char *dir = getenv("MYISLAND_ART_DIR");
    if (dir) gArtDir = [NSString stringWithUTF8String:dir];
    gQueue = dispatch_queue_create("com.myisland.nowplaying", DISPATCH_QUEUE_SERIAL);
    reg(gQueue);

    for (NSString *name in @[ @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                              @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                              @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification" ]) {
      [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
          usingBlock:^(NSNotification *note) { (void)note; MIScheduleRefresh(); }];
    }

    static NSMutableString *pending;
    pending = [NSMutableString string];
    dispatch_source_t input = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, gQueue);
    dispatch_source_set_event_handler(input, ^{
      char buffer[256];
      ssize_t n = read(STDIN_FILENO, buffer, sizeof(buffer) - 1);
      if (n <= 0) exit(0);  // the app is gone
      buffer[n] = 0;
      [pending appendString:[NSString stringWithUTF8String:buffer] ?: @""];
      NSRange newline;
      while ((newline = [pending rangeOfString:@"\n"]).location != NSNotFound) {
        NSString *command = [pending substringToIndex:newline.location];
        [pending deleteCharactersInRange:NSMakeRange(0, NSMaxRange(newline))];
        MIHandleCommand(command);
      }
    });
    dispatch_resume(input);

    MIScheduleRefresh();
    CFRunLoopRun();
    exit(0);
  }
}
