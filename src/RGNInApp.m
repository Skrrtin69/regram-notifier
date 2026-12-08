// RegramNotifier: an in-process source of "new message" events (EXPERIMENTAL).
//
// While Regram is alive, Instagram's own connection delivers new messages into its inbox
// snapshot before, or without, any push. This file watches that snapshot.
//
// Three modes, changed on the phone without reinstalling:
//   OFF   file/folder INAPP_OFF  in Documents/RegramNotifier, or "inAppMessages": "off"
//   LOG   the default ("inAppMessages": "log"): only writes log lines, so its coverage and
//         timing can be compared with the Shortcuts relay
//   POST  file/folder INAPP_POST, or "inAppMessages": "post": also posts the notification
//
// What is read (from Instagram 457's class metadata; routing/inapp_methods.txt and
// routing/inapp_ivars.txt list every name, and tools/patch_ipa.sh checks them):
//   thread:  threadId, viewerId (the receiving account), isUnread, group flag, users, title,
//            and the flags that tell whether Instagram itself would notify (muted, request,
//            archived, restricted, "hide message content in previews")
//   newest message: its id, the sender's id, its time, "sent silently", and its CONTENT:
//            the content object has no accessors, but its instance variables are plain
//            (_text_string, _media, _reshare_attachment, ...), so which kind of message it is,
//            and the text of a text message, can be read. That is exactly what a notification
//            shows. It goes into the notification only: never into the log, never anywhere else.
// So in POST mode Regram's own notification is complete by itself (sender, group, text or
// "Sent a reel"), and the relay's copy, when it comes, replaces it in place (see RGNCore.m).
//
// How a new message is recognised: the newest message of a thread has a different id than
// last time, its sender is not the viewer, and the thread is unread. The first look after
// each start only records the state. Fail-safe like the unread-chat reader: every object
// is checked before each call; anything unexpected ends that scan with one log line.
// Nothing here is on the relay's path: the relay posts exactly as before whether this
// runs, fails or is switched off.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "RGNCore.h"
#import "RGNRouting.h"

@protocol RGNInstagramMessageShapes <NSObject>
@optional
- (id)publishedThreadSet;       // IGDirectCache
- (id)threadId;                 // IGDirectPublishedThread
- (id)viewerId;                 // IGDirectPublishedThread
- (BOOL)isUnread;               // IGDirectPublishedThread
- (id)metadata;                 // IGDirectPublishedThread / IGDirectPublishedMessage
- (id)displayName;              // IGDirectPublishedThread
- (id)publishedMessageSet;      // IGDirectPublishedThread -> IGDirectPublishedMessageSet
- (NSUInteger)count;            // IGDirectPublishedMessageSet
- (id)objectAtIndexedSubscript:(NSUInteger)index;
- (id)content;                  // IGDirectPublishedMessage (opaque)
- (id)messageId;                // IGDirectPublishedMessageMetadata
- (id)serverId;                 // IGDirectPublishedMessageMetadata
- (id)senderPk;                 // IGDirectPublishedMessageMetadata
- (id)serverTimestamp;          // IGDirectPublishedMessageMetadata
- (BOOL)isGroup;                // IGDirectThreadMetadata
- (id)users;                    // IGDirectThreadMetadata
- (id)threadTitle;              // IGDirectThreadMetadata
- (id)username;                 // user objects
- (BOOL)isMuted;                // IGDirectThreadMetadata
- (BOOL)isMessageRequest;       // IGDirectThreadMetadata
- (BOOL)isSpamRequest;          // IGDirectThreadMetadata
- (BOOL)isArchived;             // IGDirectThreadMetadata
- (BOOL)hasRestrictedUser;      // IGDirectThreadMetadata
- (BOOL)notificationPreviewHideMessageContentEnabled;   // IGDirectThreadMetadata
- (NSInteger)folderType;        // IGDirectThreadMetadata (only logged, as a number)
- (id)hiddenChatInfo;           // IGDirectThreadMetadata (only logged, as present / absent)
- (BOOL)isOldMessageRequest;    // IGDirectPublishedThread
- (BOOL)sendSilently;           // IGDirectPublishedMessage
- (BOOL)isHideInThread;         // IGDirectPublishedMessage
@end

NSString *const kRGNInAppKey = @"regramnotifier.inapp";          // userInfo: posted by the app itself
NSString *const kRGNThreadIdKey = @"regramnotifier.threadId";    // userInfo: Instagram's thread id

extern NSArray *RGNKnownInboxCaches(void);                        // RGNUnread.m
extern BOOL RGNRegramIsOnScreen(void);                            // RGNApp.m

typedef NS_ENUM(NSInteger, RGNInAppMode) { RGNInAppOff = 0, RGNInAppLog, RGNInAppPost };

static RGNInAppMode RGNMode(void) {
    if (RGNSwitchFileExists(@"INAPP_OFF")) return RGNInAppOff;
    if (RGNSwitchFileExists(@"INAPP_POST")) return RGNInAppPost;
    NSString *setting = RGNSettingString(@"inAppMessages", @"log").lowercaseString;
    if ([setting isEqualToString:@"off"]) return RGNInAppOff;
    if ([setting isEqualToString:@"post"]) return RGNInAppPost;
    return RGNInAppLog;
}

static NSString *RGNString(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    return nil;
}

static double RGNTime(id value) {
    if ([value isKindOfClass:[NSDate class]]) return [value timeIntervalSince1970];
    if ([value isKindOfClass:[NSNumber class]]) return [value doubleValue];
    return 0;
}

// The newest message of a thread, or nil. The set's order is not assumed: both ends are compared.
static id RGNNewestMessage(id thread) {
    id set = [thread respondsToSelector:@selector(publishedMessageSet)] ? [thread publishedMessageSet] : nil;
    if (![set respondsToSelector:@selector(count)] || ![set respondsToSelector:@selector(objectAtIndexedSubscript:)]) return nil;
    NSUInteger n = [set count];
    if (!n || n > 100000) return nil;
    id first = [set objectAtIndexedSubscript:0], last = [set objectAtIndexedSubscript:n - 1];
    id fm = [first respondsToSelector:@selector(metadata)] ? [first metadata] : nil;
    id lm = [last respondsToSelector:@selector(metadata)] ? [last metadata] : nil;
    double ft = [fm respondsToSelector:@selector(serverTimestamp)] ? RGNTime([fm serverTimestamp]) : 0;
    double lt = [lm respondsToSelector:@selector(serverTimestamp)] ? RGNTime([lm serverTimestamp]) : 0;
    return ft > lt ? first : last;
}

static NSString *RGNChatTitleForThread(id thread, BOOL *isGroup) {
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    BOOL group = [meta respondsToSelector:@selector(isGroup)] && [meta isGroup];
    *isGroup = group;
    if (!group) {
        id users = [meta respondsToSelector:@selector(users)] ? [meta users] : nil;
        if ([users isKindOfClass:[NSArray class]] && [users count] == 1) {
            id user = [users firstObject];
            id name = [user respondsToSelector:@selector(username)] ? [user username] : nil;
            if ([name isKindOfClass:[NSString class]] && [name length]) return name;
        }
        return nil;
    }
    id title = [meta respondsToSelector:@selector(threadTitle)] ? [meta threadTitle] : nil;
    if (![title isKindOfClass:[NSString class]] || ![title length])
        title = [thread respondsToSelector:@selector(displayName)] ? [thread displayName] : nil;
    return [title isKindOfClass:[NSString class]] && [title length] ? title : nil;
}

#pragma mark - What Instagram itself would do with this message

// An object-typed instance variable, or nil if the class has no such variable (any more).
static id RGNIvarObject(id object, const char *name) {
    if (!object) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type || type[0] != '@') return nil;
    return object_getIvar(object, ivar);
}

static BOOL RGNIvarBool(id object, const char *name) {
    if (!object) return NO;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type || type[0] != 'B') return NO;
    return *(BOOL *)((uint8_t *)(__bridge void *)object + ivar_getOffset(ivar));
}

// Why Instagram would stay silent about this message, or nil if it would notify. The stock
// app sends no notification in these cases, so Regram must not invent one.
static NSString *RGNSilencedReason(id thread, id message) {
    id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
    if ([meta respondsToSelector:@selector(isMuted)] && [meta isMuted]) return @"the chat is muted";
    if ([meta respondsToSelector:@selector(isMessageRequest)] && [meta isMessageRequest]) return @"it is a message request";
    if ([meta respondsToSelector:@selector(isSpamRequest)] && [meta isSpamRequest]) return @"it is a hidden (spam) request";
    if ([meta respondsToSelector:@selector(isArchived)] && [meta isArchived]) return @"the chat is archived";
    if ([meta respondsToSelector:@selector(hasRestrictedUser)] && [meta hasRestrictedUser]) return @"the sender is restricted";
    if ([thread respondsToSelector:@selector(isOldMessageRequest)] && [thread isOldMessageRequest]) return @"it is an old message request";
    if ([message respondsToSelector:@selector(sendSilently)] && [message sendSilently]) return @"it was sent silently";
    if ([message respondsToSelector:@selector(isHideInThread)] && [message isHideInThread]) return @"it is hidden in the chat";
    id content = [message respondsToSelector:@selector(content)] ? [message content] : nil;
    if (RGNIvarBool(content, "_text_sendSilently")) return @"it was sent silently";
    // "X named the group", "X left": an announcement, not a message.
    if (RGNIvarObject(content, "_threadActivity")) return @"it is a group announcement, not a message";
    return nil;
}

// The line a notification would show for this message, and (kind) a word for the log.
// The text itself is returned only for the notification; kind never contains any of it.
static NSString *RGNLineForMessage(id message, BOOL hideContent, NSString **kind) {
    id content = [message respondsToSelector:@selector(content)] ? [message content] : nil;
    *kind = @"unknown";
    if (!content) return @"New message";
    id text = RGNIvarObject(content, "_text_string");
    if ([text isKindOfClass:[NSString class]] && [text length]) {
        *kind = @"text";
        if (hideContent) return @"Sent a message";
        return [text length] > 1000 ? [text substringToIndex:1000] : text;
    }
    if (RGNIvarObject(content, "_link_linkContext")) {
        *kind = @"link";
        id comment = RGNIvarObject(content, "_link_commentText");
        if (!hideContent && [comment isKindOfClass:[NSString class]] && [comment length]) return [comment length] > 1000 ? [comment substringToIndex:1000] : comment;
        return @"Sent a link";
    }
    id media = RGNIvarObject(content, "_media");
    if (media) {
        id permanent = RGNIvarObject(media, "_permanentMedia_permanentMedia");
        if (permanent) {
            if (RGNIvarObject(permanent, "_photo_photo")) { *kind = @"photo"; return @"Sent a photo"; }
            if (RGNIvarObject(permanent, "_video_video") || RGNIvarObject(permanent, "_videoMemo_memoVideo")) { *kind = @"video"; return @"Sent a video"; }
            if (RGNIvarObject(permanent, "_audio_audio")) { *kind = @"voice message"; return @"Sent a voice message"; }
            if (RGNIvarObject(permanent, "_file_file")) { *kind = @"file"; return @"Sent a file"; }
            *kind = @"media"; return @"Sent an attachment";
        }
        id visual = RGNIvarObject(media, "_visualMedia");
        if (visual) {
            id inner = RGNIvarObject(visual, "_media");
            if (RGNIvarObject(inner, "_video_video")) { *kind = @"disappearing video"; return @"Sent a video"; }
            *kind = @"disappearing photo"; return @"Sent a photo";
        }
        if (RGNIvarObject(media, "_mediaPile")) { *kind = @"several photos or videos"; return @"Sent photos"; }
        if (RGNIvarObject(media, "_thirdPartyAnimatedMedia_gif")) { *kind = @"GIF"; return @"Sent a GIF"; }
        if (RGNIvarObject(media, "_sticker")) { *kind = @"sticker"; return @"Sent a sticker"; }
        *kind = @"media"; return @"Sent an attachment";
    }
    id share = RGNIvarObject(content, "_reshare_attachment");
    if (share) {
        if (RGNIvarObject(share, "_sundial_sundialFeedItem") || RGNIvarObject(share, "_sundial_sundialAdItem")) { *kind = @"reel"; return @"Sent a reel"; }
        if (RGNIvarObject(share, "_post_media")) { *kind = @"post"; return @"Sent a post"; }
        if (RGNIvarObject(share, "_story_story")) { *kind = @"story"; return @"Shared a story"; }
        if (RGNIvarObject(share, "_location_location")) { *kind = @"location"; return @"Shared a location"; }
        if (RGNIvarObject(share, "_statusReply")) { *kind = @"note reply"; return @"Replied to a note"; }
        *kind = @"share"; return @"Sent an attachment";
    }
    if (RGNIvarObject(content, "_pollMessage")) { *kind = @"poll"; return @"Created a poll"; }
    if (RGNIvarObject(content, "_xma") || RGNIvarObject(content, "_bloksXMA") || RGNIvarObject(content, "_progressiveImage")) { *kind = @"attachment"; return @"Sent an attachment"; }
    if (RGNIvarObject(content, "_expiredPlaceholder_title") || RGNIvarObject(content, "_messageTypeNotLocallyAvailable_placeholderTitle")) { *kind = @"placeholder"; return @"Sent a message"; }
    return @"New message";
}

NSString *RGNMessageKindForLog(id message) {
    if (!message) return @"none";
    NSString *kind = @"unknown";
    @try { (void)RGNLineForMessage(message, YES, &kind); } @catch (NSException *e) { kind = @"unreadable"; }
    return kind ?: @"unknown";
}

// The username of the group member with this id, or nil. How a user object names its id is
// not fixed in the metadata, so a few names are tried, each only if it returns an object.
static NSString *RGNUsernameForPk(id meta, NSString *pk) {
    id users = [meta respondsToSelector:@selector(users)] ? [meta users] : nil;
    if (![users isKindOfClass:[NSArray class]] || !pk.length) return nil;
    NSInteger looked = 0;
    for (id user in users) {
        if (++looked > 300) break;
        for (NSString *name in @[@"pk", @"instagramUserID", @"userPk", @"userID"]) {
            SEL sel = NSSelectorFromString(name);
            if (![user respondsToSelector:sel]) continue;
            NSMethodSignature *sig = [user methodSignatureForSelector:sel];
            if (!sig || sig.numberOfArguments != 2 || sig.methodReturnType[0] != '@') continue;
            id value = ((id (*)(id, SEL))objc_msgSend)(user, sel);
            NSString *theirs = [value isKindOfClass:[NSString class]] ? value : ([value isKindOfClass:[NSNumber class]] ? [value stringValue] : nil);
            if (![theirs isEqualToString:pk]) continue;
            id username = [user respondsToSelector:@selector(username)] ? [user username] : nil;
            return ([username isKindOfClass:[NSString class]] && [username length]) ? username : nil;
        }
    }
    return nil;
}

// After a while, look whether the relay showed the same event, and log the difference.
static void RGNCompareWithRelay(NSString *chatTitle, BOOL isGroup, NSDate *detected, NSString *tag) {
    if (!chatTitle || isGroup) { RGNLog(@"inapp: %@: no relay comparison (%@)", tag, isGroup ? @"group chat" : @"sender not identified"); return; }
    NSString *thread = RGNThreadForTitle(chatTitle);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [RGNNotificationCenter() getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
            NSNumber *best = nil;
            for (UNNotification *n in delivered) {
                if (!RGNIsOurs(n) || n.request.content.userInfo[kRGNInAppKey]) continue;
                if (![n.request.content.threadIdentifier isEqualToString:thread]) continue;
                double delta = [n.date timeIntervalSinceDate:detected];
                if (fabs(delta) > 90) continue;
                if (!best || fabs(delta) < fabs(best.doubleValue)) best = @(delta);
            }
            if (best) RGNLog(@"inapp: %@: the relay's notification came %.1f s %@ this detection", tag, fabs(best.doubleValue), best.doubleValue >= 0 ? @"AFTER" : @"BEFORE");
            else RGNLog(@"inapp: %@: no relay notification for this chat within 25 s (not relayed, already cleared, or Regram was on screen)", tag);
        }];
    });
}

// line = what the notification says (the message text or "Sent a reel"); groupSender = the
// sending member's username in a group, when it could be resolved.
static void RGNPostInApp(NSString *chatTitle, BOOL isGroup, NSString *threadId, NSString *viewer, NSString *tag,
                         NSString *line, NSString *groupSender) {
    if (!chatTitle) { RGNLog(@"inapp: %@: not posted (chat could not be named)", tag); return; }
    // A group has its own stack, named after the group: never the stack of a person.
    NSString *thread = isGroup ? RGNGroupThread(chatTitle) : RGNThreadForTitle(chatTitle);
    UNUserNotificationCenter *center = RGNNotificationCenter();
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        // The relay got there first: its copy has the real text, so nothing is added.
        for (UNNotification *n in delivered) {
            if (!RGNIsOurs(n) || n.request.content.userInfo[kRGNInAppKey]) continue;
            NSTimeInterval age = -[n.date timeIntervalSinceNow];
            if ([n.request.content.threadIdentifier isEqualToString:thread] && age < 90) {
                RGNLog(@"inapp: %@: not posted, the relay already showed this chat %.0f s ago", tag, age);
                return;
            }
            // A group's relay names the group only as Instagram labels it ("Group chat" when it
            // has no name), so the stacks need not be equal: a relayed group message of the last
            // 15 seconds that is not tied to a thread yet is taken to be this event.
            NSDictionary *theirs = n.request.content.userInfo;
            if (isGroup && theirs[RGN_GROUP_KEY] && !theirs[kRGNThreadIdKey] && age < 15) {
                RGNLog(@"inapp: %@: not posted, the relay already showed a group message %.0f s ago", tag, age);
                return;
            }
        }
        UNMutableNotificationContent *content = [UNMutableNotificationContent new];
        // Laid out as Instagram's own notification: sender / (group) / text.
        if (isGroup && groupSender.length) { content.title = groupSender; content.subtitle = chatTitle; }
        else content.title = chatTitle;
        content.body = line.length ? line : @"New message";
        content.sound = [UNNotificationSound defaultSound];
        content.threadIdentifier = thread;
        NSMutableDictionary *info = [@{kRGNUserInfo: @1, kRGNInAppKey: @1} mutableCopy];
        if (threadId) info[kRGNThreadIdKey] = threadId;
        if (viewer) info[@"regramnotifier.account"] = viewer;
        NSString *sender = RGNSenderFromTitle(chatTitle);
        if (sender && !isGroup) info[kRGNSenderKey] = sender;
        if (isGroup) info[RGN_GROUP_KEY] = chatTitle;
        content.userInfo = info;
        NSString *ident = [kRGNIdPrefix stringByAppendingString:[NSUUID UUID].UUIDString];
        [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:ident content:content trigger:nil]
                 withCompletionHandler:^(NSError *error) {
            RGNLog(@"inapp: %@: posted by Regram itself%@", tag, error ? [NSString stringWithFormat:@" FAILED %@ %ld", error.domain, (long)error.code] : @"");
        }];
    }];
}

#pragma mark - Photo previews (v16)

// The Shortcuts trigger hands over text only, so a relayed "Sent a photo" has no picture. While
// Regram runs, though, this file sees the message itself, and a DM photo's object carries the
// address of its picture on Instagram's image servers. So: download it (a plain GET of that
// image, nothing else is asked of Instagram), and put it on this chat's notification. Whichever
// comes first, the relay's notification or this detection, they are paired for up to 90 s and
// the notification is replaced in place, quietly, with the same content plus the picture.
// Only photos and video covers of normal (permanent) messages: view-once and disappearing media
// are never fetched. "photoPreviews": false in routes.json switches it off. The log gets the
// size of the picture only, never the address.

@protocol RGNInstagramPhotoShapes <NSObject>
@optional
- (id)imageURLForWidth:(double)width;     // IGPhoto
- (id)url;                                // IGImageURL
@end

// An object returned by a no-argument method that returns an object, or nil.
static id RGNCallObject(id object, SEL sel) {
    if (!object || ![object respondsToSelector:sel]) return nil;
    Method m = class_getInstanceMethod(object_getClass(object), sel);
    const char *types = m ? method_getTypeEncoding(m) : NULL;
    if (!types || types[0] != '@' || method_getNumberOfArguments(m) != 2) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
}

// The cover picture (an IGPhoto) of a shared post, reel or story (IGMedia and friends), or nil.
static id RGNCoverOfMedia(id media) {
    if (!media) return nil;
    id photo = RGNCallObject(media, @selector(photo));
    if (photo) return photo;
    id inner = RGNCallObject(media, NSSelectorFromString(@"media"));     // a story item wraps its IGMedia
    return inner && inner != media ? RGNCallObject(inner, @selector(photo)) : nil;
}

// The IGPhoto of a message that should get a picture, or nil.
static id RGNPhotoObjectForMessage(id message) {
    id content = [message respondsToSelector:@selector(content)] ? [message content] : nil;
    id media = RGNIvarObject(content, "_media");
    id permanent = RGNIvarObject(media, "_permanentMedia_permanentMedia");
    if (permanent) {
        id photo = RGNIvarObject(permanent, "_photo_photo");
        if (!photo) photo = RGNIvarObject(permanent, "_video_overlayPhoto");
        if (!photo) photo = RGNIvarObject(permanent, "_videoMemo_videoMemoPhoto");
        return photo;
    }
    if (media) return nil;                              // view-once / disappearing / stickers: never
    // v17: a shared post, reel or story shows its cover, as Instagram's own notification does.
    id share = RGNIvarObject(content, "_reshare_attachment");
    if (!share) return nil;
    id cover = RGNCoverOfMedia(RGNIvarObject(share, "_post_media"));
    if (!cover) cover = RGNCoverOfMedia(RGNIvarObject(share, "_sundial_sundialFeedItem"));
    if (!cover) cover = RGNCoverOfMedia(RGNIvarObject(share, "_story_story"));
    return cover;
}

static NSURL *RGNPhotoURL(id photo) {
    if (![photo respondsToSelector:@selector(imageURLForWidth:)]) return nil;
    Method m = class_getInstanceMethod(object_getClass(photo), @selector(imageURLForWidth:));
    const char *types = m ? method_getTypeEncoding(m) : NULL;
    if (!types || types[0] != '@') return nil;
    id value = ((id (*)(id, SEL, double))objc_msgSend)(photo, @selector(imageURLForWidth:), 720.0);
    if ([value isKindOfClass:[NSURL class]]) return value;
    id url = RGNIvarObject(value, "_url");
    if ([url isKindOfClass:[NSURL class]]) return url;
    if ([value respondsToSelector:@selector(url)]) {
        id u = [value url];
        if ([u isKindOfClass:[NSURL class]]) return u;
    }
    return nil;
}

// thread identifier of the notification stack -> {file, time}
static NSMutableDictionary<NSString *, NSDictionary *> *gRGNPhotos;

static NSString *RGNPhotoFolder(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [caches stringByAppendingPathComponent:@"RegramNotifier-photos"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// Looks for this stack's recent notification without a picture and replaces it with one.
// The picture is kept for 90 s and every look puts it back where it is missing: the relay's
// copy, when it arrives after Regram's own notification, replaces that notification in place
// WITHOUT the picture (seen in v16's first test: attached at +0.2 s, replaced by the relay at
// +3.2 s). attempt >= 0: the event's own chain of looks (2..40 s apart, then cleanup);
// attempt < 0: a single extra look (a relay just arrived), no chain, no cleanup.
static void RGNPhotoTryAttach(NSString *thread, NSString *tag, NSInteger attempt) {
    NSDictionary *entry = nil;
    @synchronized ([RGNIntentHandler class]) { entry = gRGNPhotos[thread]; }
    if (!entry) return;
    static const double waits[] = {2, 4, 6, 10, 15, 25, 30};
    static const NSInteger kLooks = sizeof(waits) / sizeof(waits[0]);
    BOOL expired = -[entry[@"time"] timeIntervalSinceNow] > 90;
    if (expired || attempt >= kLooks) {
        if (attempt < 0) return;
        BOOL attached = NO;
        @synchronized ([RGNIntentHandler class]) {
            if (gRGNPhotos[thread] == entry) [gRGNPhotos removeObjectForKey:thread];
            attached = [entry[@"attached"] boolValue];
        }
        [[NSFileManager defaultManager] removeItemAtPath:entry[@"file"] error:nil];
        if (!attached) RGNLog(@"photo: %@: no notification for this chat within 90 s, picture dropped", tag);
        return;
    }
    void (^next)(void) = ^{
        if (attempt < 0) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waits[attempt] * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ RGNPhotoTryAttach(thread, tag, attempt + 1); });
    };
    UNUserNotificationCenter *center = RGNNotificationCenter();
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        UNNotification *best = nil;
        NSString *attachedTo = nil;
        @synchronized ([RGNIntentHandler class]) { attachedTo = entry[@"id"]; }
        for (UNNotification *n in delivered) {
            // A profile picture (v17) may already be there: the message's own picture replaces it.
            NSArray *atts = n.request.content.attachments;
            if (!RGNIsOurs(n) || (atts.count && ![[atts.firstObject identifier] isEqualToString:@"avatar"])) continue;
            if (![n.request.content.threadIdentifier isEqualToString:thread]) continue;
            if (attachedTo) {
                // Once placed, the picture belongs to that notification only (the relay replaces
                // it under the same identifier); a later message of the chat never gets it.
                if ([n.request.identifier isEqualToString:attachedTo]) best = n;
                continue;
            }
            // First placement: a notification shown around the time Regram saw the message.
            NSTimeInterval delta = [n.date timeIntervalSinceDate:entry[@"time"]];
            if (delta < -20 || delta > 30) continue;
            if (!best || [n.date compare:best.date] == NSOrderedDescending) best = n;
        }
        next();                                              // keep looking: the relay may still replace it
        if (!best) return;
        BOOL again = NO;
        @synchronized ([RGNIntentHandler class]) {
            if (gRGNPhotos[thread] != entry) return;        // a newer picture for this chat took over
            again = [entry[@"attached"] boolValue];
            ((NSMutableDictionary *)entry)[@"attached"] = @YES;
            ((NSMutableDictionary *)entry)[@"id"] = best.request.identifier;
        }
        // The attachment moves the file into the notification store, so hand it a copy.
        NSString *copy = [entry[@"file"] stringByAppendingFormat:@".%@.jpg", [[NSUUID UUID].UUIDString substringToIndex:8]];
        if (![[NSFileManager defaultManager] copyItemAtPath:entry[@"file"] toPath:copy error:nil]) return;
        NSString *label = again ? [tag stringByAppendingString:@" (again: the notification had been replaced)"] : tag;
        NSError *attErr = nil;
        UNNotificationAttachment *att = [UNNotificationAttachment attachmentWithIdentifier:@"photo"
            URL:[NSURL fileURLWithPath:copy] options:@{UNNotificationAttachmentOptionsTypeHintKey: @"public.jpeg"} error:&attErr];
        if (!att) { RGNLog(@"photo: %@: the picture could not be attached (%@ %ld)", label, attErr.domain, (long)attErr.code); return; }
        UNMutableNotificationContent *content = [best.request.content mutableCopy];
        content.attachments = @[att];
        content.sound = nil;                                 // it already alerted once
        if (@available(iOS 15.0, *)) content.interruptionLevel = UNNotificationInterruptionLevelPassive;
        [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:best.request.identifier content:content trigger:nil]
                 withCompletionHandler:^(NSError *error) {
            RGNLog(@"photo: %@: picture put on the %@ notification%@", label,
                   best.request.content.userInfo[kRGNInAppKey] ? @"in-app" : @"relayed",
                   error ? [NSString stringWithFormat:@" FAILED %@ %ld", error.domain, (long)error.code] : @"");
        }];
    }];
}

// Called for each detected new message that Instagram would notify about.
static void RGNPhotoForEvent(id message, NSString *chatTitle, BOOL isGroup, BOOL hideContent, NSString *tag) {
    if (hideContent || !chatTitle || !RGNSettingBool(@"photoPreviews", YES)) return;
    id photo = RGNPhotoObjectForMessage(message);
    if (!photo) return;
    NSURL *url = RGNPhotoURL(photo);
    NSString *scheme = url.scheme.lowercaseString;
    if (!url || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) {
        RGNLog(@"photo: %@: the message has a picture but its address could not be read", tag);
        return;
    }
    NSString *thread = isGroup ? RGNGroupThread(chatTitle) : RGNThreadForTitle(chatTitle);
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:20];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        UIImage *image = data.length ? [UIImage imageWithData:data] : nil;
        if (!image) { RGNLog(@"photo: %@: download failed (HTTP %ld%@)", tag, (long)status, error ? [NSString stringWithFormat:@", %@ %ld", error.domain, (long)error.code] : @""); return; }
        // Re-encoded as JPEG, at most 1080 px on the long side: notifications show any size,
        // and this way a WebP or HEIC original is never a problem.
        CGSize size = image.size; CGFloat longSide = MAX(size.width, size.height), scale = longSide > 1080 ? 1080 / longSide : 1;
        if (scale < 1) {
            CGSize target = CGSizeMake(floor(size.width * scale), floor(size.height * scale));
            UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat]; fmt.scale = 1;
            image = [[[UIGraphicsImageRenderer alloc] initWithSize:target format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [image drawInRect:CGRectMake(0, 0, target.width, target.height)];
            }];
        }
        NSData *jpeg = UIImageJPEGRepresentation(image, 0.85);
        NSString *file = [RGNPhotoFolder() stringByAppendingPathComponent:[[NSUUID UUID].UUIDString stringByAppendingString:@".jpg"]];
        if (![jpeg writeToFile:file atomically:YES]) { RGNLog(@"photo: %@: could not save the picture", tag); return; }
        NSDictionary *old = nil;
        @synchronized ([RGNIntentHandler class]) {
            if (!gRGNPhotos) gRGNPhotos = [NSMutableDictionary dictionary];
            old = gRGNPhotos[thread];
            gRGNPhotos[thread] = [@{@"file": file, @"time": [NSDate date]} mutableCopy];
        }
        if (old) [[NSFileManager defaultManager] removeItemAtPath:old[@"file"] error:nil];
        RGNLog(@"photo: %@: picture downloaded (%lu KB), looking for its notification", tag, (unsigned long)(jpeg.length / 1024));
        RGNPhotoTryAttach(thread, tag, 0);
    }] resume];
}

#pragma mark - Profile pictures on everything else (v17)

// For relayed notifications that name a person but have no picture of their own (a text DM,
// "x liked your post", "x started following you" ...): that person's profile picture, if
// Regram knows them. Known = a member of one of the chats in Regram's inbox (the people one
// actually talks to); no lookup is ever sent to Instagram for this. Only while Regram runs.
// "avatarPreviews": false switches it off.

// username (lowercase) -> user object, rebuilt from the inbox at most every 2 minutes.
static NSDictionary<NSString *, id> *RGNKnownUsers(void) {
    static NSDictionary *cached; static CFAbsoluteTime built = 0;
    @synchronized ([RGNIntentHandler class]) {
        if (cached && CFAbsoluteTimeGetCurrent() - built < 120) return cached;
    }
    NSMutableDictionary *users = [NSMutableDictionary dictionary];
    @try {
        for (id cache in RGNKnownInboxCaches()) {
            id set = [cache respondsToSelector:@selector(publishedThreadSet)] ? [cache publishedThreadSet] : nil;
            if (![set conformsToProtocol:@protocol(NSFastEnumeration)]) continue;
            NSInteger n = 0;
            for (id thread in set) {
                if (++n > 3000) break;
                id meta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
                id list = [meta respondsToSelector:@selector(users)] ? [meta users] : nil;
                if (![list isKindOfClass:[NSArray class]]) continue;
                for (id user in list) {
                    id name = [user respondsToSelector:@selector(username)] ? [user username] : nil;
                    if ([name isKindOfClass:[NSString class]] && [name length] && users.count < 5000) users[[name lowercaseString]] = user;
                }
            }
        }
    } @catch (NSException *e) { RGNLog(@"avatar: reading the inbox's people failed (%@)", e.name); }
    @synchronized ([RGNIntentHandler class]) { cached = users; built = CFAbsoluteTimeGetCurrent(); }
    return users;
}

// The person a notification is about: the title for a DM ("alice_01" / group sender), else the
// first word of the text when it has a username's shape ("carol.x started following you.",
// "[my_second] carol.x ..."). Only that first word is looked at; nothing is logged.
static NSString *RGNPersonOfNotification(UNNotificationContent *c) {
    NSString *fromTitle = RGNSenderFromTitle(c.title);
    if (fromTitle) return fromTitle;
    NSString *body = c.body ?: @"";
    if ([body hasPrefix:@"["]) {
        NSRange close = [body rangeOfString:@"] "];
        if (close.location != NSNotFound && close.location < 40) body = [body substringFromIndex:NSMaxRange(close)];
    }
    NSRange end = [body rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" ,:"]];
    NSString *first = end.location == NSNotFound ? body : [body substringToIndex:end.location];
    return RGNSenderFromTitle(first);
}

// Downloads (or reuses, for 6 hours) a person's profile picture; done(file or nil) on any queue.
static void RGNAvatarFile(NSString *username, id user, void (^done)(NSString *file)) {
    NSString *file = [RGNPhotoFolder() stringByAppendingPathComponent:[NSString stringWithFormat:@"avatar-%08x.jpg", RGNKeyHash(username.lowercaseString)]];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:file error:nil];
    if (attrs && -[attrs.fileModificationDate timeIntervalSinceNow] < 6 * 3600) { done(file); return; }
    id value = RGNCallObject(user, NSSelectorFromString(@"derivedProfilePicURL"));
    if (!value) value = RGNCallObject(user, NSSelectorFromString(@"profilePicURL"));
    NSURL *url = [value isKindOfClass:[NSURL class]] ? value : RGNIvarObject(value, "_url");
    if (![url isKindOfClass:[NSURL class]] && [value respondsToSelector:@selector(url)]) url = [value url];
    if (![url isKindOfClass:[NSURL class]] || ![url.scheme.lowercaseString hasPrefix:@"http"]) { done(nil); return; }
    [[[NSURLSession sharedSession] dataTaskWithRequest:[NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:15]
                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        UIImage *image = data.length ? [UIImage imageWithData:data] : nil;
        NSData *jpeg = image ? UIImageJPEGRepresentation(image, 0.9) : nil;
        done(jpeg && [jpeg writeToFile:file atomically:YES] ? file : nil);
    }] resume];
}

// Puts profile pictures on our recent notifications that have none. Run shortly after a relay.
static void RGNAvatarPass(void) {
    if (!RGNSettingBool(@"avatarPreviews", YES)) return;
    UNUserNotificationCenter *center = RGNNotificationCenter();
    [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
        NSDictionary<NSString *, id> *known = nil;
        for (UNNotification *n in delivered) {
            UNNotificationContent *c = n.request.content;
            if (!RGNIsOurs(n) || c.attachments.count || -[n.date timeIntervalSinceNow] > 30) continue;
            if (c.userInfo[@"regramnotifier.avatarTried"]) continue;
            BOOL photoWaiting = NO;
            @synchronized ([RGNIntentHandler class]) { photoWaiting = gRGNPhotos[c.threadIdentifier] != nil; }
            if (photoWaiting) continue;                       // the message's own picture comes first
            NSString *person = RGNPersonOfNotification(c);
            if (!person) continue;
            if (!known) known = RGNKnownUsers();
            id user = known[person.lowercaseString];
            if (!user) { RGNLog(@"avatar: the person of a notification is not in Regram's chats, no picture"); continue; }
            NSString *ident = n.request.identifier;
            RGNAvatarFile(person, user, ^(NSString *file) {
                if (!file) { RGNLog(@"avatar: profile picture could not be loaded"); return; }
                NSString *copy = [file stringByAppendingFormat:@".%@.jpg", [[NSUUID UUID].UUIDString substringToIndex:8]];
                if (![[NSFileManager defaultManager] copyItemAtPath:file toPath:copy error:nil]) return;
                UNNotificationAttachment *att = [UNNotificationAttachment attachmentWithIdentifier:@"avatar" URL:[NSURL fileURLWithPath:copy]
                    options:@{UNNotificationAttachmentOptionsTypeHintKey: @"public.jpeg"} error:nil];
                if (!att) { RGNLog(@"avatar: the picture could not be attached"); return; }
                // Look again right before replacing: it may have been replaced or answered meanwhile.
                [center getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *now) {
                    for (UNNotification *m in now) {
                        if (![m.request.identifier isEqualToString:ident] || m.request.content.attachments.count) continue;
                        UNMutableNotificationContent *mc = [m.request.content mutableCopy];
                        mc.attachments = @[att];
                        mc.sound = nil;
                        if (@available(iOS 15.0, *)) mc.interruptionLevel = UNNotificationInterruptionLevelPassive;
                        NSMutableDictionary *info = [mc.userInfo mutableCopy]; info[@"regramnotifier.avatarTried"] = @1; mc.userInfo = info;
                        [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:ident content:mc trigger:nil]
                                 withCompletionHandler:^(NSError *error) {
                            RGNLog(@"avatar: profile picture put on a %@ notification%@", RGNSenderFromTitle(mc.title) ? @"message" : @"activity",
                                   error ? [NSString stringWithFormat:@" FAILED %@ %ld", error.domain, (long)error.code] : @"");
                        }];
                    }
                }];
            });
        }
    }];
}

// RGNApp.m: the extension just relayed something while Regram runs: try the waiting pictures now.
void RGNPhotoRelayArrived(void) {
    for (NSNumber *delay in @[@1.5, @4.0])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @try { RGNAvatarPass(); } @catch (NSException *e) { RGNLog(@"avatar: failed (%@)", e.name); }
        });
    NSArray<NSString *> *threads = nil;
    @synchronized ([RGNIntentHandler class]) { threads = gRGNPhotos.allKeys; }
    // The extension says so just BEFORE it hands its copy to iOS: look shortly after, twice.
    for (NSString *thread in threads)
        for (NSNumber *delay in @[@0.8, @2.5])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                RGNPhotoTryAttach(thread, @"after a relay", -1);   // single looks; the event's own chain continues
            });
}

// Counters for the status line: do Instagram's inbox signals arrive at all while Regram is
// in the background? (With Regram's "Stay Connected" off they may not; this is how we find out.)
static NSInteger gRGNSignals = 0, gRGNSignalsOffScreen = 0, gRGNDetected = 0;

// At most every ten minutes, and only when something triggered a look: what state the app is
// in and what has been seen since the last such line.
static void RGNStatusLine(NSString *reason) {
    static CFAbsoluteTime last = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSInteger signals = 0, offScreen = 0, detected = 0;
    @synchronized ([RGNIntentHandler class]) {
        if (last > 0 && now - last < 600) return;
        last = now;
        signals = gRGNSignals; offScreen = gRGNSignalsOffScreen; detected = gRGNDetected;
        gRGNSignals = gRGNSignalsOffScreen = gRGNDetected = 0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIApplication *app = [UIApplication sharedApplication];
        UIApplicationState st = app.applicationState;
        NSTimeInterval remaining = app.backgroundTimeRemaining;
        RGNLog(@"inapp: status: Regram is %@ (background time left: %@); since the last status line: %ld inbox signal(s), %ld of them while not on screen, %ld new message(s) detected; latest signal: %@",
               st == UIApplicationStateActive ? @"on screen" : (st == UIApplicationStateBackground ? @"in the background" : @"inactive"),
               remaining > 1e6 ? @"unlimited" : [NSString stringWithFormat:@"%.0f s", remaining],
               (long)signals, (long)offScreen, (long)detected, reason);
    });
}

static BOOL baselineDone = NO;          // the first look has been taken; later changes are events
static NSInteger problems = 0;

BOOL RGNInAppIsWatching(void) {
    return baselineDone && problems < 3 && RGNMode() != RGNInAppOff;
}

static void RGNScan(NSString *reason) {
    static NSMutableDictionary<NSString *, NSString *> *lastMessage;     // thread id -> newest message id
    static NSMutableSet<NSString *> *ownAccounts;                        // ids of the accounts logged in to this app
    RGNInAppMode mode = RGNMode();
    if (mode == RGNInAppOff || problems >= 3) return;
    @try {
        NSArray *caches = RGNKnownInboxCaches();
        if (!caches.count) return;
        if (!lastMessage) lastMessage = [NSMutableDictionary dictionary];
        NSInteger threads = 0, events = 0, account = 0;
        for (id cache in caches) {
            account++;
            id set = [cache respondsToSelector:@selector(publishedThreadSet)] ? [cache publishedThreadSet] : nil;
            if (![set conformsToProtocol:@protocol(NSFastEnumeration)]) continue;
            BOOL ownerNoted = NO;
            for (id thread in set) {
                if (++threads > 5000) break;
                if (!ownerNoted) {
                    // Whose inbox this is. Every account logged in here is remembered, to recognise
                    // a message that one of the user's own accounts sent to another.
                    NSString *owner = [thread respondsToSelector:@selector(viewerId)] ? RGNString([thread viewerId]) : nil;
                    if (owner.length) {
                        if (!ownAccounts) ownAccounts = [NSMutableSet set];
                        if (ownAccounts.count < 20) [ownAccounts addObject:owner];
                        ownerNoted = YES;
                    }
                }
                NSString *threadId = [thread respondsToSelector:@selector(threadId)] ? RGNString([thread threadId]) : nil;
                if (!threadId) continue;
                id message = RGNNewestMessage(thread);
                id meta = [message respondsToSelector:@selector(metadata)] ? [message metadata] : nil;
                NSString *messageId = [meta respondsToSelector:@selector(serverId)] ? RGNString([meta serverId]) : nil;
                if (!messageId) messageId = [meta respondsToSelector:@selector(messageId)] ? RGNString([meta messageId]) : nil;
                if (!messageId) continue;
                NSString *previous = lastMessage[threadId];
                lastMessage[threadId] = messageId;
                if (!baselineDone || [previous isEqualToString:messageId]) continue;

                NSString *viewer = [thread respondsToSelector:@selector(viewerId)] ? RGNString([thread viewerId]) : nil;
                NSString *senderPk = [meta respondsToSelector:@selector(senderPk)] ? RGNString([meta senderPk]) : nil;
                BOOL incoming = senderPk && viewer && ![senderPk isEqualToString:viewer];
                BOOL unread = [thread respondsToSelector:@selector(isUnread)] && [thread isUnread];
                // Never for a message the account itself sent: the sender must be known, the inbox's
                // owner must be known, they must differ, and the chat must be unread (a chat whose
                // newest message is one's own is not).
                if (!incoming || !unread) continue;
                // A message from ANOTHER account that is logged in to this app (the user writing
                // from one of their accounts to another). Instagram notifies the receiving account
                // for it, so by default this does too; "inAppBetweenOwnAccounts": false stops it.
                BOOL fromOwnAccount = [ownAccounts containsObject:senderPk];

                events++;
                BOOL isGroup = NO;
                NSString *chatTitle = RGNChatTitleForThread(thread, &isGroup);
                id threadMeta = [thread respondsToSelector:@selector(metadata)] ? [thread metadata] : nil;
                NSString *silenced = RGNSilencedReason(thread, message);
                if (!silenced && fromOwnAccount && !RGNSettingBool(@"inAppBetweenOwnAccounts", YES))
                    silenced = @"the sender is another of your own accounts (switched off in routes.json)";
                BOOL hideContent = [threadMeta respondsToSelector:@selector(notificationPreviewHideMessageContentEnabled)] &&
                                   [threadMeta notificationPreviewHideMessageContentEnabled];
                NSString *kind = nil;
                NSString *line = RGNLineForMessage(message, hideContent, &kind);      // never logged
                NSString *groupSender = isGroup ? RGNUsernameForPk(threadMeta, senderPk) : nil;
                NSInteger folder = [threadMeta respondsToSelector:@selector(folderType)] ? [threadMeta folderType] : -1;
                BOOL hiddenInfo = [threadMeta respondsToSelector:@selector(hiddenChatInfo)] && [threadMeta hiddenChatInfo] != nil;
                BOOL onScreen = RGNRegramIsOnScreen();
                NSString *tag = [NSString stringWithFormat:@"event %@", [[NSUUID UUID].UUIDString substringToIndex:4]];
                NSString *accountTail = viewer.length > 4 ? [viewer substringFromIndex:viewer.length - 4] : (viewer ?: @"?");
                if (fromOwnAccount) RGNLog(@"inapp: %@: the sender is another account that is logged in to this app (your own message, arriving in the other account's inbox)", tag);
                RGNLog(@"inapp: %@: new message in a %@ chat, account #%ld (id ...%@), chat %@%@, kind: %@%@, folder %ld, hidden-chat info %@, Regram %@, mode %@ [%@]",
                       tag, isGroup ? @"group" : @"1:1", (long)account, accountTail, chatTitle ? @"identified" : @"NOT identified",
                       isGroup ? (groupSender ? @", sending member identified" : @", sending member NOT identified") : @"",
                       kind, hideContent ? @" (previews hide the content)" : @"", (long)folder, hiddenInfo ? @"present" : @"absent",
                       onScreen ? @"on screen" : @"not on screen", mode == RGNInAppPost ? @"POST" : @"LOG", reason);
                if (silenced) RGNLog(@"inapp: %@: nothing posted, because %@ (Instagram itself would not notify)", tag, silenced);
                NSDate *detected = [NSDate date];
                RGNBadgeNoteInAppEvent();                    // Instagram has this message: its count is the truth
                if (mode == RGNInAppPost && !onScreen && !silenced) RGNPostInApp(chatTitle, isGroup, threadId, viewer, tag, line, groupSender);
                if (!onScreen && !silenced) {
                    @try { RGNPhotoForEvent(message, chatTitle, isGroup, hideContent, tag); }
                    @catch (NSException *e) { RGNLog(@"photo: %@: reading the picture failed (%@)", tag, e.name); }
                }
                RGNCompareWithRelay(chatTitle, isGroup, detected, tag);
                if (events >= 20) break;                     // a flood means something is off
            }
        }
        if (!baselineDone && threads > 0) {
            baselineDone = YES;
            RGNLog(@"inapp: watching %ld chat(s) in %ld account(s); mode %@", (long)threads, (long)caches.count, mode == RGNInAppPost ? @"POST" : @"LOG ONLY");
        }
        if (events >= 20) { problems = 3; RGNLog(@"inapp: 20 events in one look: switched off until Regram restarts"); }
        @synchronized ([RGNIntentHandler class]) { gRGNDetected += events; }
        RGNStatusLine(reason);
    } @catch (NSException *e) {
        problems++;
        RGNLog(@"inapp: a look at the inbox failed (%@)%@", e.name, problems >= 3 ? @": switched off until Regram restarts" : @"");
    }
}

// Called whenever something suggests the inbox changed. Looks are batched: at most one per second.
void RGNInAppInboxMayHaveChanged(NSString *reason) {
    static dispatch_queue_t queue; static dispatch_once_t once; static BOOL pending = NO;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.regramnotifier.inapp", DISPATCH_QUEUE_SERIAL); });
    BOOL offScreen = !RGNRegramIsOnScreen();
    @synchronized ([RGNIntentHandler class]) {
        gRGNSignals++;
        if (offScreen) gRGNSignalsOffScreen++;
        if (pending) return;
        pending = YES;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), queue, ^{
        @synchronized ([RGNIntentHandler class]) { pending = NO; }
        RGNScan(reason);
    });
}

static BOOL RGNWatchVoid(Class cls, SEL sel, NSString *reason) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    const char *types = method_getTypeEncoding(m);
    if (!types || types[0] != 'v' || method_getNumberOfArguments(m) != 2) return NO;
    IMP orig = method_getImplementation(m);
    IMP imp = imp_implementationWithBlock(^(id self_) {
        ((void (*)(id, SEL))orig)(self_, sel);
        RGNInAppInboxMayHaveChanged(reason);
    });
    if (!class_addMethod(cls, sel, imp, types)) method_setImplementation(m, imp);
    return YES;
}

void RGNInAppSetup(void) {
    static BOOL done = NO;
    Class service = NSClassFromString(@"IGDirectBadgeService");
    if (!service) return;
    @synchronized ([RGNIntentHandler class]) { if (done) return; done = YES; }
    BOOL a = RGNWatchVoid(service, @selector(receivedInboundUpdate), @"inbound update");
    BOOL b = RGNWatchVoid(service, @selector(didUpdateBadgeCountsFromInboxPipe), @"badge counts updated");
    RGNLog(@"inapp: listening for inbox updates (receivedInboundUpdate %@, didUpdateBadgeCountsFromInboxPipe %@)", a ? @"ok" : @"MISSING", b ? @"ok" : @"MISSING");
}
