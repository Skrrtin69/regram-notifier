#import "STGIG.h"
#import "STGModel.h"
#import <malloc/malloc.h>

// Verified on Instagram 444.0.0:
//  - IGWindow / IGMainAppViewController expose -userSession (IGUserSession)
//  - IGUserSession: -pk, -user, -networker (IGScopedNetworker), -storySettingsActions
//  - IGAPIRequestBuilder ivars: _path, _HTTPMethod (0 GET, 1 POST), _parameters, _isSigned; -request -> IGURLRequest
//  - -[IGScopedNetworker startAPIRequest:policy:successHandler:failureHandler:]
//      success: ^(NSHTTPURLResponse *, NSDictionary *json)   failure: ^(NSHTTPURLResponse *, id, NSError *)
//  - -[IGStorySettingsActions fetchReelSettingsWithBlockedReelsPageSize:responseHandler:]
//      handler: ^(BOOL ok, IGUserReelSettingResponse *response)

static const NSTimeInterval kSTGRequestTimeout = 25.0;
static const NSUInteger kSTGMaxListUsers = 7500;

/// Snapshot of every registered Objective-C class, used to validate unknown pointers.
static CFMutableSetRef stg_classSet;
static CFAbsoluteTime stg_classSetTime;

static void STGRefreshClassSet(void) {
    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    CFMutableSetRef set = CFSetCreateMutable(kCFAllocatorDefault, (CFIndex)count, NULL);
    for (unsigned int i = 0; i < count; i++) CFSetAddValue(set, (__bridge const void *)classes[i]);
    free(classes);
    if (stg_classSet) CFRelease(stg_classSet);
    stg_classSet = set;
    stg_classSetTime = CFAbsoluteTimeGetCurrent();
}

/// YES only if the raw value is a tagged pointer or a heap block whose isa is a registered class.
/// Block arguments from Instagram's Swift code are checked with this before being treated as
/// objects, so a changed callback signature produces an error instead of a crash. Main thread only.
static BOOL STGIsObjectPointer(void *p) {
    uintptr_t u = (uintptr_t)p;
    if (u < 0x10000) return NO;
    if (u >> 63) return YES; // tagged pointer
    if ((u & 0x7) != 0 || malloc_size(p) < sizeof(void *)) return NO;
    const void *isa = (const void *)(*(uintptr_t *)p & 0x0000000ffffffff8ULL);
    if (!stg_classSet) STGRefreshClassSet();
    if (CFSetContainsValue(stg_classSet, isa)) return YES;
    if (CFAbsoluteTimeGetCurrent() - stg_classSetTime < 5) return NO;
    STGRefreshClassSet(); // the class may have been registered after the last snapshot
    return CFSetContainsValue(stg_classSet, isa);
}

/// Accumulates the pages of one hide-list fetch.
@interface STGHideFetchState : NSObject
@property (nonatomic, strong) NSMutableArray<STGUser *> *all;
@property (nonatomic, strong) NSMutableSet<NSString *> *seen;
@property (nonatomic, strong) id actions;
@property (nonatomic) NSInteger pages;
@property (nonatomic) BOOL finished;
@property (nonatomic, copy) void (^completion)(NSArray<STGUser *> *, NSError *);
- (void)finishWithError:(NSError *)error;
@end

@implementation STGHideFetchState
- (instancetype)init {
    if ((self = [super init])) { _all = [NSMutableArray array]; _seen = [NSMutableSet set]; }
    return self;
}
- (void)finishWithError:(NSError *)error {
    STGOnMain(^{
        if (self.finished) return;
        self.finished = YES;
        void (^completion)(NSArray<STGUser *> *, NSError *) = self.completion;
        self.completion = nil;
        self.actions = nil;
        if (completion) completion(error ? nil : [self.all copy], error);
    });
}
@end

@implementation STGIG

+ (id)session {
    @try {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                id s = STGGet(w, @"userSession");
                if (s) return s;
            }
        }
        UIViewController *root = STGKeyWindow().rootViewController;
        id s = STGGet(root, @"userSession");
        if (s) return s;
        for (UIViewController *child in root.childViewControllers) {
            s = STGGet(child, @"userSession");
            if (s) return s;
        }
    } @catch (NSException *e) {
        STGLog(@"session lookup threw: %@", e);
    }
    return nil;
}

+ (NSString *)currentPK {
    id pk = STGGet([self session], @"pk");
    if ([pk isKindOfClass:[NSNumber class]]) pk = [pk stringValue];
    return [pk isKindOfClass:[NSString class]] && [pk length] ? pk : nil;
}

+ (NSString *)currentUsername {
    id name = STGGet(STGGet([self session], @"user"), @"username");
    return [name isKindOfClass:[NSString class]] ? name : nil;
}

#pragma mark - generic request

+ (void)requestPath:(NSString *)path post:(BOOL)post params:(NSDictionary *)params signedBody:(BOOL)signedBody
         completion:(void (^)(NSDictionary *, NSError *))completion {
    __block BOOL finished = NO;
    void (^finish)(NSDictionary *, NSError *) = ^(NSDictionary *json, NSError *error) {
        STGOnMain(^{
            if (finished) return;
            finished = YES;
            if (completion) completion(json, error);
        });
    };
    STGOnMain(^{
        @try {
            id session = [self session];
            id networker = STGGet(session, @"networker");
            Class builderClass = NSClassFromString(@"IGAPIRequestBuilder");
            SEL startSel = NSSelectorFromString(@"startAPIRequest:policy:successHandler:failureHandler:");
            if (!session) { finish(nil, STGError(1, @"Not logged in yet")); return; }
            if (!networker || !builderClass || ![networker respondsToSelector:startSel]) {
                finish(nil, STGError(2, @"Instagram's networking classes changed (unsupported app version)"));
                return;
            }
            for (NSString *ivar in @[@"_path", @"_HTTPMethod", @"_parameters", @"_isSigned"]) {
                if (!class_getInstanceVariable(builderClass, ivar.UTF8String)) {
                    finish(nil, STGError(2, [NSString stringWithFormat:@"Request builder is missing %@ (unsupported app version)", ivar]));
                    return;
                }
            }
            id builder = [[builderClass alloc] init];
            [builder setValue:path forKey:@"_path"];
            [builder setValue:@(post ? 1 : 0) forKey:@"_HTTPMethod"];
            if (params.count) [builder setValue:[params mutableCopy] forKey:@"_parameters"];
            if (signedBody) [builder setValue:@YES forKey:@"_isSigned"];
            id request = STGGet(builder, @"request");
            if (!request) { finish(nil, STGError(2, @"Could not build the request")); return; }

            void (^success)(id, id) = ^(id response, id json) {
                if ([json isKindOfClass:[NSDictionary class]]) {
                    finish(json, nil);
                } else {
                    finish(nil, STGError(3, @"Unexpected response from Instagram"));
                }
            };
            void (^failure)(id, id, id) = ^(id response, id object, id error) {
                NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                NSString *msg = [error isKindOfClass:[NSError class]] ? ((NSError *)error).localizedDescription : @"Request failed";
                finish(nil, STGError(status ?: 4, [NSString stringWithFormat:@"%@ (HTTP %ld)", msg, (long)status]));
            };
            ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(networker, startSel, request, nil, success, failure);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSTGRequestTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                finish(nil, STGError(5, @"Request timed out"));
            });
        } @catch (NSException *e) {
            STGLog(@"request %@ threw: %@", path, e);
            finish(nil, STGError(6, @"Request could not be sent"));
        }
    });
}

#pragma mark - hide list

+ (void (^)(void *, void *, void *))hideListHandlerForState:(STGHideFetchState *)state {
    // A fresh block per page (no self-referencing blocks). Verified shapes on Instagram 444:
    //   first page:  ^(BOOL ok, IGUserReelSettingResponse *response)
    //   later pages: ^(BOOL ok, NSOrderedSet<IGUser *> *users, NSString *nextMaxID)
    // Arguments are taken raw and validated, so any other shape ends in an error, not a crash.
    return ^(void *a, void *b, void *c) {
        STGOnMain(^{
            if (state.finished) return;
            void *raw[3] = {a, b, c};
            id users = nil, next = nil;
            BOOL understood = NO;
            for (int i = 0; i < 2 && !understood; i++) {
                if (!STGIsObjectPointer(raw[i])) continue;
                id candidate = (__bridge id)raw[i];
                if ([candidate respondsToSelector:NSSelectorFromString(@"blockedUsers")]) {
                    users = STGGet(candidate, @"blockedUsers");
                    next = STGGet(candidate, @"blockedUsersNextMaxID");
                    understood = YES;
                }
            }
            if (!understood) {
                for (int i = 0; i < 3; i++) {
                    if (!STGIsObjectPointer(raw[i])) continue;
                    id candidate = (__bridge id)raw[i];
                    if ([candidate isKindOfClass:[NSString class]]) { if (!next) next = candidate; }
                    else if (!users && ([candidate isKindOfClass:[NSOrderedSet class]] || [candidate isKindOfClass:[NSArray class]] || [candidate isKindOfClass:[NSSet class]])) {
                        users = candidate;
                        understood = YES;
                    }
                }
            }
#if STG_PROBE
            STGLog(@"hide page %ld: understood=%d users=%lu next=%@ raw=%p,%p,%p", (long)state.pages, understood, (unsigned long)[users count], [next isKindOfClass:[NSString class]] ? @"(string)" : next, a, b, c);
#endif
            if (!understood) { [state finishWithError:STGError(3, @"Could not read your Hide Story From list")]; return; }
            NSUInteger before = state.all.count;
            if ([users conformsToProtocol:@protocol(NSFastEnumeration)]) {
                for (id igUser in users) {
                    STGUser *u = [STGUser userWithIGUser:igUser];
                    if (u && ![state.seen containsObject:u.pk]) { [state.seen addObject:u.pk]; [state.all addObject:u]; }
                }
            }
            state.pages++;
            SEL nextSel = NSSelectorFromString(@"fetchBlockedReelsWithMaxID:responseHandler:");
            BOOL more = [next isKindOfClass:[NSString class]] && [next length] > 0 && state.all.count > before;
            if (more && state.pages >= 60) {
                [state finishWithError:STGError(7, @"Your Hide Story From list is too long to read")];
            } else if (more && [state.actions respondsToSelector:nextSel]) {
                @try {
                    ((void (*)(id, SEL, id, id))objc_msgSend)(state.actions, nextSel, next, [self hideListHandlerForState:state]);
                } @catch (NSException *e) {
                    [state finishWithError:STGError(6, @"Could not read your Hide Story From list")];
                }
            } else if (more) {
                [state finishWithError:STGError(2, @"Could not read all of your Hide Story From list (unsupported app version)")];
            } else {
                [state finishWithError:nil];
            }
        });
    };
}

+ (void)fetchHideList:(void (^)(NSArray<STGUser *> *, NSError *))completion {
    [self fetchHideListWithPageSize:200 completion:completion];
}

+ (void)fetchHideListWithPageSize:(long)pageSize completion:(void (^)(NSArray<STGUser *> *, NSError *))completion {
    STGOnMain(^{
        STGHideFetchState *state = [STGHideFetchState new];
        state.completion = completion;
        @try {
            id actions = STGGet([self session], @"storySettingsActions");
            SEL firstSel = NSSelectorFromString(@"fetchReelSettingsWithBlockedReelsPageSize:responseHandler:");
            if (!actions || ![actions respondsToSelector:firstSel]) {
                [state finishWithError:STGError(2, @"Instagram's story settings service changed (unsupported app version)")];
                return;
            }
            state.actions = actions;
            ((void (*)(id, SEL, long, id))objc_msgSend)(actions, firstSel, pageSize, [self hideListHandlerForState:state]);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSTGRequestTimeout * 2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [state finishWithError:STGError(5, @"Reading your Hide Story From list timed out")];
            });
        } @catch (NSException *e) {
            STGLog(@"fetchHideList threw: %@", e);
            [state finishWithError:STGError(6, @"Could not read your Hide Story From list")];
        }
    });
}

+ (void)updateHideListBlocking:(NSArray<NSString *> *)blockPKs unblocking:(NSArray<NSString *> *)unblockPKs
                    completion:(void (^)(NSError *))completion {
    NSMutableDictionary *statuses = [NSMutableDictionary dictionary];
    for (NSString *pk in unblockPKs) statuses[pk] = @"unblock";
    for (NSString *pk in blockPKs) statuses[pk] = @"block"; // hiding wins if a pk is in both
    if (!statuses.count) { STGOnMain(^{ if (completion) completion(nil); }); return; }
    STGLog(@"hide list update: block %lu, unblock %lu", (unsigned long)blockPKs.count, (unsigned long)unblockPKs.count);
    NSString *path = @"friendships/set_reel_block_status/";
    // Format 1: signed JSON body with a nested object (the format the app itself uses).
    [self requestPath:path post:YES params:@{@"source": @"settings", @"user_block_statuses": statuses} signedBody:YES completion:^(NSDictionary *json, NSError *error) {
        if (!error && [json[@"status"] isEqual:@"ok"]) { if (completion) completion(nil); return; }
        STGLog(@"hide list update (signed) failed: %@ %@", error.localizedDescription, json[@"message"]);
        // Format 2: plain form body with the statuses as a JSON string.
        NSData *data = [NSJSONSerialization dataWithJSONObject:statuses options:0 error:nil];
        NSString *encoded = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
        [self requestPath:path post:YES params:@{@"source": @"settings", @"user_block_statuses": encoded} signedBody:NO completion:^(NSDictionary *json2, NSError *error2) {
            if (!error2 && [json2[@"status"] isEqual:@"ok"]) { if (completion) completion(nil); return; }
            STGLog(@"hide list update (form) failed: %@ %@", error2.localizedDescription, json2[@"message"]);
            if (completion) completion(error2 ?: error ?: STGError(3, @"Instagram rejected the hide list update"));
        }];
    }];
}

#pragma mark - followers / following

+ (void)fetchListPath:(NSString *)path maxID:(NSString *)maxID page:(NSInteger)page
                 into:(NSMutableArray<STGUser *> *)all seen:(NSMutableSet<NSString *> *)seen
           completion:(void (^)(NSArray<STGUser *> *, NSError *))completion {
    NSMutableDictionary *params = [@{@"count": @"200"} mutableCopy];
    if (maxID.length) params[@"max_id"] = maxID;
    [self requestPath:path post:NO params:params signedBody:NO completion:^(NSDictionary *json, NSError *error) {
        // A partial list is worse than an error for "All my followers", so only succeed when complete.
        if (error) { if (completion) completion(nil, error); return; }
        NSArray *users = [json[@"users"] isKindOfClass:[NSArray class]] ? json[@"users"] : @[];
        for (NSDictionary *d in users) {
            STGUser *u = [STGUser userWithDictionary:d];
            if (u && ![seen containsObject:u.pk]) { [seen addObject:u.pk]; [all addObject:u]; }
        }
        id next = json[@"next_max_id"];
        if ([next isKindOfClass:[NSNumber class]]) next = [next stringValue];
        BOOL more = [next isKindOfClass:[NSString class]] && [next length] && users.count > 0;
        if (more && (all.count >= kSTGMaxListUsers || page >= 60)) {
            if (completion) completion(nil, STGError(7, @"This list is too large to load"));
        } else if (more) {
            [self fetchListPath:path maxID:next page:page + 1 into:all seen:seen completion:completion];
        } else if (completion) {
            completion(all, nil);
        }
    }];
}

+ (void)fetchUserList:(BOOL)following completion:(void (^)(NSArray<STGUser *> *, NSError *))completion {
    NSString *pk = [self currentPK];
    if (!pk) { STGOnMain(^{ if (completion) completion(nil, STGError(1, @"Not logged in yet")); }); return; }
    NSString *path = [NSString stringWithFormat:@"friendships/%@/%@/", pk, following ? @"following" : @"followers"];
    [self fetchListPath:path maxID:nil page:0 into:[NSMutableArray array] seen:[NSMutableSet set] completion:completion];
}

#pragma mark - own stories

+ (void)fetchActiveStoryCount:(void (^)(NSInteger, NSError *))completion {
    NSString *pk = [self currentPK];
    if (!pk) { STGOnMain(^{ if (completion) completion(0, STGError(1, @"Not logged in yet")); }); return; }
    [self requestPath:[NSString stringWithFormat:@"feed/user/%@/story/", pk] post:NO params:nil signedBody:NO completion:^(NSDictionary *json, NSError *error) {
        if (error) { if (completion) completion(0, error); return; }
        NSDictionary *reel = [json[@"reel"] isKindOfClass:[NSDictionary class]] ? json[@"reel"] : nil;
        NSArray *items = [reel[@"items"] isKindOfClass:[NSArray class]] ? reel[@"items"] : @[];
        if (completion) completion((NSInteger)items.count, nil);
    }];
}

@end
