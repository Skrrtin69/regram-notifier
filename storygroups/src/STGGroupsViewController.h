// StoryGroups - settings screens: groups list, group detail, people picker, share-screen picker.
#import "STGUI.h"
@class STGGroup, STGUser;

/// "Story Groups" settings root: on/off toggle, groups, what is currently hidden, options.
@interface STGGroupsViewController : STGTableViewController
@end

/// People who never see any story: Instagram's own Hide Story From list, read live.
@interface STGAlwaysHiddenViewController : STGTableViewController
@end

/// One group: rename, members, delete.
@interface STGGroupDetailViewController : STGTableViewController
- (instancetype)initWithGroupID:(NSString *)groupID;
@end

/// Searchable multi-select picker over the account's following / followers lists.
@interface STGUserPickerViewController : STGTableViewController
- (instancetype)initWithSelected:(NSArray<STGUser *> *)selected completion:(void (^)(NSArray<STGUser *> *selected))completion;
@end

/// The picker shown from the story share screen: None / All my followers / groups.
@interface STGSharePickerViewController : STGTableViewController
+ (void)presentFrom:(UIViewController *)presenter;
@end
