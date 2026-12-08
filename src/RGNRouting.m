// RegramNotifier tap routing.
//
// All we know about a relayed notification is its Title, Subtitle and Body as text.
// Rules (data, see RGNDefaultRulesJSON below and Documents/RegramNotifier/routes.json)
// map that text to a route. Two principles are enforced in CODE, whatever the rules say:
//
//   1. STRUCTURE FIRST. A title shaped like a username means "direct message from that
//      user". For such a notification the body is the sender's own text and is NEVER
//      looked at, so nobody can steer the tap by what they write.
//   2. IN-PROCESS ONLY. The route is handed to Instagram's own app delegate
//      (application:openURL:options: or application:continueUserActivity:...). It is never
//      given to iOS: instagram:// and ig.me links would open the stock Instagram app.
//
// Kill switch: a file or folder named NO_ROUTING in Documents/RegramNotifier turns
// routing off (taps just open the app), no reinstall needed.
// Nothing here logs notification text: only rule names, route templates and lengths.
#import "RGNRouting.h"
#import "RGNCore.h"

#pragma mark - Default rules

// title: "username" | "appname" | "empty" | "other" | "nonuser" | "any"  (the title's shape)
// titleRegex: optional pattern the whole title must match (for fixed, app-written titles)
// body:  regular expression, case-insensitive; ignored (by code) when title is "username"
// route: "instagram://..."  -> application:openURL:options:
//        "https://..."      -> application:continueUserActivity: (as a universal link)
//        ""                 -> no navigation, the app just opens
//        {title} = the title; {1}..{9} = capture groups of body. Values are URL-encoded.
// The first matching rule wins. "actor" in a body = Instagram's own wording, which starts
// with the acting account's username, optionally after "[your_account] ". "more" is the
// only text allowed between that username and the keyword: " (Display Name)",
// ", other_user" and " and 3 others". It must stay this strict: free text there would let
// the quoted part of a comment ("x commented: ... started following you") pick the rule.
static NSString *RGNDefaultRulesJSON(void) {
    return @"{\n"
    "  \"version\": 1,\n"
    "  \"routing\": true,\n"
    "  \"badgeFromInstagram\": true,\n"
    "  \"forwardRegramNotifications\": true,\n"
    "  \"inAppMessages\": \"log\",\n"
    "  \"groupThreadRoute\": \"instagram://direct-thread?thread_id={threadId}\",\n"
    "  \"coldStartDelay\": 2.5,\n"
    "  \"warmDelay\": 0.7,\n"
    "  \"prefix\": \"^(?:\\\\[[^\\\\]]{1,40}\\\\]:?\\\\s*)?\",\n"
    "  \"actor\": \"([A-Za-z0-9._]{1,30})\",\n"
    "  \"more\": \"(?:\\\\s*\\\\([^)]{0,60}\\\\))?(?:,\\\\s*[A-Za-z0-9._]{1,30}){0,3}(?:\\\\s+and\\\\s+(?:\\\\d[\\\\d,.]*\\\\s+others?|[A-Za-z0-9._]{1,30}))?\",\n"
    "  \"rules\": [\n"
    "    {\"name\": \"dm\",              \"title\": \"username\", \"route\": \"https://ig.me/m/{title}\"},\n"
    "    {\"name\": \"follow_request\",  \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+requested to follow you\", \"route\": \"instagram://follow_requests\"},\n"
    "    {\"name\": \"follow_accepted\", \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+accepted your follow request\", \"route\": \"instagram://user?username={1}\"},\n"
    "    {\"name\": \"new_follower\",    \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+started following you\", \"route\": \"instagram://user?username={1}\"},\n"
    "    {\"name\": \"story_mention\",   \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+mentioned you in (?:their|a|his|her) story\", \"route\": \"https://ig.me/m/{1}\"},\n"
    "    {\"name\": \"story_reply\",     \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+(?:replied|reacted) to your story\", \"route\": \"https://ig.me/m/{1}\"},\n"
    "    {\"name\": \"story_like\",      \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+liked your story\", \"route\": \"instagram://news\"},\n"
    "    {\"name\": \"comment_like\",    \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+liked your comment\", \"route\": \"instagram://news\"},\n"
    "    {\"name\": \"comment\",         \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+(?:commented|replied to your comment)\", \"route\": \"instagram://news\"},\n"
    "    {\"name\": \"mention_or_tag\",  \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+(?:mentioned you|tagged you)\", \"route\": \"instagram://news\"},\n"
    "    {\"name\": \"post_like\",       \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+liked your (?:photo|video|post|reel|carousel)\", \"route\": \"instagram://news\"},\n"
    "    {\"name\": \"live\",            \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+(?:started a live video|is live)\", \"route\": \"instagram://user?username={1}\"},\n"
    "    {\"name\": \"returning_poster\", \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+posted for the first time in a while\", \"route\": \"instagram://user?username={1}\"},\n"
    "    {\"name\": \"new_post\", \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+just (?:shared|posted) \", \"route\": \"instagram://user?username={1}\"},\n"
    "    {\"name\": \"first_post\", \"title\": \"nonuser\", \"body\": \"{prefix}See {actor}['’]s first post\", \"route\": \"instagram://user?username={1}\"},\n"
    "    {\"name\": \"first_story\", \"title\": \"nonuser\", \"body\": \"{prefix}See {actor}['’]s first story\", \"route\": \"instagram://user?username={1}&launch_reel=1\"},\n"
    "    {\"name\": \"first_story\", \"title\": \"nonuser\", \"body\": \"{prefix}{actor}{more}\\\\s+posted their first story\", \"route\": \"instagram://user?username={1}&launch_reel=1\"},\n"
    "    {\"name\": \"missed_call\", \"title\": \"other\", \"titleRegex\": \"^Missed (?:audio|video) call$\", \"body\": \"^From {actor}\\\\s*$\", \"route\": \"https://ig.me/m/{1}\"},\n"
    "    {\"name\": \"message_request\", \"title\": \"nonuser\", \"body\": \"(?:wants to send you a message|message request)\", \"route\": \"instagram://direct-inbox\"},\n"
    "    {\"name\": \"group_or_other_chat\", \"title\": \"other\", \"route\": \"instagram://direct-inbox\"}\n"
    "  ]\n"
    "}\n";
}

#pragma mark - State

static CFAbsoluteTime gLaunchFinished = 0;   // when the app finished launching (0 = not yet)
static CFAbsoluteTime gLastActive = 0;       // when it last became active

static NSString *RGNRoutingDir(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"RegramNotifier"];
}

static NSDictionary *RGNParseRules(NSString *json, NSString *label) {
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    NSError *error = nil;
    id object = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
    if (![object isKindOfClass:[NSDictionary class]] || ![object[@"rules"] isKindOfClass:[NSArray class]]) {
        RGNLog(@"routing: %@ is not usable (%@)", label, error.localizedDescription ?: @"no \"rules\" list");
        return nil;
    }
    return object;
}

// routes.json in the add-on's folder replaces the built-in rules; if it is missing or broken
// the built-in ones are used. Read at every tap: an edited file takes effect at once.
static NSDictionary *RGNLoadRules(NSString **source) {
    NSString *path = [RGNRoutingDir() stringByAppendingPathComponent:@"routes.json"];
    NSString *custom = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (custom.length) {
        NSDictionary *rules = RGNParseRules(custom, @"routes.json");
        if (rules) { *source = @"routes.json"; return rules; }
    }
    *source = @"built-in rules";
    return RGNParseRules(RGNDefaultRulesJSON(), @"the built-in rules");
}

// With several accounts logged in, Instagram names the receiving one in square brackets at
// the start of the text. Reports differ on whether that is in the title or the body, so it is
// removed from the title here; the body patterns skip it through "prefix".
static NSString *RGNStripAccountPrefix(NSString *title) {
    NSString *t = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^\\[[^\\]]{1,40}\\]:?\\s*" options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:t options:0 range:NSMakeRange(0, t.length)];
    return m ? [t substringFromIndex:NSMaxRange(m.range)] : t;
}

static NSString *RGNTitleShape(NSString *title) {
    NSString *t = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return @"empty";
    // A notification without a title of its own may be reported with the app's name.
    NSString *appName = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if ([t caseInsensitiveCompare:@"Instagram"] == NSOrderedSame ||
        (appName.length && [t caseInsensitiveCompare:appName] == NSOrderedSame)) return @"appname";
    return RGNSenderFromTitle(t) ? @"username" : @"other";
}

static BOOL RGNShapeMatches(NSString *wanted, NSString *shape) {
    if (!wanted.length || [wanted isEqualToString:@"any"]) return YES;
    if ([wanted isEqualToString:@"nonuser"]) return ![shape isEqualToString:@"username"];
    return [wanted isEqualToString:shape];
}

static NSString *RGNEncode(NSString *value) {
    NSMutableCharacterSet *ok = [NSMutableCharacterSet alphanumericCharacterSet];
    [ok addCharactersInString:@"._-"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

// Returns the rule name and fills in the route (nil = no navigation).
static NSString *RGNClassify(UNNotificationContent *content, NSDictionary *config, NSString **routeOut, NSString **templateOut) {
    NSString *title = RGNStripAccountPrefix(content.title);
    NSString *body = content.body ?: @"";
    NSString *shape = RGNTitleShape(title);
    BOOL isDM = [shape isEqualToString:@"username"];
    NSString *prefix = [config[@"prefix"] isKindOfClass:[NSString class]] ? config[@"prefix"] : @"^";
    NSString *actor = [config[@"actor"] isKindOfClass:[NSString class]] ? config[@"actor"] : @"([A-Za-z0-9._]{1,30})";
    NSString *more = [config[@"more"] isKindOfClass:[NSString class]] ? config[@"more"] : @"";

    for (NSDictionary *rule in config[@"rules"]) {
        if (![rule isKindOfClass:[NSDictionary class]]) continue;
        NSString *name = [rule[@"name"] isKindOfClass:[NSString class]] ? rule[@"name"] : @"unnamed";
        NSString *route = [rule[@"route"] isKindOfClass:[NSString class]] ? rule[@"route"] : @"";
        NSString *pattern = [rule[@"body"] isKindOfClass:[NSString class]] ? rule[@"body"] : nil;
        if (!RGNShapeMatches(rule[@"title"], shape)) continue;
        // Optional exact check of an app-authored title ("Missed audio call"). Such a title can
        // never be a sender's username, so it does not weaken principle 1.
        NSString *titlePattern = [rule[@"titleRegex"] isKindOfClass:[NSString class]] ? rule[@"titleRegex"] : nil;
        if (titlePattern.length) {
            NSRegularExpression *tre = [NSRegularExpression regularExpressionWithPattern:titlePattern
                                                                                 options:NSRegularExpressionCaseInsensitive error:nil];
            if (!tre || ![tre firstMatchInString:title options:0 range:NSMakeRange(0, title.length)]) continue;
        }

        NSTextCheckingResult *match = nil;
        if (pattern.length) {
            // Principle 1: the body of a DM-shaped notification is the sender's text. A rule
            // that needs the body can never apply to it, whatever its "title" setting says.
            if (isDM) continue;
            pattern = [[[pattern stringByReplacingOccurrencesOfString:@"{prefix}" withString:prefix]
                        stringByReplacingOccurrencesOfString:@"{actor}" withString:actor]
                       stringByReplacingOccurrencesOfString:@"{more}" withString:more];
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                                options:NSRegularExpressionCaseInsensitive error:nil];
            if (!re) { RGNLog(@"routing: rule %@ has an invalid pattern, skipped", name); continue; }
            match = [re firstMatchInString:body options:0 range:NSMakeRange(0, MIN(body.length, (NSUInteger)400))];
            if (!match) continue;
        }

        NSString *expanded = [route stringByReplacingOccurrencesOfString:@"{title}" withString:RGNEncode(title)];
        for (NSUInteger g = 1; g <= 9; g++) {
            NSString *token = [NSString stringWithFormat:@"{%lu}", (unsigned long)g];
            if (![expanded containsString:token]) continue;
            NSString *value = @"";
            if (match && g < match.numberOfRanges && [match rangeAtIndex:g].location != NSNotFound)
                value = [body substringWithRange:[match rangeAtIndex:g]];
            if (!value.length) { expanded = nil; break; }      // a route needing a value it does not have
            expanded = [expanded stringByReplacingOccurrencesOfString:token withString:RGNEncode(value)];
        }
        if (!expanded) continue;
        *routeOut = expanded.length ? expanded : nil;
        *templateOut = route;
        return name;
    }
    *routeOut = nil;
    *templateOut = @"";
    return [NSString stringWithFormat:@"none (title shape: %@)", shape];
}

BOOL RGNSettingBool(NSString *key, BOOL fallback) {
    static NSDictionary *cached; static CFAbsoluteTime cachedAt;
    NSDictionary *config = nil;
    @synchronized ([RGNIntentHandler class]) {
        if (!cached || CFAbsoluteTimeGetCurrent() - cachedAt > 15) {
            NSString *source = nil;
            cached = RGNLoadRules(&source) ?: @{};
            cachedAt = CFAbsoluteTimeGetCurrent();
        }
        config = cached;
    }
    id value = config[key];
    return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : fallback;
}

NSString *RGNSettingString(NSString *key, NSString *fallback) {
    (void)RGNSettingBool(key, NO);                       // refreshes the cached settings if they are old
    NSString *source = nil;
    id value = (RGNLoadRules(&source) ?: @{})[key];
    return [value isKindOfClass:[NSString class]] ? value : fallback;
}

BOOL RGNSwitchFileExists(NSString *name) {
    return [[NSFileManager defaultManager] fileExistsAtPath:[RGNRoutingDir() stringByAppendingPathComponent:name]];
}

#pragma mark - Delivery

extern NSString *RGNResolveChatUsername(NSString *title, NSDate *shown);      // RGNInApp.m

// The route template of a named rule, or nil.
static NSString *RGNRouteOfRule(NSDictionary *config, NSString *name) {
    for (NSDictionary *rule in config[@"rules"]) {
        if (![rule isKindOfClass:[NSDictionary class]] || ![rule[@"name"] isEqual:name]) continue;
        return [rule[@"route"] isKindOfClass:[NSString class]] ? rule[@"route"] : nil;
    }
    return nil;
}

// Hands the route to Instagram's own app delegate, on the main thread.
static void RGNDeliver(NSString *route, NSString *ruleName, NSString *templateRoute) {
    @try {
        UIApplication *app = [UIApplication sharedApplication];
        id<UIApplicationDelegate> delegate = app.delegate;
        NSURL *url = [NSURL URLWithString:route];
        if (!url) { RGNLog(@"routing: rule %@: route is not a valid URL, app just opens", ruleName); return; }
        BOOL universal = [url.scheme hasPrefix:@"http"];
        BOOL accepted = NO;
        NSString *how = nil;
        if (universal) {
            how = @"continueUserActivity (as a web link)";
            if ([delegate respondsToSelector:@selector(application:continueUserActivity:restorationHandler:)]) {
                NSUserActivity *activity = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
                activity.webpageURL = url;
                accepted = [delegate application:app continueUserActivity:activity restorationHandler:^(NSArray *objects) {}];
            } else {
                how = @"continueUserActivity, which this app's delegate does not have";
            }
        } else {
            how = @"openURL";
            if ([delegate respondsToSelector:@selector(application:openURL:options:)]) {
                accepted = [delegate application:app openURL:url options:@{}];
            } else {
                how = @"openURL, which this app's delegate does not have";
            }
        }
        // Instagram's answer is logged but says nothing: the chat route answers NO and opens the chat.
        RGNLog(@"routing: rule %@ -> %@ handed to Instagram via %@ (it answered %@, which is not a success signal)", ruleName, templateRoute, how, accepted ? @"YES" : @"NO");
    } @catch (NSException *e) {
        RGNLog(@"routing: rule %@ failed (%@), app just opens", ruleName, e.name);
    }
}

static BOOL RGNAppLooksReady(double coldDelay, double warmDelay) {
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive || !app.delegate) return NO;
    BOOL hasRoot = NO;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) if (w.rootViewController) hasRoot = YES;
    }
    // Instagram does not use scenes: also look at the delegate's own window.
    if (!hasRoot && [app.delegate respondsToSelector:@selector(window)] && app.delegate.window.rootViewController) hasRoot = YES;
    if (!hasRoot) return NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gLaunchFinished <= 0 || now - gLaunchFinished < coldDelay) return NO;   // fresh start: let Instagram build its UI
    if (gLastActive <= 0 || now - gLastActive < warmDelay) return NO;           // just came to the front
    return YES;
}

static double RGNNumber(NSDictionary *config, NSString *key, double fallback, double low, double high) {
    id v = config[key];
    double d = [v isKindOfClass:[NSNumber class]] ? [v doubleValue] : fallback;
    return MAX(low, MIN(high, d));
}

void RGNRouteTappedNotification(UNNotification *notification) {
    @try {
        // Both the app's delegate and our own may report the same tap: act once.
        static NSString *lastHandled;
        NSString *ident = notification.request.identifier ?: @"";
        @synchronized ([RGNIntentHandler class]) {
            if ([lastHandled isEqualToString:ident]) return;
            lastHandled = ident;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        if ([fm fileExistsAtPath:[RGNRoutingDir() stringByAppendingPathComponent:@"NO_ROUTING"]]) {
            RGNLog(@"routing: switched off by NO_ROUTING, app just opens");
            return;
        }
        NSString *source = nil;
        NSDictionary *config = RGNLoadRules(&source);
        if (!config) return;
        if ([config[@"routing"] isKindOfClass:[NSNumber class]] && ![config[@"routing"] boolValue]) {
            RGNLog(@"routing: switched off in %@, app just opens", source);
            return;
        }

        UNNotificationContent *content = notification.request.content;
        NSString *route = nil, *templateRoute = nil;
        NSString *rule = RGNClassify(content, config, &route, &templateRoute);
        // A notification that carries Instagram's own thread id (only those posted by the in-app
        // source) can open a GROUP chat exactly. 1:1 chats keep the proven username route.
        NSString *threadId = content.userInfo[RGN_THREADID_KEY];
        NSString *groupRoute = [config[@"groupThreadRoute"] isKindOfClass:[NSString class]] ? config[@"groupThreadRoute"] : @"";
        BOOL isGroup = content.userInfo[RGN_GROUP_KEY] != nil || RGNGroupLabel(content.title, content.subtitle) != nil;
        if ([threadId isKindOfClass:[NSString class]] && threadId.length && groupRoute.length && !content.userInfo[kRGNSenderKey]) {
            rule = @"group_thread_by_id";
            templateRoute = groupRoute;
            route = [groupRoute stringByReplacingOccurrencesOfString:@"{threadId}" withString:RGNEncode(threadId)];
        } else if (isGroup) {
            // A group message without Instagram's thread id (Regram was not running when it came):
            // the title is the SENDER, and opening that person's 1:1 chat would be wrong. The inbox
            // is the closest right place.
            NSString *fallback = [config[@"groupFallbackRoute"] isKindOfClass:[NSString class]] ? config[@"groupFallbackRoute"] : @"instagram://direct-inbox";
            rule = @"group_inbox";
            templateRoute = fallback;
            route = fallback.length ? fallback : nil;
        }
        RGNLog(@"routing: title %lu chars, body %lu chars -> rule %@ (%@)%@", (unsigned long)content.title.length,
               (unsigned long)content.body.length, rule, source, route ? @"" : @": no page to open, app just opens");
        // v20: a notification for another logged-in account switches to it first (RGNAccounts.m),
        // also when there is no page to open.
        BOOL namesAccount = content.userInfo[@"regramnotifier.account"] != nil ||
                            [content.title hasPrefix:@"["] || [content.body hasPrefix:@"["];
        // v21: Instagram titles a message with the sender's display name when there is one, so a
        // title is not always a username. A titled notification that is not a group message is
        // looked up among the chats (by username or display name) once the app is ready.
        NSString *plainTitle = RGNStripAccountPrefix(content.title);
        NSString *shape = RGNTitleShape(plainTitle);
        BOOL mayBeChat = !isGroup && !content.subtitle.length && ![rule isEqualToString:@"group_thread_by_id"] &&
                         ([shape isEqualToString:@"username"] || [shape isEqualToString:@"other"]);
        if (!route && !namesAccount && !mayBeChat) return;

        double coldDelay = RGNNumber(config, @"coldStartDelay", 2.5, 0.5, 15);
        double warmDelay = RGNNumber(config, @"warmDelay", 0.7, 0.1, 5);
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        __block void (^attempt)(void) = nil;
        __block void (^strongAttempt)(void) = ^{
            if (RGNAppLooksReady(coldDelay, warmDelay)) {
                strongAttempt = nil;
                RGNSwitchAccountForTap(content, ^(BOOL switched) {
                    NSString *finalRoute = route, *finalRule = rule, *finalTemplate = templateRoute;
                    if (mayBeChat) {
                        // Regram's own notification knows the sender's username; a relayed one is
                        // looked up in the inbox by its title.
                        NSString *username = nil, *how = nil;
                        id own = content.userInfo[kRGNSenderKey];
                        if (content.userInfo[RGN_INAPP_KEY] && [own isKindOfClass:[NSString class]]) { username = own; how = @"Regram's own notification names the sender"; }
                        else { username = RGNResolveChatUsername(plainTitle, notification.date); how = @"found among the chats by its title"; }
                        NSString *dm = username.length ? RGNRouteOfRule(config, @"dm") : nil;
                        if (dm.length) {
                            finalTemplate = dm; finalRule = @"dm";
                            finalRoute = [dm stringByReplacingOccurrencesOfString:@"{title}" withString:RGNEncode(username)];
                            RGNLog(@"routing: the chat is opened by its username (%@; the title is %@)", how,
                                   [username caseInsensitiveCompare:plainTitle] == NSOrderedSame ? @"that username" : @"the display name");
                        } else if ([[content.body stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                                    caseInsensitiveCompare:@"Wants to send you a message."] == NSOrderedSame) {
                            // A message request (real sample: Title = the sender's name, Body = exactly this
                            // text, written by Instagram). The chat is not among the loaded ones and the title
                            // may be a display name, so a chat link could open the wrong person: open the inbox,
                            // where the request is waiting.
                            NSString *inbox = RGNRouteOfRule(config, @"message_request");
                            if (inbox.length) { finalRoute = inbox; finalTemplate = inbox; finalRule = @"message_request"; }
                        } else if (![shape isEqualToString:@"username"]) {
                            RGNLog(@"routing: no single chat goes by this title, %@", route ? @"keeping the rule's page" : @"app just opens");
                        }
                    }
                    if (finalRoute) RGNDeliver(finalRoute, finalRule, finalTemplate);
                });
                return;
            }
            if (CFAbsoluteTimeGetCurrent() - started > 20) {
                RGNLog(@"routing: rule %@: the app was not ready within 20 seconds, gave up", rule);
                strongAttempt = nil;
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (attempt) attempt();
            });
        };
        attempt = strongAttempt;
        dispatch_async(dispatch_get_main_queue(), ^{ if (attempt) attempt(); });
    } @catch (NSException *e) {
        RGNLog(@"routing: failed (%@), app just opens", e.name);
    }
}

void RGNRoutingSetup(void) {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *n) { gLaunchFinished = CFAbsoluteTimeGetCurrent(); }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *n) { gLastActive = CFAbsoluteTimeGetCurrent(); }];
    // A copy of the built-in rules, rewritten at every launch, as the template for routes.json.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @try {
            [[NSFileManager defaultManager] createDirectoryAtPath:RGNRoutingDir() withIntermediateDirectories:YES attributes:nil error:nil];
            [RGNDefaultRulesJSON() writeToFile:[RGNRoutingDir() stringByAppendingPathComponent:@"routes.default.json"]
                                    atomically:YES encoding:NSUTF8StringEncoding error:nil];
        } @catch (NSException *e) {}
    });
}
