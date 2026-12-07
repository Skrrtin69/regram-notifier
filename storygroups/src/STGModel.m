#import "STGModel.h"
#import "STGIG.h"

NSString *const STGStoreDidChangeNotification = @"STGStoreDidChangeNotification";

static NSString *STGString(id v) {
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
    if ([v isKindOfClass:[NSURL class]]) return [(NSURL *)v absoluteString];
    return nil;
}

@implementation STGUser

+ (instancetype)userWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *pk = STGString(dict[@"pk"]) ?: STGString(dict[@"pk_id"]) ?: STGString(dict[@"id"]);
    if (!pk.length) return nil;
    STGUser *u = [STGUser new];
    u.pk = pk;
    u.username = STGString(dict[@"username"]) ?: @"";
    u.fullName = STGString(dict[@"full_name"]) ?: STGString(dict[@"fullName"]) ?: @"";
    u.picURL = STGString(dict[@"profile_pic_url"]) ?: STGString(dict[@"picURL"]) ?: @"";
    return u;
}

+ (instancetype)userWithIGUser:(id)igUser {
    NSString *pk = STGString(STGGet(igUser, @"pk"));
    if (!pk.length) return nil;
    STGUser *u = [STGUser new];
    u.pk = pk;
    u.username = STGString(STGGet(igUser, @"username")) ?: @"";
    u.fullName = STGString(STGGet(igUser, @"fullName")) ?: @"";
    u.picURL = STGString(STGGet(igUser, @"profilePicURL")) ?: @"";
    return u;
}

- (NSDictionary *)dictionary {
    return @{@"pk": self.pk ?: @"", @"username": self.username ?: @"", @"fullName": self.fullName ?: @"", @"picURL": self.picURL ?: @""};
}

- (BOOL)isEqual:(id)object {
    return [object isKindOfClass:[STGUser class]] && [((STGUser *)object).pk isEqualToString:self.pk];
}

- (NSUInteger)hash { return self.pk.hash; }

@end

@implementation STGGroup

- (instancetype)init {
    if ((self = [super init])) _members = [NSMutableArray array];
    return self;
}

- (BOOL)containsPK:(NSString *)pk {
    for (STGUser *u in self.members) if ([u.pk isEqualToString:pk]) return YES;
    return NO;
}

@end

@implementation STGStore {
    NSMutableDictionary *_root;      // { version, accounts: { pk: {...} } }
    NSUserDefaults *_defaults;
    NSMutableDictionary *_listCache; // "<pk>/<list>" -> { time, users }
}

+ (instancetype)shared {
    static STGStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [STGStore new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _defaults = [[NSUserDefaults alloc] initWithSuiteName:STG_PREFS_DOMAIN] ?: [NSUserDefaults standardUserDefaults];
        [_defaults registerDefaults:@{@"enabled": @YES, @"confirmBeforePosting": @YES}];
        _listCache = [NSMutableDictionary dictionary];
        [self load];
    }
    return self;
}

#pragma mark - disk

- (NSString *)dataPath { return [STGDataDirectory() stringByAppendingPathComponent:@"data.json"]; }
- (NSString *)backupPath { return [STGDataDirectory() stringByAppendingPathComponent:@"data.json.bak"]; }

- (NSMutableDictionary *)readFile:(NSString *)path {
    @try {
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data.length) return nil;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if ([obj isKindOfClass:[NSMutableDictionary class]] && [obj[@"accounts"] isKindOfClass:[NSDictionary class]]) return obj;
    } @catch (NSException *e) {
        STGLog(@"store: exception reading %@: %@", path.lastPathComponent, e);
    }
    return nil;
}

- (void)load {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableDictionary *root = [self readFile:[self dataPath]];
    if (!root && [fm fileExistsAtPath:[self dataPath]]) {
        // Unreadable data file: keep it for inspection and fall back to the last good backup.
        NSString *bad = [[self dataPath] stringByAppendingFormat:@".corrupt-%ld", (long)[NSDate date].timeIntervalSince1970];
        [fm moveItemAtPath:[self dataPath] toPath:bad error:nil];
        STGLog(@"store: data.json was unreadable, moved aside to %@", bad.lastPathComponent);
        root = [self readFile:[self backupPath]];
        if (root) STGLog(@"store: restored from backup");
    }
    if (!root) root = [@{@"version": @1, @"accounts": [NSMutableDictionary dictionary]} mutableCopy];
    _root = root;
}

- (void)save {
    @try {
        NSError *err = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:_root options:NSJSONWritingPrettyPrinted error:&err];
        if (!data) { STGLog(@"store: serialize failed: %@", err); return; }
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *path = [self dataPath];
        if ([fm fileExistsAtPath:path]) {
            [fm removeItemAtPath:[self backupPath] error:nil];
            [fm copyItemAtPath:path toPath:[self backupPath] error:nil];
        }
        if (![data writeToFile:path options:NSDataWritingAtomic error:&err]) STGLog(@"store: write failed: %@", err);
    } @catch (NSException *e) {
        STGLog(@"store: exception saving: %@", e);
    }
}

- (void)didChange {
    [self save];
    [[NSNotificationCenter defaultCenter] postNotificationName:STGStoreDidChangeNotification object:self];
}

- (NSMutableDictionary *)account {
    NSString *pk = [STGIG currentPK] ?: @"_";
    NSMutableDictionary *accounts = _root[@"accounts"];
    if (![accounts isKindOfClass:[NSMutableDictionary class]]) {
        accounts = [NSMutableDictionary dictionary];
        _root[@"accounts"] = accounts;
    }
    NSMutableDictionary *acct = accounts[pk];
    if (![acct isKindOfClass:[NSMutableDictionary class]]) {
        acct = [NSMutableDictionary dictionary];
        accounts[pk] = acct;
    }
    return acct;
}

#pragma mark - prefs

- (BOOL)enabled { return [_defaults boolForKey:@"enabled"]; }
- (void)setEnabled:(BOOL)enabled {
    [_defaults setBool:enabled forKey:@"enabled"];
    [[NSNotificationCenter defaultCenter] postNotificationName:STGStoreDidChangeNotification object:self];
}
- (BOOL)confirmBeforePosting { return [_defaults boolForKey:@"confirmBeforePosting"]; }
- (void)setConfirmBeforePosting:(BOOL)v { [_defaults setBool:v forKey:@"confirmBeforePosting"]; }

#pragma mark - groups

- (NSMutableArray *)rawGroups {
    NSMutableDictionary *acct = [self account];
    NSMutableArray *groups = acct[@"groups"];
    if (![groups isKindOfClass:[NSMutableArray class]]) {
        groups = [NSMutableArray array];
        acct[@"groups"] = groups;
    }
    return groups;
}

- (STGGroup *)groupFromRaw:(NSDictionary *)raw {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    STGGroup *g = [STGGroup new];
    g.identifier = STGString(raw[@"id"]);
    g.name = STGString(raw[@"name"]) ?: @"Group";
    if (!g.identifier.length) return nil;
    for (NSDictionary *m in ([raw[@"members"] isKindOfClass:[NSArray class]] ? raw[@"members"] : @[])) {
        STGUser *u = [STGUser userWithDictionary:m];
        if (u && ![g containsPK:u.pk]) [g.members addObject:u];
    }
    return g;
}

- (NSArray<STGGroup *> *)groups {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *raw in [self rawGroups]) {
        STGGroup *g = [self groupFromRaw:raw];
        if (g) [out addObject:g];
    }
    return out;
}

- (STGGroup *)groupWithIdentifier:(NSString *)identifier {
    for (NSDictionary *raw in [self rawGroups]) {
        if ([raw isKindOfClass:[NSDictionary class]] && [STGString(raw[@"id"]) isEqualToString:identifier]) return [self groupFromRaw:raw];
    }
    return nil;
}

- (STGGroup *)createGroupNamed:(NSString *)name {
    STGGroup *g = [STGGroup new];
    g.identifier = [NSUUID UUID].UUIDString;
    g.name = name.length ? name : @"New Group";
    [self saveGroup:g];
    return g;
}

- (void)saveGroup:(STGGroup *)group {
    if (!group.identifier.length) return;
    NSMutableArray *members = [NSMutableArray array];
    for (STGUser *u in group.members) [members addObject:[u dictionary]];
    NSDictionary *raw = @{@"id": group.identifier, @"name": group.name ?: @"Group", @"members": members};
    NSMutableArray *groups = [self rawGroups];
    NSUInteger idx = NSNotFound;
    for (NSUInteger i = 0; i < groups.count; i++) {
        NSDictionary *g = groups[i];
        if ([g isKindOfClass:[NSDictionary class]] && [STGString(g[@"id"]) isEqualToString:group.identifier]) { idx = i; break; }
    }
    if (idx == NSNotFound) [groups addObject:raw];
    else groups[idx] = raw;
    [self didChange];
}

- (void)deleteGroup:(STGGroup *)group {
    NSMutableArray *groups = [self rawGroups];
    for (NSUInteger i = 0; i < groups.count; i++) {
        NSDictionary *g = groups[i];
        if ([g isKindOfClass:[NSDictionary class]] && [STGString(g[@"id"]) isEqualToString:group.identifier]) {
            [groups removeObjectAtIndex:i];
            break;
        }
    }
    NSMutableArray *ids = [[self selectedGroupIDs] mutableCopy];
    [ids removeObject:group.identifier];
    [self account][@"selectedGroupIDs"] = ids;
    [self didChange];
}

- (void)refreshMembersFromUsers:(NSArray<STGUser *> *)users {
    if (!users.count) return;
    NSMutableDictionary<NSString *, STGUser *> *byPK = [NSMutableDictionary dictionary];
    for (STGUser *u in users) byPK[u.pk] = u;
    BOOL changed = NO;
    NSMutableArray *groups = [self rawGroups];
    for (NSUInteger i = 0; i < groups.count; i++) {
        STGGroup *g = [self groupFromRaw:groups[i]];
        if (!g) continue;
        BOOL groupChanged = NO;
        for (STGUser *m in g.members) {
            STGUser *fresh = byPK[m.pk];
            if (!fresh) continue;
            if (fresh.username.length && ![fresh.username isEqualToString:m.username]) { m.username = fresh.username; groupChanged = YES; }
            if (fresh.fullName && ![fresh.fullName isEqualToString:m.fullName]) { m.fullName = fresh.fullName; groupChanged = YES; }
            if (fresh.picURL.length && ![fresh.picURL isEqualToString:m.picURL]) { m.picURL = fresh.picURL; groupChanged = YES; }
        }
        if (groupChanged) {
            NSMutableArray *members = [NSMutableArray array];
            for (STGUser *u in g.members) [members addObject:[u dictionary]];
            groups[i] = @{@"id": g.identifier, @"name": g.name, @"members": members};
            changed = YES;
        }
    }
    if (changed) [self didChange];
}

#pragma mark - selection

- (NSArray<NSString *> *)selectedGroupIDs {
    NSArray *ids = [self account][@"selectedGroupIDs"];
    if (![ids isKindOfClass:[NSArray class]]) return @[];
    // Drop IDs of groups that no longer exist.
    NSMutableArray *valid = [NSMutableArray array];
    for (id i in ids) if ([i isKindOfClass:[NSString class]] && [self groupWithIdentifier:i]) [valid addObject:i];
    return valid;
}

- (BOOL)selectAllFollowers { return [[self account][@"selectAllFollowers"] boolValue]; }

- (void)setSelectedGroupIDs:(NSArray<NSString *> *)ids allFollowers:(BOOL)followers {
    NSMutableDictionary *acct = [self account];
    acct[@"selectedGroupIDs"] = [ids ?: @[] mutableCopy];
    acct[@"selectAllFollowers"] = @(followers);
    [acct removeObjectForKey:@"selectEveryoneIFollow"]; // option removed in favour of "All my followers"
    [self didChange];
}

- (BOOL)selectionIsNone { return ![self selectAllFollowers] && [self selectedGroupIDs].count == 0; }

#pragma mark - ledger

- (NSArray<NSDictionary *> *)ledgerEntries {
    NSArray *e = [self account][@"ledger"];
    return [e isKindOfClass:[NSArray class]] ? [e copy] : @[];
}

- (void)setLedgerEntries:(NSArray<NSDictionary *> *)entries {
    [self account][@"ledger"] = [entries ?: @[] mutableCopy];
    [self didChange];
}

- (NSDictionary<NSString *, NSDictionary *> *)addedPKs {
    NSDictionary *a = [self account][@"added"];
    return [a isKindOfClass:[NSDictionary class]] ? [a copy] : @{};
}

- (void)setAddedPKs:(NSDictionary<NSString *, NSDictionary *> *)added {
    [self account][@"added"] = [added ?: @{} mutableCopy];
    [self didChange];
}

#pragma mark - list cache

- (NSString *)cachePathForList:(NSString *)list {
    return [STGDataDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"cache_%@_%@.json", [STGIG currentPK] ?: @"_", list]];
}

- (NSArray<STGUser *> *)cachedUsersForList:(NSString *)list age:(NSTimeInterval *)age {
    NSString *key = [NSString stringWithFormat:@"%@/%@", [STGIG currentPK] ?: @"_", list];
    NSDictionary *entry = _listCache[key];
    if (!entry) {
        @try {
            NSData *data = [NSData dataWithContentsOfFile:[self cachePathForList:list]];
            id obj = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if ([obj isKindOfClass:[NSDictionary class]] && [obj[@"users"] isKindOfClass:[NSArray class]]) {
                NSMutableArray *users = [NSMutableArray array];
                for (NSDictionary *d in obj[@"users"]) { STGUser *u = [STGUser userWithDictionary:d]; if (u) [users addObject:u]; }
                entry = @{@"time": obj[@"time"] ?: @0, @"users": users};
                _listCache[key] = entry;
            }
        } @catch (__unused NSException *e) {}
    }
    if (!entry) return nil;
    if (age) *age = [NSDate date].timeIntervalSince1970 - [entry[@"time"] doubleValue];
    return entry[@"users"];
}

- (void)setCachedUsers:(NSArray<STGUser *> *)users forList:(NSString *)list {
    if (!users) return;
    NSString *key = [NSString stringWithFormat:@"%@/%@", [STGIG currentPK] ?: @"_", list];
    NSNumber *now = @([NSDate date].timeIntervalSince1970);
    _listCache[key] = @{@"time": now, @"users": [users copy]};
    @try {
        NSMutableArray *raw = [NSMutableArray array];
        for (STGUser *u in users) [raw addObject:[u dictionary]];
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"time": now, @"users": raw} options:0 error:nil];
        [data writeToFile:[self cachePathForList:list] options:NSDataWritingAtomic error:nil];
    } @catch (__unused NSException *e) {}
}

@end
