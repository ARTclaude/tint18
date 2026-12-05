// Tint18 — Tweak.x (v1.0)
// Тонировка иконок (тёмные / светлые / цветные), плавающая кнопка «T» с панелью,
// скрытие подписей под иконками и крупные иконки (не больше +10%, строго квадрат).
// Rootless, iOS 15.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <notify.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

extern void MSHookMessageEx(Class cls, SEL sel, IMP hook, IMP *old);

static NSString * const kT18NotifyName = @"com.tint18.prefs/changed";

static int  gNotifyToken = -1;
static int  gPrefsVersion = 1;
static BOOL gFixingFrame = NO;

typedef struct {
    BOOL      enabled;
    NSString *iconStyle;   // none | dark | light | color
    NSString *tintColor;   // #RRGGBB
    BOOL      hideLabels;
    BOOL      bigIcons;
} T18Prefs;

static T18Prefs gPrefs;

static void *kOrigImageKey  = &kOrigImageKey;
static void *kProcImageKey  = &kProcImageKey;
static void *kAppliedVerKey = &kAppliedVerKey;
static void *kOrigFrameKey  = &kOrigFrameKey;
static void *kWasHiddenKey  = &kWasHiddenKey;

// ---------- Пути и настройки ----------

static NSArray *t18PrefPaths(void) {
    return @[
        @"/var/jb/var/mobile/Library/Preferences/com.tint18.prefs.plist",
        @"/var/mobile/Library/Preferences/com.tint18.prefs.plist"
    ];
}

static void t18LoadPrefs(void) {
    gPrefs.enabled    = YES;
    gPrefs.iconStyle  = @"none";
    gPrefs.tintColor  = @"#FF5500";
    gPrefs.hideLabels = NO;
    gPrefs.bigIcons   = NO;

    for (NSString *path in t18PrefPaths()) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if (!d) continue;
        gPrefs.enabled    = [d[@"enabled"] boolValue];
        id style = d[@"iconStyle"];
        if ([style isKindOfClass:[NSString class]]) gPrefs.iconStyle = style;
        id tint = d[@"tintColor"];
        if ([tint isKindOfClass:[NSString class]]) gPrefs.tintColor = tint;
        gPrefs.hideLabels = [d[@"hideLabels"] boolValue];
        gPrefs.bigIcons   = [d[@"bigIcons"] boolValue];
        break;
    }
}

static void t18SaveAll(void) {
    NSDictionary *d = @{
        @"enabled"    : @(gPrefs.enabled),
        @"iconStyle"  : (gPrefs.iconStyle ?: @"none"),
        @"tintColor"  : (gPrefs.tintColor ?: @"#FF5500"),
        @"hideLabels" : @(gPrefs.hideLabels),
        @"bigIcons"   : @(gPrefs.bigIcons)
    };
    for (NSString *path in t18PrefPaths()) {
        if ([d writeToFile:path atomically:YES]) break;
    }
    // Уведомление отправляем с задержкой: файл гарантированно уже записан,
    // когда SpringBoard его перечитает.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        notify_post(kT18NotifyName.UTF8String);
    });
}

static void t18ReloadPrefs(void) {
    gPrefsVersion++;
    t18LoadPrefs();
}

// ---------- Цвета и дефолтные списки ----------

static UIColor *t18ColorFromString(NSString *hex) {
    if (!hex || hex.length != 7 || ![hex hasPrefix:@"#"]) {
        return [UIColor colorWithRed:1.0 green:0.33 blue:0.0 alpha:1.0];
    }
    NSScanner *scan = [NSScanner scannerWithString:hex];
    [scan setScanLocation:1];
    unsigned int rgb = 0;
    if (![scan scanHexInt:&rgb]) {
        return [UIColor colorWithRed:1.0 green:0.33 blue:0.0 alpha:1.0];
    }
    CGFloat r = ((rgb >> 16) & 0xFF) / 255.0;
    CGFloat g = ((rgb >> 8)  & 0xFF) / 255.0;
    CGFloat b = ( rgb        & 0xFF) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}

static NSArray *t18Palette(void) {
    static NSArray *list = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        list = [@[@"#FF5500", @"#FFB300", @"#33CC66", @"#00A8FF",
                  @"#5A5AFF", @"#AA55FF", @"#FF55A8", @"#FF3B30"] copy];
    });
    return list;
}

static NSArray *t18StyleValues(void) {
    static NSArray *list = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        list = [@[@"none", @"dark", @"light", @"color"] copy];
    });
    return list;
}

static NSArray *t18StyleTitles(void) {
    static NSArray *list = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        list = [@[@"Выкл", @"Тёмные", @"Светлые", @"Цвет"] copy];
    });
    return list;
}

// ---------- Картинка иконки ----------

static SEL gImageSel = nil;

static SEL t18ImageSelector(Class cls) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (cls) {
            NSArray *names = @[@"displayedImage", @"iconImage", @"currentImage",
                               @"_image", @"image", @"lastIconImage"];
            for (NSString *n in names) {
                SEL s = NSSelectorFromString(n);
                if ([cls instancesRespondToSelector:s]) { gImageSel = s; break; }
            }
        }
        if (!gImageSel) gImageSel = NSSelectorFromString(@"");
    });
    return gImageSel;
}

static UIImage *t18GetImage(id view) {
    if (!view) return nil;
    SEL s = t18ImageSelector([view class]);
    if (!s || NSStringFromSelector(s).length == 0) return nil;
    if (![view respondsToSelector:s]) return nil;
    @try {
        IMP imp = [view methodForSelector:s];
        if (!imp) return nil;
        UIImage *(*fn)(id, SEL) = (UIImage *(*)(id, SEL))imp;
        return fn(view, s);
    } @catch (NSException *e) {
        return nil;
    }
}

static BOOL t18SetImage(id view, UIImage *img) {
    if (!view) return NO;
    SEL getter = t18ImageSelector([view class]);
    if (!getter) return NO;
    NSString *n = NSStringFromSelector(getter);
    if (n.length == 0) return NO;
    NSString *cap = [[n substringToIndex:1] uppercaseString];
    NSString *setterName = [NSString stringWithFormat:@"set%@%@:", cap, [n substringFromIndex:1]];
    SEL setter = NSSelectorFromString(setterName);
    if (![view respondsToSelector:setter]) return NO;
    @try {
        void (*msg)(id, SEL, UIImage *) = (void (*)(id, SEL, UIImage *))objc_msgSend;
        msg(view, setter, img);
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

static UIImage *t18ProcessImage(UIImage *image) {
    if (!image || !image.CGImage) return nil;
    CGFloat w = image.size.width * image.scale;
    CGFloat h = image.size.height * image.scale;
    if (w < 1 || h < 1) return nil;

    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;

    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image.CGImage);

    NSString *style = gPrefs.iconStyle ?: @"none";

    if ([style isEqualToString:@"dark"]) {
        CGContextSetBlendMode(ctx, kCGBlendModeSaturation);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:1.0].CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
        CGContextSetBlendMode(ctx, kCGBlendModeOverlay);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:0.55].CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    } else if ([style isEqualToString:@"light"]) {
        CGContextSetBlendMode(ctx, kCGBlendModeSaturation);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.5 alpha:1.0].CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
        CGContextSetBlendMode(ctx, kCGBlendModeOverlay);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.55].CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    } else if ([style isEqualToString:@"color"]) {
        UIColor *c = t18ColorFromString(gPrefs.tintColor);
        CGContextSetBlendMode(ctx, kCGBlendModeSaturation);
        CGContextSetFillColorWithColor(ctx, c.CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetAlpha(ctx, 0.55);
        CGContextSetFillColorWithColor(ctx, c.CGColor);
        CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
        CGContextSetAlpha(ctx, 1.0);
    }

    CGImageRef cg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!cg) return nil;
    UIImage *out = [UIImage imageWithCGImage:cg scale:image.scale orientation:image.imageOrientation];
    CGImageRelease(cg);
    return out;
}

static UIImage *t18ProcessedFor(id view, UIImage *orig) {
    NSNumber *ver = objc_getAssociatedObject(view, kAppliedVerKey);
    UIImage *cached = objc_getAssociatedObject(view, kProcImageKey);
    if (cached && ver && ver.intValue == gPrefsVersion) return cached;
    UIImage *proc = t18ProcessImage(orig);
    if (proc) {
        objc_setAssociatedObject(view, kProcImageKey, proc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kAppliedVerKey, @(gPrefsVersion), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return proc;
}

// ---------- Применение к иконке ----------

static void t18TintIcon(id view) {
    NSString *style = gPrefs.iconStyle ?: @"none";
    BOOL off = !gPrefs.enabled || [style isEqualToString:@"none"];

    if (off) {
        UIImage *orig = objc_getAssociatedObject(view, kOrigImageKey);
        if (orig) {
            t18SetImage(view, orig);
            objc_setAssociatedObject(view, kOrigImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(view, kProcImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(view, kAppliedVerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    UIImage *current = t18GetImage(view);
    if (!current) return;

    UIImage *orig = objc_getAssociatedObject(view, kOrigImageKey);
    if (!orig) {
        orig = current;
        objc_setAssociatedObject(view, kOrigImageKey, orig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (orig.CGImage == current.CGImage) {
        // сейчас стоит оригинал — окрасим
    } else {
        NSNumber *ver = objc_getAssociatedObject(view, kAppliedVerKey);
        if (ver && ver.intValue == gPrefsVersion) return; // уже окрашено актуальной версией
    }

    UIImage *proc = t18ProcessedFor(view, orig);
    if (proc) t18SetImage(view, proc);
}

static void t18BigIconFrame(id view) {
    UIView *v = view;
    if (!v) return;
    NSValue *origV = objc_getAssociatedObject(view, kOrigFrameKey);

    if (!gPrefs.enabled || !gPrefs.bigIcons) {
        if (origV) {
            CGRect r0 = origV.CGRectValue;
            if (!CGRectEqualToRect(r0, v.frame)) {
                gFixingFrame = YES;
                [UIView performWithoutAnimation:^{ v.frame = r0; }];
                gFixingFrame = NO;
            }
            objc_setAssociatedObject(view, kOrigFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    CGRect f = v.frame;
    if (!origV) {
        origV = [NSValue valueWithCGRect:f];
        objc_setAssociatedObject(view, kOrigFrameKey, origV, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGRect r0 = origV.CGRectValue;
    CGFloat baseSide = MIN(r0.size.width, r0.size.height);
    if (baseSide <= 0) return;

    CGFloat side = MAX(f.size.width, f.size.height);
    CGFloat target = baseSide * 1.10;
    if (fabs(side - target) < 0.5 && fabs(f.size.width - f.size.height) < 0.5) return;

    CGFloat newSide = target;
    CGRect nf = f;
    nf.size = CGSizeMake(newSide, newSide);
    nf.origin.x -= (newSide - f.size.width)  / 2.0;
    nf.origin.y -= (newSide - f.size.height) / 2.0;

    gFixingFrame = YES;
    [UIView performWithoutAnimation:^{ v.frame = nf; }];
    gFixingFrame = NO;
}

static void t18HideLabelView(id label, BOOL hide) {
    UIView *l = label;
    if (!l) return;
    NSNumber *flag = objc_getAssociatedObject(label, kWasHiddenKey);

    if (hide) {
        if (l.alpha > 0.01) {
            [l setAlpha:0.0];
            objc_setAssociatedObject(label, kWasHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } else {
        if (flag.boolValue) {
            [l setAlpha:1.0];
            objc_setAssociatedObject(label, kWasHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void t18HideLabelsNear(id iconView) {
    UIView *icon = iconView;
    if (!icon) return;
    UIView *parent = icon.superview;
    if (!parent) return;
    BOOL hide = gPrefs.enabled && gPrefs.hideLabels;
    CGRect ir = icon.frame;
    for (UIView *sib in [parent.subviews copy]) {
        if (sib == icon) continue;
        NSString *cls = NSStringFromClass(sib.class);
        if (!cls || ![cls containsString:@"Label"]) continue;
        CGRect sr = sib.frame;
        BOOL below = CGRectGetMidY(sr) >= CGRectGetMidY(ir);
        BOOL overX = (CGRectGetMidX(sr) >= CGRectGetMinX(ir) - 40 && CGRectGetMidX(sr) <= CGRectGetMaxX(ir) + 40);
        if (below && overX) t18HideLabelView(sib, hide);
    }
}

static void t18IconLayout(id view) {
    if (gFixingFrame) return;
    @try {
        t18TintIcon(view);
        t18BigIconFrame(view);
        t18HideLabelsNear(view);
    } @catch (NSException *e) { }
}

// ---------- Обход всех окон ----------

static void t18ApplyInView(UIView *view) {
    if (!view) return;
    @try {
        Class iconCls = NSClassFromString(@"SBIconImageView");
        if (iconCls && [view isKindOfClass:iconCls]) {
            t18IconLayout(view);
        } else {
            NSString *cls = NSStringFromClass(view.class);
            if (cls && [cls containsString:@"SBIconLabel"]) {
                t18HideLabelView(view, gPrefs.enabled && gPrefs.hideLabels);
            }
        }
    } @catch (NSException *e) { }
    for (UIView *sub in [view.subviews copy]) t18ApplyInView(sub);
}

static void t18ApplyAllNow(void) {
    @try {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            t18ApplyInView(w);
        }
    } @catch (NSException *e) { }
}

static void t18ApplyAllSoon(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ t18ApplyAllNow(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ t18ApplyAllNow(); });
}

// ---------- Панель ----------

@interface T18HostView : UIView
@end

@implementation T18HostView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    for (UIView *sub in self.subviews) {
        if (sub.hidden || sub.alpha < 0.05) continue;
        CGPoint p = [self convertPoint:point toView:sub];
        if ([sub pointInside:p withEvent:event]) return sub;
    }
    return nil;
}
@end

@interface T18PanelController : UIViewController
+ (instancetype)shared;
- (void)installIfNeeded;
- (void)refreshState;
- (void)togglePanel;
@end

@implementation T18PanelController {
    UIWindow           *_window;
    UIButton           *_fab;
    UIView             *_panel;
    UISwitch           *_swEnabled;
    UISwitch           *_swLabels;
    UISwitch           *_swBig;
    UISegmentedControl *_segStyle;
    NSMutableArray     *_colorButtons;
}

+ (instancetype)shared {
    static T18PanelController *c = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [[self alloc] init]; });
    return c;
}

- (void)installIfNeeded {
    if (_window) return;
    @try {
        UIWindowScene *scene = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]]) { scene = (UIWindowScene *)s; break; }
        }
        if (!scene) return;

        CGFloat panelW = 240, panelH = 348;
        CGRect screen = scene.screen.bounds;
        CGFloat y = (screen.size.height - panelH) / 2.0;
        _window = [[UIWindow alloc] initWithFrame:CGRectMake(0, y, panelW, panelH)];
        _window.windowScene = scene;
        _window.windowLevel = UIWindowLevelAlert + 100.0;
        _window.backgroundColor = [UIColor clearColor];

        T18HostView *host = [[T18HostView alloc] initWithFrame:CGRectMake(0, 0, panelW, panelH)];
        host.backgroundColor = [UIColor clearColor];

        UIViewController *vc = [[UIViewController alloc] init];
        vc.view = host;
        _window.rootViewController = vc;

        _colorButtons = [NSMutableArray array];

        UIButton *fab = [UIButton buttonWithType:UIButtonTypeSystem];
        fab.frame = CGRectMake(0, 0, 28, 28);
        fab.layer.cornerRadius = 14;
        fab.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.85];
        [fab setTitle:@"T" forState:UIControlStateNormal];
        [fab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        fab.titleLabel.font = [UIFont boldSystemFontOfSize:16];
        [fab addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:fab];
        _fab = fab;

        UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(30, 0, panelW - 30, panelH)];
        panel.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.96];
        panel.layer.cornerRadius = 14;
        panel.hidden = YES;
        [host addSubview:panel];
        _panel = panel;

        CGFloat w = panel.frame.size.width;

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, w - 24, 20)];
        title.text = @"Tint18";
        title.textColor = UIColor.whiteColor;
        title.font = [UIFont boldSystemFontOfSize:15];
        [panel addSubview:title];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.frame = CGRectMake(w - 34, 6, 28, 24);
        [close setTitle:@"×" forState:UIControlStateNormal];
        [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [close addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:close];

        CGFloat rowY = 36;
        _swEnabled = [[UISwitch alloc] initWithFrame:CGRectMake(w - 56, rowY, 51, 31)];
        [_swEnabled addTarget:self action:@selector(toggleEnabled:) forControlEvents:UIControlEventValueChanged];
        [panel addSubview:_swEnabled];
        UILabel *l1 = [[UILabel alloc] initWithFrame:CGRectMake(12, rowY + 4, w - 74, 22)];
        l1.text = @"Включено"; l1.textColor = UIColor.whiteColor; l1.font = [UIFont systemFontOfSize:13];
        [panel addSubview:l1];
        rowY += 40;

        _swLabels = [[UISwitch alloc] initWithFrame:CGRectMake(w - 56, rowY, 51, 31)];
        [_swLabels addTarget:self action:@selector(toggleLabels:) forControlEvents:UIControlEventValueChanged];
        [panel addSubview:_swLabels];
        UILabel *l2 = [[UILabel alloc] initWithFrame:CGRectMake(12, rowY + 4, w - 74, 22)];
        l2.text = @"Без подписей"; l2.textColor = UIColor.whiteColor; l2.font = [UIFont systemFontOfSize:13];
        [panel addSubview:l2];
        rowY += 40;

        _swBig = [[UISwitch alloc] initWithFrame:CGRectMake(w - 56, rowY, 51, 31)];
        [_swBig addTarget:self action:@selector(toggleBig:) forControlEvents:UIControlEventValueChanged];
        [panel addSubview:_swBig];
        UILabel *l3 = [[UILabel alloc] initWithFrame:CGRectMake(12, rowY + 4, w - 74, 22)];
        l3.text = @"Крупные иконки"; l3.textColor = UIColor.whiteColor; l3.font = [UIFont systemFontOfSize:13];
        [panel addSubview:l3];
        rowY += 44;

        _segStyle = [[UISegmentedControl alloc] initWithItems:t18StyleTitles()];
        _segStyle.frame = CGRectMake(12, rowY, w - 24, 30);
        [_segStyle addTarget:self action:@selector(styleChanged:) forControlEvents:UIControlEventValueChanged];
        [panel addSubview:_segStyle];
        rowY += 44;

        UILabel *l4 = [[UILabel alloc] initWithFrame:CGRectMake(12, rowY, w - 24, 18)];
        l4.text = @"Цвет"; l4.textColor = UIColor.whiteColor; l4.font = [UIFont systemFontOfSize:12];
        [panel addSubview:l4];
        rowY += 22;

        NSArray *palette = t18Palette();
        CGFloat bw = 42, bh = 30, gap = 8;
        for (NSUInteger i = 0; i < palette.count; i++) {
            CGFloat bx = 12 + (i % 4) * (bw + gap);
            CGFloat by = rowY + (i / 4) * (bh + gap);
            UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.frame = CGRectMake(bx, by, bw, bh);
            b.layer.cornerRadius = 8;
            b.backgroundColor = t18ColorFromString(palette[i]);
            b.accessibilityIdentifier = palette[i];
            b.layer.borderWidth = 2;
            b.layer.borderColor = UIColor.clearColor.CGColor;
            [b addTarget:self action:@selector(colorTapped:) forControlEvents:UIControlEventTouchUpInside];
            [panel addSubview:b];
            [_colorButtons addObject:b];
        }

        _window.hidden = NO;
        [self refreshState];
    } @catch (NSException *e) {
        _window = nil;
    }
}

- (void)refreshState {
    if (!_swEnabled) return;
    [_swEnabled setOn:gPrefs.enabled animated:NO];
    [_swLabels setOn:gPrefs.hideLabels animated:NO];
    [_swBig setOn:gPrefs.bigIcons animated:NO];
    NSUInteger idx = [t18StyleValues() indexOfObject:(gPrefs.iconStyle ?: @"none")];
    if (idx == NSNotFound) idx = 0;
    [_segStyle setSelectedSegmentIndex:idx];
    NSString *cur = (gPrefs.tintColor ?: @"#FF5500");
    for (UIButton *b in _colorButtons) {
        b.layer.borderColor = [b.accessibilityIdentifier isEqualToString:cur]
            ? UIColor.whiteColor.CGColor : UIColor.clearColor.CGColor;
    }
}

- (void)togglePanel {
    BOOL open = _panel.hidden;
    _panel.hidden = NO;
    _panel.alpha = open ? 0.0 : 1.0;
    [UIView animateWithDuration:0.18 animations:^{
        _panel.alpha = open ? 1.0 : 0.0;
    } completion:^(BOOL done) {
        if (!open) _panel.hidden = YES;
    }];
}

- (void)applyAndSave {
    t18SaveAll();
    t18ApplyAllSoon();
}

- (void)toggleEnabled:(UISwitch *)sw { gPrefs.enabled = sw.on; [self applyAndSave]; }
- (void)toggleLabels:(UISwitch *)sw { gPrefs.hideLabels = sw.on; [self applyAndSave]; }
- (void)toggleBig:(UISwitch *)sw    { gPrefs.bigIcons = sw.on; [self applyAndSave]; }

- (void)styleChanged:(UISegmentedControl *)seg {
    NSUInteger i = seg.selectedSegmentIndex;
    if (i < t18StyleValues().count) gPrefs.iconStyle = t18StyleValues()[i];
    [self applyAndSave];
}

- (void)colorTapped:(UIButton *)btn {
    gPrefs.tintColor = btn.accessibilityIdentifier;
    [self applyAndSave];
    [self refreshState];
}

@end

// ---------- Хук подписей (класс подбирается в рантайме) ----------

static void (*t18_origLabelLayout)(id, SEL) = NULL;

static void t18LabelHook(id self, SEL _cmd) {
    if (t18_origLabelLayout) t18_origLabelLayout(self, _cmd);
    @try {
        t18HideLabelView(self, gPrefs.enabled && gPrefs.hideLabels);
    } @catch (NSException *e) { }
}

static void t18InstallLabelHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    for (NSString *n in @[@"SBIconLabelView", @"SBIconLabel"]) {
        Class cls = NSClassFromString(n);
        if (!cls) continue;
        SEL sel = @selector(layoutSubviews);
        if (![cls instancesRespondToSelector:sel]) continue;
        MSHookMessageEx(cls, sel, (IMP)t18LabelHook, (IMP *)&t18_origLabelLayout);
    }
}

// ---------- Logos ----------

%hook SBIconImageView
- (void)layoutSubviews {
    %orig;
    t18IconLayout(self);
}
%end

%ctor {
    @autoreleasepool {
        t18LoadPrefs();
        %init;

        int token = -1;
        notify_register_dispatch(kT18NotifyName.UTF8String, &token, dispatch_get_main_queue(), ^(int t) {
            t18ReloadPrefs();
            [[T18PanelController shared] refreshState];
            t18ApplyAllSoon();
        });
        gNotifyToken = token;

        // Панель и хук подписей — после того как интерфейс SpringBoard собран.
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
            object:nil queue:nil
            usingBlock:^(NSNotification *note) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [[T18PanelController shared] installIfNeeded];
                    t18InstallLabelHook();
                });
            }];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [[T18PanelController shared] installIfNeeded];
            t18InstallLabelHook();
        });
    }
}

#pragma clang diagnostic pop
