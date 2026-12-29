#import "MIGlow.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>

static const CGFloat kGlowPad = 12.0;       // fade ends inside this margin
static const CGFloat kRimWidth = 1.5;
static const CGFloat kHaloBlur = 2.6;       // points; brightest at the edge, gone a few points out
static const CFTimeInterval kSweepPeriod = 8.0;
static const CFTimeInterval kBreathPeriod = 3.6;
static const float kPlayingBacklight = 1.0;
static const float kPausedLevel = 0.3;

static NSArray<NSColor *> *MIDefaultPalette(void) {
  return @[
    [NSColor colorWithRed:0.35 green:0.62 blue:1.00 alpha:1],
    [NSColor colorWithRed:0.72 green:0.45 blue:1.00 alpha:1],
    [NSColor colorWithRed:1.00 green:0.45 blue:0.70 alpha:1],
    [NSColor colorWithRed:0.35 green:0.90 blue:0.75 alpha:1],
  ];
}

// Colours that glow on a dark desktop: keep them bright and saturated.
static NSColor *MIGlowTone(NSColor *color) {
  NSColor *c = [color colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: color;
  CGFloat h = 0, s = 0, b = 0, a = 0;
  [c getHue:&h saturation:&s brightness:&b alpha:&a];
  return [NSColor colorWithHue:h saturation:MAX(s, 0.55) brightness:MAX(b, 0.85) alpha:1];
}

static CGPathRef MICapsulePath(CGRect rect, CGFloat radius) {
  return CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
}

@interface MIGlow ()
@property(nonatomic, weak) NSPanel *pill;
@property(nonatomic, strong) NSPanel *halo;
@property(nonatomic, strong) CALayer *backlight;
@property(nonatomic, strong) CALayer *rimHost;     // clipped to the pill shape
@property(nonatomic, strong) CAGradientLayer *rimBase;
@property(nonatomic, strong) CAGradientLayer *rimSweep;
@property(nonatomic, strong) CAShapeLayer *rimMask;
@property(nonatomic, copy) NSArray<NSColor *> *palette;
@property(nonatomic, assign) MIGlowState state;
@property(nonatomic, assign) NSRect pillFrame;
@property(nonatomic, assign) CGFloat radius;
@property(nonatomic, assign) BOOL animates;
@property(nonatomic, assign) BOOL opaque;
@property(nonatomic, copy) NSString *haloKey;
@property(nonatomic, assign) BOOL preview;
@end

@implementation MIGlow

- (instancetype)initWithPill:(NSPanel *)pill {
  if (!(self = [super init])) return nil;
  _pill = pill;
  _palette = MIDefaultPalette();

  _halo = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 10, 10)
                                    styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                      backing:NSBackingStoreBuffered
                                        defer:NO];
  _halo.opaque = NO;
  _halo.backgroundColor = NSColor.clearColor;
  _halo.hasShadow = NO;
  _halo.ignoresMouseEvents = YES;  // menu bar and desktop clicks pass through
  _halo.level = pill.level;
  _halo.collectionBehavior = pill.collectionBehavior;
  NSView *haloView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)];
  haloView.wantsLayer = YES;
  _halo.contentView = haloView;
  _backlight = [CALayer layer];
  _backlight.opacity = 0;
  [haloView.layer addSublayer:_backlight];
  [pill addChildWindow:_halo ordered:NSWindowBelow];

  _rimHost = [CALayer layer];
  _rimHost.masksToBounds = YES;
  if (@available(macOS 10.15, *)) _rimHost.cornerCurve = kCACornerCurveContinuous;
  _rimBase = [CAGradientLayer layer];
  _rimBase.startPoint = CGPointMake(0, 0.5);
  _rimBase.endPoint = CGPointMake(1, 0.5);
  _rimSweep = [CAGradientLayer layer];
  _rimSweep.type = kCAGradientLayerConic;
  _rimSweep.startPoint = CGPointMake(0.5, 0.5);
  _rimSweep.endPoint = CGPointMake(0.5, 0);
  _rimMask = [CAShapeLayer layer];
  _rimMask.fillColor = NULL;
  _rimMask.strokeColor = NSColor.blackColor.CGColor;
  _rimMask.lineWidth = kRimWidth;
  _rimHost.mask = _rimMask;
  [_rimHost addSublayer:_rimBase];
  [_rimHost addSublayer:_rimSweep];
  [pill.contentView.layer addSublayer:_rimHost];

  NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
  for (NSString *name in @[ NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification,
                            NSWorkspaceScreensDidSleepNotification,
                            NSWorkspaceScreensDidWakeNotification ]) {
    [workspace.notificationCenter addObserver:self selector:@selector(refreshConditions)
                                         name:name object:nil];
  }
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshConditions)
                                            name:NSProcessInfoPowerStateDidChangeNotification
                                          object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshConditions)
                                            name:NSProcessInfoThermalStateDidChangeNotification
                                          object:nil];
  [self applyPalette];
  [self refreshConditions];
  return self;
}

#pragma mark - Conditions

- (void)previewWithoutSystemLimits {
  self.preview = YES;
  [self refreshConditions];
}

- (void)refreshConditions {
  if (self.preview) {
    self.opaque = NO;
    self.animates = YES;
    [self applyState];
    return;
  }
  NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
  BOOL reduceMotion = workspace.accessibilityDisplayShouldReduceMotion;
  BOOL lowPower = NSProcessInfo.processInfo.lowPowerModeEnabled;
  BOOL hot = NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious;
  // Reduce Transparency only solidifies the pill. The halo stays: it is the
  // light the user asked to see, and a static bitmap costs nothing to keep.
  self.opaque = workspace.accessibilityDisplayShouldReduceTransparency;
  self.animates = !reduceMotion && !lowPower && !hot;
  [self applyState];
}

#pragma mark - Colours

- (void)setColors:(NSArray<NSColor *> *)colors {
  NSMutableArray *palette = [NSMutableArray array];
  for (NSColor *c in colors) [palette addObject:MIGlowTone(c)];
  if (palette.count == 1) [palette addObject:[palette[0] blendedColorWithFraction:0.4 ofColor:NSColor.whiteColor]];
  if (!palette.count) palette = [MIDefaultPalette() mutableCopy];
  if ([palette isEqualToArray:self.palette]) return;
  self.palette = palette;
  [self applyPalette];
  [self rebuildBacklight];
}

- (NSArray *)cgColors:(BOOL)closed {
  NSMutableArray *out = [NSMutableArray array];
  for (NSColor *c in self.palette) [out addObject:(id)c.CGColor];
  if (closed && out.count) [out addObject:out.firstObject];
  return out;
}

- (void)applyPalette {
  [CATransaction begin];
  [CATransaction setAnimationDuration:0.6];
  self.rimBase.colors = [self cgColors:NO];
  // A conic sweep: transparent, a bright head, transparent. Rotating it makes
  // the light travel around the rim.
  NSColor *head = self.palette.firstObject;
  self.rimSweep.colors = @[
    (id)[head colorWithAlphaComponent:0].CGColor,
    (id)[NSColor.whiteColor colorWithAlphaComponent:0.95].CGColor,
    (id)[self.palette.lastObject colorWithAlphaComponent:0].CGColor,
    (id)[head colorWithAlphaComponent:0].CGColor,
  ];
  self.rimSweep.locations = @[ @0.0, @0.12, @0.28, @1.0 ];
  [CATransaction commit];
}

#pragma mark - Layout

- (void)layoutForPillFrame:(NSRect)frame radius:(CGFloat)radius duration:(NSTimeInterval)duration {
  BOOL sizeChanged = !NSEqualSizes(frame.size, self.pillFrame.size);
  self.pillFrame = frame;
  self.radius = radius;

  NSRect haloFrame = NSInsetRect(frame, -kGlowPad, -kGlowPad);
  [self.halo setFrame:haloFrame display:YES animate:duration > 0];

  [CATransaction begin];
  [CATransaction setAnimationDuration:duration];
  [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
  CGRect bounds = CGRectMake(0, 0, frame.size.width, frame.size.height);
  self.rimHost.frame = bounds;
  self.rimHost.cornerRadius = radius;
  self.rimBase.frame = bounds;
  // The conic layer is square and large enough to cover the pill while turning.
  CGFloat side = hypot(frame.size.width, frame.size.height);
  self.rimSweep.bounds = CGRectMake(0, 0, side, side);
  self.rimSweep.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
  self.rimMask.frame = bounds;
  CGPathRef path = MICapsulePath(CGRectInset(bounds, kRimWidth / 2, kRimWidth / 2), radius - kRimWidth / 2);
  self.rimMask.path = path;
  CGPathRelease(path);
  self.backlight.frame = CGRectMake(0, 0, haloFrame.size.width, haloFrame.size.height);
  [CATransaction commit];

  if (sizeChanged || !self.backlight.contents) [self rebuildBacklight];
}

// One blurred capsule, tinted by the palette. Redrawn only on size or colour change.
- (void)rebuildBacklight {
  NSSize pill = self.pillFrame.size;
  if (pill.width < 1 || pill.height < 1) {
    self.backlight.contents = nil;
    return;
  }
  NSString *key = [NSString stringWithFormat:@"%.0fx%.0f|%@", pill.width, pill.height, self.palette];
  if ([key isEqualToString:self.haloKey]) return;
  self.haloKey = key;

  CGFloat scale = self.pill.backingScaleFactor ?: 2.0;
  NSSize size = NSMakeSize(pill.width + 2 * kGlowPad, pill.height + 2 * kGlowPad);
  size_t w = (size_t)(size.width * scale), h = (size_t)(size.height * scale);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                          kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGContextScaleCTM(ctx, scale, scale);

  // A thin stroke just outside the edge. Blurring it is the fade: brightest
  // against the pill, weaker the farther out. A wide stroke stayed a solid band.
  CGRect capsule = CGRectMake(kGlowPad, kGlowPad, pill.width, pill.height);
  CGRect source = CGRectInset(capsule, -1.2, -1.2);
  CGPathRef path = MICapsulePath(source, self.radius + 1.2);
  CGContextSaveGState(ctx);
  CGContextAddPath(ctx, path);
  CGContextSetLineWidth(ctx, 2.4);
  // Two passes keep the edge bright after the blur spreads the light out.
  CGContextReplacePathWithStrokedPath(ctx);
  CGContextAddPath(ctx, path);
  CGContextSetLineWidth(ctx, 2.4);
  CGContextReplacePathWithStrokedPath(ctx);
  CGContextClip(ctx);
  NSMutableArray *stops = [NSMutableArray array];
  for (NSColor *c in self.palette) [stops addObject:(id)c.CGColor];
  if (stops.count) [stops addObject:stops.firstObject];
  CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)stops, NULL);
  CGContextDrawLinearGradient(ctx, gradient, CGPointMake(capsule.origin.x, CGRectGetMidY(capsule)),
                              CGPointMake(CGRectGetMaxX(capsule), CGRectGetMidY(capsule)),
                              kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
  CGGradientRelease(gradient);
  CGContextRestoreGState(ctx);
  CGPathRelease(path);

  CGImageRef raw = CGBitmapContextCreateImage(ctx);
  CIImage *blurred = [[CIImage imageWithCGImage:raw]
      imageByApplyingFilter:@"CIGaussianBlur"
        withInputParameters:@{ kCIInputRadiusKey : @(kHaloBlur * scale) }];
  (void)0;
  static CIContext *ciContext;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ ciContext = [CIContext contextWithOptions:@{ kCIContextUseSoftwareRenderer : @NO }]; });
  CGImageRef soft = [ciContext createCGImage:blurred fromRect:CGRectMake(0, 0, w, h)];
  // Clear the glass after the blur, so the fade starts at the edge and only
  // goes outward. Doing it before the blur let light bleed back into the pill.
  CGImageRef image = soft;
  if (soft) {
    CGContextRef out = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextScaleCTM(out, scale, scale);
    CGContextDrawImage(out, CGRectMake(0, 0, size.width, size.height), soft);
    CGContextSetBlendMode(out, kCGBlendModeClear);
    CGPathRef inner = MICapsulePath(CGRectInset(capsule, 0.4, 0.4), self.radius);
    CGContextAddPath(out, inner);
    CGContextFillPath(out);
    CGPathRelease(inner);
    CGImageRef punched = CGBitmapContextCreateImage(out);
    CGContextRelease(out);
    CGImageRelease(soft);
    image = punched;
  }
  self.backlight.contents = (__bridge id)(image ?: raw);
  self.backlight.contentsScale = scale;
  if (image) CGImageRelease(image);
  CGImageRelease(raw);
  CGContextRelease(ctx);
  CGColorSpaceRelease(space);
}

#pragma mark - States

- (void)setState:(MIGlowState)state {
  if (state == _state && self.rimSweep.animationKeys.count) return;
  _state = state;
  [self applyState];
}

- (CABasicAnimation *)rotationWithDuration:(CFTimeInterval)duration repeat:(BOOL)repeat {
  CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
  spin.fromValue = @0;
  spin.toValue = @(-2 * M_PI);
  spin.duration = duration;
  spin.repeatCount = repeat ? HUGE_VALF : 1;
  spin.removedOnCompletion = !repeat;
  if (@available(macOS 12.0, *)) spin.preferredFrameRateRange = CAFrameRateRangeMake(15, 30, 30);
  return spin;
}

- (void)applyState {
  BOOL media = self.state == MIGlowPlaying || self.state == MIGlowPaused;
  BOOL moving = self.animates && self.state == MIGlowPlaying;
  float rim = self.state == MIGlowApp ? 0.55 : (self.state == MIGlowPaused ? 0.7 : 1.0);
  // Visible in every mode, but only a short fade outside the edge.
  float back = self.state == MIGlowPlaying ? 0.9
             : (self.state == MIGlowPaused ? 0.55
             : (self.state == MIGlowNotification ? 0.7 : 0.42));
  if (!self.backlight.contents) { self.haloKey = nil; [self rebuildBacklight]; }

  [self.rimSweep removeAllAnimations];
  [self.backlight removeAnimationForKey:@"breathe"];
  [CATransaction begin];
  [CATransaction setAnimationDuration:0.35];
  self.rimHost.opacity = rim;
  self.rimSweep.opacity = (media && self.animates) || self.state == MIGlowNotification ? 1 : 0;
  self.rimSweep.speed = self.state == MIGlowPaused ? 0 : 1;
  self.backlight.opacity = back;
  [CATransaction commit];

  if (moving) {
    [self.rimSweep addAnimation:[self rotationWithDuration:kSweepPeriod repeat:YES] forKey:@"sweep"];
    CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"opacity"];
    breathe.fromValue = @(kPlayingBacklight * 0.7);
    breathe.toValue = @(kPlayingBacklight);
    breathe.duration = kBreathPeriod;
    breathe.autoreverses = YES;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    if (@available(macOS 12.0, *)) breathe.preferredFrameRateRange = CAFrameRateRangeMake(10, 20, 15);
    [self.backlight addAnimation:breathe forKey:@"breathe"];
  } else if (self.state == MIGlowNotification && self.animates) {
    [self.rimSweep addAnimation:[self rotationWithDuration:1.2 repeat:NO] forKey:@"sweep"];
  }
  // Freeze the sweep where it is while paused.
  if (self.state == MIGlowPaused && self.animates) {
    self.rimSweep.speed = 0;
    self.rimSweep.timeOffset = [self.rimSweep convertTime:CACurrentMediaTime() fromLayer:nil];
  } else if (self.rimSweep.speed == 0) {
    CFTimeInterval paused = self.rimSweep.timeOffset;
    self.rimSweep.speed = 1;
    self.rimSweep.timeOffset = 0;
    self.rimSweep.beginTime = 0;
    self.rimSweep.beginTime = [self.rimSweep convertTime:CACurrentMediaTime() fromLayer:nil] - paused;
  }
}

@end
