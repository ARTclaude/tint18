// Tint18 v0.2 - стили иконок как в iOS 18: светлые / тёмные / тонированные
// Цель: SpringBoard, iOS 15.x, rootless (Dopamine / ElleKit)
// ВНИМАНИЕ: код не компилировался на устройстве и пока не проверен.
//
// Как это работает: иконка рендерится в картинку, определяется цвет фона
// (по четырём углам), всё что заметно отличается от фона считается «главной
// деталью» (глиф). Дальше фон заменяется на тёмный матовый, а глиф красится.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>

@interface SBIconImageView : UIView
@property (nonatomic, retain) UIImageView *t18Overlay;
@property (nonatomic, assign) BOOL t18Pending;
@property (nonatomic, assign) NSInteger t18Attempts;
@end

@interface SBIconView : UIView
@property (nonatomic, assign) BOOL t18Registered;
@property (nonatomic, assign) BOOL t18HidLabel;
@end

static NSString *const kDomain = @"com.example.tint18";
static NSString *const kNotify = @"com.example.tint18/reload";

// ---------- настройки ----------
static BOOL gEnabled = YES;
static BOOL gHideLabels = NO;
static NSString *gStyle = @"light";       // light | dark | tinted
static float gTint[3] = {0.31f, 0.64f, 1.0f};

static NSHashTable *gImageViews = nil;    // слабые ссылки
static NSHashTable *gIconViews = nil;

static id CopyPref(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                    (__bridge CFStringRef)kDomain);
    return (__bridge_transfer id)v;
}

static BOOL ParseHex(NSString *hex, float out[3]) {
    NSString *s = [hex stringByTrimmingCharactersInSet:
                   [NSCharacterSet characterSetWithCharactersInString:@"# "]];
    unsigned int v = 0;
    if (s.length != 6 || ![[NSScanner scannerWithString:s] scanHexInt:&v]) return NO;
    out[0] = ((v >> 16) & 0xFF) / 255.0f;
    out[1] = ((v >> 8) & 0xFF) / 255.0f;
    out[2] = (v & 0xFF) / 255.0f;
    return YES;
}

static void LoadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);

    id en = CopyPref(@"enabled");
    gEnabled = [en respondsToSelector:@selector(boolValue)] ? [en boolValue] : YES;

    id hl = CopyPref(@"hideLabels");
    gHideLabels = [hl respondsToSelector:@selector(boolValue)] ? [hl boolValue] : NO;

    id st = CopyPref(@"style");
    gStyle = ([st isKindOfClass:[NSString class]] && [st length]) ? st : @"light";

    id hex = CopyPref(@"tint");
    float c[3];
    if ([hex isKindOfClass:[NSString class]] && ParseHex(hex, c)) {
        gTint[0] = c[0]; gTint[1] = c[1]; gTint[2] = c[2];
    } else {
        gTint[0] = 0.31f; gTint[1] = 0.64f; gTint[2] = 1.0f;
    }
}

// ---------- обработка картинки ----------
static inline float Clamp01(float x) { return x < 0 ? 0 : (x > 1 ? 1 : x); }
static inline float Smooth(float e0, float e1, float x) {
    float t = Clamp01((x - e0) / (e1 - e0));
    return t * t * (3 - 2 * t);
}

static void FreePixels(void *info, const void *data, size_t size) {
    free((void *)data);
}

// средний цвет маленького участка (только непрозрачные пиксели)
static BOOL PatchColor(const uint8_t *px, int w, int h, int cx, int cy, float out[3]) {
    float sum[3] = {0, 0, 0};
    int n = 0;
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            int x = cx + dx, y = cy + dy;
            if (x < 0 || y < 0 || x >= w || y >= h) continue;
            const uint8_t *p = px + ((size_t)y * w + x) * 4;
            if (p[3] < 200) continue;
            float a = p[3] / 255.0f;
            for (int k = 0; k < 3; k++) sum[k] += (p[k] / 255.0f) / a;
            n++;
        }
    }
    if (!n) return NO;
    for (int k = 0; k < 3; k++) out[k] = Clamp01(sum[k] / n);
    return YES;
}

// возвращает nil, если иконка ещё не прорисована
static UIImage *Stylize(UIImage *src) {
    CGImageRef cg = src.CGImage;
    if (!cg) return nil;
    int w = (int)CGImageGetWidth(cg), h = (int)CGImageGetHeight(cg);
    if (w < 16 || h < 16) return nil;

    size_t bpr = (size_t)w * 4;
    uint8_t *px = (uint8_t *)calloc((size_t)h * bpr, 1);
    if (!px) return nil;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, bpr, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault);
    if (!ctx) { CGColorSpaceRelease(cs); free(px); return nil; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);

    // иконка пустая (ещё не загрузилась)?
    size_t opaque = 0, total = (size_t)w * h;
    for (size_t i = 0; i < total; i++) if (px[i * 4 + 3] > 200) opaque++;
    if (opaque < total * 0.5) { CGColorSpaceRelease(cs); free(px); return nil; }

    // цвет фона по четырём углам (внутри скруглённого квадрата)
    int ix = (int)(w * 0.12f), iy = (int)(h * 0.12f);
    float TL[3], TR[3], BL[3], BR[3];
    if (!PatchColor(px, w, h, ix, iy, TL) ||
        !PatchColor(px, w, h, w - 1 - ix, iy, TR) ||
        !PatchColor(px, w, h, ix, h - 1 - iy, BL) ||
        !PatchColor(px, w, h, w - 1 - ix, h - 1 - iy, BR)) {
        CGColorSpaceRelease(cs); free(px); return nil;
    }

    const float matte[3] = {0.11f, 0.11f, 0.12f};
    BOOL tinted = [gStyle isEqualToString:@"tinted"];
    float tint[3] = {gTint[0], gTint[1], gTint[2]};

    for (int y = 0; y < h; y++) {
        float v = y / (float)(h - 1);
        for (int x = 0; x < w; x++) {
            float u = x / (float)(w - 1);
            float bg[3];
            for (int k = 0; k < 3; k++) {
                float top = TL[k] * (1 - u) + TR[k] * u;
                float bot = BL[k] * (1 - u) + BR[k] * u;
                bg[k] = top * (1 - v) + bot * v;
            }

            uint8_t *p = px + ((size_t)y * w + x) * 4;
            float a = p[3] / 255.0f;
            float c[3];
            for (int k = 0; k < 3; k++) {
                float s = a > 0.01f ? Clamp01((p[k] / 255.0f) / a) : bg[k];
                c[k] = s * a + bg[k] * (1 - a);
            }

            float dr = c[0] - bg[0], dg = c[1] - bg[1], db = c[2] - bg[2];
            float dist = sqrtf(dr * dr + dg * dg + db * db) * 0.57735f;
            float g = Smooth(0.14f, 0.42f, dist);   // 0 = фон, 1 = глиф

            float lumBg = 0.299f * bg[0] + 0.587f * bg[1] + 0.114f * bg[2];
            float o[3];
            for (int k = 0; k < 3; k++) {
                if (tinted) {
                    o[k] = matte[k] * (1 - g) + tint[k] * g;
                } else if (lumBg > 0.62f) {            // светлый фон -> тёмный матовый
                    o[k] = matte[k] * (1 - g) + c[k] * g;
                } else if (lumBg > 0.20f) {            // цветной фон -> приглушить
                    o[k] = (c[k] * 0.30f) * (1 - g) + c[k] * g;
                } else {                               // уже тёмная иконка
                    o[k] = c[k];
                }
            }
            p[0] = (uint8_t)(Clamp01(o[0]) * 255.0f + 0.5f);
            p[1] = (uint8_t)(Clamp01(o[1]) * 255.0f + 0.5f);
            p[2] = (uint8_t)(Clamp01(o[2]) * 255.0f + 0.5f);
            p[3] = 255;
        }
    }

    CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, px, (size_t)h * bpr, FreePixels);
    CGImageRef img = CGImageCreate(w, h, 8, 32, bpr, cs,
                                   kCGImageAlphaPremultipliedLast | kCGBitmapByteOrderDefault,
                                   prov, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(prov);
    CGColorSpaceRelease(cs);
    if (!img) return nil;

    UIImage *result = [UIImage imageWithCGImage:img scale:src.scale orientation:UIImageOrientationUp];
    CGImageRelease(img);
    return result;
}

// ---------- применение к иконке ----------
static BOOL ShouldHandle(UIView *v) {
    NSString *n = NSStringFromClass([v class]);
    for (NSString *bad in @[@"Folder", @"Clock", @"Calendar", @"Widget"]) {
        if ([n containsString:bad]) return NO;   // живые иконки не трогаем
    }
    return YES;
}

static BOOL WantsStyle(UIView *v) {
    return gEnabled && ![gStyle isEqualToString:@"light"] && ShouldHandle(v);
}

static void Refresh(SBIconImageView *view);

static void Schedule(SBIconImageView *view, double delay) {
    if (!view || view.t18Pending) return;
    view.t18Pending = YES;
    __weak SBIconImageView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        SBIconImageView *v = weakView;
        if (!v) return;
        v.t18Pending = NO;
        Refresh(v);
    });
}

static void Refresh(SBIconImageView *view) {
    if (!view) return;
    UIImageView *ov = view.t18Overlay;

    if (!WantsStyle(view)) {
        if (ov) ov.hidden = YES;
        return;
    }

    CGSize sz = view.bounds.size;
    if (sz.width < 20 || sz.height < 20) {
        if (view.t18Attempts++ < 20) Schedule(view, 0.3);
        return;
    }

    if (ov) ov.hidden = YES;   // рисуем оригинал без нашего слоя

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *orig = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rc) {
        [view.layer renderInContext:rc.CGContext];
    }];

    UIImage *styled = Stylize(orig);
    if (!styled) {
        if (view.t18Attempts++ < 20) Schedule(view, 0.3);
        return;
    }
    view.t18Attempts = 0;

    if (!ov) {
        ov = [[UIImageView alloc] initWithFrame:view.bounds];
        ov.userInteractionEnabled = NO;
        ov.layer.masksToBounds = YES;
        ov.layer.cornerCurve = kCACornerCurveContinuous;
        [view addSubview:ov];
        view.t18Overlay = ov;
    }
    ov.frame = view.bounds;
    ov.layer.cornerRadius = view.bounds.size.width * 0.2237f;
    ov.image = styled;
    ov.hidden = NO;
    [view bringSubviewToFront:ov];
}

// ---------- названия приложений ----------
static UIView *LabelOf(UIView *iconView) {
    for (NSString *key in @[@"_labelView", @"_label"]) {
        @try {
            id v = [iconView valueForKey:key];
            if ([v isKindOfClass:[UIView class]]) return v;
        } @catch (NSException *e) {}
    }
    return nil;
}

static void ApplyLabels(SBIconView *iconView) {
    UIView *label = LabelOf(iconView);
    if (!label) return;
    if (gEnabled && gHideLabels) {
        label.hidden = YES;
        iconView.t18HidLabel = YES;
    } else if (iconView.t18HidLabel) {
        label.hidden = NO;
        iconView.t18HidLabel = NO;
    }
}

// ---------- мгновенное применение настроек ----------
static void OnReload(CFNotificationCenterRef center, void *observer, CFStringRef name,
                     const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LoadPrefs();
        for (SBIconImageView *v in [gImageViews allObjects]) {
            v.t18Attempts = 0;
            Refresh(v);
        }
        for (SBIconView *iv in [gIconViews allObjects]) {
            ApplyLabels(iv);
            [iv setNeedsLayout];
        }
    });
}

%hook SBIconImageView
%property (nonatomic, retain) UIImageView *t18Overlay;
%property (nonatomic, assign) BOOL t18Pending;
%property (nonatomic, assign) NSInteger t18Attempts;

- (void)layoutSubviews {
    %orig;
    [gImageViews addObject:self];

    UIImageView *ov = self.t18Overlay;
    if (ov) {
        ov.frame = self.bounds;
        ov.layer.cornerRadius = self.bounds.size.width * 0.2237f;
        [self bringSubviewToFront:ov];
    }
    if (WantsStyle(self) && !ov.image && self.t18Attempts < 20) {
        Schedule(self, 0.15);
    }
}
%end

%hook SBIconView
%property (nonatomic, assign) BOOL t18Registered;
%property (nonatomic, assign) BOOL t18HidLabel;

- (void)layoutSubviews {
    %orig;
    [gIconViews addObject:self];
    ApplyLabels(self);
}
%end

%ctor {
    gImageViews = [NSHashTable weakObjectsHashTable];
    gIconViews = [NSHashTable weakObjectsHashTable];
    LoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL, OnReload, (__bridge CFStringRef)kNotify,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}
