#import "MIGlow.h"
#import <QuartzCore/QuartzCore.h>
#import <stdlib.h>

static const CGFloat kGlowPad = 16.0;       // fade reaches transparent before this edge
static const CGFloat kRimWidth = 1.5;
static const CGFloat kHaloFade = 13.0;      // points from the pill edge out to nothing
static const CGFloat kHaloSigma = 3.6;      // points; soft falloff after the bright shoulder
static const CGFloat kHaloShoulder = 1.6;   // points that stay bright just outside the edge
static const CFTimeInterval kSweepPeriod = 8.0;
static const CFTimeInterval kBreathPeriod = 3.6;

static NSArray<NSColor *> *MIDefaultPalette(void) {
  // Soft blue, violet, rose, and warm light. Used when there is no colour to sample.
  return @[
    [NSColor colorWithHue:0.58 saturation:0.50 brightness:0.98 alpha:1],
    [NSColor colorWithHue:0.70 saturation:0.46 brightness:0.98 alpha:1],
    [NSColor colorWithHue:0.90 saturation:0.42 brightness:1.00 alpha:1],
    [NSColor colorWithHue:0.06 saturation:0.48 brightness:1.00 alpha:1],
    [NSColor colorWithHue:0.48 saturation:0.40 brightness:0.98 alpha:1],
  ];
}

// Keep sampled light bright enough to read, without pushing every hue to neon.
static NSColor *MIGlowTone(NSColor *color) {
  NSColor *c = [color colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: color;
  CGFloat h = 0, s = 0, b = 0, a = 0;
  [c getHue:&h saturation:&s brightness:&b alpha:&a];
  return [NSColor colorWithHue:h saturation:MIN(0.72, MAX(s, 0.36)) brightness:MIN(1, MAX(b, 0.90)) alpha:1];
}

static CGPathRef MICapsulePath(CGRect rect, CGFloat radius) {
  return CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
}

static NSColor *MIPaletteColor(NSArray<NSColor *> *palette, CGFloat t) {
  if (!palette.count) return NSColor.whiteColor;
  if (palette.count == 1) return palette.firstObject;
  CGFloat x = t * palette.count;
  NSInteger i = (NSInteger)floor(x) % (NSInteger)palette.count;
  NSInteger j = (i + 1) % (NSInteger)palette.count;
  CGFloat f = x - floor(x);
  f = f * f * (3 - 2 * f);
  NSColor *a = [palette[i] colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: palette[i];
  NSColor *b = [palette[j] colorUsingColorSpace:NSColorSpace.genericRGBColorSpace] ?: palette[j];
  CGFloat h1 = 0, s1 = 0, v1 = 0, a1 = 0, h2 = 0, s2 = 0, v2 = 0, a2 = 0;
  // Blend along the short way around the hue circle. An RGB mix of blue and
  // amber goes grey in the middle.
  [a getHue:&h1 saturation:&s1 brightness:&v1 alpha:&a1];
  [b getHue:&h2 saturation:&s2 brightness:&v2 alpha:&a2];
  if (s1 < 0.02 && s2 < 0.02) return [a blendedColorWithFraction:f ofColor:b] ?: a;
  CGFloat dh = h2 - h1;
  if (dh > 0.5) dh -= 1;
  if (dh < -0.5) dh += 1;
  CGFloat h = h1 + dh * f;
  if (h < 0) h += 1;
  if (h >= 1) h -= 1;
  return [NSColor colorWithHue:h saturation:s1 + (s2 - s1) * f brightness:v1 + (v2 - v1) * f alpha:1];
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
  size_t w = (size_t)lrint(size.width * scale), h = (size_t)lrint(size.height * scale);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);

  // Same continuous corner as the pill, so the light follows the real edge
  // instead of a circular capsule that misses the corners.
  CGRect capsule = CGRectMake(kGlowPad, kGlowPad, pill.width, pill.height);
  CGContextRef maskCtx = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                               kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGContextScaleCTM(maskCtx, scale, scale);
  // renderInContext draws the layer at the origin, so move the origin to the pill.
  CGContextTranslateCTM(maskCtx, kGlowPad, kGlowPad);
  CALayer *shape = [CALayer layer];
  shape.bounds = CGRectMake(0, 0, capsule.size.width, capsule.size.height);
  shape.position = CGPointMake(capsule.size.width / 2.0, capsule.size.height / 2.0);
  shape.backgroundColor = NSColor.whiteColor.CGColor;
  shape.cornerRadius = self.radius;
  if (@available(macOS 10.15, *)) shape.cornerCurve = kCACornerCurveContinuous;
  shape.masksToBounds = YES;
  [shape renderInContext:maskCtx];
  uint8_t *maskPx = CGBitmapContextGetData(maskCtx);
  size_t maskStride = CGBitmapContextGetBytesPerRow(maskCtx);

  // Distance in pixels from each outside point to the pill. A chamfer pass is
  // enough here: the bitmap is only built when the size or colours change.
  size_t count = w * h;
  float *dist = malloc(count * sizeof(float));
  float *cover = malloc(count * sizeof(float));
  const float far = 1.0e6f;
  for (size_t y = 0; y < h; y++) {
    uint8_t *row = maskPx + y * maskStride;
    for (size_t x = 0; x < w; x++) {
      CGFloat a = row[x * 4 + 3] / 255.0;
      cover[y * w + x] = (float)a;
      dist[y * w + x] = a >= 0.5 ? 0 : far;
    }
  }
  const float step = 1.0f, diag = 1.41421356f;
  for (size_t y = 0; y < h; y++) {
    for (size_t x = 0; x < w; x++) {
      float *d = &dist[y * w + x];
      if (y > 0) {
        *d = fminf(*d, dist[(y - 1) * w + x] + step);
        if (x > 0) *d = fminf(*d, dist[(y - 1) * w + x - 1] + diag);
        if (x + 1 < w) *d = fminf(*d, dist[(y - 1) * w + x + 1] + diag);
      }
      if (x > 0) *d = fminf(*d, dist[y * w + x - 1] + step);
    }
  }
  for (size_t y = h; y-- > 0;) {
    for (size_t x = w; x-- > 0;) {
      float *d = &dist[y * w + x];
      if (y + 1 < h) {
        *d = fminf(*d, dist[(y + 1) * w + x] + step);
        if (x > 0) *d = fminf(*d, dist[(y + 1) * w + x - 1] + diag);
        if (x + 1 < w) *d = fminf(*d, dist[(y + 1) * w + x + 1] + diag);
      }
      if (x + 1 < w) *d = fminf(*d, dist[y * w + x + 1] + step);
    }
  }

  // Brightest against the edge, then an optical falloff. A flat band that stops
  // short reads as a cut-out ring; this eases out and is gone before the window edge.
  CGContextRef out = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                           kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  uint8_t *px = CGBitmapContextGetData(out);
  size_t stride = CGBitmapContextGetBytesPerRow(out);
  CGPoint mid = CGPointMake(CGRectGetMidX(capsule), CGRectGetMidY(capsule));
  for (size_t y = 0; y < h; y++) {
    uint8_t *row = px + y * stride;
    // Bitmap rows run top to bottom; the pill geometry is bottom-left.
    CGFloat py = size.height - ((CGFloat)y + 0.5) / scale;
    for (size_t x = 0; x < w; x++) {
      CGFloat outside = 1.0 - cover[y * w + x];
      if (outside <= 0.02) continue;
      CGFloat distPt = dist[y * w + x] / scale;
      if (distPt >= kHaloFade) continue;
      // The pill covers the innermost pixels, so hold the light for a short
      // shoulder. Otherwise only the faint tail is left outside the edge.
      CGFloat lit = distPt <= kHaloShoulder ? 0 : distPt - kHaloShoulder;
      CGFloat fade = exp(-lit / kHaloSigma);
      CGFloat tail = 1.0 - distPt / kHaloFade;
      tail = tail * tail * (3.0 - 2.0 * tail);
      CGFloat pxp = ((CGFloat)x + 0.5) / scale;
      CGFloat angle = atan2(py - mid.y, pxp - mid.x);
      CGFloat turn = (angle + M_PI) / (2.0 * M_PI);
      NSColor *color = [MIPaletteColor(self.palette, turn) colorUsingColorSpace:NSColorSpace.genericRGBColorSpace];
      CGFloat alpha = fade * tail * outside * 0.90;
      if (alpha < 0.004) continue;
      uint8_t *p = row + x * 4;
      p[0] = (uint8_t)lrint(color.redComponent * alpha * 255);
      p[1] = (uint8_t)lrint(color.greenComponent * alpha * 255);
      p[2] = (uint8_t)lrint(color.blueComponent * alpha * 255);
      p[3] = (uint8_t)lrint(alpha * 255);
    }
  }
  CGImageRef image = CGBitmapContextCreateImage(out);
  free(dist);
  free(cover);
  CGContextRelease(out);
  CGContextRelease(maskCtx);
  CGColorSpaceRelease(space);
  return image;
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
