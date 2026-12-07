// StoryGroups - shared helpers. Every symbol in this tweak uses the STG prefix.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#define STG_PREFS_DOMAIN @"com.regramnotifier.storygroups"
#define STG_LOG_PREFIX   @"[StoryGroups]"

#ifdef __cplusplus
extern "C" {
#endif

/// Logs with the [StoryGroups] prefix (filter the syslog on it).
void STGLogLine(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
#define STGLog(...) STGLogLine(__VA_ARGS__)

/// Installs a hook only if the class and method exist. Returns NO (and logs) otherwise,
/// so a missing target after an Instagram/Regram update disables one feature instead of crashing.
BOOL STGHookInstance(NSString *className, SEL sel, IMP replacement, IMP *original);
BOOL STGHookClassMethod(NSString *className, SEL sel, IMP replacement, IMP *original);

/// <Instagram container>/Documents/StoryGroups (created on demand). Survives Instagram updates.
NSString *STGDataDirectory(void);

void STGOnMain(dispatch_block_t block);
UIWindow *STGKeyWindow(void);
UIViewController *STGTopViewController(void);

/// Calls a zero-argument selector returning an object, only if the target responds to it.
id STGGet(id target, NSString *selectorName);

NSError *STGError(NSInteger code, NSString *message);

#ifdef __cplusplus
}
#endif
