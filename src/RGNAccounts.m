// RegramNotifier: a tap on a notification for another of the accounts logged in to this app
// first switches to that account, the way the stock app does, and then opens the page.
//
// Which account a notification is for:
//   - one that Regram posted itself (in-app source) carries the receiving account's id;
//   - a relayed one names it the way Instagram does when several accounts are logged in to the
//     stock app: "[account] ..." at the start of the title or the text.
// Nothing is specific to one user: the name is looked up among the accounts Instagram itself
// lists as logged in to this app, and the switch is Instagram's own (IGAccountSwitcher, the
// object behind its account switcher). If anything along the way is missing or answers
// unexpectedly, nothing is switched and the tap behaves exactly as before.
//
// Path (Instagram 457; routing/app_methods.txt and routing/inapp_ivars.txt list every name):
//   IGAppCoordinator (the notification delegate) ._sessionManager -> -authenticator
//   IGAuthenticator -currentUsersSortedByAccessTime (the logged-in accounts), ._accountSwitching
//   IGAccountSwitcher -isForegroundUserEqualToUserWithPk:, -canSwitchAccounts,
//                     -switchToUserWithPK:destinationAppSurface:destinationURL:entryPoint:loggingData:
// "switchAccountOnTap": false in routes.json switches it off. The log never contains an
// account's name: only the last 4 digits of its id.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "RGNCore.h"
#import "RGNRouting.h"

static id RGNAIvar(id object, const char *name) {
    if (!object) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type || type[0] != '@') return nil;
    return object_getIvar(object, ivar);
}

// The encoded types of an instance method, or NULL; `args` = arguments including self and _cmd.
static const char *RGNATypes(id object, SEL sel, unsigned args) {
    if (!object || ![object respondsToSelector:sel]) return NULL;
    Method m = class_getInstanceMethod(object_getClass(object), sel);
    if (!m || method_getNumberOfArguments(m) != args) return NULL;
    return method_getTypeEncoding(m);
}

static id RGNACallObject(id object, SEL sel) {
    const char *types = RGNATypes(object, sel, 2);
    if (!types || types[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
}

static NSString *RGNAString(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    return nil;
}

static NSString *RGNATail(NSString *pk) {
    return pk.length > 4 ? [@"..." stringByAppendingString:[pk substringFromIndex:pk.length - 4]] : (pk ?: @"?");
}

// The accounts logged in to this app, from whichever of Instagram's lists answers; *how says which.
static NSArray *RGNALoggedInUsers(id auth, NSString **how) {
    id handler = RGNAIvar(auth, "_multipleAccountHandler");
    NSArray *sources = @[@[auth ?: [NSNull null], @"currentUsersSortedByAccessTime"], @[auth ?: [NSNull null], @"instagramAppSessionUsers"],
                         @[handler ?: [NSNull null], @"currentUsersSortedByAccessTime"], @[handler ?: [NSNull null], @"currentUsersSortedByUsername"]];
    NSMutableArray *seen = [NSMutableArray array];
    for (NSArray *source in sources) {
        id object = source[0];
        if (object == [NSNull null]) continue;
        id value = RGNACallObject(object, NSSelectorFromString(source[1]));
        [seen addObject:[NSString stringWithFormat:@"%@ -> %@", source[1], value ? NSStringFromClass([value class]) : @"nothing"]];
        NSArray *list = nil;
        if ([value isKindOfClass:[NSArray class]]) list = value;
        else if ([value isKindOfClass:[NSOrderedSet class]]) list = [(NSOrderedSet *)value array];
        else if ([value isKindOfClass:[NSSet class]]) list = [(NSSet *)value allObjects];
        else if ([value isKindOfClass:[NSDictionary class]]) list = [(NSDictionary *)value allValues];
        if (list.count) { if (how) *how = [seen componentsJoinedByString:@"; "]; return list; }
    }
    if (how) *how = [seen componentsJoinedByString:@"; "];
    return nil;
}

static id RGNAAuthenticator(void) {
    id coordinator = [UNUserNotificationCenter currentNotificationCenter].delegate;
    id manager = RGNAIvar(coordinator, "_sessionManager");
    id auth = RGNACallObject(manager, NSSelectorFromString(@"authenticator"));
    return auth ?: RGNAIvar(manager, "_authenticator");
}

// The id of a logged-in account object, however this version names it.
static NSString *RGNAPkOfUser(id user) {
    for (NSString *name in @[@"pk", @"instagramUserID", @"userPk", @"userID"]) {
        NSString *pk = RGNAString(RGNACallObject(user, NSSelectorFromString(name)));
        if (pk.length) return pk;
    }
    return nil;
}

// "[account] ..." at the start of the title or of the text: the account's name, or nil.
static NSString *RGNABracketName(UNNotificationContent *content) {
    static NSRegularExpression *re; static dispatch_once_t once;
    dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"^\\s*\\[([A-Za-z0-9._]{1,30})\\]" options:0 error:nil]; });
    for (NSString *text in @[content.title ?: @"", content.body ?: @""]) {
        NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, MIN(text.length, (NSUInteger)60))];
        if (m && m.numberOfRanges > 1) return [text substringWithRange:[m rangeAtIndex:1]];
    }
    return nil;
}

// Main queue. done(YES) = an account switch was made; done(NO) = nothing was switched.
void RGNSwitchAccountForTap(UNNotificationContent *content, void (^done)(BOOL switched)) {
    void (^finish)(BOOL) = ^(BOOL switched) { if (done) done(switched); };
    @try {
        NSString *wantedPk = RGNAString(content.userInfo[@"regramnotifier.account"]);
        NSString *wantedName = wantedPk ? nil : RGNABracketName(content);
        if (!wantedPk && !wantedName) { finish(NO); return; }                // nothing says which account
        if (!RGNSettingBool(@"switchAccountOnTap", YES)) { finish(NO); return; }

        id auth = RGNAAuthenticator();
        id switcher = RGNAIvar(auth, "_accountSwitching");
        NSString *listHow = nil;
        id users = RGNALoggedInUsers(auth, &listHow);
        if (!switcher || ![users isKindOfClass:[NSArray class]]) {
            RGNLog(@"accounts: Instagram's account switcher was not found (authenticator %@, switcher %@, account list %@): not switching",
                   auth ? @"ok" : @"missing", switcher ? @"ok" : @"missing", [users isKindOfClass:[NSArray class]] ? @"ok" : @"missing");
            finish(NO); return;
        }
        // The account must be one that is logged in to THIS app.
        NSString *pk = nil;
        for (id user in (NSArray *)users) {
            NSString *theirs = RGNAPkOfUser(user);
            if (!theirs.length) continue;
            if (wantedPk) { if ([theirs isEqualToString:wantedPk]) { pk = theirs; break; } continue; }
            NSString *username = RGNAString(RGNACallObject(user, NSSelectorFromString(@"username")));
            if (username.length && [username caseInsensitiveCompare:wantedName] == NSOrderedSame) { pk = theirs; break; }
        }
        if (!pk) {
            RGNLog(@"accounts: the notification is for an account that is not logged in to Regram (%lu account(s) are): not switching", (unsigned long)[(NSArray *)users count]);
            finish(NO); return;
        }

        SEL frontSel = NSSelectorFromString(@"isForegroundUserEqualToUserWithPk:");
        const char *frontTypes = RGNATypes(switcher, frontSel, 3);
        if (!frontTypes || frontTypes[0] != 'B') { RGNLog(@"accounts: cannot ask which account is in front: not switching"); finish(NO); return; }
        BOOL (^inFront)(void) = ^BOOL { return ((BOOL (*)(id, SEL, id))objc_msgSend)(switcher, frontSel, pk); };
        if (inFront()) { finish(NO); return; }                                // already the right account

        SEL canSel = NSSelectorFromString(@"canSwitchAccounts");
        const char *canTypes = RGNATypes(switcher, canSel, 2);
        if (canTypes && canTypes[0] == 'B' && !((BOOL (*)(id, SEL))objc_msgSend)(switcher, canSel)) {
            RGNLog(@"accounts: Instagram says accounts cannot be switched right now: not switching");
            finish(NO); return;
        }
        SEL switchSel = NSSelectorFromString(@"switchToUserWithPK:destinationAppSurface:destinationURL:entryPoint:loggingData:");
        const char *switchTypes = RGNATypes(switcher, switchSel, 7);
        if (!switchTypes || switchTypes[0] != 'q') { RGNLog(@"accounts: Instagram's switch call is not there (any more): not switching"); finish(NO); return; }

        long long answer = ((long long (*)(id, SEL, id, id, id, long long, id))objc_msgSend)(switcher, switchSel, pk, nil, nil, 0, nil);
        RGNLog(@"accounts: this tap is for account %@, which was not in front: asked Instagram to switch (it answered %lld)", RGNATail(pk), answer);

        // Instagram rebuilds its screens for the new account. Wait until it reports that account
        // in front (at most 8 s), then a moment more, before the page is opened.
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        __block void (^poll)(void) = nil;
        __block void (^strongPoll)(void) = ^{
            BOOL front = NO;
            @try { front = inFront(); } @catch (NSException *e) {}
            double waited = CFAbsoluteTimeGetCurrent() - started;
            if (front || waited > 8) {
                RGNLog(@"accounts: account %@ %@ after %.1f s", RGNATail(pk), front ? @"is in front" : @"is still NOT in front, going on anyway", waited);
                strongPoll = nil;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ finish(front); });
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (poll) poll(); });
        };
        poll = strongPoll;
        poll();
    } @catch (NSException *e) {
        RGNLog(@"accounts: switching failed (%@): the tap goes on without it", e.name);
        finish(NO);
    }
}

// One line at launch (RGNApp.m): can the pieces be reached, and how many accounts are logged in.
void RGNAccountsLogStatus(void) {
    @try {
        id auth = RGNAAuthenticator();
        id switcher = RGNAIvar(auth, "_accountSwitching");
        NSString *listHow = nil;
        id users = RGNALoggedInUsers(auth, &listHow);
        NSInteger withId = 0, withName = 0;
        if ([users isKindOfClass:[NSArray class]]) for (id user in (NSArray *)users) {
            if (RGNAPkOfUser(user).length) withId++;
            if (RGNAString(RGNACallObject(user, NSSelectorFromString(@"username"))).length) withName++;
        }
        RGNLog(@"accounts: switch on tap %@: authenticator %@, switcher %@, %@ account(s) logged in (%ld with an id, %ld with a name) [%@]",
               RGNSettingBool(@"switchAccountOnTap", YES) ? @"on" : @"off (routes.json)", auth ? @"ok" : @"MISSING", switcher ? @"ok" : @"MISSING",
               [users isKindOfClass:[NSArray class]] ? [NSString stringWithFormat:@"%lu", (unsigned long)[(NSArray *)users count]] : @"an unreadable list of",
               (long)withId, (long)withName, listHow ?: @"no list asked");
    } @catch (NSException *e) { RGNLog(@"accounts: status check failed (%@)", e.name); }
}
