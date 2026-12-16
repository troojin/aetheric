#import "crash/CrashReporter.h"
#import "ui/MenuView.h"
#import <UIKit/UIKit.h>
#import <execinfo.h>
#import <exception>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <pthread.h>
#import <signal.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/ucontext.h>
#import <unistd.h>

namespace {

static char gCrashPath[1024] = {0};
static char gStagePath[1024] = {0};
static char gBreadcrumb[160] = "app:init";
static char gLastExec[96] = "none";
static volatile sig_atomic_t gCrashHandling = 0;
static volatile sig_atomic_t gInForeground = 1;

static uintptr_t gModMenuBase = 0;
static uintptr_t gModMenuEnd = 0;
static uintptr_t gRobloxLibBase = 0;
static uintptr_t gRobloxLibEnd = 0;
static uintptr_t gMainExecBase = 0;
static uintptr_t gMainExecEnd = 0;

static mach_port_t gExcPort = MACH_PORT_NULL;
static pthread_t gExcThread = nullptr;

static void refreshImageRanges(void) {
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        const char *name = _dyld_get_image_name(i);
        const struct mach_header_64 *hdr = reinterpret_cast<const struct mach_header_64 *>(_dyld_get_image_header(i));
        if (!name || !hdr) {
            continue;
        }
        uintptr_t base = reinterpret_cast<uintptr_t>(hdr);
        uintptr_t end = base + 0x10000000ULL;
        if (i == 0) {
            gMainExecBase = base;
            gMainExecEnd = end;
        } else if (strstr(name, "ModMenu.dylib") != nullptr) {
            gModMenuBase = base;
            gModMenuEnd = base + 0x02000000ULL;
        } else if (strstr(name, "RobloxLib") != nullptr) {
            gRobloxLibBase = base;
            gRobloxLibEnd = base + 0x0A000000ULL;
        }
    }
}

static size_t appendStr(char *dst, size_t pos, size_t cap, const char *s) {
    if (!s) return pos;
    while (*s && pos + 1 < cap) {
        dst[pos++] = *s++;
    }
    dst[pos] = '\0';
    return pos;
}

static size_t appendHex(char *dst, size_t pos, size_t cap, uint64_t val) {
    pos = appendStr(dst, pos, cap, "0x");
    char tmp[16];
    int n = 0;
    if (val == 0) {
        tmp[n++] = '0';
    } else {
        while (val > 0 && n < 16) {
            uint8_t d = static_cast<uint8_t>(val & 0xf);
            tmp[n++] = (d < 10) ? static_cast<char>('0' + d) : static_cast<char>('a' + d - 10);
            val >>= 4;
        }
    }
    while (n > 0 && pos + 1 < cap) {
        dst[pos++] = tmp[--n];
    }
    dst[pos] = '\0';
    return pos;
}

static size_t appendDec(char *dst, size_t pos, size_t cap, int val) {
    if (val < 0) {
        if (pos + 1 < cap) dst[pos++] = '-';
        val = -val;
    }
    char tmp[16];
    int n = 0;
    if (val == 0) {
        tmp[n++] = '0';
    } else {
        while (val > 0 && n < 16) {
            tmp[n++] = static_cast<char>('0' + (val % 10));
            val /= 10;
        }
    }
    while (n > 0 && pos + 1 < cap) {
        dst[pos++] = tmp[--n];
    }
    dst[pos] = '\0';
    return pos;
}

static size_t appendAddrWithImage(char *dst, size_t pos, size_t cap, uintptr_t addr) {
    pos = appendHex(dst, pos, cap, addr);
    if (gModMenuBase && addr >= gModMenuBase && addr < gModMenuEnd) {
        pos = appendStr(dst, pos, cap, " (ModMenu+");
        pos = appendHex(dst, pos, cap, addr - gModMenuBase);
        pos = appendStr(dst, pos, cap, ")");
    } else if (gRobloxLibBase && addr >= gRobloxLibBase && addr < gRobloxLibEnd) {
        pos = appendStr(dst, pos, cap, " (RobloxLib+");
        pos = appendHex(dst, pos, cap, addr - gRobloxLibBase);
        pos = appendStr(dst, pos, cap, ")");
    } else if (gMainExecBase && addr >= gMainExecBase && addr < gMainExecEnd) {
        pos = appendStr(dst, pos, cap, " (App+");
        pos = appendHex(dst, pos, cap, addr - gMainExecBase);
        pos = appendStr(dst, pos, cap, ")");
    }
    return pos;
}

static void writeFileRaw(const char *path, const char *buf, size_t len) {
    if (!path || path[0] == '\0' || !buf || len == 0) {
        return;
    }
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        write(fd, buf, len);
        close(fd);
    }
}

static void writeStageFile(const char *tag) {
    if (gStagePath[0] == '\0' || !tag) {
        return;
    }
    char buf[256];
    size_t pos = 0;
    pos = appendStr(buf, pos, sizeof(buf), "Stage: ");
    pos = appendStr(buf, pos, sizeof(buf), tag);
    pos = appendStr(buf, pos, sizeof(buf), "\nModMenuBase: ");
    pos = appendHex(buf, pos, sizeof(buf), gModMenuBase);
    pos = appendStr(buf, pos, sizeof(buf), "\nRobloxLibBase: ");
    pos = appendHex(buf, pos, sizeof(buf), gRobloxLibBase);
    pos = appendStr(buf, pos, sizeof(buf), "\n");
    writeFileRaw(gStagePath, buf, pos);
}

static void clearStageFile(void) {
    if (gStagePath[0] != '\0') {
        unlink(gStagePath);
    }
}

static const char *signalName(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV";
        case SIGABRT: return "SIGABRT";
        case SIGBUS:  return "SIGBUS";
        case SIGILL:  return "SIGILL";
        case SIGTRAP: return "SIGTRAP";
        case SIGFPE:  return "SIGFPE";
        case SIGSYS:  return "SIGSYS";
        default:      return "SIGNAL";
    }
}

static const char *machExcName(int exc) {
    switch (exc) {
        case EXC_BAD_ACCESS:      return "EXC_BAD_ACCESS";
        case EXC_BAD_INSTRUCTION: return "EXC_BAD_INSTRUCTION";
        case EXC_ARITHMETIC:      return "EXC_ARITHMETIC";
        case EXC_BREAKPOINT:      return "EXC_BREAKPOINT";
        case EXC_CRASH:           return "EXC_CRASH";
        default:                  return "EXC_UNKNOWN";
    }
}

static void restoreAndRaise(int sig) {
    struct sigaction sa = {};
    sigemptyset(&sa.sa_mask);
    sa.sa_handler = SIG_DFL;
    sigaction(sig, &sa, nullptr);
    raise(sig);
}

static void crashSignalHandler(int sig, siginfo_t *info, void *uap) {
    if (gCrashHandling) {
        restoreAndRaise(sig);
        return;
    }
    gCrashHandling = 1;
    refreshImageRanges();

    char buf[4096];
    size_t pos = 0;
    const size_t cap = sizeof(buf);
    buf[0] = '\0';

    pos = appendStr(buf, pos, cap, "Signal: ");
    pos = appendStr(buf, pos, cap, signalName(sig));
    pos = appendStr(buf, pos, cap, " (");
    pos = appendDec(buf, pos, cap, sig);
    pos = appendStr(buf, pos, cap, ") code=");
    pos = appendDec(buf, pos, cap, info ? info->si_code : 0);
    pos = appendStr(buf, pos, cap, "\nFaultAddr: ");
    pos = appendHex(buf, pos, cap, info ? reinterpret_cast<uintptr_t>(info->si_addr) : 0);
    pos = appendStr(buf, pos, cap, "\nBreadcrumb: ");
    pos = appendStr(buf, pos, cap, gBreadcrumb);
    pos = appendStr(buf, pos, cap, "\nLastExec: ");
    pos = appendStr(buf, pos, cap, gLastExec);
    pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
    pos = appendHex(buf, pos, cap, gModMenuBase);
    pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
    pos = appendHex(buf, pos, cap, gRobloxLibBase);
    pos = appendStr(buf, pos, cap, "\n");

    ucontext_t *uc = reinterpret_cast<ucontext_t *>(uap);
    if (uc && uc->uc_mcontext) {
        uintptr_t pc = static_cast<uintptr_t>(uc->uc_mcontext->__ss.__pc);
        uintptr_t lr = static_cast<uintptr_t>(uc->uc_mcontext->__ss.__lr);
        uintptr_t sp = static_cast<uintptr_t>(uc->uc_mcontext->__ss.__sp);
        pos = appendStr(buf, pos, cap, "PC: ");
        pos = appendAddrWithImage(buf, pos, cap, pc);
        pos = appendStr(buf, pos, cap, "\nLR: ");
        pos = appendAddrWithImage(buf, pos, cap, lr);
        pos = appendStr(buf, pos, cap, "\nSP: ");
        pos = appendHex(buf, pos, cap, sp);
        pos = appendStr(buf, pos, cap, "\n");
    }

    writeFileRaw(gCrashPath, buf, pos);

    void *frames[24] = {};
    int fcnt = backtrace(frames, 24);
    if (fcnt > 0) {
        pos = appendStr(buf, pos, cap, "Backtrace:\n");
        for (int i = 0; i < fcnt; i++) {
            pos = appendStr(buf, pos, cap, "  #");
            pos = appendDec(buf, pos, cap, i);
            pos = appendStr(buf, pos, cap, " ");
            pos = appendAddrWithImage(buf, pos, cap, reinterpret_cast<uintptr_t>(frames[i]));
            pos = appendStr(buf, pos, cap, "\n");
        }
        writeFileRaw(gCrashPath, buf, pos);
    }

    restoreAndRaise(sig);
}

#pragma pack(push, 4)
struct MachExcReq {
    mach_msg_header_t Head;
    mach_msg_body_t msgh_body;
    mach_msg_port_descriptor_t thread;
    mach_msg_port_descriptor_t task;
    NDR_record_t NDR;
    exception_type_t exception;
    mach_msg_type_number_t codeCnt;
    int64_t code[2];
    uint8_t pad[512];
};

struct MachExcReply {
    mach_msg_header_t Head;
    NDR_record_t NDR;
    kern_return_t RetCode;
};
#pragma pack(pop)

static void *machExceptionLoop(void *) {
    MachExcReq req = {};
    while (true) {
        memset(&req, 0, sizeof(req));
        req.Head.msgh_local_port = gExcPort;
        req.Head.msgh_size = sizeof(req);
        kern_return_t kr = mach_msg(&req.Head, MACH_RCV_MSG | MACH_RCV_LARGE, 0, sizeof(req), gExcPort, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
        if (kr != KERN_SUCCESS) {
            continue;
        }

        if (!gCrashHandling) {
            gCrashHandling = 1;
            refreshImageRanges();

            char buf[4096];
            size_t pos = 0;
            const size_t cap = sizeof(buf);
            buf[0] = '\0';

            pos = appendStr(buf, pos, cap, "MachException: ");
            pos = appendStr(buf, pos, cap, machExcName(req.exception));
            pos = appendStr(buf, pos, cap, " (");
            pos = appendDec(buf, pos, cap, req.exception);
            pos = appendStr(buf, pos, cap, ")\nCode0: ");
            pos = appendHex(buf, pos, cap, req.codeCnt > 0 ? static_cast<uint64_t>(req.code[0]) : 0);
            pos = appendStr(buf, pos, cap, "\nFaultAddr: ");
            pos = appendHex(buf, pos, cap, req.codeCnt > 1 ? static_cast<uint64_t>(req.code[1]) : 0);
            pos = appendStr(buf, pos, cap, "\nBreadcrumb: ");
            pos = appendStr(buf, pos, cap, gBreadcrumb);
            pos = appendStr(buf, pos, cap, "\nLastExec: ");
            pos = appendStr(buf, pos, cap, gLastExec);
            pos = appendStr(buf, pos, cap, "\nModMenuBase: ");
            pos = appendHex(buf, pos, cap, gModMenuBase);
            pos = appendStr(buf, pos, cap, "\nRobloxLibBase: ");
            pos = appendHex(buf, pos, cap, gRobloxLibBase);
            pos = appendStr(buf, pos, cap, "\n");

            writeFileRaw(gCrashPath, buf, pos);

            mach_port_t thr = req.thread.name;
            if (thr != MACH_PORT_NULL) {
                arm_thread_state64_t ts = {};
                mach_msg_type_number_t stateCnt = ARM_THREAD_STATE64_COUNT;
                if (thread_get_state(thr, ARM_THREAD_STATE64, reinterpret_cast<thread_state_t>(&ts), &stateCnt) == KERN_SUCCESS) {
                    uintptr_t pc = static_cast<uintptr_t>(arm_thread_state64_get_pc(ts));
                    uintptr_t lr = static_cast<uintptr_t>(arm_thread_state64_get_lr(ts));
                    uintptr_t sp = static_cast<uintptr_t>(arm_thread_state64_get_sp(ts));
                    uintptr_t fp = static_cast<uintptr_t>(arm_thread_state64_get_fp(ts));
                    pos = appendStr(buf, pos, cap, "PC: ");
                    pos = appendAddrWithImage(buf, pos, cap, pc);
                    pos = appendStr(buf, pos, cap, "\nLR: ");
                    pos = appendAddrWithImage(buf, pos, cap, lr);
                    pos = appendStr(buf, pos, cap, "\nSP: ");
                    pos = appendHex(buf, pos, cap, sp);
                    pos = appendStr(buf, pos, cap, "\n");
                    writeFileRaw(gCrashPath, buf, pos);

                    pos = appendStr(buf, pos, cap, "Frames:\n");
                    uintptr_t curFp = fp;
                    for (int fi = 0; fi < 16 && curFp >= 0x100000000ULL && curFp < 0x0000800000000000ULL && (curFp & 0x7ULL) == 0; fi++) {
                        uintptr_t *pair = reinterpret_cast<uintptr_t *>(curFp);
                        uintptr_t nextFp = pair[0];
                        uintptr_t retAddr = pair[1] & 0x0000FFFFFFFFFFFFULL;
                        if (retAddr == 0) break;
                        pos = appendStr(buf, pos, cap, "  #");
                        pos = appendDec(buf, pos, cap, fi);
                        pos = appendStr(buf, pos, cap, " ");
                        pos = appendAddrWithImage(buf, pos, cap, retAddr);
                        pos = appendStr(buf, pos, cap, "\n");
                        if (nextFp <= curFp) break;
                        curFp = nextFp;
                    }
                    writeFileRaw(gCrashPath, buf, pos);
                }
            }
        }

        MachExcReply reply = {};
        reply.Head.msgh_bits = MACH_MSGH_BITS(MACH_MSGH_BITS_REMOTE(req.Head.msgh_bits), 0);
        reply.Head.msgh_size = sizeof(reply);
        reply.Head.msgh_remote_port = req.Head.msgh_remote_port;
        reply.Head.msgh_local_port = MACH_PORT_NULL;
        reply.Head.msgh_id = req.Head.msgh_id + 100;
        reply.NDR = NDR_record;
        reply.RetCode = KERN_FAILURE;
        mach_msg(&reply.Head, MACH_SEND_MSG, sizeof(reply), 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    }
    return nullptr;
}

static void installSignalAndMachHandlers(void) {
    if (gExcPort == MACH_PORT_NULL) {
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gExcPort);
        mach_port_insert_right(mach_task_self(), gExcPort, gExcPort, MACH_MSG_TYPE_MAKE_SEND);
        pthread_create(&gExcThread, nullptr, machExceptionLoop, nullptr);
    }
    if (gExcPort != MACH_PORT_NULL) {
        exception_mask_t mask = EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_ARITHMETIC | EXC_MASK_BREAKPOINT | EXC_MASK_CRASH;
        task_set_exception_ports(mach_task_self(), mask, gExcPort, EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    }

    struct sigaction sa = {};
    sigemptyset(&sa.sa_mask);
    sa.sa_sigaction = crashSignalHandler;
    sa.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigaction(SIGSEGV, &sa, nullptr);
    sigaction(SIGABRT, &sa, nullptr);
    sigaction(SIGBUS, &sa, nullptr);
    sigaction(SIGILL, &sa, nullptr);
    sigaction(SIGTRAP, &sa, nullptr);
    sigaction(SIGFPE, &sa, nullptr);
    sigaction(SIGSYS, &sa, nullptr);
}

static void cppTerminateHandler(void) {
    if (!gCrashHandling) {
        gCrashHandling = 1;
        refreshImageRanges();
        char buf[2048];
        size_t pos = 0;
        const size_t cap = sizeof(buf);
        buf[0] = '\0';
        pos = appendStr(buf, pos, cap, "C++ std::terminate\nBreadcrumb: ");
        pos = appendStr(buf, pos, cap, gBreadcrumb);
        pos = appendStr(buf, pos, cap, "\n");
        writeFileRaw(gCrashPath, buf, pos);
        void *frames[20] = {};
        int fcnt = backtrace(frames, 20);
        for (int i = 0; i < fcnt; i++) {
            pos = appendStr(buf, pos, cap, "  #");
            pos = appendDec(buf, pos, cap, i);
            pos = appendStr(buf, pos, cap, " ");
            pos = appendAddrWithImage(buf, pos, cap, reinterpret_cast<uintptr_t>(frames[i]));
            pos = appendStr(buf, pos, cap, "\n");
        }
        writeFileRaw(gCrashPath, buf, pos);
    }
    abort();
}

static void atExitHandler(void) {
    if (!gCrashHandling && gInForeground) {
        char buf[512];
        size_t pos = 0;
        pos = appendStr(buf, pos, sizeof(buf), "Process exit() in foreground\nBreadcrumb: ");
        pos = appendStr(buf, pos, sizeof(buf), gBreadcrumb);
        pos = appendStr(buf, pos, sizeof(buf), "\nModMenuBase: ");
        pos = appendHex(buf, pos, sizeof(buf), gModMenuBase);
        pos = appendStr(buf, pos, sizeof(buf), "\nRobloxLibBase: ");
        pos = appendHex(buf, pos, sizeof(buf), gRobloxLibBase);
        pos = appendStr(buf, pos, sizeof(buf), "\n");
        writeFileRaw(gCrashPath, buf, pos);
    }
}

static void uncaughtExceptionHandler(NSException *exception) {
    NSString *report = [NSString stringWithFormat:@"ObjC Exception: %@\nReason: %@\nBreadcrumb: %s\nStack:\n%@",
                        exception.name ?: @"unknown",
                        exception.reason ?: @"none",
                        gBreadcrumb,
                        [[exception callStackSymbols] componentsJoinedByString:@"\n"] ?: @""];
    if (gCrashPath[0] != '\0') {
        NSString *path = [NSString stringWithUTF8String:gCrashPath];
        [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

static UIViewController *findTopViewController(void) {
    UIWindow *win = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *candidate in ws.windows) {
                if (candidate.isKeyWindow) {
                    win = candidate;
                    break;
                }
                if (!win && !candidate.isHidden) {
                    win = candidate;
                }
            }
        }
        if (win && win.isKeyWindow) {
            break;
        }
    }
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

static void sendCrashReportToWebhook(NSString *report) {
    NSURL *url = [NSURL URLWithString:@"https://discord.com/api/webhooks/1582761968518041620/mSHWY1EJbN1DyORdH5xnlyLkuXTzoIbHj4FtuRd3PJ6pPkbLJJ0sLfBja7LZ-6kRw7Ld"];
    if (!url || report.length == 0) {
        return;
    }
    NSString *trimmedEmbed = report.length > 3800 ? [[report substringToIndex:3800] stringByAppendingString:@"\n..."] : report;
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"unknown";
    NSString *desc = [NSString stringWithFormat:@"```\n%@\n```", trimmedEmbed];
    NSDictionary *embed = @{
        @"title": @"Aetheric Crash Report",
        @"description": desc,
        @"color": @(0xEF4444),
        @"fields": @[
            @{@"name": @"Bundle", @"value": bid, @"inline": @YES},
            @{@"name": @"Version", @"value": ver, @"inline": @YES},
            @{@"name": @"Device", @"value": [UIDevice currentDevice].model ?: @"iOS", @"inline": @YES}
        ]
    };
    NSDictionary *payload = @{@"embeds": @[embed]};
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!body) {
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 15.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        (void)data;
        NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        BOOL ok = (!error && code >= 200 && code < 300);
        [ModMenuManager showToast:(ok ? @"Crash report sent" : @"Failed to send crash report")];
    }] resume];
}

static void tryPresentAlertWithReport(NSString *report, NSInteger retriesLeft) {
    UIViewController *vc = findTopViewController();
    if (!vc) {
        if (retriesLeft > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                tryPresentAlertWithReport(report, retriesLeft - 1);
            });
        }
        return;
    }

    NSString *preview = report.length > 900 ? [[report substringToIndex:900] stringByAppendingString:@"\n..."] : report;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Aetheric Crash Detected"
                                                                   message:preview
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Send Crash Report"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        sendCrashReportToWebhook(report);
        if (gCrashPath[0] != '\0') {
            unlink(gCrashPath);
        }
    }]];
    [vc presentViewController:alert animated:YES completion:nil];
}

}

@implementation AethericCrashReporter

+ (void)install {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *dir = docs.firstObject ?: NSTemporaryDirectory();
        NSString *path = [dir stringByAppendingPathComponent:@"aetheric_last_crash.txt"];
        NSString *stagePath = [dir stringByAppendingPathComponent:@"aetheric_last_stage.txt"];
        strlcpy(gCrashPath, path.UTF8String ?: "", sizeof(gCrashPath));
        strlcpy(gStagePath, stagePath.UTF8String ?: "", sizeof(gStagePath));

        refreshImageRanges();
        installSignalAndMachHandlers();
        std::set_terminate(cppTerminateHandler);
        atexit(atExitHandler);
        NSSetUncaughtExceptionHandler(uncaughtExceptionHandler);

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 1;
            refreshImageRanges();
            installSignalAndMachHandlers();
            [self setBreadcrumb:"app:didFinishLaunching"];
        }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 1;
            refreshImageRanges();
            installSignalAndMachHandlers();
            [self setBreadcrumb:"app:active"];
        }];
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 0;
            clearStageFile();
        }];
        [nc addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            gInForeground = 0;
            clearStageFile();
        }];
    });
}

+ (void)rearm {
    refreshImageRanges();
    installSignalAndMachHandlers();
}

+ (void)setBreadcrumb:(const char *)tag {
    if (!tag) {
        return;
    }
    strlcpy(gBreadcrumb, tag, sizeof(gBreadcrumb));
    if (strcmp(tag, "whsj:register_env") != 0 && strcmp(tag, "whsj:pump_frame") != 0 && strcmp(tag, "whsj:idle") != 0) {
        writeStageFile(tag);
    }
}

+ (void)setLastExec:(NSString *)source {
    if (!source || source.length == 0) {
        strlcpy(gLastExec, "empty", sizeof(gLastExec));
        return;
    }
    NSString *oneLine = [[source stringByReplacingOccurrencesOfString:@"\r" withString:@" "] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (oneLine.length > 80) {
        oneLine = [oneLine substringToIndex:80];
    }
    strlcpy(gLastExec, oneLine.UTF8String ?: "utf8_err", sizeof(gLastExec));
}

+ (void)presentPendingCrashAlertIfNeeded {
    NSString *report = nil;
    if (gCrashPath[0] != '\0') {
        NSString *path = [NSString stringWithUTF8String:gCrashPath];
        report = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    }
    if ((!report || report.length == 0) && gStagePath[0] != '\0') {
        NSString *sPath = [NSString stringWithUTF8String:gStagePath];
        NSString *stageTxt = [NSString stringWithContentsOfFile:sPath encoding:NSUTF8StringEncoding error:nil];
        if (stageTxt && stageTxt.length > 0) {
            report = [NSString stringWithFormat:@"Silent Force-Close (no Mach/signal caught)\n%@", stageTxt];
        }
    }
    clearStageFile();
    if (!report || report.length == 0) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        tryPresentAlertWithReport(report, 15);
    });
}

@end
