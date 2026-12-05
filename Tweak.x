// Tint18 v0.9.1 — возврат к рабочей основе + фикс растяжения и выключения
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <math.h>
#import <stdio.h>

extern void MSHookMessageEx(Class cls, SEL sel, IMP hook, IMP *old);

static NSString *const kPrefsPath = @"/var/jb/var/mobile/Library/Preferences/com.tint18.prefs.plist";
static NSString *const kNotify = @"com.tint18.changed";

// 0 = обычные, 1 = тёмные, 2 = тонированные
static int gStyle = 0;
static NSString *gColorHex = @"#7A5CFF";
static BOOL gEnabled = YES;
static BOOL gHideLabels = NO;
static BOOL gBigIcons = NO;

static BOOL gFixingFrame = NO;
static SEL gImageSel = NULL;
static NSMutableDictionary *gCache = nil;
static int gNotifyToken = 0;
static const void *kOrigFrameKey = &kOrigFrameKey;

static void t18LoadSettings(void);
static void t18Refresh(void);
static void t18RefreshDelayed(void);

static void t18LoadSettings(void) {
    gEnabled = YES; gStyle = 0; gColorHex = @"#7A5CFF"; gHideLabels = NO; gBigIcons = NO;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kPrefsPath];
    if (d) {
        id e = [d objectForKey:@"enabled"];
        if (e) gEnabled = [e boolValue];
        id s = [d objectForKey:@"style"];
        if (s) gStyle = [s intValue];
        id c = [d objectForKey:@"color"];
        if ([c isKindOfClass:[NSString class]]) gColorHex = c;
        id h = [d objectForKey:@"hideLabels"];
        if (h) gHideLabels = [h boolValue];
        id b = [d objectForKey:@"bigIcons"];
        if (b) gBigIcons = [b boolValue];
    }
    if (gStyle < 0 || gStyle > 2) gStyle = 0;
}

static UIColor *t18ColorFromHex(NSString *hex) {
    if (!hex || hex.length < 7) return [UIColor colorWithRed:0.48 green:0.36 blue:1.0 alpha:1.0];
    NSString *h = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (h.length != 6) return [UIColor colorWithRed:0.48 green:0.36 blue:1.0 alpha:1.0];
    unsigned int r = 0, g = 0, b = 0;
    sscanf([[h substringWithRange:NSMakeRange(0, 2)] UTF8String], "%x", &r);
    sscanf([[h substringWithRange:NSMakeRange(2, 2)] UTF8String], "%x", &g);
    sscanf([[h substringWithRange:NSMakeRange(4, 2)] UTF8String], "%x", &b);
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1.0];
}

static UIImage *t18Render(UIImage *src) {
    if (!src || gStyle == 0) return src;
    CGImageRef ref = src.CGImage;
    if (!ref) return src;
    NSString *key = [NSString stringWithFormat:@"cg-%lu", (unsigned long)ref];
    UIImage *cached = [gCache objectForKey:key];
    if (cached) return cached;
    CGFloat scale = src.scale > 0 ? src.scale : 1.0;
    CGFloat pw = src.size.width * scale;
    CGFloat ph = src.size.height * scale;
    if (pw < 1 || ph < 1) return src;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)pw, (size_t)ph, 8, 0, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return src;
    CGContextDrawImage(ctx, CGRectMake(0, 0, pw, ph), ref);
    // убрать цвет, оставить яркость
    CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextSetBlendMode(ctx, kCGBlendModeSaturation);
    CGContextFillRect(ctx, CGRectMake(0, 0, pw, ph));
    // наложить цвет только поверх непрозрачного
    CGContextSetBlendMode(ctx, kCGBlendModeSourceAtop);
    if (gStyle == 1) {
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.06 alpha:1.0].CGColor);
    } else {
        CGContextSetFillColorWithColor(ctx, t18ColorFromHex(gColorHex).CGColor);
    }
    CGContextFillRect(ctx, CGRectMake(0, 0, pw, ph));
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!out) return src;
    UIImage *img = [UIImage imageWithCGImage:out scale:scale orientation:UIImageOrientationUp];
    CGImageRelease(out);
    if (img) [gCache setObject:img forKey:key];
    return img ?: src;
}

// безопасный поиск картинки иконки: перебираем селекторы, ни один не зовём вслепую
static UIImage *t18GetImage(UIView *iconView) {
    if (!iconView) return nil;
    if (gImageSel) {
        if ((void *)gImageSel == (void *)@selector(t18_noneSel)) return nil;
        if ([iconView respondsToSelector:gImageSel]) {
            return ((UIImage *(*)(id, SEL))objc_msgSend)(iconView, gImageSel);
        }
        return nil;
    }
    NSArray<NSString *> *names = @[@"displayedImage", @"iconImage", @"currentImage", @"image"];
    for (NSString *n in names) {
        SEL s = NSSelectorFromString(n);
        if ([iconView respondsToSelector:s]) {
            gImageSel = s;
            return ((UIImage *(*)(id, SEL))objc_msgSend)(iconView, s);
        }
    }
    gImageSel = (SEL)@selector(t18_noneSel);
    return nil;
}

static void t18Walk(UIView *v, int depth) {
    if (!v || depth > 12) return;
    Class iconClass = NSClassFromString(@"SBIconImageView");
    if (iconClass && [v isKindOfClass:iconClass]) {
        [v setNeedsLayout];
        [v layoutIfNeeded];
        // страховка для подписей, если классовый хук не встал
        Class labelClass = NSClassFromString(@"SBIconLabel");
        if (!labelClass) labelClass = NSClassFromString(@"SBIconLabelView");
        for (UIView *c in v.subviews) {
            NSString *cn = NSStringFromClass([c class]);
            BOOL isLabel = (labelClass && [c isKindOfClass:labelClass]) ||
                           ([cn containsString:@"Label"] && [c isKindOfClass:[UILabel class]]);
            if (isLabel) {
                CGFloat a = (gEnabled && gHideLabels) ? 0.0 : 1.0;
                if (c.alpha != a) c.alpha = a;
            }
        }
    }
    for (UIView *c in v.subviews) t18Walk(c, depth + 1);
}

static void t18Refresh(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            for (UIWindow *w in [UIApplication sharedApplication].windows) {
                t18Walk(w, 0);
            }
        } @catch (NSException *e) { }
    });
}

static void t18RefreshDelayed(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ t18Refresh(); });
}

// вызывается из нашей страницы настроек после записи plist
__attribute__((unused)) static void SaveAll(void) {
    t18LoadSettings();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        notify_post(kNotify.UTF8String);
        t18Refresh();
        t18RefreshDelayed();
    });
}

static void (*t18_origLabelLayout)(id, SEL);

static void t18_labelLayout(id self, SEL _cmd) {
    @try {
        t18_origLabelLayout(self, _cmd);
        UIView *lbl = (UIView *)self;
        CGFloat a = (gEnabled && gHideLabels) ? 0.0 : 1.0;
        if (lbl.alpha != a) lbl.alpha = a;
    } @catch (NSException *e) { }
}

static void t18InstallLabelHook(void) {
    NSArray<NSString *> *names = @[@"SBIconLabel", @"SBIconLabelView"];
    for (NSString *n in names) {
        Class c = NSClassFromString(n);
        if (c) {
            MSHookMessageEx(c, @selector(layoutSubviews), (IMP)&t18_labelLayout, (IMP *)&t18_origLabelLayout);
            return;
        }
    }
}

%hook SBIconImageView
- (void)layoutSubviews {
    %orig;
    @try {
        if (gFixingFrame) return;
        UIView *selfView = (UIView *)self;
        UIImage *orig = t18GetImage(selfView);

        // окраска и восстановление исходной картинки
        if (gEnabled && gStyle != 0 && orig) {
            UIImage *r = t18Render(orig);
            if (r && r.CGImage && selfView.layer) {
                selfView.layer.contents = (__bridge id)r.CGImage;
                selfView.layer.contentsScale = r.scale > 0 ? r.scale : 1.0;
            }
        } else if (orig && selfView.layer) {
            selfView.layer.contents = (__bridge id)orig.CGImage;
        }

        // размер иконок при скрытых подписях — строго квадрат, без растяжения
        if (gEnabled && gHideLabels && gBigIcons) {
            NSValue *stored = objc_getAssociatedObject(self, kOrigFrameKey);
            if (!stored) {
                objc_setAssociatedObject(self, kOrigFrameKey,
                                         [NSValue valueWithCGRect:selfView.frame],
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CGRect f = selfView.frame;
            CGFloat side = MIN(f.size.width, f.size.height) * 1.10;
            if (side > 0) {
                CGRect nf = CGRectMake(f.origin.x - (side - f.size.width) / 2.0,
                                       f.origin.y - (side - f.size.height) / 2.0,
                                       side, side);
                gFixingFrame = YES;
                [UIView performWithoutAnimation:^{ selfView.frame = nf; }];
                gFixingFrame = NO;
            }
        } else {
            // вернуть исходный размер немедленно
            NSValue *stored = objc_getAssociatedObject(self, kOrigFrameKey);
            if (stored) {
                CGRect f = [stored CGRectValue];
                gFixingFrame = YES;
                [UIView performWithoutAnimation:^{ selfView.frame = f; }];
                gFixingFrame = NO;
                objc_setAssociatedObject(self, kOrigFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    } @catch (NSException *e) { }
}
%end

%ctor {
    @autoreleasepool {
        gCache = [NSMutableDictionary new];
        t18LoadSettings();
        t18InstallLabelHook();
        notify_register_dispatch(kNotify.UTF8String, &gNotifyToken,
                                 dispatch_get_main_queue(), ^(int token) {
            t18LoadSettings();
            t18Refresh();
            t18RefreshDelayed();
        });
    }
}
