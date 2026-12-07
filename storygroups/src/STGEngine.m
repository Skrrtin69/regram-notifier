#import "STGEngine.h"
#import "STGModel.h"
#import "STGIG.h"

static const NSTimeInterval kSTGStoryLifetime = 24 * 60 * 60 + 15 * 60; // 24h plus upload slack
static const NSTimeInterval kSTGReconcileMinInterval = 120;
static const NSTimeInterval kSTGStoryCheckInterval = 15 * 60;
static const NSTimeInterval kSTGEntryGrace = 20 * 60; // never release an entry younger than this early

@implementation STGResolvedSelection
- (NSString *)summary {
    if (!self.users.count) return @"Hiding from: nobody";
    NSString *names = self.names.count ? [self.names componentsJoinedByString:@", "] : @"selection";
    return [NSString stringWithFormat:@"Hiding from: %@ (%lu %@)", names, (unsigned long)self.users.count, self.users.count == 1 ? @"person" : @"people"];
}
@end

@implementation STGEngine {
    BOOL _busy;
    NSTimeInterval _lastReconcile;
    NSTimeInterval _lastStoryCheck;
    NSInteger _activeStoryCount;
    NSTimeInterval _activeStoryCountTime;
    NSString *_activeStoryCountPK;
    NSInteger _alwaysHiddenCount;
    NSString *_alwaysHiddenPK;
    NSTimer *_timer;
}

+ (instancetype)shared {
    static STGEngine *e;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [STGEngine new]; e->_activeStoryCount = -1; e->_alwaysHiddenCount = -1; });
    return e;
}

static NSTimeInterval STGNow(void) { return [NSDate date].timeIntervalSince1970; }

#pragma mark - ledger helpers

- (NSArray<NSDictionary *> *)activeEntries {
    NSMutableArray *live = [NSMutableArray array];
    NSTimeInterval now = STGNow();
    for (NSDictionary *e in [[STGStore shared] ledgerEntries]) {
        if ([e isKindOfClass:[NSDictionary class]] && [e[@"expiresAt"] doubleValue] > now) [live addObject:e];
    }
    return live;
}

- (NSMutableSet<NSString *> *)pksNeededByEntries:(NSArray<NSDictionary *> *)entries {
    NSMutableSet *set = [NSMutableSet set];
    for (NSDictionary *e in entries) {
        for (id pk in ([e[@"pks"] isKindOfClass:[NSArray class]] ? e[@"pks"] : @[])) {
            if ([pk isKindOfClass:[NSString class]]) [set addObject:pk];
        }
    }
    return set;
}

- (NSUInteger)hiddenByTweakCount { return [[STGStore shared] addedPKs].count; }

- (NSDate *)latestExpiry {
    NSTimeInterval latest = 0;
    for (NSDictionary *e in [self activeEntries]) latest = MAX(latest, [e[@"expiresAt"] doubleValue]);
    return latest > 0 ? [NSDate dateWithTimeIntervalSince1970:latest] : nil;
}

- (void)pruneExpiredEntries {
    NSArray *all = [[STGStore shared] ledgerEntries];
    NSArray *live = [self activeEntries];
    if (live.count != all.count) {
        STGLog(@"ledger: %lu entr%@ expired", (unsigned long)(all.count - live.count), all.count - live.count == 1 ? @"y" : @"ies");
        [[STGStore shared] setLedgerEntries:live];
    }
}

#pragma mark - selection

- (NSString *)shortSelectionTitle {
    STGStore *store = [STGStore shared];
    NSMutableArray *names = [NSMutableArray array];
    if ([store selectAllFollowers]) [names addObject:@"All my followers"];
    for (NSString *gid in [store selectedGroupIDs]) {
        STGGroup *g = [store groupWithIdentifier:gid];
        if (g) [names addObject:g.name];
    }
    if (!names.count) return @"None";
    if (names.count == 1) return names[0];
    return [NSString stringWithFormat:@"%@ +%lu", names[0], (unsigned long)(names.count - 1)];
}

- (void)resolveSelection:(void (^)(STGResolvedSelection *, NSError *))completion {
    STGStore *store = [STGStore shared];
    NSMutableArray<STGUser *> *users = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSString *me = [STGIG currentPK];
    void (^add)(NSArray<STGUser *> *) = ^(NSArray<STGUser *> *list) {
        for (STGUser *u in list) {
            if (!u.pk.length || [u.pk isEqualToString:me] || [seen containsObject:u.pk]) continue;
            [seen addObject:u.pk];
            [users addObject:u];
        }
    };
    BOOL followers = [store selectAllFollowers];
    if (followers) [names addObject:@"All my followers"];
    for (NSString *gid in [store selectedGroupIDs]) {
        STGGroup *g = [store groupWithIdentifier:gid];
        if (!g) continue;
        [names addObject:g.name];
        add(g.members);
    }
    void (^done)(void) = ^{
        STGResolvedSelection *r = [STGResolvedSelection new];
        r.users = users;
        r.names = names;
        if (completion) completion(r, nil);
    };
    if (!followers) { STGOnMain(done); return; }
    // "All my followers" is always fetched fresh. If the list fails to load the whole selection
    // fails: posting with an incomplete list would silently under-hide.
    [STGIG fetchUserList:NO completion:^(NSArray<STGUser *> *list, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        [store setCachedUsers:list forList:@"followers"];
        [store refreshMembersFromUsers:list];
        add(list);
        done();
    }];
}

#pragma mark - apply

- (void)applyForNewStory:(STGResolvedSelection *)resolved completion:(void (^)(NSError *))completion {
    STGOnMain(^{
        if (self->_busy) { if (completion) completion(STGError(8, @"Story Groups is still finishing another update. Try again in a moment.")); return; }
        NSString *account = [STGIG currentPK];
        if (!account) { if (completion) completion(STGError(1, @"Not logged in yet")); return; }
        self->_busy = YES;
        void (^finish)(NSError *) = ^(NSError *error) {
            self->_busy = NO;
            if (completion) completion(error);
        };
        [self pruneExpiredEntries];
        NSMutableSet<NSString *> *target = [NSMutableSet set];
        NSMutableDictionary<NSString *, NSString *> *usernames = [NSMutableDictionary dictionary];
        for (STGUser *u in resolved.users) { [target addObject:u.pk]; usernames[u.pk] = u.username ?: @""; }

        [STGIG fetchHideList:^(NSArray<STGUser *> *hidden, NSError *error) {
            if (error) { finish(error); return; }
            if (![[STGIG currentPK] isEqualToString:account]) { finish(STGError(9, @"The account changed during the update")); return; }
            STGStore *store = [STGStore shared];
            NSMutableSet<NSString *> *hiddenPKs = [NSMutableSet set];
            for (STGUser *u in hidden) [hiddenPKs addObject:u.pk];

            // People the tweak thought it added but who are no longer hidden were un-hidden manually: forget them.
            NSMutableDictionary *added = [[store addedPKs] mutableCopy];
            for (NSString *pk in [added allKeys]) if (![hiddenPKs containsObject:pk]) [added removeObjectForKey:pk];

            // UNION: everyone a live story still needs hidden, plus this story's selection.
            NSMutableSet<NSString *> *desired = [self pksNeededByEntries:[self activeEntries]];
            [desired unionSet:target];

            NSMutableSet<NSString *> *toAdd = [desired mutableCopy];
            [toAdd minusSet:hiddenPKs];
            NSMutableSet<NSString *> *toRemove = [NSMutableSet setWithArray:[added allKeys]];
            [toRemove minusSet:desired];

            STGLog(@"apply: target %lu, already hidden %lu, adding %lu, removing %lu (manual entries untouched)",
                   (unsigned long)target.count, (unsigned long)hiddenPKs.count, (unsigned long)toAdd.count, (unsigned long)toRemove.count);

            void (^commit)(void) = ^{
                NSString *nowStr = @(STGNow()).stringValue;
                for (NSString *pk in toAdd) added[pk] = @{@"username": usernames[pk] ?: @"", @"addedAt": nowStr};
                for (NSString *pk in toRemove) [added removeObjectForKey:pk];
                [store setAddedPKs:added];
                if (target.count) {
                    NSMutableArray *entries = [[self activeEntries] mutableCopy];
                    [entries addObject:@{@"id": [NSUUID UUID].UUIDString,
                                         @"createdAt": @(STGNow()),
                                         @"expiresAt": @(STGNow() + kSTGStoryLifetime),
                                         @"label": [resolved.names componentsJoinedByString:@", "] ?: @"",
                                         @"pks": [target allObjects]}];
                    [store setLedgerEntries:entries];
                }
                [self scheduleTimer];
            };

            if (!toAdd.count && !toRemove.count) { commit(); finish(nil); return; }
            [STGIG updateHideListBlocking:[toAdd allObjects] unblocking:[toRemove allObjects] completion:^(NSError *updateError) {
                if (updateError) { finish(updateError); return; }
                // Trust nothing: read the list back and make sure everyone is really hidden.
                [STGIG fetchHideList:^(NSArray<STGUser *> *after, NSError *verifyError) {
                    if (verifyError) { finish(verifyError); return; }
                    NSMutableSet<NSString *> *afterPKs = [NSMutableSet set];
                    for (STGUser *u in after) [afterPKs addObject:u.pk];
                    NSMutableSet<NSString *> *missing = [desired mutableCopy];
                    [missing minusSet:afterPKs];
                    // Record what really happened even if incomplete, so cleanup stays correct.
                    NSMutableSet<NSString *> *reallyAdded = [toAdd mutableCopy];
                    [reallyAdded intersectSet:afterPKs];
                    [toAdd setSet:reallyAdded];
                    NSMutableSet<NSString *> *reallyRemoved = [toRemove mutableCopy];
                    [reallyRemoved minusSet:afterPKs];
                    [toRemove setSet:reallyRemoved];
                    if (missing.count) {
                        NSString *nowStr = @(STGNow()).stringValue;
                        for (NSString *pk in toAdd) added[pk] = @{@"username": usernames[pk] ?: @"", @"addedAt": nowStr};
                        for (NSString *pk in toRemove) [added removeObjectForKey:pk];
                        [store setAddedPKs:added];
                        STGLog(@"apply: verification failed, %lu people still not hidden", (unsigned long)missing.count);
                        finish(STGError(10, [NSString stringWithFormat:@"%lu of %lu people could not be hidden", (unsigned long)missing.count, (unsigned long)desired.count]));
                        return;
                    }
                    commit();
                    STGLog(@"apply: verified, hide list now has %lu people", (unsigned long)afterPKs.count);
                    finish(nil);
                }];
            }];
        }];
    });
}

#pragma mark - reconcile / release

- (void)removeUnneeded:(void (^)(NSError *))completion {
    NSString *account = [STGIG currentPK];
    STGStore *store = [STGStore shared];
    NSMutableSet<NSString *> *desired = [self pksNeededByEntries:[self activeEntries]];
    NSMutableSet<NSString *> *toRemove = [NSMutableSet setWithArray:[[store addedPKs] allKeys]];
    [toRemove minusSet:desired];
    if (!toRemove.count || !account) { if (completion) completion(nil); return; }
    [STGIG fetchHideList:^(NSArray<STGUser *> *hidden, NSError *error) {
        if (error) { if (completion) completion(error); return; }
        if (![[STGIG currentPK] isEqualToString:account]) { if (completion) completion(STGError(9, @"The account changed during the update")); return; }
        NSMutableSet<NSString *> *hiddenPKs = [NSMutableSet set];
        for (STGUser *u in hidden) [hiddenPKs addObject:u.pk];
        NSMutableDictionary *added = [[store addedPKs] mutableCopy];
        for (NSString *pk in [added allKeys]) if (![hiddenPKs containsObject:pk]) [added removeObjectForKey:pk];
        NSMutableSet<NSString *> *remove = [NSMutableSet setWithArray:[added allKeys]];
        [remove minusSet:[self pksNeededByEntries:[self activeEntries]]];
        if (!remove.count) { [store setAddedPKs:added]; if (completion) completion(nil); return; }
        STGLog(@"cleanup: un-hiding %lu tweak-added people", (unsigned long)remove.count);
        [STGIG updateHideListBlocking:@[] unblocking:[remove allObjects] completion:^(NSError *updateError) {
            if (updateError) { [store setAddedPKs:added]; if (completion) completion(updateError); return; }
            for (NSString *pk in remove) [added removeObjectForKey:pk];
            [store setAddedPKs:added];
            if (completion) completion(nil);
        }];
    }];
}

- (void)reconcile:(NSString *)reason {
    STGOnMain(^{
        if (self->_busy || ![STGIG currentPK]) return;
        [self pruneExpiredEntries];
        STGStore *store = [STGStore shared];
        NSArray *live = [self activeEntries];
        NSMutableSet *unneeded = [NSMutableSet setWithArray:[[store addedPKs] allKeys]];
        [unneeded minusSet:[self pksNeededByEntries:live]];
        NSTimeInterval now = STGNow();

        if (unneeded.count) {
            if (now - self->_lastReconcile < kSTGReconcileMinInterval) return;
            self->_lastReconcile = now;
            self->_busy = YES;
            STGLog(@"reconcile (%@): %lu people no longer needed", reason, (unsigned long)unneeded.count);
            [self removeUnneeded:^(NSError *error) {
                self->_busy = NO;
                if (error) STGLog(@"reconcile failed, will retry later: %@", error.localizedDescription);
                [self scheduleTimer];
            }];
            return;
        }
        // Nothing expired. If entries exist but the account has no live story at all (deleted, or the
        // post never happened), nothing needs hiding any more: release early.
        if (live.count && now - self->_lastStoryCheck > kSTGStoryCheckInterval) {
            self->_lastStoryCheck = now;
            NSTimeInterval youngest = 0;
            for (NSDictionary *e in live) youngest = MAX(youngest, [e[@"createdAt"] doubleValue]);
            if (now - youngest < kSTGEntryGrace) return;
            [self refreshActiveStoryCount:^(NSInteger count) {
                if (count == 0 && !self->_busy) {
                    STGLog(@"reconcile (%@): no active stories left, releasing early", reason);
                    [self releaseAll:nil];
                }
            }];
        }
        [self scheduleTimer];
    });
}

- (void)releaseAll:(void (^)(NSError *))completion {
    STGOnMain(^{
        if (self->_busy) { if (completion) completion(STGError(8, @"Story Groups is still finishing another update. Try again in a moment.")); return; }
        self->_busy = YES;
        [[STGStore shared] setLedgerEntries:@[]];
        [self removeUnneeded:^(NSError *error) {
            self->_busy = NO;
            if (error) STGLog(@"release failed: %@", error.localizedDescription);
            if (completion) completion(error);
        }];
    });
}

- (void)noteManualChangeForPKs:(NSArray<NSString *> *)pks {
    STGOnMain(^{
        if (!pks.count) return;
        STGStore *store = [STGStore shared];
        NSMutableDictionary *added = [[store addedPKs] mutableCopy];
        NSUInteger before = added.count;
        [added removeObjectsForKeys:pks];
        if (added.count != before) {
            STGLog(@"%lu people changed manually in Instagram; the tweak will no longer manage them", (unsigned long)(before - added.count));
            [store setAddedPKs:added];
        }
    });
}

#pragma mark - always hidden

- (NSInteger)alwaysHiddenCount {
    if (![_alwaysHiddenPK isEqualToString:[STGIG currentPK] ?: @""]) return -1;
    return _alwaysHiddenCount;
}

- (void)fetchAlwaysHidden:(void (^)(NSArray<STGUser *> *, NSArray<STGUser *> *, NSError *))completion {
    NSString *account = [STGIG currentPK];
    if (!account) { STGOnMain(^{ if (completion) completion(nil, nil, STGError(1, @"Not logged in yet")); }); return; }
    [STGIG fetchHideList:^(NSArray<STGUser *> *hidden, NSError *error) {
        if (error) { if (completion) completion(nil, nil, error); return; }
        if (![[STGIG currentPK] isEqualToString:account]) { if (completion) completion(nil, nil, STGError(9, @"The account changed")); return; }
        STGStore *store = [STGStore shared];
        NSMutableSet<NSString *> *hiddenPKs = [NSMutableSet set];
        for (STGUser *u in hidden) [hiddenPKs addObject:u.pk];
        NSDictionary *added = [store addedPKs];
        if (!self->_busy) {
            // Anyone the tweak thought it was hiding who is no longer on the list was un-hidden in Instagram.
            NSMutableDictionary *pruned = [added mutableCopy];
            for (NSString *pk in [added allKeys]) if (![hiddenPKs containsObject:pk]) [pruned removeObjectForKey:pk];
            if (pruned.count != added.count) { [store setAddedPKs:pruned]; added = pruned; }
        }
        // Instagram's hide list carries no pictures; borrow them from the cached follower lists.
        NSMutableDictionary<NSString *, STGUser *> *known = [NSMutableDictionary dictionary];
        for (NSString *list in @[@"following", @"followers"]) for (STGUser *u in [store cachedUsersForList:list age:NULL]) known[u.pk] = u;
        NSMutableArray<STGUser *> *always = [NSMutableArray array], *temporary = [NSMutableArray array];
        for (STGUser *u in hidden) {
            STGUser *rich = known[u.pk];
            if (rich) {
                if (!u.picURL.length) u.picURL = rich.picURL;
                if (!u.fullName.length) u.fullName = rich.fullName;
                if (!u.username.length) u.username = rich.username;
            }
            if (added[u.pk]) [temporary addObject:u];
            else [always addObject:u];
        }
        self->_alwaysHiddenCount = (NSInteger)always.count;
        self->_alwaysHiddenPK = account;
        if (completion) completion(always, temporary, nil);
    }];
}

- (void)updateAlwaysHiddenAdding:(NSArray<STGUser *> *)add removing:(NSArray<STGUser *> *)remove completion:(void (^)(NSError *))completion {
    STGOnMain(^{
        if (self->_busy) { if (completion) completion(STGError(8, @"Story Groups is still finishing another update. Try again in a moment.")); return; }
        NSString *account = [STGIG currentPK];
        if (!account) { if (completion) completion(STGError(1, @"Not logged in yet")); return; }
        self->_busy = YES;
        [self pruneExpiredEntries];
        NSSet<NSString *> *needed = [self pksNeededByEntries:[self activeEntries]];
        NSMutableArray<NSString *> *block = [NSMutableArray array], *unblock = [NSMutableArray array];
        for (STGUser *u in add) [block addObject:u.pk];
        for (STGUser *u in remove) if (![needed containsObject:u.pk]) [unblock addObject:u.pk];
        STGLog(@"always hidden: adding %lu, removing %lu (%lu stay hidden for a live story)", (unsigned long)block.count,
               (unsigned long)unblock.count, (unsigned long)(remove.count - unblock.count));
        [STGIG updateHideListBlocking:block unblocking:unblock completion:^(NSError *error) {
            if (error) { self->_busy = NO; if (completion) completion(error); return; }
            STGStore *store = [STGStore shared];
            if ([[STGIG currentPK] isEqualToString:account]) {
                NSMutableDictionary *added = [[store addedPKs] mutableCopy];
                NSString *nowStr = @(STGNow()).stringValue;
                // Added here = permanent from now on, even if the tweak was hiding them temporarily.
                for (STGUser *u in add) [added removeObjectForKey:u.pk];
                // Removed here but still needed by a live story = temporary until that story expires.
                for (STGUser *u in remove) {
                    if ([needed containsObject:u.pk]) added[u.pk] = @{@"username": u.username ?: @"", @"addedAt": nowStr};
                    else [added removeObjectForKey:u.pk];
                }
                [store setAddedPKs:added];
                if (self->_alwaysHiddenCount >= 0) self->_alwaysHiddenCount = -1; // refetched by the screens
            }
            self->_busy = NO;
            [self scheduleTimer];
            if (completion) completion(nil);
        }];
    });
}

#pragma mark - active stories

- (NSInteger)activeStoryCount {
    if (![_activeStoryCountPK isEqualToString:[STGIG currentPK] ?: @""]) return -1;
    return _activeStoryCount;
}

- (void)refreshActiveStoryCount:(void (^)(NSInteger))completion {
    NSString *pk = [STGIG currentPK];
    [STGIG fetchActiveStoryCount:^(NSInteger count, NSError *error) {
        if (error) { if (completion) completion(-1); return; }
        self->_activeStoryCount = count;
        self->_activeStoryCountPK = pk ?: @"";
        self->_activeStoryCountTime = STGNow();
        if (completion) completion(count);
    }];
}

#pragma mark - scheduling

- (void)scheduleTimer {
    [_timer invalidate];
    _timer = nil;
    NSDate *expiry = nil;
    NSTimeInterval soonest = 0;
    for (NSDictionary *e in [self activeEntries]) {
        NSTimeInterval t = [e[@"expiresAt"] doubleValue];
        if (soonest == 0 || t < soonest) soonest = t;
    }
    if (soonest > 0) expiry = [NSDate dateWithTimeIntervalSince1970:soonest + 5];
    else if ([[STGStore shared] addedPKs].count) expiry = [NSDate dateWithTimeIntervalSinceNow:kSTGReconcileMinInterval + 5];
    if (!expiry) return;
    NSTimeInterval delay = MAX(5, [expiry timeIntervalSinceNow]);
    __weak STGEngine *weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(__unused NSTimer *t) {
        [weakSelf reconcile:@"timer"];
    }];
}

- (void)start {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self reconcile:@"foreground"];
        });
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self reconcile:@"launch"];
    });
}

@end
