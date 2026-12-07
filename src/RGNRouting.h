// RegramNotifier tap routing: decide from a relayed notification's own text which page
// of Instagram a tap should open, and open it through Instagram's own URL handling
// from inside the process. App side only (never compiled into the extension).
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

NS_ASSUME_NONNULL_BEGIN

// Call once at load: records launch timing, writes routes.default.json for reference.
void RGNRoutingSetup(void);

// A relayed notification was tapped. Classifies it and, once the app is ready, opens the
// matching page. Safe to call twice for the same tap (both delegates may report it).
// Never throws; any failure leaves the app simply open, as before routing existed.
void RGNRouteTappedNotification(UNNotification *notification);

// A true/false setting from routes.json (or the built-in defaults). Cached for a few seconds.
BOOL RGNSettingBool(NSString *key, BOOL fallback);
NSString *RGNSettingString(NSString *key, NSString *fallback);
// Does a file or folder of this name exist in Documents/RegramNotifier? (the on-phone switches)
BOOL RGNSwitchFileExists(NSString *name);

NS_ASSUME_NONNULL_END
