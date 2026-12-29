// Loaded into /usr/bin/perl so MediaRemote treats the client as com.apple.perl.
// Prints: STATE \t PID \t TITLE \t ARTIST \t BUNDLE
// STATE is P/S when info is readable, C when only the system client is known, N when empty.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

static NSString *MISafe(NSString *s) {
  if (!s.length) return @"";
  return [[s stringByReplacingOccurrencesOfString:@"\t" withString:@" "]
          stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
}

static void MIEmitNowPlaying(void) {
  void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
  if (!handle) {
    fprintf(stdout, "N\n");
    exit(1);
  }
  void (*reg)(dispatch_queue_t) = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications");
  void (*getInfo)(dispatch_queue_t, void (^)(CFDictionaryRef)) = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
  void (*getClient)(dispatch_queue_t, void (^)(id)) = dlsym(handle, "MRMediaRemoteGetNowPlayingClient");
  if (reg) reg(dispatch_get_main_queue());

  __block int pid = 0;
  __block NSString *bundle = @"";
  __block BOOL clientDone = !getClient;
  __block BOOL infoDone = !getInfo;
  __block NSString *title = nil;
  __block NSString *artist = @"";
  __block double rate = 0;

  void (^finish)(void) = ^{
    if (!clientDone || !infoDone) return;
    if (title.length) {
      fprintf(stdout, "%s\t%d\t%s\t%s\t%s\n", rate > 0.01 ? "P" : "S", pid,
              MISafe(title).UTF8String, MISafe(artist).UTF8String, MISafe(bundle).UTF8String);
    } else if (pid > 0 || bundle.length) {
      fprintf(stdout, "C\t%d\t\t\t%s\n", pid, MISafe(bundle).UTF8String);
    } else {
      fprintf(stdout, "N\n");
    }
    exit(0);
  };

  if (getClient) {
    getClient(dispatch_get_main_queue(), ^(id client) {
      @try {
        pid = [[client valueForKey:@"processIdentifier"] intValue];
        bundle = [client valueForKey:@"bundleIdentifier"] ?: @"";
      } @catch (NSException *e) { (void)e; }
      clientDone = YES;
      finish();
    });
  }
  if (getInfo) {
    getInfo(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
      NSDictionary *dict = (__bridge NSDictionary *)info;
      title = dict[@"kMRMediaRemoteNowPlayingInfoTitle"];
      artist = dict[@"kMRMediaRemoteNowPlayingInfoArtist"] ?: @"";
      rate = [dict[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
      infoDone = YES;
      finish();
    });
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
    infoDone = YES;
    clientDone = YES;
    finish();
  });
  CFRunLoopRun();
}

__attribute__((constructor))
static void MINowPlayingCtor(void) {
  @autoreleasepool { MIEmitNowPlaying(); }
}
