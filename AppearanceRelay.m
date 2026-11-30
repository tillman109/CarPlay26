#import <UIKit/UIKit.h>
#import <notify.h>
#import "AppearanceRelay.h"

// Observe the handset scene in SpringBoard. Template hosts can have their
// own forced appearance and may have no handset scene at all.
@interface CP26HandsetProbe : UIView
@end
@implementation CP26HandsetProbe
- (void)publish {
    UIWindowScene *scene = self.window.windowScene;
    if (!scene || scene.screen != UIScreen.mainScreen) return;
    UIUserInterfaceStyle style = scene.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) style = self.traitCollection.userInterfaceStyle;
    if (style != UIUserInterfaceStyleLight && style != UIUserInterfaceStyleDark) return;
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID &&
        notify_register_check(CP26_APPEARANCE_STATE, &token) != NOTIFY_STATUS_OK) return;
    uint64_t previous = 0;
    notify_get_state(token, &previous);
    if (previous != (uint64_t)style && notify_set_state(token, style) == NOTIFY_STATUS_OK)
        notify_post(CP26_APPEARANCE_STATE);
}
- (void)didMoveToWindow { [super didMoveToWindow]; [self publish]; }
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    [self publish];
}
@end

static void AttachHandsetProbe(void) {
    static CP26HandsetProbe *probe;
    if (probe.window && !probe.window.hidden) { [probe publish]; return; }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *phone = (UIWindowScene *)scene;
        if (phone.screen != UIScreen.mainScreen || phone.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomCarPlay) continue;
        for (UIWindow *window in phone.windows) {
            if (window.hidden) continue;
            if (!probe) {
                probe = [CP26HandsetProbe new];
                probe.hidden = YES;
                probe.userInteractionEnabled = NO;
            }
            [window addSubview:probe];
            return;
        }
    }
}
__attribute__((constructor)) static void ObserveHandset(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSString *name in @[UIWindowDidBecomeVisibleNotification, UIWindowDidBecomeKeyNotification,
                                 UISceneDidActivateNotification, UIApplicationDidBecomeActiveNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) { AttachHandsetProbe(); }];
        }
        AttachHandsetProbe();
    });
}
