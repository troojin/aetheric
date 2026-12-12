#import "ui/MenuView.h"
#import "fs/VirtualFS.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static UIColor *ovrSidebarBg(void) { return [UIColor colorWithRed:0.059 green:0.059 blue:0.067 alpha:0.94]; }
static UIColor *ovrPanelBg(void) { return [UIColor colorWithRed:0.039 green:0.039 blue:0.047 alpha:0.96]; }
static UIColor *ovrBorderColor(void) { return [UIColor colorWithRed:0.145 green:0.145 blue:0.165 alpha:1.0]; }
static UIColor *ovrWhiteColor(void) { return [UIColor colorWithRed:0.935 green:0.935 blue:0.950 alpha:1.0]; }
static UIColor *ovrGrayColor(void) { return [UIColor colorWithRed:0.52 green:0.52 blue:0.56 alpha:1.0]; }
static UIColor *ovrHoverColor(void) { return [UIColor colorWithRed:0.11 green:0.11 blue:0.13 alpha:1.0]; }
static UIColor *ovrPurpleColor(void) { return [UIColor colorWithRed:0.659 green:0.333 blue:0.969 alpha:1.0]; }

static NSMutableArray<NSString *> *ovrLogBuffer(void) {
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

static NSAttributedString *highlightLuaSource(NSString *src, BOOL enabled, CGFloat fontSize) {
    UIFont *font = [UIFont monospacedSystemFontOfSize:fontSize weight:UIFontWeightRegular];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 3.0;
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:(src ?: @"") attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: ovrWhiteColor(),
        NSParagraphStyleAttributeName: para
    }];
    if (!enabled || src.length == 0) {
        return attr;
    }

    NSString *pattern = @"(--\\[=*\\[.*?\\]=*\\]|--[^\\n]*)|(\"(?:\\\\.|[^\"\\\\\\n])*\"?)|('(?:\\\\.|[^'\\\\\\n])*'?)|(\\b(?:0[xX][0-9a-fA-F]+|\\d+\\.?\\d*(?:[eE][+-]?\\d+)?)\\b)|(\\b(?:and|break|do|else|elseif|end|for|function|goto|if|in|local|not|or|repeat|return|then|until|while|continue)\\b)|(\\b(?:true|false|nil)\\b)|(\\b(?:print|warn|error|assert|pcall|xpcall|select|type|typeof|tostring|tonumber|pairs|ipairs|next|unpack|require|setmetatable|getmetatable|rawget|rawset|string|table|math|os|coroutine|utf8|debug|game|workspace|script|wait|task|spawn|delay|tick|time|Instance|Vector2|Vector3|CFrame|Color3|UDim2|Enum|_G|self)\\b)|([A-Za-z_][A-Za-z0-9_]*(?=\\s*\\())|(==|~=|<=|>=|\\.\\.\\.|\\.\\.|[=+\\-*/%^#<>:;.,])";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionDotMatchesLineSeparators error:nil];

    UIColor *commentCol = [UIColor colorWithRed:0.38 green:0.38 blue:0.43 alpha:1.0];
    UIColor *strCol = [UIColor colorWithRed:0.45 green:0.85 blue:0.55 alpha:1.0];
    UIColor *numCol = [UIColor colorWithRed:0.98 green:0.62 blue:0.32 alpha:1.0];
    UIColor *kwCol = ovrPurpleColor();
    UIColor *litCol = [UIColor colorWithRed:0.78 green:0.55 blue:0.99 alpha:1.0];
    UIColor *builtinCol = [UIColor colorWithRed:0.40 green:0.75 blue:0.98 alpha:1.0];
    UIColor *fnCol = [UIColor colorWithRed:0.98 green:0.84 blue:0.45 alpha:1.0];
    UIColor *opCol = [UIColor colorWithRed:0.62 green:0.65 blue:0.74 alpha:1.0];

    [re enumerateMatchesInString:src options:0 range:NSMakeRange(0, src.length) usingBlock:^(NSTextCheckingResult *res, NSMatchingFlags flags, BOOL *stop) {
        if ([res rangeAtIndex:1].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:commentCol range:[res rangeAtIndex:1]];
        } else if ([res rangeAtIndex:2].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:strCol range:[res rangeAtIndex:2]];
        } else if ([res rangeAtIndex:3].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:strCol range:[res rangeAtIndex:3]];
        } else if ([res rangeAtIndex:4].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:numCol range:[res rangeAtIndex:4]];
        } else if ([res rangeAtIndex:5].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:kwCol range:[res rangeAtIndex:5]];
        } else if ([res rangeAtIndex:6].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:litCol range:[res rangeAtIndex:6]];
        } else if ([res rangeAtIndex:7].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:builtinCol range:[res rangeAtIndex:7]];
        } else if ([res rangeAtIndex:8].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:fnCol range:[res rangeAtIndex:8]];
        } else if ([res rangeAtIndex:9].location != NSNotFound) {
            [attr addAttribute:NSForegroundColorAttributeName value:opCol range:[res rangeAtIndex:9]];
        }
    }];
    return attr;
}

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

@interface ModMenuViewController : UIViewController <UITextFieldDelegate, UITextViewDelegate, UIScrollViewDelegate, UIDocumentPickerDelegate>

@property (nonatomic, copy, nullable) void (^onRunScript)(NSString *source);

@property (nonatomic, strong) UIVisualEffectView *backdropBlur;
@property (nonatomic, strong) UIView *loaderView;
@property (nonatomic, strong) UIView *loaderCard;
@property (nonatomic, strong) UIView *loaderBarFill;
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
@property (nonatomic, strong) UILabel *brandLabel;
@property (nonatomic, strong) NSArray<UIButton *> *navButtons;
@property (nonatomic, strong) NSArray<UIView *> *pages;
@property (nonatomic, assign) NSInteger activePageIndex;

@property (nonatomic, strong) UIView *toastView;
@property (nonatomic, strong) UILabel *toastLabel;

@property (nonatomic, assign) BOOL compactMode;
@property (nonatomic, assign) BOOL syntaxHighlight;
@property (nonatomic, assign) BOOL swipeEnabled;
@property (nonatomic, assign) BOOL showFloatingLogo;
@property (nonatomic, assign) BOOL sidebarOnLeft;
@property (nonatomic, assign) BOOL floatingLogoClickable;
@property (nonatomic, assign) BOOL menuHidden;
@property (nonatomic, assign) BOOL exited;
@property (nonatomic, assign) BOOL executeFromClipboardMode;
@property (nonatomic, assign) BOOL antiAfk;
@property (nonatomic, assign) BOOL bgKeepAlive;

@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *savedScripts;
@property (nonatomic, strong) UITextField *homeSearchField;
@property (nonatomic, strong) UIView *homeFilterBar;
@property (nonatomic, strong) UILabel *homeFilterLabel;
@property (nonatomic, strong) UIStackView *homeListStack;

@property (nonatomic, strong) NSMutableArray<NSDictionary *> *hubScripts;
@property (nonatomic, strong) NSMutableSet<NSString *> *hubFilters;
@property (nonatomic, assign) NSInteger hubNextPage;
@property (nonatomic, assign) BOOL hubLoading;
@property (nonatomic, copy, nullable) NSString *hubError;
@property (nonatomic, strong) NSTimer *hubSearchTimer;
@property (nonatomic, strong) UITextField *hubSearchField;
@property (nonatomic, strong) UIView *hubFilterBar;
@property (nonatomic, strong) UILabel *hubFilterLabel;
@property (nonatomic, strong) UIStackView *hubChipsStack;
@property (nonatomic, strong) UIStackView *hubGridStack;

@property (nonatomic, strong) UITextView *executorTextView;
@property (nonatomic, strong) UITextView *lineNumbersView;
@property (nonatomic, strong) UILabel *executorStatLabel;
@property (nonatomic, strong) UIButton *executorRunBtn;
@property (nonatomic, strong) UIButton *executorModeBtn;
@property (nonatomic, strong) UIView *executorDropdown;
@property (nonatomic, strong) UIButton *dropEditorBtn;
@property (nonatomic, strong) UIButton *dropClipBtn;

@property (nonatomic, strong) UISwitch *compactSwitch;
@property (nonatomic, strong) UISwitch *hlSwitch;
@property (nonatomic, strong) UISwitch *swipeSwitch;
@property (nonatomic, strong) UISwitch *logoSwitch;
@property (nonatomic, strong) UISwitch *logoClickSwitch;
@property (nonatomic, strong) UISwitch *antiAfkSwitch;
@property (nonatomic, strong) UISwitch *bgKeepAliveSwitch;
@property (nonatomic, strong) UISegmentedControl *sideControl;

@property (nonatomic, strong) UIView *sheetModal;
@property (nonatomic, strong) UIView *sheetCard;
@property (nonatomic, strong) UITextField *sheetNameField;
@property (nonatomic, strong) UITextView *sheetCodeView;

@property (nonatomic, strong) UIView *viewerModal;
@property (nonatomic, strong) UIView *viewerCard;
@property (nonatomic, strong) UILabel *viewerTitleLabel;
@property (nonatomic, strong) UITextView *viewerCodeView;
@property (nonatomic, strong) UIButton *viewerSaveBtn;
@property (nonatomic, strong) NSDictionary *viewingScript;

@property (nonatomic, strong) UITextView *logsTextView;
@property (nonatomic, strong) UISegmentedControl *logsSegment;

- (void)showMenuAnimated;
- (void)hideToLogo;
- (void)showToast:(NSString *)message;
- (void)refreshLogsView;

@end

@implementation ModMenuViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    @try {
        [self loadSettings];
        [self loadSavedScripts];
        self.hubScripts = [NSMutableArray array];
        self.hubFilters = [NSMutableSet set];
        self.hubNextPage = 1;

        [self setupAppContainer];
        [self setupSidebar];
        [self setupPages];
        [self setupModals];
        [self setupFloatingLogo];
        [self setupToast];
        [self setupGestures];
        [self setupLoader];

        [self selectPage:2 animated:NO];
        [self renderStateAnimated:NO];
        [self rebuildHomeList];
        [self rebuildHubChips];
        [self rebuildHubGrid];
        [self refreshLogsView];
        [self updateExecutorEditor];
        [self loadHubPage];
    } @catch (NSException *ex) {
        NSString *log = [NSString stringWithFormat:@"viewDidLoad exception: %@ | %@\n%@\n", ex.name, ex.reason, ex.callStackSymbols];
        NSLog(@"[Aetheric] %@", log);
        [[AethericVirtualFS shared] writeText:log atRelativePath:@"workspace/crash.log" error:nil];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self renderStateAnimated:NO];
}

- (void)loadSettings {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSDictionary *dict = [ud dictionaryForKey:@"aetheric-menu-settings"];
    self.compactMode = dict[@"compact"] ? [dict[@"compact"] boolValue] : NO;
    self.syntaxHighlight = dict[@"hl"] ? [dict[@"hl"] boolValue] : YES;
    self.swipeEnabled = dict[@"swipe"] ? [dict[@"swipe"] boolValue] : YES;
    self.showFloatingLogo = dict[@"logo"] ? [dict[@"logo"] boolValue] : YES;
    self.sidebarOnLeft = dict[@"left"] ? [dict[@"left"] boolValue] : NO;
    self.floatingLogoClickable = dict[@"logoClick"] ? [dict[@"logoClick"] boolValue] : YES;
    self.executeFromClipboardMode = dict[@"clipMode"] ? [dict[@"clipMode"] boolValue] : NO;
    self.antiAfk = dict[@"antiAfk"] ? [dict[@"antiAfk"] boolValue] : YES;
    self.bgKeepAlive = dict[@"bgKeepAlive"] ? [dict[@"bgKeepAlive"] boolValue] : YES;
    self.menuHidden = NO;
    self.exited = NO;
}

- (void)saveSettings {
    [[NSUserDefaults standardUserDefaults] setObject:@{
        @"compact": @(self.compactMode),
        @"hl": @(self.syntaxHighlight),
        @"swipe": @(self.swipeEnabled),
        @"logo": @(self.showFloatingLogo),
        @"left": @(self.sidebarOnLeft),
        @"logoClick": @(self.floatingLogoClickable),
        @"clipMode": @(self.executeFromClipboardMode),
        @"antiAfk": @(self.antiAfk),
        @"bgKeepAlive": @(self.bgKeepAlive)
    } forKey:@"aetheric-menu-settings"];
}

- (void)loadSavedScripts {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:@"aetheric-menu-scripts"];
    self.savedScripts = [NSMutableArray array];
    if (arr) {
        for (NSDictionary *d in arr) {
            [self.savedScripts addObject:[d mutableCopy]];
        }
    }
}

- (void)persistSavedScripts {
    [[NSUserDefaults standardUserDefaults] setObject:self.savedScripts forKey:@"aetheric-menu-scripts"];
}

- (UIImage *)sfSymbol:(NSString *)name size:(CGFloat)size {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightRegular];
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
    tf.tintColor = ovrPurpleColor();
    tf.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular];
    tf.attributedPlaceholder = [[NSAttributedString alloc] initWithString:placeholder attributes:@{
        NSForegroundColorAttributeName: ovrGrayColor(),
        NSFontAttributeName: [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular]
    }];
    tf.layer.cornerRadius = 10;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = ovrBorderColor().CGColor;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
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
    bar.backgroundColor = ovrPanelBg();
    bar.layer.cornerRadius = 8;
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
    [clr setTitleColor:ovrPurpleColor() forState:UIControlStateNormal];
    clr.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    clr.translatesAutoresizingMaskIntoConstraints = NO;
    [clr addTarget:self action:clearAction forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:clr];

    [bar addSubview:lbl];
    [bar addSubview:clr];
    [NSLayoutConstraint activateConstraints:@[
        [lbl.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:10],
        [lbl.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [clr.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-10],
        [clr.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [lbl.trailingAnchor constraintLessThanOrEqualToAnchor:clr.leadingAnchor constant:-8]
    ]];
    return bar;
}

- (void)constrainCard:(UIView *)box inPage:(UIView *)page maxW:(CGFloat)maxW maxH:(CGFloat)maxH {
    NSLayoutConstraint *wPref = [box.widthAnchor constraintEqualToAnchor:page.widthAnchor];
    wPref.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *hPref = [box.heightAnchor constraintEqualToAnchor:page.heightAnchor];
    hPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [box.centerXAnchor constraintEqualToAnchor:page.centerXAnchor],
        [box.centerYAnchor constraintEqualToAnchor:page.centerYAnchor],
        [box.widthAnchor constraintLessThanOrEqualToConstant:maxW],
        [box.heightAnchor constraintLessThanOrEqualToConstant:maxH],
        [box.widthAnchor constraintLessThanOrEqualToAnchor:page.widthAnchor],
        [box.heightAnchor constraintLessThanOrEqualToAnchor:page.heightAnchor],
        wPref,
        hPref
    ]];
}

- (void)setupAppContainer {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
    blurView.translatesAutoresizingMaskIntoConstraints = NO;
    blurView.alpha = 0;
    [self.view addSubview:blurView];
    [NSLayoutConstraint activateConstraints:@[
        [blurView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [blurView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [blurView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [blurView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    UITapGestureRecognizer *blurTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideSidebar)];
    blurTap.cancelsTouchesInView = NO;
    [blurView addGestureRecognizer:blurTap];
    self.backdropBlur = blurView;

    UIView *app = [[UIView alloc] init];
    app.translatesAutoresizingMaskIntoConstraints = NO;
    app.alpha = 0;
    [self.view addSubview:app];
    [NSLayoutConstraint activateConstraints:@[
        [app.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [app.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [app.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [app.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    self.appContainer = app;

    UIView *main = [[UIView alloc] init];
    main.translatesAutoresizingMaskIntoConstraints = NO;
    [app addSubview:main];
    self.mainLeadingConstraint = [main.leadingAnchor constraintEqualToAnchor:app.leadingAnchor];
    self.mainTrailingConstraint = [main.trailingAnchor constraintEqualToAnchor:app.trailingAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [main.topAnchor constraintEqualToAnchor:app.topAnchor],
        [main.bottomAnchor constraintEqualToAnchor:app.bottomAnchor],
        self.mainLeadingConstraint,
        self.mainTrailingConstraint
    ]];
    self.mainArea = main;

    UITapGestureRecognizer *tapEmpty = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMainTap:)];
    tapEmpty.cancelsTouchesInView = NO;
    [main addGestureRecognizer:tapEmpty];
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
        [nav.topAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.topAnchor constant:12],
        [nav.bottomAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [nav.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:8],
        [nav.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-8]
    ]];

    UIView *brandRow = [[UIView alloc] init];
    [brandRow.heightAnchor constraintEqualToConstant:34].active = YES;
    UIView *brandDot = [[UIView alloc] init];
    brandDot.backgroundColor = ovrPurpleColor();
    brandDot.layer.cornerRadius = 4;
    brandDot.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *brandLbl = [[UILabel alloc] init];
    brandLbl.text = @"Aetheric";
    brandLbl.textColor = ovrWhiteColor();
    brandLbl.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightBold];
    brandLbl.translatesAutoresizingMaskIntoConstraints = NO;
    [brandRow addSubview:brandDot];
    [brandRow addSubview:brandLbl];
    [NSLayoutConstraint activateConstraints:@[
        [brandDot.leadingAnchor constraintEqualToAnchor:brandRow.leadingAnchor constant:12],
        [brandDot.centerYAnchor constraintEqualToAnchor:brandRow.centerYAnchor],
        [brandDot.widthAnchor constraintEqualToConstant:8],
        [brandDot.heightAnchor constraintEqualToConstant:8],
        [brandLbl.leadingAnchor constraintEqualToAnchor:brandDot.trailingAnchor constant:10],
        [brandLbl.centerYAnchor constraintEqualToAnchor:brandRow.centerYAnchor],
        [brandLbl.trailingAnchor constraintLessThanOrEqualToAnchor:brandRow.trailingAnchor constant:-8]
    ]];
    self.brandLabel = brandLbl;
    [nav addArrangedSubview:brandRow];

    NSArray *items = @[
        @[@"Home", @"house"],
        @[@"Hub", @"cloud"],
        @[@"Executor", @"terminal"],
        @[@"Logs", @"text.alignleft"],
        @[@"Settings", @"gearshape"]
    ];
    NSMutableArray *btns = [NSMutableArray array];
    for (NSInteger i = 0; i < items.count; i++) {
        UIButton *b = [self makeNavButton:items[i][0] icon:items[i][1] tag:i];
        [b addTarget:self action:@selector(navTapped:) forControlEvents:UIControlEventTouchUpInside];
        [nav addArrangedSubview:b];
        [btns addObject:b];
    }
    self.navButtons = btns;

    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
    [nav addArrangedSubview:spacer];

    UIView *sep = [[UIView alloc] init];
    sep.backgroundColor = ovrBorderColor();
    [sep.heightAnchor constraintEqualToConstant:1].active = YES;
    [nav addArrangedSubview:sep];

    UIButton *backBtn = [self makeNavButton:@"Back" icon:@"arrow.left" tag:99];
    [backBtn addTarget:self action:@selector(hideToLogo) forControlEvents:UIControlEventTouchUpInside];
    [nav addArrangedSubview:backBtn];
}

- (UIButton *)makeNavButton:(NSString *)title icon:(NSString *)sfName tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = tag;
    b.layer.cornerRadius = 10;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    b.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    b.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, -10);
    [b setImage:[self sfSymbol:sfName size:17] forState:UIControlStateNormal];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular];
    b.tintColor = ovrGrayColor();
    [b setTitleColor:ovrGrayColor() forState:UIControlStateNormal];
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    [self attachPressAnimation:b];
    return b;
}

- (void)setupPages {
    UIView *pHome = [self buildHomePage];
    UIView *pHub = [self buildHubPage];
    UIView *pExec = [self buildExecutorPage];
    UIView *pLogs = [self buildLogsPage];
    UIView *pSet = [self buildSettingsPage];
    self.pages = @[pHome, pHub, pExec, pLogs, pSet];

    for (UIView *p in self.pages) {
        p.translatesAutoresizingMaskIntoConstraints = NO;
        p.hidden = YES;
        p.alpha = 0;
        [self.mainArea addSubview:p];
        [NSLayoutConstraint activateConstraints:@[
            [p.topAnchor constraintEqualToAnchor:self.mainArea.safeAreaLayoutGuide.topAnchor constant:12],
            [p.bottomAnchor constraintEqualToAnchor:self.mainArea.safeAreaLayoutGuide.bottomAnchor constant:-12],
            [p.leadingAnchor constraintEqualToAnchor:self.mainArea.safeAreaLayoutGuide.leadingAnchor constant:12],
            [p.trailingAnchor constraintEqualToAnchor:self.mainArea.safeAreaLayoutGuide.trailingAnchor constant:-12]
        ]];
    }
}

- (UIView *)buildHomePage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrSidebarBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:460 maxH:460];

    UITextField *search = [self makeSearchField:@"Search scripts" bg:ovrPanelBg()];
    [search addTarget:self action:@selector(rebuildHomeList) forControlEvents:UIControlEventEditingChanged];
    self.homeSearchField = search;

    UIButton *addBtn = [self makeIconBtn:@"plus" color:[UIColor whiteColor] bg:ovrPurpleColor() size:44];
    addBtn.layer.borderColor = ovrPurpleColor().CGColor;
    [addBtn addTarget:self action:@selector(openNewScriptSheet) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[search, addBtn]];
    top.spacing = 8;
    top.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *fLbl = nil;
    UIView *fBar = [self makeFilterBarWithLabel:&fLbl action:@selector(clearHomeFilter)];
    self.homeFilterBar = fBar;
    self.homeFilterLabel = fLbl;

    UIStackView *headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[top, fBar]];
    headerStack.axis = UILayoutConstraintAxisVertical;
    headerStack.spacing = 8;
    headerStack.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:headerStack];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:scroll];

    UIStackView *list = [[UIStackView alloc] init];
    list.axis = UILayoutConstraintAxisVertical;
    list.spacing = 0;
    list.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:list];
    self.homeListStack = list;

    [NSLayoutConstraint activateConstraints:@[
        [headerStack.topAnchor constraintEqualToAnchor:box.topAnchor constant:16],
        [headerStack.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [headerStack.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [scroll.topAnchor constraintEqualToAnchor:headerStack.bottomAnchor constant:10],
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

    NSLayoutConstraint *wPref = [wrap.widthAnchor constraintEqualToAnchor:page.widthAnchor];
    wPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [wrap.centerXAnchor constraintEqualToAnchor:page.centerXAnchor],
        [wrap.topAnchor constraintEqualToAnchor:page.topAnchor],
        [wrap.bottomAnchor constraintEqualToAnchor:page.bottomAnchor],
        [wrap.widthAnchor constraintLessThanOrEqualToConstant:640],
        [wrap.widthAnchor constraintLessThanOrEqualToAnchor:page.widthAnchor],
        wPref
    ]];

    UITextField *search = [self makeSearchField:@"Search the hub" bg:ovrSidebarBg()];
    [search addTarget:self action:@selector(hubSearchChanged) forControlEvents:UIControlEventEditingChanged];
    self.hubSearchField = search;
    [wrap addSubview:search];

    UILabel *hfLbl = nil;
    UIView *hfBar = [self makeFilterBarWithLabel:&hfLbl action:@selector(clearHubFilter)];
    self.hubFilterBar = hfBar;
    self.hubFilterLabel = hfLbl;

    UIScrollView *chipsScroll = [[UIScrollView alloc] init];
    chipsScroll.showsHorizontalScrollIndicator = NO;
    chipsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [chipsScroll.heightAnchor constraintEqualToConstant:38].active = YES;

    UIStackView *chips = [[UIStackView alloc] init];
    chips.axis = UILayoutConstraintAxisHorizontal;
    chips.spacing = 8;
    chips.translatesAutoresizingMaskIntoConstraints = NO;
    [chipsScroll addSubview:chips];
    self.hubChipsStack = chips;

    UIStackView *hubHeader = [[UIStackView alloc] initWithArrangedSubviews:@[hfBar, chipsScroll]];
    hubHeader.axis = UILayoutConstraintAxisVertical;
    hubHeader.spacing = 8;
    hubHeader.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:hubHeader];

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
        [search.topAnchor constraintEqualToAnchor:wrap.topAnchor],
        [search.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [search.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [hubHeader.topAnchor constraintEqualToAnchor:search.bottomAnchor constant:8],
        [hubHeader.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
        [hubHeader.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor],
        [chips.topAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.topAnchor],
        [chips.bottomAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.bottomAnchor],
        [chips.leadingAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.leadingAnchor],
        [chips.trailingAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.trailingAnchor],
        [chips.heightAnchor constraintEqualToAnchor:chipsScroll.frameLayoutGuide.heightAnchor],
        [gridScroll.topAnchor constraintEqualToAnchor:hubHeader.bottomAnchor constant:8],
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
    UIView *box = [self makeCardWithRadius:16 bg:ovrSidebarBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:500 maxH:480];

    UIButton *execBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    execBtn.backgroundColor = ovrPurpleColor();
    execBtn.tintColor = [UIColor whiteColor];
    execBtn.layer.cornerRadius = 10;
    [execBtn setImage:[self sfSymbol:@"play.fill" size:13] forState:UIControlStateNormal];
    [execBtn setTitle:(self.executeFromClipboardMode ? @" Execute Clip" : @" Execute") forState:UIControlStateNormal];
    [execBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    execBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    execBtn.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    [execBtn.heightAnchor constraintEqualToConstant:42].active = YES;
    [execBtn addTarget:self action:@selector(runExecutor) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:execBtn];
    self.executorRunBtn = execBtn;

    UIButton *modeBtn = [self makeIconBtn:@"chevron.down" color:[UIColor whiteColor] bg:ovrHoverColor() size:42];
    [modeBtn addTarget:self action:@selector(toggleExecutorDropdown) forControlEvents:UIControlEventTouchUpInside];
    self.executorModeBtn = modeBtn;

    UIView *grow = [[UIView alloc] init];
    [grow setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *clipExecBtn = [self makeIconBtn:@"doc.on.clipboard.fill" color:ovrPurpleColor() bg:ovrHoverColor() size:42];
    [clipExecBtn addTarget:self action:@selector(executeFromClipboardNow) forControlEvents:UIControlEventTouchUpInside];
    UIButton *pasteBtn = [self makeIconBtn:@"doc.on.clipboard" color:ovrGrayColor() bg:ovrHoverColor() size:42];
    [pasteBtn addTarget:self action:@selector(pasteExecutor) forControlEvents:UIControlEventTouchUpInside];
    UIButton *copyBtn = [self makeIconBtn:@"doc.on.doc" color:ovrGrayColor() bg:ovrHoverColor() size:42];
    [copyBtn addTarget:self action:@selector(copyExecutor) forControlEvents:UIControlEventTouchUpInside];
    UIButton *saveBtn = [self makeIconBtn:@"bookmark" color:ovrGrayColor() bg:ovrHoverColor() size:42];
    [saveBtn addTarget:self action:@selector(saveExecutorToHome) forControlEvents:UIControlEventTouchUpInside];
    UIButton *importBtn = [self makeIconBtn:@"square.and.arrow.down" color:ovrGrayColor() bg:ovrHoverColor() size:42];
    [importBtn addTarget:self action:@selector(openImportPicker) forControlEvents:UIControlEventTouchUpInside];
    UIButton *clearBtn = [self makeIconBtn:@"trash" color:ovrGrayColor() bg:ovrHoverColor() size:42];
    [clearBtn addTarget:self action:@selector(clearExecutor) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *toolbar = [[UIStackView alloc] initWithArrangedSubviews:@[execBtn, modeBtn, grow, clipExecBtn, pasteBtn, copyBtn, importBtn, saveBtn, clearBtn]];
    toolbar.spacing = 6;
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:toolbar];

    UIView *editorBox = [self makeCardWithRadius:10 bg:ovrPanelBg()];
    editorBox.clipsToBounds = YES;
    [box addSubview:editorBox];

    UITextView *gutter = [[UITextView alloc] init];
    gutter.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.02];
    gutter.textColor = [UIColor colorWithRed:0.35 green:0.35 blue:0.40 alpha:1.0];
    gutter.editable = NO;
    gutter.selectable = NO;
    gutter.scrollEnabled = NO;
    gutter.textAlignment = NSTextAlignmentRight;
    gutter.textContainerInset = UIEdgeInsetsMake(10, 4, 10, 6);
    gutter.translatesAutoresizingMaskIntoConstraints = NO;
    self.lineNumbersView = gutter;
    [editorBox addSubview:gutter];

    UIView *gutterSep = [[UIView alloc] init];
    gutterSep.backgroundColor = ovrBorderColor();
    gutterSep.translatesAutoresizingMaskIntoConstraints = NO;
    [editorBox addSubview:gutterSep];

    UITextView *tv = [[UITextView alloc] init];
    tv.backgroundColor = [UIColor clearColor];
    tv.textColor = ovrWhiteColor();
    tv.tintColor = ovrPurpleColor();
    tv.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 10);
    tv.autocorrectionType = UITextAutocorrectionTypeNo;
    tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tv.smartQuotesType = UITextSmartQuotesTypeNo;
    tv.smartDashesType = UITextSmartDashesTypeNo;
    tv.delegate = self;
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.attributedText = highlightLuaSource(@"-- Paste your Lua here\nprint(\"Hello world\")", self.syntaxHighlight, 13.5);
    self.executorTextView = tv;
    [editorBox addSubview:tv];

    UILabel *stat = [[UILabel alloc] init];
    stat.textColor = ovrGrayColor();
    stat.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    stat.translatesAutoresizingMaskIntoConstraints = NO;
    self.executorStatLabel = stat;
    [box addSubview:stat];

    UIView *drop = [self makeCardWithRadius:10 bg:ovrSidebarBg()];
    drop.hidden = YES;
    drop.alpha = 0;
    [box addSubview:drop];
    self.executorDropdown = drop;

    UIButton *opt1 = [self makeDropdownOption:@"Execute Editor" icon:@"doc.text" tag:0];
    UIButton *opt2 = [self makeDropdownOption:@"Execute from Clipboard" icon:@"doc.on.clipboard" tag:1];
    self.dropEditorBtn = opt1;
    self.dropClipBtn = opt2;

    UIStackView *dropStack = [[UIStackView alloc] initWithArrangedSubviews:@[opt1, opt2]];
    dropStack.axis = UILayoutConstraintAxisVertical;
    dropStack.spacing = 4;
    dropStack.translatesAutoresizingMaskIntoConstraints = NO;
    [drop addSubview:dropStack];

    [NSLayoutConstraint activateConstraints:@[
        [toolbar.topAnchor constraintEqualToAnchor:box.topAnchor constant:14],
        [toolbar.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [toolbar.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [editorBox.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor constant:10],
        [editorBox.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [editorBox.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [gutter.topAnchor constraintEqualToAnchor:editorBox.topAnchor],
        [gutter.bottomAnchor constraintEqualToAnchor:editorBox.bottomAnchor],
        [gutter.leadingAnchor constraintEqualToAnchor:editorBox.leadingAnchor],
        [gutter.widthAnchor constraintEqualToConstant:36],
        [gutterSep.topAnchor constraintEqualToAnchor:editorBox.topAnchor],
        [gutterSep.bottomAnchor constraintEqualToAnchor:editorBox.bottomAnchor],
        [gutterSep.leadingAnchor constraintEqualToAnchor:gutter.trailingAnchor],
        [gutterSep.widthAnchor constraintEqualToConstant:1],
        [tv.topAnchor constraintEqualToAnchor:editorBox.topAnchor],
        [tv.bottomAnchor constraintEqualToAnchor:editorBox.bottomAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:gutterSep.trailingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:editorBox.trailingAnchor],
        [stat.topAnchor constraintEqualToAnchor:editorBox.bottomAnchor constant:6],
        [stat.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [stat.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-12],
        [drop.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor constant:6],
        [drop.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [drop.widthAnchor constraintEqualToConstant:210],
        [dropStack.topAnchor constraintEqualToAnchor:drop.topAnchor constant:6],
        [dropStack.bottomAnchor constraintEqualToAnchor:drop.bottomAnchor constant:-6],
        [dropStack.leadingAnchor constraintEqualToAnchor:drop.leadingAnchor constant:6],
        [dropStack.trailingAnchor constraintEqualToAnchor:drop.trailingAnchor constant:-6]
    ]];

    [self refreshDropdownSelection];
    return page;
}

- (UIButton *)makeDropdownOption:(NSString *)title icon:(NSString *)sfName tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.tag = tag;
    b.layer.cornerRadius = 8;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    b.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
    b.titleEdgeInsets = UIEdgeInsetsMake(0, 8, 0, -8);
    [b setImage:[self sfSymbol:sfName size:14] forState:UIControlStateNormal];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    [b.heightAnchor constraintEqualToConstant:36].active = YES;
    [b addTarget:self action:@selector(dropdownOptionTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:b];
    return b;
}

- (void)openImportPicker {
    NSArray<UTType *> *types = @[UTTypeItem];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) {
        return;
    }
    BOOL access = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (access) {
        [url stopAccessingSecurityScopedResource];
    }
    if (!data) {
        [self showToast:@"Could not read file"];
        return;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) {
        text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    }
    if (text) {
        self.executorTextView.attributedText = highlightLuaSource(text, self.syntaxHighlight, 13.5);
        [self updateExecutorEditor];
        [self showToast:[NSString stringWithFormat:@"Imported %@", url.lastPathComponent]];
    }
}

- (UIView *)buildLogsPage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrSidebarBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:520 maxH:480];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"Console Logs";
    title.textColor = ovrWhiteColor();
    title.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    [title setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *copyBtn = [self makeIconBtn:@"doc.on.doc" color:ovrWhiteColor() bg:ovrHoverColor() size:36];
    [copyBtn addTarget:self action:@selector(copyLogs) forControlEvents:UIControlEventTouchUpInside];

    UIButton *clearBtn = [self makeIconBtn:@"trash" color:ovrGrayColor() bg:ovrHoverColor() size:36];
    [clearBtn addTarget:self action:@selector(clearLogs) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[title, copyBtn, clearBtn]];
    top.spacing = 6;
    top.alignment = UIStackViewAlignmentCenter;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:top];

    UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[@"Aetheric", @"Roblox"]];
    seg.selectedSegmentIndex = 0;
    seg.backgroundColor = ovrPanelBg();
    seg.selectedSegmentTintColor = ovrPurpleColor();
    [seg setTitleTextAttributes:@{
        NSForegroundColorAttributeName: ovrGrayColor(),
        NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]
    } forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{
        NSForegroundColorAttributeName: ovrWhiteColor(),
        NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]
    } forState:UIControlStateSelected];
    [seg addTarget:self action:@selector(logsSourceChanged:) forControlEvents:UIControlEventValueChanged];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:seg];
    self.logsSegment = seg;

    UITextView *tv = [[UITextView alloc] init];
    tv.backgroundColor = ovrPanelBg();
    tv.textColor = [UIColor colorWithRed:0.78 green:0.82 blue:0.88 alpha:1.0];
    tv.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    tv.editable = NO;
    tv.selectable = YES;
    tv.layer.cornerRadius = 10;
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
        [tv.topAnchor constraintEqualToAnchor:seg.bottomAnchor constant:10],
        [tv.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [tv.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
        [tv.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-14]
    ]];

    return page;
}

- (void)logsSourceChanged:(UISegmentedControl *)sender {
    (void)sender;
    [self refreshLogsView];
}

static UIColor *ovrLogColorForLine(NSString *line, BOOL isRoblox) {
    UIColor *badCol = [UIColor colorWithRed:0.96 green:0.38 blue:0.40 alpha:1.0];
    UIColor *sysCol = [UIColor colorWithRed:0.42 green:0.72 blue:1.00 alpha:1.0];
    UIColor *goodCol = [UIColor colorWithRed:0.36 green:0.88 blue:0.56 alpha:1.0];
    NSString *lower = line.lowercaseString;
    if (isRoblox) {
        if ([line containsString:@"[Error]"] || [lower containsString:@"error"] || [lower containsString:@"exception"] || [lower containsString:@"failed"]) {
            return badCol;
        }
        if ([line containsString:@"[Warn]"]) {
            return badCol;
        }
        if ([line containsString:@"[Info]"]) {
            return sysCol;
        }
        return goodCol;
    }
    if ([line containsString:@"Error:"] || [lower containsString:@"failed"] || [lower containsString:@"timed out"] ||
        [lower containsString:@"could not"] || [lower containsString:@"cannot"] || [lower containsString:@"error"]) {
        return badCol;
    }
    if ([line containsString:@"System:"] || [lower containsString:@"queued"] || [lower containsString:@"running script"] ||
        [lower containsString:@"autoexec"] || [lower containsString:@"joined game"] || [lower containsString:@"left game"]) {
        return sysCol;
    }
    if ([lower containsString:@"welcome to aetheric"] || [lower containsString:@"connected"] ||
        [lower containsString:@"ready"] || [lower containsString:@"successfully"] || [lower containsString:@"executed"]) {
        return goodCol;
    }
    return sysCol;
}

- (void)refreshLogsView {
    if (!self.logsTextView) {
        return;
    }
    BOOL isRoblox = self.logsSegment && self.logsSegment.selectedSegmentIndex == 1;
    NSMutableArray<NSString *> *targetBuf = isRoblox ? ovrRobloxLogBuffer() : ovrLogBuffer();
    NSArray<NSString *> *lines = nil;
    @synchronized (targetBuf) {
        lines = [targetBuf copy];
    }
    UIFont *font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    if (lines.count == 0) {
        NSString *emptyMsg = isRoblox ? @"No Roblox logs yet." : @"No logs yet.";
        self.logsTextView.attributedText = [[NSAttributedString alloc] initWithString:emptyMsg attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: ovrGrayColor()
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
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{
                NSFontAttributeName: font,
                NSParagraphStyleAttributeName: para
            }]];
        }
        if ([line hasPrefix:@"["] && closeBracket.location != NSNotFound && closeBracket.location <= 12) {
            NSString *ts = [line substringToIndex:closeBracket.location + 2];
            NSString *body = [line substringFromIndex:closeBracket.location + 2];
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:ts attributes:@{
                NSFontAttributeName: font,
                NSForegroundColorAttributeName: ovrGrayColor(),
                NSParagraphStyleAttributeName: para
            }]];
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:body attributes:@{
                NSFontAttributeName: font,
                NSForegroundColorAttributeName: bodyColor,
                NSParagraphStyleAttributeName: para
            }]];
        } else {
            [attr appendAttributedString:[[NSAttributedString alloc] initWithString:line attributes:@{
                NSFontAttributeName: font,
                NSForegroundColorAttributeName: bodyColor,
                NSParagraphStyleAttributeName: para
            }]];
        }
    }
    self.logsTextView.attributedText = attr;
    NSUInteger len = self.logsTextView.text.length;
    if (len > 0) {
        [self.logsTextView scrollRangeToVisible:NSMakeRange(len - 1, 1)];
    }
}

- (void)copyLogs {
    [UIPasteboard generalPasteboard].string = self.logsTextView.text ?: @"";
    [self showToast:@"Copied logs"];
}

- (void)clearLogs {
    BOOL isRoblox = self.logsSegment && self.logsSegment.selectedSegmentIndex == 1;
    NSMutableArray<NSString *> *targetBuf = isRoblox ? ovrRobloxLogBuffer() : ovrLogBuffer();
    @synchronized (targetBuf) {
        [targetBuf removeAllObjects];
    }
    [self refreshLogsView];
    [self showToast:@"Cleared logs"];
}

- (UIView *)buildSettingsPage {
    UIView *page = [[UIView alloc] init];
    UIView *box = [self makeCardWithRadius:16 bg:ovrSidebarBg()];
    [page addSubview:box];
    [self constrainCard:box inPage:page maxW:460 maxH:460];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 2;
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
    self.sideControl = [self addSegmentRowTo:stack title:@"Sidebar position" sub:@"Switch left or right side" items:@[@"Right", @"Left"] initial:(self.sidebarOnLeft ? 1 : 0)];
    self.compactSwitch = [self addSettingRowTo:stack title:@"Compact menu" sub:@"Show only icons in sidebar" initial:self.compactMode tag:1];
    self.hlSwitch = [self addSettingRowTo:stack title:@"Syntax highlighting" sub:@"Color Lua code in the editor" initial:self.syntaxHighlight tag:2];

    [stack addArrangedSubview:[self makeSectionHeader:@"BEHAVIOR"]];
    self.swipeSwitch = [self addSettingRowTo:stack title:@"Swipe gestures" sub:@"Swipe to hide or open the sidebar" initial:self.swipeEnabled tag:3];
    self.logoSwitch = [self addSettingRowTo:stack title:@"Floating button" sub:@"Show button when menu is hidden" initial:self.showFloatingLogo tag:4];
    self.logoClickSwitch = [self addSettingRowTo:stack title:@"Clickable button" sub:@"Off = drag only, On = tap to open" initial:self.floatingLogoClickable tag:5];

    [stack addArrangedSubview:[self makeSectionHeader:@"PROTECTION"]];
    self.antiAfkSwitch = [self addSettingRowTo:stack title:@"Anti-AFK" sub:@"Prevent 20-minute idle kick" initial:self.antiAfk tag:6];
    self.bgKeepAliveSwitch = [self addSettingRowTo:stack title:@"Background keepalive" sub:@"Stay connected when switching apps" initial:self.bgKeepAlive tag:7];

    return page;
}

- (UILabel *)makeSectionHeader:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = ovrGrayColor();
    l.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    [l.heightAnchor constraintEqualToConstant:26].active = YES;
    return l;
}

- (UISegmentedControl *)addSegmentRowTo:(UIStackView *)stack title:(NSString *)title sub:(NSString *)sub items:(NSArray<NSString *> *)items initial:(NSInteger)initial {
    UIView *row = [[UIView alloc] init];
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
    seg.selectedSegmentTintColor = ovrPurpleColor();
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: ovrGrayColor(), NSFontAttributeName: [UIFont systemFontOfSize:12.5]} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium]} forState:UIControlStateSelected];
    seg.translatesAutoresizingMaskIntoConstraints = NO;
    [seg addTarget:self action:@selector(sideChanged:) forControlEvents:UIControlEventValueChanged];

    [row addSubview:t];
    [row addSubview:s];
    [row addSubview:seg];
    [NSLayoutConstraint activateConstraints:@[
        [t.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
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

- (UISwitch *)addSettingRowTo:(UIStackView *)stack title:(NSString *)title sub:(NSString *)sub initial:(BOOL)initial tag:(NSInteger)tag {
    UIView *row = [[UIView alloc] init];
    UIView *sep = [[UIView alloc] init];
    sep.backgroundColor = ovrBorderColor();
    sep.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:sep];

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
    sw.onTintColor = ovrPurpleColor();
    sw.transform = CGAffineTransformMakeScale(0.88, 0.88);
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    [sw addTarget:self action:@selector(settingChanged:) forControlEvents:UIControlEventValueChanged];

    [row addSubview:t];
    [row addSubview:s];
    [row addSubview:sw];

    [NSLayoutConstraint activateConstraints:@[
        [sep.topAnchor constraintEqualToAnchor:row.topAnchor],
        [sep.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [sep.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [sep.heightAnchor constraintEqualToConstant:1],
        [t.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [t.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [s.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:2],
        [s.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [s.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [s.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-10],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]
    ]];

    [stack addArrangedSubview:row];
    return sw;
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

    UIView *sBox = [self makeCardWithRadius:14 bg:ovrSidebarBg()];
    [sheet addSubview:sBox];
    self.sheetCard = sBox;
    NSLayoutConstraint *swPref = [sBox.widthAnchor constraintEqualToAnchor:sheet.widthAnchor constant:-32];
    swPref.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *shPref = [sBox.heightAnchor constraintEqualToAnchor:sheet.heightAnchor constant:-32];
    shPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [sBox.centerXAnchor constraintEqualToAnchor:sheet.centerXAnchor],
        [sBox.centerYAnchor constraintEqualToAnchor:sheet.centerYAnchor],
        [sBox.widthAnchor constraintLessThanOrEqualToConstant:380],
        [sBox.heightAnchor constraintLessThanOrEqualToConstant:310],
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
    sName.tintColor = ovrPurpleColor();
    sName.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    sName.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Script name" attributes:@{NSForegroundColorAttributeName: ovrGrayColor()}];
    sName.layer.cornerRadius = 8;
    sName.layer.borderWidth = 1.0;
    sName.layer.borderColor = ovrBorderColor().CGColor;
    sName.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    sName.leftViewMode = UITextFieldViewModeAlways;
    sName.delegate = self;
    sName.translatesAutoresizingMaskIntoConstraints = NO;
    self.sheetNameField = sName;
    [sBox addSubview:sName];

    UITextView *sCode = [[UITextView alloc] init];
    sCode.backgroundColor = ovrPanelBg();
    sCode.textColor = ovrWhiteColor();
    sCode.tintColor = ovrPurpleColor();
    sCode.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    sCode.layer.cornerRadius = 8;
    sCode.layer.borderWidth = 1.0;
    sCode.layer.borderColor = ovrBorderColor().CGColor;
    sCode.textContainerInset = UIEdgeInsetsMake(8, 8, 8, 8);
    sCode.autocorrectionType = UITextAutocorrectionTypeNo;
    sCode.autocapitalizationType = UITextAutocapitalizationTypeNone;
    sCode.delegate = self;
    sCode.translatesAutoresizingMaskIntoConstraints = NO;
    self.sheetCodeView = sCode;
    [sBox addSubview:sCode];

    UIButton *sCancel = [UIButton buttonWithType:UIButtonTypeSystem];
    sCancel.backgroundColor = ovrHoverColor();
    sCancel.layer.cornerRadius = 8;
    sCancel.layer.borderWidth = 1.0;
    sCancel.layer.borderColor = ovrBorderColor().CGColor;
    [sCancel setTitle:@"Cancel" forState:UIControlStateNormal];
    [sCancel setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    sCancel.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [sCancel addTarget:self action:@selector(closeSheet) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:sCancel];

    UIButton *sSave = [UIButton buttonWithType:UIButtonTypeSystem];
    sSave.backgroundColor = ovrPurpleColor();
    sSave.layer.cornerRadius = 8;
    [sSave setTitle:@"Save" forState:UIControlStateNormal];
    [sSave setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    sSave.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [sSave addTarget:self action:@selector(saveNewScript) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:sSave];

    UIStackView *sBtns = [[UIStackView alloc] initWithArrangedSubviews:@[sCancel, sSave]];
    sBtns.distribution = UIStackViewDistributionFillEqually;
    sBtns.spacing = 8;
    sBtns.translatesAutoresizingMaskIntoConstraints = NO;
    [sBox addSubview:sBtns];

    [NSLayoutConstraint activateConstraints:@[
        [sTitle.topAnchor constraintEqualToAnchor:sBox.topAnchor constant:14],
        [sTitle.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:14],
        [sName.topAnchor constraintEqualToAnchor:sTitle.bottomAnchor constant:8],
        [sName.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:14],
        [sName.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-14],
        [sName.heightAnchor constraintEqualToConstant:38],
        [sCode.topAnchor constraintEqualToAnchor:sName.bottomAnchor constant:8],
        [sCode.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:14],
        [sCode.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-14],
        [sBtns.topAnchor constraintEqualToAnchor:sCode.bottomAnchor constant:8],
        [sBtns.leadingAnchor constraintEqualToAnchor:sBox.leadingAnchor constant:14],
        [sBtns.trailingAnchor constraintEqualToAnchor:sBox.trailingAnchor constant:-14],
        [sBtns.bottomAnchor constraintEqualToAnchor:sBox.bottomAnchor constant:-14],
        [sBtns.heightAnchor constraintEqualToConstant:38]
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

    UIView *vBox = [self makeCardWithRadius:14 bg:ovrSidebarBg()];
    [viewer addSubview:vBox];
    self.viewerCard = vBox;
    NSLayoutConstraint *vwPref = [vBox.widthAnchor constraintEqualToAnchor:viewer.widthAnchor constant:-32];
    vwPref.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *vhPref = [vBox.heightAnchor constraintEqualToAnchor:viewer.heightAnchor constant:-32];
    vhPref.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [vBox.centerXAnchor constraintEqualToAnchor:viewer.centerXAnchor],
        [vBox.centerYAnchor constraintEqualToAnchor:viewer.centerYAnchor],
        [vBox.widthAnchor constraintLessThanOrEqualToConstant:420],
        [vBox.heightAnchor constraintLessThanOrEqualToConstant:340],
        vwPref, vhPref
    ]];

    UILabel *vTitle = [[UILabel alloc] init];
    vTitle.textColor = ovrWhiteColor();
    vTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    vTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.viewerTitleLabel = vTitle;
    [vBox addSubview:vTitle];

    UITextView *vCode = [[UITextView alloc] init];
    vCode.editable = NO;
    vCode.backgroundColor = ovrPanelBg();
    vCode.layer.cornerRadius = 8;
    vCode.layer.borderWidth = 1.0;
    vCode.layer.borderColor = ovrBorderColor().CGColor;
    vCode.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    vCode.translatesAutoresizingMaskIntoConstraints = NO;
    self.viewerCodeView = vCode;
    [vBox addSubview:vCode];

    UIButton *vClose = [UIButton buttonWithType:UIButtonTypeSystem];
    vClose.backgroundColor = ovrHoverColor();
    vClose.layer.cornerRadius = 8;
    vClose.layer.borderWidth = 1.0;
    vClose.layer.borderColor = ovrBorderColor().CGColor;
    [vClose setTitle:@"Close" forState:UIControlStateNormal];
    [vClose setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    vClose.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [vClose addTarget:self action:@selector(closeViewer) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:vClose];

    UIButton *vSave = [UIButton buttonWithType:UIButtonTypeSystem];
    vSave.backgroundColor = ovrHoverColor();
    vSave.layer.cornerRadius = 8;
    vSave.layer.borderWidth = 1.0;
    vSave.layer.borderColor = ovrBorderColor().CGColor;
    [vSave setTitle:@"Save" forState:UIControlStateNormal];
    [vSave setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
    vSave.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [vSave addTarget:self action:@selector(saveViewerScript) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:vSave];
    self.viewerSaveBtn = vSave;

    UIButton *vRun = [UIButton buttonWithType:UIButtonTypeSystem];
    vRun.backgroundColor = ovrPurpleColor();
    vRun.layer.cornerRadius = 8;
    [vRun setTitle:@"Execute" forState:UIControlStateNormal];
    [vRun setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    vRun.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    [vRun addTarget:self action:@selector(runViewerScript) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:vRun];

    UIStackView *vBtns = [[UIStackView alloc] initWithArrangedSubviews:@[vClose, vSave, vRun]];
    vBtns.distribution = UIStackViewDistributionFillEqually;
    vBtns.spacing = 8;
    vBtns.translatesAutoresizingMaskIntoConstraints = NO;
    [vBox addSubview:vBtns];

    [NSLayoutConstraint activateConstraints:@[
        [vTitle.topAnchor constraintEqualToAnchor:vBox.topAnchor constant:14],
        [vTitle.leadingAnchor constraintEqualToAnchor:vBox.leadingAnchor constant:14],
        [vTitle.trailingAnchor constraintEqualToAnchor:vBox.trailingAnchor constant:-14],
        [vCode.topAnchor constraintEqualToAnchor:vTitle.bottomAnchor constant:8],
        [vCode.leadingAnchor constraintEqualToAnchor:vBox.leadingAnchor constant:14],
        [vCode.trailingAnchor constraintEqualToAnchor:vBox.trailingAnchor constant:-14],
        [vBtns.topAnchor constraintEqualToAnchor:vCode.bottomAnchor constant:8],
        [vBtns.leadingAnchor constraintEqualToAnchor:vBox.leadingAnchor constant:14],
        [vBtns.trailingAnchor constraintEqualToAnchor:vBox.trailingAnchor constant:-14],
        [vBtns.bottomAnchor constraintEqualToAnchor:vBox.bottomAnchor constant:-14],
        [vBtns.heightAnchor constraintEqualToConstant:38]
    ]];
}

- (void)setupFloatingLogo {
    UIButton *logo = [UIButton buttonWithType:UIButtonTypeSystem];
    logo.backgroundColor = ovrSidebarBg();
    logo.tintColor = ovrPurpleColor();
    logo.layer.cornerRadius = 24;
    logo.layer.borderWidth = 1.0;
    logo.layer.borderColor = ovrBorderColor().CGColor;
    [logo setImage:[self sfSymbol:@"terminal" size:17] forState:UIControlStateNormal];
    logo.hidden = YES;

    NSDictionary *pos = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"aetheric-logo-pos"];
    CGFloat x = pos ? [pos[@"x"] floatValue] : (self.view.bounds.size.width - 62);
    CGFloat y = pos ? [pos[@"y"] floatValue] : ((self.view.bounds.size.height - 48) / 2.0);
    x = MAX(12, MIN(x, MAX(12, self.view.bounds.size.width - 60)));
    y = MAX(24, MIN(y, MAX(24, self.view.bounds.size.height - 72)));
    logo.frame = CGRectMake(x, y, 48, 48);

    [logo addTarget:self action:@selector(logoTapped) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:logo];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleLogoPan:)];
    [logo addGestureRecognizer:pan];

    [self.view addSubview:logo];
    self.floatingLogo = logo;
}

- (void)setupToast {
    UIView *toast = [self makeCardWithRadius:18 bg:ovrSidebarBg()];
    toast.alpha = 0;
    toast.hidden = YES;
    [self.view addSubview:toast];

    UILabel *lbl = [[UILabel alloc] init];
    lbl.textColor = ovrWhiteColor();
    lbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [toast addSubview:lbl];
    self.toastLabel = lbl;
    self.toastView = toast;

    [NSLayoutConstraint activateConstraints:@[
        [toast.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [toast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [lbl.topAnchor constraintEqualToAnchor:toast.topAnchor constant:8],
        [lbl.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-8],
        [lbl.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:16],
        [lbl.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-16]
    ]];
}

- (void)showToast:(NSString *)message {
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
                if (self.toastView.alpha == 0) {
                    self.toastView.hidden = YES;
                }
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
    [NSLayoutConstraint activateConstraints:@[
        [loader.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [loader.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [loader.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [loader.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    self.loaderView = loader;

    UIView *card = [self makeCardWithRadius:14 bg:ovrSidebarBg()];
    [loader addSubview:card];
    self.loaderCard = card;
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:loader.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:loader.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:230]
    ]];

    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spin.color = ovrPurpleColor();
    [spin startAnimating];
    spin.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:spin];

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = @"Loading API...";
    lbl.textColor = ovrWhiteColor();
    lbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightRegular];
    lbl.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:lbl];

    UIView *track = [[UIView alloc] init];
    track.backgroundColor = ovrBorderColor();
    track.layer.cornerRadius = 1;
    track.clipsToBounds = YES;
    track.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:track];

    UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(-80, 0, 80, 2)];
    fill.backgroundColor = ovrPurpleColor();
    [track addSubview:fill];
    self.loaderBarFill = fill;

    [NSLayoutConstraint activateConstraints:@[
        [spin.topAnchor constraintEqualToAnchor:card.topAnchor constant:20],
        [spin.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [lbl.topAnchor constraintEqualToAnchor:spin.bottomAnchor constant:12],
        [lbl.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [track.topAnchor constraintEqualToAnchor:lbl.bottomAnchor constant:12],
        [track.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [track.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
        [track.heightAnchor constraintEqualToConstant:2],
        [track.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20]
    ]];
}

- (void)showMenuAnimated {
    self.loaderView.hidden = NO;
    self.loaderView.alpha = 1;
    self.loaderCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    self.appContainer.alpha = 0;
    self.backdropBlur.alpha = 1;

    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.6 options:0 animations:^{
        self.loaderCard.transform = CGAffineTransformIdentity;
    } completion:nil];

    [UIView animateWithDuration:0.85 delay:0 options:UIViewAnimationOptionRepeat | UIViewAnimationOptionCurveEaseInOut animations:^{
        self.loaderBarFill.frame = CGRectMake(200, 0, 80, 2);
    } completion:nil];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.35 animations:^{
            self.loaderView.alpha = 0;
            self.loaderCard.transform = CGAffineTransformMakeScale(0.95, 0.95);
            self.appContainer.alpha = 1;
        } completion:^(BOOL finished) {
            self.loaderView.hidden = YES;
        }];
    });
}

- (void)selectPage:(NSInteger)idx animated:(BOOL)animated {
    self.activePageIndex = idx;
    for (NSInteger i = 0; i < self.pages.count; i++) {
        UIView *p = self.pages[i];
        if (i == idx) {
            p.hidden = NO;
            if (animated) {
                p.alpha = 0;
                p.transform = CGAffineTransformMakeTranslation(0, 8);
                [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.5 options:0 animations:^{
                    p.alpha = 1;
                    p.transform = CGAffineTransformIdentity;
                } completion:nil];
            } else {
                p.alpha = 1;
                p.transform = CGAffineTransformIdentity;
            }
        } else {
            p.hidden = YES;
            p.alpha = 0;
        }
    }

    for (NSInteger i = 0; i < self.navButtons.count; i++) {
        UIButton *b = self.navButtons[i];
        BOOL active = (i == idx);
        [UIView animateWithDuration:0.18 animations:^{
            b.backgroundColor = active ? ovrHoverColor() : [UIColor clearColor];
            b.tintColor = active ? ovrWhiteColor() : ovrGrayColor();
            [b setTitleColor:(active ? ovrWhiteColor() : ovrGrayColor()) forState:UIControlStateNormal];
        }];
    }
}

- (void)renderStateAnimated:(BOOL)animated {
    CGFloat w = self.view.bounds.size.width;
    CGFloat fullSw = MIN(184.0, MAX(150.0, w * 0.25));
    CGFloat sw = self.compactMode ? 58.0 : fullSw;
    self.sidebarWidthConstraint.constant = sw;

    self.sidebarLeftConstraint.active = self.sidebarOnLeft;
    self.sidebarRightConstraint.active = !self.sidebarOnLeft;
    self.sidebarBorderLeft.active = !self.sidebarOnLeft;
    self.sidebarBorderRight.active = self.sidebarOnLeft;

    if (self.sidebarOnLeft) {
        self.sidebarLeftConstraint.constant = self.menuHidden ? -sw : 0;
    } else {
        self.sidebarRightConstraint.constant = self.menuHidden ? sw : 0;
    }

    BOOL wide = w > 620.0;
    if (!self.menuHidden && !self.exited && wide) {
        self.mainLeadingConstraint.constant = self.sidebarOnLeft ? sw : 0;
        self.mainTrailingConstraint.constant = self.sidebarOnLeft ? 0 : -sw;
    } else {
        self.mainLeadingConstraint.constant = 0;
        self.mainTrailingConstraint.constant = 0;
    }

    self.brandLabel.hidden = self.compactMode;

    for (UIButton *b in self.navButtons) {
        if (self.compactMode) {
            b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
            b.contentEdgeInsets = UIEdgeInsetsZero;
            b.titleEdgeInsets = UIEdgeInsetsZero;
            [b setTitle:@"" forState:UIControlStateNormal];
        } else {
            NSArray *names = @[@"Home", @"Hub", @"Executor", @"Logs", @"Settings"];
            b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
            b.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
            b.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, -10);
            if (b.tag >= 0 && b.tag < (NSInteger)names.count) {
                [b setTitle:names[b.tag] forState:UIControlStateNormal];
            }
        }
    }

    BOOL showLogo = self.exited || (self.menuHidden && (self.showFloatingLogo || !self.swipeEnabled));
    self.appContainer.hidden = self.exited;
    self.floatingLogo.hidden = !showLogo;

    void (^changes)(void) = ^{
        self.backdropBlur.alpha = self.exited ? 0.0 : 1.0;
        self.backdropBlur.userInteractionEnabled = !self.exited;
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

- (void)hideSidebar {
    self.menuHidden = YES;
    [self renderStateAnimated:YES];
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
    if (!self.executorDropdown.hidden) {
        [self closeExecutorDropdown];
    }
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
        [self hideSidebar];
    }
}

- (void)handleSwipeLeft {
    if (!self.swipeEnabled) return;
    if (!self.sidebarOnLeft && (self.menuHidden || self.exited)) {
        [self reopenFromLogo];
    } else if (self.sidebarOnLeft && !self.menuHidden && !self.exited) {
        [self hideSidebar];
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

- (void)sideChanged:(UISegmentedControl *)sender {
    self.sidebarOnLeft = (sender.selectedSegmentIndex == 1);
    [self saveSettings];
    [self renderStateAnimated:YES];
    [self showToast:(self.sidebarOnLeft ? @"Sidebar moved left" : @"Sidebar moved right")];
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
    [self saveSettings];
    [self renderStateAnimated:YES];
}

- (void)toggleExecutorDropdown {
    if (self.executorDropdown.hidden) {
        self.executorDropdown.hidden = NO;
        self.executorDropdown.alpha = 0;
        self.executorDropdown.transform = CGAffineTransformMakeScale(0.92, 0.92);
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.6 options:0 animations:^{
            self.executorDropdown.alpha = 1;
            self.executorDropdown.transform = CGAffineTransformIdentity;
        } completion:nil];
    } else {
        [self closeExecutorDropdown];
    }
}

- (void)closeExecutorDropdown {
    [UIView animateWithDuration:0.15 animations:^{
        self.executorDropdown.alpha = 0;
        self.executorDropdown.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL finished) {
        self.executorDropdown.hidden = YES;
    }];
}

- (void)dropdownOptionTapped:(UIButton *)sender {
    self.executeFromClipboardMode = (sender.tag == 1);
    [self saveSettings];
    [self refreshDropdownSelection];
    [self closeExecutorDropdown];
    [self showToast:(self.executeFromClipboardMode ? @"Mode: Clipboard" : @"Mode: Editor")];
}

- (void)refreshDropdownSelection {
    [self.executorRunBtn setTitle:(self.executeFromClipboardMode ? @" Execute Clip" : @" Execute") forState:UIControlStateNormal];
    self.dropEditorBtn.backgroundColor = !self.executeFromClipboardMode ? ovrHoverColor() : [UIColor clearColor];
    self.dropEditorBtn.tintColor = !self.executeFromClipboardMode ? ovrPurpleColor() : ovrGrayColor();
    [self.dropEditorBtn setTitleColor:(!self.executeFromClipboardMode ? ovrWhiteColor() : ovrGrayColor()) forState:UIControlStateNormal];

    self.dropClipBtn.backgroundColor = self.executeFromClipboardMode ? ovrHoverColor() : [UIColor clearColor];
    self.dropClipBtn.tintColor = self.executeFromClipboardMode ? ovrPurpleColor() : ovrGrayColor();
    [self.dropClipBtn setTitleColor:(self.executeFromClipboardMode ? ovrWhiteColor() : ovrGrayColor()) forState:UIControlStateNormal];
}

- (void)clearHomeFilter {
    self.homeSearchField.text = @"";
    [self rebuildHomeList];
}

- (void)clearHubFilter {
    self.hubSearchField.text = @"";
    [self.hubFilters removeAllObjects];
    [self rebuildHubChips];
    [self resetHub];
}

- (void)updateHubFilterBar {
    NSString *q = [self.hubSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL show = (q.length > 0 || self.hubFilters.count > 0);
    self.hubFilterBar.hidden = !show;
    if (!show) return;

    NSMutableArray *parts = [NSMutableArray array];
    if (q.length > 0) [parts addObject:[NSString stringWithFormat:@"\"%@\"", q]];
    if (self.hubFilters.count > 0) [parts addObject:[NSString stringWithFormat:@"%lu filter(s)", (unsigned long)self.hubFilters.count]];
    if (!self.hubLoading) [parts addObject:[NSString stringWithFormat:@"%lu results", (unsigned long)self.hubScripts.count]];
    self.hubFilterLabel.text = [parts componentsJoinedByString:@" · "];
}

- (void)rebuildHomeList {
    for (UIView *v in self.homeListStack.arrangedSubviews) {
        [self.homeListStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSString *q = [self.homeSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    self.homeFilterBar.hidden = (q.length == 0);
    NSMutableArray *shown = [NSMutableArray array];
    for (NSInteger i = 0; i < self.savedScripts.count; i++) {
        NSDictionary *it = self.savedScripts[i];
        if (q.length == 0 || [[it[@"name"] lowercaseString] containsString:q]) {
            [shown addObject:@{@"item": it, @"index": @(i)}];
        }
    }
    if (q.length > 0) {
        self.homeFilterLabel.text = [NSString stringWithFormat:@"Filter: \"%@\" · %lu", q, (unsigned long)shown.count];
    }

    if (shown.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = self.savedScripts.count > 0 ? @"No matches" : @"No saved scripts yet. Tap + to add one.";
        empty.textColor = ovrGrayColor();
        empty.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightRegular];
        empty.textAlignment = NSTextAlignmentCenter;
        [empty.heightAnchor constraintEqualToConstant:48].active = YES;
        [self.homeListStack addArrangedSubview:empty];
        return;
    }

    for (NSInteger r = 0; r < shown.count; r++) {
        NSDictionary *entry = shown[r];
        NSDictionary *it = entry[@"item"];
        NSInteger idx = [entry[@"index"] integerValue];

        UIView *row = [[UIView alloc] init];
        [row.heightAnchor constraintEqualToConstant:54].active = YES;

        if (r > 0) {
            UIView *sep = [[UIView alloc] init];
            sep.backgroundColor = ovrBorderColor();
            sep.translatesAutoresizingMaskIntoConstraints = NO;
            [row addSubview:sep];
            [NSLayoutConstraint activateConstraints:@[
                [sep.topAnchor constraintEqualToAnchor:row.topAnchor],
                [sep.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
                [sep.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                [sep.heightAnchor constraintEqualToConstant:1]
            ]];
        }

        UILabel *nameLbl = [[UILabel alloc] init];
        nameLbl.text = it[@"name"];
        nameLbl.textColor = ovrWhiteColor();
        nameLbl.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
        nameLbl.translatesAutoresizingMaskIntoConstraints = NO;

        UIButton *playBtn = [self makeIconBtn:@"play.fill" color:ovrPurpleColor() bg:ovrHoverColor() size:40];
        playBtn.tag = idx;
        [playBtn addTarget:self action:@selector(playSavedScript:) forControlEvents:UIControlEventTouchUpInside];

        UIButton *delBtn = [self makeIconBtn:@"trash" color:ovrGrayColor() bg:ovrHoverColor() size:40];
        delBtn.tag = idx;
        [delBtn addTarget:self action:@selector(deleteSavedScript:) forControlEvents:UIControlEventTouchUpInside];

        [row addSubview:nameLbl];
        [row addSubview:playBtn];
        [row addSubview:delBtn];

        [NSLayoutConstraint activateConstraints:@[
            [nameLbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
            [nameLbl.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [delBtn.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [delBtn.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [playBtn.trailingAnchor constraintEqualToAnchor:delBtn.leadingAnchor constant:-6],
            [playBtn.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [nameLbl.trailingAnchor constraintLessThanOrEqualToAnchor:playBtn.leadingAnchor constant:-8]
        ]];

        [self.homeListStack addArrangedSubview:row];
    }
}

- (void)playSavedScript:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= self.savedScripts.count) return;
    NSString *code = self.savedScripts[idx][@"code"] ?: @"";
    [self executeSource:code];
}

- (void)deleteSavedScript:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || idx >= self.savedScripts.count) return;
    [self.savedScripts removeObjectAtIndex:idx];
    [self persistSavedScripts];
    [self rebuildHomeList];
    [self rebuildHubGrid];
    [self showToast:@"Deleted script"];
}

- (void)openNewScriptSheet {
    self.sheetModal.hidden = NO;
    self.sheetModal.alpha = 0;
    self.sheetCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self.sheetModal.alpha = 1;
        self.sheetCard.transform = CGAffineTransformIdentity;
    } completion:nil];
    [self.sheetNameField becomeFirstResponder];
}

- (void)closeSheet {
    [self.view endEditing:YES];
    [UIView animateWithDuration:0.18 animations:^{
        self.sheetModal.alpha = 0;
        self.sheetCard.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL finished) {
        self.sheetModal.hidden = YES;
        self.sheetNameField.text = @"";
        self.sheetCodeView.text = @"";
    }];
}

- (void)saveNewScript {
    NSString *name = [self.sheetNameField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *code = self.sheetCodeView.text ?: @"";
    if (name.length == 0 || [code stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        return;
    }
    [self.savedScripts insertObject:[@{@"name": name, @"code": code} mutableCopy] atIndex:0];
    [self persistSavedScripts];
    [self rebuildHomeList];
    [self rebuildHubGrid];
    [self closeSheet];
    [self showToast:@"Saved to Home"];
}

- (void)hubSearchChanged {
    [self.hubSearchTimer invalidate];
    self.hubSearchTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 target:self selector:@selector(resetHub) userInfo:nil repeats:NO];
}

- (void)resetHub {
    if (self.hubLoading) return;
    [self.hubScripts removeAllObjects];
    self.hubNextPage = 1;
    self.hubError = nil;
    [self loadHubPage];
}

- (void)loadHubPage {
    if (self.hubLoading || self.hubNextPage <= 0) return;
    self.hubLoading = YES;
    self.hubError = nil;
    [self rebuildHubGrid];

    NSString *q = [self.hubSearchField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *endpoint = q.length > 0 ? @"https://scriptblox.com/api/script/search" : @"https://scriptblox.com/api/script/fetch";
    NSURLComponents *comps = [NSURLComponents componentsWithString:endpoint];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray arrayWithObjects:
        [NSURLQueryItem queryItemWithName:@"max" value:@"20"],
        [NSURLQueryItem queryItemWithName:@"page" value:[NSString stringWithFormat:@"%ld", (long)self.hubNextPage]],
        nil];

    if ([self.hubFilters containsObject:@"universal"]) [items addObject:[NSURLQueryItem queryItemWithName:@"universal" value:@"1"]];
    if ([self.hubFilters containsObject:@"verified"]) [items addObject:[NSURLQueryItem queryItemWithName:@"verified" value:@"1"]];
    if ([self.hubFilters containsObject:@"nokey"]) [items addObject:[NSURLQueryItem queryItemWithName:@"key" value:@"0"]];
    if ([self.hubFilters containsObject:@"unpatched"]) [items addObject:[NSURLQueryItem queryItemWithName:@"patched" value:@"0"]];
    if ([self.hubFilters containsObject:@"views"]) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"sortBy" value:@"views"]];
        [items addObject:[NSURLQueryItem queryItemWithName:@"order" value:@"desc"]];
    }
    if (q.length > 0) [items addObject:[NSURLQueryItem queryItemWithName:@"q" value:q]];
    comps.queryItems = items;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:comps.URL completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.hubLoading = NO;
            if (error || !data) {
                self.hubError = @"Could not load scripts";
                [self rebuildHubGrid];
                return;
            }
            NSError *jsonErr = nil;
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
            if (jsonErr || ![json isKindOfClass:[NSDictionary class]] || !json[@"result"]) {
                self.hubError = @"Invalid API response";
                [self rebuildHubGrid];
                return;
            }
            NSDictionary *res = [json[@"result"] isKindOfClass:[NSDictionary class]] ? json[@"result"] : nil;
            if (!res) {
                self.hubError = @"Invalid API response";
                [self rebuildHubGrid];
                return;
            }
            id tpVal = res[@"totalPages"];
            NSInteger totalPages = [tpVal isKindOfClass:[NSNumber class]] ? [tpVal integerValue] : 1;
            self.hubNextPage = (self.hubNextPage < totalPages) ? (self.hubNextPage + 1) : 0;

            NSArray *raw = res[@"scripts"];
            if ([raw isKindOfClass:[NSArray class]]) {
                for (id rawItem in raw) {
                    if (![rawItem isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *x = (NSDictionary *)rawItem;
                    NSString *sid = [x[@"_id"] isKindOfClass:[NSString class]] ? x[@"_id"] : @"";
                    NSString *title = [x[@"title"] isKindOfClass:[NSString class]] ? x[@"title"] : @"Untitled";
                    NSString *code = [x[@"script"] isKindOfClass:[NSString class]] ? x[@"script"] : @"";
                    NSDictionary *game = [x[@"game"] isKindOfClass:[NSDictionary class]] ? x[@"game"] : nil;
                    BOOL isUniv = [x[@"isUniversal"] isKindOfClass:[NSNumber class]] && [x[@"isUniversal"] boolValue];
                    BOOL isVer = [x[@"verified"] isKindOfClass:[NSNumber class]] && [x[@"verified"] boolValue];
                    BOOL hasKey = [x[@"key"] isKindOfClass:[NSNumber class]] && [x[@"key"] boolValue];
                    BOOL isPatch = [x[@"isPatched"] isKindOfClass:[NSNumber class]] && [x[@"isPatched"] boolValue];
                    NSString *gname = (game && [game[@"name"] isKindOfClass:[NSString class]]) ? game[@"name"] : (isUniv ? @"Universal" : @"");

                    NSMutableArray *parts = [NSMutableArray array];
                    if (gname.length > 0) [parts addObject:gname];
                    if (isVer) [parts addObject:@"Verified"];
                    if (hasKey) [parts addObject:@"Key"];
                    if (isPatch) [parts addObject:@"Patched"];

                    [self.hubScripts addObject:@{
                        @"id": sid,
                        @"name": title,
                        @"desc": [parts componentsJoinedByString:@" · "],
                        @"code": code
                    }];
                }
            }
            [self rebuildHubGrid];
        });
    }];
    [task resume];
}

- (void)rebuildHubChips {
    for (UIView *v in self.hubChipsStack.arrangedSubviews) {
        [self.hubChipsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSArray *chips = @[
        @[@"universal", @"Universal"],
        @[@"verified", @"Verified"],
        @[@"nokey", @"No key"],
        @[@"unpatched", @"Not patched"],
        @[@"views", @"Most viewed"]
    ];
    for (NSInteger i = 0; i < chips.count; i++) {
        NSString *key = chips[i][0];
        NSString *label = chips[i][1];
        BOOL on = [self.hubFilters containsObject:key];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = i;
        btn.backgroundColor = on ? ovrPurpleColor() : ovrSidebarBg();
        [btn setTitle:label forState:UIControlStateNormal];
        [btn setTitleColor:(on ? [UIColor whiteColor] : ovrGrayColor()) forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        btn.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
        btn.layer.cornerRadius = 18;
        btn.layer.borderWidth = 1.0;
        btn.layer.borderColor = (on ? ovrPurpleColor() : ovrBorderColor()).CGColor;
        [btn addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self attachPressAnimation:btn];
        [self.hubChipsStack addArrangedSubview:btn];
    }
}

- (void)chipTapped:(UIButton *)sender {
    NSArray *keys = @[@"universal", @"verified", @"nokey", @"unpatched", @"views"];
    NSString *key = keys[sender.tag];
    if ([self.hubFilters containsObject:key]) {
        [self.hubFilters removeObject:key];
    } else {
        [self.hubFilters addObject:key];
    }
    [self rebuildHubChips];
    [self resetHub];
}

- (BOOL)isScriptSaved:(NSString *)scriptId {
    for (NSDictionary *d in self.savedScripts) {
        if ([d[@"id"] isEqualToString:scriptId]) return YES;
    }
    return NO;
}

- (void)rebuildHubGrid {
    [self updateHubFilterBar];
    for (UIView *v in self.hubGridStack.arrangedSubviews) {
        [self.hubGridStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSInteger cols = self.view.bounds.size.width > 560.0 ? 3 : 2;
    for (NSInteger i = 0; i < self.hubScripts.count; i += cols) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 8;

        for (NSInteger j = 0; j < cols; j++) {
            if (i + j < self.hubScripts.count) {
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
        retry.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        retry.backgroundColor = ovrHoverColor();
        retry.layer.cornerRadius = 8;
        [retry.heightAnchor constraintEqualToConstant:36].active = YES;
        [retry addTarget:self action:@selector(loadHubPage) forControlEvents:UIControlEventTouchUpInside];
        [self attachPressAnimation:retry];
        [self.hubGridStack addArrangedSubview:retry];
    } else if (self.hubNextPage > 0 && self.hubScripts.count > 0) {
        UIButton *more = [UIButton buttonWithType:UIButtonTypeSystem];
        [more setTitle:@"Load more" forState:UIControlStateNormal];
        [more setTitleColor:ovrWhiteColor() forState:UIControlStateNormal];
        more.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        more.backgroundColor = ovrHoverColor();
        more.layer.cornerRadius = 8;
        more.layer.borderWidth = 1.0;
        more.layer.borderColor = ovrBorderColor().CGColor;
        [more.heightAnchor constraintEqualToConstant:36].active = YES;
        [more addTarget:self action:@selector(loadHubPage) forControlEvents:UIControlEventTouchUpInside];
        [self attachPressAnimation:more];
        [self.hubGridStack addArrangedSubview:more];
    } else if (self.hubScripts.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = @"No scripts match";
        empty.textColor = ovrGrayColor();
        empty.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        empty.textAlignment = NSTextAlignmentCenter;
        [empty.heightAnchor constraintEqualToConstant:36].active = YES;
        [self.hubGridStack addArrangedSubview:empty];
    }
}

- (UIView *)buildHubCard:(NSDictionary *)it index:(NSInteger)idx {
    UIView *card = [self makeCardWithRadius:12 bg:ovrSidebarBg()];
    [card.heightAnchor constraintEqualToConstant:128].active = YES;

    UILabel *nameLbl = [[UILabel alloc] init];
    nameLbl.text = it[@"name"];
    nameLbl.textColor = ovrWhiteColor();
    nameLbl.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
    nameLbl.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *descLbl = [[UILabel alloc] init];
    descLbl.text = it[@"desc"];
    descLbl.textColor = ovrGrayColor();
    descLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    descLbl.numberOfLines = 2;
    descLbl.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *viewBtn = [self makeIconBtn:@"chevron.left.forwardslash.chevron.right" color:ovrGrayColor() bg:ovrHoverColor() size:36];
    viewBtn.tag = idx;
    [viewBtn addTarget:self action:@selector(openHubViewer:) forControlEvents:UIControlEventTouchUpInside];

    UIButton *runBtn = [self makeIconBtn:@"play.fill" color:ovrPurpleColor() bg:ovrHoverColor() size:36];
    runBtn.tag = idx;
    [runBtn addTarget:self action:@selector(runHubScript:) forControlEvents:UIControlEventTouchUpInside];

    BOOL have = [self isScriptSaved:it[@"id"]];
    UIButton *saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    saveBtn.tag = idx;
    saveBtn.backgroundColor = have ? ovrHoverColor() : ovrPurpleColor();
    saveBtn.layer.cornerRadius = 9;
    saveBtn.layer.borderWidth = 1.0;
    saveBtn.layer.borderColor = (have ? ovrBorderColor() : ovrPurpleColor()).CGColor;
    [saveBtn setTitle:(have ? @"Saved" : @"Save") forState:UIControlStateNormal];
    [saveBtn setTitleColor:(have ? ovrGrayColor() : [UIColor whiteColor]) forState:UIControlStateNormal];
    saveBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    saveBtn.enabled = !have;
    [saveBtn addTarget:self action:@selector(saveHubScript:) forControlEvents:UIControlEventTouchUpInside];
    [self attachPressAnimation:saveBtn];

    UIStackView *acts = [[UIStackView alloc] initWithArrangedSubviews:@[viewBtn, runBtn, saveBtn]];
    acts.spacing = 6;
    acts.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:nameLbl];
    [card addSubview:descLbl];
    [card addSubview:acts];

    [NSLayoutConstraint activateConstraints:@[
        [nameLbl.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [nameLbl.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [nameLbl.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [descLbl.topAnchor constraintEqualToAnchor:nameLbl.bottomAnchor constant:4],
        [descLbl.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [descLbl.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [acts.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [acts.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [acts.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [acts.heightAnchor constraintEqualToConstant:36]
    ]];

    return card;
}

- (void)openHubViewer:(UIButton *)sender {
    NSDictionary *it = self.hubScripts[sender.tag];
    self.viewingScript = it;
    self.viewerTitleLabel.text = it[@"name"];
    self.viewerCodeView.attributedText = highlightLuaSource(it[@"code"], self.syntaxHighlight, 12.5);
    BOOL have = [self isScriptSaved:it[@"id"]];
    [self.viewerSaveBtn setTitle:(have ? @"Saved" : @"Save") forState:UIControlStateNormal];

    self.viewerModal.hidden = NO;
    self.viewerModal.alpha = 0;
    self.viewerCard.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6 options:0 animations:^{
        self.viewerModal.alpha = 1;
        self.viewerCard.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)closeViewer {
    [UIView animateWithDuration:0.18 animations:^{
        self.viewerModal.alpha = 0;
        self.viewerCard.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL finished) {
        self.viewerModal.hidden = YES;
    }];
}

- (void)saveViewerScript {
    if (!self.viewingScript) return;
    if (![self isScriptSaved:self.viewingScript[@"id"]]) {
        [self.savedScripts insertObject:[@{@"id": self.viewingScript[@"id"], @"name": self.viewingScript[@"name"], @"code": self.viewingScript[@"code"]} mutableCopy] atIndex:0];
        [self persistSavedScripts];
        [self rebuildHomeList];
        [self rebuildHubGrid];
    }
    [self.viewerSaveBtn setTitle:@"Saved" forState:UIControlStateNormal];
    [self showToast:@"Saved to Home"];
}

- (void)runViewerScript {
    if (!self.viewingScript) return;
    [self executeSource:self.viewingScript[@"code"]];
}

- (void)runHubScript:(UIButton *)sender {
    NSDictionary *it = self.hubScripts[sender.tag];
    [self executeSource:it[@"code"]];
}

- (void)saveHubScript:(UIButton *)sender {
    NSDictionary *it = self.hubScripts[sender.tag];
    if (![self isScriptSaved:it[@"id"]]) {
        [self.savedScripts insertObject:[@{@"id": it[@"id"], @"name": it[@"name"], @"code": it[@"code"]} mutableCopy] atIndex:0];
        [self persistSavedScripts];
        [self rebuildHomeList];
        [self rebuildHubGrid];
        [self showToast:@"Saved to Home"];
    }
}

- (void)executeSource:(NSString *)source {
    if (self.onRunScript) {
        self.onRunScript(source ?: @"");
    } else {
        NSLog(@"[Aetheric] Execute: %@", source);
    }
}

- (void)runExecutor {
    if (self.executeFromClipboardMode) {
        [self executeFromClipboardNow];
        return;
    }
    [self executeSource:self.executorTextView.text];
}

- (void)executeFromClipboardNow {
    NSString *clip = [UIPasteboard generalPasteboard].string;
    if (!clip || [clip stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        [self showToast:@"Clipboard is empty"];
        return;
    }
    [self executeSource:clip];
}

- (void)pasteExecutor {
    NSString *clip = [UIPasteboard generalPasteboard].string;
    if (clip) {
        self.executorTextView.attributedText = highlightLuaSource(clip, self.syntaxHighlight, 13.5);
        [self updateExecutorEditor];
        [self showToast:@"Pasted"];
    }
}

- (void)copyExecutor {
    [UIPasteboard generalPasteboard].string = self.executorTextView.text ?: @"";
    [self showToast:@"Copied"];
}

- (void)saveExecutorToHome {
    self.sheetCodeView.text = self.executorTextView.text ?: @"";
    [self openNewScriptSheet];
}

- (void)clearExecutor {
    self.executorTextView.text = @"";
    [self updateExecutorEditor];
    [self showToast:@"Cleared"];
}

- (void)updateExecutorEditor {
    NSString *t = self.executorTextView.text ?: @"";
    NSArray *linesArr = t.length > 0 ? [t componentsSeparatedByString:@"\n"] : @[@""];
    NSUInteger lineCount = t.length > 0 ? linesArr.count : 1;

    NSMutableString *nums = [NSMutableString string];
    for (NSUInteger i = 1; i <= lineCount; i++) {
        [nums appendFormat:@"%lu%s", (unsigned long)i, (i < lineCount ? "\n" : "")];
    }
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 3.0;
    para.alignment = NSTextAlignmentRight;
    self.lineNumbersView.attributedText = [[NSAttributedString alloc] initWithString:nums attributes:@{
        NSFontAttributeName: [UIFont monospacedSystemFontOfSize:13.5 weight:UIFontWeightRegular],
        NSForegroundColorAttributeName: [UIColor colorWithRed:0.35 green:0.35 blue:0.40 alpha:1.0],
        NSParagraphStyleAttributeName: para
    }];

    self.executorStatLabel.text = [NSString stringWithFormat:@"Lua · %lu lines · %lu chars", (unsigned long)(t.length > 0 ? lineCount : 0), (unsigned long)t.length];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView == self.executorTextView) {
        self.lineNumbersView.contentOffset = CGPointMake(0, scrollView.contentOffset.y);
    }
}

- (BOOL)textView:(UITextView *)textView shouldChangeTextInRange:(NSRange)range replacementText:(NSString *)text {
    if (textView == self.executorTextView && [text isEqualToString:@"\n"]) {
        NSString *src = textView.text ?: @"";
        NSRange lineRange = [src lineRangeForRange:NSMakeRange(range.location, 0)];
        NSString *curLine = [src substringWithRange:NSMakeRange(lineRange.location, range.location - lineRange.location)];

        NSMutableString *indent = [NSMutableString string];
        for (NSUInteger i = 0; i < curLine.length; i++) {
            unichar ch = [curLine characterAtIndex:i];
            if (ch == ' ' || ch == '\t') {
                [indent appendFormat:@"%C", ch];
            } else {
                break;
            }
        }
        NSString *trimmed = [curLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed hasSuffix:@"then"] || [trimmed hasSuffix:@"do"] || [trimmed hasSuffix:@"else"] || [trimmed hasSuffix:@"repeat"] || [trimmed hasSuffix:@"{"] || [trimmed hasSuffix:@")"] && [trimmed containsString:@"function"]) {
            [indent appendString:@"  "];
        }

        NSString *insert = [@"\n" stringByAppendingString:indent];
        NSMutableString *updated = [src mutableCopy];
        [updated replaceCharactersInRange:range withString:insert];
        textView.attributedText = highlightLuaSource(updated, self.syntaxHighlight, 13.5);
        textView.selectedRange = NSMakeRange(range.location + insert.length, 0);
        [self updateExecutorEditor];
        return NO;
    }
    return YES;
}

- (void)textViewDidChange:(UITextView *)textView {
    if (textView == self.executorTextView) {
        NSRange sel = textView.selectedRange;
        textView.attributedText = highlightLuaSource(textView.text, self.syntaxHighlight, 13.5);
        textView.selectedRange = sel;
        [self updateExecutorEditor];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

@end

@implementation ModMenuManager

static ModMenuWindow *_overlayWindow = nil;
static ModMenuViewController *_menuVC = nil;
static void (^_onRunHandler)(NSString *) = nil;

+ (void)setOnRunScript:(void (^)(NSString *))handler {
    _onRunHandler = [handler copy];
    if (_menuVC) {
        _menuVC.onRunScript = _onRunHandler;
    }
}

+ (void)showToast:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_menuVC) {
            [_menuVC showToast:message];
        }
    });
}

+ (void)appendLog:(NSString *)message {
    if (!message || message.length == 0) {
        return;
    }
    NSString *line = [NSString stringWithFormat:@"[%@] %@", ovrTimestampString(), message];
    NSLog(@"[Aetheric] %@", message);
    @synchronized (ovrLogBuffer()) {
        [ovrLogBuffer() addObject:line];
        if (ovrLogBuffer().count > 400) {
            [ovrLogBuffer() removeObjectAtIndex:0];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_menuVC) {
            [_menuVC refreshLogsView];
        }
    });
}

+ (void)appendRobloxLog:(NSString *)message {
    if (!message || message.length == 0) {
        return;
    }
    NSString *line = [NSString stringWithFormat:@"[%@] %@", ovrTimestampString(), message];
    @synchronized (ovrRobloxLogBuffer()) {
        [ovrRobloxLogBuffer() addObject:line];
        if (ovrRobloxLogBuffer().count > 400) {
            [ovrRobloxLogBuffer() removeObjectAtIndex:0];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_menuVC) {
            [_menuVC refreshLogsView];
        }
    });
}

+ (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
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
    if (_overlayWindow != nil) {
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
        _overlayWindow.hidden = NO;
    } @catch (NSException *ex) {
        NSString *log = [NSString stringWithFormat:@"setup exception: %@ | %@\n%@\n", ex.name, ex.reason, ex.callStackSymbols];
        NSLog(@"[Aetheric] %@", log);
        [[AethericVirtualFS shared] writeText:log atRelativePath:@"workspace/crash.log" error:nil];
    }
}

+ (void)showMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self ensureOverlayWindow];
        [_menuVC showMenuAnimated];
    });
}

+ (void)hideMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        [_menuVC hideToLogo];
    });
}

+ (void)toggleMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_menuVC.exited || _menuVC.menuHidden) {
            [_menuVC reopenFromLogo];
        } else {
            [_menuVC hideToLogo];
        }
    });
}

+ (void)unloadMenu {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_overlayWindow) {
            _overlayWindow.hidden = YES;
            _overlayWindow.rootViewController = nil;
            _overlayWindow = nil;
            _menuVC = nil;
        }
    });
}

@end
