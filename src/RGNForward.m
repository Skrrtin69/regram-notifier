// RegramNotifier: let Regram's OWN local notifications through.
//
// Regram.dylib posts local notifications (for example its unsent-message alerts) through
// +[UNUserNotificationCenter currentNotificationCenter]. On a sideload that centre speaks
// for Instagram's bundle identifier, which iOS refuses for this process, so those alerts
// never appear. This file forwards exactly those calls to the centre opened under the
// app's real identifier (RGNNotificationCenter()).
//
// Deliberately NARROW:
//   - only calls whose caller is code inside Regram.dylib are forwarded; Instagram's own
//     calls keep going where they always went (nowhere), so its remove-all and clear calls
//     cannot start touching relayed notifications or the stored badge;
//   - only four calls: add a request, read the settings, ask for permission, remove
//     delivered notifications by identifier (Regram's own);
//   - a forwarded request gets its own thread, never a badge, and a marker so a tap on it
//     is handed back to the delegate Regram expects.
// Off switch: a file or folder NO_REGRAM_FORWARD in Documents/RegramNotifier, or
// "forwardRegramNotifications": false in routes.json.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import "RGNCore.h"
#import "RGNRouting.h"

NSString *const kRGNFromRegramKey = @"regramnotifier.fromRegram";
static NSString *const kRGNRegramThread = @"regramnotifier.regram-alerts";

// Which library made this call: the nearest caller that is neither this add-on's own code
// (the hook itself is the nearest frame, always) nor a system library (a call that arrives
// through a dispatch queue or a completion block has system frames in between).
// The first version stopped at its own frame and so never saw Regram.dylib behind it.
static NSString *RGNCallerImage(void) {
    NSArray<NSNumber *> *frames = [NSThread callStackReturnAddresses];
    NSUInteger limit = MIN(frames.count, (NSUInteger)40);
    for (NSUInteger i = 0; i < limit; i++) {
        Dl_info info;
        if (!dladdr((void *)frames[i].unsignedLongValue, &info) || !info.dli_fname) continue;
        const char *path = info.dli_fname;
        if (strncmp(path, "/System/", 8) == 0 || strncmp(path, "/usr/", 5) == 0) continue;     // system library
        const char *slash = strrchr(path, '/');
        const char *name = slash ? slash + 1 : path;
        if (strcmp(name, "RegramNotifier.dylib") == 0) continue;                                 // our own frames
        return @(name);
    }
    return nil;
}

static BOOL RGNForwardingOn(void) {
    if (RGNSwitchFileExists(@"NO_REGRAM_FORWARD")) return NO;
    return RGNSettingBool(@"forwardRegramNotifications", YES);
}

// YES when this call should be redirected: made on some other centre than ours, by Regram.
static BOOL RGNShouldForward(UNUserNotificationCenter *center, NSString **callerOut) {
    UNUserNotificationCenter *real = RGNNotificationCenter();
    if (center == real) return NO;                      // already the real one (ours, or not spoofed)
    NSString *caller = RGNCallerImage();
    if (callerOut) *callerOut = caller;
    if (![caller isEqualToString:@"Regram.dylib"]) return NO;
    return RGNForwardingOn();
}

// A request made on Instagram's centre that was NOT forwarded: one line per calling library
// per ten minutes. This is how the log shows who asks iOS for notifications at all.
static void RGNLogNotForwarded(NSString *what, NSString *caller) {
    static NSMutableDictionary *last;
    NSString *key = [NSString stringWithFormat:@"%@/%@", what, caller ?: @"?"];
    @synchronized ([RGNIntentHandler class]) {
        if (!last) last = [NSMutableDictionary dictionary];
        NSDate *when = last[key];
        if (when && -when.timeIntervalSinceNow < 600) return;
        if (last.count > 50) [last removeAllObjects];
        last[key] = [NSDate date];
    }
    RGNLog(@"regram: %@ on Instagram's own centre NOT forwarded (it came from %@%@)", what, caller ?: @"an unknown library",
           [caller isEqualToString:@"Regram.dylib"] ? @"; forwarding is switched off" : @", not from Regram.dylib");
}

static void RGNLogForward(NSString *kind, NSString *result) {
    static NSMutableDictionary *last;                    // one line per kind per minute at most
    BOOL logIt = NO;
    @synchronized ([RGNIntentHandler class]) {
        if (!last) last = [NSMutableDictionary dictionary];
        NSDate *when = last[kind];
        if (!when || -when.timeIntervalSinceNow > 60 || [kind hasPrefix:@"add"]) { last[kind] = [NSDate date]; logIt = YES; }
    }
    if (logIt) RGNLog(@"regram: forwarded %@ to the real notification centre: %@", kind, result);
}

void RGNForwardSetup(void) {
    Class cls = [UNUserNotificationCenter class];
    NSInteger hooked = 0;
    for (NSString *name in @[@"addNotificationRequest:withCompletionHandler:", @"getNotificationSettingsWithCompletionHandler:",
                             @"requestAuthorizationWithOptions:completionHandler:", @"removeDeliveredNotificationsWithIdentifiers:"])
        if (class_getInstanceMethod(cls, NSSelectorFromString(name))) hooked++;
    RGNLog(@"regram: forwarding of Regram's own alerts installed (%ld of 4 calls found; switch %@)", (long)hooked, RGNForwardingOn() ? @"on" : @"OFF");
    {   // add a request
        SEL sel = @selector(addNotificationRequest:withCompletionHandler:);
        Method m = class_getInstanceMethod(cls, sel);
        IMP orig = m ? method_getImplementation(m) : NULL;
        if (orig) method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, UNNotificationRequest *request, void (^completion)(NSError *)) {
            BOOL forward = NO; NSString *caller = nil;
            @try { forward = RGNShouldForward(center, &caller); } @catch (NSException *e) { forward = NO; }
            if (!forward) {
                @try { if (center != RGNNotificationCenter()) RGNLogNotForwarded(@"a notification request", caller); } @catch (NSException *e) {}
                ((void (*)(id, SEL, id, id))orig)(center, sel, request, completion);
                return;
            }
            @try {
                UNMutableNotificationContent *content = [request.content mutableCopy];
                if (!content.threadIdentifier.length) content.threadIdentifier = kRGNRegramThread;   // its own stack
                content.badge = nil;                                                                 // the badge is not Regram's to set
                NSMutableDictionary *info = [content.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
                info[kRGNFromRegramKey] = @1;
                content.userInfo = info;
                UNNotificationRequest *copy = [UNNotificationRequest requestWithIdentifier:request.identifier content:content trigger:request.trigger];
                NSString *kind = [NSString stringWithFormat:@"add (%@, title %lu / body %lu chars)",
                                  request.trigger ? NSStringFromClass([request.trigger class]) : @"immediate",
                                  (unsigned long)content.title.length, (unsigned long)content.body.length];
                ((void (*)(id, SEL, id, id))orig)(RGNNotificationCenter(), sel, copy, ^(NSError *error) {
                    RGNLogForward(kind, error ? [NSString stringWithFormat:@"FAILED %@ %ld", error.domain, (long)error.code] : @"ok");
                    if (completion) completion(error);
                });
            } @catch (NSException *e) {
                RGNLog(@"regram: forwarding a request failed (%@), passed on unchanged", e.name);
                ((void (*)(id, SEL, id, id))orig)(center, sel, request, completion);
            }
        }));
    }
    {   // read the settings (Regram looks at these before it posts)
        SEL sel = @selector(getNotificationSettingsWithCompletionHandler:);
        Method m = class_getInstanceMethod(cls, sel);
        IMP orig = m ? method_getImplementation(m) : NULL;
        if (orig) method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, id completion) {
            BOOL forward = NO;
            @try { forward = RGNShouldForward(center, NULL); } @catch (NSException *e) { forward = NO; }
            if (forward) RGNLogForward(@"settings read", @"ok");
            ((void (*)(id, SEL, id))orig)(forward ? RGNNotificationCenter() : center, sel, completion);
        }));
    }
    {   // ask for permission
        SEL sel = @selector(requestAuthorizationWithOptions:completionHandler:);
        Method m = class_getInstanceMethod(cls, sel);
        IMP orig = m ? method_getImplementation(m) : NULL;
        if (orig) method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, UNAuthorizationOptions options, id completion) {
            BOOL forward = NO;
            @try { forward = RGNShouldForward(center, NULL); } @catch (NSException *e) { forward = NO; }
            if (forward) RGNLogForward(@"permission request", @"ok");
            ((void (*)(id, SEL, UNAuthorizationOptions, id))orig)(forward ? RGNNotificationCenter() : center, sel, options, completion);
        }));
    }
    {   // remove delivered notifications by identifier (Regram's own ones)
        SEL sel = @selector(removeDeliveredNotificationsWithIdentifiers:);
        Method m = class_getInstanceMethod(cls, sel);
        IMP orig = m ? method_getImplementation(m) : NULL;
        if (orig) method_setImplementation(m, imp_implementationWithBlock(^(UNUserNotificationCenter *center, NSArray *identifiers) {
            BOOL forward = NO;
            @try { forward = RGNShouldForward(center, NULL); } @catch (NSException *e) { forward = NO; }
            if (forward) {
                // Never let this reach a relayed notification or the badge baseline.
                NSMutableArray *safe = [NSMutableArray array];
                for (id ident in identifiers) {
                    if (![ident isKindOfClass:[NSString class]]) continue;
                    if ([ident hasPrefix:kRGNIdPrefix] || [ident hasPrefix:@"regramnotifier."]) continue;
                    [safe addObject:ident];
                }
                RGNLogForward(@"remove by identifier", [NSString stringWithFormat:@"%lu item(s)", (unsigned long)safe.count]);
                ((void (*)(id, SEL, id))orig)(RGNNotificationCenter(), sel, safe);
                return;
            }
            ((void (*)(id, SEL, id))orig)(center, sel, identifiers);
        }));
    }
}
