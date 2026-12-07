// StoryGroups - Instagram story screens: picker controls and the "update hide list before posting" gate.
//
// Hook targets (Instagram 444.0.0), none of which Regram hooks:
//   IGStoryPostCaptureStoryPreview.IGCreationStoryPostCaptureFooterView
//       -layoutSubviews            add the "Hide from" pill above the composer footer
//       -storyButtonTapped         one-tap "Your story"
//       -favoritesButtonTapped     one-tap "Close Friends"
//   IGPrivateStoriesShareSheetViewController
//       -viewDidLayoutSubviews     add the "Hide story from" row to the Share sheet
//   IGDSBottomButtonsView
//       -_primaryButtonTapped:     the Share sheet's "Share" button (other screens pass straight through)
//   IGBlockActions.IGBlockActions  (observe only) manual hide/unhide in Instagram's own UI
// Every hook calls the original. If a target is missing, only that feature is skipped.
#import "STGCommon.h"
#import "STGModel.h"
#import "STGEngine.h"
#import "STGUI.h"
#import "STGGroupsViewController.h"

static char kSTGPillKey, kSTGRowKey;
static NSTimeInterval stg_approvedUntil;
static BOOL stg_gateBusy;
static NSTimeInterval stg_gateBusySince;
static __weak UIView *stg_lastFooter;

#pragma mark - gate

static void STGGateFailed(NSError *error, dispatch_block_t proceed) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Hide list not updated"
                                                               message:[NSString stringWithFormat:@"%@\n\nYour story has not been posted.", error.localizedDescription ?: @"Unknown error"]
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"Post Anyway (not hidden)" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *act) {
        if (proceed) proceed();
    }]];
    [STGTopViewController() presentViewController:a animated:YES completion:nil];
}

/// Runs `proceed` (the original tap handler) only once the hide list matches the selection.
static void STGGateStoryPost(dispatch_block_t proceed) {
    STGStore *store = [STGStore shared];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (!store.enabled || [store selectionIsNone] || now < stg_approvedUntil) { proceed(); return; }
    // A second tap while the first is still being handled is ignored, but never for longer than
    // 45 seconds, so a lost alert can not leave the post buttons dead.
    if (stg_gateBusy && now - stg_gateBusySince < 45) return;
    stg_gateBusy = YES;
    stg_gateBusySince = now;
    [STGHUD showWithText:@"Checking groups…"];
    [[STGEngine shared] resolveSelection:^(STGResolvedSelection *resolved, NSError *error) {
        [STGHUD hide];
        if (error) { stg_gateBusy = NO; STGGateFailed(error, proceed); return; }
        if (!resolved.users.count) { stg_gateBusy = NO; proceed(); return; } // selected groups are empty
        dispatch_block_t apply = ^{
            [STGHUD showWithText:@"Updating hide list…"];
            [[STGEngine shared] applyForNewStory:resolved completion:^(NSError *applyError) {
                [STGHUD hide];
                stg_gateBusy = NO;
                if (applyError) { STGGateFailed(applyError, proceed); return; }
                stg_approvedUntil = [NSDate date].timeIntervalSince1970 + 30;
                proceed();
            }];
        };
        if (!store.confirmBeforePosting) { apply(); return; }
        NSMutableString *message = [NSMutableString stringWithString:resolved.summary];
        NSInteger active = [[STGEngine shared] activeStoryCount];
        if (active > 0) {
            [message appendFormat:@"\n\nYour %ld active %@ will be hidden from them too.", (long)active, active == 1 ? @"story" : @"stories"];
        }
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Story Groups" message:message preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *act) { stg_gateBusy = NO; }]];
        [a addAction:[UIAlertAction actionWithTitle:@"Post" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *act) { apply(); }]];
        [STGTopViewController() presentViewController:a animated:YES completion:nil];
    }];
}

#pragma mark - picker controls

@interface STGPickerTarget : NSObject
+ (instancetype)shared;
- (void)openPicker;
@end

@implementation STGPickerTarget
+ (instancetype)shared {
    static STGPickerTarget *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = [STGPickerTarget new]; });
    return t;
}
- (void)openPicker { [STGSharePickerViewController presentFrom:STGTopViewController()]; }
@end

static NSString *STGPillTitle(void) {
    return [NSString stringWithFormat:@"Hide from: %@", [[STGEngine shared] shortSelectionTitle]];
}

static void STGEnsureComposerPill(UIView *footer) {
    UIView *host = footer.superview;
    UIButton *pill = objc_getAssociatedObject(footer, &kSTGPillKey);
    if (![STGStore shared].enabled || !host) {
        [pill removeFromSuperview];
        objc_setAssociatedObject(footer, &kSTGPillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (footer != stg_lastFooter) { // a new composer session
        stg_lastFooter = footer;
        stg_approvedUntil = 0;
        [[STGEngine shared] refreshActiveStoryCount:nil];
    }
    if (!pill) {
        UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.baseBackgroundColor = [UIColor colorWithWhite:0.12 alpha:0.78];
        config.baseForegroundColor = [UIColor whiteColor];
        config.image = [UIImage systemImageNamed:@"eye.slash.fill"];
        config.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
        config.imagePadding = 5;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 11, 6, 12);
        pill = [UIButton buttonWithConfiguration:config primaryAction:nil];
        pill.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        pill.accessibilityIdentifier = @"stg-composer-pill";
        [pill addTarget:[STGPickerTarget shared] action:@selector(openPicker) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(footer, &kSTGPillKey, pill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (pill.superview != host) [host addSubview:pill];
    UIButtonConfiguration *config = pill.configuration;
    NSString *title = STGPillTitle();
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}];
    BOOL active = ![[STGStore shared] selectionIsNone];
    config.baseBackgroundColor = active ? [UIColor colorWithRed:0.86 green:0.2 blue:0.27 alpha:0.92] : [UIColor colorWithWhite:0.12 alpha:0.78];
    pill.configuration = config;
    CGFloat maxWidth = MIN(230, host.bounds.size.width * 0.58);
    CGSize size = [pill sizeThatFits:CGSizeMake(maxWidth, 32)];
    size.width = MIN(size.width, maxWidth);
    size.height = 30;
    CGRect f = footer.frame;
    pill.frame = CGRectMake(CGRectGetMaxX(f) - size.width - 12, CGRectGetMinY(f) - size.height - 12, size.width, size.height);
    pill.hidden = footer.hidden || footer.alpha < 0.05;
    pill.alpha = footer.alpha;
    [host bringSubviewToFront:pill];
}

/// A row that looks like the Share sheet's own rows (44pt round icon, title, subtitle, chevron).
@interface STGShareRowControl : UIControl
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIView *iconCircle;
@end

@implementation STGShareRowControl
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _iconCircle = [[UIView alloc] initWithFrame:CGRectMake(16, 8, 44, 44)];
        _iconCircle.layer.cornerRadius = 22;
        _iconCircle.userInteractionEnabled = NO;
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"eye.slash.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]]];
        icon.tintColor = [UIColor whiteColor];
        icon.contentMode = UIViewContentModeCenter;
        icon.frame = _iconCircle.bounds;
        [_iconCircle addSubview:icon];
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.text = @"Hide story from";
        _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _subtitleLabel.font = [UIFont systemFontOfSize:14];
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = [UIColor labelColor];
        chevron.contentMode = UIViewContentModeCenter;
        chevron.tag = 77;
        for (UIView *v in @[_iconCircle, _titleLabel, _subtitleLabel, chevron]) { v.userInteractionEnabled = NO; [self addSubview:v]; }
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityIdentifier = @"stg-share-row";
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _iconCircle.frame = CGRectMake(16, (h - 44) / 2, 44, 44);
    _titleLabel.frame = CGRectMake(72, h / 2 - 18, w - 72 - 50, 18);
    _subtitleLabel.frame = CGRectMake(72, h / 2 + 1, w - 72 - 50, 18);
    [self viewWithTag:77].frame = CGRectMake(w - 16 - 24, (h - 24) / 2, 24, 24);
}
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.55 : 1.0;
}
@end

static UIView *STGFindSubview(UIView *root, Class cls, int depth) {
    if (!cls || depth > 4) return nil;
    for (UIView *v in root.subviews) {
        if ([v isKindOfClass:cls]) return v;
        UIView *found = STGFindSubview(v, cls, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void STGEnsureShareRow(UIViewController *vc) {
    UIView *view = vc.viewIfLoaded;
    if (!view) return;
    STGShareRowControl *row = objc_getAssociatedObject(vc, &kSTGRowKey);
    UIView *footer = STGFindSubview(view, NSClassFromString(@"IGDSBottomButtonsView"), 0);
    if (![STGStore shared].enabled || !footer) {
        [row removeFromSuperview];
        objc_setAssociatedObject(vc, &kSTGRowKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!row) {
        row = [[STGShareRowControl alloc] initWithFrame:CGRectZero];
        [row addTarget:[STGPickerTarget shared] action:@selector(openPicker) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(vc, &kSTGRowKey, row, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [[STGEngine shared] refreshActiveStoryCount:nil];
    }
    if (row.superview != view) [view addSubview:row];
    BOOL active = ![[STGStore shared] selectionIsNone];
    row.subtitleLabel.text = [[STGEngine shared] shortSelectionTitle];
    row.iconCircle.backgroundColor = active ? [UIColor colorWithRed:0.86 green:0.2 blue:0.27 alpha:1] : [UIColor colorWithWhite:0.5 alpha:0.35];
    row.accessibilityLabel = [NSString stringWithFormat:@"Hide story from, %@", row.subtitleLabel.text];
    CGRect ff = [footer convertRect:footer.bounds toView:view];
    row.frame = CGRectMake(0, CGRectGetMinY(ff) - 60, view.bounds.size.width, 60);
    row.backgroundColor = view.backgroundColor ?: [UIColor clearColor];
    [view bringSubviewToFront:row];
    // Keep Instagram's own rows scrollable above ours.
    UIScrollView *list = (UIScrollView *)STGFindSubview(view, [UICollectionView class], 0);
    if ([list isKindOfClass:[UIScrollView class]] && list.contentInset.bottom < 60) {
        UIEdgeInsets inset = list.contentInset;
        inset.bottom = 60;
        list.contentInset = inset;
    }
}

static void STGRefreshVisibleControls(void) {
    UIView *footer = stg_lastFooter;
    if (footer.window) STGEnsureComposerPill(footer);
    for (UIViewController *vc = STGKeyWindow().rootViewController; vc; vc = vc.presentedViewController) {
        NSMutableArray<UIViewController *> *stack = [NSMutableArray arrayWithObject:vc];
        NSInteger guard = 0;
        while (stack.count && guard++ < 200) {
            UIViewController *c = stack.lastObject;
            [stack removeLastObject];
            if (objc_getAssociatedObject(c, &kSTGRowKey) || [c isKindOfClass:NSClassFromString(@"IGPrivateStoriesShareSheetViewController")]) STGEnsureShareRow(c);
            [stack addObjectsFromArray:c.childViewControllers];
        }
    }
}

#pragma mark - hooks

static IMP stg_orig_footerLayout, stg_orig_storyTapped, stg_orig_favoritesTapped, stg_orig_shareSheetLayout, stg_orig_primaryTapped;
static IMP stg_orig_blockBulk, stg_orig_blockOne;

static void stg_footerLayout(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))stg_orig_footerLayout)(self, _cmd);
    @try { STGEnsureComposerPill(self); } @catch (NSException *e) { STGLog(@"composer pill failed: %@", e); }
}

static void stg_storyTapped(UIView *self, SEL _cmd) {
    @try {
        STGGateStoryPost(^{ if (self.window) ((void (*)(id, SEL))stg_orig_storyTapped)(self, _cmd); });
    } @catch (NSException *e) {
        STGLog(@"gate failed (%@), passing through", e);
        ((void (*)(id, SEL))stg_orig_storyTapped)(self, _cmd);
    }
}

static void stg_favoritesTapped(UIView *self, SEL _cmd) {
    @try {
        STGGateStoryPost(^{ if (self.window) ((void (*)(id, SEL))stg_orig_favoritesTapped)(self, _cmd); });
    } @catch (NSException *e) {
        STGLog(@"gate failed (%@), passing through", e);
        ((void (*)(id, SEL))stg_orig_favoritesTapped)(self, _cmd);
    }
}

static void stg_shareSheetLayout(UIViewController *self, SEL _cmd) {
    ((void (*)(id, SEL))stg_orig_shareSheetLayout)(self, _cmd);
    @try { STGEnsureShareRow(self); } @catch (NSException *e) { STGLog(@"share row failed: %@", e); }
}

static BOOL STGViewIsInStoryShareSheet(UIView *view) {
    Class sheet = NSClassFromString(@"IGPrivateStoriesShareSheetViewController");
    if (!sheet) return NO;
    for (UIResponder *r = view; r; r = r.nextResponder) if ([r isKindOfClass:sheet]) return YES;
    return NO;
}

static void stg_primaryTapped(UIView *self, SEL _cmd, id sender) {
    BOOL gate = NO;
    @try { gate = [STGStore shared].enabled && STGViewIsInStoryShareSheet(self); } @catch (__unused NSException *e) {}
    if (!gate) { ((void (*)(id, SEL, id))stg_orig_primaryTapped)(self, _cmd, sender); return; }
    @try {
        STGGateStoryPost(^{ if (self.window) ((void (*)(id, SEL, id))stg_orig_primaryTapped)(self, _cmd, sender); });
    } @catch (NSException *e) {
        STGLog(@"gate failed (%@), passing through", e);
        ((void (*)(id, SEL, id))stg_orig_primaryTapped)(self, _cmd, sender);
    }
}

static NSArray<NSString *> *STGPKsFromCollection(id collection) {
    NSMutableArray *out = [NSMutableArray array];
    if (![collection conformsToProtocol:@protocol(NSFastEnumeration)] || [collection isKindOfClass:[NSString class]]) return out;
    for (id item in collection) {
        if ([item isKindOfClass:[NSString class]]) [out addObject:item];
        else if ([item isKindOfClass:[NSNumber class]]) [out addObject:[item stringValue]];
    }
    return out;
}

static void stg_blockBulk(id self, SEL _cmd, id blocked, id unblocked, long source, long entryPoint, id completion) {
    @try {
        NSMutableArray *pks = [NSMutableArray arrayWithArray:STGPKsFromCollection(blocked)];
        [pks addObjectsFromArray:STGPKsFromCollection(unblocked)];
        [[STGEngine shared] noteManualChangeForPKs:pks];
    } @catch (__unused NSException *e) {}
    ((void (*)(id, SEL, id, id, long, long, id))stg_orig_blockBulk)(self, _cmd, blocked, unblocked, source, entryPoint, completion);
}

static void stg_blockOne(id self, SEL _cmd, id user, BOOL status, long source, id completion) {
    @try {
        id pk = STGGet(user, @"pk");
        if ([pk isKindOfClass:[NSNumber class]]) pk = [pk stringValue];
        if ([pk isKindOfClass:[NSString class]]) [[STGEngine shared] noteManualChangeForPKs:@[pk]];
    } @catch (__unused NSException *e) {}
    ((void (*)(id, SEL, id, BOOL, long, id))stg_orig_blockOne)(self, _cmd, user, status, source, completion);
}

void STGInstallStoryHooks(void) {
    NSString *footer = @"IGStoryPostCaptureStoryPreview.IGCreationStoryPostCaptureFooterView";
    BOOL pill = STGHookInstance(footer, @selector(layoutSubviews), (IMP)stg_footerLayout, &stg_orig_footerLayout);
    BOOL story = STGHookInstance(footer, NSSelectorFromString(@"storyButtonTapped"), (IMP)stg_storyTapped, &stg_orig_storyTapped);
    BOOL favorites = STGHookInstance(footer, NSSelectorFromString(@"favoritesButtonTapped"), (IMP)stg_favoritesTapped, &stg_orig_favoritesTapped);
    BOOL row = STGHookInstance(@"IGPrivateStoriesShareSheetViewController", @selector(viewDidLayoutSubviews), (IMP)stg_shareSheetLayout, &stg_orig_shareSheetLayout);
    BOOL share = STGHookInstance(@"IGDSBottomButtonsView", NSSelectorFromString(@"_primaryButtonTapped:"), (IMP)stg_primaryTapped, &stg_orig_primaryTapped);
    BOOL bulk = STGHookInstance(@"IGBlockActions.IGBlockActions", NSSelectorFromString(@"updateReelBlockStatusesWithBlockedReelUserPKs:unblockedReelUserPKs:source:entryPoint:completion:"), (IMP)stg_blockBulk, &stg_orig_blockBulk);
    BOOL one = STGHookInstance(@"IGBlockActions.IGBlockActions", NSSelectorFromString(@"updateReelBlockStatusForUser:blockStatus:source:completion:"), (IMP)stg_blockOne, &stg_orig_blockOne);
    STGLog(@"story hooks: composer pill=%d yourStory=%d closeFriends=%d shareRow=%d shareButton=%d manualWatch=%d/%d", pill, story, favorites, row, share, bulk, one);
#if STG_SIDELOAD
    // The three post buttons are where the hide list is applied. If Instagram changed one of
    // them, say so on screen: silently posting a story to people it should be hidden from is
    // the one failure this add-on must never have.
    if (!(story && favorites && share)) {
        NSString *missing = [NSString stringWithFormat:@"%@%@%@", story ? @"" : @"Your Story button. ",
                             favorites ? @"" : @"Close Friends button. ", share ? @"" : @"Share button in the share sheet. "];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            @try {
                UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Story Groups is not fully working"
                    message:[NSString stringWithFormat:@"This Instagram version changed: %@\n\nStories posted that way will NOT be hidden from your groups. Check the hide list by hand before posting.", missing]
                    preferredStyle:UIAlertControllerStyleAlert];
                [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [STGTopViewController() presentViewController:a animated:YES completion:nil];
            } @catch (__unused NSException *e) {}
        });
    }
#endif
    [[NSNotificationCenter defaultCenter] addObserverForName:STGStoreDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) {
        stg_approvedUntil = 0; // a changed selection must go through the gate again
        @try { STGRefreshVisibleControls(); } @catch (__unused NSException *e) {}
    }];
}
