#import "ui/MenuView.h"
#import "ui/WebMenu.h"
#import "crash/CrashReporter.h"
#import "ui/AethericIconData.h"
#import "ui/StarfieldData.h"
#import "fs/VirtualFS.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static UIColor *ovrSidebarBg(void) { return [UIColor colorWithRed:0.024 green:0.024 blue:0.024 alpha:0.84]; }
static UIColor *ovrPanelBg(void) { return [UIColor colorWithRed:0.0 green:0.0 blue:0.0 alpha:0.42]; }
static UIColor *ovrCardBg(void) { return [UIColor colorWithWhite:1.0 alpha:0.03]; }
static UIColor *ovrTileBg(void) { return [UIColor colorWithWhite:1.0 alpha:0.06]; }
static UIColor *ovrHoverColor(void) { return [UIColor colorWithWhite:1.0 alpha:0.07]; }
static UIColor *ovrBorderColor(void) { return [UIColor colorWithWhite:1.0 alpha:0.10]; }
static UIColor *ovrBorderHoverColor(void) { return [UIColor colorWithWhite:1.0 alpha:0.25]; }
static UIColor *ovrWhiteColor(void) { return [UIColor whiteColor]; }
static UIColor *ovrGrayColor(void) { return [UIColor colorWithWhite:1.0 alpha:0.55]; }
static UIColor *ovrDimColor(void) { return [UIColor colorWithWhite:1.0 alpha:0.35]; }
static UIColor *ovrCodeTextColor(void) { return [UIColor colorWithRed:0.831 green:0.831 blue:0.831 alpha:1.0]; }

static UIImage *ovrAethericIconImage(void) {
    static UIImage *img = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSData *data = [NSData dataWithBytesNoCopy:(void *)kAethericIconPng length:kAethericIconPngLen freeWhenDone:NO];
        img = [UIImage imageWithData:data];
    });
    return img;
}

static UIImage *ovrStarfieldImage(void) {
    static UIImage *img = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSData *data = [NSData dataWithBytesNoCopy:(void *)kStarfieldJpg length:kStarfieldJpgLen freeWhenDone:NO];
        img = [UIImage imageWithData:data];
    });
    return img;
}

static void ovrAddStarfieldBackground(UIView *container, CGFloat alpha) {
    return;
    UIImage *img = ovrStarfieldImage();
    if (!img) return;
    container.clipsToBounds = YES;
    UIImageView *iv = [[UIImageView alloc] initWithImage:img];
    iv.contentMode = UIViewContentModeScaleAspectFill;
    iv.alpha = alpha;
    iv.userInteractionEnabled = NO;
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    [container insertSubview:iv atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [iv.topAnchor constraintEqualToAnchor:container.topAnchor],
        [iv.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [iv.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [iv.trailingAnchor constraintEqualToAnchor:container.trailingAnchor]
    ]];
}

static NSCache<NSString *, UIImage *> *ovrHubImgCache(void) {
    static NSCache<NSString *, UIImage *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 100;
    });
    return cache;
}

static NSMutableArray<NSString *> *ovrLogBuffer(void) {
    static NSMutableArray<NSString *> *buf = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        buf = [NSMutableArray array];
    });
    return buf;
}

static NSMutableArray<NSString *> *ovrLogFullBuffer(void) {
    static NSMutableArray<NSString *> *buf = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        buf = [NSMutableArray array];
    });
    return buf;
}

static NSMutableArray<NSString *> *ovrRobloxLogBuffer(void) {
    static NSMutableArray<NSString *> *buf = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        buf = [NSMutableArray array];
    });
    return buf;
}

static NSString *ovrTimestampString(void) {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss";
    });
    return [fmt stringFromDate:[NSDate date]];
}

static NSString *ovrFormatViews(NSInteger v) {
    if (v >= 1000000) return [NSString stringWithFormat:@"%.1fM", v / 1000000.0];
    if (v >= 1000) return [NSString stringWithFormat:@"%.1fk", v / 1000.0];
    return [NSString stringWithFormat:@"%ld", (long)v];
}

static NSString *ovrTimeAgo(NSString *iso) {
    if (![iso isKindOfClass:[NSString class]] || iso.length == 0) return @"";
    static NSISO8601DateFormatter *f1 = nil;
    static NSISO8601DateFormatter *f2 = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        f1 = [[NSISO8601DateFormatter alloc] init];
        f1.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        f2 = [[NSISO8601DateFormatter alloc] init];
        f2.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    NSDate *d = [f1 dateFromString:iso] ?: [f2 dateFromString:iso];
    if (!d) return @"";
    NSTimeInterval s = [[NSDate date] timeIntervalSinceDate:d];
    if (s < 60) return @"just now";
    if (s < 3600) return [NSString stringWithFormat:@"%dm ago", (int)(s / 60)];
    if (s < 86400) return [NSString stringWithFormat:@"%dh ago", (int)(s / 3600)];
    if (s < 2592000) return [NSString stringWithFormat:@"%dd ago", (int)(s / 86400)];
    if (s < 31536000) return [NSString stringWithFormat:@"%dmo ago", (int)(s / 2592000)];
    return [NSString stringWithFormat:@"%dy ago", (int)(s / 31536000)];
}

static NSAttributedString *highlightLuaSource(NSString *src, BOOL enabled, CGFloat fontSize) {
    UIFont *font = [UIFont monospacedSystemFontOfSize:fontSize weight:UIFontWeightRegular];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 3.0;
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:(src ?: @"") attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: ovrCodeTextColor(),
        NSParagraphStyleAttributeName: para
    }];
    if (!enabled || src.length == 0) {
        return attr;
    }

    NSString *pattern = @"(--\\[=*\\[.*?\\]=*\\]|--[^\\n]*)|(\"(?:\\\\.|[^\"\\\\\\n])*\"?)|('(?:\\\\.|[^'\\\\\\n])*'?)|(\\b(?:0[xX][0-9a-fA-F]+|\\d+\\.?\\d*(?:[eE][+-]?\\d+)?)\\b)|(\\b(?:and|break|do|else|elseif|end|for|function|goto|if|in|local|not|or|repeat|return|then|until|while|continue)\\b)|(\\b(?:true|false|nil)\\b)|(\\b(?:print|warn|error|assert|pcall|xpcall|select|type|typeof|tostring|tonumber|pairs|ipairs|next|unpack|require|setmetatable|getmetatable|rawget|rawset|rawequal|rawlen|string|table|math|os|coroutine|utf8|debug|bit32|game|workspace|script|wait|task|spawn|delay|tick|time|loadstring|getgenv|getrenv|getfenv|setfenv|shared|Instance|Vector2|Vector3|CFrame|Color3|BrickColor|UDim|UDim2|Enum|Ray|Rect|Region3|TweenInfo|NumberRange|NumberSequence|ColorSequence|Random|Axes|Faces|_G|_VERSION)\\b)|([A-Za-z_][A-Za-z0-9_]*(?=\\s*\\())|(==|~=|<=|>=|\\.\\.\\.|\\.\\.|[=+\\-*/%^#<>:;.,])";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionDotMatchesLineSeparators error:nil];

    UIColor *commentCol = [UIColor colorWithRed:0.416 green:0.600 blue:0.333 alpha:1.0];
    UIColor *strCol = [UIColor colorWithRed:0.808 green:0.569 blue:0.471 alpha:1.0];
    UIColor *numCol = [UIColor colorWithRed:0.710 green:0.808 blue:0.659 alpha:1.0];
    UIColor *kwCol = [UIColor colorWithRed:0.773 green:0.525 blue:0.753 alpha:1.0];
    UIColor *litCol = [UIColor colorWithRed:0.337 green:0.612 blue:0.839 alpha:1.0];
    UIColor *builtinCol = [UIColor colorWithRed:0.306 green:0.788 blue:0.690 alpha:1.0];
    UIColor *fnCol = [UIColor colorWithRed:0.863 green:0.863 blue:0.667 alpha:1.0];
    UIColor *opCol = ovrCodeTextColor();

    [re enumerateMatchesInString:src options:0 range:NSMakeRange(0, src.length) usingBlock:^(NSTextCheckingResult *res, NSMatchingFlags flags, BOOL *stop) {
        if ([res rangeAtIndex:1].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:commentCol range:[res rangeAtIndex:1]];
        else if ([res rangeAtIndex:2].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:strCol range:[res rangeAtIndex:2]];
        else if ([res rangeAtIndex:3].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:strCol range:[res rangeAtIndex:3]];
        else if ([res rangeAtIndex:4].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:numCol range:[res rangeAtIndex:4]];
        else if ([res rangeAtIndex:5].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:kwCol range:[res rangeAtIndex:5]];
        else if ([res rangeAtIndex:6].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:litCol range:[res rangeAtIndex:6]];
        else if ([res rangeAtIndex:7].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:builtinCol range:[res rangeAtIndex:7]];
        else if ([res rangeAtIndex:8].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:fnCol range:[res rangeAtIndex:8]];
        else if ([res rangeAtIndex:9].location != NSNotFound) [attr addAttribute:NSForegroundColorAttributeName value:opCol range:[res rangeAtIndex:9]];
    }];
    return attr;
}

@interface AethericStarsView : UIView
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *stars;
@property (nonatomic, assign) CFTimeInterval startTime;
@property (nonatomic, assign) CGSize lastSize;
- (void)setStarsActive:(BOOL)active;
@end

@implementation AethericStarsView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.stars = [NSMutableArray array];
        self.startTime = CACurrentMediaTime();
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!CGSizeEqualToSize(self.bounds.size, self.lastSize)) {
        self.lastSize = self.bounds.size;
        [self rebuildStars];
    }
}

- (void)rebuildStars {
    [self.stars removeAllObjects];
    CGSize sz = self.bounds.size;
    if (sz.width <= 0 || sz.height <= 0) return;
    NSInteger count = MIN(95, MAX(40, (NSInteger)((sz.width * sz.height) / 9000.0)));
    NSArray<NSArray<NSNumber *> *> *palette = @[
        @[@0.78, @0.87, @1.00],
        @[@1.00, @1.00, @1.00],
        @[@1.00, @0.96, @0.88],
        @[@1.00, @0.85, @0.65],
        @[@0.65, @0.78, @1.00],
        @[@1.00, @0.75, @0.58]
    ];
    for (NSInteger i = 0; i < count; i++) {
        NSArray<NSNumber *> *col = palette[arc4random_uniform((uint32_t)palette.count)];
        [self.stars addObject:@{
            @"x": @(arc4random_uniform((uint32_t)sz.width)),
            @"y": @(arc4random_uniform((uint32_t)sz.height)),
            @"r": @(0.5 + (arc4random_uniform(120) / 100.0)),
            @"a": @(0.22 + (arc4random_uniform(68) / 100.0)),
            @"sp": @(0.6 + (arc4random_uniform(150) / 100.0)),
            @"ph": @(arc4random_uniform(628) / 100.0),
            @"cr": col[0],
            @"cg": col[1],
            @"cb": col[2]
        }];
    }
    [self setNeedsDisplay];
}

- (void)setStarsActive:(BOOL)active {
    active = NO;
    self.hidden = !active;
    if (active && !self.displayLink) {
        self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        self.displayLink.preferredFramesPerSecond = 30;
        [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    } else if (!active && self.displayLink) {
        [self.displayLink invalidate];
        self.displayLink = nil;
    }
}

- (void)tick {
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CFTimeInterval now = CACurrentMediaTime() - self.startTime;
    for (NSDictionary *s in self.stars) {
        CGFloat x = [s[@"x"] floatValue];
        CGFloat y = [s[@"y"] floatValue];
        CGFloat r = [s[@"r"] floatValue];
        CGFloat a = [s[@"a"] floatValue];
        CGFloat sp = [s[@"sp"] floatValue];
        CGFloat ph = [s[@"ph"] floatValue];
        CGFloat alpha = MAX(0.08, MIN(0.92, a * (0.65 + 0.35 * sin(now * sp + ph))));
        CGFloat cr = [s[@"cr"] floatValue];
        CGFloat cg = [s[@"cg"] floatValue];
        CGFloat cb = [s[@"cb"] floatValue];
        CGContextSetRGBFillColor(ctx, cr, cg, cb, alpha);
        CGContextFillEllipseInRect(ctx, CGRectMake(x - r, y - r, r * 2.0, r * 2.0));
    }
}

- (void)dealloc {
    [self.displayLink invalidate];
}

@end

@interface ModMenuWindow : UIWindow
@end

@implementation ModMenuWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (hitView == self || hitView == self.rootViewController.view) {
        return nil;
    }
    return hitView;
}

@end

@interface ModMenuViewController : UIViewController <UITextFieldDelegate, UITextViewDelegate, UIDocumentPickerDelegate>

@property (nonatomic, copy, nullable) void (^onRunScript)(NSString *source);

@property (nonatomic, strong) AethericStarsView *starsView;
@property (nonatomic, strong) UIVisualEffectView *backdropBlur;
@property (nonatomic, strong) UIView *loaderView;
@property (nonatomic, strong) UIView *loaderCard;
@property (nonatomic, strong) UIView *loaderBarFill;
@property (nonatomic, strong) UIView *loginCard;
@property (nonatomic, strong) UIButton *discordLoginBtn;
@property (nonatomic, strong) UILabel *acctLabel;
@property (nonatomic, strong) UIActivityIndicatorView *loginSpinner;
@property (nonatomic, strong) NSTimer *loginPollTimer;
@property (nonatomic, copy) NSString *loginTicket;
@property (nonatomic, assign) BOOL loginBusy;

@property (nonatomic, strong) UIView *appContainer;
@property (nonatomic, strong) UIView *mainArea;
@property (nonatomic, strong) UIView *sidebarView;
@property (nonatomic, strong) UIView *sidebarBorder;
@property (nonatomic, strong) NSLayoutConstraint *sidebarWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sidebarLeftConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sidebarRightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sidebarBorderLeft;
@property (nonatomic, strong) NSLayoutConstraint *sidebarBorderRight;
@property (nonatomic, strong) NSLayoutConstraint *mainLeadingConstraint;
@property (nonatomic, strong) NSLayoutConstraint *mainTrailingConstraint;

@property (nonatomic, strong) UIButton *floatingLogo;
@property (nonatomic, strong) UIButton *edgeBox;
@property (nonatomic, strong) NSArray<UIButton *> *navButtons;
@property (nonatomic, strong) NSArray<UIView *> *pages;
@property (nonatomic, assign) NSInteger activePageIndex;

@property (nonatomic, strong) UIView *toastView;
@property (nonatomic, strong) UILabel *toastLabel;

@property (nonatomic, assign) BOOL starsEnabled;
@property (nonatomic, assign) BOOL compactMode;
@property (nonatomic, assign) BOOL syntaxHighlight;
@property (nonatomic, assign) BOOL swipeEnabled;
@property (nonatomic, assign) BOOL showFloatingLogo;
@property (nonatomic, assign) BOOL sidebarOnLeft;
@property (nonatomic, assign) BOOL floatingLogoClickable;
@property (nonatomic, assign) BOOL useBoxTrigger;
@property (nonatomic, assign) BOOL menuHidden;
@property (nonatomic, assign) BOOL exited;
@property (nonatomic, assign) BOOL antiAfk;
@property (nonatomic, assign) BOOL bgKeepAlive;

@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *savedScripts;
@property (nonatomic, strong) UITextField *homeSearchField;
@property (nonatomic, strong) UIView *homeFilterBar;
@property (nonatomic, strong) UILabel *homeFilterLabel;
@property (nonatomic, strong) UIStackView *homeListStack;

@property (nonatomic, strong) NSMutableArray<NSDictionary *> *hubScripts;
@property (nonatomic, copy) NSString *filterMode;
@property (nonatomic, copy) NSString *filterSortBy;
@property (nonatomic, copy) NSString *filterOrder;
@property (nonatomic, copy) NSString *filterVerified;
@property (nonatomic, copy) NSString *filterKey;
@property (nonatomic, copy) NSString *filterUniversal;
@property (nonatomic, copy) NSString *filterPatched;
@property (nonatomic, copy) NSString *filterOwner;
@property (nonatomic, copy) NSString *filterPlaceId;
@property (nonatomic, assign) NSInteger hubNextPage;
@property (nonatomic, assign) NSInteger hubReqId;
@property (nonatomic, assign) NSInteger hubSource;
@property (nonatomic, assign) BOOL hubLoading;
@property (nonatomic, copy, nullable) NSString *hubError;
@property (nonatomic, strong) NSTimer *hubSearchTimer;
@property (nonatomic, strong) UISegmentedControl *hubSourceControl;
@property (nonatomic, strong) UITextField *hubSearchField;
@property (nonatomic, strong) UIButton *filterBtn;
@property (nonatomic, strong) UILabel *filterBadgeLabel;
@property (nonatomic, strong) UIView *hubFilterBar;
@property (nonatomic, strong) UILabel *hubFilterLabel;
@property (nonatomic, strong) UIStackView *hubGridStack;
@property (nonatomic, assign) NSInteger lastHubCols;

@property (nonatomic, strong) UITextView *executorTextView;
@property (nonatomic, strong) UITextView *lineNumbersView;

@property (nonatomic, strong) UILabel *logCountLabel;
@property (nonatomic, strong) UITextView *logsTextView;
@property (nonatomic, strong) UISegmentedControl *logsSegment;
@property (nonatomic, strong) UISegmentedControl *logsLevelSegment;

@property (nonatomic, strong) UISwitch *starsSwitch;
@property (nonatomic, strong) UISwitch *compactSwitch;
@property (nonatomic, strong) UISwitch *hlSwitch;
@property (nonatomic, strong) UISwitch *swipeSwitch;
@property (nonatomic, strong) UISwitch *logoSwitch;
@property (nonatomic, strong) UISwitch *logoClickSwitch;
@property (nonatomic, strong) UISwitch *antiAfkSwitch;
@property (nonatomic, strong) UISwitch *bgKeepAliveSwitch;
@property (nonatomic, strong) UISegmentedControl *sideControl;
@property (nonatomic, strong) UISegmentedControl *hiddenStyleControl;

@property (nonatomic, strong) UIView *sheetModal;
@property (nonatomic, strong) UIView *sheetCard;
@property (nonatomic, strong) UITextField *sheetNameField;
@property (nonatomic, strong) UITextView *sheetCodeView;
@property (nonatomic, strong) UISwitch *sheetAutoExecSwitch;

@property (nonatomic, strong) UIView *viewerModal;
@property (nonatomic, strong) UIView *viewerCard;
@property (nonatomic, strong) UIImageView *viewerBannerImg;
@property (nonatomic, strong) UILabel *viewerTitleLabel;
@property (nonatomic, strong) UILabel *viewerSubLabel;
@property (nonatomic, strong) UITextView *viewerCodeView;
@property (nonatomic, strong) UIButton *viewerSaveBtn;
@property (nonatomic, strong) NSDictionary *viewingScript;

@property (nonatomic, strong) UIView *filterModal;
@property (nonatomic, strong) UIView *filterCard;
@property (nonatomic, strong) UISegmentedControl *fModeSeg;
@property (nonatomic, strong) UISegmentedControl *fSortSeg;
@property (nonatomic, strong) UISegmentedControl *fOrderSeg;
@property (nonatomic, strong) UISwitch *fVerSwitch;
@property (nonatomic, strong) UISwitch *fNoKeySwitch;
@property (nonatomic, strong) UISwitch *fUnivSwitch;
@property (nonatomic, strong) UISwitch *fNoPatchSwitch;
@property (nonatomic, strong) UITextField *fOwnerField;
@property (nonatomic, strong) UITextField *fPlaceField;

- (void)showMenuAnimated;
- (void)hideToLogo;
- (void)reopenFromLogo;
- (void)showToast:(NSString *)message;
- (void)refreshLogsView;

@end

@implementation ModMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.view.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    @try {
        [self loadSettings];
        [self loadSavedScripts];
        self.hubScripts = [NSMutableArray array];
        self.filterMode = @"";
        self.filterSortBy = @"";
        self.filterOrder = @"";
        self.filterVerified = @"";
        self.filterKey = @"";
        self.filterUniversal = @"";
        self.filterPatched = @"";
        self.filterOwner = @"";
        self.filterPlaceId = @"";
        self.hubNextPage = 1;

        [self setupStarsAndBackdrop];
        [self setupAppContainer];
        [self setupFloatingLogo];
        [self setupToast];
        [self setupGestures];
        [self setupLoader];

        [self selectPage:2 animated:NO];
        [self renderStateAnimated:NO];
        [self rebuildHomeList];
        [self rebuildHubGrid];
        [self refreshLogsView];
        [self updateExecutorEditor];
    } @catch (NSException *ex) {
        NSString *log = [NSString stringWithFormat:@"viewDidLoad exception: %@ | %@\n%@\n", ex.name, ex.reason, ex.callStackSymbols];
        NSLog(@"[Aetheric] %@", log);
        [[AethericVirtualFS shared] writeText:log atRelativePath:@"workspace/crash.log" error:nil];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self renderStateAnimated:NO];
    NSInteger cols = [self hubColumnCount];
    if (cols != self.lastHubCols) {
        self.lastHubCols = cols;
        [self rebuildHubGrid];
    }
}

- (void)loadSettings {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSDictionary *dict = [ud dictionaryForKey:@"aetheric-menu-settings"];
    self.starsEnabled = dict[@"stars"] ? [dict[@"stars"] boolValue] : YES;
    self.compactMode = dict[@"compact"] ? [dict[@"compact"] boolValue] : NO;
    self.syntaxHighlight = dict[@"hl"] ? [dict[@"hl"] boolValue] : YES;
    self.swipeEnabled = dict[@"swipe"] ? [dict[@"swipe"] boolValue] : YES;
    self.showFloatingLogo = dict[@"logo"] ? [dict[@"logo"] boolValue] : YES;
    self.sidebarOnLeft = dict[@"left"] ? [dict[@"left"] boolValue] : NO;
    self.floatingLogoClickable = dict[@"logoClick"] ? [dict[@"logoClick"] boolValue] : YES;
    self.useBoxTrigger = [dict[@"trigger"] isEqualToString:@"box"];
    self.antiAfk = dict[@"antiAfk"] ? [dict[@"antiAfk"] boolValue] : YES;
    self.bgKeepAlive = dict[@"bgKeepAlive"] ? [dict[@"bgKeepAlive"] boolValue] : YES;
    self.menuHidden = NO;
    self.exited = NO;
}

- (void)saveSettings {
    [[NSUserDefaults standardUserDefaults] setObject:@{
        @"stars": @(self.starsEnabled),
        @"compact": @(self.compactMode),
        @"hl": @(self.syntaxHighlight),
        @"swipe": @(self.swipeEnabled),
        @"logo": @(self.showFloatingLogo),
        @"left": @(self.sidebarOnLeft),
        @"logoClick": @(self.floatingLogoClickable),
        @"trigger": (self.useBoxTrigger ? @"box" : @"icon"),
        @"antiAfk": @(self.antiAfk),
        @"bgKeepAlive": @(self.bgKeepAlive)
    } forKey:@"aetheric-menu-settings"];
}

- (void)loadSavedScripts {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:@"aetheric-menu-scripts"];
    self.savedScripts = [NSMutableArray array];
    for (id item in arr) {
        if ([item isKindOfClass:[NSDictionary class]]) {
            [self.savedScripts addObject:[item mutableCopy]];
        }
    }
}

- (void)persistSavedScripts {
    [[NSUserDefaults standardUserDefaults] setObject:self.savedScripts forKey:@"aetheric-menu-scripts"];
    [self cloudMarkDirty];
}

- (NSString *)cloudToken {
    return [[NSUserDefaults standardUserDefaults] stringForKey:@"aetheric-auth-token"];
}

- (void)cloudRequest:(NSString *)method path:(NSString *)path body:(NSDictionary *)body done:(void (^)(NSDictionary *))done {
    NSString *token = [self cloudToken];
    if (token.length == 0) {
        done(nil);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[@"https://api.aethericed.xyz" stringByAppendingString:path]]];
    req.HTTPMethod = method;
    req.timeoutInterval = 15.0;
    [req setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    if (body) {
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    }
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *obj = nil;
        if ([(NSHTTPURLResponse *)resp statusCode] == 200 && data.length > 0) {
            id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([j isKindOfClass:[NSDictionary class]]) obj = j;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ done(obj); });
    }] resume];
}

- (void)cloudPush {
    NSDictionary *body = @{@"value": self.savedScripts ?: @[]};
    if (![NSJSONSerialization isValidJSONObject:body]) return;
    [self cloudRequest:@"PUT" path:@"/sync/scripts" body:body done:^(NSDictionary *r) {
        NSString *at = r[@"updated_at"];
        if (![at isKindOfClass:[NSString class]]) return;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setBool:NO forKey:@"aetheric-sync-dirty-scripts"];
        [ud setObject:at forKey:@"aetheric-sync-at-scripts"];
    }];
}

- (void)cloudMarkDirty {
    if ([self cloudToken].length == 0) return;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"aetheric-sync-dirty-scripts"];
    static NSInteger ticket = 0;
    NSInteger n = ++ticket;
    NSString *t0 = [self cloudToken];
    __weak ModMenuViewController *w = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (w && n == ticket && [[w cloudToken] isEqualToString:t0]) [w cloudPush];
    });
}

- (void)cloudPull {
    if ([self cloudToken].length == 0) return;
    __weak ModMenuViewController *w = self;
    [self cloudRequest:@"GET" path:@"/sync" body:nil done:^(NSDictionary *r) {
        ModMenuViewController *s = w;
        NSDictionary *items = [r[@"items"] isKindOfClass:[NSDictionary class]] ? r[@"items"] : nil;
        if (!s || !items) return;
        NSDictionary *item = [items[@"scripts"] isKindOfClass:[NSDictionary class]] ? items[@"scripts"] : nil;
        NSArray *remote = [item[@"value"] isKindOfClass:[NSArray class]] ? item[@"value"] : nil;
        NSString *at = [item[@"updated_at"] isKindOfClass:[NSString class]] ? item[@"updated_at"] : @"";
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSString *uid = [r[@"user_id"] isKindOfClass:[NSString class]] ? r[@"user_id"] : @"";
        NSString *prev = [ud stringForKey:@"aetheric-sync-user"] ?: @"";
        if (uid.length > 0) [ud setObject:uid forKey:@"aetheric-sync-user"];
        if (prev.length > 0 && uid.length > 0 && ![prev isEqualToString:uid]) {
            [s.savedScripts removeAllObjects];
            [ud setObject:s.savedScripts forKey:@"aetheric-menu-scripts"];
            [ud removeObjectForKey:@"aetheric-sync-at-scripts"];
            [ud setBool:NO forKey:@"aetheric-sync-dirty-scripts"];
        }
        NSString *seen = [ud stringForKey:@"aetheric-sync-at-scripts"] ?: @"";
        BOOL dirty = [ud boolForKey:@"aetheric-sync-dirty-scripts"] || (seen.length == 0 && s.savedScripts.count > 0);
        if (!remote) {
            if (s.savedScripts.count > 0) [s cloudPush];
            return;
        }
        if (dirty) {
            if (![at isEqualToString:seen]) {
                NSString *(^key)(NSDictionary *) = ^NSString *(NSDictionary *x) {
                    NSString *i = [x[@"id"] isKindOfClass:[NSString class]] ? x[@"id"] : @"";
                    return i.length > 0 ? i : [NSString stringWithFormat:@"%@\n%@", x[@"name"], x[@"code"]];
                };
                NSMutableSet *have = [NSMutableSet set];
                for (NSDictionary *x in s.savedScripts) [have addObject:key(x)];
                for (id x in remote) {
                    if ([x isKindOfClass:[NSDictionary class]] && ![have containsObject:key(x)]) [s.savedScripts addObject:[x mutableCopy]];
                }
                [ud setObject:s.savedScripts forKey:@"aetheric-menu-scripts"];
                [s rebuildHomeList];
                [s rebuildHubGrid];
            }
            [s cloudPush];
        } else if (![at isEqualToString:seen]) {
            s.savedScripts = [NSMutableArray array];
            for (id x in remote) {
                if ([x isKindOfClass:[NSDictionary class]]) [s.savedScripts addObject:[x mutableCopy]];
            }
            [ud setObject:s.savedScripts forKey:@"aetheric-menu-scripts"];
            [ud setObject:at forKey:@"aetheric-sync-at-scripts"];
            [s rebuildHomeList];
            [s rebuildHubGrid];
        }
        NSDictionary *tabItem = [items[@"tabs"] isKindOfClass:[NSDictionary class]] ? items[@"tabs"] : nil;
        NSArray *remoteTabs = [tabItem[@"value"] isKindOfClass:[NSArray class]] ? tabItem[@"value"] : nil;
        NSString *tabAt = [tabItem[@"updated_at"] isKindOfClass:[NSString class]] ? tabItem[@"updated_at"] : @"";
        NSString *seenTab = [ud stringForKey:@"aetheric-sync-at-tabs"] ?: @"";
        BOOL dirtyTab = [ud boolForKey:@"aetheric-sync-dirty-tabs"];
        if (!remoteTabs || remoteTabs.count == 0) {
            if (s.executorTextView.text.length > 0) [s cloudPushTabs];
        } else if (dirtyTab) {
            [s cloudPushTabs];
        } else if (![tabAt isEqualToString:seenTab]) {
            id first = remoteTabs[0];
            NSString *rc = nil;
            if ([first isKindOfClass:[NSDictionary class]]) {
                rc = first[@"code"] ?: first[@"content"];
            } else if ([first isKindOfClass:[NSString class]]) {
                rc = first;
            }
            if ([rc isKindOfClass:[NSString class]] && s.executorTextView) {
                s.executorTextView.text = rc;
                [s updateExecutorEditor];
                [ud setObject:rc forKey:@"aetheric-menu-exec-code"];
                [ud setObject:tabAt forKey:@"aetheric-sync-at-tabs"];
                [ud setBool:NO forKey:@"aetheric-sync-dirty-tabs"];
            }
        }
    }];
}

- (void)cloudPushTabs {
    NSString *code = self.executorTextView.text ?: @"";
    NSDictionary *body = @{@"value": @[@{@"id": @"exec-1", @"title": @"Main", @"code": code}]};
    if (![NSJSONSerialization isValidJSONObject:body]) return;
    [self cloudRequest:@"PUT" path:@"/sync/tabs" body:body done:^(NSDictionary *r) {
        NSString *at = r[@"updated_at"];
        if (![at isKindOfClass:[NSString class]]) return;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setBool:NO forKey:@"aetheric-sync-dirty-tabs"];
        [ud setObject:at forKey:@"aetheric-sync-at-tabs"];
    }];
}

- (void)cloudMarkTabsDirty {
    NSString *code = self.executorTextView.text ?: @"";
    [[NSUserDefaults standardUserDefaults] setObject:code forKey:@"aetheric-menu-exec-code"];
    if ([self cloudToken].length == 0) return;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"aetheric-sync-dirty-tabs"];
    static NSInteger tabTicket = 0;
    NSInteger n = ++tabTicket;
    NSString *t0 = [self cloudToken];
    __weak ModMenuViewController *w = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (w && n == tabTicket && [[w cloudToken] isEqualToString:t0]) [w cloudPushTabs];
    });
}

- (UIImage *)sfSymbol:(NSString *)name size:(CGFloat)pt {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightMedium];
    return [UIImage systemImageNamed:name withConfiguration:cfg];
}

- (void)attachPressAnimation:(UIButton *)btn {
    [btn addTarget:self action:@selector(btnTouchDown:) forControlEvents:UIControlEventTouchDown];
    [btn addTarget:self action:@selector(btnTouchUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
}

- (void)btnTouchDown:(UIButton *)sender {
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        sender.transform = CGAffineTransformMakeScale(0.95, 0.95);
        sender.alpha = 0.85;
    } completion:nil];
}

- (void)btnTouchUp:(UIButton *)sender {
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.65 initialSpringVelocity:0.8 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        sender.transform = CGAffineTransformIdentity;
        sender.alpha = 1.0;
    } completion:nil];
}

- (UIView *)makeCardWithRadius:(CGFloat)radius bg:(UIColor *)bg {
    UIView *v = [[UIView alloc] init];
    v.backgroundColor = bg;
    v.layer.cornerRadius = radius;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = ovrBorderColor().CGColor;
    v.translatesAutoresizingMaskIntoConstraints = NO;
    return v;
}

- (UIButton *)makeIconBtn:(NSString *)sfName color:(UIColor *)color bg:(UIColor *)bg size:(CGFloat)size {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.backgroundColor = bg;
    btn.tintColor = color;
    btn.layer.cornerRadius = 10;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = ovrBorderColor().CGColor;
    [btn setImage:[self sfSymbol:sfName size:15] forState:UIControlStateNormal];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn.widthAnchor constraintEqualToConstant:size].active = YES;
    [btn.heightAnchor constraintEqualToConstant:size].active = YES;
    [self attachPressAnimation:btn];
    return btn;
}

- (UITextField *)makeSearchField:(NSString *)placeholder bg:(UIColor *)bg {
    UITextField *tf = [[UITextField alloc] init];
    tf.backgroundColor = bg;
    tf.textColor = ovrWhiteColor();
    tf.tintColor = [UIColor whiteColor];
    tf.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular];
    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder attributes:@{
        NSForegroundColorAttributeName: ovrDimColor(),
        NSFontAttributeName: [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular]
    }];
    tf.layer.cornerRadius = 12;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = ovrBorderColor().CGColor;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.keyboardAppearance = UIKeyboardAppearanceDark;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.delegate = self;
    tf.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[self sfSymbol:@"magnifyingglass" size:14]];
    icon.tintColor = ovrGrayColor();
    icon.contentMode = UIViewContentModeCenter;
    icon.frame = CGRectMake(0, 0, 38, 26);
    tf.leftView = icon;
    tf.leftViewMode = UITextFieldViewModeAlways;
    [tf.heightAnchor constraintEqualToConstant:44].active = YES;
    return tf;
}

- (UIView *)makeFilterBarWithLabel:(UILabel **)outLabel action:(SEL)clearAction {
    UIView *bar = [[UIView alloc] init];
    bar.backgroundColor = ovrCardBg();
    bar.layer.cornerRadius = 10;
    bar.layer.borderWidth = 1.0;
    bar.layer.borderColor = ovrBorderColor().CGColor;
    bar.hidden = YES;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [bar.heightAnchor constraintEqualToConstant:34].active = YES;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.textColor = ovrGrayColor();
    lbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    *outLabel = lbl;

    UIButton *clr = [UIButton buttonWithType:UIButtonTypeSystem];
    [clr setTitle:@"Clear" forState:UIControlStateNormal];
    [clr setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    clr.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    clr.translatesAutoresizingMaskIntoConstraints = NO;
    [clr addTarget:self action:clearAction forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:clr];

    [bar addSubview:lbl];
    [bar addSubview:clr];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:12],
        [lbl.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [clr.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-12],
        [clr.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:clr.leadingAnchor constant:-8]
    ]];
    return bar;
}

- (void)constrainCard:(UIView *)box inPage:(UIView *)page maxW:(CGFloat)maxW maxH:(CGFloat)maxH {
    NSLayoutConstraint *wPref = [box.widthAnchor constraintEqualToAnchor:page.widthAnchor];
    wPref.priority = UILayoutPriorityRequired - 1;
    NSLayoutConstraint *hPref = [box.heightAnchor constraintEqualToAnchor:page.heightAnchor];
    hPref.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [box.centerXAnchor constraintEqualToAnchor:page.centerXAnchor],
        [box.centerYAnchor constraintEqualToAnchor:page.centerYAnchor],
        [box.widthAnchor constraintLessThanOrEqualToConstant:maxW],
        [box.heightAnchor constraintLessThanOrEqualToConstant:maxH],
        wPref, hPref
    ]];
}

- (void)setupStarsAndBackdrop {
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    blur.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:blur];
    [NSLayoutConstraint activateConstraints:@[
        [blur.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [blur.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [blur.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [blur.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    self.backdropBlur = blur;

    AethericStarsView *stars = [[AethericStarsView alloc] initWithFrame:self.view.bounds];
    stars.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stars];
    [NSLayoutConstraint activateConstraints:@[
        [stars.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [stars.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [stars.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [stars.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    self.starsView = stars;
    [stars setStarsActive:self.starsEnabled];
}

- (void)setupAppContainer {
    UIView *app = [[UIView alloc] init];
    app.backgroundColor = [UIColor clearColor];
    app.alpha = 0.0;
    app.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:app];
    [NSLayoutConstraint activateConstraints:@[
        [app.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [app.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [app.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [app.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    self.appContainer = app;

    UIView *main = [[UIView alloc] init];
    main.clipsToBounds = YES;
    main.translatesAutoresizingMaskIntoConstraints = NO;
    [app addSubview:main];
    self.mainLeadingConstraint = [main.leadingAnchor constraintEqualToAnchor:app.safeAreaLayoutGuide.leadingAnchor];
    self.mainTrailingConstraint = [main.trailingAnchor constraintEqualToAnchor:app.safeAreaLayoutGuide.trailingAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [main.topAnchor constraintEqualToAnchor:app.safeAreaLayoutGuide.topAnchor constant:8],
        [main.bottomAnchor constraintEqualToAnchor:app.safeAreaLayoutGuide.bottomAnchor constant:-8],
        self.mainLeadingConstraint,
        self.mainTrailingConstraint
    ]];
    self.mainArea = main;

    UITapGestureRecognizer *mainTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMainTap:)];
    mainTap.cancelsTouchesInView = NO;
    [main addGestureRecognizer:mainTap];

    [self setupSidebar];
    self.pages = @[
        [self buildHomePage],
        [self buildHubPage],
        [self buildExecutorPage],
        [self buildLogsPage],
        [self buildSettingsPage]
    ];
    for (UIView *p in self.pages) {
        p.hidden = YES;
        p.translatesAutoresizingMaskIntoConstraints = NO;
        [main addSubview:p];
        [NSLayoutConstraint activateConstraints:@[
            [p.topAnchor constraintEqualToAnchor:main.topAnchor],
            [p.bottomAnchor constraintEqualToAnchor:main.bottomAnchor],
            [p.leadingAnchor constraintEqualToAnchor:main.leadingAnchor constant:12],
            [p.trailingAnchor constraintEqualToAnchor:main.trailingAnchor constant:-12]
        ]];
    }
    [self setupModals];
}

- (void)setupSidebar {
    UIView *sidebar = [[UIView alloc] init];
    sidebar.backgroundColor = ovrSidebarBg();
    sidebar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.appContainer addSubview:sidebar];

    UIView *border = [[UIView alloc] init];
    border.backgroundColor = ovrBorderColor();
    border.translatesAutoresizingMaskIntoConstraints = NO;
    [sidebar addSubview:border];
    self.sidebarBorder = border;

    self.sidebarWidthConstraint = [sidebar.widthAnchor constraintEqualToConstant:176];
    self.sidebarLeftConstraint = [sidebar.leadingAnchor constraintEqualToAnchor:self.appContainer.leadingAnchor];
    self.sidebarRightConstraint = [sidebar.trailingAnchor constraintEqualToAnchor:self.appContainer.trailingAnchor];
    self.sidebarBorderLeft = [border.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor];
    self.sidebarBorderRight = [border.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor];

    [NSLayoutConstraint activateConstraints:@[
        [sidebar.topAnchor constraintEqualToAnchor:self.appContainer.topAnchor],
        [sidebar.bottomAnchor constraintEqualToAnchor:self.appContainer.bottomAnchor],
        self.sidebarWidthConstraint,
        self.sidebarRightConstraint,
        [border.topAnchor constraintEqualToAnchor:sidebar.topAnchor],
        [border.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor],
        [border.widthAnchor constraintEqualToConstant:1],
        self.sidebarBorderLeft
    ]];
    self.sidebarView = sidebar;

    UIStackView *nav = [[UIStackView alloc] init];
    nav.axis = UILayoutConstraintAxisVertical;
    nav.spacing = 4;
    nav.translatesAutoresizingMaskIntoConstraints = NO;
    [sidebar addSubview:nav];
    [NSLayoutConstraint activateConstraints:@[
        [nav.topAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.topAnchor constant:10],
        [nav.bottomAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.bottomAnchor constant:-10],
        [nav.leadingAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.leadingAnchor constant:8],
        [nav.trailingAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.trailingAnchor constant:-8]
    ]];

    NSArray *items = @[
        @[@"Home", @"house"],
        @[@"Hub", @"cloud"],
        @[@"Executor", @"terminal"],
        @[@"Logs", @"list.bullet"],
        @[@"Settings", @"gearshape"]
    ];
    NSMutableArray *btns = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = i;
        btn.layer.cornerRadius = 12;
        btn.layer.borderWidth = 1.0;
        btn.layer.borderColor = [UIColor clearColor].CGColor;
        btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        btn.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
        btn.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, -10);
        [btn setImage:[self sfSymbol:items[i][1] size:15] forState:UIControlStateNormal];
        [btn setTitle:items[i][0] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
        btn.titleLabel.lineBreakMode = NSLineBreakByClipping;
        btn.titleLabel.adjustsFontSizeToFitWidth = YES;
        btn.titleLabel.minimumScaleFactor = 0.75;
        btn.tintColor = ovrGrayColor();
        [btn setTitleColor:ovrGrayColor() forState:UIControlStateNormal];
        [btn.heightAnchor constraintEqualToConstant:44].active = YES;
        [btn addTarget:self action:@selector(navTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self attachPressAnimation:btn];
        [nav addArrangedSubview:btn];
        [btns addObject:btn];
    }
    self.navButtons = btns;

    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [nav addArrangedSubview:spacer];

    UIView *sep = [[UIView alloc] init];
    sep.backgroundColor = ovrBorderColor();
    [sep.heightAnchor constraintEqualToConstant:1].active = YES;
    [nav addArrangedSubview:sep];

    UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
    back.layer.cornerRadius = 12;
    back.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    back.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    back.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, -10);
    [back setImage:[self sfSymbol:@"arrow.left" size:15] forState:UIControlStateNormal];
    [back setTitle:@"Back" forState:UIControlStateNormal];
    back.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
    back.titleLabel.lineBreakMode = NSLineBreakByClipping;
    back.titleLabel.adjustsFontSizeToFitWidth = YES;
    back.titleLabel.minimumScaleFactor = 0.75;
    back.tintColor = ovrGrayColor();
    [back setTitleColor:ovrGrayColor() forState:UIControlStateNormal];
    [back.heightAnchor constraintEqualToConstant:44].active = YES;
    [back addTarget:self action:@selector(hideToLogo) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:back];
    [nav addArrangedSubview:back];
}

- (UIView *)buildHomePage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrCardBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:460 maxH:460];

    UITextField *search = [self makeSearchField:@"Search saved scripts" bg:ovrPanelBg()];
    [search addTarget:self action:@selector(rebuildHomeList) forControlEvents:UIControlEventEditingChanged];
    self.homeSearchField = search;

    UIButton *addBtn = [self makeIconBtn:@"plus" color:[UIColor blackColor] bg:[UIColor whiteColor] size:44];
    addBtn.layer.cornerRadius = 12;
    addBtn.layer.borderColor = [UIColor whiteColor].CGColor;
    [addBtn addTarget:self action:@selector(openNewScriptSheet) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[search, addBtn]];
    top.spacing = 8;
    top.alignment = UIStackViewAlignmentCenter;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:top];

    UILabel *hfLbl = nil;
    UIView *filterBar = [self makeFilterBarWithLabel:&hfLbl action:@selector(clearHomeFilter)];
    self.homeFilterLabel = hfLbl;
    [box addSubview:filterBar];
    self.homeFilterBar = filterBar;

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:scroll];

    UIStackView *list = [[UIStackView alloc] init];
    list.axis = UILayoutConstraintAxisVertical;
    list.spacing = 8;
    list.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:list];
    self.homeListStack = list;

    [NSLayoutConstraint activateConstraints:@[
        [top.topAnchor constraintEqualToAnchor:box.topAnchor constant:16],
        [top.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [top.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [filterBar.topAnchor constraintEqualToAnchor:top.bottomAnchor constant:8],
        [filterBar.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [filterBar.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [scroll.topAnchor constraintEqualToAnchor:filterBar.bottomAnchor constant:8],
        [scroll.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [scroll.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [scroll.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-16],
        [list.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [list.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [list.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [list.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];
    return page;
}

- (UIView *)buildHubPage {
    UIView *page = [[UIView alloc] init];
    UIView *wrap = [[UIView alloc] init];
    wrap.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:wrap];
    [self constrainCard:wrap inPage:page maxW:760 maxH:680];

    UITextField *search = [self makeSearchField:@"Search scripts or games" bg:ovrPanelBg()];
    [search addTarget:self action:@selector(hubSearchChanged) forControlEvents:UIControlEventEditingChanged];
    self.hubSearchField = search;

    UIButton *fBtn = [self makeIconBtn:@"line.3.horizontal.decrease" color:ovrWhiteColor() bg:ovrPanelBg() size:44];
    fBtn.layer.cornerRadius = 12;
    [fBtn addTarget:self action:@selector(openFilterModal) forControlEvents:UIControlEventTouchUpInside];
    self.filterBtn = fBtn;

    UILabel *badge = [[UILabel alloc] init];
    badge.backgroundColor = [UIColor whiteColor];
    badge.textColor = [UIColor blackColor];
    badge.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.layer.cornerRadius = 8;
    badge.clipsToBounds = YES;
    badge.hidden = YES;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [fBtn addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [badge.topAnchor constraintEqualToAnchor:fBtn.topAnchor constant:-3],
        [badge.trailingAnchor constraintEqualToAnchor:fBtn.trailingAnchor constant:3],
        [badge.widthAnchor constraintGreaterThanOrEqualToConstant:16],
        [badge.heightAnchor constraintEqualToConstant:16]
    ]];
    self.filterBadgeLabel = badge;

    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[search, fBtn]];
    top.spacing = 8;
    top.alignment = UIStackViewAlignmentCenter;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:top];

    UISegmentedControl *srcSeg = [[UISegmentedControl alloc] initWithItems:@[@"ScriptBlox", @"RScripts"]];
    srcSeg.selectedSegmentIndex = 0;
    if (@available(iOS 13.0, *)) {
        srcSeg.backgroundColor = ovrPanelBg();
        srcSeg.selectedSegmentTintColor = [UIColor whiteColor];
    }
    [srcSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: ovrGrayColor(), NSFontAttributeName: [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [srcSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor blackColor], NSFontAttributeName: [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    [srcSeg addTarget:self action:@selector(hubSourceChanged:) forControlEvents:UIControlEventValueChanged];
    srcSeg.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:srcSeg];
    self.hubSourceControl = srcSeg;

    UILabel *hubfLbl = nil;
    UIView *filterBar = [self makeFilterBarWithLabel:&hubfLbl action:@selector(clearHubFilter)];
    self.hubFilterLabel = hubfLbl;
    [wrap addSubview:filterBar];
    self.hubFilterBar = filterBar;

    UIScrollView *gridScroll = [[UIScrollView alloc] init];
    gridScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:gridScroll];

    UIStackView *grid = [[UIStackView alloc] init];
    grid.axis = UILayoutConstraintAxisVertical;
    grid.spacing = 10;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    [gridScroll addSubview:grid];
    self.hubGridStack = grid;

    [NSLayoutConstraint activateConstraints:@[
        [top.topAnchor constraintEqualToAnchor:wrap.topAnchor],
        [top.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [top.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [srcSeg.topAnchor constraintEqualToAnchor:top.bottomAnchor constant:8],
        [srcSeg.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [srcSeg.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [srcSeg.heightAnchor constraintEqualToConstant:30],
        [filterBar.topAnchor constraintEqualToAnchor:srcSeg.bottomAnchor constant:8],
        [filterBar.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [filterBar.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [gridScroll.topAnchor constraintEqualToAnchor:filterBar.bottomAnchor constant:8],
        [gridScroll.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [gridScroll.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [gridScroll.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor],
        [grid.topAnchor constraintEqualToAnchor:gridScroll.contentLayoutGuide.topAnchor],
        [grid.bottomAnchor constraintEqualToAnchor:gridScroll.contentLayoutGuide.bottomAnchor],
        [grid.leadingAnchor constraintEqualToAnchor:gridScroll.contentLayoutGuide.leadingAnchor],
        [grid.trailingAnchor constraintEqualToAnchor:gridScroll.contentLayoutGuide.trailingAnchor],
        [grid.widthAnchor constraintEqualToAnchor:gridScroll.frameLayoutGuide.widthAnchor]
    ]];
    return page;
}

- (UIView *)buildExecutorPage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrCardBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:500 maxH:480];

    UIButton *execBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    execBtn.backgroundColor = [UIColor whiteColor];
    execBtn.tintColor = [UIColor blackColor];
    execBtn.layer.cornerRadius = 12;
    [execBtn setImage:[self sfSymbol:@"play.fill" size:13] forState:UIControlStateNormal];
    [execBtn setTitle:@" Execute" forState:UIControlStateNormal];
    [execBtn setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    execBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    execBtn.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    [execBtn.heightAnchor constraintEqualToConstant:42].active = YES;
    [execBtn addTarget:self action:@selector(runExecutor) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:execBtn];

    UIView *grow = [[UIView alloc] init];
    [grow setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *clipExecBtn = [self makeIconBtn:@"doc.on.clipboard.fill" color:[UIColor whiteColor] bg:ovrTileBg() size:42];
    clipExecBtn.layer.cornerRadius = 12;
    [clipExecBtn addTarget:self action:@selector(executeFromClipboardNow) forControlEvents:UIControlEventTouchUpInside];
    UIButton *importBtn = [self makeIconBtn:@"square.and.arrow.down" color:ovrGrayColor() bg:ovrTileBg() size:42];
    importBtn.layer.cornerRadius = 12;
    [importBtn addTarget:self action:@selector(openImportPicker) forControlEvents:UIControlEventTouchUpInside];
    UIButton *clearBtn = [self makeIconBtn:@"trash" color:ovrGrayColor() bg:ovrTileBg() size:42];
    clearBtn.layer.cornerRadius = 12;
    [clearBtn addTarget:self action:@selector(clearExecutor) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *toolbar = [[UIStackView alloc] initWithArrangedSubviews:@[execBtn, grow, clipExecBtn, importBtn, clearBtn]];
    toolbar.spacing = 6;
    toolbar.alignment = UIStackViewAlignmentCenter;
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    [toolbar setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [toolbar.heightAnchor constraintEqualToConstant:42].active = YES;
    [box addSubview:toolbar];

    UIView *edWrap = [self makeCardWithRadius:12 bg:ovrPanelBg()];
    edWrap.clipsToBounds = YES;
    [edWrap setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [edWrap setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [box addSubview:edWrap];

    UITextView *gutter = [[UITextView alloc] init];
    gutter.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.02];
    gutter.textColor = ovrDimColor();
    gutter.font = [UIFont monospacedSystemFontOfSize:13.5 weight:UIFontWeightRegular];
    gutter.editable = NO;
    gutter.selectable = NO;
    gutter.scrollEnabled = NO;
    gutter.textAlignment = NSTextAlignmentRight;
    gutter.textContainerInset = UIEdgeInsetsMake(12, 4, 12, 6);
    gutter.translatesAutoresizingMaskIntoConstraints = NO;
    [edWrap addSubview:gutter];
    self.lineNumbersView = gutter;

    UITextView *tv = [[UITextView alloc] init];
    tv.backgroundColor = [UIColor clearColor];
    tv.textColor = ovrCodeTextColor();
    tv.tintColor = [UIColor whiteColor];
    tv.keyboardAppearance = UIKeyboardAppearanceDark;
    tv.textContainerInset = UIEdgeInsetsMake(12, 8, 12, 12);
    tv.autocorrectionType = UITextAutocorrectionTypeNo;
    tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tv.smartQuotesType = UITextSmartQuotesTypeNo;
    tv.smartDashesType = UITextSmartDashesTypeNo;
    tv.delegate = self;
    tv.attributedText = highlightLuaSource(@"-- Website: https://aethericed.xyz/\n-- Discord: https://discord.gg/aetheric\n", self.syntaxHighlight, 13.5);
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    [edWrap addSubview:tv];
    self.executorTextView = tv;

    [NSLayoutConstraint activateConstraints:@[
        [toolbar.topAnchor constraintEqualToAnchor:box.topAnchor constant:14],
        [toolbar.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [toolbar.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [edWrap.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor constant:10],
        [edWrap.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [edWrap.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [edWrap.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-14],
        [gutter.topAnchor constraintEqualToAnchor:edWrap.topAnchor],
        [gutter.bottomAnchor constraintEqualToAnchor:edWrap.bottomAnchor],
        [gutter.leadingAnchor constraintEqualToAnchor:edWrap.leadingAnchor],
        [gutter.widthAnchor constraintEqualToConstant:36],
        [tv.topAnchor constraintEqualToAnchor:edWrap.topAnchor],
        [tv.bottomAnchor constraintEqualToAnchor:edWrap.bottomAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:gutter.trailingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:edWrap.trailingAnchor]
    ]];
    return page;
}

- (UIView *)buildLogsPage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrCardBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:520 maxH:480];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"Console Logs";
    title.textColor = ovrWhiteColor();
    title.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];

    UILabel *countLbl = [[UILabel alloc] init];
    countLbl.textColor = ovrDimColor();
    countLbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.logCountLabel = countLbl;

    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *copyBtn = [self makeIconBtn:@"doc.on.doc" color:[UIColor whiteColor] bg:ovrTileBg() size:36];
    [copyBtn addTarget:self action:@selector(copyLogs) forControlEvents:UIControlEventTouchUpInside];
    UIButton *clrBtn = [self makeIconBtn:@"trash" color:ovrGrayColor() bg:ovrTileBg() size:36];
    [clrBtn addTarget:self action:@selector(clearLogs) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[title, countLbl, spacer, copyBtn, clrBtn]];
    top.spacing = 8;
    top.alignment = UIStackViewAlignmentCenter;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [top setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [top.heightAnchor constraintEqualToConstant:36].active = YES;
    [box addSubview:top];

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"Aetheric", @"Roblox"]];
    seg.selectedSegmentIndex = 0;
    seg.backgroundColor = ovrPanelBg();
    seg.selectedSegmentTintColor = [UIColor whiteColor];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: ovrGrayColor(), NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor blackColor], NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    [seg addTarget:self action:@selector(refreshLogsView) forControlEvents:UIControlEventValueChanged];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:seg];
    self.logsSegment = seg;

    UISegmentedControl *lvSeg = [[UISegmentedControl alloc] initWithItems:@[@"All", @"Info", @"Warn", @"Error"]];
    lvSeg.selectedSegmentIndex = 0;
    lvSeg.backgroundColor = ovrPanelBg();
    lvSeg.selectedSegmentTintColor = [UIColor whiteColor];
    [lvSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: ovrGrayColor(), NSFontAttributeName: [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium]} forState:UIControlStateNormal];
    [lvSeg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor blackColor], NSFontAttributeName: [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    [lvSeg addTarget:self action:@selector(refreshLogsView) forControlEvents:UIControlEventValueChanged];
    lvSeg.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:lvSeg];
    self.logsLevelSegment = lvSeg;

    UITextView *tv = [[UITextView alloc] init];
    tv.backgroundColor = ovrPanelBg();
    tv.textColor = ovrCodeTextColor();
    tv.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    tv.editable = NO;
    tv.selectable = YES;
    tv.layer.cornerRadius = 12;
    tv.layer.borderColor = ovrBorderColor().CGColor;
    tv.layer.borderWidth = 1;
    tv.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:tv];
    self.logsTextView = tv;

    [NSLayoutConstraint activateConstraints:@[
        [top.topAnchor constraintEqualToAnchor:box.topAnchor constant:14],
        [top.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [top.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [seg.topAnchor constraintEqualToAnchor:top.bottomAnchor constant:10],
        [seg.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [seg.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [seg.heightAnchor constraintEqualToConstant:30],
        [lvSeg.topAnchor constraintEqualToAnchor:seg.bottomAnchor constant:8],
        [lvSeg.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [lvSeg.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [lvSeg.heightAnchor constraintEqualToConstant:28],
        [tv.topAnchor constraintEqualToAnchor:lvSeg.bottomAnchor constant:10],
        [tv.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [tv.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [tv.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-14]
    ]];
    return page;
}

- (UIView *)buildSettingsPage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrCardBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:460 maxH:460];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:box.topAnchor constant:14],
        [scroll.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-14],
        [scroll.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [scroll.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];

    [stack addArrangedSubview:[self makeSectionHeader:@"APPEARANCE"]];
    self.sideControl = [self addSegmentRowTo:stack icon:@"sidebar.right" title:@"Sidebar position" sub:@"Switch left or right side" items:@[@"Right", @"Left"] initial:(self.sidebarOnLeft ? 1 : 0) action:@selector(sideChanged:)];
    self.compactSwitch = [self addSettingRowTo:stack icon:@"list.bullet" title:@"Compact menu" sub:@"Show only icons in sidebar" initial:self.compactMode tag:1];
    self.hlSwitch = [self addSettingRowTo:stack icon:@"chevron.left.forwardslash.chevron.right" title:@"Syntax highlighting" sub:@"Color Lua code in the editor" initial:self.syntaxHighlight tag:2];
    self.starsSwitch = [self addSettingRowTo:stack icon:@"star" title:@"Show stars" sub:@"Starry background behind the app" initial:self.starsEnabled tag:8];

    [stack addArrangedSubview:[self makeSectionHeader:@"BEHAVIOR"]];
    self.swipeSwitch = [self addSettingRowTo:stack icon:@"arrow.left.and.right" title:@"Swipe & pull gestures" sub:@"Drag menu off to hide, pull edge to open" initial:self.swipeEnabled tag:3];
    self.hiddenStyleControl = [self addSegmentRowTo:stack icon:@"square.on.square" title:@"Hidden style" sub:@"Show Aetheric icon or side pull box" items:@[@"Icon", @"Box"] initial:(self.useBoxTrigger ? 1 : 0) action:@selector(hiddenStyleChanged:)];
    self.logoSwitch = [self addSettingRowTo:stack icon:@"bolt.fill" title:@"Show hidden trigger" sub:@"Display icon or box when menu is hidden" initial:self.showFloatingLogo tag:4];
    self.logoClickSwitch = [self addSettingRowTo:stack icon:@"scope" title:@"Clickable button" sub:@"Off = drag only, On = tap to open" initial:self.floatingLogoClickable tag:5];

    [stack addArrangedSubview:[self makeSectionHeader:@"PROTECTION"]];
    self.antiAfkSwitch = [self addSettingRowTo:stack icon:@"shield.fill" title:@"Anti-AFK" sub:@"Prevent 20-minute idle kick" initial:self.antiAfk tag:6];
    self.bgKeepAliveSwitch = [self addSettingRowTo:stack icon:@"arrow.clockwise" title:@"Background keepalive" sub:@"Stay connected when switching apps" initial:self.bgKeepAlive tag:7];

    [stack addArrangedSubview:[self makeSectionHeader:@"ACCOUNT"]];
    [self addActionRowTo:stack icon:@"sparkles" title:@"New UI" sub:@"Use the same menu as Android" buttonTitle:@"Switch" action:@selector(useHTMLTapped)];
    [self addActionRowTo:stack icon:@"trash" title:@"Clear data" sub:@"Reset saved scripts and local settings" buttonTitle:@"Clear" action:@selector(clearDataTapped)];
    self.acctLabel = [self addActionRowTo:stack icon:@"person.crop.circle" title:@"" sub:@"Your Discord account" buttonTitle:@"Log out" action:@selector(logoutTapped)];
    [self refreshAccountLabel];

    return page;
}

- (UILabel *)makeSectionHeader:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = ovrDimColor();
    l.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
    [l.heightAnchor constraintEqualToConstant:26].active = YES;
    return l;
}

- (UIView *)makeSettingIconBox:(NSString *)sfName {
    UIView *icBox = [[UIView alloc] init];
    icBox.backgroundColor = ovrTileBg();
    icBox.layer.cornerRadius = 8;
    icBox.layer.borderWidth = 1.0;
    icBox.layer.borderColor = ovrBorderColor().CGColor;
    icBox.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *iv = [[UIImageView alloc] initWithImage:[self sfSymbol:sfName size:14]];
    iv.tintColor = ovrWhiteColor();
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    [icBox addSubview:iv];
    [NSLayoutConstraint activateConstraints:@[
        [icBox.widthAnchor constraintEqualToConstant:30],
        [icBox.heightAnchor constraintEqualToConstant:30],
        [iv.centerXAnchor constraintEqualToAnchor:icBox.centerXAnchor],
        [iv.centerYAnchor constraintEqualToAnchor:icBox.centerYAnchor]
    ]];
    return icBox;
}

- (UISegmentedControl *)addSegmentRowTo:(UIStackView *)stack icon:(NSString *)iconName title:(NSString *)title sub:(NSString *)sub items:(NSArray<NSString *> *)items initial:(NSInteger)initial action:(SEL)action {
    UIView *row = [[UIView alloc] init];
    UIView *icBox = [self makeSettingIconBox:iconName];

    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.textColor = ovrWhiteColor();
    t.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *s = [[UILabel alloc] init];
    s.text = sub;
    s.textColor = ovrGrayColor();
    s.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    s.translatesAutoresizingMaskIntoConstraints = NO;

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:items];
    seg.selectedSegmentIndex = initial;
    seg.backgroundColor = ovrPanelBg();
    seg.selectedSegmentTintColor = [UIColor whiteColor];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: ovrGrayColor(), NSFontAttributeName: [UIFont systemFontOfSize:12.5]} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor blackColor], NSFontAttributeName: [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium]} forState:UIControlStateSelected];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    [seg addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [row addSubview:icBox];
    [row addSubview:t];
    [row addSubview:s];
    [row addSubview:seg];
    [NSLayoutConstraint activateConstraints:@[
        [icBox.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [icBox.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [t.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:icBox.trailingAnchor constant:10],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:icBox.trailingAnchor constant:10],
        [s.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10],
        [seg.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [seg.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [seg.widthAnchor constraintEqualToConstant:118],
        [t.trailingAnchor constraintLessThanOrEqualToAnchor:seg.leadingAnchor constant:-10],
        [s.trailingAnchor constraintLessThanOrEqualToAnchor:seg.leadingAnchor constant:-10]
    ]];
    [stack addArrangedSubview:row];
    return seg;
}

- (UISwitch *)addSettingRowTo:(UIStackView *)stack icon:(NSString *)iconName title:(NSString *)title sub:(NSString *)sub initial:(BOOL)initial tag:(NSInteger)tag {
    UIView *row = [[UIView alloc] init];
    UIView *sep = [[UIView alloc] init];
    sep.backgroundColor = ovrBorderColor();
    sep.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:sep];

    UIView *icBox = [self makeSettingIconBox:iconName];

    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.textColor = ovrWhiteColor();
    t.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *s = [[UILabel alloc] init];
    s.text = sub;
    s.textColor = ovrGrayColor();
    s.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    s.numberOfLines = 0;
    s.translatesAutoresizingMaskIntoConstraints = NO;

    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = initial;
    sw.tag = tag;
    sw.onTintColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    sw.thumbTintColor = [UIColor whiteColor];
    sw.transform = CGAffineTransformMakeScale(0.88, 0.88);
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    [sw addTarget:self action:@selector(settingChanged:) forControlEvents:UIControlEventValueChanged];

    [row addSubview:icBox];
    [row addSubview:t];
    [row addSubview:s];
    [row addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [sep.topAnchor constraintEqualToAnchor:row.topAnchor],
        [sep.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [sep.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [sep.heightAnchor constraintEqualToConstant:1],
        [icBox.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [icBox.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [t.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:icBox.trailingAnchor constant:10],
        [t.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:icBox.trailingAnchor constant:10],
        [s.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [s.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]
    ]];
    [stack addArrangedSubview:row];
    return sw;
}

- (UILabel *)addActionRowTo:(UIStackView *)stack icon:(NSString *)iconName title:(NSString *)title sub:(NSString *)sub buttonTitle:(NSString *)btnTitle action:(SEL)action {
    UIView *row = [[UIView alloc] init];
    UIView *sep = [[UIView alloc] init];
    sep.backgroundColor = ovrBorderColor();
    sep.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:sep];

    UIView *icBox = [self makeSettingIconBox:iconName];

    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.textColor = ovrWhiteColor();
    t.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *s = [[UILabel alloc] init];
    s.text = sub;
    s.textColor = ovrGrayColor();
    s.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    s.numberOfLines = 0;
    s.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.backgroundColor = ovrTileBg();
    btn.layer.cornerRadius = 10;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = ovrBorderColor().CGColor;
    [btn setTitle:btnTitle forState:UIControlStateNormal];
    [btn setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    btn.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:btn];

    [row addSubview:icBox];
    [row addSubview:t];
    [row addSubview:s];
    [row addSubview:btn];
    [NSLayoutConstraint activateConstraints:@[
        [sep.topAnchor constraintEqualToAnchor:row.topAnchor],
        [sep.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [sep.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [sep.heightAnchor constraintEqualToConstant:1],
        [icBox.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [icBox.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [t.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:icBox.trailingAnchor constant:10],
        [t.trailingAnchor constraintLessThanOrEqualToAnchor:btn.leadingAnchor constant:-10],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:icBox.trailingAnchor constant:10],
        [s.trailingAnchor constraintLessThanOrEqualToAnchor:btn.leadingAnchor constant:-10],
        [s.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10],
        [btn.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [btn.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [btn.heightAnchor constraintEqualToConstant:32]
    ]];
    [stack addArrangedSubview:row];
    return t;
}

- (void)refreshAccountLabel {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *n = [ud stringForKey:@"aetheric-auth-username"];
    self.acctLabel.text = n.length > 0 ? [NSString stringWithFormat:@"Signed in as %@", n] : @"Not signed in";
}

- (void)setupModals {
    UIView *sheet = [[UIView alloc] init];
    sheet.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    sheet.hidden = YES;
    sheet.alpha = 0;
    sheet.translatesAutoresizingMaskIntoConstraints = NO;
    [self.appContainer addSubview:sheet];
    [NSLayoutConstraint activateConstraints:@[
        [sheet.topAnchor constraintEqualToAnchor:self.appContainer.topAnchor],
        [sheet.bottomAnchor constraintEqualToAnchor:self.appContainer.bottomAnchor],
        [sheet.leadingAnchor constraintEqualToAnchor:self.appContainer.leadingAnchor],
        [sheet.trailingAnchor constraintEqualToAnchor:self.appContainer.trailingAnchor]
    ]];
    self.sheetModal = sheet;

    UIView *sBox = [self makeCardWithRadius:20 bg:ovrSidebarBg()];
    [sheet addSubview:sBox];
    self.sheetCard = sBox;
    NSLayoutConstraint *swPref = [sBox.widthAnchor constraintEqualToAnchor:sheet.widthAnchor constant:-32];
    swPref.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *shPref = [sBox.heightAnchor constraintEqualToAnchor:sheet.heightAnchor constant:-32];
    shPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [sBox.centerXAnchor constraintEqualToAnchor:sheet.centerXAnchor],
        [sBox.centerYAnchor constraintEqualToAnchor:sheet.centerYAnchor],
        [sBox.widthAnchor constraintLessThanOrEqualToConstant:400],
        [sBox.heightAnchor constraintLessThanOrEqualToConstant:300],
        swPref, shPref
    ]];

    UILabel *sTitle = [[UILabel alloc] init];
    sTitle.text = @"New script";
    sTitle.textColor = ovrWhiteColor();
    sTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    sTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [sBox addSubview:sTitle];

    UITextField *sName = [[UITextField alloc] init];
    sName.backgroundColor = ovrPanelBg();
    sName.textColor = ovrWhiteColor();
    sName.tintColor = [UIColor whiteColor];
    sName.keyboardAppearance = UIKeyboardAppearanceDark;
    sName.font = [UIFont systemFontOfSize:14];
    sName.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Script name" attributes:@{NSForegroundColorAttributeName: ovrDimColor()}];
    sName.layer.cornerRadius = 10;
    sName.layer.borderWidth = 1.0;
    sName.layer.borderColor = ovrBorderColor().CGColor;
    sName.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 38)];
    sName.leftViewMode = UITextFieldViewModeAlways;
    sName.delegate = self;
    sName.translatesAutoresizingMaskIntoConstraints = NO;
    self.sheetNameField = sName;
    [sBox addSubview:sName];

    UITextView *sCode = [[UITextView alloc] init];
    sCode.backgroundColor = ovrPanelBg();
    sCode.textColor = ovrCodeTextColor();
    sCode.tintColor = [UIColor whiteColor];
    sCode.keyboardAppearance = UIKeyboardAppearanceDark;
    sCode.font = [UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular];
    sCode.layer.cornerRadius = 10;
    sCode.layer.borderWidth = 1.0;
    sCode.layer.borderColor = ovrBorderColor().CGColor;
    sCode.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    sCode.autocorrectionType = UITextAutocorrectionTypeNo;
    sCode.autocapitalizationType = UITextAutocapitalizationTypeNone;
    sCode.translatesAutoresizingMaskIntoConstraints = NO;
    self.sheetCodeView = sCode;
    [sBox addSubview:sCode];

    UIView *autoRow = [[UIView alloc] init];
    autoRow.backgroundColor = ovrPanelBg();
    autoRow.layer.cornerRadius = 10;
    autoRow.layer.borderWidth = 1.0;
    autoRow.layer.borderColor = ovrBorderColor().CGColor;
    autoRow.translatesAutoresizingMaskIntoConstraints = NO;
    [sBox addSubview:autoRow];

    UILabel *autoTitle = [[UILabel alloc] init];
    autoTitle.text = @"Auto-execute";
    autoTitle.textColor = ovrWhiteColor();
    autoTitle.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    UILabel *autoSub = [[UILabel alloc] init];
    autoSub.text = @"Run automatically when joining a game";
    autoSub.textColor = ovrGrayColor();
    autoSub.font = [UIFont systemFontOfSize:11];
    UIStackView *autoText = [[UIStackView alloc] initWithArrangedSubviews:@[autoTitle, autoSub]];
    autoText.axis = UILayoutConstraintAxisVertical;
    autoText.spacing = 1;
    autoText.translatesAutoresizingMaskIntoConstraints = NO;
    [autoRow addSubview:autoText];

    UISwitch *autoSw = [[UISwitch alloc] init];
    autoSw.onTintColor = [UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0];
    autoSw.translatesAutoresizingMaskIntoConstraints = NO;
    self.sheetAutoExecSwitch = autoSw;
    [autoRow addSubview:autoSw];

    [NSLayoutConstraint activateConstraints:@[
        [autoText.leadingAnchor constraintEqualToAnchor:autoRow.leadingAnchor constant:12],
        [autoText.centerYAnchor constraintEqualToAnchor:autoRow.centerYAnchor],
        [autoSw.trailingAnchor constraintEqualToAnchor:autoRow.trailingAnchor constant:-12],
        [autoSw.centerYAnchor constraintEqualToAnchor:autoRow.centerYAnchor]
    ]];

    UIButton *sCancel = [UIButton buttonWithType:UIButtonTypeSystem];
    sCancel.backgroundColor = ovrTileBg();
    sCancel.layer.cornerRadius = 14;
    sCancel.layer.borderWidth = 1.0;
    sCancel.layer.borderColor = ovrBorderColor().CGColor;
    [sCancel setTitle:@"Cancel" forState:UIControlStateNormal];
    [sCancel setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    sCancel.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [sCancel addTarget:self action:@selector(closeSheet) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:sCancel];

    UIButton *sSave = [UIButton buttonWithType:UIButtonTypeSystem];
    sSave.backgroundColor = [UIColor whiteColor];
    sSave.layer.cornerRadius = 14;
    [sSave setTitle:@"Save" forState:UIControlStateNormal];
    [sSave setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    sSave.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [sSave addTarget:self action:@selector(saveNewScript) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:sSave];

    UIStackView *sBtns = [[UIStackView alloc] initWithArrangedSubviews:@[sCancel, sSave]];
    sBtns.distribution = UIStackViewDistributionFillEqually;
    sBtns.spacing = 8;
    sBtns.translatesAutoresizingMaskIntoConstraints = NO;
    [sBox addSubview:sBtns];

    [NSLayoutConstraint activateConstraints:@[
        [sTitle.topAnchor constraintEqualToAnchor:sBox.topAnchor constant:16],
        [sTitle.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:16],
        [sName.topAnchor constraintEqualToAnchor:sTitle.bottomAnchor constant:10],
        [sName.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:16],
        [sName.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-16],
        [sName.heightAnchor constraintEqualToConstant:38],
        [sCode.topAnchor constraintEqualToAnchor:sName.bottomAnchor constant:10],
        [sCode.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:16],
        [sCode.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-16],
        [autoRow.topAnchor constraintEqualToAnchor:sCode.bottomAnchor constant:10],
        [autoRow.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:16],
        [autoRow.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-16],
        [autoRow.heightAnchor constraintEqualToConstant:48],
        [sBtns.topAnchor constraintEqualToAnchor:autoRow.bottomAnchor constant:10],
        [sBtns.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:16],
        [sBtns.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-16],
        [sBtns.bottomAnchor constraintEqualToAnchor:sBox.bottomAnchor constant:-16],
        [sBtns.heightAnchor constraintEqualToConstant:42]
    ]];

    UIView *viewer = [[UIView alloc] init];
    viewer.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    viewer.hidden = YES;
    viewer.alpha = 0;
    viewer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.appContainer addSubview:viewer];
    [NSLayoutConstraint activateConstraints:@[
        [viewer.topAnchor constraintEqualToAnchor:self.appContainer.topAnchor],
        [viewer.bottomAnchor constraintEqualToAnchor:self.appContainer.bottomAnchor],
        [viewer.leadingAnchor constraintEqualToAnchor:self.appContainer.leadingAnchor],
        [viewer.trailingAnchor constraintEqualToAnchor:self.appContainer.trailingAnchor]
    ]];
    self.viewerModal = viewer;

    UIView *vBox = [self makeCardWithRadius:20 bg:ovrSidebarBg()];
    [viewer addSubview:vBox];
    self.viewerCard = vBox;
    NSLayoutConstraint *vwPref = [vBox.widthAnchor constraintEqualToAnchor:viewer.widthAnchor constant:-32];
    vwPref.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *vhPref = [vBox.heightAnchor constraintEqualToAnchor:viewer.heightAnchor constant:-32];
    vhPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [vBox.centerXAnchor constraintEqualToAnchor:viewer.centerXAnchor],
        [vBox.centerYAnchor constraintEqualToAnchor:viewer.centerYAnchor],
        [vBox.widthAnchor constraintLessThanOrEqualToConstant:460],
        [vBox.heightAnchor constraintLessThanOrEqualToConstant:420],
        vwPref, vhPref
    ]];

    UIView *vBanner = [[UIView alloc] init];
    vBanner.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    vBanner.layer.cornerRadius = 10;
    vBanner.clipsToBounds = YES;
    vBanner.translatesAutoresizingMaskIntoConstraints = NO;
    [vBox addSubview:vBanner];

    UIImageView *vBannerImg = [[UIImageView alloc] init];
    vBannerImg.contentMode = UIViewContentModeScaleAspectFill;
    vBannerImg.translatesAutoresizingMaskIntoConstraints = NO;
    [vBanner addSubview:vBannerImg];
    self.viewerBannerImg = vBannerImg;

    UIView *vScrim = [[UIView alloc] init];
    vScrim.backgroundColor = [UIColor colorWithWhite:0.02 alpha:0.55];
    vScrim.translatesAutoresizingMaskIntoConstraints = NO;
    [vBanner addSubview:vScrim];

    UILabel *vTitle = [[UILabel alloc] init];
    vTitle.textColor = ovrWhiteColor();
    vTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    vTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.viewerTitleLabel = vTitle;
    [vBanner addSubview:vTitle];

    UILabel *vSub = [[UILabel alloc] init];
    vSub.textColor = ovrGrayColor();
    vSub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    vSub.translatesAutoresizingMaskIntoConstraints = NO;
    self.viewerSubLabel = vSub;
    [vBanner addSubview:vSub];

    UITextView *vCode = [[UITextView alloc] init];
    vCode.editable = NO;
    vCode.backgroundColor = ovrPanelBg();
    vCode.layer.cornerRadius = 10;
    vCode.layer.borderWidth = 1.0;
    vCode.layer.borderColor = ovrBorderColor().CGColor;
    vCode.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    vCode.translatesAutoresizingMaskIntoConstraints = NO;
    self.viewerCodeView = vCode;
    [vBox addSubview:vCode];

    UIButton *vClose = [UIButton buttonWithType:UIButtonTypeSystem];
    vClose.backgroundColor = ovrTileBg();
    vClose.layer.cornerRadius = 14;
    vClose.layer.borderWidth = 1.0;
    vClose.layer.borderColor = ovrBorderColor().CGColor;
    [vClose setTitle:@"Close" forState:UIControlStateNormal];
    [vClose setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    vClose.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [vClose addTarget:self action:@selector(closeViewer) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:vClose];

    UIButton *vSave = [UIButton buttonWithType:UIButtonTypeSystem];
    vSave.backgroundColor = ovrTileBg();
    vSave.layer.cornerRadius = 14;
    vSave.layer.borderWidth = 1.0;
    vSave.layer.borderColor = ovrBorderColor().CGColor;
    [vSave setTitle:@"Save" forState:UIControlStateNormal];
    [vSave setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    vSave.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [vSave addTarget:self action:@selector(saveViewerScript) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:vSave];
    self.viewerSaveBtn = vSave;

    UIButton *vRun = [UIButton buttonWithType:UIButtonTypeSystem];
    vRun.backgroundColor = [UIColor whiteColor];
    vRun.layer.cornerRadius = 14;
    [vRun setTitle:@"Execute" forState:UIControlStateNormal];
    [vRun setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    vRun.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [vRun addTarget:self action:@selector(runViewerScript) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:vRun];

    UIStackView *vBtns = [[UIStackView alloc] initWithArrangedSubviews:@[vClose, vSave, vRun]];
    vBtns.distribution = UIStackViewDistributionFillEqually;
    vBtns.spacing = 8;
    vBtns.translatesAutoresizingMaskIntoConstraints = NO;
    [vBox addSubview:vBtns];

    [NSLayoutConstraint activateConstraints:@[
        [vBanner.topAnchor constraintEqualToAnchor:vBox.topAnchor constant:16],
        [vBanner.leadingAnchor constraintEqualToAnchor:vBox.leadingAnchor constant:16],
        [vBanner.trailingAnchor constraintEqualToAnchor:vBox.trailingAnchor constant:-16],
        [vBanner.heightAnchor constraintEqualToConstant:116],
        [vBannerImg.topAnchor constraintEqualToAnchor:vBanner.topAnchor],
        [vBannerImg.bottomAnchor constraintEqualToAnchor:vBanner.bottomAnchor],
        [vBannerImg.leadingAnchor constraintEqualToAnchor:vBanner.leadingAnchor],
        [vBannerImg.trailingAnchor constraintEqualToAnchor:vBanner.trailingAnchor],
        [vScrim.topAnchor constraintEqualToAnchor:vBanner.topAnchor],
        [vScrim.bottomAnchor constraintEqualToAnchor:vBanner.bottomAnchor],
        [vScrim.leadingAnchor constraintEqualToAnchor:vBanner.leadingAnchor],
        [vScrim.trailingAnchor constraintEqualToAnchor:vBanner.trailingAnchor],
        [vSub.bottomAnchor constraintEqualToAnchor:vBanner.bottomAnchor constant:-10],
        [vSub.leadingAnchor constraintEqualToAnchor:vBanner.leadingAnchor constant:12],
        [vSub.trailingAnchor constraintEqualToAnchor:vBanner.trailingAnchor constant:-12],
        [vTitle.bottomAnchor constraintEqualToAnchor:vSub.topAnchor constant:-2],
        [vTitle.leadingAnchor constraintEqualToAnchor:vBanner.leadingAnchor constant:12],
        [vTitle.trailingAnchor constraintEqualToAnchor:vBanner.trailingAnchor constant:-12],
        [vCode.topAnchor constraintEqualToAnchor:vBanner.bottomAnchor constant:10],
        [vCode.leadingAnchor constraintEqualToAnchor:vBox.leadingAnchor constant:16],
        [vCode.trailingAnchor constraintEqualToAnchor:vBox.trailingAnchor constant:-16],
        [vBtns.topAnchor constraintEqualToAnchor:vCode.bottomAnchor constant:10],
        [vBtns.leadingAnchor constraintEqualToAnchor:vBox.leadingAnchor constant:16],
        [vBtns.trailingAnchor constraintEqualToAnchor:vBox.trailingAnchor constant:-16],
        [vBtns.bottomAnchor constraintEqualToAnchor:vBox.bottomAnchor constant:-16],
        [vBtns.heightAnchor constraintEqualToConstant:42]
    ]];

    UIView *fm = [[UIView alloc] init];
    fm.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    fm.hidden = YES;
    fm.alpha = 0;
    fm.translatesAutoresizingMaskIntoConstraints = NO;
    [self.appContainer addSubview:fm];
    [NSLayoutConstraint activateConstraints:@[
        [fm.topAnchor constraintEqualToAnchor:self.appContainer.topAnchor],
        [fm.bottomAnchor constraintEqualToAnchor:self.appContainer.bottomAnchor],
        [fm.leadingAnchor constraintEqualToAnchor:self.appContainer.leadingAnchor],
        [fm.trailingAnchor constraintEqualToAnchor:self.appContainer.trailingAnchor]
    ]];
    self.filterModal = fm;

    UIView *fBox = [self makeCardWithRadius:20 bg:ovrSidebarBg()];
    [fm addSubview:fBox];
    self.filterCard = fBox;
    NSLayoutConstraint *fwPref = [fBox.widthAnchor constraintEqualToAnchor:fm.widthAnchor constant:-32];
    fwPref.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *fhPref = [fBox.heightAnchor constraintEqualToAnchor:fm.heightAnchor constant:-32];
    fhPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [fBox.centerXAnchor constraintEqualToAnchor:fm.centerXAnchor],
        [fBox.centerYAnchor constraintEqualToAnchor:fm.centerYAnchor],
        [fBox.widthAnchor constraintLessThanOrEqualToConstant:420],
        [fBox.heightAnchor constraintLessThanOrEqualToConstant:460],
        fwPref, fhPref
    ]];

    UILabel *fTitle = [[UILabel alloc] init];
    fTitle.text = @"Filters";
    fTitle.textColor = ovrWhiteColor();
    fTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    fTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [fBox addSubview:fTitle];

    UIScrollView *fScroll = [[UIScrollView alloc] init];
    fScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [fBox addSubview:fScroll];

    UIStackView *fStack = [[UIStackView alloc] init];
    fStack.axis = UILayoutConstraintAxisVertical;
    fStack.spacing = 10;
    fStack.translatesAutoresizingMaskIntoConstraints = NO;
    [fScroll addSubview:fStack];

    self.fModeSeg = [self addFilterSegmentTo:fStack label:@"Script type" items:@[@"Any", @"Free", @"Paid"]];
    self.fSortSeg = [self addFilterSegmentTo:fStack label:@"Sort by" items:@[@"Updated", @"Newest", @"Views", @"Likes"]];
    self.fOrderSeg = [self addFilterSegmentTo:fStack label:@"Order" items:@[@"Descending", @"Ascending"]];

    self.fVerSwitch = [self addSettingRowTo:fStack icon:@"checkmark.seal" title:@"Verified only" sub:@"Only scripts verified by ScriptBlox" initial:NO tag:100];
    self.fNoKeySwitch = [self addSettingRowTo:fStack icon:@"lock.open" title:@"No key system" sub:@"Hide scripts that ask for a key" initial:NO tag:101];
    self.fUnivSwitch = [self addSettingRowTo:fStack icon:@"globe" title:@"Universal only" sub:@"Scripts that work in any game" initial:NO tag:102];
    self.fNoPatchSwitch = [self addSettingRowTo:fStack icon:@"shield" title:@"Hide patched" sub:@"Skip scripts that no longer work" initial:NO tag:103];

    self.fPlaceField = [self addFilterInputTo:fStack placeholder:@"Place ID"];
    self.fOwnerField = [self addFilterInputTo:fStack placeholder:@"Author username"];

    UIButton *fReset = [UIButton buttonWithType:UIButtonTypeSystem];
    fReset.backgroundColor = ovrTileBg();
    fReset.layer.cornerRadius = 14;
    fReset.layer.borderWidth = 1.0;
    fReset.layer.borderColor = ovrBorderColor().CGColor;
    [fReset setTitle:@"Reset" forState:UIControlStateNormal];
    [fReset setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    fReset.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [fReset addTarget:self action:@selector(resetFilterModal) forControlEvents:UIControlEventTouchUpInside];

    UIButton *fApply = [UIButton buttonWithType:UIButtonTypeSystem];
    fApply.backgroundColor = [UIColor whiteColor];
    fApply.layer.cornerRadius = 14;
    [fApply setTitle:@"Apply" forState:UIControlStateNormal];
    [fApply setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    fApply.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [fApply addTarget:self action:@selector(applyFilterModal) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *fBtns = [[UIStackView alloc] initWithArrangedSubviews:@[fReset, fApply]];
    fBtns.distribution = UIStackViewDistributionFillEqually;
    fBtns.spacing = 8;
    fBtns.translatesAutoresizingMaskIntoConstraints = NO;
    [fBox addSubview:fBtns];

    [NSLayoutConstraint activateConstraints:@[
        [fTitle.topAnchor constraintEqualToAnchor:fBox.topAnchor constant:16],
        [fTitle.leadingAnchor constraintEqualToAnchor:fBox.leadingAnchor constant:16],
        [fScroll.topAnchor constraintEqualToAnchor:fTitle.bottomAnchor constant:10],
        [fScroll.leadingAnchor constraintEqualToAnchor:fBox.leadingAnchor constant:16],
        [fScroll.trailingAnchor constraintEqualToAnchor:fBox.trailingAnchor constant:-16],
        [fStack.topAnchor constraintEqualToAnchor:fScroll.contentLayoutGuide.topAnchor],
        [fStack.bottomAnchor constraintEqualToAnchor:fScroll.contentLayoutGuide.bottomAnchor],
        [fStack.leadingAnchor constraintEqualToAnchor:fScroll.contentLayoutGuide.leadingAnchor],
        [fStack.trailingAnchor constraintEqualToAnchor:fScroll.contentLayoutGuide.trailingAnchor],
        [fStack.widthAnchor constraintEqualToAnchor:fScroll.frameLayoutGuide.widthAnchor],
        [fBtns.topAnchor constraintEqualToAnchor:fScroll.bottomAnchor constant:10],
        [fBtns.leadingAnchor constraintEqualToAnchor:fBox.leadingAnchor constant:16],
        [fBtns.trailingAnchor constraintEqualToAnchor:fBox.trailingAnchor constant:-16],
        [fBtns.bottomAnchor constraintEqualToAnchor:fBox.bottomAnchor constant:-16],
        [fBtns.heightAnchor constraintEqualToConstant:42]
    ]];
}

- (UISegmentedControl *)addFilterSegmentTo:(UIStackView *)stack label:(NSString *)label items:(NSArray<NSString *> *)items {
    UILabel *l = [[UILabel alloc] init];
    l.text = label;
    l.textColor = ovrGrayColor();
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    [stack addArrangedSubview:l];

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:items];
    seg.selectedSegmentIndex = 0;
    seg.backgroundColor = ovrPanelBg();
    seg.selectedSegmentTintColor = [UIColor whiteColor];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: ovrGrayColor(), NSFontAttributeName: [UIFont systemFontOfSize:12]} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor blackColor], NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]} forState:UIControlStateSelected];
    [seg.heightAnchor constraintEqualToConstant:30].active = YES;
    [stack addArrangedSubview:seg];
    return seg;
}

- (UITextField *)addFilterInputTo:(UIStackView *)stack placeholder:(NSString *)placeholder {
    UITextField *tf = [[UITextField alloc] init];
    tf.backgroundColor = ovrPanelBg();
    tf.textColor = ovrWhiteColor();
    tf.tintColor = [UIColor whiteColor];
    tf.keyboardAppearance = UIKeyboardAppearanceDark;
    tf.font = [UIFont systemFontOfSize:13.5];
    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder attributes:@{NSForegroundColorAttributeName: ovrDimColor()}];
    tf.layer.cornerRadius = 10;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = ovrBorderColor().CGColor;
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 36)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.delegate = self;
    [tf.heightAnchor constraintEqualToConstant:36].active = YES;
    [stack addArrangedSubview:tf];
    return tf;
}

- (void)setupFloatingLogo {
    UIButton *logo = [UIButton buttonWithType:UIButtonTypeCustom];
    logo.backgroundColor = ovrSidebarBg();
    logo.layer.cornerRadius = 16;
    logo.layer.borderWidth = 1.0;
    logo.layer.borderColor = ovrBorderHoverColor().CGColor;
    logo.hidden = YES;

    UIImage *aethericImg = ovrAethericIconImage();
    if (aethericImg) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:aethericImg];
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.frame = CGRectMake(10, 10, 28, 28);
        iv.userInteractionEnabled = NO;
        [logo addSubview:iv];
    } else {
        [logo setImage:[self sfSymbol:@"sparkles" size:18] forState:UIControlStateNormal];
        logo.tintColor = [UIColor whiteColor];
    }

    NSDictionary *pos = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"aetheric-logo-pos"];
    CGFloat x = pos ? [pos[@"x"] floatValue] : 16;
    CGFloat y = pos ? [pos[@"y"] floatValue] : 120;
    x = MAX(8, MIN(x, MAX(8, self.view.bounds.size.width - 56)));
    y = MAX(20, MIN(y, MAX(20, self.view.bounds.size.height - 68)));
    logo.frame = CGRectMake(x, y, 48, 48);

    [logo addTarget:self action:@selector(logoTapped) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:logo];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleLogoPan:)];
    [logo addGestureRecognizer:pan];
    [self.view addSubview:logo];
    self.floatingLogo = logo;

    UIButton *box = [UIButton buttonWithType:UIButtonTypeCustom];
    box.backgroundColor = ovrSidebarBg();
    box.layer.cornerRadius = 10;
    box.layer.borderWidth = 1.0;
    box.layer.borderColor = ovrBorderHoverColor().CGColor;
    box.hidden = YES;
    CGFloat bx = self.sidebarOnLeft ? 0 : MAX(0, self.view.bounds.size.width - 20);
    CGFloat by = MAX(40, (self.view.bounds.size.height - 54) / 2.0);
    box.frame = CGRectMake(bx, by, 20, 54);

    UIView *grip = [[UIView alloc] initWithFrame:CGRectMake(8.5, 11, 3, 14)];
    grip.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    grip.layer.cornerRadius = 1.5;
    grip.userInteractionEnabled = NO;
    [box addSubview:grip];

    if (aethericImg) {
        UIImageView *biv = [[UIImageView alloc] initWithImage:aethericImg];
        biv.contentMode = UIViewContentModeScaleAspectFit;
        biv.frame = CGRectMake(4, 31, 12, 12);
        biv.userInteractionEnabled = NO;
        [box addSubview:biv];
    }

    [box addTarget:self action:@selector(logoTapped) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:box];
    UIPanGestureRecognizer *edgePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleEdgeBoxPan:)];
    [box addGestureRecognizer:edgePan];
    [self.view addSubview:box];
    self.edgeBox = box;
}

- (void)setupToast {
    UIView *t = [self makeCardWithRadius:14 bg:ovrSidebarBg()];
    t.hidden = YES;
    t.alpha = 0;
    [self.view addSubview:t];
    self.toastView = t;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.textColor = ovrWhiteColor();
    lbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [t addSubview:lbl];
    self.toastLabel = lbl;

    [NSLayoutConstraint activateConstraints:@[
        [t.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16],
        [t.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [lbl.topAnchor constraintEqualToAnchor:t.topAnchor constant:9],
        [lbl.bottomAnchor constraintEqualToAnchor:t.bottomAnchor constant:-9],
        [lbl.leadingAnchor constraintEqualToAnchor:t.leadingAnchor constant:14],
        [lbl.trailingAnchor constraintEqualToAnchor:t.trailingAnchor constant:-14]
    ]];
}

- (void)showToast:(NSString *)message {
    if (!message.length) return;
    self.toastLabel.text = message;
    self.toastView.hidden = NO;
    self.toastView.transform = CGAffineTransformMakeTranslation(0, -14);
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.7 options:0 animations:^{
        self.toastView.alpha = 1.0;
        self.toastView.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.25 animations:^{
                self.toastView.alpha = 0;
                self.toastView.transform = CGAffineTransformMakeTranslation(0, -10);
            } completion:^(BOOL done) {
                if (self.toastView.alpha == 0) self.toastView.hidden = YES;
            }];
        });
    }];
}

- (void)setupGestures {
    UISwipeGestureRecognizer *swipeRight = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipeRight)];
    swipeRight.direction = UISwipeGestureRecognizerDirectionRight;
    [self.view addGestureRecognizer:swipeRight];

    UISwipeGestureRecognizer *swipeLeft = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipeLeft)];
    swipeLeft.direction = UISwipeGestureRecognizerDirectionLeft;
    [self.view addGestureRecognizer:swipeLeft];
}

- (void)setupLoader {
    UIView *loader = [[UIView alloc] init];
    loader.backgroundColor = [UIColor clearColor];
    loader.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:loader];
    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    dismissTap.cancelsTouchesInView = NO;
    [loader addGestureRecognizer:dismissTap];
    [NSLayoutConstraint activateConstraints:@[
        [loader.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [loader.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [loader.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [loader.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    self.loaderView = loader;

    UIView *card = [self makeCardWithRadius:24 bg:[UIColor colorWithRed:0.035 green:0.035 blue:0.035 alpha:0.92]];
    ovrAddStarfieldBackground(card, 0.25);
    [loader addSubview:card];
    self.loaderCard = card;
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:loader.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:loader.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:300]
    ]];

    UILabel *brandTitle = [[UILabel alloc] init];
    brandTitle.text = @"Aetheric";
    brandTitle.textColor = [UIColor whiteColor];
    brandTitle.font = [UIFont systemFontOfSize:22 weight:UIFontWeightMedium];
    brandTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:brandTitle];

    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spin.color = [UIColor whiteColor];
    [spin startAnimating];
    spin.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:spin];

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = @"Loading API...";
    lbl.textColor = ovrWhiteColor();
    lbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:lbl];

    UIView *track = [[UIView alloc] init];
    track.backgroundColor = ovrBorderColor();
    track.layer.cornerRadius = 1;
    track.clipsToBounds = YES;
    track.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:track];

    UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(-80, 0, 80, 2)];
    fill.backgroundColor = [UIColor whiteColor];
    [track addSubview:fill];
    self.loaderBarFill = fill;

    [NSLayoutConstraint activateConstraints:@[
        [brandTitle.topAnchor constraintEqualToAnchor:card.topAnchor constant:26],
        [brandTitle.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [spin.topAnchor constraintEqualToAnchor:brandTitle.bottomAnchor constant:14],
        [spin.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [lbl.topAnchor constraintEqualToAnchor:spin.bottomAnchor constant:14],
        [lbl.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [track.topAnchor constraintEqualToAnchor:lbl.bottomAnchor constant:14],
        [track.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:26],
        [track.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-26],
        [track.heightAnchor constraintEqualToConstant:2],
        [track.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-26]
    ]];

    UIView *login = [self makeCardWithRadius:24 bg:[UIColor colorWithRed:0.04 green:0.04 blue:0.04 alpha:0.55]];
    login.layer.borderWidth = 1.0;
    login.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
    glass.frame = login.bounds;
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    glass.userInteractionEnabled = NO;
    [login insertSubview:glass atIndex:0];
    ovrAddStarfieldBackground(login, 0.25);
    login.hidden = YES;
    [loader addSubview:login];
    self.loginCard = login;
    [NSLayoutConstraint activateConstraints:@[
        [login.centerXAnchor constraintEqualToAnchor:loader.centerXAnchor],
        [login.centerYAnchor constraintEqualToAnchor:loader.centerYAnchor],
        [login.widthAnchor constraintEqualToConstant:300]
    ]];

    UILabel *loginTitle = [[UILabel alloc] init];
    loginTitle.text = @"Aetheric";
    loginTitle.textColor = [UIColor whiteColor];
    loginTitle.font = [UIFont systemFontOfSize:22 weight:UIFontWeightMedium];
    loginTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [login addSubview:loginTitle];

    UILabel *loginSub = [[UILabel alloc] init];
    loginSub.text = @"Sign in with Discord to continue";
    loginSub.textColor = ovrGrayColor();
    loginSub.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    loginSub.translatesAutoresizingMaskIntoConstraints = NO;
    [login addSubview:loginSub];

    UIButton *discordBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    discordBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    discordBtn.layer.cornerRadius = 12;
    discordBtn.layer.borderWidth = 1.0;
    discordBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.3].CGColor;
    [discordBtn setTitle:@"Continue with Discord" forState:UIControlStateNormal];
    [discordBtn setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    discordBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    discordBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [discordBtn addTarget:self action:@selector(onContinueWithDiscord:) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:discordBtn];
    [login addSubview:discordBtn];
    self.discordLoginBtn = discordBtn;

    UIActivityIndicatorView *loginSpin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    loginSpin.color = [UIColor blackColor];
    loginSpin.hidesWhenStopped = YES;
    loginSpin.translatesAutoresizingMaskIntoConstraints = NO;
    [discordBtn addSubview:loginSpin];
    self.loginSpinner = loginSpin;

    [NSLayoutConstraint activateConstraints:@[
        [loginTitle.topAnchor constraintEqualToAnchor:login.topAnchor constant:20],
        [loginTitle.centerXAnchor constraintEqualToAnchor:login.centerXAnchor],
        [loginSub.topAnchor constraintEqualToAnchor:loginTitle.bottomAnchor constant:4],
        [loginSub.centerXAnchor constraintEqualToAnchor:login.centerXAnchor],
        [discordBtn.topAnchor constraintEqualToAnchor:loginSub.bottomAnchor constant:14],
        [discordBtn.leadingAnchor constraintEqualToAnchor:login.leadingAnchor constant:20],
        [discordBtn.trailingAnchor constraintEqualToAnchor:login.trailingAnchor constant:-20],
        [discordBtn.heightAnchor constraintEqualToConstant:42],
        [discordBtn.bottomAnchor constraintEqualToAnchor:login.bottomAnchor constant:-20],
        [loginSpin.centerXAnchor constraintEqualToAnchor:discordBtn.centerXAnchor],
        [loginSpin.centerYAnchor constraintEqualToAnchor:discordBtn.centerYAnchor]
    ]];
    [loginTitle setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [loginSub setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

- (void)finishAuthAndRevealMenu {
    [self refreshAccountLabel];
    [self cloudPull];
    [UIView animateWithDuration:0.35 animations:^{
        self.loaderView.alpha = 0;
        self.loaderCard.transform = CGAffineTransformMakeScale(0.95, 0.95);
        self.loginCard.transform = CGAffineTransformMakeScale(0.95, 0.95);
        self.appContainer.alpha = 1;
    } completion:^(BOOL finished) {
        self.loaderView.hidden = YES;
        self.loginCard.hidden = YES;
        self.loaderCard.hidden = NO;
        self.loaderCard.transform = CGAffineTransformIdentity;
        self.loginCard.transform = CGAffineTransformIdentity;
    }];
}

- (void)presentLoginCard {
    self.loaderCard.hidden = YES;
    self.loginCard.hidden = NO;
    self.loginCard.alpha = 0;
    self.loginCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    self.discordLoginBtn.enabled = YES;
    self.discordLoginBtn.alpha = 1.0;
    [self stopLoginPollWithTitle:@"Continue with Discord"];

    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self.loginCard.alpha = 1;
        self.loginCard.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)stopLoginPollWithTitle:(NSString *)title {
    [self.loginPollTimer invalidate];
    self.loginPollTimer = nil;
    self.loginTicket = nil;
    self.loginBusy = NO;
    self.discordLoginBtn.enabled = YES;
    [self.discordLoginBtn setTitle:title forState:UIControlStateNormal];
    [self.loginSpinner stopAnimating];
}

- (void)onContinueWithDiscord:(UIButton *)sender {
    NSString *deviceId = [[[UIDevice currentDevice] identifierForVendor] UUIDString] ?: @"unknown";
    NSString *encodedDevice = [deviceId stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"unknown";
    NSMutableString *ticket = [NSMutableString string];
    for (int i = 0; i < 24; i++) [ticket appendFormat:@"%X", arc4random_uniform(16)];
    self.loginTicket = ticket;
    NSString *link = [NSString stringWithFormat:@"https://api.aethericed.xyz/auth/discord?device_id=%@&mode=app&ticket=%@", encodedDevice, ticket];
    NSURL *url = [NSURL URLWithString:link];
    if (!url) return;
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    sender.enabled = NO;
    [sender setTitle:@"" forState:UIControlStateNormal];
    [self.loginSpinner startAnimating];
    [self.loginPollTimer invalidate];
    NSDate *t0 = [NSDate date];
    __weak ModMenuViewController *weakSelf = self;
    self.loginPollTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
        ModMenuViewController *s = weakSelf;
        if (!s) { [t invalidate]; return; }
        if ([[NSDate date] timeIntervalSinceDate:t0] > 300) {
            [s stopLoginPollWithTitle:@"Continue with Discord"];
            [s showToast:@"Timed out, try again"];
            return;
        }
        [s tryLoginExchange];
    }];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(tryLoginExchange) name:UIApplicationDidBecomeActiveNotification object:nil];
}

- (void)tryLoginExchange {
    NSString *code = self.loginTicket;
    if (code.length == 0 || self.loginBusy) return;
    NSURL *url = [NSURL URLWithString:@"https://api.aethericed.xyz/auth/exchange"];
    NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"code": code} options:0 error:nil];
    if (!url || !body) return;
    self.loginBusy = YES;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 10.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;

    __weak ModMenuViewController *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            ModMenuViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.loginBusy = NO;
            if (error || status != 200 || ![json isKindOfClass:[NSDictionary class]]) return;

            NSString *token = json[@"token"];
            if (![token isKindOfClass:[NSString class]] || token.length == 0) {
                                return;
            }

            NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
            [ud setObject:token forKey:@"aetheric-auth-token"];

            id rawUserId = json[@"user_id"] ?: (json[@"discord_id"] ?: json[@"id"]);
            NSString *userId = [rawUserId isKindOfClass:[NSString class]] ? rawUserId : ([rawUserId isKindOfClass:[NSNumber class]] ? [rawUserId stringValue] : nil);
            if (userId.length > 0) {
                [ud setObject:userId forKey:@"aetheric-auth-user-id"];
            }
            NSString *username = json[@"username"];
            if ([username isKindOfClass:[NSString class]] && username.length > 0) {
                [ud setObject:username forKey:@"aetheric-auth-username"];
                [ModMenuManager appendLog:[NSString stringWithFormat:@"Signed in as %@", username]];
            }
            NSString *displayName = json[@"global_name"] ?: (json[@"display_name"] ?: (json[@"displayName"] ?: json[@"name"]));
            if ([displayName isKindOfClass:[NSString class]] && displayName.length > 0) {
                [ud setObject:displayName forKey:@"aetheric-auth-display-name"];
            }
            NSString *avatarUrl = json[@"avatar_url"] ?: json[@"avatarUrl"];
            NSString *avatarRaw = json[@"avatar"];
            NSString *resolvedAvatar = nil;
            if ([avatarUrl isKindOfClass:[NSString class]] && [avatarUrl hasPrefix:@"http"]) {
                resolvedAvatar = avatarUrl;
            } else if ([avatarRaw isKindOfClass:[NSString class]] && avatarRaw.length > 0) {
                if ([avatarRaw hasPrefix:@"http"]) {
                    resolvedAvatar = avatarRaw;
                } else if (userId.length > 0) {
                    NSString *ext = [avatarRaw hasPrefix:@"a_"] ? @"gif" : @"png";
                    resolvedAvatar = [NSString stringWithFormat:@"https://cdn.discordapp.com/avatars/%@/%@.%@?size=256", userId, avatarRaw, ext];
                }
            } else if (userId.length > 0 && userId.longLongValue > 0) {
                int64_t idx = (userId.longLongValue >> 22) % 6;
                resolvedAvatar = [NSString stringWithFormat:@"https://cdn.discordapp.com/embed/avatars/%lld.png", idx];
            }
            if (resolvedAvatar.length > 0) {
                [ud setObject:resolvedAvatar forKey:@"aetheric-auth-avatar"];
            }
            [strongSelf stopLoginPollWithTitle:@"Continue with Discord"];
            [[NSNotificationCenter defaultCenter] removeObserver:strongSelf name:UIApplicationDidBecomeActiveNotification object:nil];
            [strongSelf finishAuthAndRevealMenu];
        });
    }] resume];
}

- (void)showMenuAnimated {
    self.loaderView.hidden = NO;
    self.loaderView.alpha = 1;
    self.appContainer.alpha = 0;
    self.backdropBlur.alpha = 1;

    NSString *savedToken = [[NSUserDefaults standardUserDefaults] stringForKey:@"aetheric-auth-token"];
    if (savedToken.length == 0) {
        [self presentLoginCard];
        return;
    }

    self.loaderCard.hidden = NO;
    self.loginCard.hidden = YES;
    self.loaderCard.transform = CGAffineTransformMakeScale(0.92, 0.92);

    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.6 options:0 animations:^{
        self.loaderCard.transform = CGAffineTransformIdentity;
    } completion:nil];

    [UIView animateWithDuration:0.85 delay:0 options:UIViewAnimationOptionRepeat | UIViewAnimationOptionCurveEaseInOut animations:^{
        self.loaderBarFill.frame = CGRectMake(200, 0, 80, 2);
    } completion:nil];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.aethericed.xyz/auth/me"]];
    req.timeoutInterval = 8.0;
    [req setValue:[NSString stringWithFormat:@"Bearer %@", savedToken] forHTTPHeaderField:@"Authorization"];
    __weak ModMenuViewController *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        (void)error;
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        NSDictionary *meJson = nil;
        if (status == 200 && data.length > 0) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                meJson = obj;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            ModMenuViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (status == 401 || status == 403) {
                NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
                [ud removeObjectForKey:@"aetheric-auth-token"];
                [ud removeObjectForKey:@"aetheric-auth-user-id"];
                [ud removeObjectForKey:@"aetheric-auth-username"];
                [ud removeObjectForKey:@"aetheric-auth-display-name"];
                [ud removeObjectForKey:@"aetheric-auth-avatar"];
                [strongSelf presentLoginCard];
                return;
            }
            if (meJson) {
                NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
                NSDictionary *u = [meJson[@"user"] isKindOfClass:[NSDictionary class]] ? meJson[@"user"] : meJson;
                id rawId = u[@"user_id"] ?: (u[@"discord_id"] ?: u[@"id"]);
                NSString *uid = [rawId isKindOfClass:[NSString class]] ? rawId : ([rawId isKindOfClass:[NSNumber class]] ? [rawId stringValue] : nil);
                if (uid.length > 0) [ud setObject:uid forKey:@"aetheric-auth-user-id"];
                NSString *uname = u[@"username"];
                if ([uname isKindOfClass:[NSString class]] && uname.length > 0) [ud setObject:uname forKey:@"aetheric-auth-username"];
                NSString *dname = u[@"global_name"] ?: (u[@"display_name"] ?: (u[@"displayName"] ?: u[@"name"]));
                if ([dname isKindOfClass:[NSString class]] && dname.length > 0) [ud setObject:dname forKey:@"aetheric-auth-display-name"];
                NSString *avUrl = u[@"avatar_url"] ?: u[@"avatarUrl"];
                NSString *avRaw = u[@"avatar"];
                NSString *resolvedAv = nil;
                if ([avUrl isKindOfClass:[NSString class]] && [avUrl hasPrefix:@"http"]) {
                    resolvedAv = avUrl;
                } else if ([avRaw isKindOfClass:[NSString class]] && avRaw.length > 0) {
                    if ([avRaw hasPrefix:@"http"]) {
                        resolvedAv = avRaw;
                    } else if (uid.length > 0) {
                        NSString *ext = [avRaw hasPrefix:@"a_"] ? @"gif" : @"png";
                        resolvedAv = [NSString stringWithFormat:@"https://cdn.discordapp.com/avatars/%@/%@.%@?size=256", uid, avRaw, ext];
                    }
                } else if (uid.length > 0 && uid.longLongValue > 0) {
                    int64_t idx = (uid.longLongValue >> 22) % 6;
                    resolvedAv = [NSString stringWithFormat:@"https://cdn.discordapp.com/embed/avatars/%lld.png", idx];
                }
                if (resolvedAv.length > 0) [ud setObject:resolvedAv forKey:@"aetheric-auth-avatar"];
            }
            [strongSelf finishAuthAndRevealMenu];
        });
    }] resume];
}

- (void)selectPage:(NSInteger)idx animated:(BOOL)animated {
    self.activePageIndex = idx;
    [self.view endEditing:YES];
    for (NSInteger i = 0; i < (NSInteger)self.pages.count; i++) {
        UIView *p = self.pages[i];
        if (i == idx) {
            p.hidden = NO;
            if (animated) {
                p.alpha = 0;
                p.transform = CGAffineTransformMakeTranslation(0, 8);
                [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.6 options:0 animations:^{
                    p.alpha = 1;
                    p.transform = CGAffineTransformIdentity;
                } completion:nil];
            } else {
                p.alpha = 1;
                p.transform = CGAffineTransformIdentity;
            }
        } else {
            p.hidden = YES;
        }
    }
    for (UIButton *b in self.navButtons) {
        BOOL active = (b.tag == idx);
        b.backgroundColor = active ? ovrTileBg() : [UIColor clearColor];
        b.layer.borderColor = (active ? ovrBorderColor() : [UIColor clearColor]).CGColor;
        b.tintColor = active ? ovrWhiteColor() : ovrGrayColor();
        [b setTitleColor:(active ? ovrWhiteColor() : ovrGrayColor()) forState:UIControlStateNormal];
    }
    if (idx == 1 && self.hubScripts.count == 0 && !self.hubLoading) {
        [self loadHubPage];
    }
    if (idx == 3) {
        [self refreshLogsView];
    }
}

- (void)renderStateAnimated:(BOOL)animated {
    CGFloat w = self.view.bounds.size.width;
    UIEdgeInsets si = self.view.safeAreaInsets;
    CGFloat fullSw = MIN(140.0, MAX(124.0, w * 0.17));
    CGFloat sw = self.compactMode ? 58.0 : fullSw;
    CGFloat total = sw + (self.sidebarOnLeft ? si.left : si.right);
    self.sidebarWidthConstraint.constant = total;

    self.sidebarLeftConstraint.active = self.sidebarOnLeft;
    self.sidebarRightConstraint.active = !self.sidebarOnLeft;
    self.sidebarBorderLeft.active = !self.sidebarOnLeft;
    self.sidebarBorderRight.active = self.sidebarOnLeft;

    if (self.sidebarOnLeft) {
        self.sidebarLeftConstraint.constant = self.menuHidden ? -total : 0;
    } else {
        self.sidebarRightConstraint.constant = self.menuHidden ? total : 0;
    }

    BOOL wide = w > 540.0;
    if (!self.menuHidden && !self.exited && wide) {
        self.mainLeadingConstraint.constant = self.sidebarOnLeft ? sw : 0;
        self.mainTrailingConstraint.constant = self.sidebarOnLeft ? 0 : -sw;
    } else {
        self.mainLeadingConstraint.constant = 0;
        self.mainTrailingConstraint.constant = 0;
    }

    NSArray *names = @[@"Home", @"Hub", @"Executor", @"Logs", @"Settings"];
    for (UIButton *b in self.navButtons) {
        if (self.compactMode) {
            b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
            b.contentEdgeInsets = UIEdgeInsetsZero;
            b.titleEdgeInsets = UIEdgeInsetsZero;
            [b setTitle:@"" forState:UIControlStateNormal];
        } else {
            b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
            b.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
            b.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, -10);
            if (b.tag >= 0 && b.tag < (NSInteger)names.count) {
                [b setTitle:names[b.tag] forState:UIControlStateNormal];
            }
        }
    }

    BOOL menuVisible = !self.exited && !self.menuHidden;
    BOOL showTrigger = self.exited || (self.menuHidden && (self.showFloatingLogo || !self.swipeEnabled));
    self.appContainer.hidden = !menuVisible;
    [self.starsView setStarsActive:(self.starsEnabled && menuVisible)];
    self.floatingLogo.hidden = !showTrigger || self.useBoxTrigger;
    self.edgeBox.hidden = !showTrigger || !self.useBoxTrigger;
    CGFloat bx = self.sidebarOnLeft ? 0 : MAX(0, w - 20);
    CGFloat by = MAX(40, (self.view.bounds.size.height - 54) / 2.0);
    self.edgeBox.frame = CGRectMake(bx, by, 20, 54);
    self.edgeBox.layer.maskedCorners = self.sidebarOnLeft
        ? (kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner)
        : (kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner);

    void (^changes)(void) = ^{
        self.backdropBlur.alpha = menuVisible ? 1.0 : 0.0;
        self.backdropBlur.userInteractionEnabled = menuVisible;
        [self.view layoutIfNeeded];
    };

    if (animated) {
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.6 options:0 animations:changes completion:nil];
    } else {
        changes();
    }
}

- (void)navTapped:(UIButton *)sender {
    [self selectPage:sender.tag animated:YES];
}

- (void)hideToLogo {
    self.exited = YES;
    [self renderStateAnimated:YES];
}

- (void)reopenFromLogo {
    self.exited = NO;
    self.menuHidden = NO;
    [self renderStateAnimated:YES];
}

- (void)logoTapped {
    if (!self.floatingLogoClickable) return;
    [self reopenFromLogo];
}

- (void)handleMainTap:(UITapGestureRecognizer *)tap {
    [self.view endEditing:YES];
    CGPoint pt = [tap locationInView:self.mainArea];
    UIView *hit = [self.mainArea hitTest:pt withEvent:nil];
    if (hit == self.mainArea || [self.pages containsObject:hit]) {
        if (!self.menuHidden) {
            self.menuHidden = YES;
            [self renderStateAnimated:YES];
        }
    }
}

- (void)handleSwipeRight {
    if (!self.swipeEnabled) return;
    if (self.sidebarOnLeft && (self.menuHidden || self.exited)) {
        [self reopenFromLogo];
    } else if (!self.sidebarOnLeft && !self.menuHidden && !self.exited) {
        [self hideToLogo];
    }
}

- (void)handleSwipeLeft {
    if (!self.swipeEnabled) return;
    if (!self.sidebarOnLeft && (self.menuHidden || self.exited)) {
        [self reopenFromLogo];
    } else if (self.sidebarOnLeft && !self.menuHidden && !self.exited) {
        [self hideToLogo];
    }
}

- (void)handleLogoPan:(UIPanGestureRecognizer *)pan {
    CGPoint tr = [pan translationInView:self.view];
    CGPoint next = CGPointMake(pan.view.center.x + tr.x, pan.view.center.y + tr.y);
    CGFloat half = pan.view.bounds.size.width / 2.0;
    next.x = MAX(half + 8, MIN(next.x, self.view.bounds.size.width - half - 8));
    next.y = MAX(half + 20, MIN(next.y, self.view.bounds.size.height - half - 20));
    pan.view.center = next;
    [pan setTranslation:CGPointZero inView:self.view];

    if (pan.state == UIGestureRecognizerStateEnded) {
        [[NSUserDefaults standardUserDefaults] setObject:@{
            @"x": @(pan.view.frame.origin.x),
            @"y": @(pan.view.frame.origin.y)
        } forKey:@"aetheric-logo-pos"];
    }
}

- (void)handleEdgeBoxPan:(UIPanGestureRecognizer *)pan {
    if (!self.swipeEnabled) return;
    CGPoint tr = [pan translationInView:self.view];
    CGFloat openDir = self.sidebarOnLeft ? 1.0 : -1.0;
    if ((tr.x * openDir) > 22.0) {
        pan.enabled = NO;
        pan.enabled = YES;
        [self reopenFromLogo];
    }
}

- (void)sideChanged:(UISegmentedControl *)sender {
    self.sidebarOnLeft = (sender.selectedSegmentIndex == 1);
    [self saveSettings];
    [self renderStateAnimated:YES];
    [self showToast:(self.sidebarOnLeft ? @"Sidebar moved left" : @"Sidebar moved right")];
}

- (void)hiddenStyleChanged:(UISegmentedControl *)sender {
    self.useBoxTrigger = (sender.selectedSegmentIndex == 1);
    [self saveSettings];
    [self renderStateAnimated:YES];
}

- (void)settingChanged:(UISwitch *)sender {
    if (sender.tag == 1) self.compactMode = sender.isOn;
    else if (sender.tag == 2) {
        self.syntaxHighlight = sender.isOn;
        [self updateExecutorEditor];
    }
    else if (sender.tag == 3) self.swipeEnabled = sender.isOn;
    else if (sender.tag == 4) self.showFloatingLogo = sender.isOn;
    else if (sender.tag == 5) self.floatingLogoClickable = sender.isOn;
    else if (sender.tag == 6) self.antiAfk = sender.isOn;
    else if (sender.tag == 7) self.bgKeepAlive = sender.isOn;
    else if (sender.tag == 8) {
        self.starsEnabled = sender.isOn;
        [self.starsView setStarsActive:self.starsEnabled];
    }
    else return;
    [self saveSettings];
    [self renderStateAnimated:YES];
}

- (void)clearDataTapped {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud removeObjectForKey:@"aetheric-menu-scripts"];
    [ud removeObjectForKey:@"aetheric-sync-at-scripts"];
    [ud setBool:NO forKey:@"aetheric-sync-dirty-scripts"];
    [ud removeObjectForKey:@"aetheric-menu-settings"];
    [ud removeObjectForKey:@"aetheric-logo-pos"];
    [self.savedScripts removeAllObjects];
    [self loadSettings];
    [self.starsView setStarsActive:self.starsEnabled];
    [self rebuildHomeList];
    [self rebuildHubGrid];
    [self renderStateAnimated:YES];
    [self cloudPull];
    [self showToast:@"Cleared saved data (cloud scripts kept)"];
}

- (void)useHTMLTapped {
    [ModMenuManager setHTMLMode:YES];
}

- (void)logoutTapped {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *token = [ud stringForKey:@"aetheric-auth-token"];
    if (token.length > 0) {
        NSURL *url = [NSURL URLWithString:@"https://api.aethericed.xyz/auth/logout"];
        if (url) {
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
            req.HTTPMethod = @"POST";
            req.timeoutInterval = 8.0;
            [req setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
            [[[NSURLSession sharedSession] dataTaskWithRequest:req] resume];
        }
    }
    [ud removeObjectForKey:@"aetheric-auth-token"];
    [ud removeObjectForKey:@"aetheric-auth-user-id"];
    [ud removeObjectForKey:@"aetheric-auth-username"];
    [ud removeObjectForKey:@"aetheric-auth-display-name"];
    [ud removeObjectForKey:@"aetheric-auth-avatar"];
    [self refreshAccountLabel];
    self.loaderView.hidden = NO;
    self.loaderView.alpha = 1.0;
    self.appContainer.alpha = 0.0;
    [self presentLoginCard];
    [self showToast:@"Logged out"];
}

- (void)executeSource:(NSString *)source {
    NSString *trimmed = [source stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        [self showToast:@"Script is empty"];
        return;
    }
    if (self.onRunScript) {
        self.onRunScript(source);
    } else {
        [ModMenuManager appendLog:[NSString stringWithFormat:@"System: Queued script (%lu chars)", (unsigned long)trimmed.length]];
        [self showToast:@"Executed"];
    }
}

- (void)runExecutor {
    [self executeSource:self.executorTextView.text];
}

- (void)executeFromClipboardNow {
    NSString *clip = [UIPasteboard generalPasteboard].string ?: @"";
    if ([clip stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        [self showToast:@"Clipboard is empty"];
        return;
    }
    [self executeSource:clip];
}

- (void)clearExecutor {
    self.executorTextView.text = @"";
    [self updateExecutorEditor];
}

- (void)openImportPicker {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePlainText, UTTypeData]];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (text) {
        self.executorTextView.text = text;
        [self updateExecutorEditor];
        [self showToast:[NSString stringWithFormat:@"Imported %@", url.lastPathComponent]];
    } else {
        [self showToast:@"Failed to read file"];
    }
}

- (void)updateExecutorEditor {
    NSString *src = self.executorTextView.text ?: @"";
    NSRange sel = self.executorTextView.selectedRange;
    self.executorTextView.attributedText = highlightLuaSource(src, self.syntaxHighlight, 13.5);
    if (sel.location <= src.length && sel.location + sel.length <= src.length) {
        self.executorTextView.selectedRange = sel;
    }
    NSUInteger lineCount = [[src componentsSeparatedByString:@"\n"] count];
    NSMutableString *nums = [NSMutableString string];
    for (NSUInteger i = 1; i <= MAX(1, lineCount); i++) {
        if (i > 1) [nums appendString:@"\n"];
        [nums appendFormat:@"%lu", (unsigned long)i];
    }
    self.lineNumbersView.text = nums;
}

- (void)textViewDidChange:(UITextView *)textView {
    if (textView == self.executorTextView) {
        [self updateExecutorEditor];
        [self cloudMarkTabsDirty];
    }
}

- (void)copyLogs {
    BOOL isRoblox = self.logsSegment && self.logsSegment.selectedSegmentIndex == 1;
    NSInteger lvIdx = self.logsLevelSegment ? self.logsLevelSegment.selectedSegmentIndex : 0;
    NSMutableArray<NSString *> *targetBuf = isRoblox ? ovrRobloxLogBuffer() : ovrLogFullBuffer();
    NSArray<NSString *> *allLines = nil;
    @synchronized (targetBuf) {
        allLines = [targetBuf copy];
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in allLines) {
        if (lvIdx == 0) {
            [lines addObject:line];
            continue;
        }
        NSString *lower = line.lowercaseString;
        BOOL isErr = [line containsString:@"Error:"] || [line containsString:@"[Error]"] || [lower containsString:@"failed"] || [lower containsString:@"error"];
        BOOL isWarn = !isErr && ([line containsString:@"[Warn]"] || [lower containsString:@"warn"]);
        if (lvIdx == 3 && isErr) [lines addObject:line];
        else if (lvIdx == 2 && isWarn) [lines addObject:line];
        else if (lvIdx == 1 && !isErr && !isWarn) [lines addObject:line];
    }
    [UIPasteboard generalPasteboard].string = [lines componentsJoinedByString:@"\n"];
    [self showToast:@"Logs copied"];
}

- (void)clearLogs {
    BOOL isRoblox = self.logsSegment && self.logsSegment.selectedSegmentIndex == 1;
    NSMutableArray<NSString *> *targetBuf = isRoblox ? ovrRobloxLogBuffer() : ovrLogBuffer();
    @synchronized (targetBuf) {
        [targetBuf removeAllObjects];
    }
    if (!isRoblox) {
        NSMutableArray<NSString *> *fullBuf = ovrLogFullBuffer();
        @synchronized (fullBuf) {
            [fullBuf removeAllObjects];
        }
    }
    [self refreshLogsView];
}

static UIColor *ovrLogColorForLine(NSString *line, BOOL isRoblox) {
    UIColor *badCol = [UIColor colorWithRed:0.96 green:0.38 blue:0.40 alpha:1.0];
    UIColor *warnCol = [UIColor colorWithRed:0.98 green:0.74 blue:0.28 alpha:1.0];
    UIColor *sysCol = [UIColor colorWithRed:0.42 green:0.72 blue:1.00 alpha:1.0];
    UIColor *goodCol = [UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0];
    NSString *lower = line.lowercaseString;
    if (isRoblox) {
        if ([line containsString:@"[Error]"] || [lower containsString:@"error"] || [lower containsString:@"exception"] || [lower containsString:@"failed"]) return badCol;
        if ([line containsString:@"[Warn]"]) return warnCol;
        if ([line containsString:@"[Info]"]) return sysCol;
        return goodCol;
    }
    if ([line containsString:@"Error:"] || [lower containsString:@"failed"] || [lower containsString:@"timed out"] || [lower containsString:@"could not"] || [lower containsString:@"cannot"] || [lower containsString:@"error"]) return badCol;
    if ([lower containsString:@"warn"]) return warnCol;
    if ([lower containsString:@"welcome to aetheric"] || [lower containsString:@"connected"] || [lower containsString:@"ready"] || [lower containsString:@"successfully"] || [lower containsString:@"executed"] || [lower containsString:@"signed in"]) return goodCol;
    return sysCol;
}

- (void)refreshLogsView {
    if (!self.logsTextView) return;
    BOOL isRoblox = self.logsSegment && self.logsSegment.selectedSegmentIndex == 1;
    NSInteger lvIdx = self.logsLevelSegment ? self.logsLevelSegment.selectedSegmentIndex : 0;
    NSMutableArray<NSString *> *targetBuf = isRoblox ? ovrRobloxLogBuffer() : ovrLogBuffer();
    NSArray<NSString *> *allLines = nil;
    @synchronized (targetBuf) {
        allLines = [targetBuf copy];
    }
    self.logCountLabel.text = allLines.count > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)allLines.count] : @"";

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in allLines) {
        if (lvIdx == 0) {
            [lines addObject:line];
            continue;
        }
        NSString *lower = line.lowercaseString;
        BOOL isErr = [line containsString:@"Error:"] || [line containsString:@"[Error]"] || [lower containsString:@"failed"] || [lower containsString:@"error"];
        BOOL isWarn = !isErr && ([line containsString:@"[Warn]"] || [lower containsString:@"warn"]);
        if (lvIdx == 3 && isErr) [lines addObject:line];
        else if (lvIdx == 2 && isWarn) [lines addObject:line];
        else if (lvIdx == 1 && !isErr && !isWarn) [lines addObject:line];
    }

    UIFont *font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    if (lines.count == 0) {
        NSString *emptyMsg = allLines.count > 0 ? @"No matching logs." : (isRoblox ? @"No Roblox logs yet." : @"No logs yet.");
        self.logsTextView.attributedText = [[NSAttributedString alloc] initWithString:emptyMsg attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: ovrDimColor()
        }];
        return;
    }

    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 3.0;
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] init];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = lines[i];
        UIColor *bodyColor = ovrLogColorForLine(line, isRoblox);
        NSRange closeBracket = [line rangeOfString:@"] "];
        if (i > 0) {
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{NSFontAttributeName: font, NSParagraphStyleAttributeName: para}]];
        }
        if ([line hasPrefix:@"["] && closeBracket.location != NSNotFound && closeBracket.location <= 12) {
            NSString *ts = [line substringToIndex:closeBracket.location + 2];
            NSString *body = [line substringFromIndex:closeBracket.location + 2];
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:ts attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: ovrDimColor(), NSParagraphStyleAttributeName: para}]];
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:body attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: bodyColor, NSParagraphStyleAttributeName: para}]];
        } else {
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:line attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: bodyColor, NSParagraphStyleAttributeName: para}]];
        }
    }
    self.logsTextView.attributedText = attr;
    if (self.logsTextView.text.length > 0) {
        [self.logsTextView scrollRangeToVisible:NSMakeRange(self.logsTextView.text.length - 1, 1)];
    }
}

- (void)clearHomeFilter {
    self.homeSearchField.text = @"";
    [self rebuildHomeList];
}

- (void)rebuildHomeList {
    for (UIView *v in self.homeListStack.arrangedSubviews) {
        [self.homeListStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSString *q = [self.homeSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    self.homeFilterBar.hidden = (q.length == 0);
    NSMutableArray *shown = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)self.savedScripts.count; i++) {
        NSDictionary *it = self.savedScripts[i];
        if (q.length == 0 || [[it[@"name"] lowercaseString] containsString:q] || [[it[@"game"] lowercaseString] containsString:q]) {
            [shown addObject:@{@"item": it, @"index": @(i)}];
        }
    }
    if (q.length > 0) {
        self.homeFilterLabel.text = [NSString stringWithFormat:@"%@ · %lu found", q, (unsigned long)shown.count];
    }

    if (shown.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = self.savedScripts.count > 0 ? @"No saved scripts match" : @"No saved scripts yet. Tap + to add one.";
        empty.textColor = ovrDimColor();
        empty.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightRegular];
        empty.textAlignment = NSTextAlignmentCenter;
        [empty.heightAnchor constraintEqualToConstant:48].active = YES;
        [self.homeListStack addArrangedSubview:empty];
        return;
    }

    for (NSDictionary *entry in shown) {
        NSDictionary *it = entry[@"item"];
        NSInteger idx = [entry[@"index"] integerValue];
        UIView *row = [self makeCardWithRadius:12 bg:ovrCardBg()];
        row.clipsToBounds = YES;
        [row.heightAnchor constraintEqualToConstant:62].active = YES;

        NSString *gimg = it[@"gameImg"];
        if ([gimg isKindOfClass:[NSString class]] && gimg.length > 0) {
            UIImageView *bgImg = [[UIImageView alloc] init];
            bgImg.contentMode = UIViewContentModeScaleAspectFill;
            bgImg.alpha = 0.45;
            bgImg.translatesAutoresizingMaskIntoConstraints = NO;
            [row addSubview:bgImg];
            UIView *scrim = [[UIView alloc] init];
            scrim.backgroundColor = [UIColor colorWithWhite:0.02 alpha:0.50];
            scrim.translatesAutoresizingMaskIntoConstraints = NO;
            [row addSubview:scrim];
            [NSLayoutConstraint activateConstraints:@[
                [bgImg.topAnchor constraintEqualToAnchor:row.topAnchor],
                [bgImg.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
                [bgImg.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
                [bgImg.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                [scrim.topAnchor constraintEqualToAnchor:row.topAnchor],
                [scrim.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
                [scrim.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
                [scrim.trailingAnchor constraintEqualToAnchor:row.trailingAnchor]
            ]];
            [self loadImageURL:gimg into:bgImg];
        }

        UIView *icWrap = [[UIView alloc] init];
        icWrap.backgroundColor = ovrTileBg();
        icWrap.layer.cornerRadius = 8;
        icWrap.clipsToBounds = YES;
        icWrap.translatesAutoresizingMaskIntoConstraints = NO;
        [icWrap.widthAnchor constraintEqualToConstant:36].active = YES;
        [icWrap.heightAnchor constraintEqualToConstant:36].active = YES;
        UIImageView *icImg = [[UIImageView alloc] initWithImage:[self sfSymbol:([it[@"universal"] boolValue] ? @"globe" : @"gamecontroller") size:15]];
        icImg.tintColor = ovrDimColor();
        icImg.contentMode = UIViewContentModeScaleAspectFill;
        icImg.translatesAutoresizingMaskIntoConstraints = NO;
        [icWrap addSubview:icImg];
        [NSLayoutConstraint activateConstraints:@[
            [icImg.topAnchor constraintEqualToAnchor:icWrap.topAnchor],
            [icImg.bottomAnchor constraintEqualToAnchor:icWrap.bottomAnchor],
            [icImg.leadingAnchor constraintEqualToAnchor:icWrap.leadingAnchor],
            [icImg.trailingAnchor constraintEqualToAnchor:icWrap.trailingAnchor]
        ]];
        if ([gimg isKindOfClass:[NSString class]] && gimg.length > 0) {
            [self loadImageURL:gimg into:icImg];
        }

        UILabel *nameLbl = [[UILabel alloc] init];
        nameLbl.text = it[@"name"] ?: @"Script";
        nameLbl.textColor = ovrWhiteColor();
        nameLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];

        NSUInteger lineCount = [[(it[@"code"] ?: @"") componentsSeparatedByString:@"\n"] count];
        NSString *gname = [it[@"game"] isKindOfClass:[NSString class]] ? it[@"game"] : @"";
        BOOL isAuto = [it[@"autoExec"] boolValue];
        UILabel *subLbl = [[UILabel alloc] init];
        NSString *baseSub = gname.length > 0
            ? [NSString stringWithFormat:@"%@ · %lu lines", gname, (unsigned long)lineCount]
            : [NSString stringWithFormat:@"%lu lines", (unsigned long)lineCount];
        subLbl.text = isAuto ? [NSString stringWithFormat:@"%@ · Auto-execute", baseSub] : baseSub;
        subLbl.textColor = isAuto ? [UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0] : ovrGrayColor();
        subLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];

        UIStackView *infoStack = [[UIStackView alloc] initWithArrangedSubviews:@[nameLbl, subLbl]];
        infoStack.axis = UILayoutConstraintAxisVertical;
        infoStack.spacing = 2;

        UIButton *autoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        autoBtn.tag = idx;
        autoBtn.layer.cornerRadius = 10;
        autoBtn.layer.borderWidth = 1.0;
        autoBtn.layer.borderColor = (isAuto ? [UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0] : ovrBorderColor()).CGColor;
        autoBtn.backgroundColor = isAuto ? [UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0] : ovrTileBg();
        [autoBtn setTitle:@"Auto" forState:UIControlStateNormal];
        [autoBtn setTitleColor:(isAuto ? [UIColor blackColor] : ovrGrayColor()) forState:UIControlStateNormal];
        autoBtn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
        autoBtn.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
        [autoBtn.heightAnchor constraintEqualToConstant:34].active = YES;
        [autoBtn addTarget:self action:@selector(toggleSavedAutoExec:) forControlEvents:UIControlEventTouchUpInside];

        UIButton *playBtn = [self makeIconBtn:@"play.fill" color:[UIColor whiteColor] bg:ovrTileBg() size:38];
        playBtn.tag = idx;
        [playBtn addTarget:self action:@selector(playSavedScript:) forControlEvents:UIControlEventTouchUpInside];

        UIButton *delBtn = [self makeIconBtn:@"trash" color:ovrGrayColor() bg:ovrTileBg() size:38];
        delBtn.tag = idx;
        [delBtn addTarget:self action:@selector(deleteSavedScript:) forControlEvents:UIControlEventTouchUpInside];

        UIStackView *hStack = [[UIStackView alloc] initWithArrangedSubviews:@[icWrap, infoStack, autoBtn, playBtn, delBtn]];
        hStack.spacing = 10;
        hStack.alignment = UIStackViewAlignmentCenter;
        hStack.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:hStack];
        [NSLayoutConstraint activateConstraints:@[
            [hStack.topAnchor constraintEqualToAnchor:row.topAnchor constant:8],
            [hStack.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-8],
            [hStack.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:12],
            [hStack.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-10]
        ]];
        [self.homeListStack addArrangedSubview:row];
    }
}

- (void)toggleSavedAutoExec:(UIButton *)sender {
    if (sender.tag >= 0 && sender.tag < (NSInteger)self.savedScripts.count) {
        NSMutableDictionary *item = self.savedScripts[sender.tag];
        BOOL next = ![item[@"autoExec"] boolValue];
        item[@"autoExec"] = @(next);
        [self persistSavedScripts];
        [self rebuildHomeList];
        [self showToast:(next ? @"Auto-execute enabled" : @"Auto-execute disabled")];
    }
}

- (void)playSavedScript:(UIButton *)sender {
    if (sender.tag >= 0 && sender.tag < (NSInteger)self.savedScripts.count) {
        [self executeSource:self.savedScripts[sender.tag][@"code"]];
    }
}

- (void)deleteSavedScript:(UIButton *)sender {
    if (sender.tag >= 0 && sender.tag < (NSInteger)self.savedScripts.count) {
        [self.savedScripts removeObjectAtIndex:sender.tag];
        [self persistSavedScripts];
        [self rebuildHomeList];
        [self rebuildHubGrid];
        [self showToast:@"Deleted script"];
    }
}

- (void)openNewScriptSheet {
    self.sheetNameField.text = @"";
    self.sheetCodeView.text = @"";
    self.sheetAutoExecSwitch.on = NO;
    self.sheetModal.hidden = NO;
    self.sheetModal.alpha = 0;
    self.sheetCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self.sheetModal.alpha = 1;
        self.sheetCard.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)closeSheet {
    [self.view endEditing:YES];
    [UIView animateWithDuration:0.2 animations:^{
        self.sheetModal.alpha = 0;
    } completion:^(BOOL finished) {
        self.sheetModal.hidden = YES;
    }];
}

- (void)saveNewScript {
    NSString *name = [self.sheetNameField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *code = self.sheetCodeView.text ?: @"";
    if (name.length == 0) {
        [self showToast:@"Enter a name"];
        return;
    }
    if ([code stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        [self showToast:@"Script is empty"];
        return;
    }
    BOOL autoExec = self.sheetAutoExecSwitch.isOn;
    [self.savedScripts insertObject:[@{@"id": @"", @"name": name, @"code": code, @"autoExec": @(autoExec)} mutableCopy] atIndex:0];
    [self persistSavedScripts];
    [self rebuildHomeList];
    [self rebuildHubGrid];
    [self closeSheet];
    [self showToast:(autoExec ? @"Saved (Auto-execute)" : @"Saved to Home")];
}

- (void)openFilterModal {
    self.filterModal.hidden = NO;
    self.filterModal.alpha = 0;
    self.filterCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self.filterModal.alpha = 1;
        self.filterCard.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)resetFilterModal {
    self.fModeSeg.selectedSegmentIndex = 0;
    self.fSortSeg.selectedSegmentIndex = 0;
    self.fOrderSeg.selectedSegmentIndex = 0;
    self.fVerSwitch.on = NO;
    self.fNoKeySwitch.on = NO;
    self.fUnivSwitch.on = NO;
    self.fNoPatchSwitch.on = NO;
    self.fPlaceField.text = @"";
    self.fOwnerField.text = @"";
}

- (void)applyFilterModal {
    NSArray *modes = @[@"", @"free", @"paid"];
    NSArray *sorts = @[@"", @"createdAt", @"views", @"likeCount"];
    NSArray *orders = @[@"", @"asc"];
    self.filterMode = modes[self.fModeSeg.selectedSegmentIndex];
    self.filterSortBy = sorts[self.fSortSeg.selectedSegmentIndex];
    self.filterOrder = orders[self.fOrderSeg.selectedSegmentIndex];
    self.filterVerified = self.fVerSwitch.on ? @"1" : @"";
    self.filterKey = self.fNoKeySwitch.on ? @"0" : @"";
    self.filterUniversal = self.fUnivSwitch.on ? @"1" : @"";
    self.filterPatched = self.fNoPatchSwitch.on ? @"0" : @"";
    self.filterPlaceId = [self.fPlaceField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.filterOwner = [self.fOwnerField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    [self.view endEditing:YES];
    [UIView animateWithDuration:0.2 animations:^{
        self.filterModal.alpha = 0;
    } completion:^(BOOL finished) {
        self.filterModal.hidden = YES;
    }];
    [self resetHub];
}

- (void)clearHubFilter {
    self.hubSearchField.text = @"";
    [self resetFilterModal];
    [self applyFilterModal];
}

- (void)hubSearchChanged {
    [self.hubSearchTimer invalidate];
    self.hubSearchTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 target:self selector:@selector(resetHub) userInfo:nil repeats:NO];
}

- (void)resetHub {
    [self.hubScripts removeAllObjects];
    self.hubNextPage = 1;
    self.hubError = nil;
    self.hubLoading = NO;
    [self loadHubPage];
}

- (void)loadImageURL:(NSString *)urlStr into:(UIImageView *)iv {
    if (!urlStr.length || !iv) return;
    UIImage *cached = [ovrHubImgCache() objectForKey:urlStr];
    if (cached) {
        iv.image = cached;
        return;
    }
    NSURL *u = [NSURL URLWithString:urlStr];
    if (!u) return;
    __weak UIImageView *weakImg = iv;
    [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (!data || error) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        [ovrHubImgCache() setObject:img forKey:urlStr];
        dispatch_async(dispatch_get_main_queue(), ^{
            weakImg.image = img;
        });
    }] resume];
}

- (void)hubSourceChanged:(UISegmentedControl *)sender {
    self.hubSource = sender.selectedSegmentIndex;
    self.filterBtn.hidden = (self.hubSource == 1);
    [self resetHub];
}

- (void)loadHubPage {
    if (self.hubLoading || self.hubNextPage <= 0) return;
    self.hubLoading = YES;
    self.hubError = nil;
    NSInteger reqId = ++self.hubReqId;
    NSInteger srcMode = self.hubSource;
    [self rebuildHubGrid];

    NSString *q = [self.hubSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableURLRequest *req = nil;
    if (srcMode == 1) {
        BOOL useSearch = q.length > 0;
        NSURLComponents *comps = [NSURLComponents componentsWithString:(useSearch ? @"https://api.rscripts.net/v1/search" : @"https://api.rscripts.net/v1/scripts")];
        NSMutableArray<NSURLQueryItem *> *qi = [NSMutableArray arrayWithObjects:
            [NSURLQueryItem queryItemWithName:@"page" value:[NSString stringWithFormat:@"%ld", (long)self.hubNextPage]],
            [NSURLQueryItem queryItemWithName:@"limit" value:@"20"],
            nil];
        if (useSearch) {
            [qi addObject:[NSURLQueryItem queryItemWithName:@"q" value:q]];
        }
        comps.queryItems = qi;
        req = [NSMutableURLRequest requestWithURL:comps.URL];
        [req setValue:@"Bearer rsc_live_tsIrClCKmwXKIaN4nKfhA7wrr49mUY8p" forHTTPHeaderField:@"Authorization"];
    } else {
        BOOL useSearch = q.length > 0 && self.filterOwner.length == 0 && self.filterPlaceId.length == 0;
        NSURLComponents *comps = [NSURLComponents componentsWithString:(useSearch ? @"https://scriptblox.com/api/script/search" : @"https://scriptblox.com/api/script/fetch")];
        NSMutableArray<NSURLQueryItem *> *qi = [NSMutableArray arrayWithObjects:
            [NSURLQueryItem queryItemWithName:@"max" value:@"20"],
            [NSURLQueryItem queryItemWithName:@"page" value:[NSString stringWithFormat:@"%ld", (long)self.hubNextPage]],
            nil];
        if (useSearch) [qi addObject:[NSURLQueryItem queryItemWithName:@"q" value:q]];
        if (self.filterMode.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"mode" value:self.filterMode]];
        if (self.filterSortBy.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"sortBy" value:self.filterSortBy]];
        if (self.filterOrder.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"order" value:self.filterOrder]];
        if (self.filterVerified.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"verified" value:self.filterVerified]];
        if (self.filterKey.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"key" value:self.filterKey]];
        if (self.filterUniversal.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"universal" value:self.filterUniversal]];
        if (self.filterPatched.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"patched" value:self.filterPatched]];
        if (self.filterOwner.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"owner" value:self.filterOwner]];
        if (self.filterPlaceId.length > 0) [qi addObject:[NSURLQueryItem queryItemWithName:@"placeId" value:self.filterPlaceId]];
        comps.queryItems = qi;
        req = [NSMutableURLRequest requestWithURL:comps.URL];
    }

    __weak ModMenuViewController *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        (void)response;
        dispatch_async(dispatch_get_main_queue(), ^{
            ModMenuViewController *strongSelf = weakSelf;
            if (!strongSelf || reqId != strongSelf.hubReqId) return;
            strongSelf.hubLoading = NO;
            if (error || !data) {
                strongSelf.hubError = error.localizedDescription ?: @"Network error";
                [strongSelf rebuildHubGrid];
                return;
            }
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![json isKindOfClass:[NSDictionary class]]) {
                strongSelf.hubError = @"Invalid response";
                [strongSelf rebuildHubGrid];
                return;
            }

            if (srcMode == 1) {
                id dataObj = json[@"data"];
                NSArray *raw = nil;
                NSDictionary *pg = nil;
                NSDictionary *meta = [json[@"meta"] isKindOfClass:[NSDictionary class]] ? json[@"meta"] : nil;
                if ([dataObj isKindOfClass:[NSDictionary class]]) {
                    raw = [((NSDictionary *)dataObj)[@"scripts"] isKindOfClass:[NSArray class]] ? ((NSDictionary *)dataObj)[@"scripts"] : nil;
                    NSDictionary *metaPg = (meta && [meta[@"pagination"] isKindOfClass:[NSDictionary class]]) ? meta[@"pagination"] : nil;
                    pg = (metaPg && [metaPg[@"scripts"] isKindOfClass:[NSDictionary class]]) ? metaPg[@"scripts"] : meta;
                } else if ([dataObj isKindOfClass:[NSArray class]]) {
                    raw = (NSArray *)dataObj;
                    pg = meta;
                }
                if (!raw) {
                    strongSelf.hubError = @"Invalid response";
                    [strongSelf rebuildHubGrid];
                    return;
                }
                BOOL hasMore = (pg && [pg[@"hasNextPage"] isKindOfClass:[NSNumber class]]) ? [pg[@"hasNextPage"] boolValue] : NO;
                strongSelf.hubNextPage = hasMore ? (strongSelf.hubNextPage + 1) : 0;

                for (id item in raw) {
                    if (![item isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *x = (NSDictionary *)item;
                    NSDictionary *game = [x[@"game"] isKindOfClass:[NSDictionary class]] ? x[@"game"] : nil;
                    NSDictionary *creator = [x[@"creator"] isKindOfClass:[NSDictionary class]] ? x[@"creator"] : nil;
                    NSString *gimg = (game && [game[@"thumbnailUrl"] isKindOfClass:[NSString class]]) ? game[@"thumbnailUrl"] : @"";
                    if (!gimg.length && [x[@"imageUrl"] isKindOfClass:[NSString class]]) gimg = x[@"imageUrl"];
                    NSString *rawId = [x[@"id"] isKindOfClass:[NSString class]] ? x[@"id"] : @"";
                    NSString *gname = (game && [game[@"title"] isKindOfClass:[NSString class]]) ? game[@"title"] : @"Universal";
                    BOOL isUniv = (game == nil || [gname rangeOfString:@"Universal" options:NSCaseInsensitiveSearch].location != NSNotFound);
                    BOOL isVer = (creator && [creator[@"isVerified"] isKindOfClass:[NSNumber class]]) ? [creator[@"isVerified"] boolValue] : NO;
                    BOOL isKey = [x[@"isKeySystem"] isKindOfClass:[NSNumber class]] && [x[@"isKeySystem"] boolValue];
                    BOOL isPatched = [x[@"isPatched"] isKindOfClass:[NSNumber class]] && [x[@"isPatched"] boolValue];
                    NSString *dt = [x[@"lastUpdatedAt"] isKindOfClass:[NSString class]] ? x[@"lastUpdatedAt"] : ([x[@"createdAt"] isKindOfClass:[NSString class]] ? x[@"createdAt"] : @"");
                    NSString *rawUrl = [x[@"rawScript"] isKindOfClass:[NSString class]] ? x[@"rawScript"] : @"";
                    NSString *codeStr = [x[@"script"] isKindOfClass:[NSString class]] ? x[@"script"] : @"";
                    [strongSelf.hubScripts addObject:@{
                        @"id": rawId.length ? [@"rs_" stringByAppendingString:rawId] : @"",
                        @"name": [x[@"title"] isKindOfClass:[NSString class]] ? x[@"title"] : @"Untitled",
                        @"game": gname,
                        @"gameImg": gimg,
                        @"views": [x[@"views"] isKindOfClass:[NSNumber class]] ? x[@"views"] : @0,
                        @"verified": @(isVer),
                        @"key": @(isKey),
                        @"universal": @(isUniv),
                        @"patched": @(isPatched),
                        @"date": dt,
                        @"code": codeStr,
                        @"rawUrl": rawUrl
                    }];
                }
                [strongSelf rebuildHubGrid];
                return;
            }

            NSDictionary *res = [json[@"result"] isKindOfClass:[NSDictionary class]] ? json[@"result"] : nil;
            if (!res) {
                strongSelf.hubError = @"Invalid response";
                [strongSelf rebuildHubGrid];
                return;
            }
            NSInteger totalPages = [res[@"totalPages"] isKindOfClass:[NSNumber class]] ? [res[@"totalPages"] integerValue] : 1;
            strongSelf.hubNextPage = (strongSelf.hubNextPage < totalPages) ? (strongSelf.hubNextPage + 1) : 0;

            NSArray *raw = res[@"scripts"];
            if ([raw isKindOfClass:[NSArray class]]) {
                for (id item in raw) {
                    if (![item isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *x = (NSDictionary *)item;
                    NSDictionary *game = [x[@"game"] isKindOfClass:[NSDictionary class]] ? x[@"game"] : nil;
                    NSString *gimg = (game && [game[@"imageUrl"] isKindOfClass:[NSString class]]) ? game[@"imageUrl"] : @"";
                    if ([gimg hasPrefix:@"/"]) gimg = [@"https://scriptblox.com" stringByAppendingString:gimg];
                    BOOL isUniv = [x[@"isUniversal"] isKindOfClass:[NSNumber class]] && [x[@"isUniversal"] boolValue];
                    NSString *gname = (game && [game[@"name"] isKindOfClass:[NSString class]]) ? game[@"name"] : (isUniv ? @"All games" : @"Unknown game");
                    [strongSelf.hubScripts addObject:@{
                        @"id": [x[@"_id"] isKindOfClass:[NSString class]] ? x[@"_id"] : @"",
                        @"name": [x[@"title"] isKindOfClass:[NSString class]] ? x[@"title"] : @"Untitled",
                        @"game": gname,
                        @"gameImg": gimg,
                        @"views": [x[@"views"] isKindOfClass:[NSNumber class]] ? x[@"views"] : @0,
                        @"verified": @([x[@"verified"] isKindOfClass:[NSNumber class]] && [x[@"verified"] boolValue]),
                        @"key": @([x[@"key"] isKindOfClass:[NSNumber class]] && [x[@"key"] boolValue]),
                        @"universal": @(isUniv),
                        @"patched": @([x[@"isPatched"] isKindOfClass:[NSNumber class]] && [x[@"isPatched"] boolValue]),
                        @"date": [x[@"updatedAt"] isKindOfClass:[NSString class]] ? x[@"updatedAt"] : ([x[@"createdAt"] isKindOfClass:[NSString class]] ? x[@"createdAt"] : @""),
                        @"code": [x[@"script"] isKindOfClass:[NSString class]] ? x[@"script"] : @"",
                        @"rawUrl": @""
                    }];
                }
            }
            [strongSelf rebuildHubGrid];
        });
    }] resume];
}

- (void)updateHubFilterBar {
    NSInteger nf = 0;
    if (self.filterMode.length) nf++;
    if (self.filterSortBy.length) nf++;
    if (self.filterOrder.length) nf++;
    if (self.filterVerified.length) nf++;
    if (self.filterKey.length) nf++;
    if (self.filterUniversal.length) nf++;
    if (self.filterPatched.length) nf++;
    if (self.filterOwner.length) nf++;
    if (self.filterPlaceId.length) nf++;

    self.filterBadgeLabel.hidden = (nf == 0);
    self.filterBadgeLabel.text = [NSString stringWithFormat:@"%ld", (long)nf];

    NSString *q = [self.hubSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL show = (q.length > 0 || nf > 0);
    self.hubFilterBar.hidden = !show;
    if (!show) return;

    NSMutableArray *parts = [NSMutableArray array];
    if (q.length > 0) [parts addObject:q];
    if (nf > 0) [parts addObject:[NSString stringWithFormat:@"%ld filter(s)", (long)nf]];
    [parts addObject:[NSString stringWithFormat:@"%lu results", (unsigned long)self.hubScripts.count]];
    self.hubFilterLabel.text = [parts componentsJoinedByString:@" · "];
}

- (BOOL)isScriptSaved:(NSString *)scriptId {
    if (!scriptId.length) return NO;
    for (NSDictionary *s in self.savedScripts) {
        if ([s[@"id"] isEqualToString:scriptId]) return YES;
    }
    return NO;
}

- (CGFloat)hubAvailableWidth {
    CGFloat main = self.mainArea.bounds.size.width;
    if (main <= 0) main = self.view.bounds.size.width - self.sidebarWidthConstraint.constant;
    return MIN(main - 24.0, 760.0);
}

- (NSInteger)hubColumnCount {
    CGFloat w = [self hubAvailableWidth];
    return MAX(1, MIN(4, (NSInteger)floor((w + 10.0) / (168.0 + 10.0))));
}

- (void)rebuildHubGrid {
    [self updateHubFilterBar];
    for (UIView *v in self.hubGridStack.arrangedSubviews) {
        [self.hubGridStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSInteger cols = [self hubColumnCount];
    self.lastHubCols = cols;
    for (NSInteger i = 0; i < (NSInteger)self.hubScripts.count; i += cols) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 10;
        for (NSInteger j = 0; j < cols; j++) {
            if (i + j < (NSInteger)self.hubScripts.count) {
                [row addArrangedSubview:[self buildHubCard:self.hubScripts[i + j] index:(i + j)]];
            } else {
                [row addArrangedSubview:[[UIView alloc] init]];
            }
        }
        [self.hubGridStack addArrangedSubview:row];
    }

    if (self.hubLoading) {
        UILabel *l = [[UILabel alloc] init];
        l.text = @"Loading...";
        l.textColor = ovrGrayColor();
        l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        l.textAlignment = NSTextAlignmentCenter;
        [l.heightAnchor constraintEqualToConstant:36].active = YES;
        [self.hubGridStack addArrangedSubview:l];
    } else if (self.hubError) {
        UIButton *retry = [UIButton buttonWithType:UIButtonTypeSystem];
        [retry setTitle:[NSString stringWithFormat:@"%@ · Retry", self.hubError] forState:UIControlStateNormal];
        [retry setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
        retry.backgroundColor = ovrTileBg();
        retry.layer.cornerRadius = 10;
        [retry.heightAnchor constraintEqualToConstant:38].active = YES;
        [retry addTarget:self action:@selector(loadHubPage) forControlEvents:UIControlEventTouchUpInside];
        [self.hubGridStack addArrangedSubview:retry];
    } else if (self.hubNextPage > 0 && self.hubScripts.count > 0) {
        UIButton *more = [UIButton buttonWithType:UIButtonTypeSystem];
        [more setTitle:@"Load more" forState:UIControlStateNormal];
        [more setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
        more.backgroundColor = ovrTileBg();
        more.layer.cornerRadius = 10;
        more.layer.borderWidth = 1.0;
        more.layer.borderColor = ovrBorderColor().CGColor;
        [more.heightAnchor constraintEqualToConstant:38].active = YES;
        [more addTarget:self action:@selector(loadHubPage) forControlEvents:UIControlEventTouchUpInside];
        [self.hubGridStack addArrangedSubview:more];
    } else if (self.hubScripts.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = @"No scripts found.";
        empty.textColor = ovrDimColor();
        empty.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        empty.textAlignment = NSTextAlignmentCenter;
        [empty.heightAnchor constraintEqualToConstant:40].active = YES;
        [self.hubGridStack addArrangedSubview:empty];
    }
}

- (UIView *)makeBadgeLabel:(NSString *)text icon:(NSString *)sfName bg:(UIColor *)bg fg:(UIColor *)fg {
    UIView *pill = [[UIView alloc] init];
    pill.backgroundColor = bg;
    pill.layer.cornerRadius = 6;
    pill.clipsToBounds = YES;
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    [pill.heightAnchor constraintEqualToConstant:16].active = YES;

    UIImageView *iv = [[UIImageView alloc] initWithImage:[self sfSymbol:sfName size:9]];
    iv.tintColor = fg;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = fg;
    l.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium];
    l.translatesAutoresizingMaskIntoConstraints = NO;

    [pill addSubview:iv];
    [pill addSubview:l];
    [NSLayoutConstraint activateConstraints:@[
        [iv.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:6],
        [iv.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [iv.widthAnchor constraintEqualToConstant:11],
        [iv.heightAnchor constraintEqualToConstant:11],
        [l.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:3],
        [l.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-6],
        [l.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor]
    ]];
    return pill;
}

- (UIView *)buildHubCard:(NSDictionary *)it index:(NSInteger)idx {
    UIView *card = [self makeCardWithRadius:14 bg:ovrCardBg()];
    card.clipsToBounds = YES;
    [card.heightAnchor constraintGreaterThanOrEqualToConstant:92].active = YES;

    NSString *gimg = it[@"gameImg"];
    if ([gimg isKindOfClass:[NSString class]] && gimg.length > 0) {
        UIImageView *bgImg = [[UIImageView alloc] init];
        bgImg.contentMode = UIViewContentModeScaleAspectFill;
        bgImg.alpha = 0.55;
        bgImg.translatesAutoresizingMaskIntoConstraints = NO;
        [bgImg setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisVertical];
        [bgImg setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisHorizontal];
        [bgImg setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisVertical];
        [bgImg setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
        [card addSubview:bgImg];
        UIView *scrim = [[UIView alloc] init];
        scrim.backgroundColor = [UIColor colorWithWhite:0.02 alpha:0.45];
        scrim.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:scrim];
        [NSLayoutConstraint activateConstraints:@[
            [bgImg.topAnchor constraintEqualToAnchor:card.topAnchor],
            [bgImg.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
            [bgImg.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
            [bgImg.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
            [scrim.topAnchor constraintEqualToAnchor:card.topAnchor],
            [scrim.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
            [scrim.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
            [scrim.trailingAnchor constraintEqualToAnchor:card.trailingAnchor]
        ]];
        [self loadImageURL:gimg into:bgImg];
    }

    UIView *icWrap = [[UIView alloc] init];
    icWrap.backgroundColor = ovrTileBg();
    icWrap.layer.cornerRadius = 8;
    icWrap.clipsToBounds = YES;
    icWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [icWrap.widthAnchor constraintEqualToConstant:26].active = YES;
    [icWrap.heightAnchor constraintEqualToConstant:26].active = YES;
    UIImageView *icImg = [[UIImageView alloc] initWithImage:[self sfSymbol:([it[@"universal"] boolValue] ? @"globe" : @"gamecontroller") size:12]];
    icImg.tintColor = ovrDimColor();
    icImg.contentMode = UIViewContentModeScaleAspectFill;
    icImg.translatesAutoresizingMaskIntoConstraints = NO;
    [icWrap addSubview:icImg];
    [NSLayoutConstraint activateConstraints:@[
        [icImg.topAnchor constraintEqualToAnchor:icWrap.topAnchor],
        [icImg.bottomAnchor constraintEqualToAnchor:icWrap.bottomAnchor],
        [icImg.leadingAnchor constraintEqualToAnchor:icWrap.leadingAnchor],
        [icImg.trailingAnchor constraintEqualToAnchor:icWrap.trailingAnchor]
    ]];
    if ([gimg isKindOfClass:[NSString class]] && gimg.length > 0) {
        [self loadImageURL:gimg into:icImg];
    }

    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.text = it[@"name"] ?: @"Untitled";
    titleLbl.textColor = ovrWhiteColor();
    titleLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    titleLbl.numberOfLines = 1;

    UILabel *gameLbl = [[UILabel alloc] init];
    gameLbl.text = it[@"game"] ?: @"";
    gameLbl.textColor = ovrGrayColor();
    gameLbl.font = [UIFont systemFontOfSize:10 weight:UIFontWeightRegular];

    UIStackView *headText = [[UIStackView alloc] initWithArrangedSubviews:@[titleLbl, gameLbl]];
    headText.axis = UILayoutConstraintAxisVertical;
    headText.spacing = 1;

    UIStackView *topRow = [[UIStackView alloc] initWithArrangedSubviews:@[icWrap, headText]];
    topRow.spacing = 8;
    topRow.alignment = UIStackViewAlignmentTop;
    topRow.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:topRow];

    NSMutableArray *badges = [NSMutableArray array];
    if ([it[@"patched"] boolValue]) [badges addObject:[self makeBadgeLabel:@"Patched" icon:@"exclamationmark.triangle" bg:[UIColor colorWithRed:0.96 green:0.38 blue:0.40 alpha:0.20] fg:[UIColor colorWithRed:0.96 green:0.38 blue:0.40 alpha:1.0]]];
    if ([it[@"verified"] boolValue]) [badges addObject:[self makeBadgeLabel:@"Verified" icon:@"checkmark.seal" bg:[UIColor colorWithRed:0.20 green:0.78 blue:0.45 alpha:0.20] fg:[UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0]]];
    if ([it[@"key"] boolValue]) [badges addObject:[self makeBadgeLabel:@"Key" icon:@"key" bg:[UIColor colorWithRed:0.98 green:0.74 blue:0.28 alpha:0.18] fg:[UIColor colorWithRed:0.98 green:0.74 blue:0.28 alpha:1.0]]];
    else [badges addObject:[self makeBadgeLabel:@"No key" icon:@"lock.open" bg:ovrTileBg() fg:ovrGrayColor()]];
    if ([it[@"universal"] boolValue]) [badges addObject:[self makeBadgeLabel:@"Universal" icon:@"globe" bg:ovrTileBg() fg:ovrWhiteColor()]];

    NSInteger cols = MAX(1, [self hubColumnCount]);
    CGFloat cardW = ([self hubAvailableWidth] - 10.0 * (cols - 1)) / cols;
    NSInteger maxBadges = cardW >= 260.0 ? 4 : (cardW >= 200.0 ? 3 : 2);
    if ((NSInteger)badges.count > maxBadges) [badges removeObjectsInRange:NSMakeRange(maxBadges, badges.count - maxBadges)];

    UIView *badgeSpacer = [[UIView alloc] init];
    [badgeSpacer setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
    [badges addObject:badgeSpacer];

    UIStackView *badgeRow = [[UIStackView alloc] initWithArrangedSubviews:badges];
    badgeRow.spacing = 4;
    badgeRow.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:badgeRow];

    NSString *ago = ovrTimeAgo(it[@"date"]);
    NSString *viewsStr = ovrFormatViews([it[@"views"] integerValue]);
    UIImageView *eyeIv = [[UIImageView alloc] initWithImage:[self sfSymbol:@"eye" size:9]];
    eyeIv.tintColor = ovrDimColor();
    eyeIv.contentMode = UIViewContentModeScaleAspectFit;
    [eyeIv.widthAnchor constraintEqualToConstant:11].active = YES;
    UILabel *viewsLbl = [[UILabel alloc] init];
    viewsLbl.text = viewsStr;
    viewsLbl.textColor = ovrDimColor();
    viewsLbl.font = [UIFont systemFontOfSize:10 weight:UIFontWeightRegular];

    NSMutableArray *metaItems = [NSMutableArray arrayWithObjects:eyeIv, viewsLbl, nil];
    if (ago.length > 0) {
        UIImageView *clkIv = [[UIImageView alloc] initWithImage:[self sfSymbol:@"clock" size:9]];
        clkIv.tintColor = ovrDimColor();
        clkIv.contentMode = UIViewContentModeScaleAspectFit;
        [clkIv.widthAnchor constraintEqualToConstant:11].active = YES;
        UILabel *agoLbl = [[UILabel alloc] init];
        agoLbl.text = ago;
        agoLbl.textColor = ovrDimColor();
        agoLbl.font = [UIFont systemFontOfSize:10 weight:UIFontWeightRegular];
        [metaItems addObject:clkIv];
        [metaItems addObject:agoLbl];
    }
    UIView *metaSpacer = [[UIView alloc] init];
    [metaSpacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [metaItems addObject:metaSpacer];

    UIStackView *metaRow = [[UIStackView alloc] initWithArrangedSubviews:metaItems];
    metaRow.spacing = 4;
    metaRow.alignment = UIStackViewAlignmentCenter;
    metaRow.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:metaRow];

    UIButton *runBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    runBtn.tag = idx;
    runBtn.backgroundColor = [UIColor whiteColor];
    runBtn.tintColor = [UIColor blackColor];
    runBtn.layer.cornerRadius = 8;
    [runBtn setImage:[self sfSymbol:@"play.fill" size:10] forState:UIControlStateNormal];
    [runBtn setTitle:@" Execute" forState:UIControlStateNormal];
    [runBtn setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    runBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    [runBtn addTarget:self action:@selector(runHubScript:) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:runBtn];

    BOOL have = [self isScriptSaved:it[@"id"]];
    UIButton *saveBtn = [self makeIconBtn:(have ? @"checkmark" : @"bookmark") color:(have ? ovrGrayColor() : [UIColor whiteColor]) bg:ovrTileBg() size:26];
    saveBtn.tag = idx;
    saveBtn.enabled = !have;
    [saveBtn addTarget:self action:@selector(saveHubScript:) forControlEvents:UIControlEventTouchUpInside];

    UIButton *viewBtn = [self makeIconBtn:@"chevron.left.forwardslash.chevron.right" color:ovrGrayColor() bg:ovrTileBg() size:26];
    viewBtn.tag = idx;
    [viewBtn addTarget:self action:@selector(openHubViewer:) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[runBtn, saveBtn, viewBtn]];
    actions.spacing = 4;
    actions.alignment = UIStackViewAlignmentCenter;
    actions.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:actions];

    NSLayoutConstraint *actionsTight = [actions.topAnchor constraintEqualToAnchor:metaRow.bottomAnchor constant:4];
    actionsTight.priority = 900;

    [NSLayoutConstraint activateConstraints:@[
        [topRow.topAnchor constraintEqualToAnchor:card.topAnchor constant:8],
        [topRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:8],
        [topRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-8],
        [badgeRow.topAnchor constraintEqualToAnchor:topRow.bottomAnchor constant:4],
        [badgeRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:8],
        [badgeRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-8],
        [metaRow.topAnchor constraintEqualToAnchor:badgeRow.bottomAnchor constant:3],
        [metaRow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:8],
        [metaRow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-8],
        [actions.topAnchor constraintGreaterThanOrEqualToAnchor:metaRow.bottomAnchor constant:4],
        actionsTight,
        [actions.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:8],
        [actions.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-8],
        [actions.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-8],
        [runBtn.heightAnchor constraintEqualToConstant:26]
    ]];
    return card;
}

- (void)resolveHubScriptCode:(NSDictionary *)it completion:(void (^)(NSString * _Nullable code))completion {
    NSString *existing = [it[@"code"] isKindOfClass:[NSString class]] ? it[@"code"] : @"";
    if (existing.length > 0) {
        completion(existing);
        return;
    }
    NSString *rawUrl = [it[@"rawUrl"] isKindOfClass:[NSString class]] ? it[@"rawUrl"] : @"";
    NSURL *u = rawUrl.length > 0 ? [NSURL URLWithString:rawUrl] : nil;
    if (!u) {
        [self showToast:@"Script source unavailable"];
        completion(nil);
        return;
    }
    __weak ModMenuViewController *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        (void)response;
        NSString *fetched = (!error && data.length > 0) ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            ModMenuViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!fetched.length) {
                [strongSelf showToast:@"Failed to fetch script"];
                completion(nil);
                return;
            }
            NSInteger idx = [strongSelf.hubScripts indexOfObject:it];
            if (idx != NSNotFound) {
                NSMutableDictionary *updated = [it mutableCopy];
                updated[@"code"] = fetched;
                strongSelf.hubScripts[idx] = [updated copy];
                if (strongSelf.viewingScript == it) {
                    strongSelf.viewingScript = strongSelf.hubScripts[idx];
                }
            }
            completion(fetched);
        });
    }] resume];
}

- (void)openHubViewer:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.hubScripts.count) return;
    NSDictionary *it = self.hubScripts[sender.tag];
    self.viewingScript = it;
    self.viewerBannerImg.image = nil;
    NSString *gimg = it[@"gameImg"];
    if ([gimg isKindOfClass:[NSString class]] && gimg.length > 0) {
        [self loadImageURL:gimg into:self.viewerBannerImg];
    }
    self.viewerTitleLabel.text = it[@"name"] ?: @"Script";
    self.viewerSubLabel.text = it[@"game"] ?: @"";
    NSString *code = [it[@"code"] isKindOfClass:[NSString class]] ? it[@"code"] : @"";
    if (code.length > 0) {
        self.viewerCodeView.attributedText = highlightLuaSource(code, self.syntaxHighlight, 12.5);
    } else {
        self.viewerCodeView.attributedText = highlightLuaSource(@"-- Loading script...", NO, 12.5);
        __weak ModMenuViewController *weakSelf = self;
        [self resolveHubScriptCode:it completion:^(NSString * _Nullable resolved) {
            ModMenuViewController *strongSelf = weakSelf;
            if (!strongSelf || !resolved.length) return;
            if ([strongSelf.viewingScript[@"id"] isEqualToString:it[@"id"]]) {
                strongSelf.viewerCodeView.attributedText = highlightLuaSource(resolved, strongSelf.syntaxHighlight, 12.5);
            }
        }];
    }
    BOOL have = [self isScriptSaved:it[@"id"]];
    [self.viewerSaveBtn setTitle:(have ? @"Saved" : @"Save") forState:UIControlStateNormal];
    self.viewerSaveBtn.enabled = !have;

    self.viewerModal.hidden = NO;
    self.viewerModal.alpha = 0;
    self.viewerCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self.viewerModal.alpha = 1;
        self.viewerCard.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)closeViewer {
    [UIView animateWithDuration:0.2 animations:^{
        self.viewerModal.alpha = 0;
    } completion:^(BOOL finished) {
        self.viewerModal.hidden = YES;
    }];
}

- (void)runViewerScript {
    NSDictionary *it = self.viewingScript;
    if (!it) return;
    __weak ModMenuViewController *weakSelf = self;
    [self resolveHubScriptCode:it completion:^(NSString * _Nullable code) {
        if (code.length > 0) [weakSelf executeSource:code];
    }];
}

- (void)saveViewerScript {
    NSDictionary *it = self.viewingScript;
    if (!it || [self isScriptSaved:it[@"id"]]) return;
    __weak ModMenuViewController *weakSelf = self;
    [self resolveHubScriptCode:it completion:^(NSString * _Nullable code) {
        ModMenuViewController *strongSelf = weakSelf;
        if (!strongSelf || !code.length || [strongSelf isScriptSaved:it[@"id"]]) return;
        NSMutableDictionary *copy = [it mutableCopy];
        copy[@"code"] = code;
        [strongSelf.savedScripts insertObject:copy atIndex:0];
        [strongSelf persistSavedScripts];
        [strongSelf rebuildHomeList];
        [strongSelf rebuildHubGrid];
        [strongSelf.viewerSaveBtn setTitle:@"Saved" forState:UIControlStateNormal];
        strongSelf.viewerSaveBtn.enabled = NO;
        [strongSelf showToast:@"Saved to Home"];
    }];
}

- (void)runHubScript:(UIButton *)sender {
    if (sender.tag >= 0 && sender.tag < (NSInteger)self.hubScripts.count) {
        NSDictionary *it = self.hubScripts[sender.tag];
        __weak ModMenuViewController *weakSelf = self;
        [self resolveHubScriptCode:it completion:^(NSString * _Nullable code) {
            if (code.length > 0) [weakSelf executeSource:code];
        }];
    }
}

- (void)saveHubScript:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)self.hubScripts.count) return;
    NSDictionary *it = self.hubScripts[sender.tag];
    if ([self isScriptSaved:it[@"id"]]) return;
    __weak ModMenuViewController *weakSelf = self;
    [self resolveHubScriptCode:it completion:^(NSString * _Nullable code) {
        ModMenuViewController *strongSelf = weakSelf;
        if (!strongSelf || !code.length || [strongSelf isScriptSaved:it[@"id"]]) return;
        NSMutableDictionary *copy = [it mutableCopy];
        copy[@"code"] = code;
        [strongSelf.savedScripts insertObject:copy atIndex:0];
        [strongSelf persistSavedScripts];
        [strongSelf rebuildHomeList];
        [strongSelf rebuildHubGrid];
        [strongSelf showToast:@"Saved to Home"];
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

static BOOL _savedAutoexecRan = NO;

- (void)runSavedAutoexecIfNeeded {
    if (_savedAutoexecRan) return;
    _savedAutoexecRan = YES;
    for (NSDictionary *it in self.savedScripts) {
        if ([it[@"autoExec"] boolValue]) {
            NSString *code = it[@"code"];
            if (code.length > 0) {
                [self executeSource:code];
            }
        }
    }
}

@end

@implementation ModMenuManager

static ModMenuWindow *_overlayWindow = nil;
static ModMenuViewController *_menuVC = nil;
static void (^_onRunHandler)(NSString *) = nil;

+ (void)setOnRunScript:(void (^)(NSString *))handler {
    _onRunHandler = [handler copy];
    [AethericWebMenu setRunHandler:_onRunHandler];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_menuVC) _menuVC.onRunScript = _onRunHandler;
    });
}

+ (void)showToast:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        [AethericWebMenu toast:message];
        [_menuVC showToast:message];
    });
}

+ (void)appendLog:(NSString *)message {
    [self appendLog:message fullDetail:nil];
}

+ (void)appendLog:(NSString *)message fullDetail:(nullable NSString *)fullDetail {
    if (!message.length) return;
    if ([message isEqualToString:@"System: Left game session"]) {
        _savedAutoexecRan = NO;
    } else if ([message isEqualToString:@"Connected to Roblox VM"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (_menuVC) [_menuVC runSavedAutoexecIfNeeded];
        });
    }
    NSString *ts = ovrTimestampString();
    NSString *line = [NSString stringWithFormat:@"[%@] %@", ts, message];
    NSString *fullLine = (fullDetail.length > 0)
        ? [NSString stringWithFormat:@"[%@] %@ | %@", ts, message, fullDetail]
        : line;
    NSMutableArray<NSString *> *buf = ovrLogBuffer();
    @synchronized (buf) {
        [buf addObject:line];
        if (buf.count > 400) [buf removeObjectAtIndex:0];
    }
    NSMutableArray<NSString *> *fullBuf = ovrLogFullBuffer();
    @synchronized (fullBuf) {
        [fullBuf addObject:fullLine];
        if (fullBuf.count > 400) [fullBuf removeObjectAtIndex:0];
    }
    [AethericCrashReporter recordLog:fullLine];
    dispatch_async(dispatch_get_main_queue(), ^{
        [AethericWebMenu log:message];
        if (_menuVC) [_menuVC refreshLogsView];
    });
}

+ (void)appendRobloxLog:(NSString *)message {
    if (!message.length) return;
    NSString *line = [NSString stringWithFormat:@"[%@] %@", ovrTimestampString(), message];
    NSMutableArray<NSString *> *buf = ovrRobloxLogBuffer();
    @synchronized (buf) {
        [buf addObject:line];
        if (buf.count > 400) [buf removeObjectAtIndex:0];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [AethericWebMenu robloxLog:message];
        if (_menuVC) [_menuVC refreshLogsView];
    });
}

+ (BOOL)htmlMode {
    return YES;
}

+ (void)setHTMLMode:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"aetheric-html-ui"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [AethericWebMenu unload];
        if (_overlayWindow) {
            _overlayWindow.hidden = YES;
            _overlayWindow.rootViewController = nil;
            _overlayWindow = nil;
            _menuVC = nil;
        }
        [self ensureOverlayWindow];
        if (on) [AethericWebMenu show];
    });
}

+ (UIWindowScene *)activeWindowScene {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (s.activationState == UISceneActivationStateForegroundActive && [s isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)s;
        }
    }
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)s;
        }
    }
    return nil;
}

+ (void)setup {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self ensureOverlayWindow];
    });
}

+ (void)ensureOverlayWindow {
    if (_overlayWindow != nil || [AethericWebMenu active]) return;
    if ([self htmlMode]) {
        [AethericWebMenu setupWithRunHandler:_onRunHandler];
        NSArray<NSString *> *old = nil;
        NSMutableArray<NSString *> *lb = ovrLogBuffer();
        @synchronized (lb) { old = [lb copy]; }
        for (NSString *l in old) {
            NSRange r = [l rangeOfString:@"] "];
            [AethericWebMenu log:(l.length > 0 && [l hasPrefix:@"["] && r.location != NSNotFound) ? [l substringFromIndex:r.location + 2] : l];
        }
        return;
    }
    @try {
        UIWindowScene *scene = [self activeWindowScene];
        if (scene) {
            _overlayWindow = [[ModMenuWindow alloc] initWithWindowScene:scene];
            _overlayWindow.frame = scene.coordinateSpace.bounds;
        } else {
            _overlayWindow = [[ModMenuWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        }

        _menuVC = [[ModMenuViewController alloc] init];
        _menuVC.onRunScript = _onRunHandler;
        _overlayWindow.rootViewController = _menuVC;
        _overlayWindow.windowLevel = UIWindowLevelAlert + 100;
        _overlayWindow.backgroundColor = [UIColor clearColor];
        _overlayWindow.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [_overlayWindow makeKeyAndVisible];
    } @catch (NSException *ex) {
        NSString *log = [NSString stringWithFormat:@"setup exception: %@ | %@\n%@\n", ex.name, ex.reason, ex.callStackSymbols];
        NSLog(@"[Aetheric] %@", log);
        [[AethericVirtualFS shared] writeText:log atRelativePath:@"workspace/crash.log" error:nil];
    }
}

+ (void)showMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self ensureOverlayWindow];
        if ([AethericWebMenu active]) [AethericWebMenu show];
        [_menuVC showMenuAnimated];
    });
}

+ (void)hideMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [AethericWebMenu hide];
        [_menuVC hideToLogo];
    });
}

+ (void)toggleMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([AethericWebMenu active]) {
            [AethericWebMenu toggle];
            return;
        }
        if (_menuVC.exited || _menuVC.menuHidden) [_menuVC reopenFromLogo];
        else [_menuVC hideToLogo];
    });
}

+ (void)unloadMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [AethericWebMenu unload];
        if (_overlayWindow) {
            _overlayWindow.hidden = YES;
            _overlayWindow.rootViewController = nil;
            _overlayWindow = nil;
            _menuVC = nil;
        }
    });
}

@end
