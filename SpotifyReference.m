#import "SpotifyReference.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#import "CommunicationAppearance.h"


// Only surfaces owned or temporarily styled by the Spotify presentation
// participate. UIKit re-resolves their semantic colours on a trait change.
static NSMapTable<UIView *, NSNumber *> *appearanceRoots;
void CP26SpotifyAppearance(UIView *view, BOOL enabled) {
    if (!view) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        appearanceRoots = [NSMapTable weakToStrongObjectsMapTable];
        [NSNotificationCenter.defaultCenter addObserverForName:CP26AppearanceChanged object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            UIUserInterfaceStyle style = CP26HandsetStyle();
            for (UIView *root in appearanceRoots.keyEnumerator.allObjects) {
                if (root.overrideUserInterfaceStyle != style) root.overrideUserInterfaceStyle = style;
            }
        }];
    });
    NSNumber *before = [appearanceRoots objectForKey:view];
    if (enabled && !before) {
        [appearanceRoots setObject:@(view.overrideUserInterfaceStyle) forKey:view];
        view.overrideUserInterfaceStyle = CP26HandsetStyle();
    } else if (!enabled && before) {
        [appearanceRoots removeObjectForKey:view];
        view.overrideUserInterfaceStyle = before.integerValue;
    }
}

@interface CP26ReferenceBackdrop : UIView
@property(nonatomic,strong) CAGradientLayer *field;
@property(nonatomic) UIUserInterfaceStyle appliedStyle;

@end
@implementation CP26ReferenceBackdrop
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.clipsToBounds = YES;
        _field = [CAGradientLayer layer];
        _field.startPoint = CGPointMake(0, 0);
        _field.endPoint = CGPointMake(1, 1);
        [self.layer addSublayer:_field];
        CP26SpotifyAppearance(self, YES);
        [self refreshAppearance];
    }
    return self;
}
- (void)refreshAppearance {
    UIUserInterfaceStyle style = self.overrideUserInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) style = self.traitCollection.userInterfaceStyle;
    if (_appliedStyle == style && _field.colors.count) return;
    _appliedStyle = style;
    BOOL dark = style == UIUserInterfaceStyleDark;
    UIColor *top = dark ? [UIColor colorWithRed:.105 green:.11 blue:.12 alpha:1]
                        : [UIColor colorWithRed:.87 green:.86 blue:.85 alpha:1];
    UIColor *middle = dark ? [UIColor colorWithRed:.17 green:.175 blue:.19 alpha:1]
                           : [UIColor colorWithRed:.95 green:.94 blue:.93 alpha:1];
    UIColor *bottom = dark ? [UIColor colorWithRed:.12 green:.13 blue:.14 alpha:1]
                           : [UIColor colorWithRed:.83 green:.83 blue:.85 alpha:1];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _field.colors = @[(id)top.CGColor, (id)middle.CGColor, (id)bottom.CGColor];
    [CATransaction commit];
}
- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    [super setOverrideUserInterfaceStyle:style];
    if (_field) [self refreshAppearance];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self refreshAppearance];
    [self setNeedsLayout];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self refreshAppearance];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [self refreshAppearance];
    CGRect rect = self.window ? [self convertRect:self.window.bounds fromView:self.window] : self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _field.frame = rect;
    [CATransaction commit];
}
@end

void CP26SpotifyAppearanceReport(NSMutableString *out) {
    [out appendFormat:@"APPEARANCE handset=%ld (0=unavailable 1=light 2=dark)\n",(long)CP26HandsetStyle()];
    for (UIView *root in appearanceRoots.keyEnumerator.allObjects) {
        if (!root.window) continue;
        [out appendFormat:@"%@ scene=%ld override=%ld effective=%ld",NSStringFromClass(root.class),
            (long)root.window.windowScene.traitCollection.userInterfaceStyle,
            (long)root.overrideUserInterfaceStyle,(long)root.traitCollection.userInterfaceStyle];
        if ([root isKindOfClass:CP26ReferenceBackdrop.class])
            [out appendFormat:@" gradient=%ld",(long)((CP26ReferenceBackdrop *)root).appliedStyle];
        [out appendString:@"\n"];
    }
}

UIView *CP26ReferenceCanvas(void) { return [CP26ReferenceBackdrop new]; }

UIView *CP26HitVisibleControl(UIView *v, UIView *space, CGPoint point, UIEvent *event) {
    UIWindow *window=[space isKindOfClass:UIWindow.class] ? (UIWindow *)space : space.window;
    if (!v || !v.window || v.window!=window || !v.userInteractionEnabled) return nil;
    for (UIView *a=v; a; a=a.superview) {
        if (a.hidden || a.alpha<=.01 || !a.userInteractionEnabled) return nil;
    }
    CGPoint local=[v convertPoint:point fromView:space];
    return CGRectContainsPoint(v.bounds,local) ? [v hitTest:local withEvent:event] : nil;
}
void CP26ReportHit(NSMutableString *out, NSString *role, UIView *v) {
    UIWindow *w=v.window;
    if (!w || v.hidden || CGRectIsEmpty(v.bounds)) return;
    CGRect box=[v convertRect:v.bounds toView:w];
    const CGPoint samples[]={{.5,.5},{.18,.5},{.82,.5}};
    unsigned hits=0;
    for (NSUInteger i=0;i<3;i++) {
        CGPoint p=CGPointMake(box.origin.x+box.size.width*samples[i].x,box.origin.y+box.size.height*samples[i].y);
        UIView *hit=[w hitTest:p withEvent:nil];
        if (hit==v || [hit isDescendantOfView:v]) hits|=1<<i;
    }
    [out appendFormat:@"HIT %@ frame=%@ centre=%d left=%d right=%d\n",role,NSStringFromCGRect(box),
        !!(hits&1),!!(hits&2),!!(hits&4)];
}

static char glassKey;
void CP26GlassPill(UIView *view, CGFloat radius) {
    if (!view) return;
    UIVisualEffectView *effect = objc_getAssociatedObject(view,&glassKey);
    if (!effect) {
        effect = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
        effect.userInteractionEnabled = NO; effect.accessibilityElementsHidden = YES;
        effect.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        effect.clipsToBounds = YES;
        effect.layer.cornerCurve = kCACornerCurveContinuous;
        effect.layer.borderColor = [UIColor colorWithWhite:1 alpha:.19].CGColor;
        effect.layer.borderWidth = .55;
        effect.contentView.backgroundColor = [UIColor colorWithWhite:.51 alpha:.12];
        [view insertSubview:effect atIndex:0];
        objc_setAssociatedObject(view,&glassKey,effect,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!CGRectEqualToRect(effect.frame,view.bounds)) effect.frame=view.bounds;
    if (effect.layer.cornerRadius!=radius) effect.layer.cornerRadius=radius;
}
void CP26RemoveGlass(UIView *view) {
    [((UIView *)objc_getAssociatedObject(view,&glassKey)) removeFromSuperview];
    objc_setAssociatedObject(view,&glassKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@interface CP26PlacedViews ()
@property(nonatomic,strong) NSMapTable<UIView *,NSValue *> *original;
@property(nonatomic,strong) NSMapTable<UIView *,NSValue *> *applied;
@end
// UIKit may replace just a height or origin while our width is still applied.
// Reconcile each coordinate independently to retain the newest native layout.
static CGRect NativeRect(CGRect now, CGRect applied, CGRect original) {
    return CGRectMake(now.origin.x==applied.origin.x ? original.origin.x : now.origin.x,
        now.origin.y==applied.origin.y ? original.origin.y : now.origin.y,
        now.size.width==applied.size.width ? original.size.width : now.size.width,
        now.size.height==applied.size.height ? original.size.height : now.size.height);
}
@implementation CP26PlacedViews
- (instancetype)init {
    if ((self=[super init])) {
        _original=[NSMapTable weakToStrongObjectsMapTable];
        _applied=[NSMapTable weakToStrongObjectsMapTable];
    }
    return self;
}
- (void)place:(UIView *)view in:(UIView *)space rect:(CGRect)rect {
    if (!view.superview || !space || CGRectIsEmpty(rect) || !CGAffineTransformIsIdentity(view.transform)) return;
    CGRect dest = [space convertRect:rect toView:view.superview];
    NSValue *last = [_applied objectForKey:view];
    if (!last || !CGRectEqualToRect(last.CGRectValue,view.frame)) {
        CGRect base=last ? NativeRect(view.frame,last.CGRectValue,[_original objectForKey:view].CGRectValue) : view.frame;
        [_original setObject:[NSValue valueWithCGRect:base] forKey:view];
    }
    if (!CGRectEqualToRect(view.frame,dest)) view.frame=dest;
    [_applied setObject:[NSValue valueWithCGRect:view.frame] forKey:view];
}
- (void)restoreView:(UIView *)view {
    NSValue *old=[_original objectForKey:view], *last=[_applied objectForKey:view];
    if (old && last) {
        CGRect native=NativeRect(view.frame,last.CGRectValue,old.CGRectValue);
        if (!CGRectEqualToRect(view.frame,native)) view.frame=native;
        [view.superview setNeedsLayout];
    }
    [_original removeObjectForKey:view]; [_applied removeObjectForKey:view];
}
- (void)restore {
    for (UIView *view in _original.keyEnumerator.allObjects) [self restoreView:view];
}
@end
