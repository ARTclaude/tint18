#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

static NSString *const kDomain = @"com.example.tint18";
static NSString *const kNotify = @"com.example.tint18/reload";

static void PostReload(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)kNotify, NULL, NULL, YES);
}

static void SaveValue(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)kDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    PostReload();
}

static NSString *HexFromColor(UIColor *c) {
    CGFloat r = 0, g = 0, b = 0, a = 0, w = 0;
    if (![c getRed:&r green:&g blue:&b alpha:&a]) {
        if ([c getWhite:&w alpha:&a]) { r = g = b = w; }
        else return @"4FA3FF";
    }
    r = fmin(fmax(r, 0), 1); g = fmin(fmax(g, 0), 1); b = fmin(fmax(b, 0), 1);
    return [NSString stringWithFormat:@"%02X%02X%02X",
            (int)lround(r * 255), (int)lround(g * 255), (int)lround(b * 255)];
}

static UIColor *ColorFromHex(NSString *hex) {
    NSString *s = [hex stringByTrimmingCharactersInSet:
                   [NSCharacterSet characterSetWithCharactersInString:@"# "]];
    unsigned int v = 0;
    if (s.length != 6 || ![[NSScanner scannerWithString:s] scanHexInt:&v]) return nil;
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                           green:((v >> 8) & 0xFF) / 255.0
                            blue:(v & 0xFF) / 255.0 alpha:1.0];
}

@interface Tint18PrefsController : PSListController <UIColorPickerViewControllerDelegate>
@end

@implementation Tint18PrefsController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Rooot" target:self];
    }
    return _specifiers;
}

- (UIColor *)currentColor {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    id hex = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("tint"), (__bridge CFStringRef)kDomain);
    UIColor *c = [hex isKindOfClass:[NSString class]] ? ColorFromHex(hex) : nil;
    return c ?: [UIColor colorWithRed:0.31 green:0.64 blue:1.0 alpha:1.0];
}

// Кнопка «Выбрать цвет…»
- (void)pickColor {
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.delegate = self;
    picker.supportsAlpha = NO;
    picker.selectedColor = [self currentColor];
    [self presentViewController:picker animated:YES completion:nil];
}

// Кнопка «Сбросить»
- (void)resetAll {
    SaveValue(@"enabled", nil);
    SaveValue(@"mode", nil);
    SaveValue(@"tint", nil);
    [self reloadSpecifiers];
}

#pragma mark - UIColorPickerViewControllerDelegate

- (void)colorPickerViewController:(UIColorPickerViewController *)vc
                   didSelectColor:(UIColor *)color
                     continuously:(BOOL)continuously {
    if (continuously) return; // пока двигаем ползунок, не перерисовываем
    SaveValue(@"tint", HexFromColor(color));
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)vc {
    SaveValue(@"tint", HexFromColor(vc.selectedColor));
    [self reloadSpecifiers];
}

@end
