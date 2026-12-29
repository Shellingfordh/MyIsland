#import "MIGlow.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>

static const CGFloat kGlowPad = 16.0;       // fade reaches transparent before this edge
static const CGFloat kRimWidth = 1.5;
static const CGFloat kHaloBlur = 3.2;       // points; brightest at the edge, fading outward
static const CFTimeInterval kSweepPeriod = 8.0;
static const CFTimeInterval kBreathPeriod = 3.6;

static NSArray<NSColor *> *MIDefaultPalette(void) {
  // A short spectrum, used only when the icon or cover has no colour of its own.
  return @[
    [NSColor colorWithHue:0.55 saturation:0.72 brightness:1 alpha:1],
    [NSColor colorWithHue:0.72 saturation:0.62 brightness:1 alpha:1],
    [NSColor colorWithHue:0.92 saturation:0.58 brightness:1 alpha:1],
    [NSColor colorWithHue:0.08 saturation:0.70 brightness:1 alpha:1],
    [NSColor colorWithHue:0.42 saturation:0.55 brightness:1 alpha:1],
  ];
}

// Colours that glow on a dark desktop: keep them bright and saturated.
static NSColor *MIGlowTone(NSColor *color) {
  NSColor *c = [color colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: color;
  CGFloat h = 0, s = 0, b = 0, a = 0;
  [c getHue:&h saturation:&s brightness:&b alpha:&a];
  return [NSColor colorWithHue:h saturation:MIN(1, MAX(s, 0.68)) brightness:MIN(1, MAX(b, 0.94)) alpha:1];
}

static CGPathRef MICapsulePath(CGRect rect, CGFloat radius) {
  return CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
}

@interface MIGlow ()
@property(nonatomic, weak) NSPanel *pill;
@property(nonatomic, strong) NSPanel *halo;
@property(nonatomic, strong) CALayer *backlight;
@property(nonatomic, strong) CALayer *backlightNext;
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
  _backlight.opacity = 1;
  _backlightNext = [CALayer layer];
  _backlightNext.opacity = 0;
  [haloView.layer addSublayer:_backlight];
  [haloView.layer addSublayer:_backlightNext];
  [pill addChildWindow:_halo ordered:NSWindowBelow];

  _rimHost = [CALayer layer];
  _rimHost.masksToBounds = YES;
  if (@available(macOS 10.15, *)) _rimHost.cornerCurve = kCACornerCurveContinuous;
  _rimBase = [CAGradientLayer layer];
  _rimBase.type = kCAGradientLayerConic;
  _rimBase.startPoint = CGPointMake(0.5, 0.5);
  _rimBase.endPoint = CGPointMake(0.5, 0);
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
  BOOL hot = NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious;
  // Reduce Transparency only solidifies the pill. Low Power keeps the breath:
  // it is two Core Animation layers, not per-frame drawing. Reduce Motion and
  // heat still freeze it.
  self.opaque = workspace.accessibilityDisplayShouldReduceTransparency;
  self.animates = !reduceMotion && !hot;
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
  // Conic colours need a square that covers the pill, same as the sweep.
  CGFloat rimSide = hypot(frame.size.width, frame.size.height);
  self.rimBase.bounds = CGRectMake(0, 0, rimSide, rimSide);
  self.rimBase.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
  // The conic layer is square and large enough to cover the pill while turning.
  CGFloat side = hypot(frame.size.width, frame.size.height);
  self.rimSweep.bounds = CGRectMake(0, 0, side, side);
  self.rimSweep.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
  self.rimMask.frame = bounds;
  CGPathRef path = MICapsulePath(CGRectInset(bounds, kRimWidth / 2, kRimWidth / 2), radius - kRimWidth / 2);
  self.rimMask.path = path;
  CGPathRelease(path);
  self.backlight.frame = CGRectMake(0, 0, haloFrame.size.width, haloFrame.size.height);
  self.backlightNext.frame = self.backlight.frame;
  [CATransaction commit];

  if (sizeChanged || !self.backlight.contents) [self rebuildBacklight];
}

- (NSArray *)shiftedPalette {
  if (self.palette.count < 2) return self.palette;
  NSMutableArray *shifted = [NSMutableArray arrayWithObject:self.palette.lastObject];
  for (NSUInteger i = 0; i + 1 < self.palette.count; i++) [shifted addObject:self.palette[i]];
  return shifted;
}

// Caller releases the image. Uses the current palette.
- (CGImageRef)copyHaloImage {
  NSSize pill = self.pillFrame.size;
  if (pill.width < 1 || pill.height < 1) return NULL;
  CGFloat scale = self.pill.backingScaleFactor ?: 2.0;
  NSSize size = NSMakeSize(pill.width + 2 * kGlowPad, pill.height + 2 * kGlowPad);
  size_t w = (size_t)(size.width * scale), h = (size_t)(size.height * scale);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                          kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGContextScaleCTM(ctx, scale, scale);

  // Colours run around the capsule. The blur below turns this thin ring into a
  // fade that is brightest at the edge and gone a few points out.
  CGRect capsule = CGRectMake(kGlowPad, kGlowPad, pill.width, pill.height);
  CGRect source = CGRectInset(capsule, -1.2, -1.2);
  CAGradientLayer *wrap = [CAGradientLayer layer];
  wrap.type = kCAGradientLayerConic;
  wrap.frame = CGRectMake(0, 0, size.width, size.height);
  wrap.startPoint = CGPointMake(0.5, 0.5);
  wrap.endPoint = CGPointMake(0.5, 0);
  wrap.colors = [self cgColors:YES];
  // Clip to a thin ring first. Drawing the conic colours into that clip is what
  // keeps the halo from filling the whole margin as a solid band.
  CGPathRef ring = MICapsulePath(source, self.radius + 1.2);
  CGContextSaveGState(ctx);
  CGContextAddPath(ctx, ring);
  CGContextSetLineWidth(ctx, 2.4);
  CGContextReplacePathWithStrokedPath(ctx);
  CGContextClip(ctx);
  CGContextTranslateCTM(ctx, 0, size.height);
  CGContextScaleCTM(ctx, 1, -1);
  // Extra passes add light; a normal redraw would just paint the same pixels again.
  [wrap renderInContext:ctx];
  CGContextSetBlendMode(ctx, kCGBlendModePlusLighter);
  for (int pass = 0; pass < 3; pass++) [wrap renderInContext:ctx];
  CGContextRestoreGState(ctx);
  CGPathRelease(ring);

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
  CGImageRef lit = image ?: raw;
  // Blur lowers the peak. Scale it back up once, so the edge reads clearly
  // while the outside still fades to nothing. Done only when the bitmap changes.
  size_t bw = CGImageGetWidth(lit), bh = CGImageGetHeight(lit);
  CGContextRef boost = CGBitmapContextCreate(NULL, bw, bh, 8, 0, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGContextDrawImage(boost, CGRectMake(0, 0, bw, bh), lit);
  uint8_t *px = CGBitmapContextGetData(boost);
  size_t stride = CGBitmapContextGetBytesPerRow(boost);
  for (size_t y = 0; y < bh; y++) {
    uint8_t *row = px + y * stride;
    for (size_t x = 0; x < bw; x++) {
      uint8_t *p = row + x * 4;
      if (!p[3]) continue;
      // Premultiplied: raise alpha and colour by the same ratio so the hue stays.
      CGFloat next = MIN(255.0, p[3] * 2.8);
      CGFloat ratio = next / p[3];
      CGFloat peak = MAX(p[0], MAX(p[1], p[2])) * ratio;
      if (peak > 255.0) ratio *= 255.0 / peak;  // keep the hue instead of clipping to white
      for (int c = 0; c < 3; c++) p[c] = (uint8_t)lrint(p[c] * ratio);
      p[3] = (uint8_t)lrint(MIN(255.0, p[3] * ratio));
    }
  }
  CGImageRef bright = CGBitmapContextCreateImage(boost);
  CGContextRelease(boost);
  if (image) CGImageRelease(image);
  CGImageRelease(raw);
  CGContextRelease(ctx);
  CGColorSpaceRelease(space);
  return bright;
}

- (void)rebuildBacklight {
  NSSize pill = self.pillFrame.size;
  if (pill.width < 1 || pill.height < 1) {
    self.backlight.contents = nil;
    self.backlightNext.contents = nil;
    return;
  }
  NSString *key = [NSString stringWithFormat:@"%.0fx%.0f|%@", pill.width, pill.height, self.palette];
  if ([key isEqualToString:self.haloKey]) return;
  self.haloKey = key;

  CGFloat scale = self.pill.backingScaleFactor ?: 2.0;
  CGImageRef first = [self copyHaloImage];
  self.backlight.contents = (__bridge id)first;
  self.backlight.contentsScale = scale;
  if (first) CGImageRelease(first);

  NSArray *saved = self.palette;
  self.palette = [self shiftedPalette];
  CGImageRef next = [self copyHaloImage];
  self.palette = saved;
  self.backlightNext.contents = (__bridge id)next;
  self.backlightNext.contentsScale = scale;
  if (next) CGImageRelease(next);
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
  BOOL moving = self.animates && self.state != MIGlowPaused;
  float rim = self.state == MIGlowApp ? 0.8 : (self.state == MIGlowPaused ? 0.7 : 1.0);
  float back = self.state == MIGlowPlaying ? 1.0
             : (self.state == MIGlowPaused ? 0.72
             : (self.state == MIGlowNotification ? 0.95 : 0.92));
  if (!self.backlight.contents) { self.haloKey = nil; [self rebuildBacklight]; }

  CALayer *haloLayer = self.halo.contentView.layer;
  [self.rimSweep removeAllAnimations];
  [self.rimBase removeAnimationForKey:@"drift"];
  [haloLayer removeAnimationForKey:@"breathe"];
  [self.backlightNext removeAnimationForKey:@"drift"];
  [CATransaction begin];
  [CATransaction setAnimationDuration:0.35];
  self.rimHost.opacity = rim;
  self.rimSweep.opacity = (media && self.animates) || self.state == MIGlowNotification ? 1 : 0;
  self.rimSweep.speed = self.state == MIGlowPaused ? 0 : 1;
  haloLayer.opacity = back;
  self.backlight.opacity = 1;
  self.backlightNext.opacity = moving ? 0 : 0;
  [CATransaction commit];

  if (moving) {
    if (self.state == MIGlowPlaying)
      [self.rimSweep addAnimation:[self rotationWithDuration:kSweepPeriod repeat:YES] forKey:@"sweep"];
    [self.rimBase addAnimation:[self rotationWithDuration:14.0 repeat:YES] forKey:@"drift"];

    CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"opacity"];
    breathe.fromValue = @(back * 0.62);
    breathe.toValue = @(back);
    breathe.duration = kBreathPeriod;
    breathe.autoreverses = YES;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    if (@available(macOS 12.0, *)) breathe.preferredFrameRateRange = CAFrameRateRangeMake(10, 20, 15);
    [haloLayer addAnimation:breathe forKey:@"breathe"];

    CABasicAnimation *drift = [CABasicAnimation animationWithKeyPath:@"opacity"];
    drift.fromValue = @0;
    drift.toValue = @1;
    drift.duration = 7.0;
    drift.autoreverses = YES;
    drift.repeatCount = HUGE_VALF;
    drift.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    if (@available(macOS 12.0, *)) drift.preferredFrameRateRange = CAFrameRateRangeMake(8, 15, 12);
    [self.backlightNext addAnimation:drift forKey:@"drift"];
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
