// RegramNotifier: which chats make up Instagram's unread count.
//
// Instagram's icon number counts unread CHATS. A relayed message from a chat that is
// already in that number must not add one. To know that, this file reads Instagram's own
// published inbox snapshot from inside the app, at the moment Instagram writes its count.
//
// Everything here is PRIVATE Instagram API, read from Instagram 457's class metadata.
// The exact symbols are listed in routing/badge_methods.txt (checked by tools/check_hooks.py
// and by tools/patch_ipa.sh). The rules that keep it harmless when any of it changes:
//   - every object is checked for its class and for the selector before each call;
//   - the result is used ONLY if the number of unread chats found equals the number
//     Instagram itself is writing; otherwise nothing is passed on and the extension keeps
//     its plain once-per-chat counting;
//   - nothing here runs on the path that posts a notification.
// No usernames or titles are ever logged, only counts.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "RGNCore.h"
#import "RGNRouting.h"

// The selectors used, declared so the compiler emits correctly typed calls. The type of
// each was confirmed in the class metadata (B = BOOL, @ = object).
@protocol RGNInstagramInboxShapes <NSObject>
@optional
- (id)publishedThreadSet;          // IGDirectCache            -> IGDirectPublishedThreadSet (fast-enumerable)
- (id)inboxMetadata;               // IGDirectCache            (only hooked to notice the cache object)
- (BOOL)isUnread;                  // IGDirectPublishedThread
- (BOOL)isOldMessageRequest;       // IGDirectPublishedThread
- (id)metadata;                    // IGDirectPublishedThread  -> IGDirectThreadMetadata
- (id)displayName;                 // IGDirectPublishedThread
- (BOOL)isGroup;                   // IGDirectThreadMetadata
- (BOOL)isMuted;                   // IGDirectThreadMetadata
- (BOOL)isMessageRequest;          // IGDirectThreadMetadata
- (BOOL)isSpamRequest;             // IGDirectThreadMetadata
- (BOOL)isArchived;                // IGDirectThreadMetadata
- (id)users;                       // IGDirectThreadMetadata   -> array of user objects
- (id)threadTitle;                 // IGDirectThreadMetadata
- (id)username;                    // the user objects (class not fixed; probed at run time)
// Only for the properties that might keep a chat out of Instagram's number (see RGNFacet):
- (id)hiddenChatInfo;              // IGDirectThreadMetadata
- (NSInteger)folderType;           // IGDirectThreadMetadata (q)
- (id)customFolderId;              // IGDirectThreadMetadata
- (BOOL)isMarkedAsUnread;          // IGDirectThreadMetadata
- (BOOL)isMentionsMuted;           // IGDirectThreadMetadata
- (BOOL)isStale;                   // IGDirectThreadMetadata
- (BOOL)hasLimitedThreadMetadata;  // IGDirectThreadMetadata
- (BOOL)isSelfThread;              // IGDirectThreadMetadata
- (NSInteger)lockStatus;           // IGDirectThreadMetadata (q)
- (NSInteger)messageRequestType;   // IGDirectThreadMetadata (q)
- (BOOL)isPinned;                  // IGDirectThreadMetadata
- (id)primarySortingDate;          // IGDirectPublishedThread
- (id)viewerId;                    // IGDirectPublishedThread
- (id)publishedMessageSet;         // IGDirectPublishedThread
- (NSUInteger)count;               // IGDirectPublishedMessageSet
- (id)objectAtIndexedSubscript:(NSUInteger)index;
- (id)senderPk;                    // IGDirectPublishedMessageMetadata
- (id)serverTimestamp;             // IGDirectPublishedMessageMetadata
// v15 evidence log only:
- (id)threadId;                    // IGDirectPublishedThread (NSString)
- (id)messageId;                   // IGDirectPublishedMessageMetadata (NSString)
- (id)serverId;                    // IGDirectPublishedMessageMetadata (NSString)
@end

static NSHashTable *gRGNCaches;     // weak: every IGDirectCache seen (one per logged-in account)
// The way of counting that last equalled Instagram's own number: which rule, which account.
static NSInteger gRGNMatchRule = -1;     // see RGNRuleBase / RGNRuleFacet
static BOOL gRGNMatchAll = NO;
static __weak id gRGNMatchCache;

static void RGNNoteCache(id cache) {
    if (!cache) return;
    @synchronized ([RGNIntentHandler class]) {
        if (!gRGNCaches) gRGNCaches = [NSHashTable weakObjectsHashTable];
        [gRGNCaches addObject:cache];
    }
}

// Wraps a no-argument, object-returning getter of IGDirectCache so that each call tells us
// which cache objects exist. The original result is returned untouched.
static BOOL RGNWatchGetter(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    const char *types = method_getTypeEncoding(m);
    if (!types || types[0] != '@') return NO;            // must return an object
    IMP orig = method_getImplementation(m);
    IMP imp = imp_implementationWithBlock(^id(id self_) {
        RGNNoteCache(self_);
        return ((id (*)(id, SEL))orig)(self_, sel);
    });
    if (!class_addMethod(cls, sel, imp, types)) method_setImplementation(m, imp);
    return YES;
}

NSArray *RGNKnownInboxCaches(void) {
    @synchronized ([RGNIntentHandler class]) { return gRGNCaches.allObjects ?: @[]; }
}

void RGNUnreadSetup(void) {
    static BOOL done = NO;
    @synchronized ([RGNIntentHandler class]) { if (done) return; }
    Class cache = NSClassFromString(@"IGDirectCache");
    if (!cache) return;                                  // not loaded yet, or not Instagram: try again later
    @synchronized ([RGNIntentHandler class]) { if (done) return; done = YES; }
    BOOL a = RGNWatchGetter(cache, @selector(publishedThreadSet));
    BOOL b = RGNWatchGetter(cache, @selector(inboxMetadata));
    RGNLog(@"badge: watching Instagram's inbox cache (publishedThreadSet %@, inboxMetadata %@)", a ? @"ok" : @"MISSING", b ? @"ok" : @"MISSING");
}

static NSString *RGNKeyForThread(id thread) {
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    if (!meta) return nil;
    BOOL group = [meta respondsToSelector:@selector(isGroup)] && [meta isGroup];
    if (!group) {
        id users = [meta respondsToSelector:@selector(users)] ? [meta users] : nil;
        if ([users isKindOfClass:[NSArray class]] && [users count] == 1) {
            id user = [users firstObject];
            id name = [user respondsToSelector:@selector(username)] ? [user username] : nil;
            if ([name isKindOfClass:[NSString class]] && [name length]) return RGNCountKey(name);
        }
        return nil;
    }
    id title = [meta respondsToSelector:@selector(threadTitle)] ? [meta threadTitle] : nil;
    if (![title isKindOfClass:[NSString class]] || ![title length])
        title = [thread respondsToSelector:@selector(displayName)] ? [thread displayName] : nil;
    return ([title isKindOfClass:[NSString class]] && [title length]) ? RGNCountKey(title) : nil;
}

// The key a relay titled with the 1:1 partner's DISPLAY NAME would have, or nil (no such name,
// a group, or the same as the username's key).
static NSString *RGNAltKeyForThread(id thread) {
    @try {
        id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
        if (!meta || ([meta respondsToSelector:@selector(isGroup)] && [meta isGroup])) return nil;
        id users = [meta respondsToSelector:@selector(users)] ? [meta users] : nil;
        if (![users isKindOfClass:[NSArray class]] || [users count] != 1) return nil;
        id user = [users firstObject];
        SEL sel = NSSelectorFromString(@"fullName");
        if (![user respondsToSelector:sel]) return nil;
        Method m = class_getInstanceMethod(object_getClass(user), sel);
        const char *types = m ? method_getTypeEncoding(m) : NULL;
        if (!types || types[0] != '@' || method_getNumberOfArguments(m) != 2) return nil;
        id full = ((id (*)(id, SEL))objc_msgSend)(user, sel);
        if (![full isKindOfClass:[NSString class]] || ![full length]) return nil;
        NSString *key = RGNCountKey(full);
        return [key isEqualToString:RGNKeyForThread(thread)] ? nil : key;
    } @catch (NSException *e) { return nil; }
}

// One way of deciding which unread chats Instagram counts. Tried from strictest to loosest;
// the first whose total equals Instagram's own number is the one used.
typedef NS_ENUM(NSInteger, RGNUnreadFilter) { RGNUnreadNoRequestsNoMuted = 0, RGNUnreadNoRequests, RGNUnreadAll, RGNUnreadFilterCount };

static BOOL RGNThreadCounts(id thread, RGNUnreadFilter filter) {
    if (![thread respondsToSelector:@selector(isUnread)] || ![thread isUnread]) return NO;
    if (filter == RGNUnreadAll) return YES;
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    if ([meta respondsToSelector:@selector(isMessageRequest)] && [meta isMessageRequest]) return NO;
    if ([meta respondsToSelector:@selector(isSpamRequest)] && [meta isSpamRequest]) return NO;
    if ([meta respondsToSelector:@selector(isArchived)] && [meta isArchived]) return NO;
    if ([thread respondsToSelector:@selector(isOldMessageRequest)] && [thread isOldMessageRequest]) return NO;
    if (filter == RGNUnreadNoRequests) return YES;
    if ([meta respondsToSelector:@selector(isMuted)] && [meta isMuted]) return NO;
    return YES;
}

#pragma mark - Why the list and Instagram's number differ

// On the phone (log of 6 Dec 2026) every rule above found about two unread chats MORE than
// Instagram's own number. Some property must keep those chats out of it. These are the
// candidates Instagram's thread metadata offers. Each is (1) counted in a log line when the
// numbers differ, and (2) tried as an extra rule: "rule 0 or 1, but without the chats that
// have this property". Such a rule is used only if its total equals Instagram's number and no
// other property gives a different set of chats with the same total.
typedef NS_ENUM(NSInteger, RGNFacet) {
    RGNFacetHidden = 0, RGNFacetOtherFolder, RGNFacetCustomFolder, RGNFacetMarkedUnread, RGNFacetMentionsMuted,
    RGNFacetStale, RGNFacetLimited, RGNFacetSelf, RGNFacetLocked, RGNFacetRequestType, RGNFacetNewestYours,
    RGNFacetInactive30, RGNFacetNewestOwnOther,
    RGNFacetRuleCount,                          // the ones above may be tried as rules; the rest are only counted
    RGNFacetPinned = RGNFacetRuleCount, RGNFacetGroup, RGNFacetCount
};
static NSString *const kRGNFacetNames[RGNFacetCount] = {
    @"hidden chat", @"in another folder", @"in a custom folder", @"marked as unread by hand", @"mentions muted",
    @"stale", @"limited data", @"chat with yourself", @"locked", @"has a request type", @"newest message is yours",
    @"no activity for 30 days", @"newest message is from another of your accounts", @"pinned", @"group"
};

static double RGNSeconds(id value) {
    if ([value isKindOfClass:[NSDate class]]) return [value timeIntervalSince1970];
    if ([value isKindOfClass:[NSNumber class]]) { double d = [value doubleValue]; return d > 1e11 ? d / 1000.0 : d; }
    return 0;
}

static NSString *RGNIdString(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    return nil;
}

// The ids of the accounts logged in to this app. Instagram only loads an account's inbox once
// that account has been opened, so the ids seen are also REMEMBERED in the add-on's folder
// (known_accounts.plist: the numeric account ids only, nothing else; at most 20). Opening each
// account once is then enough for good. Delete the file to forget them.
static NSSet<NSString *> *gRGNOwnIds;

static NSString *RGNKnownAccountsPath(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [[docs stringByAppendingPathComponent:@"RegramNotifier"] stringByAppendingPathComponent:@"known_accounts.plist"];
}

static void RGNRefreshOwnIds(NSArray<NSArray *> *perCache) {
    NSMutableSet *ids = [NSMutableSet set];
    for (NSArray *threads in perCache) {
        for (id thread in threads) {
            NSString *v = [thread respondsToSelector:@selector(viewerId)] ? RGNIdString([thread viewerId]) : nil;
            if (v.length) { [ids addObject:v]; break; }
        }
    }
    static BOOL loaded = NO;
    @synchronized ([RGNIntentHandler class]) {
        NSMutableSet *all = [NSMutableSet setWithSet:gRGNOwnIds ?: [NSSet set]];
        if (!loaded) {
            loaded = YES;
            NSArray *saved = [NSArray arrayWithContentsOfFile:RGNKnownAccountsPath()];
            for (id s in saved) if ([s isKindOfClass:[NSString class]] && [s length] && [s length] < 40) [all addObject:s];
            if (all.count) RGNLog(@"badge: %lu of your accounts remembered from earlier runs", (unsigned long)all.count);
        }
        NSUInteger before = all.count;
        for (NSString *v in ids) if (all.count < 20) [all addObject:v];
        if (all.count != before) {
            [[NSFileManager defaultManager] createDirectoryAtPath:[RGNKnownAccountsPath() stringByDeletingLastPathComponent]
                                      withIntermediateDirectories:YES attributes:nil error:nil];
            BOOL ok = [all.allObjects writeToFile:RGNKnownAccountsPath() atomically:YES];
            RGNLog(@"badge: now knows %lu of your accounts (%lu new)%@", (unsigned long)all.count,
                   (unsigned long)(all.count - before), ok ? @"" : @"; could not save them");
        }
        gRGNOwnIds = [all copy];
    }
}

// The sender id of the newest message of this chat (nil if unknown).
static NSString *RGNNewestSender(id thread) {
    id set = [thread respondsToSelector:@selector(publishedMessageSet)] ? [thread publishedMessageSet] : nil;
    if (![set respondsToSelector:@selector(count)] || ![set respondsToSelector:@selector(objectAtIndexedSubscript:)]) return nil;
    NSUInteger n = [set count];
    if (!n || n > 100000) return nil;
    id first = [set objectAtIndexedSubscript:0], last = [set objectAtIndexedSubscript:n - 1];
    id fm = [first respondsToSelector:@selector(metadata)] ? [first metadata] : nil;
    id lm = [last respondsToSelector:@selector(metadata)] ? [last metadata] : nil;
    double ft = [fm respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([fm serverTimestamp]) : 0;
    double lt = [lm respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([lm serverTimestamp]) : 0;
    id newest = ft > lt ? fm : lm;
    return [newest respondsToSelector:@selector(senderPk)] ? RGNIdString([newest senderPk]) : nil;
}

// Is the newest message from ANOTHER account that is also logged in here (e.g. your alt in a
// group with your main account)?
static BOOL RGNNewestIsOwnOther(id thread) {
    NSString *viewer = [thread respondsToSelector:@selector(viewerId)] ? RGNIdString([thread viewerId]) : nil;
    NSString *sender = RGNNewestSender(thread);
    if (!viewer.length || !sender.length || [sender isEqualToString:viewer]) return NO;
    NSSet *own = nil;
    @synchronized ([RGNIntentHandler class]) { own = gRGNOwnIds; }
    return [own containsObject:sender];
}

// Is the newest message of this chat one the account itself sent?
static BOOL RGNNewestIsYours(id thread) {
    NSString *viewer = [thread respondsToSelector:@selector(viewerId)] ? RGNIdString([thread viewerId]) : nil;
    id set = [thread respondsToSelector:@selector(publishedMessageSet)] ? [thread publishedMessageSet] : nil;
    if (!viewer.length || ![set respondsToSelector:@selector(count)] || ![set respondsToSelector:@selector(objectAtIndexedSubscript:)]) return NO;
    NSUInteger n = [set count];
    if (!n || n > 100000) return NO;
    id first = [set objectAtIndexedSubscript:0], last = [set objectAtIndexedSubscript:n - 1];
    id fm = [first respondsToSelector:@selector(metadata)] ? [first metadata] : nil;
    id lm = [last respondsToSelector:@selector(metadata)] ? [last metadata] : nil;
    double ft = [fm respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([fm serverTimestamp]) : 0;
    double lt = [lm respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([lm serverTimestamp]) : 0;
    id newest = ft > lt ? fm : lm;
    NSString *sender = [newest respondsToSelector:@selector(senderPk)] ? RGNIdString([newest senderPk]) : nil;
    return [sender isEqualToString:viewer];
}

static NSInteger RGNFolderOf(id meta) {
    return [meta respondsToSelector:@selector(folderType)] ? [meta folderType] : NSIntegerMin;
}

// The folder most chats are in (taken to be the main inbox).
static NSInteger RGNUsualFolder(NSArray *threads) {
    NSCountedSet *folders = [NSCountedSet set];
    for (id thread in threads) {
        id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
        NSInteger f = RGNFolderOf(meta);
        if (f != NSIntegerMin) [folders addObject:@(f)];
    }
    NSNumber *best = nil;
    for (NSNumber *f in folders) if (!best || [folders countForObject:f] > [folders countForObject:best]) best = f;
    return best ? best.integerValue : NSIntegerMin;
}

#pragma mark - v14: every simple flag of the chat, found at run time

// The log of 6-7 Dec 2026 showed the list one chat above Instagram's number for hours, while
// Instagram's Primary tab showed exactly Instagram's number of unread chats. None of the named
// properties above singled that chat out. So v14 also reads every declared yes/no or whole-number
// PROPERTY of the chat's metadata and of the chat itself (not arbitrary methods: only declared
// properties, and none whose name starts with "should"), found at run time from the class.
// A flag counts as "set" when it is YES / not zero. Each such flag is a further facet, numbered
// from kRGNFlagBase on, counted in the log line and tried as a rule like the ones above.
enum { kRGNFlagBase = 100 };
static NSArray<NSDictionary *> *gRGNFlags;      // @{ @"sel": NSString, @"type": @"B"/@"c"/@"q", @"meta": @YES/@NO }

static NSSet *RGNFlagSkip(void) {
    static NSSet *skip; static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Already used above (as base filters or named facets), or the same for every chat.
        skip = [NSSet setWithArray:@[@"isUnread", @"isOldMessageRequest", @"isGroup", @"isMuted", @"isMessageRequest",
            @"isSpamRequest", @"isArchived", @"isMarkedAsUnread", @"isMentionsMuted", @"isStale", @"hasLimitedThreadMetadata",
            @"isSelfThread", @"lockStatus", @"messageRequestType", @"isPinned", @"folderType", @"participantsCount",
            @"relevancyScore", @"capabilities_0", @"capabilities_1", @"chatFontStyle"]];
    });
    return skip;
}

static void RGNAddFlagsOfClass(Class cls, BOOL meta, NSMutableArray *out, NSMutableSet *seen) {
    if (!cls) return;
    unsigned int n = 0;
    objc_property_t *props = class_copyPropertyList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        const char *attrs = property_getAttributes(props[i]);
        if (!attrs || attrs[0] != 'T' || !(attrs[1] == 'B' || attrs[1] == 'c' || attrs[1] == 'q') || attrs[2] != ',') continue;
        NSString *getter = @(property_getName(props[i]));
        NSString *a = @(attrs);
        NSRange g = [a rangeOfString:@",G"];
        if (g.location != NSNotFound) {                  // custom getter name
            NSString *rest = [a substringFromIndex:g.location + 2];
            NSRange comma = [rest rangeOfString:@","];
            getter = comma.location == NSNotFound ? rest : [rest substringToIndex:comma.location];
        }
        if (!getter.length || [getter hasPrefix:@"should"] || [getter containsString:@":"] || [RGNFlagSkip() containsObject:getter]) continue;
        SEL sel = NSSelectorFromString(getter);
        Method m = class_getInstanceMethod(cls, sel);
        if (!m || method_getNumberOfArguments(m) != 2) continue;
        char ret[8] = {0};
        method_getReturnType(m, ret, sizeof ret);
        if (ret[0] != attrs[1] || ret[1] != 0) continue;  // the method must really return that type
        NSString *key = [NSString stringWithFormat:@"%d%@", meta, getter];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [out addObject:@{@"sel": getter, @"type": [NSString stringWithFormat:@"%c", attrs[1]], @"meta": @(meta)}];
    }
    free(props);
}

// Built once, from the first chat seen. Returns the number of flags (0 if none).
static NSInteger RGNFlagsFrom(NSArray *threads) {
    @synchronized ([RGNIntentHandler class]) { if (gRGNFlags) return gRGNFlags.count; }
    id thread = threads.firstObject;
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    if (!thread || !meta) return 0;
    NSMutableArray *flags = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    // The object's own class and its Instagram superclasses (stopping at NSObject).
    for (Class c = object_getClass(meta); c && c != [NSObject class]; c = class_getSuperclass(c)) RGNAddFlagsOfClass(c, YES, flags, seen);
    for (Class c = object_getClass(thread); c && c != [NSObject class]; c = class_getSuperclass(c)) RGNAddFlagsOfClass(c, NO, flags, seen);
    @synchronized ([RGNIntentHandler class]) {
        if (!gRGNFlags) {
            gRGNFlags = [flags copy];
            NSMutableArray *names = [NSMutableArray array];
            for (NSDictionary *f in gRGNFlags) [names addObject:f[@"sel"]];
            RGNLog(@"badge: %lu flag(s) of the chats are also compared from now on: %@", (unsigned long)gRGNFlags.count,
                   names.count ? [names componentsJoinedByString:@", "] : @"none");
        }
        return gRGNFlags.count;
    }
}

static NSInteger RGNFlagCount(void) {
    @synchronized ([RGNIntentHandler class]) { return gRGNFlags.count; }
}

static NSDictionary *RGNFlagAt(NSInteger i) {
    @synchronized ([RGNIntentHandler class]) { return (i >= 0 && i < (NSInteger)gRGNFlags.count) ? gRGNFlags[i] : nil; }
}

static BOOL RGNFlagSet(id thread, id meta, NSInteger i) {
    NSDictionary *f = RGNFlagAt(i);
    if (!f) return NO;
    id target = [f[@"meta"] boolValue] ? meta : thread;
    SEL sel = NSSelectorFromString(f[@"sel"]);
    if (!target || ![target respondsToSelector:sel]) return NO;
    char t = [f[@"type"] characterAtIndex:0];
    if (t == 'q') return ((long long (*)(id, SEL))objc_msgSend)(target, sel) != 0;
    return ((BOOL (*)(id, SEL))objc_msgSend)(target, sel) != NO;
}

static NSString *RGNFacetName(NSInteger facet) {
    if (facet >= kRGNFlagBase) {
        NSDictionary *f = RGNFlagAt(facet - kRGNFlagBase);
        return f ? [NSString stringWithFormat:@"flag %@", f[@"sel"]] : @"flag ?";
    }
    return (facet >= 0 && facet < RGNFacetCount) ? kRGNFacetNames[facet] : @"?";
}

// The facets tried as rules: the named ones, then the flags.
static NSArray<NSNumber *> *RGNRuleFacets(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSInteger f = 0; f < RGNFacetRuleCount; f++) [all addObject:@(f)];
    for (NSInteger i = 0; i < RGNFlagCount(); i++) [all addObject:@(kRGNFlagBase + i)];
    return all;
}

static BOOL RGNThreadHasFacet(id thread, NSInteger facet, NSInteger usualFolder) {
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    if (facet >= kRGNFlagBase) return RGNFlagSet(thread, meta, facet - kRGNFlagBase);
    switch ((RGNFacet)facet) {
        case RGNFacetHidden:        return [meta respondsToSelector:@selector(hiddenChatInfo)] && [meta hiddenChatInfo] != nil;
        case RGNFacetOtherFolder:   { NSInteger f = RGNFolderOf(meta); return f != NSIntegerMin && usualFolder != NSIntegerMin && f != usualFolder; }
        case RGNFacetCustomFolder:  {
            id v = [meta respondsToSelector:@selector(customFolderId)] ? [meta customFolderId] : nil;
            if ([v isKindOfClass:[NSString class]]) return [v length] > 0 && ![v isEqualToString:@"0"];
            if ([v isKindOfClass:[NSNumber class]]) return [v longLongValue] != 0;
            return NO;
        }
        case RGNFacetMarkedUnread:  return [meta respondsToSelector:@selector(isMarkedAsUnread)] && [meta isMarkedAsUnread];
        case RGNFacetMentionsMuted: return [meta respondsToSelector:@selector(isMentionsMuted)] && [meta isMentionsMuted];
        case RGNFacetStale:         return [meta respondsToSelector:@selector(isStale)] && [meta isStale];
        case RGNFacetLimited:       return [meta respondsToSelector:@selector(hasLimitedThreadMetadata)] && [meta hasLimitedThreadMetadata];
        case RGNFacetSelf:          return [meta respondsToSelector:@selector(isSelfThread)] && [meta isSelfThread];
        case RGNFacetLocked:        return [meta respondsToSelector:@selector(lockStatus)] && [meta lockStatus] != 0;
        case RGNFacetRequestType:   return [meta respondsToSelector:@selector(messageRequestType)] && [meta messageRequestType] != 0;
        case RGNFacetNewestYours:   return RGNNewestIsYours(thread);
        case RGNFacetNewestOwnOther: return RGNNewestIsOwnOther(thread);
        case RGNFacetInactive30: {
            double when = [thread respondsToSelector:@selector(primarySortingDate)] ? RGNSeconds([thread primarySortingDate]) : 0;
            return when > 0 && [NSDate date].timeIntervalSince1970 - when > 30 * 86400;
        }
        case RGNFacetPinned:        return [meta respondsToSelector:@selector(isPinned)] && [meta isPinned];
        case RGNFacetGroup:         return [meta respondsToSelector:@selector(isGroup)] && [meta isGroup];
        default:                    return NO;
    }
}

// A rule: a base filter, optionally "without the chats that have one property".
// Encoded in one number: 0..2 = the base filters; 3 + facet * 2 + base (base 0 or 1).
static NSInteger RGNRuleBase(NSInteger rule)  { return rule < 3 ? rule : (rule - 3) % 2; }
static NSInteger RGNRuleFacet(NSInteger rule) { return rule < 3 ? -1 : (rule - 3) / 2; }
static NSInteger RGNRuleMake(NSInteger base, NSInteger facet) { return facet < 0 ? base : 3 + facet * 2 + base; }

static NSString *RGNRuleName(NSInteger rule) {
    NSInteger facet = RGNRuleFacet(rule);
    if (facet < 0) return [NSString stringWithFormat:@"rule %ld", (long)rule];
    return [NSString stringWithFormat:@"rule %ld without chats that are '%@'", (long)RGNRuleBase(rule), RGNFacetName(facet)];
}

// The unread chats of `threads` under `rule`: their count, and the keys of those that can be named.
static NSArray<NSString *> *RGNKeysUnder(NSArray *threads, NSInteger rule, NSInteger usualFolder, NSInteger *unreadOut, NSInteger *keyedOut) {
    NSInteger base = RGNRuleBase(rule), facet = RGNRuleFacet(rule);
    NSMutableArray *keys = [NSMutableArray array];
    NSInteger unread = 0, keyed = 0;
    for (id thread in threads) {
        if (!RGNThreadCounts(thread, (RGNUnreadFilter)base)) continue;
        if (facet >= 0 && RGNThreadHasFacet(thread, facet, usualFolder)) continue;
        unread++;
        NSString *key = RGNKeyForThread(thread);
        if (key) { keyed++; if (![keys containsObject:key]) [keys addObject:key]; }
        // v21: Instagram titles a message with the sender's display name when there is one, so
        // a relay for this chat may carry that name: its key counts as this chat too.
        NSString *alt = RGNAltKeyForThread(thread);
        if (alt && ![keys containsObject:alt]) [keys addObject:alt];
    }
    if (unreadOut) *unreadOut = unread;
    if (keyedOut) *keyedOut = keyed;
    return keys;
}

// One log line, counts only: what the unread chats of the main account have that might keep
// them out of Instagram's number. At most every ten minutes, or when the numbers change.
static void RGNLogDifference(NSArray *threads, NSInteger instagramCount, NSInteger usualFolder, NSString *usedRule) {
    NSMutableArray *unread = [NSMutableArray array];
    for (id thread in threads) if (RGNThreadCounts(thread, RGNUnreadNoRequestsNoMuted)) [unread addObject:thread];
    NSInteger all = 0;
    for (id thread in threads) if (RGNThreadCounts(thread, RGNUnreadAll)) all++;
    NSString *signature = [NSString stringWithFormat:@"%ld/%lu/%ld/%@", (long)instagramCount, (unsigned long)unread.count, (long)all, usedRule ?: @"-"];
    static NSString *lastSignature; static CFAbsoluteTime lastAt = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    @synchronized ([RGNIntentHandler class]) {
        if ([signature isEqualToString:lastSignature] && now - lastAt < 600) return;
        lastSignature = signature; lastAt = now;
    }
    NSMutableArray *have = [NSMutableArray array], *wouldMatch = [NSMutableArray array];
    for (NSInteger f = 0; f < RGNFacetCount; f++) {
        NSInteger n = 0;
        for (id thread in unread) if (RGNThreadHasFacet(thread, f, usualFolder)) n++;
        if (n) [have addObject:[NSString stringWithFormat:@"%@ %ld", kRGNFacetNames[f], (long)n]];
        if (n && (NSInteger)unread.count - n == instagramCount) [wouldMatch addObject:kRGNFacetNames[f]];
    }
    // The run-time flags: listed only when set on SOME but not all of the unread chats (a flag
    // set on all of them cannot be what tells one apart), with how many of ALL chats have it.
    NSInteger flagsOnAll = 0;
    for (NSInteger i = 0; i < RGNFlagCount(); i++) {
        NSInteger facet = kRGNFlagBase + i, n = 0, everywhere = 0;
        for (id thread in unread) if (RGNThreadHasFacet(thread, facet, usualFolder)) n++;
        if (!n) continue;
        if (n == (NSInteger)unread.count) { flagsOnAll++; continue; }
        for (id thread in threads) if (RGNThreadHasFacet(thread, facet, usualFolder)) everywhere++;
        [have addObject:[NSString stringWithFormat:@"%@ %ld (of %ld in all chats)", RGNFacetName(facet), (long)n, (long)everywhere]];
        if ((NSInteger)unread.count - n == instagramCount) [wouldMatch addObject:RGNFacetName(facet)];
    }
    if (flagsOnAll) [have addObject:[NSString stringWithFormat:@"%ld flag(s) set on every one of them", (long)flagsOnAll]];
    NSCountedSet *folders = [NSCountedSet set];
    for (id thread in unread) {
        id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
        NSInteger f = RGNFolderOf(meta);
        [folders addObject:f == NSIntegerMin ? @"?" : [NSString stringWithFormat:@"%ld", (long)f]];
    }
    NSMutableArray *folderText = [NSMutableArray array];
    for (NSString *f in [folders.allObjects sortedArrayUsingSelector:@selector(compare:)])
        [folderText addObject:[NSString stringWithFormat:@"%@ x%lu", f, (unsigned long)[folders countForObject:f]]];
    RGNLog(@"badge: inbox list vs Instagram: Instagram counts %ld; the list has %lu unread chat(s) by rule 0 (%ld counting every unread chat, %lu chats in all). "
           @"Of those %lu: %@. Folders: %@ (usual %@). Leaving out one kind would give Instagram's number for: %@. Used: %@",
           (long)instagramCount, (unsigned long)unread.count, (long)all, (unsigned long)threads.count, (unsigned long)unread.count,
           have.count ? [have componentsJoinedByString:@", "] : @"none of the listed properties",
           folderText.count ? [folderText componentsJoinedByString:@", "] : @"-",
           usualFolder == NSIntegerMin ? @"?" : [NSString stringWithFormat:@"%ld", (long)usualFolder],
           wouldMatch.count ? [wouldMatch componentsJoinedByString:@", "] : @"none",
           usedRule ?: @"nothing (list not used)");
}

NSArray<NSString *> *RGNUnreadChatKeys(NSInteger instagramCount, NSString **summary) {
    @try {
        RGNUnreadSetup();
        NSArray *caches = nil;
        @synchronized ([RGNIntentHandler class]) { caches = gRGNCaches.allObjects; }
        if (!caches.count) { *summary = @"Instagram's inbox cache has not been seen yet"; return nil; }

        // Snapshot the threads of every account's cache once.
        NSMutableArray<NSArray *> *perCache = [NSMutableArray array];
        NSMutableArray *usedCaches = [NSMutableArray array];
        for (id cache in caches) {
            id set = [cache respondsToSelector:@selector(publishedThreadSet)] ? [cache publishedThreadSet] : nil;
            if (![set conformsToProtocol:@protocol(NSFastEnumeration)]) continue;
            NSMutableArray *threads = [NSMutableArray array];
            for (id thread in set) { [threads addObject:thread]; if (threads.count > 5000) break; }
            [perCache addObject:threads];
            [usedCaches addObject:cache];
        }
        if (!perCache.count) { *summary = @"Instagram's inbox list could not be read (its shape changed)"; return nil; }
        for (NSArray *t in perCache) if (t.count) { RGNFlagsFrom(t); break; }   // once per run
        RGNRefreshOwnIds(perCache);

        // Candidates: each account by itself, then all accounts together.
        NSMutableArray<NSArray *> *candidates = [perCache mutableCopy];
        if (perCache.count > 1) {
            NSMutableArray *all = [NSMutableArray array];
            for (NSArray *t in perCache) [all addObjectsFromArray:t];
            [candidates addObject:all];
        }
        NSMutableArray *usual = [NSMutableArray array];
        for (NSArray *t in candidates) [usual addObject:@(RGNUsualFolder(t))];
        // The account the difference is described for: the one with the most unread chats.
        NSUInteger main = 0; NSInteger mainUnread = -1;
        for (NSUInteger c = 0; c < perCache.count; c++) {
            NSInteger n = 0; RGNKeysUnder(perCache[c], 0, [usual[c] integerValue], &n, NULL);
            if (n > mainUnread) { mainUnread = n; main = c; }
        }

        void (^remember)(NSInteger, NSUInteger) = ^(NSInteger rule, NSUInteger c) {
            @synchronized ([RGNIntentHandler class]) {
                gRGNMatchRule = rule;
                gRGNMatchAll = (c >= usedCaches.count);
                gRGNMatchCache = gRGNMatchAll ? nil : usedCaches[c];
            }
        };
        NSString *(^where)(NSUInteger) = ^NSString *(NSUInteger c) { return (c == perCache.count && perCache.count > 1) ? @"all accounts" : @"one account"; };

        // 1. The base rules, as before.
        NSMutableArray *seen = [NSMutableArray array];
        for (NSUInteger c = 0; c < candidates.count; c++) {
            for (NSInteger f = 0; f < RGNUnreadFilterCount; f++) {
                NSInteger unread = 0, keyed = 0;
                NSMutableArray *keys = [RGNKeysUnder(candidates[c], f, [usual[c] integerValue], &unread, &keyed) mutableCopy];
                [seen addObject:[NSString stringWithFormat:@"%ld", (long)unread]];
                if (unread == instagramCount) {
                    *summary = [NSString stringWithFormat:@"%ld unread chat(s) found, equal to Instagram's count (%ld identified; %@, rule %ld)",
                                (long)unread, (long)keyed, where(c), (long)f];
                    if (keys.count > 400) [keys removeObjectsInRange:NSMakeRange(400, keys.count - 400)];
                    remember(f, c);
                    return keys;
                }
            }
        }

        // 2. Rule 0 or 1 without one kind of chat. Used only if every such rule that gives
        //    Instagram's number gives the same chats (otherwise it would be a guess).
        NSMutableArray *matches = [NSMutableArray array];        // @[rule, candidate, keys, keyed]
        NSArray<NSNumber *> *ruleFacets = RGNRuleFacets();
        for (NSUInteger c = 0; c < candidates.count; c++) {
            for (NSNumber *facetNumber in ruleFacets) {
                NSInteger facet = facetNumber.integerValue;
                for (NSInteger base = 0; base < 2; base++) {
                    NSInteger rule = RGNRuleMake(base, facet), unread = 0, keyed = 0;
                    NSArray *keys = RGNKeysUnder(candidates[c], rule, [usual[c] integerValue], &unread, &keyed);
                    if (unread == instagramCount && unread > 0) [matches addObject:@[@(rule), @(c), keys, @(keyed)]];
                }
            }
        }
        NSString *used = nil;
        NSMutableArray *result = nil;
        if (matches.count) {
            NSSet *first = [NSSet setWithArray:matches[0][2]];
            BOOL same = YES;
            for (NSArray *m in matches) if (![[NSSet setWithArray:m[2]] isEqualToSet:first]) { same = NO; break; }
            NSMutableArray *names = [NSMutableArray array];
            for (NSArray *m in matches) { NSString *n = RGNRuleName([m[0] integerValue]); if (![names containsObject:n]) [names addObject:n]; }
            if (same) {
                NSInteger rule = [matches[0][0] integerValue]; NSUInteger c = [matches[0][1] unsignedIntegerValue];
                used = RGNRuleName(rule);
                result = [matches[0][2] mutableCopy];
                if (result.count > 400) [result removeObjectsInRange:NSMakeRange(400, result.count - 400)];
                remember(rule, c);
                *summary = [NSString stringWithFormat:@"%ld unread chat(s) found, equal to Instagram's count (%ld identified; %@, %@%@)",
                            (long)instagramCount, (long)[matches[0][3] integerValue], where(c), used,
                            names.count > 1 ? [NSString stringWithFormat:@"; %lu rules agree", (unsigned long)names.count] : @""];
            } else {
                // v15 tie-break. On the phone (7 Dec 2026) two rules matched and disagreed: without the
                // verified chat, or without the "creator" chat. The verified one is Meta AI, which
                // Instagram's Primary tab DOES show as unread, so the creator chat is the one Instagram
                // leaves out. Prefer the rule that leaves out chats with the flag named in routes.json
                // "badgePreferLeavingOut" (OFF by default since v20: a test showed the guess can be wrong), but only if
                // all its matches agree with each other and none of the chats it leaves out is a group
                // (the user's unread group is shown as unread, so it is counted).
                NSString *prefer = RGNSettingString(@"badgePreferLeavingOut", @"");
                NSString *preferName = prefer.length ? [NSString stringWithFormat:@"flag %@", prefer] : nil;
                NSMutableArray *preferred = [NSMutableArray array];
                for (NSArray *m in matches) {
                    NSInteger facet = RGNRuleFacet([m[0] integerValue]);
                    if (preferName && facet >= kRGNFlagBase && [RGNFacetName(facet) isEqualToString:preferName]) [preferred addObject:m];
                }
                BOOL agree = preferred.count > 0, groupLeftOut = NO;
                NSInteger leftOut = 0;
                if (agree) {
                    NSSet *firstKeys = [NSSet setWithArray:preferred[0][2]];
                    for (NSArray *m in preferred) if (![[NSSet setWithArray:m[2]] isEqualToSet:firstKeys]) { agree = NO; break; }
                    NSInteger rule = [preferred[0][0] integerValue]; NSUInteger c = [preferred[0][1] unsignedIntegerValue];
                    NSInteger facet = RGNRuleFacet(rule), base = RGNRuleBase(rule), usualFolder = [usual[c] integerValue];
                    for (id thread in candidates[c]) {
                        if (!RGNThreadCounts(thread, (RGNUnreadFilter)base) || !RGNThreadHasFacet(thread, facet, usualFolder)) continue;
                        leftOut++;
                        id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
                        if ([meta respondsToSelector:@selector(isGroup)] && [meta isGroup]) groupLeftOut = YES;
                    }
                }
                if (agree && !groupLeftOut && leftOut > 0) {
                    NSInteger rule = [preferred[0][0] integerValue]; NSUInteger c = [preferred[0][1] unsignedIntegerValue];
                    used = RGNRuleName(rule);
                    result = [preferred[0][2] mutableCopy];
                    if (result.count > 400) [result removeObjectsInRange:NSMakeRange(400, result.count - 400)];
                    remember(rule, c);
                    *summary = [NSString stringWithFormat:@"%ld unread chat(s) found, equal to Instagram's count (%ld identified; %@, %@; preferred over %lu other way(s) that disagree; %ld chat(s) left out, none a group)",
                                (long)instagramCount, (long)[preferred[0][3] integerValue], where(c), used,
                                (unsigned long)(names.count - 1), (long)leftOut];
                } else {
                    *summary = [NSString stringWithFormat:@"unread chats found (%@) do not equal Instagram's count %ld; leaving out one kind of chat matches it in %lu ways that disagree (%@)%@: list not used",
                                [seen componentsJoinedByString:@"/"], (long)instagramCount, (unsigned long)names.count, [names componentsJoinedByString:@"; "],
                                !preferred.count ? @"" : (groupLeftOut ? @"; the preferred one would leave out a group, so not used" : @"; the preferred one disagrees with itself")];
                }
            }
        } else {
            *summary = [NSString stringWithFormat:@"unread chats found (%@) do not equal Instagram's count %ld: list not used",
                        [seen componentsJoinedByString:@"/"], (long)instagramCount];
        }
        RGNLogDifference(perCache[main], instagramCount, [usual[main] integerValue], used);
        return result;
    } @catch (NSException *e) {
        *summary = [NSString stringWithFormat:@"reading Instagram's inbox list failed (%@): list not used", e.name];
        return nil;
    }
}

NSInteger RGNUnreadNow(NSArray<NSString *> **keysOut) {
    @try {
        NSInteger rule = -1; BOOL all = NO; id cache = nil;
        @synchronized ([RGNIntentHandler class]) { rule = gRGNMatchRule; all = gRGNMatchAll; cache = gRGNMatchCache; }
        if (rule < 0) return -1;
        NSArray *caches = all ? RGNKnownInboxCaches() : (cache ? @[cache] : nil);
        if (!caches.count) return -1;
        NSMutableArray *threads = [NSMutableArray array];
        for (id one in caches) {
            id set = [one respondsToSelector:@selector(publishedThreadSet)] ? [one publishedThreadSet] : nil;
            if (![set conformsToProtocol:@protocol(NSFastEnumeration)]) return -1;
            for (id thread in set) { if (threads.count >= 5000) break; [threads addObject:thread]; }
        }
        if (!threads.count) return -1;                   // the list is not loaded: says nothing
        NSInteger unread = 0;
        NSArray *keys = RGNKeysUnder(threads, rule, RGNUsualFolder(threads), &unread, NULL);
        if (keysOut) *keysOut = keys;
        return unread;
    } @catch (NSException *e) {
        return -1;
    }
}

#pragma mark - v15: evidence of which chats Instagram's number is made of

// Goal: settle from one log, without guessing, which unread chat Instagram leaves out of its
// number. Three kinds of lines, all without names or message text:
//   "badge: chat <code>: ..."   once per chat and whenever it changes: 1:1 or group, muted,
//                               which of Instagram's properties are set on the chat and on its
//                               newest message, newest message kind / sender / age, and where
//                               your "seen" marker is;
//   "badge: snapshot ..."       Instagram's number and the codes of the unread chats, when either
//                               changes; "settled" once nothing changed for 3 seconds;
//   "badge: PROOF ..."          between two settled snapshots of the same account exactly ONE chat
//                               became read (or unread) and Instagram's number moved by 1 or by 0:
//                               Instagram does / does not count that chat. No inference beyond that.
// A <code> is 5 hex digits of a hash of Instagram's chat id: stable between runs, no name.
// badge_check.txt in the add-on's folder (NOT the log) maps the codes to chat names, so the
// user can open the suspected chat once to produce a PROOF line.

static NSString *RGNChatCode(id thread) {
    id tid = [thread respondsToSelector:@selector(threadId)] ? [thread threadId] : nil;
    NSString *s = RGNIdString(tid);
    return s.length ? [NSString stringWithFormat:@"%05x", RGNKeyHash(s) & 0xFFFFF] : @"?????";
}

// The declared, ivar-backed properties of a class and its Instagram superclasses:
// @[name, ivar name, type char]. Read straight from the ivars: no Instagram code runs.
static NSArray<NSArray *> *RGNIvarProperties(Class cls) {
    static NSMutableDictionary *cache; static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    NSString *key = NSStringFromClass(cls);
    @synchronized (cache) { if (cache[key]) return cache[key]; }
    NSMutableArray *out = [NSMutableArray array];
    for (Class c = cls; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned int n = 0;
        objc_property_t *props = class_copyPropertyList(c, &n);
        for (unsigned int i = 0; i < n; i++) {
            NSString *attrs = @(property_getAttributes(props[i]) ?: "");
            if (attrs.length < 2 || [attrs characterAtIndex:0] != 'T') continue;
            unichar t = [attrs characterAtIndex:1];
            if (t != 'B' && t != 'c' && t != 'q' && t != '@') continue;
            NSRange v = [attrs rangeOfString:@",V"];
            if (v.location == NSNotFound) continue;
            NSString *ivarName = [attrs substringFromIndex:v.location + 2];
            NSRange comma = [ivarName rangeOfString:@","];
            if (comma.location != NSNotFound) ivarName = [ivarName substringToIndex:comma.location];
            Ivar ivar = class_getInstanceVariable(c, ivarName.UTF8String);
            const char *it = ivar ? ivar_getTypeEncoding(ivar) : NULL;
            if (!it || it[0] != (char)t) continue;
            [out addObject:@[@(property_getName(props[i])), ivarName, [NSString stringWithFormat:@"%C", t]]];
        }
        free(props);
    }
    @synchronized (cache) { cache[key] = out; }
    return out;
}

// The properties that are "set" on this object: YES, a non-zero number, a present object
// (an empty string / collection counts as not set). Names only.
static NSSet<NSString *> *RGNSetProperties(id object, NSSet *skip) {
    NSMutableSet *set = [NSMutableSet set];
    if (!object) return set;
    for (NSArray *p in RGNIvarProperties(object_getClass(object))) {
        if ([skip containsObject:p[0]]) continue;
        Ivar ivar = class_getInstanceVariable(object_getClass(object), [p[1] UTF8String]);
        if (!ivar) continue;
        uint8_t *base = (uint8_t *)(__bridge void *)object + ivar_getOffset(ivar);
        unichar t = [p[2] characterAtIndex:0];
        BOOL on = NO;
        if (t == 'B') on = *(BOOL *)base;
        else if (t == 'c') on = *(char *)base != 0;
        else if (t == 'q') on = *(long long *)base != 0;
        else {
            id v = object_getIvar(object, ivar);
            if ([v isKindOfClass:[NSString class]]) on = [v length] > 0;
            else if ([v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSDictionary class]] ||
                     [v isKindOfClass:[NSSet class]] || [v isKindOfClass:[NSOrderedSet class]]) on = [v count] > 0;
            else if ([v isKindOfClass:[NSNumber class]]) on = [v doubleValue] != 0;
            else on = v != nil;
        }
        if (on) [set addObject:p[0]];
    }
    return set;
}

static NSSet *RGNEvidenceSkip(void) {
    static NSSet *skip; static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Identity, ranges and lists that differ for every chat or every message and say nothing.
        skip = [NSSet setWithArray:@[@"threadId", @"viewerId", @"threadIdV2ForInboxPaging", @"metadata", @"threadMessagesRange",
            @"messageIslandRange", @"publishedMessageSet", @"publishedMessagesInCurrentThreadRange",
            @"publishedMessagesInCurrentThreadRangeSet", @"users", @"threadTitle", @"seqId", @"lastSeenMessageIdsForUserIds",
            @"snippetDict", @"relevancyScore", @"capabilities_0", @"capabilities_1", @"participantsCount", @"typingIndicator",
            @"content", @"threadQueueSequenceId", @"groupThreadJid", @"description", @"debugDescription", @"hash", @"superclass"]];
    });
    return skip;
}

static NSString *RGNAgeText(double seconds) {
    // Coarse on purpose: a description is logged again only when the chat really changes.
    if (seconds <= 0) return @"age ?";
    if (seconds < 3600) return @"under 1 h old";
    if (seconds < 86400) return @"1-24 h old";
    if (seconds < 7 * 86400) return @"1-7 days old";
    return @"over 7 days old";
}

// Everything about one chat, as (thread properties set, message properties set, plain text part).
static NSString *RGNDescribeChat(id thread, NSSet *commonThread, NSSet *commonMessage, NSSet **threadPropsOut, NSSet **messagePropsOut) {
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    BOOL group = [meta respondsToSelector:@selector(isGroup)] && [meta isGroup];
    BOOL muted = [meta respondsToSelector:@selector(isMuted)] && [meta isMuted];
    NSMutableSet *tp = [NSMutableSet setWithSet:RGNSetProperties(meta, RGNEvidenceSkip())];
    [tp unionSet:RGNSetProperties(thread, RGNEvidenceSkip())];
    // The newest message: same rule as RGNNewestSender (both ends of the set compared).
    id message = nil, mmeta = nil;
    id set = [thread respondsToSelector:@selector(publishedMessageSet)] ? [thread publishedMessageSet] : nil;
    if ([set respondsToSelector:@selector(count)] && [set respondsToSelector:@selector(objectAtIndexedSubscript:)]) {
        NSUInteger n = [set count];
        if (n && n <= 100000) {
            id first = [set objectAtIndexedSubscript:0], last = [set objectAtIndexedSubscript:n - 1];
            id fm = [first respondsToSelector:@selector(metadata)] ? [first metadata] : nil;
            id lm = [last respondsToSelector:@selector(metadata)] ? [last metadata] : nil;
            double ft = [fm respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([fm serverTimestamp]) : 0;
            double lt = [lm respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([lm serverTimestamp]) : 0;
            message = ft > lt ? first : last; mmeta = ft > lt ? fm : lm;
        }
    }
    NSSet *mp = RGNSetProperties(message, RGNEvidenceSkip());
    if (threadPropsOut) *threadPropsOut = tp;
    if (messagePropsOut) *messagePropsOut = mp;
    NSString *viewer = [thread respondsToSelector:@selector(viewerId)] ? RGNIdString([thread viewerId]) : nil;
    NSString *sender = [mmeta respondsToSelector:@selector(senderPk)] ? RGNIdString([mmeta senderPk]) : nil;
    NSSet *own = nil;
    @synchronized ([RGNIntentHandler class]) { own = gRGNOwnIds; }
    NSString *from = !sender.length ? @"from ?" : ([sender isEqualToString:viewer] ? @"from you" :
                     ([own containsObject:sender] ? @"from another of your accounts" : @"from them"));
    double when = [mmeta respondsToSelector:@selector(serverTimestamp)] ? RGNSeconds([mmeta serverTimestamp]) : 0;
    // Your "seen" marker: Instagram's last-seen message id for your account in this chat.
    NSString *seen = @"seen marker: none";
    id seenMap = nil;
    Ivar sm = meta ? class_getInstanceVariable(object_getClass(meta), "_lastSeenMessageIdsForUserIds") : NULL;
    if (sm) seenMap = object_getIvar(meta, sm);
    if ([seenMap isKindOfClass:[NSDictionary class]] && viewer.length) {
        id mine = seenMap[viewer];
        if (!mine) for (id k in seenMap) if ([RGNIdString(k) isEqualToString:viewer]) { mine = seenMap[k]; break; }
        NSString *mineId = [mine isKindOfClass:[NSDictionary class]] ? RGNIdString(((NSDictionary *)mine)[@"item_id"] ?: ((NSDictionary *)mine)[@"itemId"]) : RGNIdString(mine);
        if (!mineId && mine) mineId = [mine description];
        NSString *mid = [mmeta respondsToSelector:@selector(messageId)] ? RGNIdString([mmeta messageId]) : nil;
        NSString *sid = [mmeta respondsToSelector:@selector(serverId)] ? RGNIdString([mmeta serverId]) : nil;
        if (mineId.length) {
            BOOL onNewest = [mineId isEqualToString:mid ?: @""] || [mineId isEqualToString:sid ?: @""] ||
                            (mid.length && [mineId containsString:mid]) || (sid.length && [mineId containsString:sid]);
            seen = onNewest ? @"seen marker: on the newest message" : @"seen marker: on an older message";
        } else seen = [NSString stringWithFormat:@"seen marker: present but unreadable (%@)", mine ? NSStringFromClass([mine class]) : @"nil"];
        seen = [seen stringByAppendingFormat:@" (%lu people have one)", (unsigned long)[seenMap count]];
    }
    NSMutableSet *tShow = [tp mutableCopy]; [tShow minusSet:commonThread ?: [NSSet set]];
    NSMutableSet *mShow = [mp mutableCopy]; [mShow minusSet:commonMessage ?: [NSSet set]];
    return [NSString stringWithFormat:@"%@%@; newest: %@ %@, %@; %@; chat has: %@; newest message has: %@",
            group ? @"group" : @"1:1", muted ? @", muted" : @"", RGNMessageKindForLog(message), from,
            RGNAgeText(when > 0 ? [NSDate date].timeIntervalSince1970 - when : 0), seen,
            tShow.count ? [[tShow.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] : @"-",
            mShow.count ? [[mShow.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] : @"-"];
}

static NSString *RGNChatNameForFile(id thread) {
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    BOOL group = [meta respondsToSelector:@selector(isGroup)] && [meta isGroup];
    if (!group) {
        id users = [meta respondsToSelector:@selector(users)] ? [meta users] : nil;
        if ([users isKindOfClass:[NSArray class]] && [users count] == 1) {
            id name = [[users firstObject] respondsToSelector:@selector(username)] ? [[users firstObject] username] : nil;
            if ([name isKindOfClass:[NSString class]] && [name length]) return [@"@" stringByAppendingString:name];
        }
    }
    id title = [meta respondsToSelector:@selector(threadTitle)] ? [meta threadTitle] : nil;
    if (![title isKindOfClass:[NSString class]] || ![title length]) title = [thread respondsToSelector:@selector(displayName)] ? [thread displayName] : nil;
    return ([title isKindOfClass:[NSString class]] && [title length]) ? title : @"(no name)";
}

static NSInteger gRGNEvGeneration = 0;
static NSString *gRGNEvLastSnapshot;                 // last logged snapshot signature
static NSMutableDictionary<NSString *, NSString *> *gRGNEvDescribed;   // code -> last logged description
static NSString *gRGNEvSettledViewer;                // last settled snapshot: account, number, unread codes
static NSInteger gRGNEvSettledCount = -1;
static NSSet<NSString *> *gRGNEvSettledCodes;
static NSMutableDictionary<NSString *, NSString *> *gRGNEvVerdicts;    // code -> "counted" / "NOT counted"
static NSString *gRGNEvLastSettledSig;
// A proof waits until the same state (account, number, unread chats) has held for 10 s, so a
// number Instagram writes a moment late cannot produce a wrong verdict.
static NSDictionary *gRGNEvPending;   // code, verdict, viewer, count, codes, at, text
static NSInteger gRGNEvLastCount = -1;
static CFAbsoluteTime gRGNEvLastWriteAt = 0;

static void RGNEvidenceRun(NSInteger instagramCount, BOOL settled) {
    NSArray *caches = RGNKnownInboxCaches();
    if (!caches.count) return;
    // The account Instagram's number belongs to: the one whose unread chats (rule 0) come
    // closest to it; on a tie, the one with more unread chats.
    NSArray *best = nil; NSInteger bestDiff = NSIntegerMax, bestUnread = -1;
    for (id cache in caches) {
        id set = [cache respondsToSelector:@selector(publishedThreadSet)] ? [cache publishedThreadSet] : nil;
        if (![set conformsToProtocol:@protocol(NSFastEnumeration)]) continue;
        NSMutableArray *threads = [NSMutableArray array];
        for (id thread in set) { [threads addObject:thread]; if (threads.count > 5000) break; }
        if (!threads.count) continue;
        NSInteger unread = 0; RGNKeysUnder(threads, 0, RGNUsualFolder(threads), &unread, NULL);
        NSInteger diff = labs(unread - instagramCount);
        if (diff < bestDiff || (diff == bestDiff && unread > bestUnread)) { best = threads; bestDiff = diff; bestUnread = unread; }
    }
    if (!best.count) return;
    NSString *viewer = [best.firstObject respondsToSelector:@selector(viewerId)] ? RGNIdString([best.firstObject viewerId]) : @"?";
    NSInteger usual = RGNUsualFolder(best);
    NSInteger rule = -1;
    @synchronized ([RGNIntentHandler class]) { rule = gRGNMatchRule; }
    NSMutableArray *unreadThreads = [NSMutableArray array];
    NSMutableSet *codes = [NSMutableSet set], *mutedCodes = [NSMutableSet set], *leftOut = [NSMutableSet set];
    for (id thread in best) {
        if (!RGNThreadCounts(thread, RGNUnreadAll)) continue;
        [unreadThreads addObject:thread];
        NSString *code = RGNChatCode(thread);
        if (RGNThreadCounts(thread, RGNUnreadNoRequestsNoMuted)) [codes addObject:code]; else [mutedCodes addObject:code];
        if (rule >= 3 && RGNThreadCounts(thread, (RGNUnreadFilter)RGNRuleBase(rule)) && RGNThreadHasFacet(thread, RGNRuleFacet(rule), usual)) [leftOut addObject:code];
    }
    // Properties set on EVERY chat of the account are not shown per chat (they cannot tell one
    // apart); taken over all chats, not just the unread ones, so a description only changes
    // when that chat itself changes.
    NSMutableSet *commonT = nil, *commonM = nil;
    for (id thread in best) {
        NSSet *tp = nil, *mp = nil;
        (void)RGNDescribeChat(thread, nil, nil, &tp, &mp);
        if (!commonT) { commonT = [tp mutableCopy]; commonM = [mp mutableCopy]; } else { [commonT intersectSet:tp]; [commonM intersectSet:mp]; }
    }
    NSString *acct = viewer.length > 4 ? [viewer substringFromIndex:viewer.length - 4] : viewer;
    @synchronized ([RGNIntentHandler class]) {
        static NSMutableDictionary *commonLogged;
        if (!commonLogged) commonLogged = [NSMutableDictionary dictionary];
        NSString *commonText = [NSString stringWithFormat:@"chat [%@] newest message [%@]",
                                [[commonT.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] ?: @"",
                                [[commonM.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] ?: @""];
        if (![commonLogged[acct] isEqualToString:commonText]) {
            commonLogged[acct] = commonText;
            RGNLog(@"badge: set on every one of the %lu chats of account ...%@ (so not listed per chat): %@", (unsigned long)best.count, acct, commonText);
        }
        if (!gRGNEvDescribed) gRGNEvDescribed = [NSMutableDictionary dictionary];
        if (!gRGNEvVerdicts) gRGNEvVerdicts = [NSMutableDictionary dictionary];
        for (id thread in unreadThreads) {
            NSString *code = RGNChatCode(thread);
            if (![codes containsObject:code]) continue;   // muted / request / archived: not part of the question
            NSString *d = RGNDescribeChat(thread, commonT, commonM, NULL, NULL);
            NSString *k = [NSString stringWithFormat:@"%@/%@", acct, code];
            if (![gRGNEvDescribed[k] isEqualToString:d]) { gRGNEvDescribed[k] = d; RGNLog(@"badge: chat %@ (account ...%@): %@", code, acct, d); }
        }
        NSArray *sorted = [codes.allObjects sortedArrayUsingSelector:@selector(compare:)];
        NSArray *sortedMuted = [mutedCodes.allObjects sortedArrayUsingSelector:@selector(compare:)];
        NSString *sig = [NSString stringWithFormat:@"%@|%ld|%@|%@", acct, (long)instagramCount, [sorted componentsJoinedByString:@","], [sortedMuted componentsJoinedByString:@","]];
        BOOL logIt = settled ? ![sig isEqualToString:gRGNEvLastSettledSig] : ![sig isEqualToString:gRGNEvLastSnapshot];
        gRGNEvLastSnapshot = sig;
        if (settled) gRGNEvLastSettledSig = sig;
        if (logIt) {
            RGNLog(@"badge: snapshot%@ (account ...%@): Instagram %ld; unread %lu: %@; unread but outside rule 0 (muted, request or archived): %@; left out by the rule in use: %@",
                   settled ? @" settled" : @"", acct, (long)instagramCount, (unsigned long)sorted.count,
                   sorted.count ? [sorted componentsJoinedByString:@" "] : @"-", sortedMuted.count ? [sortedMuted componentsJoinedByString:@" "] : @"-",
                   leftOut.count ? [[leftOut.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] : @"-");
        }
        if (!settled) return;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        // A waiting proof: confirmed once the same state has held for 10 s; dropped if anything moved.
        if (gRGNEvPending) {
            BOOL same = [gRGNEvPending[@"viewer"] isEqualToString:viewer] && [gRGNEvPending[@"count"] integerValue] == instagramCount &&
                        [gRGNEvPending[@"codes"] isEqualToSet:codes];
            if (!same) {
                RGNLog(@"badge: no proof: the change to chat %@ did not hold (Instagram's number or the unread chats moved again within 10 s)", gRGNEvPending[@"code"]);
                gRGNEvPending = nil;
            } else if (now - [gRGNEvPending[@"at"] doubleValue] >= 10) {
                NSString *code = gRGNEvPending[@"code"], *verdict = gRGNEvPending[@"verdict"];
                gRGNEvVerdicts[code] = verdict;
                RGNLog(@"%@", gRGNEvPending[@"text"]);
                gRGNEvPending = nil;
            }
        }
        // A new candidate: same account, exactly one chat changed between two settled snapshots.
        if ([gRGNEvSettledViewer isEqualToString:viewer] && gRGNEvSettledCount >= 0 && gRGNEvSettledCodes) {
            NSMutableSet *added = [codes mutableCopy]; [added minusSet:gRGNEvSettledCodes];
            NSMutableSet *removed = [gRGNEvSettledCodes mutableCopy]; [removed minusSet:codes];
            NSInteger delta = instagramCount - gRGNEvSettledCount;
            if (added.count + removed.count == 1) {
                NSString *code = added.anyObject ?: removed.anyObject;
                NSInteger expected = added.count ? 1 : -1;
                NSString *verdict = delta == expected ? @"counted" : (delta == 0 ? @"NOT counted" : nil);
                if (verdict) {
                    NSString *text = [NSString stringWithFormat:@"badge: PROOF: chat %@ became %@ and Instagram's number went %ld -> %ld (and stayed so for 10 s): Instagram's number %@ this chat (%@)",
                                      code, added.count ? @"unread" : @"read", (long)gRGNEvSettledCount, (long)instagramCount,
                                      [verdict isEqualToString:@"counted"] ? @"INCLUDES" : @"does NOT include",
                                      gRGNEvDescribed[[NSString stringWithFormat:@"%@/%@", acct, code]] ?: @"?"];
                    gRGNEvPending = @{@"code": code, @"verdict": verdict, @"viewer": viewer, @"count": @(instagramCount),
                                      @"codes": [codes copy], @"at": @(now), @"text": text};
                } else {
                    RGNLog(@"badge: no proof: chat %@ changed but Instagram's number moved by %ld", code, (long)delta);
                }
            } else if (added.count || removed.count) {
                RGNLog(@"badge: no proof: %lu chats changed at once (number moved by %ld)", (unsigned long)(added.count + removed.count), (long)delta);
            }
        }
        gRGNEvSettledViewer = viewer; gRGNEvSettledCount = instagramCount; gRGNEvSettledCodes = [codes copy];
        // The check: does "unread minus the chats proven NOT counted" give Instagram's number?
        NSInteger notCounted = 0, unknown = 0;
        for (NSString *c in codes) { NSString *v = gRGNEvVerdicts[c]; if ([v isEqualToString:@"NOT counted"]) notCounted++; else if (!v) unknown++; }
        if (notCounted && (NSInteger)codes.count - notCounted == instagramCount)
            RGNLog(@"badge: CHECK: %lu unread minus %ld proven not counted = %ld = Instagram's number", (unsigned long)codes.count, (long)notCounted, (long)instagramCount);
    }
    // badge_check.txt: for the user only (names), never part of the log.
    NSMutableString *f = [NSMutableString string];
    [f appendString:@"RegramNotifier badge check. For you only: the log never has these names.\n\n"];
    [f appendFormat:@"Account ending ...%@. Instagram's number: %ld. Unread chats the add-on sees: %lu (+ %lu muted).\n\n", acct, (long)instagramCount, (unsigned long)codes.count, (unsigned long)mutedCodes.count];
    for (id thread in unreadThreads) {
        NSString *code = RGNChatCode(thread);
        NSString *v = nil;
        @synchronized ([RGNIntentHandler class]) { v = gRGNEvVerdicts[code]; }
        [f appendFormat:@"  %@  %@%@%@%@\n", code, RGNChatNameForFile(thread), [mutedCodes containsObject:code] ? @"  (muted)" : @"",
            [leftOut containsObject:code] ? @"   <-- the add-on thinks Instagram does NOT count this one" : @"",
            v ? [NSString stringWithFormat:@"   [proven: Instagram %@ it]", [v isEqualToString:@"counted"] ? @"counts" : @"does NOT count"] : @""];
    }
    [f appendString:@"\nTo prove it: open the marked chat once (it becomes read), wait 5 seconds, go back to the inbox.\n"
                    @"The log then says \"PROOF: chat <code> ... Instagram's number does NOT include / INCLUDES this chat\".\n"];
    static NSString *lastWritten;
    @synchronized ([RGNIntentHandler class]) { if ([f isEqualToString:lastWritten]) return; lastWritten = [f copy]; }
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [f writeToFile:[[docs stringByAppendingPathComponent:@"RegramNotifier"] stringByAppendingPathComponent:@"badge_check.txt"]
        atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

void RGNUnreadEvidence(NSInteger instagramCount) {
    // Diagnostic only, OFF by default since v20: routes.json "badgeEvidenceLog": true turns it on.
    if (!RGNSettingBool(@"badgeEvidenceLog", NO)) return;
    NSInteger gen;
    @synchronized ([RGNIntentHandler class]) { gen = ++gRGNEvGeneration; gRGNEvLastCount = instagramCount; gRGNEvLastWriteAt = CFAbsoluteTimeGetCurrent(); }
    // Every 5 s while the app runs: a settled look with Instagram's last number, so a chat that
    // becomes read while Instagram writes nothing new still shows up (logged only on change).
    static dispatch_source_t timer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{
            NSInteger count; CFAbsoluteTime at;
            @synchronized ([RGNIntentHandler class]) { count = gRGNEvLastCount; at = gRGNEvLastWriteAt; }
            if (count < 0 || CFAbsoluteTimeGetCurrent() - at < 3) return;   // a write-triggered look is due anyway
            @try { RGNEvidenceRun(count, YES); } @catch (NSException *e) { }
        });
        dispatch_resume(timer);
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @try { RGNEvidenceRun(instagramCount, NO); } @catch (NSException *e) { RGNLog(@"badge: evidence failed (%@)", e.name); }
    });
    // Settled: 3 s later, if Instagram wrote nothing newer meanwhile.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized ([RGNIntentHandler class]) { if (gen != gRGNEvGeneration) return; }
        @try { RGNEvidenceRun(instagramCount, YES); } @catch (NSException *e) { RGNLog(@"badge: evidence failed (%@)", e.name); }
    });
}
