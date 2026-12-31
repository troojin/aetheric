#import "ui/WebMenu.h"
#import "ui/MenuView.h"
#import "ui/MenuHTML.h"
#import <WebKit/WebKit.h>
#import "fs/VirtualFS.h"

void AethericSetFpsCap(int32_t fps);

static NSString *const kShim =
@"(function(){var H=window.webkit.messageHandlers.aetheric,q={},n=1,of=window.fetch;"
"window.__AETHERIC_IOS__=true;window.__AETHERIC_DEVICE_ID__='__DEV__';"
"window.open=function(u){H.postMessage({type:'openUrl',url:String(u)});return null;};"
"window.__ahRes=function(id,st,h,b,err){var r=q[id];if(!r)return;delete q[id];"
"if(err){r.rej(new TypeError(err));return;}"
"var bin=atob(b),u=new Uint8Array(bin.length);for(var i=0;i<bin.length;i++)u[i]=bin.charCodeAt(i);"
"r.res(new Response((st===204||st===304)?null:u,{status:st,headers:h}));};"
"window.fetch=function(input,init){var url=typeof input==='string'?input:((input&&input.url)||String(input));"
"if(!/^https?:/i.test(url))return of.apply(this,arguments);init=init||{};"
"var method=String(init.method||(input&&input.method)||'GET').toUpperCase();var h={};var hh=init.headers||(input&&input.headers);"
"if(hh){if(Array.isArray(hh))hh.forEach(function(p){h[p[0]]=p[1]});else if(typeof hh.forEach==='function')hh.forEach(function(v,k){h[k]=v});else for(var k in hh)h[k]=hh[k];}"
"var body=init.body==null?'':String(init.body);"
"return new Promise(function(res,rej){var id=n++;q[id]={res:res,rej:rej};var sg=init.signal;"
"if(sg){if(sg.aborted){delete q[id];rej(new DOMException('Aborted','AbortError'));return;}"
"sg.addEventListener('abort',function(){if(q[id]){delete q[id];rej(new DOMException('Aborted','AbortError'));}});}"
"H.postMessage({type:'http',id:id,method:method,url:url,headers:h,body:body});});};})();";

static NSString *const kSync =
@"try{var s=JSON.parse(localStorage.getItem('aetheric-menu-settings')||'{}');"
"['antiAfk','bgKeepAlive'].forEach(function(k){if(k in s)window.webkit.messageHandlers.aetheric.postMessage({type:'setting',key:k,value:!!s[k]})});"
"if('fpsCap' in s)window.webkit.messageHandlers.aetheric.postMessage({type:'fpsCap',value:+s.fpsCap||0})}catch(e){}";

@interface AWWindow : UIWindow
@property (nonatomic, assign) CGRect logo;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, assign) BOOL edge;
@end

@implementation AWWindow

- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    if (self.closed) {
        BOOL inLogo = !CGRectIsEmpty(self.logo) && CGRectContainsPoint(CGRectInset(self.logo, -8, -8), p);
        BOOL inEdge = self.edge && (p.x < 22 || p.x > self.bounds.size.width - 22);
        if (!inLogo && !inEdge) return nil;
    }
    UIView *v = [super hitTest:p withEvent:e];
    if (v == self || v == self.rootViewController.view) return nil;
    return v;
}

@end

@interface AWHost : NSObject <WKScriptMessageHandler, WKNavigationDelegate, UIScrollViewDelegate>
@property (nonatomic, strong) AWWindow *win;
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) UIVisualEffectView *blur;
@property (nonatomic, strong) NSMutableArray<NSString *> *pending;
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign) int reloadCount;
@property (nonatomic, copy) void (^run)(NSString *);
@end

static AWHost *gHost = nil;
static void (^gRun)(NSString *) = nil;

static NSString *jq(NSString *s) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:@[s ?: @""] options:0 error:nil];
    NSString *j = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    return [j substringWithRange:NSMakeRange(1, j.length - 2)];
}

static UIWindow *awGameWindow(UIWindow *excludeWin) {
    UIWindow *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *candidate in ws.windows) {
            if (candidate == excludeWin || candidate.isHidden || candidate.windowLevel >= UIWindowLevelAlert) {
                continue;
            }
            if (candidate.windowLevel == UIWindowLevelNormal) {
                return candidate;
            }
            if (!fallback) fallback = candidate;
        }
    }
    return fallback;
}

static void awSyncKeyWindow(AWWindow *menuWin, BOOL open) {
    if (!menuWin) return;
    if (open) {
        if (!menuWin.isKeyWindow) {
            [menuWin makeKeyWindow];
        }
    } else if (menuWin.isKeyWindow) {
        UIWindow *gw = awGameWindow(menuWin);
        if (gw) {
            [gw makeKeyWindow];
        }
    }
}

@implementation AWHost

- (instancetype)init {
    self = [super init];
    self.pending = [NSMutableArray array];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
        [self js:@"window.__ahWake&&window.__ahWake()"];
    }];
    return self;
}

- (UIWindowScene *)scene {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (s.activationState == UISceneActivationStateForegroundActive && [s isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)s;
    }
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)s;
    }
    return nil;
}

- (void)build {
    UIWindowScene *sc = [self scene];
    if (sc) {
        self.win = [[AWWindow alloc] initWithWindowScene:sc];
        self.win.frame = sc.coordinateSpace.bounds;
    } else {
        self.win = [[AWWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor clearColor];
    self.blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    self.blur.frame = vc.view.bounds;
    self.blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.blur.alpha = 0;
    self.blur.userInteractionEnabled = NO;
    [vc.view addSubview:self.blur];

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    NSString *dev = [[[UIDevice currentDevice] identifierForVendor] UUIDString] ?: @"unknown";
    WKUserScript *us = [[WKUserScript alloc] initWithSource:[kShim stringByReplacingOccurrencesOfString:@"__DEV__" withString:dev] injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
    [cfg.userContentController addUserScript:us];
    [cfg.userContentController addScriptMessageHandler:self name:@"aetheric"];
    cfg.allowsInlineMediaPlayback = YES;
    self.web = [[WKWebView alloc] initWithFrame:vc.view.bounds configuration:cfg];
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.web.opaque = NO;
    self.web.backgroundColor = [UIColor clearColor];
    self.web.scrollView.backgroundColor = [UIColor clearColor];
    self.web.scrollView.scrollEnabled = NO;
    self.web.scrollView.delegate = self;
    self.web.scrollView.bounces = NO;
    self.web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.web.navigationDelegate = self;
    [vc.view addSubview:self.web];

    self.win.rootViewController = vc;
    self.win.windowLevel = UIWindowLevelAlert + 100;
    self.win.backgroundColor = [UIColor clearColor];
    self.win.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.win.closed = YES;
    self.win.hidden = NO;

    [self loadMenuHTML];
}

- (void)loadMenuHTML {
    self.ready = NO;
    NSString *h = [[NSString alloc] initWithBytes:kMenuHtml length:kMenuHtmlLen encoding:NSUTF8StringEncoding];
    h = [h stringByReplacingOccurrencesOfString:@"window.Aetheric = { executeSource, toast, appendLog, appendRobloxLog };"
        withString:@"window.Aetheric = { executeSource, toast, appendLog, appendRobloxLog, show(){state.exited=false;state.hidden=false;origLayout();syncVisibility();}, hide(){state.exited=true;state.hidden=true;origLayout();syncVisibility();}, toggle(){(state.hidden||state.exited)?this.show():this.hide();} };"];
    [self.web loadHTMLString:h baseURL:[NSURL URLWithString:@"https://aetheric.local/"]];
}

- (void)scrollViewDidScroll:(UIScrollView *)sv {
    if (sv.contentOffset.x != 0 || sv.contentOffset.y != 0) sv.contentOffset = CGPointZero;
}

- (void)js:(NSString *)c {
    if (!self.ready) {
        [self.pending addObject:c];
        return;
    }
    [self.web evaluateJavaScript:c completionHandler:nil];
}

- (void)retryLoadHtml {
    if (self.reloadCount >= 3 || self != gHost) return;
    self.reloadCount++;
    __weak AWHost *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AWHost *s = me;
        if (!s || s != gHost || !s.web) return;
        [s loadMenuHTML];
    });
}

- (void)webView:(WKWebView *)w didFinishNavigation:(WKNavigation *)n {
    [w evaluateJavaScript:kSync completionHandler:nil];
    self.ready = YES;
    for (NSString *c in self.pending) [w evaluateJavaScript:c completionHandler:nil];
    [self.pending removeAllObjects];
    __weak AWHost *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AWHost *s = me;
        if (!s || s != gHost) return;
        [s.web evaluateJavaScript:@"typeof window.Aetheric==='object'" completionHandler:^(id r, NSError *e) {
            (void)e;
            if (s != gHost) return;
            if (![r boolValue]) {
                [s retryLoadHtml];
            } else {
                s.reloadCount = 0;
            }
        }];
    });
}

- (void)webView:(WKWebView *)w didFailNavigation:(WKNavigation *)n withError:(NSError *)e {
    [self retryLoadHtml];
}

- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(WKNavigation *)n withError:(NSError *)e {
    [self retryLoadHtml];
}

- (void)webView:(WKWebView *)w decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))h {
    NSString *u = a.request.URL.absoluteString;
    BOOL ok = a.navigationType == WKNavigationTypeOther && ([u hasPrefix:@"https://aetheric.local"] || [u hasPrefix:@"about:"]);
    h(ok ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)w {
    [self loadMenuHTML];
}

- (void)setOpen:(BOOL)o {
    awSyncKeyWindow(self.win, o);
    [UIView animateWithDuration:0.22 animations:^{
        self.blur.alpha = o ? 1 : 0;
    }];
}

- (void)userContentController:(WKUserContentController *)ucc didReceiveScriptMessage:(WKScriptMessage *)msg {
    if (![msg.body isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *m = msg.body;
    NSString *t = m[@"type"];
    if ([t isEqualToString:@"execute"]) {
        NSString *src = m[@"source"];
        if (src.length && gRun) gRun(src);
    } else if ([t isEqualToString:@"setting"]) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSMutableDictionary *d = [([ud dictionaryForKey:@"aetheric-menu-settings"] ?: @{}) mutableCopy];
        d[m[@"key"]] = @([m[@"value"] boolValue]);
        [ud setObject:d forKey:@"aetheric-menu-settings"];
    } else if ([t isEqualToString:@"fpsCap"]) {
        AethericSetFpsCap([m[@"value"] intValue]);
    } else if ([t isEqualToString:@"logoRect"]) {
        self.win.logo = CGRectMake([m[@"x"] doubleValue], [m[@"y"] doubleValue], [m[@"w"] doubleValue], [m[@"h"] doubleValue]);
        BOOL hid = [m[@"hidden"] boolValue];
        BOOL logo = [m[@"showLogo"] boolValue];
        NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"aetheric-menu-settings"];
        BOOL swipe = d[@"swipe"] ? [d[@"swipe"] boolValue] : YES;
        self.win.edge = hid && !logo && swipe;
        self.win.closed = hid;
        [self setOpen:!hid];
    } else if ([t isEqualToString:@"copyText"]) {
        [UIPasteboard generalPasteboard].string = m[@"text"] ?: @"";
    } else if ([t isEqualToString:@"readClip"]) {
        NSString *s = [UIPasteboard generalPasteboard].string ?: @"";
        [self js:[NSString stringWithFormat:@"window.__aethericResolveClip(%d,%@)", [m[@"id"] intValue], jq(s)]];
    } else if ([t isEqualToString:@"openUrl"]) {
        NSURL *u = [NSURL URLWithString:m[@"url"] ?: @""];
        if (u && ([u.scheme isEqualToString:@"https"] || [u.scheme isEqualToString:@"http"])) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIApplication *app = [UIApplication sharedApplication];
                __weak AWHost *me = self;
                [app openURL:u options:@{} completionHandler:^(BOOL ok) {
                    if (ok) return;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        AWHost *s = me;
                        if (s && s.win && s.win.windowScene) {
                            [s.win.windowScene openURL:u options:nil completionHandler:^(BOOL ok2) {
                                if (!ok2) {
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                        [s js:@"window.Aetheric&&window.Aetheric.toast(\"Couldn't open Safari. Link copied, paste in browser.\")"];
                                    });
                                }
                            }];
                        }
                    });
                }];
            });
        }
    } else if ([t isEqualToString:@"setUiMode"]) {
        BOOL on = [m[@"html"] boolValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            [ModMenuManager setHTMLMode:on];
        });
    } else if ([t isEqualToString:@"autoexec"]) {
        NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"];
        NSString *n = [[[NSString stringWithFormat:@"%@", m[@"name"] ?: @""] componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
        NSString *rel = [NSString stringWithFormat:@"autoexec/%@.lua", n.length ? n : @"script"];
        if ([m[@"on"] boolValue]) [[AethericVirtualFS shared] writeText:m[@"code"] ?: @"" atRelativePath:rel error:nil];
        else [[AethericVirtualFS shared] deleteAtRelativePath:rel error:nil];
    } else if ([t isEqualToString:@"http"]) {
        [self http:m];
    }
}

- (void)http:(NSDictionary *)m {
    int rid = [m[@"id"] intValue];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:m[@"url"] ?: @""]];
    r.HTTPMethod = [(m[@"method"] ?: @"GET") uppercaseString];
    r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    r.timeoutInterval = 20;
    [r setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148" forHTTPHeaderField:@"User-Agent"];
    NSDictionary *hs = m[@"headers"];
    for (NSString *k in hs) [r setValue:[NSString stringWithFormat:@"%@", hs[k]] forHTTPHeaderField:k];
    NSString *body = m[@"body"];
    if (body.length && ![r.HTTPMethod isEqualToString:@"GET"] && ![r.HTTPMethod isEqualToString:@"HEAD"]) {
        r.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    }
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *err) {
        NSString *code;
        if (err) {
            code = [NSString stringWithFormat:@"window.__ahRes(%d,0,{},\"\",%@)", rid, jq(err.localizedDescription)];
        } else {
            NSHTTPURLResponse *h = (NSHTTPURLResponse *)resp;
            NSString *ct = [h valueForHTTPHeaderField:@"Content-Type"] ?: @"";
            NSData *dd = d.length > 12 * 1024 * 1024 ? [d subdataWithRange:NSMakeRange(0, 12 * 1024 * 1024)] : d;
            code = [NSString stringWithFormat:@"window.__ahRes(%d,%ld,{\"content-type\":%@},\"%@\",null)", rid, (long)h.statusCode, jq(ct), [dd base64EncodedStringWithOptions:0] ?: @""];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self js:code];
        });
    }] resume];
}

- (void)teardown {
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"aetheric"];
    self.web.navigationDelegate = nil;
    self.win.hidden = YES;
    self.win.rootViewController = nil;
    self.win = nil;
    self.web = nil;
}

@end

@implementation AethericWebMenu

+ (BOOL)active {
    return gHost != nil;
}

+ (void)setRunHandler:(void (^)(NSString *))handler {
    gRun = [handler copy];
}

+ (void)setupWithRunHandler:(void (^)(NSString *))handler {
    gRun = [handler copy];
    if (gHost) return;
    gHost = [AWHost new];
    [gHost build];
}

+ (void)show {
    [gHost js:@"window.Aetheric&&window.Aetheric.show()"];
}

+ (void)hide {
    [gHost js:@"window.Aetheric&&window.Aetheric.hide()"];
}

+ (void)toggle {
    [gHost js:@"window.Aetheric&&window.Aetheric.toggle()"];
}

+ (void)toast:(NSString *)msg {
    [gHost js:[NSString stringWithFormat:@"window.Aetheric&&window.Aetheric.toast(%@)", jq(msg)]];
}

+ (void)log:(NSString *)msg {
    [gHost js:[NSString stringWithFormat:@"window.appendLog&&window.appendLog(%@)", jq(msg)]];
}

+ (void)robloxLog:(NSString *)msg {
    [gHost js:[NSString stringWithFormat:@"window.appendRobloxLog&&window.appendRobloxLog(%@)", jq(msg)]];
}

+ (void)unload {
    AWHost *h = gHost;
    gHost = nil;
    [h teardown];
}

@end
