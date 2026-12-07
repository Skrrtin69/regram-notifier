// StoryGroups - the only file that talks to Instagram's internals.
// Every class and selector is looked up at runtime and checked before use; if Instagram
// changes, calls fail with an NSError instead of crashing.
#import "STGCommon.h"
@class STGUser;

@interface STGIG : NSObject

+ (id)session;                 // IGUserSession of the logged-in account, or nil
+ (NSString *)currentPK;       // logged-in user ID
+ (NSString *)currentUsername;

/// Runs a private-API request through Instagram's own networker (same headers, auth and
/// network stack as the app). Completion is always called once, on the main thread.
+ (void)requestPath:(NSString *)path
               post:(BOOL)post
             params:(NSDictionary *)params
         signedBody:(BOOL)signedBody
         completion:(void (^)(NSDictionary *json, NSError *error))completion;

/// The account-wide "Hide story from" list (all pages).
+ (void)fetchHideList:(void (^)(NSArray<STGUser *> *users, NSError *error))completion;
+ (void)fetchHideListWithPageSize:(long)pageSize completion:(void (^)(NSArray<STGUser *> *users, NSError *error))completion;

/// Adds / removes people on the "Hide story from" list in one request.
+ (void)updateHideListBlocking:(NSArray<NSString *> *)blockPKs
                    unblocking:(NSArray<NSString *> *)unblockPKs
                    completion:(void (^)(NSError *error))completion;

/// Full following (YES) or followers (NO) list of the logged-in account.
+ (void)fetchUserList:(BOOL)following completion:(void (^)(NSArray<STGUser *> *users, NSError *error))completion;

/// Number of the account's currently active stories.
+ (void)fetchActiveStoryCount:(void (^)(NSInteger count, NSError *error))completion;

@end
