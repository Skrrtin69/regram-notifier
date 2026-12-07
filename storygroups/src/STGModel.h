// StoryGroups - data model and on-disk store.
#import "STGCommon.h"

extern NSString *const STGStoreDidChangeNotification;

/// A person, always identified by Instagram user ID (pk) so renames never break a group.
@interface STGUser : NSObject
@property (nonatomic, copy) NSString *pk;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *fullName;
@property (nonatomic, copy) NSString *picURL;
+ (instancetype)userWithDictionary:(NSDictionary *)dict; // Instagram API user dict or our stored dict
+ (instancetype)userWithIGUser:(id)igUser;               // an in-app IGUser object
- (NSDictionary *)dictionary;
@end

@interface STGGroup : NSObject
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) NSMutableArray<STGUser *> *members;
- (BOOL)containsPK:(NSString *)pk;
@end

/// All persistent state. Main-thread only. Data is kept per Instagram account (keyed by the logged-in pk)
/// in Documents/StoryGroups/data.json; preferences live in the tweak's own defaults domain.
@interface STGStore : NSObject
+ (instancetype)shared;

// Preferences (own domain: com.regramnotifier.storygroups)
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL confirmBeforePosting;

// Groups (current account)
- (NSArray<STGGroup *> *)groups;
- (STGGroup *)groupWithIdentifier:(NSString *)identifier;
- (STGGroup *)createGroupNamed:(NSString *)name;
- (void)saveGroup:(STGGroup *)group;
- (void)deleteGroup:(STGGroup *)group;
/// Refreshes usernames / names / pictures of stored members from freshly fetched users (matched by pk).
- (void)refreshMembersFromUsers:(NSArray<STGUser *> *)users;

// Last selection (current account)
- (NSArray<NSString *> *)selectedGroupIDs;
- (BOOL)selectAllFollowers; // dynamic group: everyone who follows the account, built at post time
- (void)setSelectedGroupIDs:(NSArray<NSString *> *)ids allFollowers:(BOOL)followers;
- (BOOL)selectionIsNone;

// Ledger (current account): what the tweak itself added to the hide list, and why.
/// Entries: { id, createdAt, expiresAt, label, pks:[...] } - one per posted story.
- (NSArray<NSDictionary *> *)ledgerEntries;
- (void)setLedgerEntries:(NSArray<NSDictionary *> *)entries;
/// pk -> { username, addedAt }. Only people who were NOT already hidden when the tweak hid them.
- (NSDictionary<NSString *, NSDictionary *> *)addedPKs;
- (void)setAddedPKs:(NSDictionary<NSString *, NSDictionary *> *)added;

// Cached follower / following lists for the picker (separate file, safe to lose).
- (NSArray<STGUser *> *)cachedUsersForList:(NSString *)list age:(NSTimeInterval *)age;
- (void)setCachedUsers:(NSArray<STGUser *> *)users forList:(NSString *)list;
@end
