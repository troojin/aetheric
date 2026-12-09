#import <Foundation/Foundation.h>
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
    }
    if (classes) {
        free(classes);
    }
}
