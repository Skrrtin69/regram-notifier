#import "STGUI.h"
#import "STGModel.h"
#import "STGGroupsViewController.h"

#pragma mark - theme

static UIColor *STGDynamic(UIColor *light, UIColor *dark) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        return tc.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
    }];
}

static UIColor *STGRGB(CGFloat r, CGFloat g, CGFloat b) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1];
}

@implementation STGTheme

+ (STGTheme *)defaults {
    STGTheme *t = [STGTheme new];
    t.background = STGDynamic([UIColor systemGroupedBackgroundColor], STGRGB(11, 14, 19));
    t.cellBackground = STGDynamic([UIColor secondarySystemGroupedBackgroundColor], STGRGB(28, 31, 37));
    t.titleColor = [UIColor labelColor];
    t.detailColor = [UIColor secondaryLabelColor];
    t.separatorColor = STGDynamic([UIColor separatorColor], STGRGB(44, 47, 54));
    t.tintColor = STGDynamic(STGRGB(0, 100, 224), STGRGB(108, 124, 255));
    t.destructiveColor = [UIColor systemRedColor];
    t.switchOnColor = nil; // system default
    t.titleFont = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    t.subtitleFont = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    return t;
}

/// Read-only: asks Regram's settings host for its appearance. Any missing class/selector just
/// leaves the default in place.
+ (void)applyRegramAppearanceTo:(STGTheme *)t {
    @try {
        Class hostClass = NSClassFromString(@"RGSettingsHost");
        if (!hostClass || ![hostClass respondsToSelector:NSSelectorFromString(@"shared")]) return;
        id host = ((id (*)(id, SEL))objc_msgSend)(hostClass, NSSelectorFromString(@"shared"));
        id appearance = STGGet(host, @"settingsAppearance");
        if (!appearance) return;
        UIColor *(^color)(NSString *) = ^UIColor *(NSString *sel) {
            id v = STGGet(appearance, sel);
            return [v isKindOfClass:[UIColor class]] ? v : nil;
        };
        UIFont *(^font)(NSString *) = ^UIFont *(NSString *sel) {
            id v = STGGet(appearance, sel);
            return [v isKindOfClass:[UIFont class]] ? v : nil;
        };
        UIColor *c;
        if ((c = color(@"resolvedTableBackgroundColor"))) { t.background = c; t.fromRegram = YES; }
        if ((c = color(@"resolvedCellBackgroundColor"))) t.cellBackground = c;
        if ((c = color(@"resolvedTitleTextColor"))) t.titleColor = c;
        if ((c = color(@"resolvedDetailTextColor"))) t.detailColor = c;
        if ((c = color(@"resolvedSeparatorColor"))) t.separatorColor = c;
        if ((c = color(@"resolvedTableTintColor"))) t.tintColor = c;
        if ((c = color(@"resolvedDestructiveColor"))) t.destructiveColor = c;
        if ((c = color(@"resolvedSwitchOnTintColor"))) t.switchOnColor = c;
        UIFont *f;
        if ((f = font(@"resolvedTitleFont"))) t.titleFont = f;
        if ((f = font(@"resolvedSubtitleFont"))) t.subtitleFont = f;
    } @catch (NSException *e) {
        STGLog(@"theme: Regram appearance unavailable (%@), using defaults", e.name);
    }
}

+ (STGTheme *)current {
    STGTheme *t = [self defaults];
    [self applyRegramAppearanceTo:t];
    return t;
}

@end

#pragma mark - image loading

@interface STGImageLoader : NSObject
+ (void)loadURL:(NSString *)url into:(UIImageView *)view;
@end

@implementation STGImageLoader

+ (NSCache *)cache {
    static NSCache *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSCache new]; c.countLimit = 600; });
    return c;
}

+ (void)loadURL:(NSString *)urlString into:(UIImageView *)view {
    static char kURLKey;
    objc_setAssociatedObject(view, &kURLKey, urlString, OBJC_ASSOCIATION_COPY_NONATOMIC);
    view.image = [UIImage systemImageNamed:@"person.crop.circle.fill"];
    if (!urlString.length) return;
    UIImage *cached = [[self cache] objectForKey:urlString];
    if (cached) { view.image = cached; return; }
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return;
    __weak UIImageView *weakView = view;
    [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, __unused NSURLResponse *r, __unused NSError *e) {
        UIImage *img = data.length ? [UIImage imageWithData:data] : nil;
        if (!img) return;
        [[self cache] setObject:img forKey:urlString];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *v = weakView;
            if (v && [objc_getAssociatedObject(v, &kURLKey) isEqualToString:urlString]) v.image = img;
        });
    }] resume];
}

@end

#pragma mark - cells

@implementation STGUserCell {
    UIImageView *_avatar;
    UILabel *_name;
    UILabel *_detail;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier])) {
        _avatar = [UIImageView new];
        _avatar.contentMode = UIViewContentModeScaleAspectFill;
        _avatar.clipsToBounds = YES;
        _avatar.layer.cornerRadius = 20;
        _avatar.tintColor = [UIColor tertiaryLabelColor];
        _name = [UILabel new];
        _detail = [UILabel new];
        for (UIView *v in @[_avatar, _name, _detail]) {
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [self.contentView addSubview:v];
        }
        UILayoutGuide *m = self.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_avatar.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [_avatar.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_avatar.widthAnchor constraintEqualToConstant:40],
            [_avatar.heightAnchor constraintEqualToConstant:40],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:58],
            [_name.leadingAnchor constraintEqualToAnchor:_avatar.trailingAnchor constant:12],
            [_name.trailingAnchor constraintLessThanOrEqualToAnchor:m.trailingAnchor],
            [_name.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
            [_detail.leadingAnchor constraintEqualToAnchor:_name.leadingAnchor],
            [_detail.trailingAnchor constraintLessThanOrEqualToAnchor:m.trailingAnchor],
            [_detail.topAnchor constraintEqualToAnchor:_name.bottomAnchor constant:2],
            [_detail.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10],
        ]];
    }
    return self;
}

- (void)configureWithUser:(STGUser *)user theme:(STGTheme *)theme {
    _name.text = user.username.length ? user.username : [NSString stringWithFormat:@"User %@", user.pk];
    _name.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    _name.textColor = theme.titleColor;
    _detail.text = user.fullName.length ? user.fullName : @" ";
    _detail.font = theme.subtitleFont;
    _detail.textColor = theme.detailColor;
    UIBackgroundConfiguration *bg = [UIBackgroundConfiguration listGroupedCellConfiguration];
    bg.backgroundColor = theme.cellBackground;
    self.backgroundConfiguration = bg;
    self.tintColor = theme.tintColor;
    [STGImageLoader loadURL:user.picURL into:_avatar];
}

@end

#pragma mark - base table

@implementation STGTableViewController

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.tableView registerClass:[STGUserCell class] forCellReuseIdentifier:@"user"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56;
    [self applyTheme];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(storeChanged) name:STGStoreDidChangeNotification object:nil];
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)applyTheme {
    STGTheme *t = [STGTheme current];
    self.view.backgroundColor = t.background;
    self.tableView.backgroundColor = t.background;
    self.tableView.separatorColor = t.separatorColor;
    self.view.tintColor = t.tintColor;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
    [self reload];
}

- (void)storeChanged { if (self.isViewLoaded && self.view.window) [self reload]; }

- (void)reload { [self.tableView reloadData]; }

- (void)styleCell:(UITableViewCell *)cell {
    STGTheme *t = [STGTheme current];
    UIBackgroundConfiguration *bg = [UIBackgroundConfiguration listGroupedCellConfiguration];
    bg.backgroundColor = t.cellBackground;
    cell.backgroundConfiguration = bg;
    cell.tintColor = t.tintColor;
}

- (UITableViewCell *)rowWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol {
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:@"row"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"row"];
    STGTheme *t = [STGTheme current];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = title;
    c.textProperties.font = t.titleFont;
    c.textProperties.color = t.titleColor;
    c.secondaryText = subtitle;
    c.secondaryTextProperties.font = t.subtitleFont;
    c.secondaryTextProperties.color = t.detailColor;
    c.textToSecondaryTextVerticalPadding = 3;
    if (symbol.length) {
        c.image = [UIImage systemImageNamed:symbol];
        c.imageProperties.tintColor = t.titleColor;
        c.imageProperties.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightRegular];
        c.imageProperties.reservedLayoutSize = CGSizeMake(28, 28);
        c.imageToTextPadding = 14;
    }
    c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, c.directionalLayoutMargins.leading, 12, c.directionalLayoutMargins.trailing);
    cell.contentConfiguration = c;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    [self styleCell:cell];
    return cell;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = [STGTheme current].detailColor;
    }
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = [STGTheme current].detailColor;
    }
}

@end

#pragma mark - HUD

@implementation STGHUD

static UIView *stg_hudView;

+ (void)showWithText:(NSString *)text {
    STGOnMain(^{
        [self hide];
        UIWindow *window = STGKeyWindow();
        if (!window) return;
        UIView *dim = [[UIView alloc] initWithFrame:window.bounds];
        dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
        UIVisualEffectView *box = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
        box.layer.cornerRadius = 14;
        box.clipsToBounds = YES;
        box.translatesAutoresizingMaskIntoConstraints = NO;
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.color = [UIColor whiteColor];
        [spinner startAnimating];
        UILabel *label = [UILabel new];
        label.text = text;
        label.textColor = [UIColor whiteColor];
        label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        label.numberOfLines = 0;
        label.textAlignment = NSTextAlignmentCenter;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, label]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 10;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [box.contentView addSubview:stack];
        [dim addSubview:box];
        [NSLayoutConstraint activateConstraints:@[
            [box.centerXAnchor constraintEqualToAnchor:dim.centerXAnchor],
            [box.centerYAnchor constraintEqualToAnchor:dim.centerYAnchor],
            [box.widthAnchor constraintLessThanOrEqualToConstant:260],
            [stack.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:18],
            [stack.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-18],
            [stack.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:22],
            [stack.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-22],
        ]];
        [window addSubview:dim];
        stg_hudView = dim;
    });
}

+ (void)hide {
    STGOnMain(^{
        [stg_hudView removeFromSuperview];
        stg_hudView = nil;
    });
}

@end

#pragma mark - presentation helpers

void STGShowAlert(UIViewController *presenter, NSString *title, NSString *message) {
    STGOnMain(^{
        UIViewController *from = presenter ?: STGTopViewController();
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [from presentViewController:a animated:YES completion:nil];
    });
}

@interface STGSettingsNavigationController : UINavigationController
@end

@implementation STGSettingsNavigationController
- (void)stg_close { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

void STGPresentSettingsFrom(UIViewController *presenter) {
    STGOnMain(^{
        UIViewController *from = presenter ?: STGTopViewController();
        if (!from) return;
        STGTheme *t = [STGTheme current];
        STGGroupsViewController *root = [STGGroupsViewController new];
        STGSettingsNavigationController *nav = [[STGSettingsNavigationController alloc] initWithRootViewController:root];
        UINavigationBarAppearance *bar = [UINavigationBarAppearance new];
        [bar configureWithOpaqueBackground];
        bar.backgroundColor = t.background;
        bar.shadowColor = [UIColor clearColor];
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: t.titleColor};
        nav.navigationBar.standardAppearance = bar;
        nav.navigationBar.scrollEdgeAppearance = bar;
        nav.navigationBar.tintColor = t.titleColor;
        nav.view.backgroundColor = t.background;
        root.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"xmark.circle.fill"]
                                                                                 style:UIBarButtonItemStylePlain target:nav action:@selector(stg_close)];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [from presentViewController:nav animated:YES completion:nil];
    });
}
