// Collects what is playing and tells the UI when the answer changes.
// Sources: the system Now Playing stream (events), CoreAudio output flags
// (events), and a web page probe that only runs when the stream cannot see a
// browser that is audibly playing. Nothing polls while nothing plays.
#import <AppKit/AppKit.h>
#import "MISession.h"

void MILog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

@interface MIMedia : NSObject
@property(nonatomic, readonly) MIMode mode;
@property(nonatomic, readonly) MISession *session;            // nil in app mode
@property(nonatomic, readonly) NSRunningApplication *sourceApp;
@property(nonatomic, readonly) NSImage *artwork;
@property(nonatomic, readonly) BOOL canPlayPause;
@property(nonatomic, readonly) BOOL canSkip;
@property(nonatomic, copy) void (^onChange)(void);

- (void)start;
- (void)refresh;  // after wake or a screen change
- (void)playPause;
- (void)next;
- (void)previous;
@end
