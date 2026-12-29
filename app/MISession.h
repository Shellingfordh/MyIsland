// Which playback session the pill shows. Pure Foundation logic so every scenario
// in DISPLAY.md can be tested without a machine that is playing something.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, MIMode) { MIModeApp = 0, MIModePlaying, MIModePaused };

extern const NSTimeInterval MIPauseHold;      // paused sessions stay this long
extern const NSTimeInterval MIStopGrace;      // gap between tracks must not flash
extern const NSTimeInterval MIFallbackGrace;  // same, for audio-only sources

@interface MISession : NSObject <NSCopying>
@property(nonatomic, copy) NSString *bundle;       // owning app
@property(nonatomic, copy) NSString *audioBundle;  // process that outputs sound, if different
@property(nonatomic, assign) pid_t pid;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *artist;
@property(nonatomic, copy) NSString *artworkPath;
@property(nonatomic, assign) BOOL playing;
@property(nonatomic, assign) BOOL hasInfo;  // NO: title fields are unknown, not empty
@end

// Sources report what they see; -modeAt: is the only place that decides.
@interface MIArbiter : NSObject

// System Now Playing. nil means the system reports no session at all.
- (void)reportSystem:(MISession *)session at:(NSTimeInterval)now;
// A source the system does not know about (web probe, music/video app audio).
- (void)reportFallback:(MISession *)session at:(NSTimeInterval)now;
// Bundle identifiers currently producing sound.
- (void)reportAudio:(NSSet<NSString *> *)bundles at:(NSTimeInterval)now;
- (void)sourceTerminated:(NSString *)bundle;
// The user pressed skip on the pill: a new title while paused is expected.
- (void)noteUserSkipAt:(NSTimeInterval)now;

- (MIMode)modeAt:(NSTimeInterval)now
         session:(MISession **)session
    nextDeadline:(NSTimeInterval *)deadline;  // 0 when nothing is scheduled

// YES when the displayed session is the one the system would send commands to.
- (BOOL)isSystemSession:(MISession *)session;
@end
