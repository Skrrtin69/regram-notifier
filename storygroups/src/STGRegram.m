// StoryGroups - where the "Story Groups" settings entry lives.
//
// With Regram (verified on 7.2 and 7.3): one hook on -[RGSettings buildRootSchema]. The original
// schema is returned untouched except for one extra section holding a "Story Groups" row, built
// with Regram's own row classes so it looks native. Nothing of Regram's is modified or written.
//
// Without Regram (not installed, disabled in Choicy, or its classes changed): a button is added
// next to Instagram's own in "Settings and activity", and the same screens open standalone.
// The fallback hook is only installed when the Regram entry is not available, so the two tweaks
// never hook the same method while Regram is working.
#import "STGCommon.h"
#import "STGUI.h"
#import "STGGroupsViewController.h"

static IMP stg_orig_buildRootSchema;
static IMP stg_orig_settingsDidAppear;
static BOOL stg_regramEntryWorking;
static BOOL stg_fallbackInstalled;
static char kSTGBarButtonKey;

static void STGInstallFallbackEntry(void);

#pragma mark - Regram entry

static BOOL STGRegramClassesLookRight(void) {
    Class schema = NSClassFromString(@"FRSettingsSchema");
    Class section = NSClassFromString(@"FRSettingsSection");
    Class row = NSClassFromString(@"FRSettingsDisclosureRow");
    return schema && section && row
        && [schema respondsToSelector:NSSelectorFromString(@"schemaWithSections:")]
        && [schema instancesRespondToSelector:NSSelectorFromString(@"sections")]
        && [section respondsToSelector:NSSelectorFromString(@"sectionWithHeader:footer:rows:")]
        && [section instancesRespondToSelector:NSSelectorFromString(@"header")]
        && [row respondsToSelector:NSSelectorFromString(@"rowWithTitle:subtitle:selectionBlock:")];
}

/// Returns a new schema = Regram's sections + ours, or nil if anything looks unexpected.
static id STGSchemaWithEntry(id schema) {
    if (!schema || !STGRegramClassesLookRight()) return nil;
    Class schemaClass = NSClassFromString(@"FRSettingsSchema");
    Class sectionClass = NSClassFromString(@"FRSettingsSection");
    Class rowClass = NSClassFromString(@"FRSettingsDisclosureRow");
    if (![schema isKindOfClass:schemaClass]) return nil;
    NSArray *sections = STGGet(schema, @"sections");
    if (![sections isKindOfClass:[NSArray class]] || sections.count == 0) return nil;

    void (^open)(id) = ^(id controller) {
        @try {
            UIViewController *from = [controller isKindOfClass:[UIViewController class]] ? controller : nil;
            UINavigationController *nav = from.navigationController;
            if (nav) [nav pushViewController:[STGGroupsViewController new] animated:YES];
            else STGPresentSettingsFrom(from);
        } @catch (NSException *e) {
            STGLog(@"regram: opening Story Groups failed: %@", e);
        }
    };
    id row = ((id (*)(id, SEL, id, id, id))objc_msgSend)(rowClass, NSSelectorFromString(@"rowWithTitle:subtitle:selectionBlock:"),
                                                          @"Story Groups", @"Hide stories from saved groups", open);
    if (!row) return nil;
    if ([row respondsToSelector:NSSelectorFromString(@"setSymbolName:")])
        ((void (*)(id, SEL, id))objc_msgSend)(row, NSSelectorFromString(@"setSymbolName:"), @"eye.slash");
    if ([row respondsToSelector:NSSelectorFromString(@"setIdentifier:")])
        ((void (*)(id, SEL, id))objc_msgSend)(row, NSSelectorFromString(@"setIdentifier:"), @"com.regramnotifier.storygroups.entry");

    // Match Regram's header casing, and sit right after its "Instagram" section when there is one.
    NSUInteger insertAt = sections.count;
    BOOL upper = NO;
    for (NSUInteger i = 0; i < sections.count; i++) {
        id header = STGGet(sections[i], @"header");
        if (![header isKindOfClass:[NSString class]] || ![header length]) continue;
        if ([header isEqualToString:[header uppercaseString]]) upper = YES;
        if ([[header lowercaseString] isEqualToString:@"instagram"]) insertAt = i + 1;
    }
    NSString *title = upper ? @"ADD-ONS" : @"Add-ons";
    id section = ((id (*)(id, SEL, id, id, id))objc_msgSend)(sectionClass, NSSelectorFromString(@"sectionWithHeader:footer:rows:"), title, nil, @[row]);
    if (!section) return nil;
    if ([section respondsToSelector:NSSelectorFromString(@"setIdentifier:")])
        ((void (*)(id, SEL, id))objc_msgSend)(section, NSSelectorFromString(@"setIdentifier:"), @"com.regramnotifier.storygroups.section");
    NSMutableArray *combined = [sections mutableCopy];
    [combined insertObject:section atIndex:MIN(insertAt, combined.count)];
    return ((id (*)(id, SEL, id))objc_msgSend)(schemaClass, NSSelectorFromString(@"schemaWithSections:"), combined);
}

static id stg_buildRootSchema(id self, SEL _cmd) {
    id schema = ((id (*)(id, SEL))stg_orig_buildRootSchema)(self, _cmd);
    @try {
        id patched = STGSchemaWithEntry(schema);
        if (patched) {
            stg_regramEntryWorking = YES;
            return patched;
        }
        STGLog(@"regram: settings schema looks different, using the standalone entry instead");
    } @catch (NSException *e) {
        STGLog(@"regram: adding the settings entry failed (%@), using the standalone entry instead", e);
    }
    stg_regramEntryWorking = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ STGInstallFallbackEntry(); });
    return schema; // always hand Regram back its own schema if ours could not be built
}

#pragma mark - standalone entry

@interface STGSettingsButtonTarget : NSObject
+ (instancetype)shared;
- (void)open;
@end

@implementation STGSettingsButtonTarget
+ (instancetype)shared {
    static STGSettingsButtonTarget *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = [STGSettingsButtonTarget new]; });
    return t;
}
- (void)open { STGPresentSettingsFrom(STGTopViewController()); }
@end

static void stg_settingsDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))stg_orig_settingsDidAppear)(self, _cmd, animated);
    @try {
        if (stg_regramEntryWorking) return;
        UINavigationItem *item = self.navigationItem;
        UIBarButtonItem *mine = objc_getAssociatedObject(self, &kSTGBarButtonKey);
        NSArray *existing = item.rightBarButtonItems ?: @[];
        if (mine && [existing containsObject:mine]) return;
        if (!mine) {
            mine = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"eye.slash"] style:UIBarButtonItemStylePlain
                                                   target:[STGSettingsButtonTarget shared] action:@selector(open)];
            mine.accessibilityLabel = @"Story Groups";
            objc_setAssociatedObject(self, &kSTGBarButtonKey, mine, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // Append; whatever is already there (Instagram's or another tweak's button) stays.
        item.rightBarButtonItems = [existing arrayByAddingObject:mine];
    } @catch (NSException *e) {
        STGLog(@"standalone settings button failed: %@", e);
    }
}

static void STGInstallFallbackEntry(void) {
    if (stg_fallbackInstalled) return;
    for (NSString *name in @[@"_TtGC14Settings2Views27IGSettingsHostingControllerVS_19IGSettingScreenView_",
                             @"_TtGC14Settings2Views27IGSettingsHostingControllerV16IGSettings2Views19IGSettingScreenView_"]) {
        if (!NSClassFromString(name)) continue;
        if (STGHookInstance(name, @selector(viewDidAppear:), (IMP)stg_settingsDidAppear, &stg_orig_settingsDidAppear)) {
            stg_fallbackInstalled = YES;
            STGLog(@"standalone entry installed in Instagram's settings screen");
            return;
        }
    }
    STGLog(@"standalone entry: Instagram's settings screen class not found; Story Groups stays reachable from the story share picker");
}

#pragma mark - setup

BOOL STGRegramIsPresent(void) { return NSClassFromString(@"RGSettings") != nil; }

void STGInstallSettingsEntry(void) {
    if (STGRegramIsPresent() && STGRegramClassesLookRight()
        && STGHookInstance(@"RGSettings", NSSelectorFromString(@"buildRootSchema"), (IMP)stg_buildRootSchema, &stg_orig_buildRootSchema)) {
        stg_regramEntryWorking = YES; // confirmed (or revoked) the first time Regram builds its settings
        STGLog(@"regram detected: Story Groups entry will appear in Regram's settings");
        return;
    }
    STGLog(@"regram %@: using the standalone settings entry", STGRegramIsPresent() ? @"present but not compatible" : @"not loaded");
    STGInstallFallbackEntry();
}
