// Tint18 - тонированные иконки домашнего экрана (приближение к iOS 18)
// Цель: SpringBoard, iOS 15.x, rootless (Dopamine / ElleKit)
// ВНИМАНИЕ: код не компилировался и не тестировался на устройстве.

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

@interface CAFilter : NSObject
+ (instancetype)filterWithType:(NSString *)type;
@end

@interface SBIconImageView : UIView
@property (nonatomic, assign) BOOL t18Applied;
@end

static NSString *const kDomain = @"com.example.tint18";
static NSString *const kNotify = @"com.example.tint18/reload";
static NSString *const kTag    = @"t18";

static BOOL gEnabled = YES;
static NSString *gMode = @"tinted";
static UIColor *gTint = nil;
static NSHashTable *gViews = nil; // слабые ссылки на уже обработанные иконки

static UIColor *ColorFromHex(NSString *hex) {
    NSString *s = [hex stringByTrimmingCharactersInSet:
                   [NSCharacterSet characterSetWithCharactersInString:@"# "]];
    if (s.length != 6) return nil;
    unsigned int v = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&v]) return nil;
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                           green:((v >> 8) & 0xFF) / 255.0
                            blue:(v & 0xFF) / 255.0
                           alpha:1.0];
}

static id CopyPref(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                    (__bridge CFStringRef)kDomain);
    return (__bridge_transfer id)v;
}

static void LoadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);

    id en = CopyPref(@"enabled");
    gEnabled = [en respondsToSelector:@selector(boolValue)] ? [en boolValue] : YES;

    id mode = CopyPref(@"mode");
    gMode = ([mode isKindOfClass:[NSString class]] && [mode length]) ? mode : @"tinted";

    id hex = CopyPref(@"tint");
    UIColor *c = [hex isKindOfClass:[NSString class]] ? ColorFromHex(hex) : nil;
    gTint = c ?: [UIColor colorWithRed:0.31 green:0.64 blue:1.0 alpha:1.0];
}

static NSArray *BuildFilters(void) {
    Class cls = NSClassFromString(@"CAFilter");
    if (!cls) return nil;

    NSMutableArray *result = [NSMutableArray array];

    if ([gMode isEqualToString:@"dark"]) {
        id sat = [cls filterWithType:@"colorSaturate"];
        [sat setValue:@0.35 forKey:@"inputAmount"];
        id bright = [cls filterWithType:@"colorBrightness"];
        [bright setValue:@-0.35 forKey:@"inputAmount"];
        for (id f in @[sat ?: [NSNull null], bright ?: [NSNull null]]) {
            if (f != (id)[NSNull null]) { [f setValue:kTag forKey:@"name"]; [result addObject:f]; }
        }
    } else {
        id mono = [cls filterWithType:@"colorMonochrome"];
        if (mono) {
            [mono setValue:(id)gTint.CGColor forKey:@"inputColor"];
            [mono setValue:@1.0 forKey:@"inputAmount"];
            [mono setValue:kTag forKey:@"name"];
            [result addObject:mono];
        }
    }
    return result;
}

static void ApplyToView(UIView *view) {
    CALayer *layer = view.layer;

    // убрать только наши фильтры, чужие не трогаем
    NSMutableArray *keep = [NSMutableArray array];
    for (id f in layer.filters) {
        BOOL ours = NO;
        if ([f respondsToSelector:NSSelectorFromString(@"name")]) {
            ours = [[f valueForKey:@"name"] isEqual:kTag];
        }
        if (!ours) [keep addObject:f];
    }

    if (gEnabled) {
        NSArray *mine = BuildFilters();
        if (mine.count) [keep addObjectsFromArray:mine];
    }
    layer.filters = keep.count ? keep : nil;
}

static void OnReload(CFNotificationCenterRef center, void *observer, CFStringRef name,
                     const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LoadPrefs();
        for (UIView *v in [gViews allObjects]) ApplyToView(v);
    });
}

%hook SBIconImageView
%property (nonatomic, assign) BOOL t18Applied;

- (void)layoutSubviews {
    %orig;
    if (self.t18Applied) return;   // один раз на иконку, дальше не тратим ресурсы
    self.t18Applied = YES;
    [gViews addObject:self];
    ApplyToView(self);
}
%end

%ctor {
    gViews = [NSHashTable weakObjectsHashTable];
    LoadPrefs();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    NULL, OnReload, (__bridge CFStringRef)kNotify,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}
