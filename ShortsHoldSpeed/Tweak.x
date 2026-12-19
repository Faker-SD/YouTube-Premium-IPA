// ShortsHoldSpeed
// En los Shorts: mantener presionada la pantalla = velocidad 2x.
// Al soltar, vuelve a la velocidad que tenía antes.

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#define HOLD_RATE 2.0f
#define HOLD_DELAY 0.25 // segundos que hay que mantener antes de acelerar

@interface YTSingleVideoController : NSObject
@property (nonatomic, assign, readonly) float playbackRate;
@end

@interface YTPlayerViewController : UIViewController
@property (nonatomic, assign, readonly) YTSingleVideoController *activeVideo;
@end

@interface YTReelPlayerViewController : UIViewController
@property (nonatomic, strong, readwrite) YTPlayerViewController *player;
@end

@interface YTReelContentView : UIView <UIGestureRecognizerDelegate>
- (void)shs_handleHold:(UILongPressGestureRecognizer *)gesture;
- (void)shs_cancelOtherGestures:(UIGestureRecognizer *)mine;
@end

static const void *kSHSGestureKey = &kSHSGestureKey;
static const void *kSHSPrevRateKey = &kSHSPrevRateKey;
static const void *kSHSBadgeKey = &kSHSBadgeKey;

// Busca el controlador del Short que contiene esta vista
static YTPlayerViewController *SHSPlayerForView(UIView *view) {
    UIResponder *r = view;
    Class reelClass = objc_getClass("YTReelPlayerViewController");
    while (r) {
        if (reelClass && [r isKindOfClass:reelClass]) {
            YTReelPlayerViewController *reel = (YTReelPlayerViewController *)r;
            if ([reel respondsToSelector:@selector(player)]) {
                id p = reel.player;
                Class pc = objc_getClass("YTPlayerViewController");
                return (p && pc && [p isKindOfClass:pc]) ? p : nil;
            }
        }
        r = r.nextResponder;
    }
    return nil;
}

// YouTube cambia entre versiones si la velocidad es float o double.
// Se revisa la firma real del método para mandar/leer el tipo correcto
// (mandar el tipo equivocado da un valor ~0 = cámara lenta).
static BOOL SHSCallSetRate(id obj, float rate) {
    SEL sel = @selector(setPlaybackRate:);
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    const char *t = sig.numberOfArguments >= 3 ? [sig getArgumentTypeAtIndex:2] : NULL;
    if (!t) return NO;
    if (t[0] == 'f') {
        ((void (*)(id, SEL, float))objc_msgSend)(obj, sel, rate);
    } else if (t[0] == 'd') {
        ((void (*)(id, SEL, double))objc_msgSend)(obj, sel, (double)rate);
    } else {
        return NO;
    }
    return YES;
}

static float SHSReadRate(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return 0;
    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    const char *t = sig.methodReturnType;
    if (!t) return 0;
    if (t[0] == 'f') return ((float (*)(id, SEL))objc_msgSend)(obj, sel);
    if (t[0] == 'd') return (float)((double (*)(id, SEL))objc_msgSend)(obj, sel);
    return 0;
}

static float SHSCurrentRate(YTPlayerViewController *player) {
    float rate = 0;
    @try {
        rate = SHSReadRate(player, NSSelectorFromString(@"currentPlaybackRate"));
        if (rate <= 0) {
            id video = [player respondsToSelector:@selector(activeVideo)] ? player.activeVideo : nil;
            rate = SHSReadRate(video, @selector(playbackRate));
        }
    } @catch (NSException *e) {}
    // Si la velocidad guardada es rara (ej. quedó lenta por el bug anterior), volver a normal.
    return (rate >= 0.5f && rate < 2.0f) ? rate : 1.0f;
}

// Cambia la velocidad igual que YouTube Plus: setPlaybackRate: en el reproductor.
// Todo va protegido para que un cambio interno de YouTube no cierre la app.
static void SHSSetRate(YTPlayerViewController *player, float rate) {
    if (!player) return;
    @try {
        if (SHSCallSetRate(player, rate)) return;
        id video = [player respondsToSelector:@selector(activeVideo)] ? player.activeVideo : nil;
        SHSCallSetRate(video, rate);
    } @catch (NSException *e) {
        NSLog(@"[ShortsHoldSpeed] no se pudo cambiar la velocidad: %@", e);
    }
}

// Etiqueta "2x ▶▶" que aparece arriba mientras se mantiene presionado
static UILabel *SHSBadge(UIView *host) {
    UILabel *badge = objc_getAssociatedObject(host, kSHSBadgeKey);
    if (!badge) {
        badge = [[UILabel alloc] init];
        badge.text = @"  2x ▶▶  ";
        badge.font = [UIFont boldSystemFontOfSize:15];
        badge.textColor = UIColor.whiteColor;
        badge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
        badge.layer.cornerRadius = 15;
        badge.layer.masksToBounds = YES;
        badge.textAlignment = NSTextAlignmentCenter;
        badge.alpha = 0;
        badge.userInteractionEnabled = NO;
        objc_setAssociatedObject(host, kSHSBadgeKey, badge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (badge.superview != host) [host addSubview:badge];
    [badge sizeToFit];
    CGRect f = badge.frame;
    f.size.height = 30;
    f.origin.x = (host.bounds.size.width - f.size.width) / 2.0;
    f.origin.y = host.safeAreaInsets.top + 60;
    badge.frame = f;
    [host bringSubviewToFront:badge];
    return badge;
}

static BOOL SHSIsScroll(UIGestureRecognizer *g) {
    return [g isKindOfClass:[UIPanGestureRecognizer class]] || [g isKindOfClass:[UISwipeGestureRecognizer class]];
}

static BOOL SHSIsLongPress(UIGestureRecognizer *g) {
    // Incluye gestos personalizados de YouTube que también son "mantener presionado"
    return [g isKindOfClass:[UILongPressGestureRecognizer class]] ||
           [g respondsToSelector:NSSelectorFromString(@"minimumPressDuration")];
}

%hook YTReelContentView

- (void)didMoveToWindow {
    %orig;
    if (!self.window || objc_getAssociatedObject(self, kSHSGestureKey)) return;

    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(shs_handleHold:)];
    hold.minimumPressDuration = HOLD_DELAY;
    hold.numberOfTouchesRequired = 1;
    hold.cancelsTouchesInView = YES;
    hold.delegate = self;
    [self addGestureRecognizer:hold];
    objc_setAssociatedObject(self, kSHSGestureKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

%new
- (void)shs_handleHold:(UILongPressGestureRecognizer *)gesture {
    YTPlayerViewController *player = SHSPlayerForView(self);
    if (!player) return;

    switch (gesture.state) {
        case UIGestureRecognizerStateBegan: {
            [self shs_cancelOtherGestures:gesture];
            objc_setAssociatedObject(self, kSHSPrevRateKey, @(SHSCurrentRate(player)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            SHSSetRate(player, HOLD_RATE);
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
            UILabel *badge = SHSBadge(self);
            [UIView animateWithDuration:0.15 animations:^{ badge.alpha = 1; }];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed: {
            NSNumber *prev = objc_getAssociatedObject(self, kSHSPrevRateKey);
            if (!prev) break; // nunca llegó a acelerar
            SHSSetRate(player, prev.floatValue);
            objc_setAssociatedObject(self, kSHSPrevRateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UILabel *badge = objc_getAssociatedObject(self, kSHSBadgeKey);
            [UIView animateWithDuration:0.15 animations:^{ badge.alpha = 0; }];
            break;
        }
        default:
            break;
    }
}

// Que nuestro "mantener presionado" gane sobre el menú de YouTube en el Short,
// pero sin bloquear el deslizar hacia arriba/abajo para cambiar de Short.
// Apenas tocas un Short (antes de que empiece cualquier gesto) se apagan los
// "mantener presionado" de YouTube en esa zona, para que el nuestro no tenga
// que esperar a que el de YouTube termine (eso hacía que el 2x saliera al soltar).
%new
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIGestureRecognizer *mine = objc_getAssociatedObject(self, kSHSGestureKey);
    if (gestureRecognizer != mine) return YES;
    for (UIView *v = touch.view; v; v = v.superview) {
        for (UIGestureRecognizer *g in v.gestureRecognizers) {
            if (g != mine && SHSIsLongPress(g) && g.enabled) g.enabled = NO;
        }
        if (v == self.window) break;
    }
    return YES;
}

%new
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (gestureRecognizer != objc_getAssociatedObject(self, kSHSGestureKey)) return NO;
    return SHSIsLongPress(other);
}

%new
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}

%new
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return SHSIsScroll(other);
}

// Cancela cualquier otro gesto (como el menú de YouTube) que esté por activarse
%new
- (void)shs_cancelOtherGestures:(UIGestureRecognizer *)mine {
    UIView *hit = [self hitTest:[mine locationInView:self] withEvent:nil] ?: self;
    for (UIView *v = hit; v; v = v.superview) {
        for (UIGestureRecognizer *g in v.gestureRecognizers) {
            if (g == mine || SHSIsScroll(g) || SHSIsLongPress(g) || !g.enabled) continue;
            g.enabled = NO;
            g.enabled = YES;
        }
        if (v == self.window) break;
    }
}

%end

// Return YouTube Dislike: deja el aviso de "enviar tus likes/dislikes"
// respondido como "Cancel" para que no vuelva a salir al abrir la app.
// Los dislikes se siguen mostrando; solo no se envían tus votos.
%ctor {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:@"RYD-DID-SHOW-VOTE-SUBMISSION-ALERT"]) {
        [d setBool:YES forKey:@"RYD-DID-SHOW-VOTE-SUBMISSION-ALERT"];
        if (![d objectForKey:@"RYD-VOTE-SUBMISSION"]) {
            [d setBool:NO forKey:@"RYD-VOTE-SUBMISSION"];
        }
    }
}

// Versión: la IPA lleva una versión única por build (ej. 21.13.6.8) para que
// iOS deje instalar los updates encima. Dentro de la app se devuelve la versión
// real (SHSRealVersion) para que YouTube y el login de Google no noten el cambio.
%hook NSBundle

- (id)objectForInfoDictionaryKey:(NSString *)key {
    if (self == [NSBundle mainBundle] && [key isEqualToString:@"CFBundleShortVersionString"]) {
        id real = %orig(@"SHSRealVersion");
        if ([real isKindOfClass:[NSString class]]) return real;
    }
    return %orig;
}

- (NSDictionary *)infoDictionary {
    NSDictionary *d = %orig;
    if (self != [NSBundle mainBundle]) return d;
    NSString *real = d[@"SHSRealVersion"];
    if (![real isKindOfClass:[NSString class]] || [d[@"CFBundleShortVersionString"] isEqual:real]) return d;
    static NSDictionary *patched = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *m = [d mutableCopy];
        m[@"CFBundleShortVersionString"] = real;
        patched = [m copy];
    });
    return patched;
}

%end
