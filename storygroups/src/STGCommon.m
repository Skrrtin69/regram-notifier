#import "STGCommon.h"

// Sideload port: there is no Substrate on a stock iPhone, so this does what
// MSHookMessageEx did with the plain Objective-C runtime. `target` is the class
// (or the metaclass, for class methods). If the method is only inherited, an
// override is added to `target` so the superclass is left alone.
static void STGRuntimeHook(Class target, SEL sel, IMP replacement, IMP *result) {
    Method m = class_getInstanceMethod(target, sel);
    if (!m || !replacement) return;
    IMP orig = method_getImplementation(m);
    if (!class_addMethod(target, sel, replacement, method_getTypeEncoding(m))) {
        orig = method_setImplementation(m, replacement);
    }
    *result = orig;
}

static void STGAppendToLogFile(NSString *line) {
#if STG_PROBE || STG_SIDELOAD
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("com.regramnotifier.storygroups.log", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(q, ^{
        @try {
#if STG_PROBE
            NSString *path = [STGDataDirectory() stringByAppendingPathComponent:@"probe_log.txt"];
#else
            // Sideload build: a small always-on log, readable in the Files app.
            NSString *path = [STGDataDirectory() stringByAppendingPathComponent:@"log.txt"];
            NSDictionary *st = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
            if (st.fileSize > 200 * 1024) [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
#endif
            static NSDateFormatter *df;
            if (!df) { df = [NSDateFormatter new]; df.dateFormat = @"yyyy-MM-dd HH:mm:ss"; }
            NSString *stamped = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:[NSDate date]], line];
            NSData *data = [stamped dataUsingEncoding:NSUTF8StringEncoding];
            NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
            if (!h) {
                [data writeToFile:path atomically:YES];
            } else {
                [h seekToEndOfFile];
                [h writeData:data];
                [h closeFile];
            }
        } @catch (__unused NSException *e) {}
    });
#endif
}

void STGLogLine(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"%@ %@", STG_LOG_PREFIX, msg);
    STGAppendToLogFile(msg);
}

static BOOL STGHook(Class cls, NSString *className, SEL sel, IMP replacement, IMP *original, BOOL meta) {
    if (!cls) {
        STGLog(@"hook skipped: class %@ not found", className);
        return NO;
    }
    Class target = meta ? object_getClass(cls) : cls;
    Method m = meta ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (!m) {
        STGLog(@"hook skipped: %@[%@ %@] not found", meta ? @"+" : @"-", className, NSStringFromSelector(sel));
        return NO;
    }
    IMP orig = NULL;
    STGRuntimeHook(target, sel, replacement, &orig);
    if (!orig) {
        STGLog(@"hook failed: %@[%@ %@]", meta ? @"+" : @"-", className, NSStringFromSelector(sel));
        return NO;
    }
    *original = orig;
    return YES;
}

BOOL STGHookInstance(NSString *className, SEL sel, IMP replacement, IMP *original) {
    return STGHook(NSClassFromString(className), className, sel, replacement, original, NO);
}

BOOL STGHookClassMethod(NSString *className, SEL sel, IMP replacement, IMP *original) {
    return STGHook(NSClassFromString(className), className, sel, replacement, original, YES);
}

NSString *STGDataDirectory(void) {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!docs) docs = NSTemporaryDirectory();
        dir = [docs stringByAppendingPathComponent:@"StoryGroups"];
        NSError *err = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) {
            NSLog(@"%@ could not create data directory: %@", STG_LOG_PREFIX, err);
        }
    });
    return dir;
}

void STGOnMain(dispatch_block_t block) {
    if (!block) return;
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

UIWindow *STGKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) return w;
            if (!fallback && !w.hidden) fallback = w;
        }
    }
    return fallback;
}

UIViewController *STGTopViewController(void) {
    UIViewController *vc = STGKeyWindow().rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) {
        vc = vc.presentedViewController;
    }
    return vc;
}

id STGGet(id target, NSString *selectorName) {
    if (!target || !selectorName) return nil;
    SEL sel = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:sel]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(target, sel);
    } @catch (NSException *e) {
        STGLog(@"exception calling %@: %@", selectorName, e);
        return nil;
    }
}

NSError *STGError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:STG_PREFS_DOMAIN code:code userInfo:@{NSLocalizedDescriptionKey: message ?: @"Unknown error"}];
}
