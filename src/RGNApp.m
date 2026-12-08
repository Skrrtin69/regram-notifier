// RegramNotifier app side: a dylib loaded into Regram's main process.
//
// It does NOT handle the Shortcuts action (the Intents extension does). It only makes
// the re-posted notifications behave well inside Instagram:
//   - asks for notification permission the first time Regram is opened,
//   - keeps Instagram's own notification code away from notifications it did not
//     create (a tap on ours simply opens the app),
//   - shows no banner for ours while Regram is already on screen,
//   - on a tap, clears only the notifications of that same sender (opening the app from its
//     icon clears no notifications),
//   - keeps the icon badge: Instagram's own unread count whenever it writes one, plus one
//     per notification relayed since,
//   - opens the page that matches the tapped notification (RGNRouting.m),
//   - writes a self-check log to Documents/RegramNotifier/log.txt (Files app).
//
// Pure Objective-C runtime swizzling: there is no Substrate on a stock iPhone.
// The same file is built as a jailbreak tweak and into the test app.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "RGNCore.h"
#import "RGNRouting.h"

extern void RGNForwardSetup(void);                               // RGNForward.m
extern NSString *const kRGNFromRegramKey;
extern void RGNInAppSetup(void);                                 // RGNInApp.m
extern void RGNPhotoRelayArrived(void);                          // RGNInApp.m (v16 photo previews)
extern void RGNInAppInboxMayHaveChanged(NSString *reason);

#pragma mark - Notification delegate hooks

static BOOL RGNMarkHooked(Class cls) {
    static NSMutableSet *seen; static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });
    @synchronized (seen) {
        NSString *key = NSStringFromClass(cls);
        if ([seen containsObject:key]) return NO;
        [seen addObject:key];
        return YES;
    }
}

#ifdef RGN_KEEP_FOREIGN_BADGE
static const BOOL kRGNOwnsBadge = NO;    // real Instagram sets the badge itself; leave it alone
#else
static const BOOL kRGNOwnsBadge = YES;   // sideloaded Regram gets no pushes: the badge is only ever ours
#endif

// A relayed notification was tapped: the user is going to that chat, so the other
// notifications from the SAME sender are read too. Every other sender's stay.
static void RGNClearThreadOfTappedNotification(UNNotification *tapped) {
    NSString *thread = tapped.request.content.threadIdentifier;
    NSString *tappedId = tapped.request.identifier;
    NSDictionary *tappedInfo = tapped.request.content.userInfo;
    BOOL isGroup = tappedInfo[RGN_GROUP_KEY] != nil;
    BOOL isDM = (tappedInfo[kRGNSenderKey] != nil || isGroup) && thread.length > 0;      // "a chat": one person, or one group
    UNUserNotificationCenter *center = RGNNotificationCenter();
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        NSMutableArray *remove = [NSMutableArray array];
        NSInteger remaining = 0;
        for (UNNotification *n in delivered) {
            if (!RGNIsOurs(n)) continue;
            // Only chats are grouped (one stack per sender, one per group). The shared stack of
            // everything else (likes, follows) is unrelated items: a tap removes just that one.
            BOOL sameThread = isDM && [n.request.content.threadIdentifier isEqualToString:thread];
            if (sameThread || [n.request.identifier isEqualToString:tappedId]) [remove addObject:n.request.identifier];
            else remaining++;
        }
        if (remove.count) [center removeDeliveredNotificationsWithIdentifiers:remove];
        RGNLog(@"tap on a %@ notification: cleared %lu from that chat, %ld relayed notification(s) still waiting",
               isDM ? (isGroup ? @"group" : @"DM") : @"non-DM", (unsigned long)remove.count, (long)remaining);
    }];
}

#pragma mark - Icon badge
//
// What the badge means: Instagram's own unread count as of its last write, plus one for every
// notification relayed since. Instagram's next write replaces the total with its real count.
//
// Why this needs code: Instagram computes its unread count and writes it to the icon from
// inside the app, but it does so through the notification centre for the spoofed identifier,
// where the write goes nowhere. Each such write is intercepted here, logged, and re-issued
// through the centre for the real identifier. The same number is left for the extension as
// the baseline to add relays to.

static BOOL gRGNActive = NO;                 // Regram is on screen
static CFAbsoluteTime gRGNLastOnScreen = 0;  // when it last left the screen
static NSString *const kRGNOwnWrite = @"regramnotifier.ownBadgeWrite";
static NSInteger gRGNInstagramCount = -1;          // the last count of Instagram's that went on the icon
static CFAbsoluteTime gRGNInstagramCountAt = 0;    // and when
static CFAbsoluteTime gRGNInAppEventAt = 0;        // when the inbox list last showed a new message
static NSMutableSet<NSNumber *> *gRGNAddedHere;    // chats added by this file since Instagram's last count

static void RGNWriteBadge(NSInteger value, NSString *why) {
    if (!kRGNOwnsBadge) return;
    if (value < 0) value = 0;
    static NSInteger lastWritten = -1; static CFAbsoluteTime lastWrittenAt = 0;
    @synchronized ([RGNIntentHandler class]) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (value == lastWritten && now - lastWrittenAt < 2.0) return;
        lastWritten = value; lastWrittenAt = now;
    }
    NSMutableDictionary *thread = [NSThread currentThread].threadDictionary;
    thread[kRGNOwnWrite] = @YES;             // tells the hook below that this call is ours
    [RGNNotificationCenter() setBadgeCount:value withCompletionHandler:^(NSError *error) {
        // v15: logged only when the number or the reason changes, or on failure (it was ~100 lines an hour).
        static NSString *lastLine; BOOL logIt;
        NSString *line = [NSString stringWithFormat:@"%ld|%@", (long)value, why];
        @synchronized ([RGNIntentHandler class]) { logIt = error || ![line isEqualToString:lastLine]; lastLine = line; }
        if (logIt) RGNLog(@"badge: set to %ld (%@)%@", (long)value, why,
                          error ? [NSString stringWithFormat:@" FAILED: %@ %ld", error.domain, (long)error.code] : @"");
    }];
    [thread removeObjectForKey:kRGNOwnWrite];
    // Which chats that number is made of (nil when it cannot be told; see RGNUnread.m).
    NSString *summary = nil;
    NSArray<NSString *> *chats = value > 0 ? RGNUnreadChatKeys(value, &summary) : @[];
    static NSString *lastSummary;
    if (summary && ![summary isEqualToString:lastSummary]) { lastSummary = summary; RGNLog(@"badge: %@", summary); }
    // Left for the extension: the number, and which chats it is made of. (Whether iOS keeps
    // the hidden request is logged once, by RGNCore.m; no read-back on every write any more.)
    RGNWriteBadgeBaseline(value, chats, ^(NSError *error) {
        if (error) RGNLog(@"badge: could not store the baseline (%@ %ld)", error.domain, (long)error.code);
    });
}

// At the start of a visit: what the icon shows, logged only when it differs from the last
// time it was logged.
static void RGNLogBadgeState(void) {
    RGNReadCurrentBadge(^(NSInteger value, NSString *how) {
        static NSInteger lastLogged = -2;
        @synchronized ([RGNIntentHandler class]) { if (value == lastLogged) return; lastLogged = value; }
        if (value >= 0) RGNLog(@"badge: the icon shows %ld (read with %@)", (long)value, how);
        else RGNLog(@"badge: the icon's number cannot be read here (%@)", how);
    });
}

static void RGNInstagramCountAccepted(NSInteger value) {
    @synchronized ([RGNIntentHandler class]) {
        gRGNInstagramCount = value;
        gRGNInstagramCountAt = CFAbsoluteTimeGetCurrent();
        [gRGNAddedHere removeAllObjects];
    }
}

// Instagram tried to write the icon badge itself.
// Instagram tried to write the icon badge itself. The log from the phone shows what these
// writes are: Instagram's real unread count (9, 8, 9 ...), written mostly when Regram is NOT
// on screen (at a background launch, and as the app leaves the screen). So they are taken
// over whenever they come. The one exception is a zero long after Regram left the screen:
// a zero right after use means "everything was read"; a zero at some background launch
// could be a count that has not loaded yet, and wiping the badge for that is the worse error.
static void RGNInstagramWroteBadge(NSInteger value, NSString *through) {
    // v15: Instagram's own number, exactly as it wrote it (never one of ours), feeds the
    // evidence of which chats it is made of (RGNUnread.m; codes only).
    RGNUnreadEvidence(value);
    static NSInteger lastValue = -2; static CFAbsoluteTime lastLog = 0; static BOOL lastActive = NO;
    BOOL active = gRGNActive;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL recentlyOnScreen = active || (gRGNLastOnScreen > 0 && now - gRGNLastOnScreen < 30);
    NSString *verdict = @"taken over";
    BOOL use = YES;
    if (!RGNSettingBool(@"badgeFromInstagram", YES)) { use = NO; verdict = @"ignored (switched off in routes.json)"; }
    else if (value <= 0) {
        // A zero is checked against Instagram's own inbox list, counted the way that last
        // equalled Instagram's number. Unread chats there = the zero is not believed yet.
        NSInteger listed = RGNUnreadNow(NULL);
        if (listed > 0) {
            use = NO;
            verdict = [NSString stringWithFormat:@"held back (Instagram's inbox list shows %ld unread chat(s)); looked at again in 2 s", (long)listed];
            static BOOL waiting = NO;
            BOOL schedule = NO;
            @synchronized ([RGNIntentHandler class]) { if (!waiting) { waiting = YES; schedule = YES; } }
            if (schedule) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                @synchronized ([RGNIntentHandler class]) { waiting = NO; }
                NSInteger again = RGNUnreadNow(NULL);
                if (again == 0) {
                    RGNLog(@"badge: the inbox list now shows no unread chat either: Instagram's zero taken over");
                    RGNInstagramCountAccepted(0);
                    RGNWriteBadge(0, @"Instagram's own count");
                } else {
                    RGNLog(@"badge: Instagram's zero ignored (its inbox list %@), badge kept",
                           again > 0 ? [NSString stringWithFormat:@"still shows %ld unread chat(s)", (long)again] : @"can no longer be read");
                }
            });
        } else if (listed < 0 && !recentlyOnScreen) {
            use = NO; verdict = @"ignored (a zero long after Regram left the screen, and the inbox list cannot confirm it), badge kept";
        }
    }
    BOOL logIt = NO;
    @synchronized ([RGNIntentHandler class]) {
        if (value != lastValue || active != lastActive || now - lastLog > 60) { lastValue = value; lastActive = active; lastLog = now; logIt = YES; }
    }
    if (logIt) RGNLog(@"badge: Instagram wrote %ld through %@ while Regram was %@: %@", (long)value, through,
                      active ? @"on screen" : @"NOT on screen", verdict);
    RGNInAppInboxMayHaveChanged(@"Instagram wrote a count");       // a count write means the inbox changed
    if (!use) return;
    RGNInstagramCountAccepted(value);
    RGNWriteBadge(value, @"Instagram's own count");
}

// The inbox list just showed a new message (RGNInApp.m). Instagram's count for it is the
// truth; if the relay of the same message was added on top by the extension (it could not
// see that Regram was running), the icon is put back to Instagram's number.
static void RGNReassert(CFAbsoluteTime eventAt) {
    NSInteger count = -1; CFAbsoluteTime at = 0;
    @synchronized ([RGNIntentHandler class]) { count = gRGNInstagramCount; at = gRGNInstagramCountAt; }
    if (count < 0) return;
    // Instagram wrote no count around this message (it does not always rewrite an unchanged
    // number): its last count is asserted only if its inbox list still shows that many unread chats.
    if (at < eventAt - 5 && RGNUnreadNow(NULL) != count) return;
    RGNReadCurrentBadge(^(NSInteger value, NSString *how) {
        if (value <= count) return;
        RGNLog(@"badge: the icon showed %ld, Instagram's count for that message is %ld (the relay was added on top): corrected", (long)value, (long)count);
        RGNWriteBadge(count, @"Instagram's count, re-asserted");
    });
}

void RGNBadgeNoteInAppEvent(void) {
    if (!kRGNOwnsBadge) return;
    CFAbsoluteTime eventAt = CFAbsoluteTimeGetCurrent();
    @synchronized ([RGNIntentHandler class]) { gRGNInAppEventAt = eventAt; }
    for (NSNumber *delay in @[@3, @8, @20])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ RGNReassert(eventAt); });
}

// The extension posted a relay and left the badge alone because Regram is running. Normally
// Instagram has the message too and writes its count. If, six seconds later, neither a count
// nor the inbox list has moved, Regram is running without hearing from Instagram: the chat is
// then added here, once, unless the inbox list already has it as unread.
static void RGNRelayWhileRunning(uint32_t hash, NSTimeInterval when) {
    if (fabs([NSDate date].timeIntervalSince1970 - when) > 30) return;       // delivered late (Regram was suspended): Instagram recounts by itself
    CFAbsoluteTime relayAt = CFAbsoluteTimeGetCurrent();
    BOOL onScreenThen = gRGNActive;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (onScreenThen || gRGNActive || gRGNLastOnScreen > relayAt - 30) return;     // on screen: Instagram shows and counts it itself
        CFAbsoluteTime countAt = 0, eventAt = 0;
        @synchronized ([RGNIntentHandler class]) { countAt = gRGNInstagramCountAt; eventAt = gRGNInAppEventAt; }
        if (countAt >= relayAt - 30 || eventAt >= relayAt - 30) return;               // Instagram noticed it
        if (!RGNInAppIsWatching()) return;                                             // no way to tell: leave the icon alone
        NSArray<NSString *> *keys = nil;
        (void)RGNUnreadNow(&keys);
        if (hash) {
            for (NSString *key in keys) if (RGNKeyHash(key) == hash) return;          // already an unread chat in Instagram's list
            @synchronized ([RGNIntentHandler class]) {
                if (!gRGNAddedHere) gRGNAddedHere = [NSMutableSet set];
                if ([gRGNAddedHere containsObject:@(hash)]) return;                    // already added once
                [gRGNAddedHere addObject:@(hash)];
            }
        }
        RGNReadCurrentBadge(^(NSInteger value, NSString *how) {
            if (value < 0) return;
            RGNLog(@"badge: a relay arrived while Regram was running, and Instagram reported nothing for 6 s: this chat is added here (%ld -> %ld)", (long)value, (long)value + 1);
            RGNWriteBadge(value + 1, @"a relayed chat Instagram did not report");
        });
    });
}

BOOL RGNRegramIsOnScreen(void) { return gRGNActive; }

static void RGNInstallBadgeHooks(void) {
    if (!kRGNOwnsBadge) return;
    {
        // "Regram is running", renewed every 4 seconds for as long as the process is not suspended.
        static dispatch_source_t heartbeat;
        heartbeat = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(heartbeat, DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(heartbeat, ^{ RGNHeartbeat(); });
        dispatch_resume(heartbeat);
        RGNListenForRelays(^(uint32_t hash, NSTimeInterval when) {
            @try { RGNRelayWhileRunning(hash, when); } @catch (NSException *e) {}
            @try { RGNPhotoRelayArrived(); } @catch (NSException *e) {}
        });
        RGNLog(@"badge: heartbeat started; while it is fresh the extension leaves the icon's number to Instagram");
    }
    {
        SEL sel = @selector(setApplicationIconBadgeNumber:);
        Method m = class_getInstanceMethod([UIApplication class], sel);
        if (m) {
            method_setImplementation(m, imp_implementationWithBlock(^(UIApplication *app, NSInteger value) {
                RGNInstagramWroteBadge(value, @"the application badge");
            }));
        } else {
            RGNLog(@"badge: -[UIApplication setApplicationIconBadgeNumber:] not found");
        }
    }
    {
        SEL sel = @selector(setBadgeCount:withCompletionHandler:);
        Method m = class_getInstanceMethod([UNUserNotificationCenter class], sel);
        if (m) {
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, NSInteger value, void (^completion)(NSError *)) {
                if ([NSThread currentThread].threadDictionary[kRGNOwnWrite]) {
                    ((void (*)(id, SEL, NSInteger, id))orig)(center, sel, value, completion);
                    return;
                }
                RGNInstagramWroteBadge(value, @"the notification centre");
                if (completion) completion(nil);
            }));
        } else {
            RGNLog(@"badge: -[UNUserNotificationCenter setBadgeCount:withCompletionHandler:] not found");
        }
    }
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        gRGNActive = YES;
        RGNLogBadgeState();
        // Opening the app does NOT reset the badge. (An earlier version zeroed it here when
        // Instagram wrote nothing within two seconds; Instagram often writes nothing on
        // opening, so that wiped a correct count and the next relay then showed 1.)
    }];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        gRGNActive = NO;
        gRGNLastOnScreen = CFAbsoluteTimeGetCurrent();
    }];
}

// What happens when one of OUR notifications is tapped / arrives in the foreground. Used
// both by the hooks on Instagram's delegate and by our own delegate on the real centre.
static void RGNHandleOurResponse(UNNotificationResponse *response, NSString *via) {
    if ([response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) {
        RGNLog(@"tap delivered through %@", via);
        RGNClearThreadOfTappedNotification(response.notification);
        RGNRouteTappedNotification(response.notification);   // opens the matching page; never throws
    } else {
        RGNLog(@"our notification: action %@ (through %@)", response.actionIdentifier, via);
    }
}

// Delegate of the centre opened under the app's real identifier. iOS may deliver taps on
// our notifications here rather than to Instagram's delegate (which belongs to the centre
// for the spoofed identifier); whichever it uses, the same handling runs.
@interface RGNRealCenterDelegate : NSObject <UNUserNotificationCenterDelegate>
@end
@implementation RGNRealCenterDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response withCompletionHandler:(void (^)(void))completionHandler {
    if (RGNIsOurs(response.notification)) RGNHandleOurResponse(response, @"RegramNotifier's own centre");
    else if (response.notification.request.content.userInfo[kRGNFromRegramKey]) {
        // One of Regram's own alerts ("saw your message", "is typing"), forwarded by RGNForward.m.
        // Its title is the person's username, so a tap opens that person's chat through the same
        // route a relayed DM uses. "regramAlertTap" in routes.json: "chat" (default), "regram"
        // (hand the tap to the delegate Regram expects, as v11 did) or "both".
        UNNotificationContent *alert = response.notification.request.content;
        NSString *mode = RGNSettingString(@"regramAlertTap", @"chat").lowercaseString;
        BOOL named = RGNSenderFromTitle(alert.title) != nil && [alert.title caseInsensitiveCompare:@"Instagram"] != NSOrderedSame;
        BOOL openChat = named && ![mode isEqualToString:@"regram"] &&
                        [response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier];
        if (openChat) {
            RGNLog(@"regram: a tap on one of Regram's own alerts: opening that person's chat");
            RGNRouteTappedNotification(response.notification);
        }
        UNUserNotificationCenter *current = [UNUserNotificationCenter currentNotificationCenter];
        id<UNUserNotificationCenterDelegate> theirs = current.delegate;
        if ((!openChat || [mode isEqualToString:@"both"]) &&
            theirs && theirs != (id)self && [theirs respondsToSelector:@selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)]) {
            RGNLog(@"regram: a tap on one of Regram's own alerts was handed to the app's delegate");
            [theirs userNotificationCenter:current didReceiveNotificationResponse:response withCompletionHandler:completionHandler ?: ^{}];
            return;
        }
    }
    if (completionHandler) completionHandler();
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    // Regram is on screen: Instagram shows its own in-app banner already.
    if (RGNIsOurs(notification)) RGNLog(@"our notification arrived while Regram is in the foreground: not shown");
    else if (notification.request.content.userInfo[kRGNFromRegramKey]) {
        // Regram's own alert while Regram is on screen: show it (Regram asked for it).
        if (completionHandler) completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList | UNNotificationPresentationOptionSound);
        return;
    }
    if (completionHandler) completionHandler(UNNotificationPresentationOptionNone);
}
@end

static void RGNInstallNotificationHooks(id delegate) {
    if (!delegate || [delegate isKindOfClass:[RGNRealCenterDelegate class]]) return;
    Class cls = [delegate class];
    if (!RGNMarkHooked(cls)) return;

    SEL selR = @selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:);
    Method mR = class_getInstanceMethod(cls, selR);
    IMP origR = mR ? method_getImplementation(mR) : NULL;
    IMP impR = imp_implementationWithBlock(^(id self_, UNUserNotificationCenter *center,
                                             UNNotificationResponse *response, void (^completion)(void)) {
        if (RGNIsOurs(response.notification)) {
            RGNHandleOurResponse(response, @"the app's own delegate");
            if (completion) completion();
            return;
        }
        if (origR) ((void (*)(id, SEL, id, id, id))origR)(self_, selR, center, response, completion);
        else if (completion) completion();
    });
    class_replaceMethod(cls, selR, impR, "v@:@@@?");

    SEL selP = @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:);
    Method mP = class_getInstanceMethod(cls, selP);
    IMP origP = mP ? method_getImplementation(mP) : NULL;
    IMP impP = imp_implementationWithBlock(^(id self_, UNUserNotificationCenter *center,
                                             UNNotification *notification,
                                             void (^completion)(UNNotificationPresentationOptions)) {
        if (RGNIsOurs(notification)) {
            // Regram is on screen: Instagram shows its own in-app banner already.
            RGNLog(@"our notification arrived while Regram is in the foreground: not shown");
            if (completion) completion(UNNotificationPresentationOptionNone);
            return;
        }
        if (origP) ((void (*)(id, SEL, id, id, id))origP)(self_, selP, center, notification, completion);
        else if (completion) completion(UNNotificationPresentationOptionNone);
    });
    class_replaceMethod(cls, selP, impP, "v@:@@@?");

    RGNLog(@"notification delegate %s hooked (tap handler %@, foreground handler %@)", class_getName(cls),
           origR ? @"wrapped" : @"added", origP ? @"wrapped" : @"added");
}

static void RGNSwizzleDelegateSetter(void) {
    SEL sel = @selector(setDelegate:);
    Method m = class_getInstanceMethod([UNUserNotificationCenter class], sel);
    if (!m) { RGNLog(@"ERROR: -[UNUserNotificationCenter setDelegate:] not found"); return; }
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, id delegate) {
        RGNInstallNotificationHooks(delegate);
        ((void (*)(id, SEL, id))orig)(center, sel, delegate);
    }));
}

#pragma mark - Lifecycle

// Private LaunchServices initialiser, declared so ARC applies init-family rules.
@interface NSObject (RGNPrivateRecord)
- (instancetype)initWithBundleIdentifier:(NSString *)identifier allowPlaceholder:(BOOL)allowPlaceholder error:(NSError **)error;
@end

static NSString *RGNShort(id value) {
    NSString *d = value ? [[value description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "] : @"nil";
    while ([d containsString:@"  "]) d = [d stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    return d.length > 420 ? [[d substringToIndex:420] stringByAppendingString:@"..."] : d;
}

static id RGNValue(id object, NSString *key) {
    @try { return [object valueForKey:key]; } @catch (NSException *e) { return @"(not available on this iOS)"; }
}

// What iOS itself has on record for this app: is the extension registered, and does the
// system know the intent definition? Shortcuts builds its action list from this record,
// so these lines tell "not registered" apart from "registered but not shown".
static void RGNLogRegistration(void) {
    @try {
        NSString *real = RGNRealBundleID();
        Class cls = NSClassFromString(@"LSApplicationRecord");
        if (!real || !cls || ![cls instancesRespondToSelector:@selector(initWithBundleIdentifier:allowPlaceholder:error:)]) {
            RGNLog(@"check registration: cannot be read on this iOS"); return;
        }
        NSError *error = nil;
        id record = [[cls alloc] initWithBundleIdentifier:real allowPlaceholder:NO error:&error];
        if (!record) { RGNLog(@"check registration: iOS does not let the app read its own record (%@); this says nothing about registration", error.localizedDescription ?: @"no error"); return; }
        RGNLog(@"check registration: app %@ version %@ (%@)", RGNShort(RGNValue(record, @"bundleIdentifier")),
               RGNShort(RGNValue(record, @"shortVersionString")), RGNShort(RGNValue(record, @"bundleVersion")));
        RGNLog(@"check registration: intent definitions known to iOS: %@", RGNShort(RGNValue(record, @"intentDefinitionURLs")));
        RGNLog(@"check registration: supported intents: %@", RGNShort(RGNValue(record, @"supportedIntents")));
        id extensions = RGNValue(record, @"applicationExtensionRecords");
        if (![extensions conformsToProtocol:@protocol(NSFastEnumeration)]) { RGNLog(@"check registration: extensions: %@", RGNShort(extensions)); return; }
        NSInteger count = 0;
        for (id ext in extensions) {
            count++;
            RGNLog(@"check registration: extension %@ at point %@, intent definitions %@", RGNShort(RGNValue(ext, @"bundleIdentifier")),
                   RGNShort(RGNValue(RGNValue(ext, @"extensionPointRecord"), @"identifier")), RGNShort(RGNValue(ext, @"intentDefinitionURLs")));
        }
        if (!count) RGNLog(@"check registration: iOS has NO extension registered for this app");
    } @catch (NSException *e) {
        RGNLog(@"check registration: failed (%@)", e.reason);
    }
}

// One block of facts in the log, so a failed test can be diagnosed from the log alone.
static void RGNSelfCheck(void) {
    NSBundle *b = [NSBundle mainBundle];
    NSString *def = [b pathForResource:@"Intents" ofType:@"intentdefinition"];
    NSString *appex = [b.builtInPlugInsPath stringByAppendingPathComponent:@"RegramNotifierIntents.appex"];
    NSDictionary *exInfo = [NSDictionary dictionaryWithContentsOfFile:[appex stringByAppendingPathComponent:@"Info.plist"]];
    NSArray *exIntents = exInfo[@"NSExtension"][@"NSExtensionAttributes"][@"IntentsSupported"];
    RGNLog(@"check app bundle: Intents.intentdefinition %@, NSUserActivityTypes %@",
           def ? @"ok" : @"MISSING",
           [[b objectForInfoDictionaryKey:@"NSUserActivityTypes"] containsObject:@"RegramPostNotificationIntent"] ? @"ok" : @"MISSING");
    RGNLog(@"check extension: %@, bundle id %@, IntentsSupported %@, intentdefinition %@",
           exInfo ? @"present" : @"MISSING (was the app installed with \"Remove App Extensions\"? choose \"Keep App Extensions\")",
           exInfo[@"CFBundleIdentifier"] ?: @"-",
           [exIntents containsObject:@"RegramPostNotificationIntent"] ? @"ok" : @"MISSING",
           [[NSFileManager defaultManager] fileExistsAtPath:[appex stringByAppendingPathComponent:@"Intents.intentdefinition"]] ? @"ok" : @"MISSING");

    // Can INIntent resolve our @dynamic properties? Only if it found the definition.
    @try {
        RegramPostNotificationIntent *probe = [RegramPostNotificationIntent new];
        probe.titleText = @"probe";
        probe.countBadge = @YES;
        BOOL ok = [probe.titleText isEqualToString:@"probe"] && probe.countBadge.boolValue;
        RGNLog(@"check intent class: %@", ok ? @"ok (parameters resolve)" : @"FAILED (values did not round-trip)");
    } @catch (NSException *e) {
        RGNLog(@"check intent class: FAILED (%@)", e.reason);
    }

    RGNInstallNotificationHooks([UNUserNotificationCenter currentNotificationCenter].delegate);
    RGNLog(@"check identity: app reports %@, really is %@; using %@", [NSBundle mainBundle].bundleIdentifier,
           RGNRealBundleID() ?: @"(unknown)", RGNNotificationCenterDescription());
    [RGNNotificationCenter() getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        RGNLog(@"check notifications: permission %@ (alerts %ld, lock screen %ld, badge %ld, sound %ld; 2 = on)",
               RGNAuthName(s.authorizationStatus), (long)s.alertSetting, (long)s.lockScreenSetting,
               (long)s.badgeSetting, (long)s.soundSetting);
    }];
    RGNLogRegistration();
}

static void RGNDidBecomeActive(void) {
    RGNInstallNotificationHooks([UNUserNotificationCenter currentNotificationCenter].delegate);
    UNUserNotificationCenter *center = RGNNotificationCenter();

    // Ask for permission the first time Regram is opened in the foreground.
    static BOOL asking = NO;
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        if (s.authorizationStatus != UNAuthorizationStatusNotDetermined) return;
        @synchronized ([RGNIntentHandler class]) { if (asking) return; asking = YES; }
        RGNLog(@"asking for notification permission");
        [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                              completionHandler:^(BOOL granted, NSError *error) {
            RGNLog(@"notification permission %@%@", granted ? @"GRANTED" : @"REFUSED",
                   error ? [NSString stringWithFormat:@" (%@ %ld: %@)", error.domain, (long)error.code, error.localizedDescription] : @"");
        }];
    }];

    // Opening the app clears no NOTIFICATIONS: unread ones from other chats must survive.
    // The icon badge is handled separately (see "Icon badge" above).
}

#ifdef RGN_DEBUG_TRIGGER
// Jailbreak testing only. Create the empty file Documents/RegramNotifier/post_test
// in the app's container; the next time the app goes to the background it posts one
// test notification through the same RGNPost() the extension uses.
static void RGNDebugDidEnterBackground(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *flag = [docs stringByAppendingPathComponent:@"RegramNotifier/post_test"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:flag]) return;
    [[NSFileManager defaultManager] removeItemAtPath:flag error:nil];
    UIBackgroundTaskIdentifier task = [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        RGNPost(@"RegramNotifier test", nil, @"Posted by the debug trigger.", YES, ^(NSString *problem, NSString *detail) {
            RGNLog(@"debug trigger: %@", problem ?: detail);
            [[UIApplication sharedApplication] endBackgroundTask:task];
        });
    });
}
#endif

// Safety net: if the app dies during three launches in a row, this dylib stops
// installing its hooks (the extension keeps posting notifications regardless), so a
// problem here can never keep Regram from opening. Delete the DISABLED file to retry.
static BOOL RGNLaunchGuardAllows(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [docs stringByAppendingPathComponent:@"RegramNotifier"];
    NSString *disabled = [dir stringByAppendingPathComponent:@"DISABLED_after_crashes.txt"];
    NSString *counter = [dir stringByAppendingPathComponent:@"launch_guard"];
    if ([fm fileExistsAtPath:disabled]) {
        RGNLog(@"hooks are switched off by %@; delete that file to switch them back on", disabled.lastPathComponent);
        return NO;
    }
    NSInteger n = [[NSString stringWithContentsOfFile:counter encoding:NSUTF8StringEncoding error:nil] integerValue];
    if (n >= 3) {
        [@"RegramNotifier switched its in-app hooks off because the app closed during launch three times in a row.\n"
          "Notifications are still posted by the extension. Delete this file to switch the hooks back on.\n"
            writeToFile:disabled atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [fm removeItemAtPath:counter error:nil];
        RGNLog(@"3 unfinished launches in a row: in-app hooks are now switched off");
        return NO;
    }
    [[NSString stringWithFormat:@"%ld", (long)(n + 1)] writeToFile:counter atomically:YES encoding:NSUTF8StringEncoding error:nil];
    dispatch_block_t clear = ^{ [[NSFileManager defaultManager] removeItemAtPath:counter error:nil]; };
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    // A launch counts as finished once the app has been on screen for 8 seconds, was only
    // started in the background, or went to the background normally.
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *x) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), clear);
    }];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *x) { clear(); }];
    [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *x) {
        if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) clear();
    }];
    return YES;
}

__attribute__((constructor)) static void RGNInit(void) {
    @autoreleasepool {
        NSBundle *b = [NSBundle mainBundle];
        RGNLog(@"---- RegramNotifier " RGN_VERSION " (" RGN_FLAVOR ") loaded in %@ %@ (%@), iOS %@",
               b.bundleIdentifier, [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
               [b objectForInfoDictionaryKey:@"CFBundleVersion"], [UIDevice currentDevice].systemVersion);
        @try { if (!RGNLaunchGuardAllows()) return; } @catch (NSException *e) { return; }
        RGNRoutingSetup();
        RGNInstallBadgeHooks();
        RGNUnreadSetup();     // retried at launch and at the first badge write if the class is not there yet
        RGNInAppSetup();
        if (kRGNOwnsBadge) RGNForwardSetup();   // not in the jailbreak tweak: real Instagram's centre is not spoofed
        RGNSwizzleDelegateSetter();
        // If the identifier is spoofed, our notifications live under the real one: listen there
        // too. Set before launch finishes so a tap that starts the app is not missed.
        @try {
            UNUserNotificationCenter *own = RGNNotificationCenter();
            if (own != [UNUserNotificationCenter currentNotificationCenter]) {
                static RGNRealCenterDelegate *ownDelegate;
                ownDelegate = [RGNRealCenterDelegate new];
                own.delegate = ownDelegate;
            }
        } @catch (NSException *e) {
            RGNLog(@"could not set up the own notification centre (%@)", e.reason);
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil
                    usingBlock:^(NSNotification *note) {
            RGNUnreadSetup();
            RGNInAppSetup();
            RGNLog(@"app finished launching (%@)",
                   [UIApplication sharedApplication].applicationState == UIApplicationStateBackground ? @"in the background" : @"foreground");
            RGNSelfCheck();
            // v20: can Instagram's account switcher be reached (for taps on another account's notification)?
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ RGNAccountsLogStatus(); });
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
                    usingBlock:^(NSNotification *note) { RGNDidBecomeActive(); }];
#ifdef RGN_DEBUG_TRIGGER
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                    usingBlock:^(NSNotification *note) { RGNDebugDidEnterBackground(); }];
#endif
    }
}
