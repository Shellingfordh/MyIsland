// Scenario table for DISPLAY.md. Run with scripts/test.sh.
#import <Foundation/Foundation.h>
#import "../MISession.h"

static int gFailures = 0;

static MISession *S(NSString *bundle, NSString *title, BOOL playing) {
  MISession *s = [MISession new];
  s.bundle = bundle;
  s.title = title;
  s.playing = playing;
  s.hasInfo = YES;
  s.pid = 100;
  return s;
}

static void Expect(MIArbiter *a, NSTimeInterval now, MIMode mode, NSString *title, const char *name) {
  MISession *session = nil;
  MIMode got = [a modeAt:now session:&session nextDeadline:NULL];
  BOOL ok = got == mode && (!title || [session.title isEqualToString:title]);
  if (!ok) {
    gFailures++;
    fprintf(stderr, "FAIL %s: mode=%ld title=%s\n", name, (long)got,
            session.title ? session.title.UTF8String : "-");
  } else {
    printf("ok   %s\n", name);
  }
}

int main(void) {
  @autoreleasepool {
    NSString *chrome = @"com.google.Chrome", *iina = @"com.colliderli.iina";
    NSSet *chromeAudio = [NSSet setWithObject:@"com.google.Chrome.helper"];
    NSSet *quiet = [NSSet set];
    MIArbiter *a;

    a = [MIArbiter new];
    Expect(a, 1, MIModeApp, nil, "nothing playing shows the app");

    [a reportSystem:S(chrome, @"Song A", YES) at:10];
    Expect(a, 11, MIModePlaying, @"Song A", "playing shows the track");

    [a reportSystem:S(chrome, @"Song A", NO) at:20];
    Expect(a, 21, MIModePaused, @"Song A", "pause keeps the track");
    Expect(a, 319, MIModePaused, @"Song A", "still paused just under 5 minutes");
    Expect(a, 321, MIModeApp, nil, "paused 5 minutes returns to the app");

    [a reportSystem:S(chrome, @"Song A", YES) at:400];
    [a reportSystem:S(chrome, @"Song A", NO) at:401];
    [a reportSystem:S(chrome, @"Song A", YES) at:402];
    Expect(a, 800, MIModePlaying, @"Song A", "resume cancels the pause timeout");

    [a reportSystem:nil at:900];
    Expect(a, 900.5, MIModePlaying, @"Song A", "short gap does not flash");
    Expect(a, 901.2, MIModeApp, nil, "closing the player returns within the grace");

    a = [MIArbiter new];
    [a reportSystem:S(chrome, @"Song A", YES) at:1];
    [a reportSystem:nil at:2];
    [a reportSystem:S(chrome, @"Song B", YES) at:2.4];
    Expect(a, 5, MIModePlaying, @"Song B", "track change across a gap");

    a = [MIArbiter new];
    [a reportSystem:S(iina, @"Old file", NO) at:1];
    Expect(a, 2, MIModePaused, @"Old file", "paused at launch shows, hold counted from launch");
    Expect(a, 302, MIModeApp, nil, "that hold still ends after 5 minutes");

    a = [MIArbiter new];
    [a reportAudio:chromeAudio at:0];
    [a reportSystem:S(chrome, @"Song A", YES) at:1];
    [a reportSystem:S(iina, @"Clip", YES) at:5];
    Expect(a, 6, MIModePlaying, @"Clip", "newer source takes over");
    [a reportSystem:S(iina, @"Clip", NO) at:8];
    Expect(a, 9, MIModePlaying, @"Song A", "pausing it hands back to the audible one");
    [a reportAudio:quiet at:10];
    Expect(a, 12, MIModePaused, @"Clip", "when both stop, the paused one remains");

    a = [MIArbiter new];
    [a reportAudio:chromeAudio at:0];
    [a reportSystem:S(chrome, @"Spotify song", YES) at:1];
    [a reportAudio:quiet at:2];
    [a reportSystem:nil at:2];
    Expect(a, 4, MIModeApp, nil, "closing the tab returns to the app");

    a = [MIArbiter new];
    [a reportSystem:S(chrome, @"Spotify song", YES) at:1];
    [a reportSystem:S(chrome, @"Spotify song", NO) at:2];
    [a reportSystem:S(chrome, @"Some feed video", NO) at:60];
    Expect(a, 61, MIModeApp, nil, "a different paused item is not the old session");

    a = [MIArbiter new];
    [a reportSystem:S(chrome, @"Song A", YES) at:1];
    [a reportSystem:S(chrome, @"Song A", NO) at:2];
    [a noteUserSkipAt:30];
    [a reportSystem:S(chrome, @"Song B", NO) at:30.3];
    Expect(a, 31, MIModePaused, @"Song B", "skip while paused keeps the session");

    a = [MIArbiter new];
    [a reportSystem:S(chrome, @"Song A", YES) at:1];
    MISession *noInfo = S(chrome, nil, YES);
    noInfo.hasInfo = NO;
    [a reportSystem:noInfo at:2];
    Expect(a, 3, MIModePlaying, @"Song A", "missing metadata keeps the last title");

    a = [MIArbiter new];
    [a reportSystem:S(iina, @"Clip", YES) at:1];
    [a sourceTerminated:iina];
    Expect(a, 1.1, MIModeApp, nil, "quitting the player ends the session at once");

    a = [MIArbiter new];
    [a reportFallback:S(@"org.videolan.vlc", @"Movie", YES) at:1];
    Expect(a, 2, MIModePlaying, @"Movie", "unregistered video app uses audio fallback");
    [a reportFallback:nil at:3];
    Expect(a, 5, MIModePlaying, @"Movie", "fallback tolerates a short silence");
    Expect(a, 6.5, MIModeApp, nil, "fallback ends after silence");

    a = [MIArbiter new];
    [a reportFallback:S(@"org.videolan.vlc", @"Movie", YES) at:1];
    [a reportSystem:S(chrome, @"Song A", YES) at:2];
    Expect(a, 3, MIModePlaying, @"Song A", "system session outranks fallback");

    printf(gFailures ? "%d FAILED\n" : "all scenarios passed\n", gFailures);
  }
  return gFailures ? 1 : 0;
}
