#import "hooks/Hooks.h"
#import "menu/Menu.h"
#import "crash/CrashReporter.h"

__attribute__((constructor))
static void initModMenu(void) {
    [AethericCrashReporter install];
    [AethericCrashReporter presentPendingCrashAlertIfNeeded];
    [AethericMenu configure];
    installHooks();
}
