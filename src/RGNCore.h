// RegramNotifier - shared between the app-side dylib and the Intents extension.
#import <Foundation/Foundation.h>
#import <Intents/Intents.h>
#import <UserNotifications/UserNotifications.h>

#define RGN_VERSION "1.20"
#ifndef RGN_FLAVOR
#define RGN_FLAVOR "ipa"
#endif

NS_ASSUME_NONNULL_BEGIN

extern NSString *const kRGNThread;      // threadIdentifier of relayed notifications that have no sender
extern NSString *const kRGNSenderKey;   // userInfo key holding the sender (DM-shaped notifications only)
extern NSString *const kRGNIdPrefix;    // request identifier prefix
extern NSString *const kRGNUserInfo;    // userInfo marker key
#define RGN_INAPP_KEY    @"regramnotifier.inapp"       // userInfo: posted by the app itself (placeholder text)
#define RGN_THREADID_KEY @"regramnotifier.threadId"    // userInfo: Instagram's thread id, for exact routing
#define RGN_GROUP_KEY    @"regramnotifier.group"       // userInfo: the group's label (a group message)

// Appends a line to <container>/Documents/RegramNotifier/log.txt (and NSLog).
// Never pass notification text to this; log lengths only.
void RGNLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

NSString *RGNAuthName(UNAuthorizationStatus status);
BOOL RGNIsOurs(UNNotification *notification);

// The identifier this process is really installed and signed as. Regram makes
// [NSBundle mainBundle].bundleIdentifier answer "com.burbn.instagram" so that Instagram's
// own code keeps working, but iOS only lets a process use notifications under its real
// identifier. Read from the code-signing entitlement, else from Info.plist on disk.
NSString *_Nullable RGNRealBundleID(void);

// The notification centre to use for everything RegramNotifier does. Same as
// +currentNotificationCenter unless the bundle identifier is spoofed (see above), in
// which case it is a centre opened under the real identifier.
UNUserNotificationCenter *RGNNotificationCenter(void);
// One line for the log: which centre is in use and why.
NSString *RGNNotificationCenterDescription(void);

// The sender if the title has the shape of an Instagram username (the tested 1:1 DM
// format: Title = username, Body = text the sender controls), otherwise nil.
// Only the title's SHAPE is used; the body is never looked at.
NSString *_Nullable RGNSenderFromTitle(NSString *_Nullable title);
// Thread identifier for a relayed notification: one per sender, or the shared
// kRGNThread for everything without a username-shaped title.
NSString *RGNThreadForTitle(NSString *_Nullable title);
// The title that identifies the chat: the title itself, or the caller's username for a
// "Missed audio call" / "Missed video call" notification whose body is "From <username>".
NSString *RGNChatTitle(NSString *_Nullable title, NSString *_Nullable body);

// The badge baseline. The app and its extension share no storage, so the two numbers the
// extension needs travel in an invisible notification request scheduled for the year 2099:
//   base  = the badge the app last put on the icon (Instagram's own count, or 0)
//   reset = when that happened
// The extension then shows base + the number of notifications it relayed since "reset".
// App side only; done(nil) = stored.
// `chats` = the count keys (see RGNCountKey) of the chats that already make up `base`, or nil
// when that is not known; the extension then adds nothing for a relay from one of them.
void RGNWriteBadgeBaseline(NSInteger base, NSArray<NSString *> *_Nullable chats, void (^_Nullable done)(NSError *_Nullable error));

// What counts as "one chat" for the badge: per sender for a DM-shaped title, per title for
// anything else that has one, nil for title-less notifications (each is its own item).
NSString *_Nullable RGNCountKey(NSString *_Nullable title);

// App side (RGNUnread.m): the count keys of the chats in Instagram's unread count, read from
// Instagram's own inbox snapshot. nil unless the number of unread chats found equals
// `instagramCount`. `summary` always gets one line for the log (counts only).
NSArray<NSString *> *_Nullable RGNUnreadChatKeys(NSInteger instagramCount, NSString *_Nullable *_Nonnull summary);
void RGNUnreadSetup(void);

// Reads the stored baseline back (app side, for the log): found = whether the request is
// still pending, base = the number in it.
void RGNReadBadgeBaseline(void (^done)(BOOL found, NSInteger base));

// The number currently on the icon, if this iOS lets a process read it (there is no public
// call for that; two private ones are probed and their signatures checked before use).
// done(-1, reason) when it cannot be read. May answer late or never: callers set a deadline.
void RGNReadCurrentBadge(void (^done)(NSInteger value, NSString *how));

// A group message arrives as Title = sender's username, Subtitle = the group's label
// ("Group chat", or presumably its name), Body = text (real sample). So a username-shaped
// title WITH a subtitle is a message in a group, never a 1:1 chat. Returns the label, or nil.
NSString *_Nullable RGNGroupLabel(NSString *_Nullable title, NSString *_Nullable subtitle);
NSString *RGNGroupThread(NSString *label);       // the stack such a notification belongs to

// "Regram is running": the app renews a time stamp every few seconds while it runs
// (RGNHeartbeat); the extension asks whether it is fresh (RGNAppIsAlive). While Regram runs,
// Instagram keeps the icon's number itself, so the extension must not add to it.
void RGNHeartbeat(void);
BOOL RGNAppIsAlive(void);
// A short number standing for a count key (never 0 for a key, 0 for nil). Used where only
// 64 bits can travel between the app and the extension.
uint32_t RGNKeyHash(NSString *_Nullable key);
// Extension -> app: "I posted a relay and left the badge to you, because you are running".
void RGNTellAppAboutRelay(NSString *_Nullable countKey);
// App side: handler runs on the main queue for each such message (keyHash 0 = chat unknown).
void RGNListenForRelays(void (^handler)(uint32_t keyHash, NSTimeInterval when));

// App side, other files.
void RGNBadgeNoteInAppEvent(void);                       // RGNApp.m: the inbox list showed a new message
BOOL RGNInAppIsWatching(void);                           // RGNInApp.m: the inbox list is being watched
// RGNUnread.m: unread chats right now, counted the way that last equalled Instagram's own
// number. -1 = not known (no match yet, or the list is not loaded). keys = their count keys.
NSInteger RGNUnreadNow(NSArray<NSString *> *_Nullable *_Nullable keys);
// RGNUnread.m (v15): evidence of which chats Instagram's number is made of; call on every
// number Instagram writes (0 included). Logs codes and properties only, never names or text.
void RGNUnreadEvidence(NSInteger instagramCount);
// RGNInApp.m: one word for the kind of a message ("text", "photo", "reel" ...), never its text.
NSString *_Nonnull RGNMessageKindForLog(id _Nullable message);

// Posts a local notification. problem == nil means posted (detail then says how the
// badge was worked out); otherwise problem is the reason it was not posted.
void RGNPost(NSString *_Nullable title, NSString *_Nullable subtitle, NSString *_Nullable body,
             BOOL countBadge, void (^done)(NSString *_Nullable problem, NSString *_Nullable detail));

#pragma mark - What Xcode would generate from Intents.intentdefinition

// Accessors are supplied at runtime by INIntent / INIntentResponse from the
// intent definition in the bundle, hence @dynamic in the implementation.
@interface RegramPostNotificationIntent : INIntent
@property (nonatomic, copy, nullable) NSString *titleText;
@property (nonatomic, copy, nullable) NSString *subtitleText;
@property (nonatomic, copy, nullable) NSString *bodyText;
@property (nonatomic, copy, nullable) NSNumber *countBadge;
@end

typedef NS_ENUM(NSInteger, RegramPostNotificationIntentResponseCode) {
    RegramPostNotificationIntentResponseCodeUnspecified = 0,
    RegramPostNotificationIntentResponseCodeReady,
    RegramPostNotificationIntentResponseCodeContinueInApp,
    RegramPostNotificationIntentResponseCodeInProgress,
    RegramPostNotificationIntentResponseCodeSuccess,
    RegramPostNotificationIntentResponseCodeFailure,
    RegramPostNotificationIntentResponseCodeFailureRequiringAppLaunch,
};

@interface RegramPostNotificationIntentResponse : INIntentResponse
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithCode:(RegramPostNotificationIntentResponseCode)code
                userActivity:(nullable NSUserActivity *)userActivity NS_DESIGNATED_INITIALIZER;
@property (nonatomic, copy, nullable) NSString *result;   // shown by Shortcuts as the action's output
@property (readonly, nonatomic) RegramPostNotificationIntentResponseCode code;
@end

@protocol RegramPostNotificationIntentHandling <NSObject>
@required
- (void)handleRegramPostNotification:(RegramPostNotificationIntent *)intent
                          completion:(void (^)(RegramPostNotificationIntentResponse *response))completion
    NS_SWIFT_NAME(handle(intent:completion:));
@optional
- (void)confirmRegramPostNotification:(RegramPostNotificationIntent *)intent
                           completion:(void (^)(RegramPostNotificationIntentResponse *response))completion
    NS_SWIFT_NAME(confirm(intent:completion:));
@end

@interface RGNIntentHandler : NSObject <RegramPostNotificationIntentHandling>
+ (instancetype)shared;
@end

NS_ASSUME_NONNULL_END
