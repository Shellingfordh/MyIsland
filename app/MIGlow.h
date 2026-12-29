// Flowing rim light and backlight for the pill. Everything is drawn once into
// bitmaps and then animated by Core Animation on the render server; the app does
// no per-frame work.
#import <AppKit/AppKit.h>

typedef NS_ENUM(NSInteger, MIGlowState) {
  MIGlowApp = 0,       // thin static rim, no backlight
  MIGlowPlaying,       // rim light travels, backlight breathes
  MIGlowPaused,        // frozen, dimmed
  MIGlowNotification,  // one sweep, then back to the state underneath
};

@interface MIGlow : NSObject
@property(nonatomic, readonly) BOOL animates;  // NO: static light
@property(nonatomic, readonly) BOOL opaque;    // YES: solid pill, no backlight

- (instancetype)initWithPill:(NSPanel *)pill;

// Colours from the cover or app icon. nil restores the default palette.
// A change crossfades over 0.6 s.
- (void)setColors:(NSArray<NSColor *> *)colors;

// Call after the pill frame changed. duration 0 lays out immediately.
- (void)layoutForPillFrame:(NSRect)frame radius:(CGFloat)radius duration:(NSTimeInterval)duration;

- (void)setState:(MIGlowState)state;
// Re-read Reduce Motion, Reduce Transparency, Low Power and thermal state.
- (void)refreshConditions;
// Offscreen previews only: ignore the system conditions above.
- (void)previewWithoutSystemLimits;
@end
