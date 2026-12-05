// Tint18 — Tweak.x, версия v1.0 (исправленная сборка)
// Ключи настроек: enabled, iconStyle (none/dark/light/color), tintColor (#RRGGBB), hideLabels, bigIcons
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <notify.h>
#import <math.h>
#import <objc/runtime.h>
#import <objc/message.h>

extern void MSHookMessageEx(Class cls, SEL sel, IMP hook, IMP *old);

#if !__has_feature(objc_arc)
  #define T18_RETAIN(obj)      [obj retain]
  #define T18_RELEASE(obj)     [obj release]
  #define T18_AUTORELEASE(obj) [obj autorelease]
#else
  #define T18_RETAIN(obj)      obj
  #define T18_RELEASE(obj)     ((void)obj)
  #define T18_AUTORELEASE(obj) obj
#endif

static NSString * const kT18PlistPath   = @"/var/mobile/Library/Preferences/com.tint18.prefs.plist";
static NSString * const kT18NotifyName  = @"com.tint18.notify.prefsChanged";
static NSString * const kT18OverlayName = @"Tint18Overlay";

static char kT18OrigFrameKey = 0;
static char kT18CacheImgKey  = 0;
static char kT18CacheKeyKey  = 0;

static NSMutableDictionary *gPrefs = nil;
static IMP  t18_origLabelLayout = NULL;
static int  gLabelHookInstalled = 0;
static int  gFixingFrame = 0;
static int  gNotifyToken = 0;
static NSTimer  *t18PollTimer = nil;
static NSString *gLastPrefsDesc = nil;

static NSMutableArray *t18StyleButtons = nil;
static NSMutableArray *t18ColorButtons = nil;
static UISwitch *t18SwEnabled = nil;
static UISwitch *t18SwLabels  = nil;
static UISwitch *t18SwBig     = nil;

static void SaveAll(void);
static void t18ReloadPrefs(void);
static void t18ApplyAllSoon(void);
static void t18PollTick(NSTimer *t);
static UIColor *t18ColorFromHex(NSString *hex);

#pragma mark - Класс панели (объявление)

@interface T18PanelController : NSObject
+ (instancetype)shared;
- (void)installFloat;
- (void)toggle;
- (void)refreshState;
- (void)buildPanel;
- (void)styleTapped:(id)sender;
- (void)colorTapped:(id)sender;
- (void)switchChanged:(id)sender;
- (void)closeTapped:(id)sender;
@end

#pragma mark - Настройки

static NSMutableDictionary *t18Prefs(void) {
  if (!gPrefs) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kT18PlistPath];
    gPrefs = T18_RETAIN(d ? [d mutableCopy] : [NSMutableDictionary dictionary]);
  }
  return gPrefs;
}

static void t18ReloadPrefs(void) {
  if (gPrefs) { T18_RELEASE(gPrefs); gPrefs = nil; }
  NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kT18PlistPath];
  gPrefs = T18_RETAIN(d ? [d mutableCopy] : [NSMutableDictionary dictionary]);
}

static BOOL t18On(void) {
  id v = [t18Prefs() objectForKey:@"enabled"];
  return v ? [v boolValue] : YES;
}
static BOOL t18HideLabels(void) { return [[t18Prefs() objectForKey:@"hideLabels"] boolValue]; }
static BOOL t18BigIcons(void)   { return [[t18Prefs() objectForKey:@"bigIcons"]   boolValue]; }
static NSString *t18Style(void)     { return [t18Prefs() objectForKey:@"iconStyle"] ?: @"none"; }
static NSString *t18ColorHex(void)  { return [t18Prefs() objectForKey:@"tintColor"] ?: @"#FF5500"; }

static void SaveAll(void) {
  if (!gPrefs) t18ReloadPrefs();
  [gPrefs writeToFile:kT18PlistPath atomically:YES];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    notify_post(kT18NotifyName.UTF8String);
  });
}

static NSArray *t18Swatches(void) {
  static NSArray *list = nil;
  if (!list) list = T18_RETAIN([@[@"#FF5500", @"#FFB300", @"#33CC66", @"#00A8FF", @"#5A5AFF", @"#AA55FF", @"#FF55A8", @"#FF3B30"] copy]);
  return list;
}
static NSArray *t18StyleNames(void) {
  static NSArray *list = nil;
  if (!list) list = T18_RETAIN([@[@"none", @"dark", @"light", @"color"] copy]);
  return list;
}
static NSArray *t18StyleTitles(void) {
  static NSArray *list = nil;
  if (!list) list = T18_RETAIN([@[@"Выкл", @"Тёмные", @"Светлые", @"Цвет"] copy]);
  return list;
}

static UIColor *t18ColorFromHex(NSString *hex) {
  if (!hex) return [UIColor colorWithRed:1.0 green:0.4 blue:0.0 alpha:1.0];
  NSString *s = [[hex stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
  unsigned value = 0;
  [[NSScanner scannerWithString:s] scanHexInt:&value];
  return [UIColor colorWithRed:((value >> 16) & 0xFF) / 255.0
                         green:((value >> 8) & 0xFF) / 255.0
                          blue:(value & 0xFF) / 255.0
                         alpha:1.0];
}

#pragma mark - Обработка иконок

static UIImage *t18ProcessImage(UIImage *src) {
  if (!src) return nil;
  NSString *style = t18Style();
  CGImageRef cg = src.CGImage;
  if (!cg) return nil;
  size_t w = CGImageGetWidth(cg);
  size_t h = CGImageGetHeight(cg);
  if (w == 0 || h == 0) return nil;
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space, kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (!ctx) return nil;
  CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
  CGRect rect = CGRectMake(0, 0, (CGFloat)w, (CGFloat)h);
  CGContextDrawImage(ctx, rect, cg);
  CGContextSetBlendMode(ctx, kCGBlendModeNormal);
  if ([style isEqualToString:@"dark"]) {
    CGContextSetRGBFillColor(ctx, 0.0, 0.0, 0.0, 0.55);
    CGContextFillRect(ctx, rect);
  } else if ([style isEqualToString:@"light"]) {
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.45);
    CGContextFillRect(ctx, rect);
  } else if ([style isEqualToString:@"color"]) {
    UIColor *c = t18ColorFromHex(t18ColorHex());
    CGFloat cr = 0, cg2 = 0, cb = 0, ca = 1;
    [c getRed:&cr green:&cg2 blue:&cb alpha:&ca];
    CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
    CGContextSetRGBFillColor(ctx, cr, cg2, cb, 1.0);
    CGContextFillRect(ctx, rect);
    CGContextSetBlendMode(ctx, kCGBlendModeNormal);
  } else {
    CGContextRelease(ctx);
    return nil;
  }
  CGImageRef out = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  UIImage *img = [[UIImage alloc] initWithCGImage:out scale:src.scale orientation:UIImageOrientationUp];
  CGImageRelease(out);
  return T18_AUTORELEASE(img);
}

static SEL gImageSel = nil;

static UIImage *t18GetImage(id self) {
  if (!self) return nil;
  @try {
    if (!gImageSel) {
      NSArray *names = @[@"image", @"displayedImage", @"iconImage", @"currentImage"];
      for (NSString *n in names) {
        SEL s = NSSelectorFromString(n);
        if ([self respondsToSelector:s]) { gImageSel = s; break; }
      }
    }
    if (gImageSel) {
      UIImage *(*msgSendImage)(id, SEL) = (UIImage *(*)(id, SEL))objc_msgSend;
      UIImage *img = msgSendImage(self, gImageSel);
      if ([img isKindOfClass:[UIImage class]]) return img;
    }
    for (UIView *v in [(UIView *)self subviews]) {
      if ([v isKindOfClass:[UIImageView class]]) {
        UIImageView *iv = (UIImageView *)v;
        if (iv.image) return iv.image;
      }
    }
  } @catch (NSException *e) {}
  return nil;
}

static void t18RemoveOverlay(id self) {
  @try {
    UIView *v = (UIView *)self;
    NSMutableArray *toRemove = [NSMutableArray array];
    for (CALayer *l in v.layer.sublayers) {
      if ([l.name isEqualToString:kT18OverlayName]) [toRemove addObject:l];
    }
    for (CALayer *l in toRemove) [l removeFromSuperlayer];
  } @catch (NSException *e) {}
}

static void t18ApplyOverlay(id self) {
  @try {
    UIView *v = (UIView *)self;
    NSString *style = t18On() ? t18Style() : @"none";
    if ([style isEqualToString:@"none"]) { t18RemoveOverlay(self); return; }
    UIImage *src = t18GetImage(self);
    if (!src) { t18RemoveOverlay(self); return; }

    NSString *cacheKey = [NSString stringWithFormat:@"%p|%@", src, style];
    if ([style isEqualToString:@"color"]) {
      cacheKey = [cacheKey stringByAppendingFormat:@"|%@", t18ColorHex()];
    }
    UIImage *cached = objc_getAssociatedObject(self, &kT18CacheImgKey);
    NSString *cachedKey = objc_getAssociatedObject(self, &kT18CacheKeyKey);
    UIImage *img = cached;
    if (!img || ![cachedKey isEqualToString:cacheKey]) {
      img = t18ProcessImage(src);
      if (!img) { t18RemoveOverlay(self); return; }
      objc_setAssociatedObject(self, &kT18CacheImgKey, img, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      objc_setAssociatedObject(self, &kT18CacheKeyKey, cacheKey, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CALayer *overlay = nil;
    for (CALayer *l in v.layer.sublayers) {
      if ([l.name isEqualToString:kT18OverlayName]) { overlay = l; break; }
    }
    if (!overlay) {
      overlay = T18_AUTORELEASE([[CALayer alloc] init]);
      overlay.name = kT18OverlayName;
      [v.layer addSublayer:overlay];
    }
    overlay.zPosition = 999.0;
    overlay.contents = (id)img.CGImage;
    overlay.contentsScale = src.scale;
    overlay.frame = v.bounds;
    overlay.cornerRadius = v.layer.cornerRadius;
    overlay.masksToBounds = YES;
  } @catch (NSException *e) {}
}

static void t18AdjustFrame(id self) {
  @try {
    UIView *v = (UIView *)self;
    NSValue *orig = objc_getAssociatedObject(self, &kT18OrigFrameKey);
    if (!t18On() || !t18BigIcons()) {
      if (orig) {
        CGRect of = [orig CGRectValue];
        if (fabs(of.origin.x - v.frame.origin.x) > 0.5 || fabs(of.origin.y - v.frame.origin.y) > 0.5 ||
            fabs(of.size.width - v.frame.size.width) > 0.5 || fabs(of.size.height - v.frame.size.height) > 0.5) {
          [UIView performWithoutAnimation:^{ v.frame = of; }];
        }
        objc_setAssociatedObject(self, &kT18OrigFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      }
      return;
    }
    if (!orig) {
      orig = T18_AUTORELEASE([[NSValue alloc] initWithCGRect:v.frame]);
      objc_setAssociatedObject(self, &kT18OrigFrameKey, orig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGRect f = v.frame;
    CGFloat side = MIN(f.size.width, f.size.height);
    CGFloat newSide = side * 1.10;
    if (fabs(newSide - f.size.width) < 0.5 && fabs(newSide - f.size.height) < 0.5) return;
    [UIView performWithoutAnimation:^{
      v.frame = CGRectMake(f.origin.x - (newSide - f.size.width) / 2.0,
                           f.origin.y - (newSide - f.size.height) / 2.0,
                           newSide, newSide);
    }];
  } @catch (NSException *e) {}
}

static void t18ApplyLabelsAround(id self) {
  @try {
    UIView *v = (UIView *)self;
    UIView *container = v.superview ?: v;
    for (UIView *s in container.subviews) {
      NSString *cls = NSStringFromClass([s class]);
      if ([cls containsString:@"Label"]) {
        if (t18On() && t18HideLabels()) {
          if (s.alpha > 0.0) s.alpha = 0.0;
        } else if (s.alpha < 1.0) {
          s.alpha = 1.0;
        }
      }
    }
  } @catch (NSException *e) {}
}

#pragma mark - Хук подписей

static void t18LabelLayoutHook(id self, SEL _cmd) {
  if (t18_origLabelLayout) {
    ((void (*)(id, SEL))t18_origLabelLayout)(self, _cmd);
  }
  @try {
    if (t18On() && t18HideLabels()) {
      [(UIView *)self setAlpha:0];
    } else if ([(UIView *)self alpha] < 1.0) {
      [(UIView *)self setAlpha:1];
    }
  } @catch (NSException *e) {}
}

static void t18InstallLabelHook(void) {
  if (gLabelHookInstalled) return;
  @try {
    Class cls = NSClassFromString(@"SBIconLabelView");
    if (!cls) cls = NSClassFromString(@"SBIconLabel");
    if (!cls) return;
    MSHookMessageEx(cls, @selector(layoutSubviews), (IMP)&t18LabelLayoutHook, &t18_origLabelLayout);
    gLabelHookInstalled = 1;
  } @catch (NSException *e) {}
}

#pragma mark - Полный проход

static void t18WalkViews(UIView *v) {
  @try {
    NSString *cls = NSStringFromClass([v class]);
    if ([cls containsString:@"SBIconImageView"]) {
      t18ApplyOverlay(v);
      t18AdjustFrame(v);
      t18ApplyLabelsAround(v);
    }
    for (UIView *s in v.subviews) t18WalkViews(s);
  } @catch (NSException *e) {}
}

static void t18ApplyAllNow(void) {
  @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
#pragma clang diagnostic pop
      t18WalkViews(w);
    }
  } @catch (NSException *e) {}
}

static void t18ApplyAllSoon(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    t18ApplyAllNow();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      t18ApplyAllNow();
    });
  });
}

static void t18PollTick(NSTimer *t) {
  @try {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kT18PlistPath];
    if (!d) return;
    NSString *desc = [d description];
    if (![desc isEqualToString:gLastPrefsDesc]) {
      if (gLastPrefsDesc) T18_RELEASE(gLastPrefsDesc);
      gLastPrefsDesc = T18_RETAIN(desc);
      t18ReloadPrefs();
      [[T18PanelController shared] refreshState];
      t18ApplyAllSoon();
    }
  } @catch (NSException *e) {}
}

static UIWindow *t18FloatWindow = nil;
static UIWindow *t18PanelWindow = nil;

@implementation T18PanelController

+ (instancetype)shared {
  static T18PanelController *s = nil;
  if (!s) s = T18_RETAIN([[self alloc] init]);
  return s;
}

- (void)installFloat {
  if (t18FloatWindow) { [self refreshState]; return; }
  CGRect s = [UIScreen mainScreen].bounds;
  t18FloatWindow = T18_RETAIN([[UIWindow alloc] initWithFrame:CGRectMake(s.size.width - 52.0, s.size.height * 0.42, 44.0, 44.0)]);
  t18FloatWindow.windowLevel = 2100.0;
  t18FloatWindow.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.85];
  t18FloatWindow.layer.cornerRadius = 12.0;
  t18FloatWindow.layer.masksToBounds = YES;
  t18FloatWindow.hidden = YES;

  UIButton *btn = T18_RETAIN([[UIButton alloc] initWithFrame:t18FloatWindow.bounds]);
  [btn setTitle:@"T" forState:UIControlStateNormal];
  btn.titleLabel.font = [UIFont boldSystemFontOfSize:18.0];
  [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  btn.backgroundColor = [UIColor colorWithRed:1.0 green:0.4 blue:0.0 alpha:0.9];
  btn.layer.cornerRadius = 12.0;
  [btn addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
  [t18FloatWindow addSubview:btn];
  [self refreshState];
}

- (void)toggle {
  if (!t18PanelWindow) [self buildPanel];
  t18PanelWindow.hidden = !t18PanelWindow.hidden;
  if (!t18PanelWindow.hidden) [t18PanelWindow makeKeyAndVisible];
  [self refreshState];
}

- (void)buildPanel {
  CGRect s = [UIScreen mainScreen].bounds;
  CGFloat pw = 300.0, ph = 430.0;
  t18PanelWindow = T18_RETAIN([[UIWindow alloc] initWithFrame:CGRectMake((s.size.width - pw) / 2.0, (s.size.height - ph) / 2.0, pw, ph)]);
  t18PanelWindow.windowLevel = 2150.0;
  t18PanelWindow.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.95];
  t18PanelWindow.layer.cornerRadius = 16.0;
  t18PanelWindow.layer.masksToBounds = YES;
  t18PanelWindow.layer.borderWidth = 1.0;
  t18PanelWindow.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
  t18PanelWindow.hidden = YES;

  CGFloat x = 16.0, w = pw - 32.0;

  UILabel *title = T18_AUTORELEASE([[UILabel alloc] initWithFrame:CGRectMake(x, 16.0, w - 40.0, 28.0)]);
  title.text = @"Tint18";
  title.font = [UIFont boldSystemFontOfSize:19.0];
  title.textColor = [UIColor whiteColor];
  [t18PanelWindow addSubview:title];

  UIButton *close = T18_AUTORELEASE([[UIButton alloc] initWithFrame:CGRectMake(pw - 46.0, 12.0, 30.0, 30.0)]);
  [close setTitle:@"✕" forState:UIControlStateNormal];
  close.titleLabel.font = [UIFont systemFontOfSize:16.0];
  [close setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.8] forState:UIControlStateNormal];
  [close addTarget:self action:@selector(closeTapped:) forControlEvents:UIControlEventTouchUpInside];
  [t18PanelWindow addSubview:close];

  t18StyleButtons = T18_RETAIN([[NSMutableArray alloc] init]);
  NSArray *titles = t18StyleTitles();
  CGFloat bw = (w - 18.0) / 4.0;
  for (int i = 0; i < 4; i++) {
    UIButton *b = T18_AUTORELEASE([[UIButton alloc] initWithFrame:CGRectMake(x + i * (bw + 6.0), 58.0, bw, 32.0)]);
    [b setTitle:[titles objectAtIndex:i] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:12.0];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.layer.cornerRadius = 8.0;
    b.layer.masksToBounds = YES;
    b.tag = i;
    [b addTarget:self action:@selector(styleTapped:) forControlEvents:UIControlEventTouchUpInside];
    [t18PanelWindow addSubview:b];
    [t18StyleButtons addObject:b];
  }

  t18ColorButtons = T18_RETAIN([[NSMutableArray alloc] init]);
  NSArray *sw = t18Swatches();
  for (int i = 0; i < 8; i++) {
    UIButton *b = T18_AUTORELEASE([[UIButton alloc] initWithFrame:CGRectMake(x + i * 31.0, 106.0, 26.0, 26.0)]);
    b.backgroundColor = t18ColorFromHex([sw objectAtIndex:i]);
    b.layer.cornerRadius = 13.0;
    b.layer.masksToBounds = YES;
    b.tag = i;
    [b addTarget:self action:@selector(colorTapped:) forControlEvents:UIControlEventTouchUpInside];
    [t18PanelWindow addSubview:b];
    [t18ColorButtons addObject:b];
  }

  t18SwEnabled = T18_RETAIN([[UISwitch alloc] initWithFrame:CGRectMake(pw - 67.0, 158.0, 51.0, 31.0)]);
  t18SwEnabled.tag = 0;
  t18SwEnabled.onTintColor = [UIColor colorWithRed:1.0 green:0.4 blue:0.0 alpha:1.0];
  [t18SwEnabled addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
  [t18PanelWindow addSubview:t18SwEnabled];

  UILabel *l1 = T18_AUTORELEASE([[UILabel alloc] initWithFrame:CGRectMake(x, 164.0, pw - 90.0, 20.0)]);
  l1.text = @"Включить твик";
  l1.font = [UIFont systemFontOfSize:14.0];
  l1.textColor = [UIColor whiteColor];
  [t18PanelWindow addSubview:l1];

  t18SwLabels = T18_RETAIN([[UISwitch alloc] initWithFrame:CGRectMake(pw - 67.0, 208.0, 51.0, 31.0)]);
  t18SwLabels.tag = 1;
  t18SwLabels.onTintColor = [UIColor colorWithRed:1.0 green:0.4 blue:0.0 alpha:1.0];
  [t18SwLabels addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
  [t18PanelWindow addSubview:t18SwLabels];

  UILabel *l2 = T18_AUTORELEASE([[UILabel alloc] initWithFrame:CGRectMake(x, 214.0, pw - 90.0, 20.0)]);
  l2.text = @"Убрать подписи";
  l2.font = [UIFont systemFontOfSize:14.0];
  l2.textColor = [UIColor whiteColor];
  [t18PanelWindow addSubview:l2];

  t18SwBig = T18_RETAIN([[UISwitch alloc] initWithFrame:CGRectMake(pw - 67.0, 258.0, 51.0, 31.0)]);
  t18SwBig.tag = 2;
  t18SwBig.onTintColor = [UIColor colorWithRed:1.0 green:0.4 blue:0.0 alpha:1.0];
  [t18SwBig addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
  [t18PanelWindow addSubview:t18SwBig];

  UILabel *l3 = T18_AUTORELEASE([[UILabel alloc] initWithFrame:CGRectMake(x, 264.0, pw - 90.0, 20.0)]);
  l3.text = @"Большие иконки";
  l3.font = [UIFont systemFontOfSize:14.0];
  l3.textColor = [UIColor whiteColor];
  [t18PanelWindow addSubview:l3];

  UILabel *hint = T18_AUTORELEASE([[UILabel alloc] initWithFrame:CGRectMake(x, 310.0, w, 100.0)]);
  hint.text = @"Стиль и цвет — одним касанием. Переключатели дублируются на странице твика в Настройках системы.";
  hint.font = [UIFont systemFontOfSize:12.0];
  hint.textColor = [UIColor colorWithWhite:1.0 alpha:0.6];
  hint.numberOfLines = 0;
  [t18PanelWindow addSubview:hint];
}

- (void)refreshState {
  if (t18FloatWindow) t18FloatWindow.hidden = !t18On();
  if (!t18PanelWindow) return;
  NSString *cur = t18Style();
  for (int i = 0; i < (int)[t18StyleButtons count]; i++) {
    UIButton *b = [t18StyleButtons objectAtIndex:i];
    BOOL sel = [cur isEqualToString:[t18StyleNames() objectAtIndex:i]];
    b.layer.backgroundColor = sel ? [UIColor colorWithRed:1.0 green:0.4 blue:0.0 alpha:0.9].CGColor
                                  : [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
  }
  NSString *curColor = t18ColorHex();
  for (int i = 0; i < (int)[t18ColorButtons count]; i++) {
    UIButton *b = [t18ColorButtons objectAtIndex:i];
    NSString *hex = [t18Swatches() objectAtIndex:i];
    BOOL sel = [hex isEqualToString:curColor];
    b.layer.borderWidth = sel ? 3.0 : 0.0;
    b.layer.borderColor = [UIColor whiteColor].CGColor;
  }
  if (t18SwEnabled) t18SwEnabled.on = t18On();
  if (t18SwLabels)  t18SwLabels.on  = t18HideLabels();
  if (t18SwBig)     t18SwBig.on     = t18BigIcons();
}

- (void)styleTapped:(id)sender {
  NSInteger idx = [(UIButton *)sender tag];
  NSMutableDictionary *p = t18Prefs();
  p[@"iconStyle"] = [t18StyleNames() objectAtIndex:idx];
  SaveAll();
  [self refreshState];
  t18ApplyAllSoon();
}

- (void)colorTapped:(id)sender {
  NSInteger idx = [(UIButton *)sender tag];
  NSMutableDictionary *p = t18Prefs();
  p[@"tintColor"] = [t18Swatches() objectAtIndex:idx];
  p[@"iconStyle"] = @"color";
  SaveAll();
  [self refreshState];
  t18ApplyAllSoon();
}

- (void)switchChanged:(id)sender {
  UISwitch *sw = (UISwitch *)sender;
  NSMutableDictionary *p = t18Prefs();
  if (sw.tag == 0)      p[@"enabled"]    = @(sw.on);
  else if (sw.tag == 1) p[@"hideLabels"] = @(sw.on);
  else                  p[@"bigIcons"]   = @(sw.on);
  SaveAll();
  [self refreshState];
  t18ApplyAllSoon();
}

- (void)closeTapped:(id)sender {
  if (t18PanelWindow) t18PanelWindow.hidden = YES;
}

@end

#pragma mark - Хук иконок

%hook SBIconImageView
- (void)layoutSubviews {
  %orig;
  @try {
    if (gFixingFrame) return;
    gFixingFrame = 1;
    @try {
      t18ApplyOverlay(self);
      t18AdjustFrame(self);
      t18ApplyLabelsAround(self);
    } @catch (NSException *inner) {}
    gFixingFrame = 0;
  } @catch (NSException *outer) {
    gFixingFrame = 0;
  }
}
%end

#pragma mark - Конструктор

%ctor {
  t18ReloadPrefs();
  gLastPrefsDesc = T18_RETAIN([t18Prefs() description]);
  notify_register_dispatch(kT18NotifyName.UTF8String, &gNotifyToken, dispatch_get_main_queue(), ^{
    t18ReloadPrefs();
    [[T18PanelController shared] refreshState];
    t18ApplyAllSoon();
  });
  %init;
  t18PollTimer = T18_RETAIN([NSTimer timerWithTimeInterval:1.5
                                                  repeats:YES
                                                    block:^(NSTimer *t) { t18PollTick(t); }]);
  if (t18PollTimer) {
    [[NSRunLoop mainRunLoop] addTimer:t18PollTimer forMode:NSRunLoopCommonModes];
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    t18InstallLabelHook();
  });
  dispatch_async(dispatch_get_main_queue(), ^{
    [[T18PanelController shared] installFloat];
  });
}
