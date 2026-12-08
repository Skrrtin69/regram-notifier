// WatusiNotifier app side: a dylib loaded into the sideloaded Watusi (WhatsApp) process.
//
// The Shortcuts action is handled by the Intents extension (the same one Regram Notifier uses);
// it posts the relayed notification under Watusi's own name. This file makes such a notification
// behave inside WhatsApp:
//   - asks for notification permission if nobody has yet,
//   - keeps WhatsApp's own notification code away from notifications it did not create,
//   - shows no banner for ours while Watusi is on screen,
//   - on a tap, finds the chat whose name is the notification's title (or subtitle) and opens it.
//
// The chat is found and opened through Watusi's own helper class FRWhatsApp (libWatusiToolsSL)
// and WhatsApp's chat list; every call is looked up at run time and checked before use, so a
// name that is missing in another version means "the tap just opens Watusi", never a crash.
// The log (Documents/RegramNotifier/log.txt) never contains names, numbers or message text:
// counts, lengths and class names only.
#import <UIKit/UIKit.h>
#import <CoreData/CoreData.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "RGNCore.h"

#define WAN_VERSION "0.4"

#pragma mark - Checked dynamic calls

// The method's type encoding if `target` (an object or a Class) answers `sel` with exactly
// `args` arguments (self and _cmd included), else NULL.
static const char *WANTypes(id target, SEL sel, unsigned args) {
    if (!target || ![target respondsToSelector:sel]) return NULL;
    Method m = object_isClass(target) ? class_getClassMethod((Class)target, sel) : class_getInstanceMethod(object_getClass(target), sel);
    if (!m || method_getNumberOfArguments(m) != args) return NULL;
    return method_getTypeEncoding(m);
}

static char WANArgType(id target, SEL sel, unsigned index) {
    Method m = object_isClass(target) ? class_getClassMethod((Class)target, sel) : class_getInstanceMethod(object_getClass(target), sel);
    if (!m) return 0;
    char buf[32] = {0};
    method_getArgumentType(m, index, buf, sizeof buf);
    const char *p = buf;
    while (*p == 'r' || *p == 'n' || *p == 'N' || *p == 'o' || *p == 'O' || *p == 'R' || *p == 'V') p++;
    return *p;
}

static id WANCall0(id target, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    const char *t = WANTypes(target, sel, 2);
    if (!t || t[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

__attribute__((unused)) static id WANCall1(id target, NSString *name, id arg) {
    SEL sel = NSSelectorFromString(name);
    const char *t = WANTypes(target, sel, 3);
    if (!t || t[0] != '@' || WANArgType(target, sel, 2) != '@') return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(target, sel, arg);
}

static id WANValue(id object, NSString *key) {
    if (!object) return nil;
    @try { return [object valueForKey:key]; } @catch (NSException *e) { return nil; }
}

#pragma mark - Finding the chat

// FRWhatsApp, or whatever object answers its messages: the class itself if they are class
// methods, else its shared instance.
static id WANHelper(NSString *selectorName) {
    Class cls = NSClassFromString(@"FRWhatsApp");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(selectorName);
    if ([cls respondsToSelector:sel]) return cls;
    for (NSString *getter in @[@"sharedInstance", @"shared", @"sharedManager", @"instance"]) {
        id object = WANCall0(cls, getter);
        if (object && [object respondsToSelector:sel]) return object;
    }
    return nil;
}

// How a name is compared: trimmed, lower case, without the invisible direction marks WhatsApp
// puts around names and numbers.
static NSString *WANFold(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return @"";
    NSMutableString *s = [text mutableCopy];
    for (NSString *mark in @[@"‎", @"‏", @"‪", @"‫", @"‬", @"‭", @"‮", @"⁨", @"⁩", @"⁦", @"⁧", @" "]) {
        [s replaceOccurrencesOfString:mark withString:[mark isEqualToString:@" "] ? @" " : @"" options:0 range:NSMakeRange(0, s.length)];
    }
    return [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
}

// WhatsApp aborts (an assertion, not an exception: it cannot be caught) when its chat list is
// asked for before an account is set up. So nothing here touches the chats until WhatsApp's chat
// database exists. It lives in the app-group folder when the app has one, else in the app's own
// folder; both are looked at, a few levels deep, without opening any file.
static BOOL WANFindFile(NSString *dir, NSString *name, int depth) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *direct = [dir stringByAppendingPathComponent:name];
    NSDictionary *attrs = [fm attributesOfItemAtPath:direct error:nil];
    if (attrs && [attrs fileSize] > 0) return YES;
    if (depth <= 0) return NO;
    for (NSString *item in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
        if ([item isEqualToString:@"Caches"] || [item isEqualToString:@"tmp"] || [item isEqualToString:@"Media"] || [item hasPrefix:@"."]) continue;
        BOOL isDir = NO;
        NSString *sub = [dir stringByAppendingPathComponent:item];
        if ([fm fileExistsAtPath:sub isDirectory:&isDir] && isDir && WANFindFile(sub, name, depth - 1)) return YES;
    }
    return NO;
}

static NSArray<NSString *> *WANAppGroups(void) {
    typedef void *(*CreateFn)(CFAllocatorRef);
    typedef CFTypeRef (*CopyFn)(void *, CFStringRef, CFErrorRef *);
    CreateFn create = (CreateFn)dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
    CopyFn copy = (CopyFn)dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
    if (!create || !copy) return @[];
    void *task = create(kCFAllocatorDefault);
    if (!task) return @[];
    id value = CFBridgingRelease(copy(task, CFSTR("com.apple.security.application-groups"), NULL));
    CFRelease(task);
    NSMutableArray *groups = [NSMutableArray array];
    if ([value isKindOfClass:[NSArray class]]) for (id g in (NSArray *)value) if ([g isKindOfClass:[NSString class]]) [groups addObject:g];
    return groups;
}

static BOOL WANChatsReady(void) {
    static BOOL ready = NO;
    if (ready) return YES;
    @try {
        NSMutableArray<NSString *> *roots = [NSMutableArray array];
        for (NSString *group in WANAppGroups()) {
            NSURL *url = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:group];
            if (url.path.length) [roots addObject:url.path];
        }
        [roots addObject:NSHomeDirectory()];
        for (NSString *root in roots) if (WANFindFile(root, @"ChatStorage.sqlite", 3)) { ready = YES; break; }
    } @catch (NSException *e) {}
    return ready;
}

// Every chat WhatsApp knows, as its own chat session objects. *how says where they came from.
static NSArray *WANChatSessions(NSString **how) {
    if (!WANChatsReady()) { if (how) *how = @"WhatsApp has no chat database yet (not set up): its chats are not asked for"; return nil; }
    NSString *listName = @"fetchedResultsControllerForChatSessionsByIncludingGroups:";
    id helper = WANHelper(listName);
    SEL sel = NSSelectorFromString(listName);
    if (helper) {
        const char *t = WANTypes(helper, sel, 3);
        char arg = WANArgType(helper, sel, 2);
        if (t && t[0] == '@' && (arg == 'B' || arg == 'c')) {
            id controller = ((id (*)(id, SEL, BOOL))objc_msgSend)(helper, sel, YES);
            if ([controller isKindOfClass:[NSFetchedResultsController class]]) {
                NSFetchedResultsController *frc = controller;
                if (!frc.fetchedObjects) { @try { [frc performFetch:nil]; } @catch (NSException *e) {} }
                // That list leaves archived chats out. Ask the same database for every chat that
                // has not been removed; if that does not work, the list itself is used.
                @try {
                    NSManagedObjectContext *context = frc.managedObjectContext;
                    NSString *entity = frc.fetchRequest.entityName ?: @"WAChatSession";
                    if (context && [NSThread isMainThread]) {
                        NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:entity];
                        request.predicate = [NSPredicate predicateWithFormat:@"removed == 0"];
                        NSArray *all = [context executeFetchRequest:request error:nil];
                        if (all.count >= frc.fetchedObjects.count && all.count) { if (how) *how = @"WhatsApp's chats, archived ones included"; return all; }
                    }
                } @catch (NSException *e) {}
                if (frc.fetchedObjects) { if (how) *how = @"Watusi's chat list"; return frc.fetchedObjects; }
            } else if (controller) {
                if (how) *how = [NSString stringWithFormat:@"the chat list call answered a %@, not a fetched results controller", NSStringFromClass([controller class])];
                return nil;
            }
        }
    }
    if (how) *how = helper ? @"Watusi's chat list call has an unexpected shape" : @"FRWhatsApp (Watusi's helper) or its chat list call was not found";
    return nil;
}

static NSString *WANNameOfSession(id session) {
    for (NSString *key in @[@"partnerName", @"displayName", @"name"]) {
        id value = WANValue(session, key);
        if ([value isKindOfClass:[NSString class]] && [value length]) return value;
    }
    return nil;
}

static id WANJIDOfSession(id session) {
    for (NSString *key in @[@"contactJID", @"jid", @"chatJID"]) {
        id value = WANValue(session, key);
        if (value && value != [NSNull null]) return value;
    }
    return nil;
}

static NSDate *WANDateOfSession(id session) {
    for (NSString *key in @[@"lastMessageDate", @"lastMessageTime"]) {
        id value = WANValue(session, key);
        if ([value isKindOfClass:[NSDate class]]) return value;
    }
    return nil;
}

// The chat a notification with these texts is for, or nil. A stock WhatsApp notification names
// the chat in its title (a person or a group); when there is a subtitle, either of the two can be
// the group, so both are tried and a chat found by the subtitle wins.
// If several chats carry the same name, the one with the newest message is taken, and only if
// that message is recent (the notification is about a message that has just arrived).
static id WANSessionForTexts(NSString *title, NSString *subtitle, NSDate *shown, NSString **why) {
    NSString *how = nil;
    NSArray *sessions = WANChatSessions(&how);
    if (!sessions) { if (why) *why = how; return nil; }
    NSArray<NSString *> *wanted = @[WANFold(subtitle), WANFold(title)];
    for (NSString *name in wanted) {
        if (!name.length) continue;
        NSMutableArray *fits = [NSMutableArray array];
        for (id session in sessions) {
            if ([WANFold(WANNameOfSession(session)) isEqualToString:name]) [fits addObject:session];
        }
        if (fits.count == 1) {
            if (why) *why = [NSString stringWithFormat:@"1 of %lu chats has this %@ (%@)", (unsigned long)sessions.count, name == wanted[0] ? @"subtitle" : @"title", how];
            return fits[0];
        }
        if (fits.count > 1) {
            id best = nil; NSDate *bestDate = nil;
            for (id session in fits) {
                NSDate *d = WANDateOfSession(session);
                if (d && (!bestDate || [d compare:bestDate] == NSOrderedDescending)) { best = session; bestDate = d; }
            }
            NSTimeInterval age = bestDate ? fabs([(shown ?: [NSDate date]) timeIntervalSinceDate:bestDate]) : 1e9;
            if (best && age < 600) {
                if (why) *why = [NSString stringWithFormat:@"%lu chats share this name; took the one with a message %.0f s from the notification", (unsigned long)fits.count, age];
                return best;
            }
            if (why) *why = [NSString stringWithFormat:@"%lu chats share this name and none has a fresh message: not guessing", (unsigned long)fits.count];
            return nil;
        }
    }
    if (why) *why = [NSString stringWithFormat:@"none of %lu chats has this name (%@)", (unsigned long)sessions.count, how];
    return nil;
}

static NSString *WANJIDString(id jid);

// The chat screens above the chat list, and the id of the chat on top (nil if it cannot be read).
static UINavigationController *WANChatNavigation(NSString **topJid) {
    UIViewController *list = WANCall0(WANHelper(@"chatListViewController"), @"chatListViewController");
    UINavigationController *nav = [list isKindOfClass:[UIViewController class]] ? list.navigationController : nil;
    if (topJid) {
        *topJid = nil;
        UIViewController *top = nav.topViewController;
        for (NSString *key in @[@"chatSession", @"chatJID", @"jid", @"contactJID"]) {
            id value = (top && top != list) ? WANValue(top, key) : nil;
            if (!value || value == [NSNull null]) continue;
            *topJid = WANJIDString(value) ?: WANJIDString(WANValue(value, @"contactJID"));
            if (*topJid) break;
        }
    }
    return nav;
}

static BOOL WANOpenSession(id session, NSString **why) {
    id jid = WANJIDOfSession(session);
    if (!jid) { if (why) *why = @"the chat has no readable id"; return NO; }
    @try {
        NSString *topJid = nil, *wanted = WANJIDString(jid);
        UINavigationController *nav = WANChatNavigation(&topJid);
        if (wanted && topJid && [topJid isEqualToString:wanted] && !nav.presentedViewController) {
            if (why) *why = @"that chat is already on screen";
            return YES;
        }
        // Another chat is open: go back to the list first, so chats do not pile up.
        if (nav.viewControllers.count > 1) [nav popToRootViewControllerAnimated:NO];
    } @catch (NSException *e) {}
    for (NSString *name in @[@"openChatWithJID:", @"pushChatFromNavigationControllerWithJID:"]) {
        id helper = WANHelper(name);
        SEL sel = NSSelectorFromString(name);
        if (!helper || !WANTypes(helper, sel, 3) || WANArgType(helper, sel, 2) != '@') continue;
        ((void (*)(id, SEL, id))objc_msgSend)(helper, sel, jid);
        if (why) *why = [NSString stringWithFormat:@"asked Watusi to open it (%@ with a %@)", name, NSStringFromClass([jid class])];
        return YES;
    }
    if (why) *why = @"Watusi's open-chat call was not found";
    return NO;
}

static NSString *WANJIDString(id jid) {
    if ([jid isKindOfClass:[NSString class]]) return jid;
    id text = WANCall0(jid, @"stringRepresentation");
    return [text isKindOfClass:[NSString class]] ? text : nil;
}

// For the log: which screen is on top two seconds after the open call, and whether its chat is
// the one that was asked for. Class names and yes/no only.
static void WANLogChatOnScreen(id wantedJid, NSString *via) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            UIViewController *list = WANCall0(WANHelper(@"chatListViewController"), @"chatListViewController");
            UINavigationController *nav = [list isKindOfClass:[UIViewController class]] ? list.navigationController : nil;
            UIViewController *top = nav.topViewController;
            NSString *wanted = WANJIDString(wantedJid), *shown = nil;
            for (NSString *key in @[@"chatSession", @"chatJID", @"jid", @"contactJID"]) {
                id value = WANValue(top, key);
                if (!value || value == [NSNull null]) continue;
                shown = WANJIDString(value) ?: WANJIDString(WANJIDOfSession(value));
                if (shown) break;
            }
            RGNLog(@"routing (%@): on screen now: %@ (%lu screens deep); its chat is the one asked for: %@", via, top ? NSStringFromClass([top class]) : @"nothing found",
                   (unsigned long)nav.viewControllers.count, !shown ? @"could not tell" : (wanted && [shown isEqualToString:wanted]) ? @"YES" : @"NO");
        } @catch (NSException *e) { RGNLog(@"routing (%@): could not look at the screen (%@)", via, e.name); }
    });
}

static void WANRouteTexts(NSString *title, NSString *subtitle, NSDate *shown, NSString *via, int attempt) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            NSString *why = nil;
            id session = WANSessionForTexts(title, subtitle, shown, &why);
            if (!session) {
                // Right after a cold start WhatsApp has not loaded its chats yet: look again.
                if (attempt < 6) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ WANRouteTexts(title, subtitle, shown, via, attempt + 1); });
                    if (attempt == 0) RGNLog(@"routing (%@): title %lu chars, subtitle %lu chars: no chat yet (%@), trying again", via, (unsigned long)title.length, (unsigned long)subtitle.length, why);
                    return;
                }
                RGNLog(@"routing (%@): no chat opened: %@", via, why);
                // What the two texts look like, for working out formats that are not handled yet.
                NSString *(^shape)(NSString *) = ^NSString *(NSString *text) {
                    NSString *t = WANFold(text);
                    if (!t.length) return @"empty";
                    NSMutableArray *marks = [NSMutableArray array];
                    NSCharacterSet *phone = [NSCharacterSet characterSetWithCharactersInString:@"+0123456789 ()-"];
                    if ([[t stringByTrimmingCharactersInSet:phone] length] == 0) [marks addObject:@"looks like a phone number"];
                    if ([t hasPrefix:@"~"]) [marks addObject:@"starts with ~"];
                    if ([t containsString:@" @ "]) [marks addObject:@"has ' @ '"];
                    if ([t containsString:@": "]) [marks addObject:@"has ': '"];
                    if ([t containsString:@" to "]) [marks addObject:@"has ' to '"];
                    if ([t isEqualToString:@"whatsapp"]) [marks addObject:@"is the app's name"];
                    return [NSString stringWithFormat:@"%lu chars%@%@", (unsigned long)t.length, marks.count ? @", " : @"", [marks componentsJoinedByString:@", "]];
                };
                RGNLog(@"routing (%@): shapes: title %@; subtitle %@", via, shape(title), shape(subtitle));
                return;
            }
            NSString *opened = nil;
            BOOL ok = WANOpenSession(session, &opened);
            if (ok) WANLogChatOnScreen(WANJIDOfSession(session), via);
            RGNLog(@"routing (%@): title %lu chars, subtitle %lu chars: %@; %@%@", via, (unsigned long)title.length, (unsigned long)subtitle.length, why,
                   ok ? @"" : @"NOT opened: ", opened);
        } @catch (NSException *e) {
            RGNLog(@"routing (%@): stopped by an exception (%@): the tap only opens Watusi", via, e.name);
        }
    });
}

#pragma mark - Notification delegate hooks

static void WANHandleOurResponse(UNNotificationResponse *response, NSString *via) {
    if (![response.actionIdentifier isEqualToString:UNNotificationDefaultActionIdentifier]) return;
    UNNotification *tapped = response.notification;
    UNNotificationContent *content = tapped.request.content;
    RGNLog(@"tap delivered through %@", via);
    // The other relayed notifications of the same chat are read too.
    NSString *thread = content.threadIdentifier, *tappedId = tapped.request.identifier, *title = content.title;
    UNUserNotificationCenter *center = RGNNotificationCenter();
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        NSMutableArray *remove = [NSMutableArray array];
        for (UNNotification *n in delivered) {
            if (!RGNIsOurs(n)) continue;
            BOOL sameChat = thread.length && [n.request.content.threadIdentifier isEqualToString:thread] && [n.request.content.title isEqualToString:title ?: @""];
            if (sameChat || [n.request.identifier isEqualToString:tappedId]) [remove addObject:n.request.identifier];
        }
        if (remove.count) [center removeDeliveredNotificationsWithIdentifiers:remove];
    }];
    WANRouteTexts(content.title, content.subtitle, tapped.date, @"tap", 0);
}

@interface WANRealCenterDelegate : NSObject <UNUserNotificationCenterDelegate>
@end
@implementation WANRealCenterDelegate
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response withCompletionHandler:(void (^)(void))completionHandler {
    if (RGNIsOurs(response.notification)) WANHandleOurResponse(response, @"WatusiNotifier's own centre");
    if (completionHandler) completionHandler();
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    if (RGNIsOurs(notification)) RGNLog(@"our notification arrived while Watusi is in the foreground: not shown");
    if (completionHandler) completionHandler(UNNotificationPresentationOptionNone);
}
@end

static void WANInstallNotificationHooks(id delegate) {
    if (!delegate || [delegate isKindOfClass:[WANRealCenterDelegate class]]) return;
    Class cls = [delegate class];
    static NSMutableSet *seen; static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });
    @synchronized (seen) {
        if ([seen containsObject:NSStringFromClass(cls)]) return;
        [seen addObject:NSStringFromClass(cls)];
    }
    SEL selR = @selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:);
    Method mR = class_getInstanceMethod(cls, selR);
    IMP origR = mR ? method_getImplementation(mR) : NULL;
    class_replaceMethod(cls, selR, imp_implementationWithBlock(^(id self_, UNUserNotificationCenter *center, UNNotificationResponse *response, void (^completion)(void)) {
        if (RGNIsOurs(response.notification)) {
            WANHandleOurResponse(response, @"the app's own delegate");
            if (completion) completion();
            return;
        }
        if (origR) ((void (*)(id, SEL, id, id, id))origR)(self_, selR, center, response, completion);
        else if (completion) completion();
    }), "v@:@@@?");

    SEL selP = @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:);
    Method mP = class_getInstanceMethod(cls, selP);
    IMP origP = mP ? method_getImplementation(mP) : NULL;
    class_replaceMethod(cls, selP, imp_implementationWithBlock(^(id self_, UNUserNotificationCenter *center, UNNotification *notification, void (^completion)(UNNotificationPresentationOptions)) {
        if (RGNIsOurs(notification)) {
            RGNLog(@"our notification arrived while Watusi is in the foreground: not shown");
            if (completion) completion(UNNotificationPresentationOptionNone);
            return;
        }
        if (origP) ((void (*)(id, SEL, id, id, id))origP)(self_, selP, center, notification, completion);
        else if (completion) completion(UNNotificationPresentationOptionNone);
    }), "v@:@@@?");
    RGNLog(@"notification delegate %s hooked (tap handler %@, foreground handler %@)", class_getName(cls), origR ? @"wrapped" : @"added", origP ? @"wrapped" : @"added");
}

static void WANSwizzleDelegateSetter(void) {
    SEL sel = @selector(setDelegate:);
    Method m = class_getInstanceMethod([UNUserNotificationCenter class], sel);
    if (!m) { RGNLog(@"ERROR: -[UNUserNotificationCenter setDelegate:] not found"); return; }
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, id delegate) {
        @try { WANInstallNotificationHooks(delegate); } @catch (NSException *e) {}
        ((void (*)(id, SEL, id))orig)(center, sel, delegate);
    }));
}

#pragma mark - Self check and test hooks

static NSString *WANDescribeMethod(NSString *name) {
    Class cls = NSClassFromString(@"FRWhatsApp");
    SEL sel = NSSelectorFromString(name);
    if (!cls) return @"-";
    Method m = class_getClassMethod(cls, sel);
    if (m) return [NSString stringWithFormat:@"+%s", method_getTypeEncoding(m)];
    m = class_getInstanceMethod(cls, sel);
    if (m) return [NSString stringWithFormat:@"-%s", method_getTypeEncoding(m)];
    return @"missing";
}

static void WANSelfCheck(void) {
    @try {
        Class cls = NSClassFromString(@"FRWhatsApp");
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *name in @[@"openChatWithJID:", @"pushChatFromNavigationControllerWithJID:", @"fetchedResultsControllerForChatSessionsByIncludingGroups:", @"chatSessionForJID:", @"nameForJID:", @"sharedInstance"]) {
            [parts addObject:[NSString stringWithFormat:@"%@ %@", name, WANDescribeMethod(name)]];
        }
        RGNLog(@"check Watusi helper: FRWhatsApp %@; %@", cls ? @"present" : @"MISSING", [parts componentsJoinedByString:@"; "]);
        NSString *how = nil;
        NSArray *sessions = WANChatSessions(&how);
        NSInteger named = 0, withId = 0, dated = 0; NSString *sessionClass = nil, *jidClass = nil;
        for (id s in sessions) {
            if (WANNameOfSession(s).length) named++;
            id jid = WANJIDOfSession(s);
            if (jid) { withId++; jidClass = NSStringFromClass([jid class]); }
            if (WANDateOfSession(s)) dated++;
            sessionClass = NSStringFromClass([s class]);
        }
        RGNLog(@"check chats: %@: %@ chat(s) (%ld with a name, %ld with an id, %ld with a date; chat class %@, id class %@)",
               how, sessions ? [NSString stringWithFormat:@"%lu", (unsigned long)sessions.count] : @"no list of", (long)named, (long)withId, (long)dated, sessionClass ?: @"-", jidClass ?: @"-");
        UNUserNotificationCenter *center = RGNNotificationCenter();
        RGNLog(@"check identity: %@", RGNNotificationCenterDescription());
        [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
            RGNLog(@"check notifications: permission %@", RGNAuthName(settings.authorizationStatus));
            if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
                [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                                      completionHandler:^(BOOL granted, NSError *error) { RGNLog(@"asked for notification permission: %@", granted ? @"allowed" : @"not allowed"); }];
            }
        }];
        NSBundle *b = [NSBundle mainBundle];
        NSString *appex = [b.builtInPlugInsPath stringByAppendingPathComponent:@"RegramNotifierIntents.appex"];
        RGNLog(@"check bundle: intent definition %@, extension %@", [b pathForResource:@"Intents" ofType:@"intentdefinition"] ? @"ok" : @"MISSING",
               [[NSFileManager defaultManager] fileExistsAtPath:appex] ? @"present" : @"MISSING");
    } @catch (NSException *e) { RGNLog(@"self check stopped by an exception (%@)", e.name); }
}

#ifdef WAN_TEST_HOOKS
// Test builds only. Files in Documents/RegramNotifier, each used once and deleted:
//   test_post.txt   three lines (title, subtitle, text): posted as a relayed notification when
//                   the app goes to the background
//   test_route.txt  two lines (title, subtitle): looked up and opened when the app comes to the front
static NSString *WANTestFile(NSString *name) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [[docs stringByAppendingPathComponent:@"RegramNotifier"] stringByAppendingPathComponent:name];
}
static NSArray<NSString *> *WANTakeTestFile(NSString *name) {
    NSString *path = WANTestFile(name);
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text) return nil;
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    NSMutableArray *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    while (lines.count < 3) [lines addObject:@""];
    // "@recent" / "@group": the name of the newest 1:1 chat / group chat, filled in here so that
    // no real name ever has to be typed into a test file or written to the log.
    for (NSUInteger i = 0; i < 2; i++) {
        NSString *token = lines[i];
        if (![token isEqualToString:@"@recent"] && ![token isEqualToString:@"@group"]) continue;
        BOOL wantGroup = [token isEqualToString:@"@group"];
        id best = nil; NSDate *bestDate = nil;
        for (id session in WANChatSessions(NULL) ?: @[]) {
            NSString *jid = WANJIDString(WANJIDOfSession(session));
            if (!jid.length || [jid hasSuffix:@"@g.us"] != wantGroup || !WANNameOfSession(session).length) continue;
            if (!wantGroup && ![jid hasSuffix:@"@s.whatsapp.net"] && ![jid hasSuffix:@"@lid"]) continue;
            NSDate *d = WANDateOfSession(session);
            if (d && (!bestDate || [d compare:bestDate] == NSOrderedDescending)) { best = session; bestDate = d; }
        }
        NSString *resolved = WANNameOfSession(best);
        RGNLog(@"test: %@ stands for a chat name of %lu chars%@", token, (unsigned long)resolved.length, resolved.length ? @"" : @" (no such chat found)");
        lines[i] = resolved ?: @"";
    }
    return lines;
}
#endif

#pragma mark - Lifecycle

// If the app closes during launch three times in a row with the add-on active, the add-on stops
// installing its hooks (the extension keeps posting notifications regardless), so a problem here
// can never keep Watusi from opening. Delete the DISABLED file to switch it back on.
static BOOL WANLaunchGuardAllows(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [docs stringByAppendingPathComponent:@"RegramNotifier"];
    NSString *disabled = [dir stringByAppendingPathComponent:@"DISABLED_after_crashes.txt"];
    NSString *counter = [dir stringByAppendingPathComponent:@"launch_guard"];
    if ([fm fileExistsAtPath:disabled]) { RGNLog(@"the add-on is switched off by %@; delete that file to switch it back on", disabled.lastPathComponent); return NO; }
    NSInteger n = [[NSString stringWithContentsOfFile:counter encoding:NSUTF8StringEncoding error:nil] integerValue];
    if (n >= 3) {
        [@"WatusiNotifier switched itself off because the app closed during launch three times in a row. Notifications are still posted by the extension. Delete this file to switch it back on."
            writeToFile:disabled atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [fm removeItemAtPath:counter error:nil];
        RGNLog(@"3 unfinished launches in a row: the add-on is now switched off");
        return NO;
    }
    [[NSString stringWithFormat:@"%ld", (long)(n + 1)] writeToFile:counter atomically:YES encoding:NSUTF8StringEncoding error:nil];
    dispatch_block_t clear = ^{ [[NSFileManager defaultManager] removeItemAtPath:counter error:nil]; };
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *x) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), clear);
    }];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *x) { clear(); }];
    return YES;
}

__attribute__((constructor)) static void WANInit(void) {
    @autoreleasepool {
        NSBundle *b = [NSBundle mainBundle];
        RGNLog(@"---- WatusiNotifier " WAN_VERSION " (core " RGN_VERSION ", " RGN_FLAVOR ") loaded in %@ %@ (%@), iOS %@",
               b.bundleIdentifier, [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
               [b objectForInfoDictionaryKey:@"CFBundleVersion"], [UIDevice currentDevice].systemVersion);
        @try { if (!WANLaunchGuardAllows()) return; } @catch (NSException *e) { return; }
        WANSwizzleDelegateSetter();
        @try {
            UNUserNotificationCenter *own = RGNNotificationCenter();
            if (own != [UNUserNotificationCenter currentNotificationCenter]) {
                static WANRealCenterDelegate *ownDelegate;
                ownDelegate = [WANRealCenterDelegate new];
                own.delegate = ownDelegate;
            }
        } @catch (NSException *e) { RGNLog(@"could not set up the own notification centre (%@)", e.reason); }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            RGNLog(@"app finished launching (%@)", [UIApplication sharedApplication].applicationState == UIApplicationStateBackground ? @"in the background" : @"foreground");
            // The delegate may have been set before this dylib was loaded.
            @try { WANInstallNotificationHooks([UNUserNotificationCenter currentNotificationCenter].delegate); } @catch (NSException *e) {}
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ WANSelfCheck(); });
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            RGNHeartbeat();
#ifdef WAN_TEST_HOOKS
            NSArray<NSString *> *route = WANTakeTestFile(@"test_route.txt");
            if (route) { RGNLog(@"test: routing from test_route.txt"); WANRouteTexts(route[0], route[1], [NSDate date], @"test file", 0); }
#endif
        }];
#ifdef WAN_TEST_HOOKS
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
            NSArray<NSString *> *post = WANTakeTestFile(@"test_post.txt");
            if (!post) return;
            UIBackgroundTaskIdentifier task = [[UIApplication sharedApplication] beginBackgroundTaskWithExpirationHandler:^{}];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                RGNPost(post[0], post[1].length ? post[1] : nil, post[2], YES, ^(NSString *problem, NSString *detail) {
                    RGNLog(@"test: test_post.txt %@", problem ? [@"NOT posted: " stringByAppendingString:problem] : @"posted");
                    [[UIApplication sharedApplication] endBackgroundTask:task];
                });
            });
        }];
#endif
    }
}
