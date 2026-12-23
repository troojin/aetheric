#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <stdint.h>
#import "hooks/Hooks.h"
#import "ui/MenuView.h"
#import "menu/Menu.h"

static NSMutableDictionary<NSString *, NSValue *> *origIMPs(void) {
    static NSMutableDictionary<NSString *, NSValue *> *dict = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dict = [NSMutableDictionary dictionary];
    });
    return dict;
}

static NSString *impKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%s::%s", class_getName(cls), sel_getName(sel)];
}

static void swizzleSelector(Class cls, SEL sel, IMP replacement) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        return;
    }
    IMP orig = method_setImplementation(m, replacement);
    origIMPs()[impKey(cls, sel)] = [NSValue valueWithPointer:(const void *)orig];
}

static uintptr_t (*lookupOrig0Ptr(id self, SEL _cmd))(id, SEL) {
    Class cls = [self class];
    while (cls) {
        NSValue *val = origIMPs()[impKey(cls, _cmd)];
        if (val) {
            return (uintptr_t (*)(id, SEL))[val pointerValue];
        }
        cls = class_getSuperclass(cls);
    }
    return NULL;
}

static uintptr_t (*lookupOrig1Ptr(id self, SEL _cmd))(id, SEL, uintptr_t) {
    Class cls = [self class];
    while (cls) {
        NSValue *val = origIMPs()[impKey(cls, _cmd)];
        if (val) {
            return (uintptr_t (*)(id, SEL, uintptr_t))[val pointerValue];
        }
        cls = class_getSuperclass(cls);
    }
    return NULL;
}

static uintptr_t (*lookupOrig2Ptr(id self, SEL _cmd))(id, SEL, uintptr_t, uintptr_t) {
    Class cls = [self class];
    while (cls) {
        NSValue *val = origIMPs()[impKey(cls, _cmd)];
        if (val) {
            return (uintptr_t (*)(id, SEL, uintptr_t, uintptr_t))[val pointerValue];
        }
        cls = class_getSuperclass(cls);
    }
    return NULL;
}

static AVAudioPlayer *gSilentAudioPlayer = nil;
static UIBackgroundTaskIdentifier gBgTaskId = UIBackgroundTaskInvalid;
static BOOL gBypassedBgLifecycle = NO;

static BOOL isBgKeepAliveEnabled(void) {
    NSDictionary *dict = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"aetheric-menu-settings"];
    if (!dict || dict[@"bgKeepAlive"] == nil) {
        return YES;
    }
    return [dict[@"bgKeepAlive"] boolValue];
}

static NSData *createSilentWavData(void) {
    const uint32_t sampleRate = 8000;
    const uint32_t dataBytes = sampleRate * 2;
    const uint32_t totalBytes = 44 + dataBytes;
    NSMutableData *wav = [NSMutableData dataWithLength:totalBytes];
    uint8_t *b = (uint8_t *)wav.mutableBytes;
    memcpy(b + 0, "RIFF", 4);
    uint32_t riffSize = totalBytes - 8;
    memcpy(b + 4, &riffSize, 4);
    memcpy(b + 8, "WAVEfmt ", 8);
    uint32_t fmtSize = 16;
    uint16_t audioFmt = 1;
    uint16_t channels = 1;
    uint32_t byteRate = sampleRate * 2;
    uint16_t blockAlign = 2;
    uint16_t bitsPerSample = 16;
    memcpy(b + 16, &fmtSize, 4);
    memcpy(b + 20, &audioFmt, 2);
    memcpy(b + 22, &channels, 2);
    memcpy(b + 24, &sampleRate, 4);
    memcpy(b + 28, &byteRate, 4);
    memcpy(b + 32, &blockAlign, 2);
    memcpy(b + 34, &bitsPerSample, 2);
    memcpy(b + 36, "data", 4);
    memcpy(b + 40, &dataBytes, 4);
    return wav;
}

static void startBackgroundKeepAlive(void) {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:nil];
    [session setActive:YES error:nil];

    if (!gSilentAudioPlayer) {
        NSData *wav = createSilentWavData();
        gSilentAudioPlayer = [[AVAudioPlayer alloc] initWithData:wav error:nil];
        gSilentAudioPlayer.numberOfLoops = -1;
        gSilentAudioPlayer.volume = 0.0f;
        [gSilentAudioPlayer prepareToPlay];
    }
    if (gSilentAudioPlayer && !gSilentAudioPlayer.isPlaying) {
        [gSilentAudioPlayer play];
    }
    if (gBgTaskId == UIBackgroundTaskInvalid) {
        gBgTaskId = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"aetheric_keepalive" expirationHandler:^{
            if (gBgTaskId != UIBackgroundTaskInvalid) {
                [[UIApplication sharedApplication] endBackgroundTask:gBgTaskId];
                gBgTaskId = UIBackgroundTaskInvalid;
            }
        }];
    }
}

static void stopBackgroundKeepAlive(void) {
    if (gSilentAudioPlayer && gSilentAudioPlayer.isPlaying) {
        [gSilentAudioPlayer stop];
    }
    if (gBgTaskId != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:gBgTaskId];
        gBgTaskId = UIBackgroundTaskInvalid;
    }
}

static NSInteger (*gOrigAppState)(id, SEL) = NULL;

static NSInteger hook_appState(id self, SEL _cmd) {
    NSInteger st = gOrigAppState ? gOrigAppState(self, _cmd) : UIApplicationStateActive;
    if (gBypassedBgLifecycle && st != UIApplicationStateActive && isBgKeepAliveEnabled()) {
        return UIApplicationStateActive;
    }
    return st;
}

static void hook_appWillResignActive(id self, SEL _cmd, UIApplication *app) {
    if (isBgKeepAliveEnabled()) {
        gBypassedBgLifecycle = YES;
        startBackgroundKeepAlive();
        return;
    }
    uintptr_t (*orig)(id, SEL, uintptr_t) = lookupOrig1Ptr(self, _cmd);
    if (orig) {
        orig(self, _cmd, (uintptr_t)app);
    }
}

static void hook_appDidEnterBackground(id self, SEL _cmd, UIApplication *app) {
    if (isBgKeepAliveEnabled()) {
        gBypassedBgLifecycle = YES;
        startBackgroundKeepAlive();
        return;
    }
    uintptr_t (*orig)(id, SEL, uintptr_t) = lookupOrig1Ptr(self, _cmd);
    if (orig) {
        orig(self, _cmd, (uintptr_t)app);
    }
}

static void hook_appWillEnterForeground(id self, SEL _cmd, UIApplication *app) {
    stopBackgroundKeepAlive();
    if (gBypassedBgLifecycle) {
        return;
    }
    uintptr_t (*orig)(id, SEL, uintptr_t) = lookupOrig1Ptr(self, _cmd);
    if (orig) {
        orig(self, _cmd, (uintptr_t)app);
    }
}

static void hook_appDidBecomeActive(id self, SEL _cmd, UIApplication *app) {
    stopBackgroundKeepAlive();
    if (gBypassedBgLifecycle) {
        gBypassedBgLifecycle = NO;
        return;
    }
    uintptr_t (*orig)(id, SEL, uintptr_t) = lookupOrig1Ptr(self, _cmd);
    if (orig) {
        orig(self, _cmd, (uintptr_t)app);
    }
}

static uintptr_t hook_joinOnePtr(id self, SEL _cmd, uintptr_t a) {
    uintptr_t (*orig)(id, SEL, uintptr_t) = lookupOrig1Ptr(self, _cmd);
    uintptr_t res = orig ? orig(self, _cmd, a) : 0;
    [ModMenuManager showMenu];
    [AethericMenu onSessionStarted];
    return res;
}

static uintptr_t hook_joinTwoPtr(id self, SEL _cmd, uintptr_t a, uintptr_t b) {
    uintptr_t (*orig)(id, SEL, uintptr_t, uintptr_t) = lookupOrig2Ptr(self, _cmd);
    uintptr_t res = orig ? orig(self, _cmd, a, b) : 0;
    [ModMenuManager showMenu];
    [AethericMenu onSessionStarted];
    return res;
}

static uintptr_t hook_leaveZeroPtr(id self, SEL _cmd) {
    uintptr_t (*orig)(id, SEL) = lookupOrig0Ptr(self, _cmd);
    uintptr_t res = orig ? orig(self, _cmd) : 0;
    [AethericMenu onSessionEnded];
    return res;
}

static uintptr_t hook_leaveOnePtr(id self, SEL _cmd, uintptr_t a) {
    uintptr_t (*orig)(id, SEL, uintptr_t) = lookupOrig1Ptr(self, _cmd);
    uintptr_t res = orig ? orig(self, _cmd, a) : 0;
    [AethericMenu onSessionEnded];
    return res;
}

static BOOL classDeclaresSelector(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) {
            found = YES;
            break;
        }
    }
    if (methods) {
        free(methods);
    }
    return found;
}

void installHooks(void) {
    SEL join1a = @selector(joinGameSucceeded:);
    SEL join2a = @selector(launchUGCGameWithModel:surfaceSettings:);
    SEL join2b = @selector(launchUGCGameWithParameters:UIView:);
    SEL join2c = @selector(ugcGameLuaWillStart:joinGameParams:);

    SEL leave0a = @selector(ugcGameWillClose);
    SEL leave0b = @selector(luaAppDidReturn);
    SEL leave1a = @selector(leaveUGCGame:);
    SEL leave1b = @selector(gotRBDidLeaveGameNotification:);
    SEL leave1c = @selector(didObserveGameWillCloseSignal:);

    Method stateMethod = class_getInstanceMethod([UIApplication class], @selector(applicationState));
    if (stateMethod && !gOrigAppState) {
        gOrigAppState = (NSInteger (*)(id, SEL))method_getImplementation(stateMethod);
        method_setImplementation(stateMethod, (IMP)hook_appState);
    }

    unsigned int classCount = 0;
    Class *classes = objc_copyClassList(&classCount);
    for (unsigned int i = 0; i < classCount; i++) {
        Class cls = classes[i];
        if (classDeclaresSelector(cls, join1a)) {
            swizzleSelector(cls, join1a, (IMP)hook_joinOnePtr);
        }
        if (classDeclaresSelector(cls, join2a)) {
            swizzleSelector(cls, join2a, (IMP)hook_joinTwoPtr);
        }
        if (classDeclaresSelector(cls, join2b)) {
            swizzleSelector(cls, join2b, (IMP)hook_joinTwoPtr);
        }
        if (classDeclaresSelector(cls, join2c)) {
            swizzleSelector(cls, join2c, (IMP)hook_joinTwoPtr);
        }
        if (classDeclaresSelector(cls, leave0a)) {
            swizzleSelector(cls, leave0a, (IMP)hook_leaveZeroPtr);
        }
        if (classDeclaresSelector(cls, leave0b)) {
            swizzleSelector(cls, leave0b, (IMP)hook_leaveZeroPtr);
        }
        if (classDeclaresSelector(cls, leave1a)) {
            swizzleSelector(cls, leave1a, (IMP)hook_leaveOnePtr);
        }
        if (classDeclaresSelector(cls, leave1b)) {
            swizzleSelector(cls, leave1b, (IMP)hook_leaveOnePtr);
        }
        if (classDeclaresSelector(cls, leave1c)) {
            swizzleSelector(cls, leave1c, (IMP)hook_leaveOnePtr);
        }
        if (class_conformsToProtocol(cls, @protocol(UIApplicationDelegate))) {
            if (classDeclaresSelector(cls, @selector(applicationWillResignActive:))) {
                swizzleSelector(cls, @selector(applicationWillResignActive:), (IMP)hook_appWillResignActive);
            }
            if (classDeclaresSelector(cls, @selector(applicationDidEnterBackground:))) {
                swizzleSelector(cls, @selector(applicationDidEnterBackground:), (IMP)hook_appDidEnterBackground);
            }
            if (classDeclaresSelector(cls, @selector(applicationWillEnterForeground:))) {
                swizzleSelector(cls, @selector(applicationWillEnterForeground:), (IMP)hook_appWillEnterForeground);
            }
            if (classDeclaresSelector(cls, @selector(applicationDidBecomeActive:))) {
                swizzleSelector(cls, @selector(applicationDidBecomeActive:), (IMP)hook_appDidBecomeActive);
            }
        }
    }
    if (classes) {
        free(classes);
    }
}
