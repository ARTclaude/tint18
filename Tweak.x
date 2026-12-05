// Tint18 v0.8 — стили иконок в духе iOS 18: светлые / тёмные / тонированные
// Панель на рабочем столе (T18UI) + страница в Настройках.
// iOS 15.x, rootless (Dopamine / ElleKit)
//
// Изменения v0.8 (твик жил, но ничего не применял):
//  - t18GetImage теперь находит изображение даже когда SBIconImageView не
//    отвечает ни на один селектор: пробуем селекторы -> self как UIImageView
//    -> обход subviews -> обход слоёв (layer.contents как CGImage).
//  - Сравнение источника и наложенного слоя ведётся по CGImageRef, а не по
//    указателю UIImage: указатель UIImage меняется при каждом обходе слоёв.
//  - Подписи: если SBIconLabelView не найден, скрываем вью с «Label» в имени
//    класса рядом с иконкой (страховочный путь t18ApplyLabelsNear).
//  - Сохранены: защита от рекурсии разметки, @try-страховка, отложенный
//    MSHookMessageEx, notify_post вместо CFNotificationCenter.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <notify.h>
#import <objc/message.h>

// Уведомление из страницы Настроек (plist: PostNotification) и из панели.
// Не менять без правки Tint18.plist!
static NSString *const kNotify = @"com.example.tint18/reload";

static NSString *const kDomain = @"com.example.tint18";

static BOOL gEnabled = YES;
static BOOL gHideLabels = NO;
static NSString *gStyle = @"dark";   // light | dark | tinted
static float gTintR = 0.31f, gTintG = 0.64f, gTintB = 1.00f;
static NSInteger gStamp = 1;         // версия настроек: растёт при каждом изменении

static NSHashTable *gImageViews = nil;
static NSMutableDictionary *gImgCache = nil;
static NSInteger gCacheStamp = -1;

static CGFloat gIconW = 0.0f, gIconH = 0.0f;
static BOOL gFixingFrame = NO; // «нормальный» размер иконки
static Class gLabelClass = nil;              // SBIconLabelView через NSClassFromString

static NSString *const kColorHexes[] = {
    @"4FA3FF", @"3D7BFF", @"A56BFF", @"FF6FAE", @"FF5A52",
    @"FF9A3D", @"FFD53D", @"5BD66F", @"4FE0C5", @"F2F2F7"
};
#define kColorCount ((int)(sizeof(kColorHexes) / sizeof(*kColorHexes)))

// ---------- Интерфейсы (приватные классы SpringBoard) ----------

@interface SBIconImageView : UIView
@property (nonatomic, retain) UIImageView *t18Overlay;
@property (nonatomic, assign) NSInteger t18Stamp;
@property (nonatomic, assign) NSInteger t18LastSrc;
- (void)t18Reapply;
@end

// SBIconLabelView НЕ объявляем как класс — получаем в рантайме (см. %ctor)

@interface SpringBoard : UIApplication
- (void)applicationDidFinishLaunching:(id)app;
@end

// ---------- Настройки ----------

static BOOL ParseHex(NSString *hex, float *r, float *g, float *b) {
    if (![hex isKindOfClass:[NSString class]]) return NO;
    NSString *s = [hex stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"# "]];
    unsigned int v = 0;
    if (s.length != 6 || ![[NSScanner scannerWithString:s] scanHexInt:&v]) return NO;
    *r = ((v >> 16) & 0xFF) / 255.0f;
    *g = ((v >> 8) & 0xFF) / 255.0f;
    *b = (v & 0xFF) / 255.0f;
    return YES;
}

static id CopyPref(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kDomain);
    return (__bridge_transfer id)v;
}

static void LoadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    id en = CopyPref(@"enabled");
    gEnabled = [en respondsToSelector:@selector(boolValue)] ? [en boolValue] : YES;
    id hl = CopyPref(@"hideLabels");
    gHideLabels = [hl respondsToSelector:@selector(boolValue)] ? [hl boolValue] : NO;
    id st = CopyPref(@"style");
    gStyle = ([st isKindOfClass:[NSString class]] && [st length]) ? st : @"dark";
    float r, g, b;
    if (ParseHex(CopyPref(@"tint"), &r, &g, &b)) { gTintR = r; gTintG = g; gTintB = b; }
}

static void SaveAll(void) {
    CFPreferencesSetAppValue(CFSTR("enabled"), (__bridge CFBooleanRef)@(gEnabled), (__bridge CFStringRef)kDomain);
    CFPreferencesSetAppValue(CFSTR("hideLabels"), (__bridge CFBooleanRef)@(gHideLabels), (__bridge CFStringRef)kDomain);
    CFPreferencesSetAppValue(CFSTR("style"), (__bridge CFStringRef)gStyle, (__bridge CFStringRef)kDomain);
    NSString *hex = [NSString stringWithFormat:@"%02X%02X%02X",
                     (int)(gTintR * 255.0f + 0.5f), (int)(gTintG * 255.0f + 0.5f), (int)(gTintB * 255.0f + 0.5f)];
    CFPreferencesSetAppValue(CFSTR("tint"), (__bridge CFStringRef)hex, (__bridge CFStringRef)kDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    gStamp++;
    notify_post(kNotify.UTF8String);
}

// ---------- Рендер иконок ----------

static inline float Clamp01(float x) { return x < 0.0f ? 0.0f : (x > 1.0f ? 1.0f : x); }
static inline float Smooth(float e0, float e1, float x) {
    float t = Clamp01((x - e0) / (e1 - e0));
    return t * t * (3.0f - 2.0f * t);
}

// Средний цвет маленького квадратного пятна (не учитываем прозрачные пиксели)
static BOOL PatchColor(const uint8_t *px, int w, int h, int cx, int cy, float *outR, float *outG, float *outB) {
    float sumR = 0.0f, sumG = 0.0f, sumB = 0.0f;
    int n = 0;
    for (int dy = -3; dy <= 3; dy++) {
        for (int dx = -3; dx <= 3; dx++) {
            int x = cx + dx, y = cy + dy;
            if (x < 0 || y < 0 || x >= w || y >= h) continue;
            const uint8_t *p = px + ((size_t)y * w + x) * 4;
            if (*(p + 3) < 200) continue;
            sumR += *(p + 0); sumG += *(p + 1); sumB += *(p + 2);
            n++;
        }
    }
    if (!n) return NO;
    *outR = sumR / (n * 255.0f);
    *outG = sumG / (n * 255.0f);
    *outB = sumB / (n * 255.0f);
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
    CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
    CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, bpr, cs, info);
    if (!ctx) { CGColorSpaceRelease(cs); free(px); return nil; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);

    // Слишком «дырявую» иконку не трогаем (нет сплошного фона)
    size_t total = (size_t)w * h, opaque = 0;
    for (size_t i = 0; i < total; i++) if (*(px + i * 4 + 3) > 200) opaque++;
    if (opaque < total * 0.4) { CGColorSpaceRelease(cs); free(px); return nil; }

    // Фон определяем по четырём углам
    int ix = (int)(w * 0.12f), iy = (int)(h * 0.12f);
    float tlR, tlG, tlB, trR, trG, trB, blR, blG, blB, brR, brG, brB;
    if (!PatchColor(px, w, h, ix, iy, &tlR, &tlG, &tlB) ||
        !PatchColor(px, w, h, w - 1 - ix, iy, &trR, &trG, &trB) ||
        !PatchColor(px, w, h, ix, h - 1 - iy, &blR, &blG, &blB) ||
        !PatchColor(px, w, h, w - 1 - ix, h - 1 - iy, &brR, &brG, &brB)) {
        CGColorSpaceRelease(cs); free(px); return nil;
    }

    const float matteR = 0.10f, matteG = 0.10f, matteB = 0.11f;
    BOOL tinted = [gStyle isEqualToString:@"tinted"];

    for (int y = 0; y < h; y++) {
        float v = y / (float)(h - 1);
        for (int x = 0; x < w; x++) {
            float u = x / (float)(w - 1);
            // Фон иконки интерполируем между углами (так градиенты тоже работают)
            float bgR = (tlR * (1 - u) + trR * u) * (1 - v) + (blR * (1 - u) + brR * u) * v;
            float bgG = (tlG * (1 - u) + trG * u) * (1 - v) + (blG * (1 - u) + brG * u) * v;
            float bgB = (tlB * (1 - u) + trB * u) * (1 - v) + (blB * (1 - u) + brB * u) * v;

            uint8_t *p = px + ((size_t)y * w + x) * 4;
            float a = *(p + 3) / 255.0f;
            if (a < 0.01f) continue;
            float sR = Clamp01((*(p + 0) / 255.0f) / a);
            float sG = Clamp01((*(p + 1) / 255.0f) / a);
            float sB = Clamp01((*(p + 2) / 255.0f) / a);
            // Цвет пикселя с учётом прозрачности
            float cR = sR * a + bgR * (1 - a), cG = sG * a + bgG * (1 - a), cB = sB * a + bgB * (1 - a);
            float dr = cR - bgR, dg = cG - bgG, db = cB - bgB;
            float dist = sqrtf(dr * dr + dg * dg + db * db);
            // Степень «глифа»: насколько пиксель отличается от фона
            float m = Smooth(0.10f, 0.20f, dist);
            if (m < 0.004f) continue;

            float oR, oG, oB;
            if (tinted) {
                float lum = 0.299f * sR + 0.587f * sG + 0.114f * sB;
                float shade = Clamp01(0.60f + 0.55f * lum);
                oR = Clamp01(gTintR * shade); oG = Clamp01(gTintG * shade); oB = Clamp01(gTintB * shade);
            } else {
                oR = sR; oG = sG; oB = sB;
            }
            float nR = matteR * (1 - m) + oR * m;
            float nG = matteG * (1 - m) + oG * m;
            float nB = matteB * (1 - m) + oB * m;
            *(p + 0) = (uint8_t)(Clamp01(nR) * a * 255.0f);
            *(p + 1) = (uint8_t)(Clamp01(nG) * a * 255.0f);
            *(p + 2) = (uint8_t)(Clamp01(nB) * a * 255.0f);
        }
    }

    CGContextRef outCtx = CGBitmapContextCreate(px, w, h, 8, bpr, cs, info);
    CGImageRef out = CGBitmapContextCreateImage(outCtx);
    CGContextRelease(outCtx);
    CGColorSpaceRelease(cs);
    UIImage *result = [UIImage imageWithCGImage:out scale:src.scale orientation:UIImageOrientationUp];
    CGImageRelease(out);
    free(px);
    return result;
}

static UIImage *StylizeCached(UIImage *src) {
    if (!gEnabled || [gStyle isEqualToString:@"light"]) return nil;
    if (!src) return nil;
    if (!gImgCache) gImgCache = [NSMutableDictionary dictionary];
    if (gCacheStamp != gStamp) { [gImgCache removeAllObjects]; gCacheStamp = gStamp; }
    NSString *key = [NSString stringWithFormat:@"%p_%@", (void *)src.CGImage, gStyle];
    UIImage *cached = gImgCache[key];
    if (cached) return cached;
    UIImage *made = Stylize(src);
    if (made && gImgCache.count < 300) gImgCache[key] = made;
    return made;
}

// Безопасное получение текущего изображения иконки.
// На iOS 15.8.8 SBIconImageView не отвечает на известные нам селекторы
// и не является UIImageView, поэтому добавляем обход subviews и слоёв.

static UIImage *t18GetImage(SBIconImageView *v) {
    if (!v) return nil;
    @try {
        // 1) прямые селекторы (какие найдутся на этой прошивке)
        static NSArray<NSString *> *names = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            names = @[@"displayedImage", @"iconImage", @"currentImage", @"image",
                      @"_image", @"lastIconImage", @"_iconImage", @"imageForDisplay"];
        });
        for (NSString *n in names) {
            SEL sel = NSSelectorFromString(n);
            if ([v respondsToSelector:sel]) {
                id img = ((id (*)(id, SEL))objc_msgSend)(v, sel);
                if ([img isKindOfClass:[UIImage class]]) return img;
            }
        }

        // 2) сам виджет — на некоторых прошивках это UIImageView
        if ([v isKindOfClass:[UIImageView class]]) {
            UIImage *im = [(UIImageView *)v image];
            if (im) return im;
        }

        // 3) обход subviews: ищем вложенный UIImageView (не наш оверлей)
        CALayer *ovLayer = v.t18Overlay ? v.t18Overlay.layer : nil;
        NSMutableArray *stack = [NSMutableArray arrayWithObject:v];
        int guard = 0;
        while (stack.count && guard++ < 200) {
            UIView *u = stack.lastObject;
            [stack removeLastObject];
            for (UIView *s in u.subviews) {
                if (s == v.t18Overlay) continue;
                if ([s isKindOfClass:[UIImageView class]]) {
                    UIImage *im = [(UIImageView *)s image];
                    if (im) return im;
                }
                [stack addObject:s];
            }
        }

        // 4) обход слоёв: иконка может рисоваться прямо в layer.contents
        NSMutableArray *lstack = [NSMutableArray arrayWithObject:v.layer];
        guard = 0;
        while (lstack.count && guard++ < 200) {
            CALayer *l = lstack.lastObject;
            [lstack removeLastObject];
            if (l == ovLayer) continue;
            id c = l.contents;
            if (c && CFGetTypeID((__bridge CFTypeRef)c) == CGImageGetTypeID()) {
                CGImageRef cg = (__bridge CGImageRef)c;
                CGFloat sc = [UIScreen mainScreen].scale;
                return [UIImage imageWithCGImage:cg scale:sc orientation:UIImageOrientationUp];
            }
            if (l.sublayers) [lstack addObjectsFromArray:l.sublayers];
        }
    } @catch (NSException *e) {
        return nil;
    }
    return nil;
}

// ---------- Подписи: страховка, если класс подписи не найден ----------

// Ищем вью с «Label» в имени класса рядом с иконкой и управляем их альфой.
// Вызывается из разметки иконки (только для скрытия) и из refreshLabels (оба
// направления). При показе альфу не форсируем в разметке, чтобы не мешать
// системным анимациям — восстановление делается один раз по переключению.

static void t18ApplyLabelsNear(UIView *icon, BOOL hide) {
    if (!icon) return;
    CGFloat want = hide ? 0.0f : 1.0f;
    UIView *root = icon.superview ?: icon;
    UIView *root2 = root.superview ?: root;
    for (UIView *container in [NSArray arrayWithObjects:root, root2, nil]) {
        if (!container) continue;
        NSMutableArray *stack = [NSMutableArray arrayWithObject:container];
        int guard = 0;
        while (stack.count && guard++ < 300) {
            UIView *u = stack.lastObject;
            [stack removeLastObject];
            for (UIView *s in u.subviews) {
                if (!s) continue;
                NSString *cls = NSStringFromClass([s class]);
                if ([cls containsString:@"Label"] || [cls containsString:@"label"]) {
                    if (s.alpha != want) s.alpha = want;
                } else {
                    [stack addObject:s];
                }
            }
        }
    }
}

// ---------- Панель управления ----------

@interface T18UI : NSObject
+ (void)install;
+ (void)applyAll;
+ (void)refreshLabels;
@end

static UIButton *gHandle = nil;
static UIView *gPanel = nil;

@implementation T18UI

+ (UIWindow *)mainWindow {
    // keyWindow/windows депрекейтнуты в новых SDK, но на iOS 15 живут отлично.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    if (!w) w = [UIApplication sharedApplication].windows.firstObject;
#pragma clang diagnostic pop
    return w;
}

+ (UIColor *)colorFromHex:(NSString *)hex {
    float r, g, b;
    if (!ParseHex(hex, &r, &g, &b)) return [UIColor whiteColor];
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0f];
}

+ (void)install {
    if (gHandle) return;
    UIWindow *w = [self mainWindow];
    if (!w) return;
    CGFloat size = 34;
    UIButton *h = [UIButton buttonWithType:UIButtonTypeCustom];
    h.frame = CGRectMake(w.bounds.size.width - size - 8, w.bounds.size.height / 2 - size / 2, size, size);
    h.backgroundColor = [UIColor colorWithWhite:0.10f alpha:0.85f];
    h.layer.cornerRadius = size / 2;
    h.layer.borderWidth = 1.0f;
    h.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.25f].CGColor;
    [h setTitle:@"T" forState:UIControlStateNormal];
    h.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [h setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [h addTarget:[self class] action:@selector(handleTap:) forControlEvents:UIControlEventTouchUpInside];
    h.alpha = 0.0f;
    [w addSubview:h];
    gHandle = h;
    [UIView animateWithDuration:0.4f animations:^{ h.alpha = 0.55f; }];
}

+ (void)handleTap:(id)sender {
    if (gPanel) [self dismissPanel];
    else [self showPanel];
}

+ (void)showPanel {
    if (gPanel) return;
    UIWindow *w = [self mainWindow];
    if (!w) return;
    CGFloat pw = 292, ph = 248;
    UIView *p = [[UIView alloc] initWithFrame:CGRectMake((w.bounds.size.width - pw) / 2, w.bounds.size.height - ph - 70, pw, ph)];
    p.backgroundColor = [UIColor colorWithWhite:0.08f alpha:0.97f];
    p.layer.cornerRadius = 22;
    p.layer.shadowOpacity = 0.5f;
    p.layer.shadowRadius = 20;
    p.layer.shadowColor = [UIColor blackColor].CGColor;
    [w addSubview:p];

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, pw - 32, 22)];
    t.text = @"Tint18";
    t.textColor = [UIColor whiteColor];
    t.font = [UIFont boldSystemFontOfSize:17];
    [p addSubview:t];

    NSArray *titles = @[@"Светлые", @"Тёмные", @"Тонированные"];
    for (int i = 0; i < 3; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(12 + i * 92, 40, 88, 34);
        b.layer.cornerRadius = 10;
        b.titleLabel.font = [UIFont systemFontOfSize:13];
        [b setTitle:titles[i] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.tag = 100 + i;
        [b addTarget:[self class] action:@selector(tapStyle:) forControlEvents:UIControlEventTouchUpInside];
        [p addSubview:b];
    }

    for (int j = 0; j < kColorCount; j++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        int row = j / 5, col = j % 5;
        b.frame = CGRectMake(18 + col * 52, 86 + row * 38, 30, 30);
        b.layer.cornerRadius = 15;
        b.backgroundColor = [self colorFromHex:kColorHexes[j]];
        b.layer.borderWidth = 2.0f;
        b.layer.borderColor = [UIColor clearColor].CGColor;
        b.tag = 200 + j;
        [b addTarget:[self class] action:@selector(tapColor:) forControlEvents:UIControlEventTouchUpInside];
        [p addSubview:b];
    }

    UIButton *lab = [UIButton buttonWithType:UIButtonTypeCustom];
    lab.frame = CGRectMake(12, 164, pw - 24, 34);
    lab.layer.cornerRadius = 10;
    lab.titleLabel.font = [UIFont systemFontOfSize:14];
    [lab setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    lab.tag = 900;
    [lab addTarget:[self class] action:@selector(tapLabels:) forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:lab];

    UIButton *done = [UIButton buttonWithType:UIButtonTypeCustom];
    done.frame = CGRectMake(12, 204, pw - 24, 34);
    done.layer.cornerRadius = 10;
    done.backgroundColor = [UIColor colorWithWhite:0.22f alpha:1.0f];
    done.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [done setTitle:@"Готово" forState:UIControlStateNormal];
    [done setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [done addTarget:[self class] action:@selector(tapClose:) forControlEvents:UIControlEventTouchUpInside];
    [p addSubview:done];

    gPanel = p;
    [self updatePanelSelection];
    p.transform = CGAffineTransformMakeTranslation(0, 40);
    p.alpha = 0.0f;
    [UIView animateWithDuration:0.25f animations:^{
        p.transform = CGAffineTransformIdentity;
        p.alpha = 1.0f;
    }];
}

+ (void)dismissPanel {
    if (!gPanel) return;
    UIView *p = gPanel;
    gPanel = nil;
    [UIView animateWithDuration:0.2f animations:^{
        p.alpha = 0.0f;
        p.transform = CGAffineTransformMakeTranslation(0, 40);
    } completion:^(BOOL finished) { [p removeFromSuperview]; }];
}

+ (void)updatePanelSelection {
    if (!gPanel) return;
    NSArray *styles = @[@"light", @"dark", @"tinted"];
    UIColor *accent = [UIColor colorWithRed:0.20f green:0.50f blue:1.00f alpha:0.9f];
    for (int i = 0; i < 3; i++) {
        UIButton *b = (UIButton *)[gPanel viewWithTag:100 + i];
        BOOL sel = [gStyle isEqualToString:styles[i]];
        b.backgroundColor = sel ? accent : [UIColor colorWithWhite:0.18f alpha:1.0f];
    }
    for (int j = 0; j < kColorCount; j++) {
        UIButton *b = (UIButton *)[gPanel viewWithTag:200 + j];
        float r, g, bl;
        ParseHex(kColorHexes[j], &r, &g, &bl);
        BOOL sel = fabs(r - gTintR) < 0.02 && fabs(g - gTintG) < 0.02 && fabs(bl - gTintB) < 0.02;
        b.layer.borderColor = sel ? [UIColor whiteColor].CGColor : [UIColor clearColor].CGColor;
    }
    UIButton *lab = (UIButton *)[gPanel viewWithTag:900];
    [lab setTitle:(gHideLabels ? @"Подписи: показывать" : @"Подписи: скрыть") forState:UIControlStateNormal];
    lab.backgroundColor = gHideLabels ? accent : [UIColor colorWithWhite:0.18f alpha:1.0f];
}

+ (NSString *)styleForTag:(NSInteger)tag {
    return @[@"light", @"dark", @"tinted"][tag - 100];
}

+ (void)tapStyle:(UIButton *)b {
    gStyle = [self styleForTag:b.tag];
    SaveAll();
    [self updatePanelSelection];
}

+ (void)tapColor:(UIButton *)b {
    ParseHex(kColorHexes[b.tag - 200], &gTintR, &gTintG, &gTintB);
    SaveAll();
    [self updatePanelSelection];
}

+ (void)tapLabels:(UIButton *)b {
    gHideLabels = !gHideLabels;
    SaveAll();
    [self updatePanelSelection];
    [self refreshLabels];
}

+ (void)tapClose:(id)sender { [self dismissPanel]; }

+ (void)refreshLabels {
    UIWindow *w = [self mainWindow];
    if (!w) return;
    CGFloat want = gHideLabels ? 0.0f : 1.0f;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (gLabelClass && [v isKindOfClass:gLabelClass]) v.alpha = want;
        for (UIView *s in v.subviews) [stack addObject:s];
    }
    // страховка: подписи рядом с каждой известной иконкой (оба направления)
    if (gImageViews) {
        NSArray *snap = [gImageViews allObjects];
        for (UIView *v in snap) {
            if (!v) continue;
            @try {
                if ([v isKindOfClass:NSClassFromString(@"SBIconImageView")]) {
                    t18ApplyLabelsNear(v, gHideLabels);
                    [v setNeedsLayout];
                    [v layoutIfNeeded];
                }
            } @catch (NSException *e) {}
        }
    }
}

+ (void)applyAll {
    if (gImageViews) {
        NSArray *snap = [gImageViews allObjects];
        for (UIView *v in snap) {
            if (!v) continue;
            @try {
                if ([v isKindOfClass:NSClassFromString(@"SBIconImageView")] &&
                    [v respondsToSelector:@selector(t18Reapply)]) {
                    [(SBIconImageView *)v t18Reapply];
                }
            } @catch (NSException *e) {
                // один проблемный объект не роняет весь проход
            }
        }
    }
    @try {
        [self refreshLabels];
    } @catch (NSException *e) {
        // подписи не критичны для жизни SpringBoard
    }
}

@end

// ---------- Хуки ----------

%hook SBIconImageView

- (void)layoutSubviews {
    %orig;
    @try {
        if (self.bounds.size.width < 20) return;
        if (!gImageViews) gImageViews = [NSHashTable weakObjectsHashTable];
        [gImageViews addObject:self];

        // при скрытых подписях не даём иконке разрастаться.
        // gFixingFrame разрывает цикл: смена frame внутри разметки снова
        // вызывает layoutSubviews — без флага это может зациклиться.
        if (!gFixingFrame) {
            if (!gHideLabels) {
                if (self.bounds.size.width > 10 && self.bounds.size.height > 10) {
                    gIconW = self.bounds.size.width;
                    gIconH = self.bounds.size.height;
                }
            } else if (gIconW > 0.0f && gIconH > 0.0f) {
                if (fabs(self.bounds.size.width - gIconW) > 0.5 ||
                    fabs(self.bounds.size.height - gIconH) > 0.5) {
                    gFixingFrame = YES;
                    CGRect f = self.frame;
                    f.size.width = gIconW;
                    f.size.height = gIconH;
                    self.frame = f;
                    gFixingFrame = NO;
                }
            }
        }

        // страховка скрытия подписей, если класс подписи не найден
        if (gHideLabels) t18ApplyLabelsNear(self, YES);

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
        UIImage *cur = t18GetImage(self);
        if (self.t18Stamp != gStamp || (NSInteger)cur.CGImage != self.t18LastSrc) [self t18Reapply];
    } @catch (NSException *e) {
        // разметка иконок никогда не роняет SpringBoard
    }
}

%new
- (void)t18Reapply {
    @try {
        UIImage *src = t18GetImage(self);
        if (!src) { self.t18Stamp = 0; return; }
        if (self.t18Stamp == gStamp && (NSInteger)src.CGImage == self.t18LastSrc) return;
        self.t18Stamp = gStamp;
        UIImage *newImg = StylizeCached(src);
        if (!newImg) {
            self.t18Overlay.hidden = YES;
            self.t18LastSrc = 0;
            return;
        }
        self.t18Overlay.image = newImg;
        self.t18Overlay.hidden = NO;
        self.t18LastSrc = (NSInteger)src.CGImage;
    } @catch (NSException *e) {
        self.t18Stamp = 0;
    }
}

%end

// ---------- Ручной хук SBIconLabelView (без линковки приватного класса) ----------

extern void MSHookMessageEx(Class cls, SEL sel, IMP hook, IMP *old);

static void (*t18_origLabelLayout)(id, SEL);

static void t18_labelLayout(id self, SEL _cmd) {
    t18_origLabelLayout(self, _cmd);
    CGFloat want = gHideLabels ? 0.0f : 1.0f;
    if ([(UIView *)self alpha] != want) [(UIView *)self setAlpha:want];
}

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)app {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [T18UI install];
    });
}

%end

// ---------- Реакция на изменения (из панели и из Настройок) ----------

static int gNotifyToken = 0;

%ctor {
    LoadPrefs();
    // Подключаем хук подписей только если класс реально существует
    gLabelClass = NSClassFromString(@"SBIconLabelView");
    if (!gLabelClass) gLabelClass = NSClassFromString(@"SBIconLabel");
    if (gLabelClass) {
        MSHookMessageEx(gLabelClass, @selector(layoutSubviews), (IMP)t18_labelLayout, (IMP *)&t18_origLabelLayout);
    }
    notify_register_dispatch(kNotify.UTF8String, &gNotifyToken, dispatch_get_main_queue(), ^(int token) {
        @try {
            LoadPrefs();
            gStamp++;
            [T18UI applyAll];
        } @catch (NSException *e) {
            // уведомление из Настроек не роняет SpringBoard
        }
    });
}
