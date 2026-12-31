#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "menu/Menu.h"
#import "ui/MenuView.h"
#import "fs/VirtualFS.h"
#import "runtime/bridge/ScriptBridge.h"
#import "runtime/env/API.h"
#import "crash/CrashReporter.h"

@implementation AethericMenu

static BOOL _sessionActive = NO;
static BOOL _autoexecRan = NO;
static BOOL _hasConnectedThisSession = NO;
static BOOL _attachInFlight = NO;
static NSUInteger _attachGen = 0;
static NSUInteger _endGen = 0;
static NSTimer *_healthTimer = nil;
static NSTimer *_idleTimer = nil;
static NSInteger _missCount = 0;
static BOOL _uiShown = NO;

static dispatch_queue_t bridgeMonitorQueue(void) {
    static dispatch_queue_t q = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        q = dispatch_queue_create("com.aetheric.bridge.monitor", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

+ (void)startIdleSessionWatcher {
    if (_idleTimer) {
        return;
    }
    _idleTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        if (_sessionActive) {
            return;
        }
        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
            return;
        }
        dispatch_async(bridgeMonitorQueue(), ^{
            if ([[AethericScriptBridge shared] isInGameSession]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!_sessionActive) {
                        [self onSessionStarted];
                    }
                });
            }
        });
    }];
}

+ (void)stopSessionMonitor {
    if (_healthTimer) {
        [_healthTimer invalidate];
        _healthTimer = nil;
    }
    _missCount = 0;
}

+ (void)startSessionMonitor {
    if (_healthTimer) {
        return;
    }
    _missCount = 0;
    _healthTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        if (!_sessionActive) {
            [self stopSessionMonitor];
            return;
        }
        dispatch_async(bridgeMonitorQueue(), ^{
            NSInteger health = [[AethericScriptBridge shared] checkSessionHealth];
            if (health == 2) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!_sessionActive) return;
                    _missCount = 0;
                    if (!_hasConnectedThisSession) {
                        _hasConnectedThisSession = YES;
                        _attachInFlight = NO;
                        _attachGen++;
                        [ModMenuManager appendLog:@"Connected to Roblox VM"];
                        [self showUIWhenLoaded];
                    } else {
                        [ModMenuManager appendLog:@"System: Reconnected to Roblox VM"];
                    }
                });
            } else if (health == 1) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    _missCount = 0;
                });
            } else {
                BOOL stillInGame = [[AethericScriptBridge shared] isInGameSession];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!_sessionActive) return;
                    if (!stillInGame) {
                        _missCount++;
                        if (_missCount >= 3) {
                            [self finishSessionEnded];
                        }
                    } else {
                        _missCount = 0;
                    }
                });
            }
        });
    }];
}

+ (void)showUIWhenLoaded {
    if (_uiShown) {
        [self runAutoexecIfNeeded];
        return;
    }
    AethericResetGameLoaded();
    NSString *err = nil;
    [[AethericScriptBridge shared] executeSource:@"if not game:IsLoaded() then game.Loaded:Wait() end task.wait(0.5) __aeth_loaded()" error:&err];
    [self pollLoaded:40];
}

+ (void)pollLoaded:(NSInteger)left {
    if (!_sessionActive || _uiShown) return;
    if (AethericGameLoaded() || left <= 0) {
        _uiShown = YES;
        [ModMenuManager showMenu];
        [self runAutoexecIfNeeded];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self pollLoaded:left - 1];
    });
}

+ (void)runAutoexecIfNeeded {
    if (!_sessionActive || _autoexecRan) {
        return;
    }
    _autoexecRan = YES;
    NSArray<NSString *> *autoScripts = [[AethericVirtualFS shared] enabledAutoexecScriptPaths];
    if (autoScripts.count > 0) {
        [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Running %lu autoexec script(s)", (unsigned long)autoScripts.count]];
    }
    for (NSString *rel in autoScripts) {
        NSString *src = [[AethericVirtualFS shared] readTextAtRelativePath:rel];
        if (src.length == 0) {
            continue;
        }
        NSString *err = nil;
        if ([[AethericScriptBridge shared] executeSource:src error:&err]) {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Autoexec queued %@", rel]];
        } else {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: Autoexec failed (%@): %@", rel, err ?: @"unknown error"]];
        }
    }
    auto tpQueue = AethericDrainTeleportQueue();
    for (const auto &tpSrc : tpQueue) {
        if (tpSrc.empty()) continue;
        NSString *ns = [[NSString alloc] initWithBytes:tpSrc.data() length:tpSrc.size() encoding:NSUTF8StringEncoding];
        if (!ns) continue;
        NSString *err = nil;
        [[AethericScriptBridge shared] executeSource:ns error:&err];
    }
}

+ (void)attemptAttachWithRetries:(NSInteger)remaining generation:(NSUInteger)gen {
    if (!_sessionActive || gen != _attachGen) {
        return;
    }
    dispatch_async(bridgeMonitorQueue(), ^{
        AethericScriptBridge *bridge = [AethericScriptBridge shared];
        BOOL ok = [bridge attach];
        NSString *diag = ok ? nil : [bridge lastAttachDiagnostic];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!_sessionActive || gen != _attachGen) {
                return;
            }
            if (ok) {
                _attachInFlight = NO;
                _hasConnectedThisSession = YES;
                [ModMenuManager appendLog:@"Connected to Roblox VM"];
                [self startSessionMonitor];
                [self showUIWhenLoaded];
                return;
            }
            if (remaining <= 0) {
                _attachInFlight = NO;
                [ModMenuManager appendLog:@"Error: Could not connect to Roblox VM (timed out)" fullDetail:diag];
                if (!_uiShown) {
                    _uiShown = YES;
                    [ModMenuManager showMenu];
                }
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self attemptAttachWithRetries:remaining - 1 generation:gen];
            });
        });
    });
}

+ (void)configure {
    (void)[AethericVirtualFS shared];
    [ModMenuManager appendLog:@"Welcome to Aetheric!"];
    [ModMenuManager appendLog:@"System: Storage and workspace ready"];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        (void)note;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self startIdleSessionWatcher];
        });
    }];
    [ModMenuManager setOnRunScript:^(NSString *source) {
        if (!source || source.length == 0) {
            [ModMenuManager appendLog:@"Error: Cannot execute empty script"];
            [ModMenuManager showToast:@"Empty script"];
            return;
        }
        AethericScriptBridge *bridge = [AethericScriptBridge shared];
        BOOL alreadyAttached = [bridge isAttached];
        NSString *err = nil;
        if ([bridge executeSource:source error:&err]) {
            if (alreadyAttached) {
                [ModMenuManager appendLog:@"System: Running script..."];
                [ModMenuManager showToast:@"Executed"];
            } else {
                [ModMenuManager appendLog:@"System: Script queued, connecting to VM..."];
                [ModMenuManager showToast:@"Queued (attaching VM)"];
            }
        } else {
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: Could not run script (%@)", err ?: @"not in a game"] fullDetail:[bridge lastAttachDiagnostic]];
            [ModMenuManager showToast:(err ?: @"Execute failed")];
        }
    }];
}

+ (void)onSessionStarted {
    [AethericCrashReporter rearm];
    [AethericCrashReporter setBreadcrumb:"session:started"];
    dispatch_async(dispatch_get_main_queue(), ^{
        _endGen++;
        if (_sessionActive) {
            if (![[AethericScriptBridge shared] isAttached] && !_attachInFlight) {
                _attachInFlight = YES;
                _attachGen++;
                NSUInteger gen = _attachGen;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self attemptAttachWithRetries:120 generation:gen];
                });
            }
            return;
        }
        _sessionActive = YES;
        _autoexecRan = NO;
        _hasConnectedThisSession = NO;
        _attachInFlight = YES;
        _attachGen++;
        NSUInteger gen = _attachGen;
        [ModMenuManager appendLog:@"System: Joined game session"];
        [self trackStatEvent:@"game_join" eventId:[[NSUUID UUID] UUIDString]];
        [self startSessionMonitor];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self attemptAttachWithRetries:120 generation:gen];
        });
    });
}

+ (void)finishSessionEnded {
    [self stopSessionMonitor];
    _sessionActive = NO;
    _uiShown = NO;
    _autoexecRan = NO;
    _hasConnectedThisSession = NO;
    _attachInFlight = NO;
    _attachGen++;
    [[AethericScriptBridge shared] detach];
    [ModMenuManager appendLog:@"System: Left game session"];
    [ModMenuManager hideMenu];
}

+ (void)trackStatEvent:(NSString *)eventType eventId:(NSString *)eventId {
    if (eventType.length == 0 || eventId.length == 0) {
        return;
    }
    NSURL *url = [NSURL URLWithString:@"https://api.aethericed.xyz/stats/event"];
    if (!url) {
        return;
    }
    NSDictionary *payload = @{
        @"event_id": eventId,
        @"event_type": eventType,
    };
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!body) {
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 10.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req] resume];
}

+ (void)scheduleSessionEndCheck:(NSInteger)remaining generation:(NSUInteger)gen {
    if (gen != _endGen) {
        return;
    }
    dispatch_async(bridgeMonitorQueue(), ^{
        BOOL inSess = [[AethericScriptBridge shared] isInGameSession];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != _endGen) {
                return;
            }
            if (!inSess) {
                [self finishSessionEnded];
                return;
            }
            if (remaining <= 0) {
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self scheduleSessionEndCheck:remaining - 1 generation:gen];
            });
        });
    });
}

+ (void)onSessionEnded {
    dispatch_async(dispatch_get_main_queue(), ^{
        _endGen++;
        NSUInteger gen = _endGen;
        [self scheduleSessionEndCheck:16 generation:gen];
    });
}

@end
