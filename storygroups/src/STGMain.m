// StoryGroups - entry point.
#import "STGCommon.h"
#import "STGModel.h"
#import "STGEngine.h"

extern void STGInstallStoryHooks(void);
extern void STGInstallSettingsEntry(void);
#if STG_PROBE
extern void STGProbeStart(void);
#endif

static void STGSetup(void) {
    static BOOL done;
    if (done) return;
    done = YES;
    @try {
        (void)[STGStore shared];
        STGInstallStoryHooks();
        STGInstallSettingsEntry();
        [[STGEngine shared] start];
    } @catch (NSException *e) {
        STGLog(@"setup failed, tweak inactive this launch: %@", e);
    }
}

#if STG_SIDELOAD
// Sideload safety net. If the app dies during three launches in a row, Story Groups
// switches itself off (and says so in Documents/StoryGroups) so that a problem in
// this add-on can never keep Regram from opening. Delete the DISABLED file to retry.
static BOOL STGLaunchGuardAllows(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = STGDataDirectory();
    NSString *disabled = [dir stringByAppendingPathComponent:@"DISABLED_after_crashes.txt"];
    NSString *counter = [dir stringByAppendingPathComponent:@"launch_guard"];
    if ([fm fileExistsAtPath:disabled]) {
        STGLog(@"switched off by %@; delete that file to switch Story Groups back on", disabled.lastPathComponent);
        return NO;
    }
    NSInteger n = [[NSString stringWithContentsOfFile:counter encoding:NSUTF8StringEncoding error:nil] integerValue];
    if (n >= 3) {
        [@"Story Groups switched itself off because the app closed during launch three times in a row.\n"
          "Delete this file (Files > On My iPhone > Instagram > StoryGroups) to switch it back on.\n"
            writeToFile:disabled atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [fm removeItemAtPath:counter error:nil];
        STGLog(@"3 unfinished launches in a row: Story Groups is now switched off");
        return NO;
    }
    [[NSString stringWithFormat:@"%ld", (long)(n + 1)] writeToFile:counter atomically:YES encoding:NSUTF8StringEncoding error:nil];
    dispatch_block_t clear = ^{ [[NSFileManager defaultManager] removeItemAtPath:counter error:nil]; };
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    // A launch counts as finished once the app has been on screen for 8 seconds, or
    // was only started in the background, or went to the background normally.
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *x) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), clear);
    }];
    [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *x) { clear(); }];
    [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *x) {
        if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) clear();
    }];
    return YES;
}
#endif

__attribute__((constructor)) static void STGInit(void) {
    @autoreleasepool {
#if STG_SIDELOAD
        // SideStore rewrites the bundle identifier (team suffix), so it cannot be compared;
        // this dylib is only ever loaded by the patched Instagram executable anyway.
        @try { if (!STGLaunchGuardAllows()) return; } @catch (__unused NSException *e) { return; }
#else
        NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
        if (![bundleID isEqualToString:@"com.burbn.instagram"]) return;
#endif
        STGLog(@"loaded into Instagram %@", [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
#if STG_PROBE
        STGProbeStart();
#endif
        // Hooks are installed once the app has finished launching, so every class (Instagram's and
        // Regram's) is loaded regardless of the order tweaks were injected in.
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil
                                                           queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { STGSetup(); }];
    }
}
