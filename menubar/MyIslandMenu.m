// MyIsland menu bar icon — a real NSStatusItem, not a sketchybar overlay.
// Sits in the system menu bar next to Wi-Fi / battery, with a Quit entry.
#import <AppKit/AppKit.h>

static NSString *const kIconPath =
    @"~/.config/sketchybar/assets/myisland-icon.png";
static NSString *const kQuitScript =
    @"~/.config/sketchybar/plugins/quit.sh";

@interface MIStatusDelegate : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) NSStatusItem *statusItem;
@end

@implementation MIStatusDelegate

- (NSString *)quitTitle {
  NSString *lang = NSLocale.preferredLanguages.firstObject ?: @"en";
  return [lang hasPrefix:@"zh"] ? @"退出 MyIsland" : @"Quit MyIsland";
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
  (void)note;
  self.statusItem =
      [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];

  NSImage *image = [[NSImage alloc]
      initWithContentsOfFile:[kIconPath stringByExpandingTildeInPath]];
  if (image) {
    image.size = NSMakeSize(18, 18);
    self.statusItem.button.image = image;
    self.statusItem.button.imagePosition = NSImageOnly;
  } else {
    self.statusItem.button.title = @"◆";
  }
  self.statusItem.button.toolTip = @"MyIsland";

  NSMenu *menu = [NSMenu new];
  NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:[self quitTitle]
                                                action:@selector(quitMyIsland:)
                                         keyEquivalent:@""];
  quit.target = self;
  [menu addItem:quit];
  self.statusItem.menu = menu;
}

- (void)quitMyIsland:(id)sender {
  (void)sender;
  NSString *script = [kQuitScript stringByExpandingTildeInPath];
  if ([[NSFileManager defaultManager] isExecutableFileAtPath:script]) {
    NSTask *task = [NSTask new];
    task.launchPath = @"/bin/bash";
    task.arguments = @[ script ];
    @try {
      [task launch];
    } @catch (NSException *e) {
      NSLog(@"MyIsland quit task failed: %@", e);
    }
  }
  [NSApp terminate:nil];
}

@end

int main(int argc, const char *argv[]) {
  (void)argc;
  (void)argv;
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    MIStatusDelegate *delegate = [MIStatusDelegate new];
    app.delegate = delegate;
    [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [app run];
  }
  return 0;
}
