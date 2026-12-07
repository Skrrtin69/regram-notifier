// RegramNotifier Intents extension: the process iOS starts when Shortcuts runs
// "Post Regram Notification". It is a few hundred KB and never launches Instagram.
// A notification posted from an app extension belongs to the containing app, so it
// carries Regram's icon and name and a tap opens Regram.
#import "RGNCore.h"

@interface RGNIntentExtension : INExtension
@end

@implementation RGNIntentExtension

- (id)handlerForIntent:(INIntent *)intent {
    RGNLog(@"RegramNotifier " RGN_VERSION " (" RGN_FLAVOR " extension): handlerForIntent %@", NSStringFromClass([intent class]));
    if ([intent isKindOfClass:[RegramPostNotificationIntent class]]) return [RGNIntentHandler shared];
    return self;
}

@end
