#import "STGGroupsViewController.h"
#import "STGModel.h"
#import "STGEngine.h"
#import "STGIG.h"

static NSString *STGPeople(NSUInteger n) {
    return [NSString stringWithFormat:@"%lu %@", (unsigned long)n, n == 1 ? @"person" : @"people"];
}

static NSString *STGDateString(NSDate *date) {
    if (!date) return @"";
    NSDateFormatter *f = [NSDateFormatter new];
    f.doesRelativeDateFormatting = YES;
    f.dateStyle = NSDateFormatterShortStyle;
    f.timeStyle = NSDateFormatterShortStyle;
    return [f stringFromDate:date];
}

static void STGPromptForName(UIViewController *from, NSString *title, NSString *current, void (^done)(NSString *name)) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = current;
        tf.placeholder = @"Group name";
        tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert = a;
    [a addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *act) {
        NSString *name = [weakAlert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name.length && done) done(name);
    }]];
    [from presentViewController:a animated:YES completion:nil];
}

#pragma mark - Groups root

typedef NS_ENUM(NSInteger, STGRootSection) { STGRootEnabled, STGRootGroups, STGRootAlways, STGRootHidden, STGRootOptions, STGRootCount };

@implementation STGGroupsViewController {
    NSArray<STGGroup *> *_groups;
    BOOL _togglingSwitch;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Story Groups";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
}

- (void)reload {
    if (_togglingSwitch) return; // let the switch finish its own animation instead of rebuilding its row
    _groups = [[STGStore shared] groups];
    [super reload];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Refresh the "Always Hidden" count from Instagram's list each time the screen is shown.
    __weak typeof(self) weakSelf = self;
    [[STGEngine shared] fetchAlwaysHidden:^(__unused NSArray *always, __unused NSArray *temporary, NSError *error) {
        if (!error) [weakSelf reload];
    }];
}

- (BOOL)showsHiddenSection {
    return [[STGEngine shared] hiddenByTweakCount] > 0 || [[STGEngine shared] activeEntries].count > 0;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return STGRootCount; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case STGRootEnabled: return 1;
        case STGRootGroups: return (NSInteger)_groups.count + 1;
        case STGRootAlways: return 1;
        case STGRootHidden: return [self showsHiddenSection] ? 2 : 0;
        case STGRootOptions: return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == STGRootGroups) return @"Groups";
    if (section == STGRootHidden && [self showsHiddenSection]) return @"Currently hiding";
    if (section == STGRootOptions) return @"Options";
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == STGRootEnabled) return @"Adds a group picker to the story share screen. Pick groups there and that story is hidden from them.";
    if (section == STGRootGroups) return @"People are saved by account ID, so a username change never breaks a group.";
    if (section == STGRootAlways) return @"People who never see any of your stories. This is Instagram's own Hide Story From list, so it stays in sync with Instagram's settings both ways.";
    if (section == STGRootHidden && [self showsHiddenSection]) return @"Only people Story Groups added are listed here. Anyone you hid yourself in Instagram is never touched.";
    if (section == STGRootOptions) return @"Instagram's Hide Story From list applies to your whole account. While a story is hidden from a group, your other active stories are hidden from them too. They are un-hidden when that story expires.";
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return (section == STGRootHidden && ![self showsHiddenSection]) ? CGFLOAT_MIN : UITableViewAutomaticDimension;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return (section == STGRootHidden && ![self showsHiddenSection]) ? CGFLOAT_MIN : UITableViewAutomaticDimension;
}

- (UISwitch *)switchOn:(BOOL)on action:(SEL)action {
    UISwitch *sw = [UISwitch new];
    sw.on = on;
    UIColor *tint = [STGTheme current].switchOnColor;
    if (tint) sw.onTintColor = tint;
    [sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    STGStore *store = [STGStore shared];
    STGTheme *t = [STGTheme current];
    UITableViewCell *cell = nil;
    switch (indexPath.section) {
        case STGRootEnabled: {
            cell = [self rowWithTitle:@"Enable Story Groups" subtitle:nil symbol:@"eye.slash"];
            cell.accessoryView = [self switchOn:store.enabled action:@selector(enabledChanged:)];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
        case STGRootGroups: {
            if (indexPath.row < (NSInteger)_groups.count) {
                STGGroup *g = _groups[indexPath.row];
                cell = [self rowWithTitle:g.name subtitle:STGPeople(g.members.count) symbol:@"person.2"];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            } else {
                cell = [self rowWithTitle:@"New Group" subtitle:nil symbol:@"plus.circle"];
                UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
                c.textProperties.color = t.tintColor;
                c.imageProperties.tintColor = t.tintColor;
                cell.contentConfiguration = c;
            }
            break;
        }
        case STGRootAlways: {
            NSInteger n = [[STGEngine shared] alwaysHiddenCount];
            cell = [self rowWithTitle:@"Always Hidden" subtitle:(n >= 0 ? STGPeople((NSUInteger)n) : @"Checking…") symbol:@"person.crop.circle.badge.minus"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        case STGRootHidden: {
            if (indexPath.row == 0) {
                NSUInteger n = [[STGEngine shared] hiddenByTweakCount];
                NSDate *until = [[STGEngine shared] latestExpiry];
                NSMutableArray *labels = [NSMutableArray array];
                for (NSDictionary *e in [[STGEngine shared] activeEntries]) if ([e[@"label"] length]) [labels addObject:e[@"label"]];
                NSString *sub = until ? [NSString stringWithFormat:@"Until %@%@", STGDateString(until), labels.count ? [@" · " stringByAppendingString:[labels componentsJoinedByString:@"; "]] : @""]
                                      : @"Waiting to be un-hidden";
                cell = [self rowWithTitle:[NSString stringWithFormat:@"%@ hidden by Story Groups", STGPeople(n)] subtitle:sub symbol:@"clock"];
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            } else {
                cell = [self rowWithTitle:@"Unhide Them Now" subtitle:nil symbol:@"eye"];
                UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
                c.textProperties.color = t.destructiveColor;
                c.imageProperties.tintColor = t.destructiveColor;
                cell.contentConfiguration = c;
            }
            break;
        }
        default: {
            cell = [self rowWithTitle:@"Confirm Before Posting" subtitle:@"Show who a story is hidden from first" symbol:@"checkmark.shield"];
            cell.accessoryView = [self switchOn:store.confirmBeforePosting action:@selector(confirmChanged:)];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
    }
    return cell;
}

- (void)enabledChanged:(UISwitch *)sw {
    _togglingSwitch = YES;
    [STGStore shared].enabled = sw.on;
    _togglingSwitch = NO;
}
- (void)confirmChanged:(UISwitch *)sw { [STGStore shared].confirmBeforePosting = sw.on; }

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == STGRootGroups) {
        if (indexPath.row < (NSInteger)_groups.count) {
            [self.navigationController pushViewController:[[STGGroupDetailViewController alloc] initWithGroupID:_groups[indexPath.row].identifier] animated:YES];
        } else {
            __weak typeof(self) weakSelf = self;
            STGPromptForName(self, @"New Group", @"", ^(NSString *name) {
                STGGroup *g = [[STGStore shared] createGroupNamed:name];
                [weakSelf reload];
                [weakSelf.navigationController pushViewController:[[STGGroupDetailViewController alloc] initWithGroupID:g.identifier] animated:YES];
            });
        }
    } else if (indexPath.section == STGRootAlways) {
        [self.navigationController pushViewController:[STGAlwaysHiddenViewController new] animated:YES];
    } else if (indexPath.section == STGRootHidden && indexPath.row == 1) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Unhide them now?"
                                                                   message:@"Everyone Story Groups hid will be able to see your active stories again, including the ones you hid from them. People you hid yourself stay hidden."
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        __weak typeof(self) weakSelf = self;
        [a addAction:[UIAlertAction actionWithTitle:@"Unhide" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *act) {
            [STGHUD showWithText:@"Updating hide list…"];
            [[STGEngine shared] releaseAll:^(NSError *error) {
                [STGHUD hide];
                [weakSelf reload];
                if (error) STGShowAlert(weakSelf, @"Couldn't update", [NSString stringWithFormat:@"%@\nStory Groups will keep trying in the background.", error.localizedDescription]);
            }];
        }]];
        [self presentViewController:a animated:YES completion:nil];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != STGRootGroups || indexPath.row >= (NSInteger)_groups.count) return nil;
    STGGroup *g = _groups[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Delete" handler:^(__unused UIContextualAction *a, __unused UIView *v, void (^done)(BOOL)) {
        [[STGStore shared] deleteGroup:g];
        [weakSelf reload];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del]];
}

@end

#pragma mark - Always hidden

@implementation STGAlwaysHiddenViewController {
    NSArray<STGUser *> *_always;
    NSArray<STGUser *> *_temporary;
    BOOL _loading;
    BOOL _loaded;
    NSString *_errorText;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Always Hidden";
    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(load) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self load]; // always re-read Instagram's list, so changes made in Instagram's settings appear here
}

- (void)load {
    if (_loading) return;
    _loading = YES;
    __weak typeof(self) weakSelf = self;
    [[STGEngine shared] fetchAlwaysHidden:^(NSArray<STGUser *> *always, NSArray<STGUser *> *temporary, NSError *error) {
        typeof(self) s = weakSelf;
        if (!s) return;
        s->_loading = NO;
        if (error) {
            s->_errorText = error.localizedDescription;
        } else {
            s->_errorText = nil;
            s->_loaded = YES;
            s->_always = always;
            s->_temporary = temporary;
        }
        [s.refreshControl endRefreshing];
        [s reload];
    }];
}

- (void)applyAdding:(NSArray<STGUser *> *)add removing:(NSArray<STGUser *> *)remove {
    if (!add.count && !remove.count) return;
    [STGHUD showWithText:@"Updating hide list…"];
    __weak typeof(self) weakSelf = self;
    [[STGEngine shared] updateAlwaysHiddenAdding:add removing:remove completion:^(NSError *error) {
        [STGHUD hide];
        if (error) STGShowAlert(weakSelf, @"Couldn't update", error.localizedDescription);
        [weakSelf load];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return _temporary.count ? 3 : 2; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return (NSInteger)_always.count;
    return (NSInteger)_temporary.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return _loaded ? [NSString stringWithFormat:@"Always hidden (%lu)", (unsigned long)_always.count] : @"Always hidden";
    if (section == 2) return [NSString stringWithFormat:@"Hidden for now by Story Groups (%lu)", (unsigned long)_temporary.count];
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"These people never see your stories. It is the same list as Instagram's Hide Story From setting: add or remove someone in either place and both show it.";
    if (section == 1) {
        if (_errorText) return [NSString stringWithFormat:@"Couldn't load the list: %@\nPull down to try again.", _errorText];
        if (!_loaded) return @"Loading…";
        return _always.count ? @"Swipe left on someone to unhide them." : @"Nobody is always hidden.";
    }
    return @"These people are hidden only until the story you hid from them expires. Tap someone to keep them hidden always.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    STGTheme *t = [STGTheme current];
    if (indexPath.section == 0) {
        UITableViewCell *cell = [self rowWithTitle:@"Add or Remove People" subtitle:@"From your followers and following" symbol:@"person.badge.plus"];
        UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
        c.textProperties.color = t.tintColor;
        c.imageProperties.tintColor = t.tintColor;
        cell.contentConfiguration = c;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    STGUserCell *cell = [tableView dequeueReusableCellWithIdentifier:@"user" forIndexPath:indexPath];
    [cell configureWithUser:(indexPath.section == 1 ? _always : _temporary)[indexPath.row] theme:t];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = indexPath.section == 2 ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    __weak typeof(self) weakSelf = self;
    if (indexPath.section == 0) {
        if (!_loaded) { STGShowAlert(self, @"Still loading", @"The list has not loaded yet. Try again in a moment."); return; }
        NSArray<STGUser *> *before = [_always copy];
        STGUserPickerViewController *picker = [[STGUserPickerViewController alloc] initWithSelected:before completion:^(NSArray<STGUser *> *selected) {
            NSMutableArray *add = [NSMutableArray array], *remove = [NSMutableArray array];
            for (STGUser *u in selected) if (![before containsObject:u]) [add addObject:u];
            for (STGUser *u in before) if (![selected containsObject:u]) [remove addObject:u];
            [weakSelf applyAdding:add removing:remove];
        }];
        [self.navigationController pushViewController:picker animated:YES];
    } else if (indexPath.section == 2 && indexPath.row < (NSInteger)_temporary.count) {
        STGUser *u = _temporary[indexPath.row];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Keep %@ hidden always?", u.username.length ? u.username : @"this person"]
                                                                   message:@"They will stay hidden after the current story expires."
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Keep Hidden" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *act) {
            [weakSelf applyAdding:@[u] removing:@[]];
        }]];
        [self presentViewController:a animated:YES completion:nil];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 1 || indexPath.row >= (NSInteger)_always.count) return nil;
    STGUser *u = _always[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *unhide = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Unhide" handler:^(__unused UIContextualAction *a, __unused UIView *v, void (^done)(BOOL)) {
        [weakSelf applyAdding:@[] removing:@[u]];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[unhide]];
}

@end

#pragma mark - Group detail

@implementation STGGroupDetailViewController {
    NSString *_groupID;
    STGGroup *_group;
}

- (instancetype)initWithGroupID:(NSString *)groupID {
    if ((self = [super init])) _groupID = [groupID copy];
    return self;
}

- (void)reload {
    _group = [[STGStore shared] groupWithIdentifier:_groupID];
    self.title = _group.name ?: @"Group";
    [super reload];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return _group ? 3 : 0; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 1) return (NSInteger)_group.members.count + 1;
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) return [NSString stringWithFormat:@"Members (%lu)", (unsigned long)_group.members.count];
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    STGTheme *t = [STGTheme current];
    if (indexPath.section == 0) {
        UITableViewCell *cell = [self rowWithTitle:_group.name subtitle:@"Tap to rename" symbol:@"pencil"];
        return cell;
    }
    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [self rowWithTitle:@"Add or Remove People" subtitle:@"From your followers and following" symbol:@"person.badge.plus"];
            UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
            c.textProperties.color = t.tintColor;
            c.imageProperties.tintColor = t.tintColor;
            cell.contentConfiguration = c;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        STGUserCell *cell = [tableView dequeueReusableCellWithIdentifier:@"user" forIndexPath:indexPath];
        [cell configureWithUser:_group.members[indexPath.row - 1] theme:t];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    UITableViewCell *cell = [self rowWithTitle:@"Delete Group" subtitle:nil symbol:@"trash"];
    UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
    c.textProperties.color = t.destructiveColor;
    c.imageProperties.tintColor = t.destructiveColor;
    cell.contentConfiguration = c;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    __weak typeof(self) weakSelf = self;
    NSString *groupID = _groupID;
    if (indexPath.section == 0) {
        STGPromptForName(self, @"Rename Group", _group.name, ^(NSString *name) {
            STGGroup *g = [[STGStore shared] groupWithIdentifier:groupID];
            if (!g) return;
            g.name = name;
            [[STGStore shared] saveGroup:g];
            [weakSelf reload];
        });
    } else if (indexPath.section == 1 && indexPath.row == 0) {
        STGUserPickerViewController *picker = [[STGUserPickerViewController alloc] initWithSelected:_group.members completion:^(NSArray<STGUser *> *selected) {
            STGGroup *g = [[STGStore shared] groupWithIdentifier:groupID];
            if (!g) return;
            g.members = [selected mutableCopy];
            [[STGStore shared] saveGroup:g];
            [weakSelf reload];
        }];
        [self.navigationController pushViewController:picker animated:YES];
    } else if (indexPath.section == 2) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Delete “%@”?", _group.name] message:nil preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *act) {
            STGGroup *g = [[STGStore shared] groupWithIdentifier:groupID];
            if (g) [[STGStore shared] deleteGroup:g];
            [weakSelf.navigationController popViewControllerAnimated:YES];
        }]];
        [self presentViewController:a animated:YES completion:nil];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 1 || indexPath.row == 0) return nil;
    STGUser *user = _group.members[indexPath.row - 1];
    NSString *groupID = _groupID;
    __weak typeof(self) weakSelf = self;
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Remove" handler:^(__unused UIContextualAction *a, __unused UIView *v, void (^done)(BOOL)) {
        STGGroup *g = [[STGStore shared] groupWithIdentifier:groupID];
        [g.members removeObject:user];
        if (g) [[STGStore shared] saveGroup:g];
        [weakSelf reload];
        done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del]];
}

@end

#pragma mark - People picker

@interface STGUserPickerViewController () <UISearchResultsUpdating>
@end

@implementation STGUserPickerViewController {
    NSMutableDictionary<NSString *, STGUser *> *_selected;
    NSMutableArray<NSString *> *_selectedOrder;
    void (^_completion)(NSArray<STGUser *> *);
    NSArray<STGUser *> *_lists[2]; // 0 following, 1 followers
    BOOL _loading[2];
    NSString *_errors[2];
    NSInteger _tab;                 // 0 following, 1 followers, 2 selected
    NSArray<STGUser *> *_visible;
    UISegmentedControl *_segments;
    UISearchController *_search;
    UIButton *_selectAll;
}

- (instancetype)initWithSelected:(NSArray<STGUser *> *)selected completion:(void (^)(NSArray<STGUser *> *))completion {
    if ((self = [super init])) {
        _selected = [NSMutableDictionary dictionary];
        _selectedOrder = [NSMutableArray array];
        for (STGUser *u in selected) { _selected[u.pk] = u; [_selectedOrder addObject:u.pk]; }
        _completion = [completion copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"People";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    _segments = [[UISegmentedControl alloc] initWithItems:@[@"Following", @"Followers", @"Selected"]];
    _segments.selectedSegmentIndex = 0;
    [_segments addTarget:self action:@selector(tabChanged) forControlEvents:UIControlEventValueChanged];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 86)];
    _segments.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:_segments];
    // Select All / Deselect All acts on what is currently listed (the tab, narrowed by the search).
    UIButtonConfiguration *allConfig = [UIButtonConfiguration plainButtonConfiguration];
    allConfig.contentInsets = NSDirectionalEdgeInsetsMake(6, 4, 6, 4);
    _selectAll = [UIButton buttonWithConfiguration:allConfig primaryAction:nil];
    _selectAll.translatesAutoresizingMaskIntoConstraints = NO;
    [_selectAll addTarget:self action:@selector(toggleSelectAll) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:_selectAll];
    [NSLayoutConstraint activateConstraints:@[
        [_segments.leadingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.leadingAnchor],
        [_segments.trailingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.trailingAnchor],
        [_segments.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [_selectAll.trailingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.trailingAnchor],
        [_selectAll.topAnchor constraintEqualToAnchor:_segments.bottomAnchor constant:6],
    ]];
    self.tableView.tableHeaderView = header;

    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.hidesNavigationBarDuringPresentation = NO;
    _search.searchBar.placeholder = @"Search username or name";
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    UIRefreshControl *refresh = [UIRefreshControl new];
    [refresh addTarget:self action:@selector(pulledToRefresh) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = refresh;

    for (NSInteger i = 0; i < 2; i++) {
        NSTimeInterval age = 0;
        NSArray *cached = [[STGStore shared] cachedUsersForList:(i == 0 ? @"following" : @"followers") age:&age];
        if (cached) _lists[i] = cached;
        if (!cached || age > 600) [self loadList:i];
    }
    [self updateSegmentTitles];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        CGRect f = header.frame;
        f.size.width = self.tableView.bounds.size.width;
        header.frame = f;
        self.tableView.tableHeaderView = header;
    }
}

- (void)loadList:(NSInteger)i {
    if (_loading[i]) return;
    _loading[i] = YES;
    _errors[i] = nil;
    __weak typeof(self) weakSelf = self;
    [STGIG fetchUserList:(i == 0) completion:^(NSArray<STGUser *> *users, NSError *error) {
        typeof(self) s = weakSelf;
        if (!s) return;
        s->_loading[i] = NO;
        if (error) {
            s->_errors[i] = error.localizedDescription;
        } else {
            s->_lists[i] = users;
            [[STGStore shared] setCachedUsers:users forList:(i == 0 ? @"following" : @"followers")];
            [[STGStore shared] refreshMembersFromUsers:users];
            // Keep already-selected people up to date too (renames, new pictures).
            for (STGUser *u in users) if (s->_selected[u.pk]) s->_selected[u.pk] = u;
        }
        [s.refreshControl endRefreshing];
        [s reload];
    }];
    [self reload];
}

- (void)pulledToRefresh {
    if (_tab < 2) [self loadList:_tab];
    else [self.refreshControl endRefreshing];
}

- (void)tabChanged {
    _tab = _segments.selectedSegmentIndex;
    [self reload];
}

- (void)updateSegmentTitles {
    [_segments setTitle:[NSString stringWithFormat:@"Selected (%lu)", (unsigned long)_selected.count] forSegmentAtIndex:2];
    [self updateSelectAllButton];
}

- (BOOL)allVisibleSelected {
    if (!_visible.count) return NO;
    for (STGUser *u in _visible) if (!_selected[u.pk]) return NO;
    return YES;
}

- (void)updateSelectAllButton {
    BOOL deselect = [self allVisibleSelected];
    NSString *title = deselect ? @"Deselect All" : @"Select All";
    if (_visible.count) title = [title stringByAppendingFormat:@" (%lu)", (unsigned long)_visible.count];
    UIButtonConfiguration *config = _selectAll.configuration;
    config.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]}];
    config.baseForegroundColor = [STGTheme current].tintColor;
    _selectAll.configuration = config;
    _selectAll.enabled = _visible.count > 0;
}

- (void)toggleSelectAll {
    if (!_visible.count) return;
    if ([self allVisibleSelected]) {
        for (STGUser *u in _visible) {
            [_selected removeObjectForKey:u.pk];
            [_selectedOrder removeObject:u.pk];
        }
    } else {
        for (STGUser *u in _visible) {
            if (_selected[u.pk]) continue;
            _selected[u.pk] = u;
            [_selectedOrder addObject:u.pk];
        }
    }
    [self reload];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController { [self reload]; }

- (void)reload {
    NSArray<STGUser *> *source;
    if (_tab == 2) {
        NSMutableArray *sel = [NSMutableArray array];
        for (NSString *pk in _selectedOrder) if (_selected[pk]) [sel addObject:_selected[pk]];
        source = sel;
    } else {
        source = _lists[_tab] ?: @[];
    }
    NSString *q = [_search.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
    if (q.length) {
        source = [source filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(STGUser *u, __unused NSDictionary *b) {
            return [u.username.lowercaseString containsString:q] || [u.fullName.lowercaseString containsString:q];
        }]];
    }
    _visible = source;
    [self updateSegmentTitles];
    [super reload];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)_visible.count; }

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (_tab == 2) return _visible.count ? nil : @"Nobody selected yet.";
    if (_loading[_tab] && !_lists[_tab].count) return @"Loading…";
    if (_errors[_tab]) return [NSString stringWithFormat:@"Couldn't load this list: %@\nPull down to try again.", _errors[_tab]];
    if (!_visible.count) return _search.searchBar.text.length ? @"No matches." : @"Nobody here.";
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    STGUserCell *cell = [tableView dequeueReusableCellWithIdentifier:@"user" forIndexPath:indexPath];
    STGUser *u = _visible[indexPath.row];
    [cell configureWithUser:u theme:[STGTheme current]];
    cell.accessoryType = _selected[u.pk] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    STGUser *u = _visible[indexPath.row];
    if (_selected[u.pk]) {
        [_selected removeObjectForKey:u.pk];
        [_selectedOrder removeObject:u.pk];
    } else {
        _selected[u.pk] = u;
        [_selectedOrder addObject:u.pk];
    }
    if (_tab == 2) {
        [self reload];
    } else {
        [self updateSegmentTitles];
        [tableView cellForRowAtIndexPath:indexPath].accessoryType = _selected[u.pk] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    }
}

- (void)done {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *pk in _selectedOrder) if (_selected[pk]) [out addObject:_selected[pk]];
    if (_completion) _completion(out);
    _search.active = NO;
    [self.navigationController popViewControllerAnimated:YES];
}

@end

#pragma mark - Share-screen picker

@implementation STGSharePickerViewController {
    NSArray<STGGroup *> *_groups;
    NSMutableOrderedSet<NSString *> *_selectedIDs;
    BOOL _followers;
}

+ (void)presentFrom:(UIViewController *)presenter {
    STGOnMain(^{
        UIViewController *from = presenter ?: STGTopViewController();
        if (!from) return;
        STGTheme *t = [STGTheme current];
        STGSharePickerViewController *vc = [STGSharePickerViewController new];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        UINavigationBarAppearance *bar = [UINavigationBarAppearance new];
        [bar configureWithOpaqueBackground];
        bar.backgroundColor = t.background;
        bar.shadowColor = [UIColor clearColor];
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: t.titleColor};
        nav.navigationBar.standardAppearance = bar;
        nav.navigationBar.scrollEdgeAppearance = bar;
        nav.navigationBar.tintColor = t.titleColor;
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        sheet.detents = @[[UISheetPresentationControllerDetent mediumDetent], [UISheetPresentationControllerDetent largeDetent]];
        sheet.prefersGrabberVisible = YES;
        [from presentViewController:nav animated:YES completion:nil];
    });
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Hide Story From";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Reset" style:UIBarButtonItemStylePlain target:self action:@selector(reset)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    STGStore *store = [STGStore shared];
    _selectedIDs = [NSMutableOrderedSet orderedSetWithArray:[store selectedGroupIDs]];
    _followers = [store selectAllFollowers];
    __weak typeof(self) weakSelf = self;
    [[STGEngine shared] refreshActiveStoryCount:^(__unused NSInteger count) { [weakSelf reload]; }];
}

- (void)reload {
    _groups = [[STGStore shared] groups];
    NSMutableSet *valid = [NSMutableSet set];
    for (STGGroup *g in _groups) [valid addObject:g.identifier];
    for (NSString *gid in [_selectedIDs.array copy]) if (![valid containsObject:gid]) [_selectedIDs removeObject:gid];
    [super reload];
}

- (void)persist {
    [[STGStore shared] setSelectedGroupIDs:_selectedIDs.array allFollowers:_followers];
}

- (void)reset {
    [_selectedIDs removeAllObjects];
    _followers = NO;
    [self persist];
}

- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (BOOL)isNone { return !_followers && _selectedIDs.count == 0; }

- (NSString *)summary {
    if ([self isNone]) return @"This story will be posted normally.";
    NSMutableArray *names = [NSMutableArray array];
    NSMutableSet *pks = [NSMutableSet set];
    BOOL uncounted = NO;
    if (_followers) {
        [names addObject:@"All my followers"];
        NSArray *cached = [[STGStore shared] cachedUsersForList:@"followers" age:NULL];
        if (!cached) uncounted = YES;
        for (STGUser *u in cached) [pks addObject:u.pk];
    }
    for (STGGroup *g in _groups) {
        if (![_selectedIDs containsObject:g.identifier]) continue;
        [names addObject:g.name];
        for (STGUser *u in g.members) [pks addObject:u.pk];
    }
    NSString *count = uncounted ? @"counted when you post" : [(_followers ? @"about " : @"") stringByAppendingString:STGPeople(pks.count)];
    NSString *summary = [NSString stringWithFormat:@"Hiding from: %@ (%@)", [names componentsJoinedByString:@", "], count];
    if (_followers) summary = [summary stringByAppendingString:@". None of your followers will see this story."];
    return summary;
}

- (NSString *)warnings {
    NSMutableArray *lines = [NSMutableArray array];
    NSInteger active = [[STGEngine shared] activeStoryCount];
    if (active > 0 && ![self isNone]) {
        [lines addObject:[NSString stringWithFormat:@"⚠️ You have %ld active %@. %@ will be hidden from these people too.", (long)active, active == 1 ? @"story" : @"stories", active == 1 ? @"It" : @"They"]];
    }
    NSUInteger held = [[STGEngine shared] hiddenByTweakCount];
    NSDate *until = [[STGEngine shared] latestExpiry];
    if (held > 0 && until) {
        [lines addObject:[NSString stringWithFormat:@"An earlier story is still hidden from %@ until %@. This story will be hidden from them as well.", STGPeople(held), STGDateString(until)]];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n\n"] : nil;
}

- (BOOL)showsReleaseRow { return [[STGEngine shared] hiddenByTweakCount] > 0; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return 1 + (NSInteger)_groups.count;
    return 1 + ([self showsReleaseRow] ? 1 : 0);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 1 ? @"Hide this story from" : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) return [self summary];
    if (section == 2) return [self warnings];
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    STGTheme *t = [STGTheme current];
    UITableViewCell *cell;
    if (indexPath.section == 0) {
        cell = [self rowWithTitle:@"None" subtitle:@"Post normally" symbol:@"eye"];
        cell.accessoryType = [self isNone] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            cell = [self rowWithTitle:@"All my followers" subtitle:@"Built from your followers list when you post" symbol:@"person.3"];
            cell.accessoryType = _followers ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        } else {
            STGGroup *g = _groups[indexPath.row - 1];
            cell = [self rowWithTitle:g.name subtitle:STGPeople(g.members.count) symbol:@"person.2"];
            cell.accessoryType = [_selectedIDs containsObject:g.identifier] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        }
    } else {
        if (indexPath.row == 0) {
            cell = [self rowWithTitle:@"Manage Groups" subtitle:(_groups.count ? nil : @"Create your first group") symbol:@"slider.horizontal.3"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else {
            cell = [self rowWithTitle:@"Unhide Earlier Groups Now" subtitle:@"Your earlier story becomes visible to them" symbol:@"eye.trianglebadge.exclamationmark"];
            UIListContentConfiguration *c = (UIListContentConfiguration *)cell.contentConfiguration;
            c.textProperties.color = t.destructiveColor;
            c.imageProperties.tintColor = t.destructiveColor;
            cell.contentConfiguration = c;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        [self reset];
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            _followers = !_followers;
        } else {
            NSString *gid = _groups[indexPath.row - 1].identifier;
            if ([_selectedIDs containsObject:gid]) [_selectedIDs removeObject:gid];
            else [_selectedIDs addObject:gid];
        }
        [self persist];
    } else if (indexPath.row == 0) {
        [self.navigationController pushViewController:[STGGroupsViewController new] animated:YES];
    } else {
        __weak typeof(self) weakSelf = self;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Unhide earlier groups now?"
                                                                   message:@"The story you hid from them becomes visible to them straight away. People you hid yourself stay hidden."
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Unhide" style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *act) {
            [STGHUD showWithText:@"Updating hide list…"];
            [[STGEngine shared] releaseAll:^(NSError *error) {
                [STGHUD hide];
                [weakSelf reload];
                if (error) STGShowAlert(weakSelf, @"Couldn't update", error.localizedDescription);
            }];
        }]];
        [self presentViewController:a animated:YES completion:nil];
    }
}

@end
