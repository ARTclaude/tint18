// Tint18 v0.3 - стили иконок как в iOS 18: светлые / тёмные / тонированные
// Цель: SpringBoard, iOS 15.x, rootless (Dopamine / ElleKit)
// ВНИМАНИЕ: код не компилировался на устройстве и пока не проверен.
//
// Как это работает: берётся картинка иконки, определяется цвет фона
// (по четырём углам), всё что заметно отличается от фона считается «главной
// деталью» (глиф). Дальше фон заменяется на тёмный матовый, а глиф красится.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>

@interface SBIconImageView : UIView
@property (nonatomic, retain) UIImageView *t18Overlay;
@property (nonatomic, assign) BOOL t18Pending;
@property (nonatomic, assign) NSInteger t18Attempts;
- (UIImage *)displayedImage;
- (UIImage *)contentsImage;
@end

@interface SBIconView : UIView
@property (nonatomic, assign) BOOL t18HidLabel;
@end

static NSString *const kDomain = @"com.example.tint18";
static NSString *const kNotify = @"com.example.tint18/reload";

static BOOL gEnabled = YES;
static BOOL gHideLabels = NO;
static NSString *gStyle = @"dark";    // по умолчанию тёмные (совпадает с настройками)
static float gTintR = 0.31f;
static float gTintG = 0.64f;
static float gTintB = 1.00f;

static NSHashTable *gImageViews = nil;
static NSHashTable *gIconViews = nil;

static id CopyPref(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kDomain);
    return (__bridge_transfer id)v;
}

static BOOL ParseHex(NSString *hex, float *r, float *g, float *b) {
    NSString *s = [hex stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"# "]];
    unsigned int v = 0;
    if (s.length != 6 || ![[NSScanner scannerWithString:s] scanHexInt:&v]) return NO;
    *r = ((v >> 16) & 0xFF) / 255.0f;
    *g = ((v >> 8) & 0xFF) / 255.0f;
    *b = (v & 0xFF) / 255.0f;
    return YES;
}

static void LoadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    id en = CopyPref(@"enabled");
    gEnabled = [en respondsToSelector:@selector(boolValue)] ? [en boolValue] : YES;
    id hl = CopyPref(@"hideLabels");
    gHideLabels = [hl respondsToSelector:@selector(boolValue)] ? [hl boolValue] : NO;
    id st = CopyPref(@"style");
    gStyle = ([st isKindOfClass:[NSString class]] && [st length]) ? st : @"dark";
    id hex = CopyPref(@"tint");
    float r = 0.31f, g = 0.64f, b = 1.00f;
    if ([hex isKindOfClass:[NSString class]] && ParseHex(hex, &r, &g, &b)) {
        gTintR = r; gTintG = g; gTintB = b;
    } else {
        gTintR = 0.31f; gTintG = 0.64f; gTintB = 1.00f;
    }
}

static inline float Clamp01(float x) { return x < 0.0f ? 0.0f : (x > 1.0f ? 1.0f : x); }
static inline float Smooth(float e0, float e1, float x) {
    float t = Clamp01((x - e0) / (e1 - e0));
    return t * t * (3.0f - 2.0f * t);
}
static void FreePixels(void *info, const void *data, size_t size) { free((void *)data); }

static BOOL PatchColor(const uint8_t *px, int w, int h, int cx, int cy, float *outR, float *outG, float *outB) {
    float sumR = 0.0f, sumG = 0.0f, sumB = 0.0f;
    int n = 0;
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            int x = cx + dx, y = cy + dy;
            if (x < 0 || y < 0 || x >= w || y >= h) continue;
            const uint8_t *p = px + ((size_t)y * w + x) * 4;
            uint8_t alphaByte = *(p + 3);
            if (alphaByte < 200) continue;
            float a = alphaByte / 255.0f;
            sumR += (*(p + 0) / 255.0f) / a;
            sumG += (*(p + 1) / 255.0f) / a;
            sumB += (*(p + 2) / 255.0f) / a;
            n++;
        }
    }
    if (!n) return NO;
    *outR = Clamp01(sumR / n); *outG = Clamp01(sumG / n); *outB = Clamp01(sumB / n);
    return YES;
}

static UIImage *Stylize(UIImage *src) {
    CGImageRef cg = src.CGImage;
    if (!cg) return nil;
    int w = (int)CGImageGetWidth(cg), h = (int)CGImageGetHeight(cg);
    if (w < 16 || h < 16) return nil;
    size_t bpr = (size_t)w * 4;
    uint8_t *px = (uint8_t *)calloc((size_t)h * bpr, 1);
    if (!px) return nil;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, bpr, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault);
    if (!ctx) { CGColorSpaceRelease(cs); free(px); return nil; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);
    size_t opaque = 0, total = (size_t)w * h;
    for (size_t i = 0; i < total; i++) { if (*(px + i * 4 + 3) > 200) opaque++; }
    if (opaque < total * 0.4) { CGColorSpaceRelease(cs); free(px); return nil; }
    int ix = (int)(w * 0.14f), iy = (int)(h * 0.14f);
    float tlR, tlG, tlB, trR, trG, trB, blR, blG, blB, brR, brG, brB;
    if (!PatchColor(px, w, h, ix, iy, &tlR, &tlG, &tlB) ||
        !PatchColor(px, w, h, w - 1 - ix, iy, &trR, &trG, &trB) ||
        !PatchColor(px, w, h, ix, h - 1 - iy, &blR, &blG, &blB) ||
        !PatchColor(px, w, h, w - 1 - ix, h - 1 - iy, &brR, &brG, &brB)) {
        CGColorSpaceRelease(cs); free(px); return nil;
    }
    const float matteR = 0.11f, matteG = 0.11f, matteB = 0.12f;
    BOOL tinted = [gStyle isEqualToString:@"tinted"];
    for (int y = 0; y < h; y++) {
        float v = y / (float)(h - 1);
        for (int x = 0; x < w; x++) {
            float u = x / (float)(w - 1);
            float bgR = (tlR * (1 - u) + trR * u) * (1 - v) + (blR * (1 - u) + brR * u) * v;
            float bgG = (tlG * (1 - u) + trG * u) * (1 - v) + (blG * (1 - u) + brG * u) * v;
            float bgB = (tlB * (1 - u) + trB * u) * (1 - v) + (blB * (1 - u) + brB * u) * v;
            uint8_t *p = px + ((size_t)y * w + x) * 4;
            float a = *(p + 3) / 255.0f;
            float sR = a > 0.01f ? Clamp01((*(p + 0) / 255.0f) / a) : bgR;
            float sG = a > 0.01f ? Clamp01((*(p + 1) / 255.0f) / a) : bgG;
            float sB = a > 0.01f ? Clamp01((*(p + 2) / 255.0f) / a) : bgB;
            float cR = sR * a + bgR * (1 - a), cG = sG * a + bgG * (1 - a), cB = sB * a + bgB * (1 - a);
            float dr = cR - bgR, dg = cG - bgG, db = cB - bgB;
            float dist = sqrtf(dr * dr + dg * dg + db * db) * 0.57735f;
            float g = Smooth(0.14f, 0.42f, dist);
            float lumBg = 0.299f * bgR + 0.587f * bgG + 0.114f * bgB;
            // акцент = яркая версия цвета фона (тёмный стиль, как в iOS 18)
            float mx = fmaxf(bgR, fmaxf(bgG, bgB));
            float accR = mx > 0.01f ? Clamp01(bgR / mx * 0.95f) : bgR;
            float accG = mx > 0.01f ? Clamp01(bgG / mx * 0.95f) : bgG;
            float accB = mx > 0.01f ? Clamp01(bgB / mx * 0.95f) : bgB;
            float oR, oG, oB;
            if (tinted) {
                oR = matteR * (1 - g) + gTintR * g; oG = matteG * (1 - g) + gTintG * g; oB = matteB * (1 - g) + gTintB * g;
            } else if (lumBg > 0.62f) {
                // светлый фон -> тёмный матовый, деталь сохраняет свои цвета
                oR = matteR * (1 - g) + cR * g; oG = matteG * (1 - g) + cG * g; oB = matteB * (1 - g) + cB * g;
            } else if (lumBg > 0.12f) {
                // цветной фон -> тёмный матовый, деталь цветом бывшего фона
                oR = matteR * (1 - g) + accR * g; oG = matteG * (1 - g) + accG * g; oB = matteB * (1 - g) + accB * g;
            } else {
                oR = cR; oG = cG; oB = cB;
            }
            *(p + 0) = (uint8_t)(Clamp01(oR) * 255.0f + 0.5f);
            *(p + 1) = (uint8_t)(Clamp01(oG) * 255.0f + 0.5f);
            *(p + 2) = (uint8_t)(Clamp01(oB) * 255.0f + 0.5f);
            *(p + 3) = 255;
        }
    }
    CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, px, (size_t)h * bpr, FreePixels);
    CGImageRef img = CGImageCreate(w, h, 8, 32, bpr, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault, prov, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(prov); CGColorSpaceRelease(cs);
    if (!img) return nil;
    UIImage *result = [UIImage imageWithCGImage:img scale:src.scale orientation:UIImageOrientationUp];
    CGImageRelease(img);
    return result;
}

static BOOL ShouldHandle(UIView *v) {
    NSString *n = NSStringFromClass([v class]);
    for (NSString *bad in @[@"Folder", @"Clock", @"Calendar", @"Widget"]) { if ([n containsString:bad]) return NO; }
    return YES;
}
static BOOL WantsStyle(UIView *v) { return gEnabled && ![gStyle isEqualToString:@"light"] && ShouldHandle(v); }
static void Refresh(SBIconImageView *view);
static void Schedule(SBIconImageView *view, double delay) {
    if (!view || view.t18Pending) return;
    view.t18Pending = YES;
    __weak SBIconImageView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SBIconImageView *v = weakView; if (!v) return; v.t18Pending = NO; Refresh(v);
    });
}

// способ 1: взять готовую картинку иконки
static UIImage *GrabIconImage(SBIconImageView *view) {
    if ([view respondsToSelector:@selector(displayedImage)]) { UIImage *img = [view displayedImage]; if (img) return img; }
    if ([view respondsToSelector:@selector(contentsImage)]) { UIImage *img = [view contentsImage]; if (img) return img; }
    if (view.layer.contents) {
        CGImageRef cg = (__bridge CGImageRef)view.layer.contents;
        if (CFGetTypeID(cg) == CGImageGetTypeID()) return [UIImage imageWithCGImage:cg scale:[UIScreen mainScreen].scale orientation:UIImageOrientationUp];
    }
    return nil;
}

// способ 2 (запасной): отрисовать вид иконки без нашего слоя
static UIImage *RenderIconImage(SBIconImageView *view) {
    UIImageView *ov = view.t18Overlay;
    BOOL wasHidden = ov.hidden;
    if (ov) ov.hidden = YES;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size format:fmt];
    UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        [view.layer renderInContext:rc.CGContext];
    }];
    if (ov) ov.hidden = wasHidden;
    return img;
}

static void Refresh(SBIconImageView *view) {
    if (!view) return;
    UIImageView *ov = view.t18Overlay;
    if (!WantsStyle(view)) { if (ov) ov.hidden = YES; return; }
    CGSize sz = view.bounds.size;
    if (sz.width < 20 || sz.height < 20) { if (view.t18Attempts++ < 25) Schedule(view, 0.25); return; }
    UIImage *orig = GrabIconImage(view);
    if (!orig) orig = RenderIconImage(view);
    UIImage *styled = orig ? Stylize(orig) : nil;
    if (!styled) { if (view.t18Attempts++ < 25) Schedule(view, 0.25); return; }
    view.t18Attempts = 0;
    if (!ov) {
        ov = [[UIImageView alloc] initWithFrame:view.bounds];
        ov.userInteractionEnabled = NO; ov.layer.masksToBounds = YES; ov.layer.cornerCurve = kCACornerCurveContinuous;
        [view addSubview:ov]; view.t18Overlay = ov;
    }
    ov.frame = view.bounds; ov.layer.cornerRadius = view.bounds.size.width * 0.2237f; ov.image = styled; ov.hidden = NO;
    [view bringSubviewToFront:ov];
}

static UIView *LabelOf(UIView *iconView) {
    for (NSString *key in @[@"_labelView", @"_label"]) {
        @try { id v = [iconView valueForKey:key]; if ([v isKindOfClass:[UIView class]]) return v; } @catch (NSException *e) {}
    }
    return nil;
}
static void ApplyLabels(SBIconView *iconView) {
    UIView *label = LabelOf(iconView); if (!label) return;
    if (gEnabled && gHideLabels) { label.hidden = YES; iconView.t18HidLabel = YES; }
    else if (iconView.t18HidLabel) { label.hidden = NO; iconView.t18HidLabel = NO; }
}
static void OnReload(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LoadPrefs();
        for (SBIconImageView *v in [gImageViews allObjects]) { v.t18Attempts = 0; Refresh(v); }
        for (SBIconView *iv in [gIconViews allObjects]) { ApplyLabels(iv); [iv setNeedsLayout]; }
    });
}

// запоминаем «нормальный» размер иконки, пока подписи видимы
static CGFloat gIconW = 0.0f, gIconH = 0.0f;

%hook SBIconImageView

- (void)layoutSubviews {
    %orig;
    if (self.bounds.size.width < 20) return;
    if (!gImageViews) gImageViews = [NSHashTable weakObjectsHashTable];
    [gImageViews addObject:self];

    // фиксируем размер: при скрытых подписях не даём иконке разрастись
    if (!gHideLabels) {
        if (self.bounds.size.width > 10 && self.bounds.size.height > 10) {
            gIconW = self.bounds.size.width;
            gIconH = self.bounds.size.height;
        }
    } else if (gIconW > 0.0f && gIconH > 0.0f) {
        if (fabsf(self.bounds.size.width - gIconW) > 0.5f ||
            fabsf(self.bounds.size.height - gIconH) > 0.5f) {
            CGRect f = self.frame;
            f.size.width = gIconW;
            f.size.height = gIconH;
            self.frame = f;
        }
    }

    if (!self.t18Overlay) {
        UIImageView *ov = [[UIImageView alloc] initWithFrame:self.bounds];
        ov.userInteractionEnabled = NO;
        ov.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        ov.layer.cornerRadius = self.layer.cornerRadius;
        ov.layer.masksToBounds = YES;
        ov.contentMode = UIViewContentModeScaleToFill;
        [self addSubview:ov];
        self.t18Overlay = ov;
        self.t18Stamp = 0;
    }
    UIImage *cur = [self displayedImage];
    if (self.t18Stamp != gStamp || (NSInteger)cur != self.t18LastSrc) [self t18Reapply];
}


%hook SBIconView
%property (nonatomic, assign) BOOL t18HidLabel;
- (void)layoutSubviews { %orig; [gIconViews addObject:self]; ApplyLabels(self); }
%end

%ctor {
    gImageViews = [NSHashTable weakObjectsHashTable]; gIconViews = [NSHashTable weakObjectsHashTable]; LoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, OnReload, (__bridge CFStringRef)kNotify, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}
