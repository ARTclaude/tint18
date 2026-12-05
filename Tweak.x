// Tint18 v0.5 — стили иконок в духе iOS 18: светлые / тёмные / тонированные
// Панель на рабочем столе + страница в Настройках. iOS 15.x, rootless (ElleKit)

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>

@interface SBIconImageView : UIView
@property (nonatomic, retain) UIImageView *t18Overlay;
@property (nonatomic, assign) NSInteger t18Stamp;
@property (nonatomic, assign) NSInteger t18LastSrc;
- (UIImage *)displayedImage;
- (void)t18Reapply;
@end

@interface SBIconLabelView : UIView
@end

@interface SpringBoard : UIApplication
- (void)applicationDidFinishLaunching:(id)app;
@end

static NSString *const kDomain = @"com.example.tint18";
static NSString *const kNotify = @"com.example.tint18/reload";

static BOOL gEnabled = YES;
static BOOL gHideLabels = NO;
static NSString *gStyle = @"dark";   // light | dark | tinted
static float gTintR = 0.31f, gTintG = 0.64f, gTintB = 1.00f;
static NSInteger gStamp = 1;         // версия настроек: растёт при каждом изменении

static NSHashTable *gImageViews = nil;
static NSMutableDictionary *gImgCache = nil;
static NSInteger gCacheStamp = -1;

static CGFloat gIconW = 0.0f, gIconH = 0.0f; // «нормальный» размер иконки

static NSString *const kColorHexes[] = {
    @"4FA3FF", @"3D7BFF", @"A56BFF", @"FF6FAE", @"FF5A52",
    @"FF9A3D", @"FFD53D", @"5BD66F", @"4FE0C5", @"F2F2F7"
};
#define kColorCount ((int)(sizeof(kColorHexes) / sizeof(*kColorHexes)))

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
