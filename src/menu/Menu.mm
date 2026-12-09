#import <Foundation/Foundation.h>
#import "menu/Menu.h"
#import "ui/MenuView.h"
#import "fs/VirtualFS.h"
#import "runtime/bridge/ScriptBridge.h"
#import "crash/CrashReporter.h"

@implementation AethericMenu

static BOOL _sessionActive = NO;
static BOOL _autoexecRan = NO;
static NSUInteger _attachGen = 0;
static NSUInteger _endGen = 0;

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
}

+ (void)attemptAttachWithRetries:(NSInteger)remaining generation:(NSUInteger)gen {
    if (!_sessionActive || gen != _attachGen) {
        return;
    }
    AethericScriptBridge *bridge = [AethericScriptBridge shared];
    if ([bridge attach]) {
        [ModMenuManager appendLog:@"Connected to Roblox VM"];
        [self runAutoexecIfNeeded];
        return;
    }
    if (remaining <= 0) {
        [ModMenuManager appendLog:@"Error: Could not connect to Roblox VM (timed out)"];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self attemptAttachWithRetries:remaining - 1 generation:gen];
    });
}

+ (void)configure {
    (void)[AethericVirtualFS shared];
    [ModMenuManager appendLog:@"Welcome to Aetheric!"];
    [ModMenuManager appendLog:@"System: Storage and workspace ready"];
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
            [ModMenuManager appendLog:[NSString stringWithFormat:@"Error: Could not run script (%@)", err ?: @"not in a game"]];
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
            if (![[AethericScriptBridge shared] isAttached]) {
                _attachGen++;
                NSUInteger gen = _attachGen;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self attemptAttachWithRetries:30 generation:gen];
                });
            }
            return;
        }
        _sessionActive = YES;
        _autoexecRan = NO;
        _attachGen++;
        NSUInteger gen = _attachGen;
        [ModMenuManager appendLog:@"System: Joined game session"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self attemptAttachWithRetries:60 generation:gen];
        });
    });
}

+ (void)finishSessionEnded {
    _sessionActive = NO;
    _autoexecRan = NO;
    _attachGen++;
    [[AethericScriptBridge shared] detach];
    [ModMenuManager appendLog:@"System: Left game session"];
    [ModMenuManager unloadMenu];
}

+ (void)scheduleSessionEndCheck:(NSInteger)remaining generation:(NSUInteger)gen {
    if (gen != _endGen) {
        return;
    }
    if (![[AethericScriptBridge shared] isInGameSession]) {
        [self finishSessionEnded];
        return;
    }
    if (remaining <= 0) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self scheduleSessionEndCheck:remaining - 1 generation:gen];
    });
}

+ (void)onSessionEnded {
    dispatch_async(dispatch_get_main_queue(), ^{
        _endGen++;
        NSUInteger gen = _endGen;
        if (![[AethericScriptBridge shared] isInGameSession]) {
            [self finishSessionEnded];
            return;
        }
        [self scheduleSessionEndCheck:16 generation:gen];
    });
}

@end
