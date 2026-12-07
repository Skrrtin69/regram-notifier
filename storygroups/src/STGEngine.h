// StoryGroups - hide-list logic.
//
// Instagram's "Hide story from" list is account-wide, so per-story hiding is emulated:
//   * before a story is posted, the selected people are added to the list;
//   * only people the tweak added itself are recorded ("added"), never people already hidden;
//   * each post writes a ledger entry that expires with the story (24h);
//   * UNION rule: nobody is un-hidden while any story meant to be hidden from them is still live;
//   * people are removed again once no live entry needs them.
#import "STGCommon.h"
@class STGUser;

@interface STGResolvedSelection : NSObject
@property (nonatomic, strong) NSArray<STGUser *> *users;     // de-duplicated
@property (nonatomic, strong) NSArray<NSString *> *names;    // group names, in display order
@property (nonatomic, readonly) NSString *summary;           // "Hiding from: School, Work (47 people)"
@end

@interface STGEngine : NSObject
+ (instancetype)shared;

/// Turns the saved selection into concrete people. "All my followers" is fetched fresh.
- (void)resolveSelection:(void (^)(STGResolvedSelection *resolved, NSError *error))completion;

/// Quick, offline summary for labels ("None", "School +1", ...).
- (NSString *)shortSelectionTitle;

/// Updates the hide list for a story that is about to be posted. Calls back on the main thread;
/// error == nil means the list is confirmed to contain everyone in `resolved`.
- (void)applyForNewStory:(STGResolvedSelection *)resolved completion:(void (^)(NSError *error))completion;

/// Removes tweak-added people nobody needs hidden any more (expired stories). Safe to call often.
- (void)reconcile:(NSString *)reason;

/// Live ledger entries (unexpired), and how many people the tweak currently keeps hidden.
- (NSArray<NSDictionary *> *)activeEntries;
- (NSUInteger)hiddenByTweakCount;
- (NSDate *)latestExpiry;

/// Drops every ledger entry and un-hides everyone the tweak added (never anyone hidden manually).
- (void)releaseAll:(void (^)(NSError *error))completion;

/// "Always hidden" = everyone on Instagram's Hide Story From list that Story Groups is not hiding
/// temporarily. Instagram's list is the single source of truth: it is read live every time, so
/// people added in Instagram's own settings show up here, and people added here show up there.
- (void)fetchAlwaysHidden:(void (^)(NSArray<STGUser *> *always, NSArray<STGUser *> *temporary, NSError *error))completion;
/// Adds people permanently / removes them. Someone removed while a live story still needs them
/// hidden stays hidden until that story expires.
- (void)updateAlwaysHiddenAdding:(NSArray<STGUser *> *)add removing:(NSArray<STGUser *> *)remove completion:(void (^)(NSError *error))completion;
/// Count from the last fetch for this account, or -1 if not fetched yet.
- (NSInteger)alwaysHiddenCount;

/// Called when the user hides / un-hides someone through Instagram's own UI, so those people
/// are treated as manual from then on and the tweak never removes them.
- (void)noteManualChangeForPKs:(NSArray<NSString *> *)pks;

/// Cached count of the account's active stories (refreshes in the background). -1 = unknown.
- (NSInteger)activeStoryCount;
- (void)refreshActiveStoryCount:(void (^)(NSInteger count))completion;

- (void)start;
@end
