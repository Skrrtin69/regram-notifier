// RegramNotifier core: log, intent classes, and the code that posts the notification.
// Compiled into BOTH the Intents extension (which handles the Shortcuts action)
// and the app-side dylib. No UIKit here: extensions cannot use UIApplication.
#import "RGNCore.h"
#import <unistd.h>
#import <dlfcn.h>
#import <objc/message.h>

NSString *const kRGNThread   = @"regramnotifier";
NSString *const kRGNSenderKey = @"regramnotifier.sender";
NSString *const kRGNIdPrefix = @"rgn-";
NSString *const kRGNUserInfo = @"regramnotifier";

#pragma mark - Log

static dispatch_queue_t RGNLogQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("com.regramnotifier.log", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static NSString *RGNLogPath(void) {
    static NSString *path; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!docs) docs = NSTemporaryDirectory();
        NSString *dir = [docs stringByAppendingPathComponent:@"RegramNotifier"];
        // Must stay writable while the phone is locked: the automation runs then.
        NSDictionary *attrs = @{NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication};
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:attrs error:nil];
        path = [dir stringByAppendingPathComponent:@"log.txt"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path])
            [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:attrs];
    });
    return path;
}

void RGNLog(NSString *format, ...) {
    va_list ap; va_start(ap, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    NSLog(@"[RegramNotifier] %@", msg);
    NSDate *now = [NSDate date];
    dispatch_async(RGNLogQueue(), ^{
        static NSDateFormatter *df;
        if (!df) {
            df = [NSDateFormatter new];
            df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        }
        NSString *path = RGNLogPath();
        NSDictionary *st = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
        if (st.fileSize > 1024 * 1024) {  // one rotation; 1 MB since v15 so the evidence lines survive a day
            NSString *old = [[path stringByDeletingPathExtension] stringByAppendingString:@".old.txt"];
            [[NSFileManager defaultManager] removeItemAtPath:old error:nil];
            [[NSFileManager defaultManager] moveItemAtPath:path toPath:old error:nil];
        }
        FILE *f = fopen(path.fileSystemRepresentation, "a");
        if (!f) return;
        fprintf(f, "%s [%d] %s\n", [df stringFromDate:now].UTF8String, getpid(), msg.UTF8String);
        fclose(f);
    });
}

#pragma mark - Intent classes

@implementation RegramPostNotificationIntent
@dynamic titleText, subtitleText, bodyText, countBadge;
@end

@implementation RegramPostNotificationIntentResponse
@dynamic result;
@synthesize code = _code;
- (instancetype)initWithCode:(RegramPostNotificationIntentResponseCode)code
                userActivity:(NSUserActivity *)userActivity {
    self = [super init];
    if (self) {
        _code = code;
        self.userActivity = userActivity;
    }
    return self;
}
@end

#pragma mark - Posting

NSString *RGNAuthName(UNAuthorizationStatus s) {
    switch (s) {
        case UNAuthorizationStatusNotDetermined: return @"not asked yet";
        case UNAuthorizationStatusDenied:        return @"DENIED";
        case UNAuthorizationStatusAuthorized:    return @"authorized";
        case UNAuthorizationStatusProvisional:   return @"provisional";
        default:                                 return [NSString stringWithFormat:@"status %ld", (long)s];
    }
}

BOOL RGNIsOurs(UNNotification *n) {
    return n.request.content.userInfo[kRGNUserInfo] != nil || [n.request.identifier hasPrefix:kRGNIdPrefix];
}

#pragma mark - Real identity

// Private initialiser, declared so ARC applies init-family rules (a failed init must not
// be released twice). Only ever called after instancesRespondToSelector:.
@interface UNUserNotificationCenter (RGNPrivate)
- (instancetype)initWithBundleIdentifier:(NSString *)identifier;
@end

static NSString *gRGNEntitlementID;   // identifier from the code signature, for the log

NSString *RGNRealBundleID(void) {
    static NSString *real; static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Info.plist as it is on disk: a plain file read, which the spoof does not touch.
        // This is the identifier iOS registered the app under.
        NSString *path = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Info.plist"];
        id onDisk = [NSDictionary dictionaryWithContentsOfFile:path][@"CFBundleIdentifier"];
        if ([onDisk isKindOfClass:[NSString class]] && [onDisk length]) real = onDisk;

        // Cross-check with the code signature ("TEAMID.bundle.identifier"); used only if
        // the file could not be read, and never if it is a wildcard.
        typedef void *(*CreateFn)(CFAllocatorRef);
        typedef CFTypeRef (*CopyFn)(void *, CFStringRef, CFErrorRef *);
        CreateFn create = (CreateFn)dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
        CopyFn copy = (CopyFn)dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
        if (create && copy) {
            void *task = create(kCFAllocatorDefault);
            if (task) {
                id value = CFBridgingRelease(copy(task, CFSTR("application-identifier"), NULL));
                CFRelease(task);
                if ([value isKindOfClass:[NSString class]]) {
                    NSRange dot = [(NSString *)value rangeOfString:@"."];
                    if (dot.location != NSNotFound) gRGNEntitlementID = [(NSString *)value substringFromIndex:NSMaxRange(dot)];
                }
            }
        }
        if (!real.length && gRGNEntitlementID.length && ![gRGNEntitlementID containsString:@"*"]) real = gRGNEntitlementID;
    });
    return real;
}

static NSString *gRGNCenterDescription = @"not created yet";

UNUserNotificationCenter *RGNNotificationCenter(void) {
    static UNUserNotificationCenter *center; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *seen = [NSBundle mainBundle].bundleIdentifier;
        NSString *real = RGNRealBundleID();
        BOOL spoofed = real.length && seen.length && ![real isEqualToString:seen];
#ifdef RGN_FORCE_OWN_CENTER
        // Test app only: take the same path Regram needs, although nothing is spoofed here.
        if (real.length) spoofed = YES;
#endif
        if (spoofed) {
            // Spoofed identifier: +currentNotificationCenter would speak for "seen", which iOS
            // refuses for this process (UNErrorDomain 1). Open one under the real identifier.
            @try {
                if ([UNUserNotificationCenter instancesRespondToSelector:@selector(initWithBundleIdentifier:)]) {
                    center = [[UNUserNotificationCenter alloc] initWithBundleIdentifier:real];
                    gRGNCenterDescription = [NSString stringWithFormat:@"%@ for the real identifier %@ (the app reports %@; code signature says %@)",
                                             center ? @"own centre" : @"PROBLEM: iOS returned no centre", real, seen, gRGNEntitlementID ?: @"?"];
                } else {
                    gRGNCenterDescription = [NSString stringWithFormat:@"PROBLEM: app reports %@ but is %@, and this iOS has no initWithBundleIdentifier:", seen, real];
                }
            } @catch (NSException *e) {
                center = nil;
                gRGNCenterDescription = [NSString stringWithFormat:@"PROBLEM: could not open a centre for %@ (%@)", real, e.reason];
            }
        } else {
            gRGNCenterDescription = [NSString stringWithFormat:@"the standard centre (identifier %@)", seen ?: @"?"];
        }
        if (!center) center = [UNUserNotificationCenter currentNotificationCenter];
    });
    return center;
}

NSString *RGNNotificationCenterDescription(void) {
    (void)RGNNotificationCenter();
    return gRGNCenterDescription;
}

#pragma mark - Badge
//
// Rule: a relayed notification may raise the icon's number by one, never lower it, and it
// raises it once per chat (Instagram's own number counts unread chats, not messages).
// The extension therefore needs to know what the icon shows now. In order of preference:
//   1. ask iOS for the current badge (private call, probed at run time);
//   2. the baseline Regram left: an invisible notification request for the year 2099
//      (and, as a second copy, a system-wide notify state), plus our own count since;
//   3. neither: post WITHOUT a badge. The icon keeps what it had and Regram corrects it
//      the next time it is opened.

#import <notify.h>

static NSString *const kRGNBaselineId = @"regramnotifier.badge-baseline";
static NSString *const kRGNBaselineKey = @"regramnotifier.baseline";

// The system-wide names under which the app and its extension leave each other 64-bit
// values. Such names are shared by every app on the phone, so each carries the identifier
// of the app it belongs to (otherwise the test app and Regram would read each other's).
// The extension lives in X.app/PlugIns/Y.appex and reads X.app's Info.plist for it.
static NSString *RGNAppIdentity(void) {
    static NSString *identity; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bundle = [NSBundle mainBundle].bundlePath;
        if ([bundle.pathExtension isEqualToString:@"appex"]) bundle = bundle.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        id onDisk = [NSDictionary dictionaryWithContentsOfFile:[bundle stringByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
        identity = ([onDisk isKindOfClass:[NSString class]] && [onDisk length]) ? onDisk : @"unknown";
    });
    return identity;
}

#define RGN_NOTIFY_NAME_SIZE 256
static void RGNNotifyName(const char *what, int index, char *name) {
    if (index >= 0) snprintf(name, RGN_NOTIFY_NAME_SIZE, "com.regramnotifier.%s.%d.%s", what, index, RGNAppIdentity().UTF8String);
    else snprintf(name, RGN_NOTIFY_NAME_SIZE, "com.regramnotifier.%s.%s", what, RGNAppIdentity().UTF8String);
}

static NSDictionary *RGNBaselineIn(NSArray<UNNotificationRequest *> *requests);
static void RGNWriteUnreadSlots(uint32_t stamp, NSArray<NSString *> *chats);

// The hidden request iOS is asked to keep. The first design (no content, year 2099) was
// accepted without error and then not kept, so two other shapes are tried: a calendar
// date one year ahead, and a time interval of 300 days, both with a word of content.
// It is rewritten at every count, so it only ever fires if Regram goes unused that long.
static UNNotificationRequest *RGNBaselineRequest(NSInteger variant, NSDictionary *value) {
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.body = @"Regram";
    content.userInfo = @{kRGNBaselineKey: value};
    content.interruptionLevel = UNNotificationInterruptionLevelPassive;
    UNNotificationTrigger *trigger = nil;
    if (variant == 1) {
        NSDate *date = [NSDate dateWithTimeIntervalSinceNow:365.0 * 86400];
        NSDateComponents *when = [[NSCalendar currentCalendar] components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour) fromDate:date];
        trigger = [UNCalendarNotificationTrigger triggerWithDateMatchingComponents:when repeats:NO];
    } else {
        trigger = [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:300.0 * 86400 repeats:NO];
    }
    return [UNNotificationRequest requestWithIdentifier:kRGNBaselineId content:content trigger:trigger];
}

static NSInteger gRGNBaselineVariant = 0;    // 0 = not known yet, 1 / 2 = iOS keeps that shape, -1 = it keeps neither

static void RGNStoreBaseline(NSInteger variant, NSDictionary *value, BOOL verify, void (^done)(NSError *error)) {
    // (the centre is a process-lifetime singleton: fetched inside the blocks, not captured)
    [RGNNotificationCenter() addNotificationRequest:RGNBaselineRequest(variant, value) withCompletionHandler:^(NSError *error) {
        if (error || !verify) { if (done) done(error); return; }
        UNUserNotificationCenter *center = RGNNotificationCenter();
        [center getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *requests) {
            if (RGNBaselineIn(requests)) {
                gRGNBaselineVariant = variant;
                RGNLog(@"badge: the hidden request that carries the unread-chat list IS kept by iOS (shape %ld)", (long)variant);
                if (done) done(nil);
            } else if (variant == 1) {
                RGNStoreBaseline(2, value, YES, done);
            } else {
                gRGNBaselineVariant = -1;
                [center removePendingNotificationRequestsWithIdentifiers:@[kRGNBaselineId]];
                RGNLog(@"badge: iOS keeps neither shape of the hidden request; the unread-chat list cannot reach the extension (it counts once per chat instead)");
                if (done) done(nil);
            }
        }];
    }];
}

void RGNWriteBadgeBaseline(NSInteger base, NSArray<NSString *> *chats, void (^done)(NSError *error)) {
    if (base < 0) base = 0;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    // Second copy of the number: 64 bits kept by the system under a name. High half = time, low half = number.
    static int token = 0; static dispatch_once_t once;
    dispatch_once(&once, ^{
        char name[RGN_NOTIFY_NAME_SIZE]; RGNNotifyName("badge-baseline", -1, name);
        if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) token = 0;
    });
    RGNWriteUnreadSlots((uint32_t)now, chats);                   // first, so a reader never pairs old chats with the new number
    if (token) notify_set_state(token, ((uint64_t)(uint32_t)now << 32) | (uint64_t)(uint32_t)base);

    NSInteger variant = gRGNBaselineVariant;
    if (variant < 0) { if (done) done(nil); return; }           // known not to work on this iOS
    NSMutableDictionary *value = [@{@"reset": @(now), @"base": @(base)} mutableCopy];
    if (chats) value[@"chats"] = chats;
    RGNStoreBaseline(variant > 0 ? variant : 1, value, variant == 0, done);
}

#pragma mark - Is Regram running?


void RGNHeartbeat(void) {
    static int token = 0; static dispatch_once_t once;
    dispatch_once(&once, ^{
        char name[RGN_NOTIFY_NAME_SIZE]; RGNNotifyName("alive", -1, name);
        if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) token = 0;
    });
    if (token) notify_set_state(token, (uint64_t)[NSDate date].timeIntervalSince1970);
}

BOOL RGNAppIsAlive(void) {
    int token = 0; uint64_t state = 0;
    char name[RGN_NOTIFY_NAME_SIZE]; RGNNotifyName("alive", -1, name);
    if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) return NO;
    uint32_t status = notify_get_state(token, &state);
    notify_cancel(token);
    if (status != NOTIFY_STATUS_OK || state == 0) return NO;
    return fabs([NSDate date].timeIntervalSince1970 - (double)state) < 12;      // renewed every 4 seconds
}

uint32_t RGNKeyHash(NSString *key) {
    if (!key.length) return 0;
    const char *bytes = key.UTF8String;
    uint32_t hash = 2166136261u;                                 // FNV-1a
    for (const unsigned char *p = (const unsigned char *)bytes; p && *p; p++) { hash ^= *p; hash *= 16777619u; }
    return hash ? hash : 1;
}


void RGNTellAppAboutRelay(NSString *countKey) {
    int token = 0;
    char name[RGN_NOTIFY_NAME_SIZE]; RGNNotifyName("relay", -1, name);
    if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) return;
    notify_set_state(token, ((uint64_t)(uint32_t)[NSDate date].timeIntervalSince1970 << 32) | (uint64_t)RGNKeyHash(countKey));
    notify_post(name);
    notify_cancel(token);
}

void RGNListenForRelays(void (^handler)(uint32_t keyHash, NSTimeInterval when)) {
    static int token = 0;
    if (token || !handler) return;
    char name[RGN_NOTIFY_NAME_SIZE]; RGNNotifyName("relay", -1, name);
    notify_register_dispatch(name, &token, dispatch_get_main_queue(), ^(int t) {
        uint64_t state = 0;
        if (notify_get_state(t, &state) != NOTIFY_STATUS_OK || state == 0) return;
        handler((uint32_t)(state & 0xFFFFFFFF), (NSTimeInterval)(uint32_t)(state >> 32));
    });
}

// Second way for the unread-chat list to reach the extension: one 64-bit state per chat
// (time stamp of the write + the hash of the chat's count key), under numbered names. It
// lasts as long as Regram's process exists (running or suspended), which is when it is needed.
#define RGN_UNREAD_SLOTS 48
static const uint32_t kRGNSlotsUnknown = 0xFFFFFFFF;

static void RGNSlotName(int index, char *name) { RGNNotifyName("unread", index, name); }

static void RGNWriteUnreadSlots(uint32_t stamp, NSArray<NSString *> *chats) {
    static int tokens[RGN_UNREAD_SLOTS + 1]; static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (int i = 0; i <= RGN_UNREAD_SLOTS; i++) {
            char name[RGN_NOTIFY_NAME_SIZE]; RGNSlotName(i, name);
            if (notify_register_check(name, &tokens[i]) != NOTIFY_STATUS_OK) tokens[i] = 0;
        }
    });
    uint32_t n = (chats && chats.count <= RGN_UNREAD_SLOTS) ? (uint32_t)chats.count : kRGNSlotsUnknown;
    if (n != kRGNSlotsUnknown) {
        for (uint32_t i = 0; i < n; i++)
            if (tokens[i + 1]) notify_set_state(tokens[i + 1], ((uint64_t)stamp << 32) | (uint64_t)RGNKeyHash(chats[i]));
    }
    if (tokens[0]) notify_set_state(tokens[0], ((uint64_t)stamp << 32) | (uint64_t)n);      // slot 0: how many follow
}

// The hashes written with time stamp `stamp`, or nil when the list is not known.
static NSArray<NSNumber *> *RGNReadUnreadSlots(uint32_t stamp) {
    int token = 0; uint64_t state = 0;
    char name[RGN_NOTIFY_NAME_SIZE]; RGNSlotName(0, name);
    if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) return nil;
    uint32_t status = notify_get_state(token, &state);
    notify_cancel(token);
    if (status != NOTIFY_STATUS_OK || (uint32_t)(state >> 32) != stamp) return nil;
    uint32_t n = (uint32_t)(state & 0xFFFFFFFF);
    if (n == kRGNSlotsUnknown || n > RGN_UNREAD_SLOTS) return nil;
    NSMutableArray *hashes = [NSMutableArray array];
    for (uint32_t i = 0; i < n; i++) {
        RGNSlotName((int)i + 1, name);
        if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) return nil;
        status = notify_get_state(token, &state);
        notify_cancel(token);
        if (status != NOTIFY_STATUS_OK || (uint32_t)(state >> 32) != stamp) return nil;     // half-written: not known
        [hashes addObject:@((uint32_t)(state & 0xFFFFFFFF))];
    }
    return hashes;
}

#pragma mark - Group messages

NSString *RGNGroupLabel(NSString *title, NSString *subtitle) {
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *s = [subtitle stringByTrimmingCharactersInSet:ws];
    if (!s.length) return nil;
    NSString *t = [title stringByTrimmingCharactersInSet:ws];
    if ([t caseInsensitiveCompare:@"Instagram"] == NSOrderedSame) return nil;      // the app's own name is not a sender
    return RGNSenderFromTitle(t) ? s : nil;
}

NSString *RGNGroupThread(NSString *label) {
    return [@"regramnotifier.group." stringByAppendingString:(label ?: @"").lowercaseString];
}

static NSDictionary *RGNBaselineIn(NSArray<UNNotificationRequest *> *requests) {
    for (UNNotificationRequest *r in requests) {
        if (![r.identifier isEqualToString:kRGNBaselineId]) continue;
        id value = r.content.userInfo[kRGNBaselineKey];
        if ([value isKindOfClass:[NSDictionary class]]) return value;
    }
    return nil;
}

void RGNReadBadgeBaseline(void (^done)(BOOL found, NSInteger base)) {
    [RGNNotificationCenter() getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *requests) {
        NSDictionary *b = RGNBaselineIn(requests);
        done(b != nil, [b[@"base"] respondsToSelector:@selector(integerValue)] ? [b[@"base"] integerValue] : 0);
    }];
}

// The second copy of the baseline, in the same shape as the first; nil if none.
static NSDictionary *RGNBaselineFromNotifyState(void) {
    int token = 0; uint64_t state = 0;
    char name[RGN_NOTIFY_NAME_SIZE]; RGNNotifyName("badge-baseline", -1, name);
    if (notify_register_check(name, &token) != NOTIFY_STATUS_OK) return nil;
    uint32_t status = notify_get_state(token, &state);
    notify_cancel(token);
    if (status != NOTIFY_STATUS_OK || state == 0) return nil;
    NSMutableDictionary *value = [@{@"reset": @((double)(uint32_t)(state >> 32)), @"base": @((NSInteger)(uint32_t)(state & 0xFFFFFFFF))} mutableCopy];
    NSArray *hashes = RGNReadUnreadSlots((uint32_t)(state >> 32));
    if (hashes) value[@"chatHashes"] = hashes;
    return value;
}

void RGNReadCurrentBadge(void (^done)(NSInteger value, NSString *how)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            UNUserNotificationCenter *center = RGNNotificationCenter();
            // Candidate 1: -badgeNumber, answering directly.
            SEL direct = NSSelectorFromString(@"badgeNumber");
            NSMethodSignature *sig = [center respondsToSelector:direct] ? [center methodSignatureForSelector:direct] : nil;
            if (sig && sig.numberOfArguments == 2) {
                const char *ret = sig.methodReturnType;
                if (ret[0] == '@') {
                    id v = ((id (*)(id, SEL))objc_msgSend)(center, direct);
                    if ([v respondsToSelector:@selector(integerValue)]) { done([v integerValue], @"badgeNumber"); return; }
                } else if (ret[0] == 'q' || ret[0] == 'l' || ret[0] == 'i' || ret[0] == 'Q') {
                    NSInteger v = ((NSInteger (*)(id, SEL))objc_msgSend)(center, direct);
                    if (v >= 0 && v < 1000000) { done(v, @"badgeNumber"); return; }
                }
            }
            // Candidate 2: -getBadgeNumberWithCompletionHandler:, answering through a block. The
            // block's argument may be a number object or a plain integer; both are handled.
            SEL viaBlock = NSSelectorFromString(@"getBadgeNumberWithCompletionHandler:");
            sig = [center respondsToSelector:viaBlock] ? [center methodSignatureForSelector:viaBlock] : nil;
            if (sig && sig.numberOfArguments == 3 && strncmp([sig getArgumentTypeAtIndex:2], "@?", 2) == 0) {
                void (^reply)(void *) = ^(void *raw) {
                    uintptr_t bits = (uintptr_t)raw;
                    if (bits < 1000000) { done((NSInteger)bits, @"getBadgeNumber"); return; }
                    id object = (__bridge id)raw;
                    if ([object respondsToSelector:@selector(integerValue)]) done([object integerValue], @"getBadgeNumber");
                    else done(-1, @"iOS answered with something that is not a number");
                };
                ((void (*)(id, SEL, id))objc_msgSend)(center, viaBlock, reply);
                return;
            }
            done(-1, @"this iOS offers no way to read the icon's number");
        } @catch (NSException *e) {
            done(-1, [NSString stringWithFormat:@"reading the icon's number failed (%@)", e.name]);
        }
    });
}

// What counts as "one chat" for the badge. Instagram's own number counts unread CHATS, so a
// relay adds one per chat, not per message: the same key that stacks notifications for a
// DM (one per sender), the title for anything else that has one (a group's name), and
// nothing shared for title-less notifications (likes, follows: each is its own item).
NSString *RGNCountKey(NSString *title) {
    NSString *t = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return nil;
    return RGNSenderFromTitle(t) ? RGNThreadForTitle(t) : [@"title:" stringByAppendingString:t.lowercaseString];
}

// Extension side: the badge for the notification about to be posted, or nil to leave the
// icon alone. `current` < 0 = unknown; `baseline` nil = unknown.
//
// The chats already counted are remembered until Instagram writes its own count again.
// That moment is recognised in two ways: the baseline Regram stored has a new time stamp,
// or the icon no longer shows the number this extension last put there.
static NSNumber *RGNNextBadge(NSInteger current, NSString *currentHow, NSDictionary *baseline, NSString *baselineFrom,
                              NSString *countKey, NSString **detail) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    double epoch = [d doubleForKey:@"regramnotifier.badgeEpoch"];
    NSInteger count = [d integerForKey:@"regramnotifier.badgeCount"];
    NSInteger lastSet = [d objectForKey:@"regramnotifier.badgeLastSet"] ? [d integerForKey:@"regramnotifier.badgeLastSet"] : -1;
    NSMutableArray *counted = [([d arrayForKey:@"regramnotifier.badgeChats"] ?: @[]) mutableCopy];

    BOOL haveBaseline = [baseline isKindOfClass:[NSDictionary class]];
    double reset = haveBaseline && [baseline[@"reset"] respondsToSelector:@selector(doubleValue)] ? [baseline[@"reset"] doubleValue] : 0;
    NSInteger base = haveBaseline && [baseline[@"base"] respondsToSelector:@selector(integerValue)] ? [baseline[@"base"] integerValue] : 0;

    BOOL instagramWroteSince = (haveBaseline && fabs(reset - epoch) >= 1.0) || (current >= 0 && current != lastSet);
    if (instagramWroteSince) {
        [counted removeAllObjects];
        count = 0;
        if (haveBaseline) epoch = reset;
    }
    // Chats that were already unread when Instagram wrote its number are part of that number.
    NSArray *inInstagram = haveBaseline && [baseline[@"chats"] isKindOfClass:[NSArray class]] ? baseline[@"chats"] : nil;
    NSArray *hashes = haveBaseline && [baseline[@"chatHashes"] isKindOfClass:[NSArray class]] ? baseline[@"chatHashes"] : nil;
    BOOL alreadyInInstagram = countKey && ([inInstagram containsObject:countKey] || [hashes containsObject:@(RGNKeyHash(countKey))]);
    BOOL alreadyRelayed = countKey && [counted containsObject:countKey];
    BOOL newChat = !alreadyInInstagram && !alreadyRelayed;
    if (newChat && countKey) {
        [counted addObject:countKey];
        if (counted.count > 300) [counted removeObjectAtIndex:0];
    }
    NSInteger add = newChat ? 1 : 0;
    NSString *what = newChat ? @"+ this chat" : (alreadyInInstagram ? @"this chat is already in Instagram's count" : @"this chat is already counted");
    // Which way the list of Instagram's unread chats arrived (this is how the log shows which
    // of the two ways works on this iOS).
    NSString *list = inInstagram ? [NSString stringWithFormat:@"%lu unread chat(s) known from the hidden request", (unsigned long)inInstagram.count]
                   : (hashes ? [NSString stringWithFormat:@"%lu unread chat(s) known from the notify state", (unsigned long)hashes.count]
                             : @"Instagram's unread chats not known, counting once per chat");
    what = [NSString stringWithFormat:@"%@; %@", what, list];

    NSNumber *badge = nil;
    if (current >= 0) {
        badge = @(current + add);
        *detail = [NSString stringWithFormat:@"badge %ld (icon showed %ld, %@)", (long)(current + add), (long)current, what];
    } else if (haveBaseline) {
        count += add;
        badge = @(base + count);
        *detail = [NSString stringWithFormat:@"badge %ld (%ld from Instagram + %ld chat(s) relayed since, %@; from %@)",
                   (long)(base + count), (long)base, (long)count, what, baselineFrom];
    } else {
        *detail = [NSString stringWithFormat:@"badge left as it is (%@; no baseline from Regram either)", currentHow ?: @"the icon's number could not be read"];
    }
    [d setDouble:epoch forKey:@"regramnotifier.badgeEpoch"];
    [d setInteger:count forKey:@"regramnotifier.badgeCount"];
    [d setObject:counted forKey:@"regramnotifier.badgeChats"];
    if (badge) [d setInteger:badge.integerValue forKey:@"regramnotifier.badgeLastSet"];
    return badge;
}

#pragma mark - Posting helpers

NSString *RGNSenderFromTitle(NSString *title) {
    NSString *t = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length < 1 || t.length > 30) return nil;
    static NSCharacterSet *notUsername; static dispatch_once_t once;
    dispatch_once(&once, ^{
        notUsername = [[NSCharacterSet characterSetWithCharactersInString:
                        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._"] invertedSet];
    });
    return [t rangeOfCharacterFromSet:notUsername].location == NSNotFound ? t : nil;
}

// The title that identifies the CHAT a notification belongs to. Normally the title itself.
// A missed call arrives as Title "Missed audio call" / "Missed video call" and Body
// "From <username>" (real sample): it belongs to the caller's chat, so the caller's username
// is used. Those two titles are written by Instagram and contain spaces, which a username
// cannot, so a sender cannot produce them as a DM title.
NSString *RGNChatTitle(NSString *title, NSString *body) {
    NSString *t = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if ([t caseInsensitiveCompare:@"Missed audio call"] != NSOrderedSame && [t caseInsensitiveCompare:@"Missed video call"] != NSOrderedSame) return t;
    NSString *b = [body stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (b.length > 5 && [[b substringToIndex:5] caseInsensitiveCompare:@"From "] == NSOrderedSame) {
        NSString *who = RGNSenderFromTitle([b substringFromIndex:5]);
        if (who) return who;
    }
    return t;
}

NSString *RGNThreadForTitle(NSString *title) {
    NSString *sender = RGNSenderFromTitle(title);
    // iOS stacks notifications per thread identifier: one stack per chat.
    return sender ? [@"regramnotifier.dm." stringByAppendingString:sender.lowercaseString] : kRGNThread;
}

// ---------------------------------------------------------------------------------
// Posting is bounded. Every call into iOS below answers through a completion handler,
// and iOS gives no guarantee when (or whether) that happens, least of all on a locked
// phone. So: as little as possible happens before the notification is handed over, each
// wait has a deadline, and the whole thing reports back within kRGNDeadline seconds
// whatever happens, naming the step it was waiting on.
// ---------------------------------------------------------------------------------
static const NSTimeInterval kRGNDeadline = 4.0;       // total, then "timed out while <step>"
static const NSTimeInterval kRGNBadgeWait = 1.0;      // longest the badge count may delay posting

@interface RGNPostState : NSObject
@property (atomic, copy) NSString *step;
@property (atomic, copy) void (^done)(NSString *problem, NSString *detail);
@end
@implementation RGNPostState
// Reports exactly once; later calls (a late answer after a timeout) are ignored.
- (void)finish:(NSString *)problem detail:(NSString *)detail {
    void (^done)(NSString *, NSString *) = nil;
    @synchronized (self) { done = self.done; self.done = nil; }
    if (done) done(problem, detail);
}
@end

static void RGNAfter(NSTimeInterval seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), block);
}

static NSString *const kRGNLoopMessage = @"skipped: the same notification was posted a moment ago. If this keeps happening, the automation is set to the Regram copy of Instagram; it must be the stock one.";

// Loop guard that needs no call into iOS: what this process posted last, and when.
static BOOL RGNSameTextJustPosted(NSUInteger textHash, BOOL remember) {
    static NSUInteger lastHash; static CFAbsoluteTime lastTime;
    @synchronized ([RGNPostState class]) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (remember) { lastHash = textHash; lastTime = now; return NO; }
        return lastTime > 0 && now - lastTime < 6 && lastHash == textHash;
    }
}

// The notification was refused. Find out why; if permission was never asked, ask once
// (when the action is run by hand the prompt can appear) and try again.
static void RGNExplainRefusal(UNUserNotificationCenter *center, UNNotificationRequest *req, NSError *error,
                              NSUInteger textHash, NSString *detail, RGNPostState *state) {
    state.step = @"reading the notification permission";
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus == UNAuthorizationStatusDenied) {
            [state finish:@"notifications are switched off for Regram. Turn on Settings > Notifications > Instagram (the Regram one) > Allow Notifications." detail:nil];
            return;
        }
        if (settings.authorizationStatus != UNAuthorizationStatusNotDetermined) {
            if (!error) { RGNSameTextJustPosted(textHash, YES); [state finish:nil detail:detail]; return; }   // allowed after all
            [state finish:[NSString stringWithFormat:@"iOS refused the notification: %@ (%@ %ld)", error.localizedDescription, error.domain, (long)error.code] detail:nil];
            return;
        }
        state.step = @"asking for notification permission (unlock the phone and run this action once by hand)";
        RGNLog(@"permission has never been asked: asking now");
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                              completionHandler:^(BOOL granted, NSError *askError) {
            RGNLog(@"permission request: %@%@", granted ? @"GRANTED" : @"not granted",
                   askError ? [NSString stringWithFormat:@" (%@ %ld)", askError.domain, (long)askError.code] : @"");
            if (!granted) {
                [state finish:@"Regram has no notification permission yet. Unlock the phone, run this action once by hand in Shortcuts and tap Allow if asked; or open Regram and tap Allow." detail:nil];
                return;
            }
            state.step = @"handing the notification to iOS (second try)";
            [center addNotificationRequest:req withCompletionHandler:^(NSError *again) {
                if (again) { [state finish:[NSString stringWithFormat:@"iOS refused the notification: %@", again.localizedDescription] detail:nil]; return; }
                RGNSameTextJustPosted(textHash, YES);
                [state finish:nil detail:detail];
            }];
        }];
    }];
}

void RGNPost(NSString *title, NSString *subtitle, NSString *body, BOOL countBadge,
             void (^done)(NSString *problem, NSString *detail)) {
    title = title ?: @""; subtitle = subtitle ?: @""; body = body ?: @"";
    if (!title.length && !subtitle.length && !body.length) { done(@"nothing to show: title, subtitle and body are all empty", nil); return; }

    RGNPostState *state = [RGNPostState new];
    state.done = done;
    state.step = @"starting";
    RGNAfter(kRGNDeadline, ^{
        [state finish:[NSString stringWithFormat:@"timed out after %.0f seconds while %@", kRGNDeadline, state.step] detail:nil];
    });

    NSUInteger textHash = [[NSString stringWithFormat:@"%@\n%@\n%@", title, subtitle, body] hash];
    if (RGNSameTextJustPosted(textHash, NO)) { [state finish:kRGNLoopMessage detail:nil]; return; }

    state.step = @"opening the notification centre";
    UNUserNotificationCenter *center = RGNNotificationCenter();

    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.title = title;
    content.subtitle = subtitle;
    content.body = body;
    content.sound = [UNNotificationSound defaultSound];
    // Which chat this belongs to: a group (username title + subtitle), the caller of a missed
    // call, or the sender. That decides the stack, what a tap clears and what the badge counts.
    NSString *groupLabel = RGNGroupLabel(title, subtitle);
    NSString *chatTitle = RGNChatTitle(title, body);
    NSString *countKey = nil;
    if (groupLabel) {
        content.threadIdentifier = RGNGroupThread(groupLabel);
        content.userInfo = @{kRGNUserInfo: @1, RGN_GROUP_KEY: groupLabel};
        countKey = RGNCountKey(groupLabel);              // the key the unread-chat list gives a group
    } else {
        content.threadIdentifier = RGNThreadForTitle(chatTitle);
        NSString *sender = RGNSenderFromTitle(chatTitle);
        content.userInfo = sender ? @{kRGNUserInfo: @1, kRGNSenderKey: sender} : @{kRGNUserInfo: @1};
        countKey = RGNCountKey(chatTitle);
    }
    __block NSString *ident = [kRGNIdPrefix stringByAppendingString:[NSUUID UUID].UUIDString];
    // Set when Regram itself already showed a placeholder for this chat (in-app source, POST
    // mode): the relay's copy then REPLACES that notification instead of adding a second one.
    __block NSDictionary *mergeInfo = nil;
    __block NSString *mergeThread = nil;
    // v18: Regram's own notification for this chat is already complete (it was posted with its
    // picture and the real text). While Regram runs, this relay is then the same event and is
    // not shown at all: nothing gets replaced, so nothing visibly changes after it appeared.
    __block BOOL covered = NO;

    // Asked in parallel, never waited for: it only serves to notice that iOS accepted a
    // request without error although notifications are not allowed (nothing would show).
    __block NSNumber *permission = nil;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        @synchronized (state) { permission = @(settings.authorizationStatus); }
    }];

    // Hands the notification to iOS; called exactly once.
    __block BOOL posted = NO;
    void (^post)(NSNumber *, NSString *) = ^(NSNumber *badge, NSString *detail) {
        @synchronized (state) { if (posted) return; posted = YES; }
        if (badge) content.badge = badge;
        NSDictionary *merge = nil;
        @synchronized (state) { merge = mergeInfo; }
        if (merge) {
            // Same identifier = iOS updates the placeholder in place. It already made its sound
            // and was already counted on the badge, so this one is silent and adds nothing.
            NSMutableDictionary *info = [content.userInfo mutableCopy];
            [info addEntriesFromDictionary:merge];                 // carries Instagram's thread id for the tap
            [info removeObjectForKey:RGN_INAPP_KEY];
            info[@"regramnotifier.merged"] = @1;
            // (shown as Instagram words it: sender / group label / text; the userInfo keeps the
            // group's real name from Regram's own post)
            content.userInfo = info;
            NSString *keepThread = nil;
            @synchronized (state) { keepThread = mergeThread; }
            if (keepThread) content.threadIdentifier = keepThread; // stay in the stack it was posted in
            content.sound = nil;
            content.badge = nil;
            detail = @"merged into the notification Regram had already shown for this chat";
        }
        state.step = @"handing the notification to iOS";
        UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:ident content:content trigger:nil];
        [center addNotificationRequest:req withCompletionHandler:^(NSError *error) {
            // (the centre is a process-lifetime singleton; fetched again here rather than captured)
            NSNumber *known = nil;
            @synchronized (state) { known = permission; }
            BOOL notAllowed = known && (known.integerValue == UNAuthorizationStatusDenied || known.integerValue == UNAuthorizationStatusNotDetermined);
            if (error || notAllowed) { RGNExplainRefusal(RGNNotificationCenter(), req, error, textHash, detail, state); return; }
            RGNSameTextJustPosted(textHash, YES);
            [state finish:nil detail:detail];
        }];
    };

    if (!countBadge) { post(nil, @"badge not counted"); return; }

    // Three questions to iOS, asked together, that together may hold the post up for at
    // most kRGNBadgeWait: what the icon shows now, the baseline Regram left, and what is
    // still showing (for the loop guard).
    state.step = @"reading the current badge";
    __block BOOL haveCurrent = NO, havePending = NO, haveDelivered = NO, loop = NO;
    __block NSInteger current = -1;
    __block NSString *currentHow = nil;
    __block NSDictionary *baseline = nil;
    void (^proceed)(BOOL) = ^(BOOL deadline) {
        NSInteger cur = -1; NSString *how = nil; NSDictionary *b = nil; BOOL isLoop = NO, isCovered = NO;
        @synchronized (state) {
            if (posted) return;
            // All three answers are wanted: the baseline also says which chats are already counted.
            BOOL enough = haveDelivered && haveCurrent && havePending;
            if (!deadline && !enough) return;
            cur = current; how = currentHow; b = baseline; isLoop = loop; isCovered = covered;
        }
        if (isLoop) {
            @synchronized (state) { if (posted) return; posted = YES; }
            [state finish:kRGNLoopMessage detail:nil];
            return;
        }
        // Only while Regram runs: it then notices every further message of the chat itself. If it
        // is gone, this relay is posted as a notification of its own (never merged into the
        // complete one), so that no message can go unannounced.
        if (isCovered && RGNAppIsAlive()) {
            @synchronized (state) { if (posted) return; posted = YES; }
            RGNTellAppAboutRelay(countKey);
            [state finish:nil detail:@"left to the notification Regram already shows for this message (complete, with its picture)"];
            return;
        }
        NSString *from = @"the pending request";
        if (!b) { b = RGNBaselineFromNotifyState(); from = @"the notify state"; }
        NSString *detail = nil;
        // While Regram is running, Instagram keeps the icon's number itself (and it already
        // includes this message): adding one here is what double-counted.
        if (RGNAppIsAlive()) {
            RGNTellAppAboutRelay(countKey);      // Regram adds it itself if Instagram turns out not to have noticed
            post(nil, @"badge left to Regram, which is running and shows Instagram's own count");
            return;
        }
        NSNumber *badge = RGNNextBadge(cur, how, b, from, countKey, &detail);
        post(badge, detail);
    };
    RGNAfter(kRGNBadgeWait, ^{ proceed(YES); });
    RGNReadCurrentBadge(^(NSInteger value, NSString *how) {
        @synchronized (state) { current = value; currentHow = how; haveCurrent = YES; }
        proceed(NO);
    });
    [center getPendingNotificationRequestsWithCompletionHandler:^(NSArray<UNNotificationRequest *> *requests) {
        NSDictionary *found = RGNBaselineIn(requests);
        @synchronized (state) { baseline = found; havePending = YES; }
        proceed(NO);
    }];
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        BOOL same = NO;
        NSString *thisThread = content.threadIdentifier;
        UNNotification *exactGroup = nil, *anyGroup = nil;
        NSInteger groupPlaceholders = 0;
        BOOL completeHere = NO;
        for (UNNotification *n in delivered) {
            if (!RGNIsOurs(n)) continue;
            // A placeholder Regram posted itself within the last 90 seconds and not yet replaced:
            // this relay is the same event with the real text.
            NSDictionary *info = n.request.content.userInfo;
            if (info[RGN_INAPP_KEY] && !info[@"regramnotifier.merged"] && fabs([n.date timeIntervalSinceNow]) < 90) {
                BOOL placeholderIsGroup = info[RGN_GROUP_KEY] != nil;
                // The same 1:1 chat: the same stack, or (v21) this relay is titled with one of the
                // names Regram noted for that chat. Instagram titles a message with the sender's
                // display name when there is one, Regram's stack goes by the username.
                BOOL sameStack = [n.request.content.threadIdentifier isEqualToString:thisThread] && ![thisThread isEqualToString:kRGNThread];
                NSArray *names = [info[@"regramnotifier.names"] isKindOfClass:[NSArray class]] ? info[@"regramnotifier.names"] : nil;
                NSString *relayTitle = [chatTitle stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
                BOOL sameName = !subtitle.length && relayTitle.length && [names containsObject:relayTitle];
                if (!groupLabel && !placeholderIsGroup && (sameStack || sameName)) {
                    // A complete one (v18) is never replaced; a text-only placeholder is, as before.
                    if (info[@"regramnotifier.complete"]) completeHere = YES;
                    else @synchronized (state) {
                        if (!mergeInfo) { mergeInfo = info; ident = n.request.identifier; mergeThread = n.request.content.threadIdentifier; }  // same 1:1 chat
                    }
                } else if (groupLabel && placeholderIsGroup) {
                    groupPlaceholders++;
                    anyGroup = n;
                    id name = info[RGN_GROUP_KEY];
                    if ([name isKindOfClass:[NSString class]] && [[name lowercaseString] isEqualToString:groupLabel.lowercaseString]) exactGroup = n;
                }
                continue;
            }
            // Same loop guard as above, for a copy posted by an earlier run of this extension.
            UNNotificationContent *c = n.request.content;
            if (fabs([n.date timeIntervalSinceNow]) < 6 && [c.title isEqualToString:title] &&
                [c.subtitle isEqualToString:subtitle] && [c.body isEqualToString:body]) same = YES;
        }
        // A group message: the placeholder of the group with that name, or, when the subtitle is
        // only "Group chat", the one group placeholder there is. Two candidates = no merge.
        UNNotification *group = exactGroup ?: (groupPlaceholders == 1 ? anyGroup : nil);
        if (group) {
            if (group.request.content.userInfo[@"regramnotifier.complete"]) completeHere = YES;
            else @synchronized (state) {
                if (!mergeInfo) { mergeInfo = group.request.content.userInfo; ident = group.request.identifier; mergeThread = group.request.content.threadIdentifier; }
            }
        }
        @synchronized (state) { covered = completeHere && !mergeInfo; loop = same; haveDelivered = YES; }
        proceed(NO);
    }];
}

#pragma mark - Intent handler

@implementation RGNIntentHandler

+ (instancetype)shared {
    static RGNIntentHandler *h; static dispatch_once_t once;
    dispatch_once(&once, ^{ h = [RGNIntentHandler new]; });
    return h;
}

- (void)handleRegramPostNotification:(RegramPostNotificationIntent *)intent
                          completion:(void (^)(RegramPostNotificationIntentResponse *))completion {
    NSString *title = nil, *subtitle = nil, *body = nil; NSNumber *badge = nil;
    @try {
        title = intent.titleText; subtitle = intent.subtitleText; body = intent.bodyText; badge = intent.countBadge;
    } @catch (NSException *e) {
        RGNLog(@"INTENT ERROR: could not read parameters (%@). Intents.intentdefinition was not loaded for this class.", e.reason);
    }
    BOOL countBadge = badge ? badge.boolValue : YES;
    RGNLog(@"intent received: title=%lu subtitle=%lu body=%lu chars, badge=%d",
           (unsigned long)title.length, (unsigned long)subtitle.length, (unsigned long)body.length, countBadge);
    RGNPost(title, subtitle, body, countBadge, ^(NSString *problem, NSString *detail) {
        RGNLog(@"intent result: %@", problem ?: [@"posted, " stringByAppendingString:detail ?: @""]);
        // A deliberate skip is not an error for Shortcuts (no failure alert in a loop).
        BOOL failed = problem && ![problem hasPrefix:@"skipped"];
        RegramPostNotificationIntentResponse *response = [[RegramPostNotificationIntentResponse alloc]
            initWithCode:failed ? RegramPostNotificationIntentResponseCodeFailure
                                : RegramPostNotificationIntentResponseCodeSuccess
            userActivity:nil];
        @try {
            // The version is in the result so that it can be seen which extension build answered
            // (an update's new extension is used without restarting the phone?).
            response.result = problem ? [@"Not posted (" RGN_VERSION "): " stringByAppendingString:problem]
                                      : [@"Posted (" RGN_VERSION "), " stringByAppendingString:detail ?: @""];
        } @catch (NSException *e) {
            RGNLog(@"could not set response.result (%@)", e.reason);
        }
        if (completion) completion(response);
    });
}

@end
