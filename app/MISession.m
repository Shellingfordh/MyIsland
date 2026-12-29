#import "MISession.h"

const NSTimeInterval MIPauseHold = 300.0;
const NSTimeInterval MIStopGrace = 1.0;
const NSTimeInterval MIFallbackGrace = 3.0;

// A paused session may still change its title this soon after pausing (players
// report the track change and the pause in either order).
static const NSTimeInterval kTitleSettle = 2.0;

@implementation MISession
- (id)copyWithZone:(NSZone *)zone {
  MISession *c = [[MISession allocWithZone:zone] init];
  c.bundle = self.bundle;
  c.audioBundle = self.audioBundle;
  c.pid = self.pid;
  c.title = self.title;
  c.artist = self.artist;
  c.artworkPath = self.artworkPath;
  c.playing = self.playing;
  c.hasInfo = self.hasInfo;
  return c;
}
@end

@interface MIEntry : NSObject
@property(nonatomic, strong) MISession *session;
@property(nonatomic, assign) NSTimeInterval pausedAt;    // 0 while playing
@property(nonatomic, assign) NSTimeInterval lastPlayed;
@property(nonatomic, assign) NSTimeInterval goneAt;      // 0 while present
@property(nonatomic, assign) NSTimeInterval grace;
@end
@implementation MIEntry
@end

static BOOL MIBundleMatches(NSString *owner, NSString *candidate) {
  if (!owner.length || !candidate.length) return NO;
  return [candidate isEqualToString:owner] ||
         [candidate hasPrefix:[owner stringByAppendingString:@"."]];
}

@interface MIArbiter ()
// Only sessions that have been seen playing live here.
@property(nonatomic, strong) NSMutableDictionary<NSString *, MIEntry *> *entries;
@property(nonatomic, copy) NSString *systemBundle;
@property(nonatomic, copy) NSString *fallbackBundle;
@property(nonatomic, strong) MIEntry *fallback;
@property(nonatomic, copy) NSSet<NSString *> *audible;
@property(nonatomic, assign) NSTimeInterval lastSkipAt;
@end

@implementation MIArbiter

- (instancetype)init {
  if ((self = [super init])) {
    _entries = [NSMutableDictionary dictionary];
    _audible = [NSSet set];
  }
  return self;
}

- (BOOL)isAudible:(MISession *)s {
  for (NSString *b in self.audible) {
    if (MIBundleMatches(s.bundle, b) || MIBundleMatches(s.audioBundle, b)) return YES;
  }
  return NO;
}

// Merge a report into an entry. Returns nil when the report describes something
// that has never played: it must not take over the pill.
- (MIEntry *)merge:(MISession *)report into:(MIEntry *)entry at:(NSTimeInterval)now {
  if (entry && !report.playing) {
    BOOL newItem = report.hasInfo && report.title.length && entry.session.title.length &&
                   ![report.title isEqualToString:entry.session.title];
    BOOL settled = entry.pausedAt > 0 && now - entry.pausedAt > kTitleSettle;
    BOOL skipped = now - self.lastSkipAt < kTitleSettle;
    if (newItem && settled && !skipped) return nil;  // the paused item we knew is gone
  }
  MISession *merged = [report copy];
  if (!report.hasInfo && entry) {
    merged.title = entry.session.title;
    merged.artist = entry.session.artist;
    merged.artworkPath = entry.session.artworkPath;
  }
  if (!entry) entry = [MIEntry new];
  entry.session = merged;
  entry.goneAt = 0;
  if (report.playing) {
    entry.pausedAt = 0;
    entry.lastPlayed = now;
  } else if (entry.pausedAt == 0) {
    // Paused when first seen (for example MyIsland just started): the pause
    // time is unknown, so the hold counts from now.
    entry.pausedAt = now;
  }
  return entry;
}

- (void)reportSystem:(MISession *)session at:(NSTimeInterval)now {
  if (!session) {
    for (MIEntry *e in self.entries.allValues) {
      if (e.goneAt == 0) { e.goneAt = now; e.grace = MIStopGrace; }
    }
    return;
  }
  NSString *key = session.bundle ?: @"";
  NSString *previous = self.systemBundle;
  self.systemBundle = key;

  MIEntry *merged = [self merge:session into:self.entries[key] at:now];
  if (merged) self.entries[key] = merged;
  else [self.entries removeObjectForKey:key];

  // The system only vouches for one session. One it stopped reporting survives
  // only while it can still be heard.
  if (previous && ![previous isEqualToString:key]) {
    MIEntry *old = self.entries[previous];
    if (old && old.session.playing == NO) [self.entries removeObjectForKey:previous];
  }
  [self reportAudio:self.audible at:now];
}

- (void)reportFallback:(MISession *)session at:(NSTimeInterval)now {
  if (!session) {
    if (self.fallback && self.fallback.goneAt == 0) {
      self.fallback.goneAt = now;
      self.fallback.grace = MIFallbackGrace;
    }
    return;
  }
  NSString *key = session.bundle ?: @"";
  MIEntry *current = [key isEqualToString:self.fallbackBundle] ? self.fallback : nil;
  self.fallback = [self merge:session into:current at:now];
  self.fallbackBundle = self.fallback ? key : nil;
}

- (void)reportAudio:(NSSet<NSString *> *)bundles at:(NSTimeInterval)now {
  self.audible = bundles ?: [NSSet set];
  [self.entries enumerateKeysAndObjectsUsingBlock:^(NSString *key, MIEntry *e, BOOL *stop) {
    (void)stop;
    if ([key isEqualToString:self.systemBundle]) return;
    if ([self isAudible:e.session]) {
      e.goneAt = 0;
    } else if (e.goneAt == 0) {
      e.goneAt = now;
      e.grace = MIStopGrace;
    }
  }];
}

- (void)sourceTerminated:(NSString *)bundle {
  if (!bundle.length) return;
  for (NSString *key in self.entries.allKeys) {
    MISession *s = self.entries[key].session;
    if (MIBundleMatches(bundle, key) || MIBundleMatches(bundle, s.bundle))
      [self.entries removeObjectForKey:key];
  }
  if (MIBundleMatches(bundle, self.fallbackBundle)) {
    self.fallback = nil;
    self.fallbackBundle = nil;
  }
}

- (void)noteUserSkipAt:(NSTimeInterval)now { self.lastSkipAt = now; }

- (BOOL)expired:(MIEntry *)e at:(NSTimeInterval)now {
  if (e.goneAt > 0 && now - e.goneAt >= e.grace) return YES;
  return e.pausedAt > 0 && now - e.pausedAt >= MIPauseHold;
}

- (MIMode)modeAt:(NSTimeInterval)now
         session:(MISession **)session
    nextDeadline:(NSTimeInterval *)deadline {
  for (NSString *key in self.entries.allKeys) {
    if ([self expired:self.entries[key] at:now]) [self.entries removeObjectForKey:key];
  }
  if (self.fallback && [self expired:self.fallback at:now]) {
    self.fallback = nil;
    self.fallbackBundle = nil;
  }

  MIEntry *system = self.systemBundle ? self.entries[self.systemBundle] : nil;
  MIEntry *pick = nil;
  if (system.session.playing) {
    pick = system;
  } else {
    // Another player that was interrupted and can still be heard takes over.
    for (NSString *key in self.entries) {
      MIEntry *e = self.entries[key];
      if (e == system || !e.session.playing || ![self isAudible:e.session]) continue;
      if (!pick || e.lastPlayed > pick.lastPlayed) pick = e;
    }
    if (!pick && self.fallback.session.playing) pick = self.fallback;
    if (!pick) pick = system;
    if (!pick) pick = self.fallback;
  }

  if (deadline) {
    NSTimeInterval next = 0;
    NSMutableArray<MIEntry *> *all = [self.entries.allValues mutableCopy];
    if (self.fallback) [all addObject:self.fallback];
    for (MIEntry *e in all) {
      NSTimeInterval at = 0;
      if (e.goneAt > 0) at = e.goneAt + e.grace;
      else if (e.pausedAt > 0) at = e.pausedAt + MIPauseHold;
      if (at > 0 && (next == 0 || at < next)) next = at;
    }
    *deadline = next;
  }
  if (session) *session = [pick.session copy];
  if (!pick) return MIModeApp;
  return pick.session.playing ? MIModePlaying : MIModePaused;
}

- (BOOL)isSystemSession:(MISession *)session {
  return session && [session.bundle isEqualToString:self.systemBundle] &&
         self.entries[self.systemBundle] != nil;
}

@end
