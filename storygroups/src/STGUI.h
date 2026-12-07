// StoryGroups - shared UI pieces: theme (Regram-matched when Regram is present), cells, HUD.
#import "STGCommon.h"
@class STGUser;

/// Colours and fonts for every StoryGroups screen. Read from Regram's settings appearance when
/// Regram is loaded (read-only), otherwise defaults that match Regram's dark inset-grouped look.
@interface STGTheme : NSObject
+ (STGTheme *)current;
@property (nonatomic, strong) UIColor *background;
@property (nonatomic, strong) UIColor *cellBackground;
@property (nonatomic, strong) UIColor *titleColor;
@property (nonatomic, strong) UIColor *detailColor;
@property (nonatomic, strong) UIColor *separatorColor;
@property (nonatomic, strong) UIColor *tintColor;
@property (nonatomic, strong) UIColor *destructiveColor;
@property (nonatomic, strong) UIColor *switchOnColor;
@property (nonatomic, strong) UIFont *titleFont;
@property (nonatomic, strong) UIFont *subtitleFont;
@property (nonatomic) BOOL fromRegram;
@end

/// Base table screen: inset-grouped, themed, with helpers to build Regram-style rows.
@interface STGTableViewController : UITableViewController
- (UITableViewCell *)rowWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol;
- (void)styleCell:(UITableViewCell *)cell;
- (void)reload;
@end

/// Person row with a round profile picture.
@interface STGUserCell : UITableViewCell
- (void)configureWithUser:(STGUser *)user theme:(STGTheme *)theme;
@end

@interface STGHUD : NSObject
+ (void)showWithText:(NSString *)text;
+ (void)hide;
@end

/// Opens the Story Groups settings in their own navigation sheet (standalone mode).
void STGPresentSettingsFrom(UIViewController *presenter);
void STGShowAlert(UIViewController *presenter, NSString *title, NSString *message);
