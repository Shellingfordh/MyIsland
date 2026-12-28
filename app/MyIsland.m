// MyIsland — native Dynamic Island pill + real menu bar status item.
// No sketchybar overlay: the window is exactly pill-sized, so it never swallows
// clicks meant for the system menu bar.
#import <AppKit/AppKit.h>

static const CGFloat kPillHeight = 32.0;
static const CGFloat kPillMaxWidth = 360.0;
static const CGFloat kPillMinWidth = 96.0;

@interface MIPillPanel : NSPanel
@end
@implementation MIPillPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface MIAppDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) MIPillPanel *pill;
@property(nonatomic, strong) NSVisualEffectView *glass;
@property(nonatomic, strong) NSImageView *iconView;
@property(nonatomic, strong) NSTextField *label;
@end

@implementation MIAppDelegate

#pragma mark - Geometry

// Menu bar height for a screen = top inset between frame and visibleFrame.
// Works for notched and non-notched screens and for any display scaling.
- (CGFloat)menuBarHeightForScreen:(NSScreen *)screen {
  CGFloat inset = NSMaxY(screen.frame) - NSMaxY(screen.visibleFrame);
  return inset > 1.0 ? inset : 24.0;
}

// Pill vertical centre == the menu bar's bottom edge, on the main screen.
- (void)layoutPill {
  NSScreen *screen = NSScreen.mainScreen;
  if (!screen) return;
  CGFloat mb = [self menuBarHeightForScreen:screen];

  CGFloat labelWidth = ceil([self.label intrinsicContentSize].width);
  CGFloat width = 14.0 + 18.0 + 8.0 + labelWidth + 16.0;
  width = MAX(kPillMinWidth, MIN(kPillMaxWidth, width));
  self.label.frame = NSMakeRect(40, 0, width - 56.0, kPillHeight);

  NSRect f = NSMakeRect(0, 0, width, kPillHeight);
  f.origin.x = round(NSMidX(screen.frame) - width / 2.0);
  f.origin.y = round(NSMaxY(screen.frame) - mb - kPillHeight / 2.0);
  [self.pill setFrame:f display:YES animate:NO];

  NSLog(@"[MyIsland] screen=%.0fx%.0f menuBar=%.0f pill=(%.0f, %.0f, %.0f, %.0f) centreY=%.0f menuBarBottom=%.0f",
        screen.frame.size.width, screen.frame.size.height, mb,
        f.origin.x, f.origin.y, f.size.width, f.size.height,
        NSMidY(f), NSMaxY(screen.frame) - mb);
}

#pragma mark - Front app

- (void)updateFrontApp:(NSNotification *)note {
  (void)note;
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  NSString *name = app.localizedName ?: @"Finder";
  self.label.stringValue = name;
  NSImage *icon = app.icon;
  if (icon) {
    icon.size = NSMakeSize(18, 18);
    self.iconView.image = icon;
  }
  [self layoutPill];
}

#pragma mark - Menu bar icon (vector, template — no bitmap white edges)

- (NSImage *)statusIcon {
  NSImage *img = [NSImage imageWithSize:NSMakeSize(18, 18)
                                flipped:NO
                         drawingHandler:^BOOL(NSRect dst) {
    (void)dst;
    [NSColor.blackColor setStroke];
    NSBezierPath *capsule =
        [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(2.5, 5.0, 13.0, 8.0)
                                       xRadius:4.0
                                       yRadius:4.0];
    capsule.lineWidth = 1.3;
    [capsule stroke];
    NSBezierPath *dot =
        [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7.5, 7.5, 3.0, 3.0)];
    [NSColor.blackColor setFill];
    [dot fill];
    return YES;
  }];
  img.template = YES;
  return img;
}

- (void)buildStatusItem {
  self.statusItem =
      [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
  self.statusItem.button.image = [self statusIcon];
  self.statusItem.button.imagePosition = NSImageOnly;
  self.statusItem.button.toolTip = @"MyIsland";

  NSMenu *menu = [NSMenu new];
  NSString *lang = NSLocale.preferredLanguages.firstObject ?: @"en";
  NSString *title = [lang hasPrefix:@"zh"] ? @"退出 MyIsland" : @"Quit MyIsland";
  NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:title
                                                action:@selector(quitMyIsland:)
                                         keyEquivalent:@""];
  quit.target = self;
  [menu addItem:quit];
  self.statusItem.menu = menu;
}

- (void)quitMyIsland:(id)sender {
  (void)sender;
  [NSApp terminate:nil];
}

#pragma mark - Pill

- (void)buildPill {
  self.pill = [[MIPillPanel alloc]
      initWithContentRect:NSMakeRect(0, 0, kPillMinWidth, kPillHeight)
                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                  backing:NSBackingStoreBuffered
                    defer:NO];
  self.pill.opaque = NO;
  self.pill.backgroundColor = NSColor.clearColor;
  self.pill.hasShadow = NO;
  self.pill.level = NSStatusWindowLevel + 1;
  self.pill.ignoresMouseEvents = NO;
  self.pill.hidesOnDeactivate = NO;
  self.pill.collectionBehavior =
      NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary |
      NSWindowCollectionBehaviorFullScreenAuxiliary;

  NSView *content = self.pill.contentView;
  content.wantsLayer = YES;
  content.layer.cornerRadius = kPillHeight / 2.0;
  content.layer.masksToBounds = YES;
  content.layer.borderWidth = 0.5;
  content.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.28].CGColor;

  self.glass = [[NSVisualEffectView alloc] initWithFrame:content.bounds];
  self.glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  self.glass.material = NSVisualEffectMaterialPopover;
  self.glass.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  self.glass.state = NSVisualEffectStateActive;
  [content addSubview:self.glass];

  self.iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(14, 7, 18, 18)];
  self.iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
  [content addSubview:self.iconView];

  self.label = [NSTextField labelWithString:@"MyIsland"];
  self.label.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium];
  self.label.textColor = NSColor.whiteColor;
  self.label.frame = NSMakeRect(40, 0, 200, kPillHeight);
  self.label.lineBreakMode = NSLineBreakByTruncatingTail;
  self.label.maximumNumberOfLines = 1;
  [content addSubview:self.label];

  NSMenu *menu = [NSMenu new];
  NSString *lang = NSLocale.preferredLanguages.firstObject ?: @"en";
  NSMenuItem *quit = [[NSMenuItem alloc]
      initWithTitle:[lang hasPrefix:@"zh"] ? @"退出 MyIsland" : @"Quit MyIsland"
             action:@selector(quitMyIsland:)
      keyEquivalent:@""];
  quit.target = self;
  [menu addItem:quit];
  self.pill.menu = menu;

  [self.pill orderFrontRegardless];
}

#pragma mark - Launch

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  (void)note;
  [self buildPill];
  [self buildStatusItem];
  [self updateFrontApp:nil];

  [NSWorkspace.sharedWorkspace.notificationCenter
      addObserver:self
         selector:@selector(updateFrontApp:)
             name:NSWorkspaceDidActivateApplicationNotification
           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(layoutPill)
                                             name:NSApplicationDidChangeScreenParametersNotification
                                           object:nil];
}

@end

int main(int argc, const char *argv[]) {
  (void)argc;
  (void)argv;
  @autoreleasepool {
    NSApplication *app = NSApplication.sharedApplication;
    MIAppDelegate *delegate = [MIAppDelegate new];
    app.delegate = delegate;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [app run];
  }
  return 0;
}
