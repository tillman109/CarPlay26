#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <notify.h>
#import "AppearanceRelay.h"

// iOS 16's arbiter owns the result of manual and scheduled appearance changes.
@interface UIUserInterfaceStyleArbiter : NSObject
+ (instancetype)sharedInstance;
- (NSInteger)currentStyle;
@end

static void PublishAppearance(NSInteger style, BOOL requested) {
    if (style != UIUserInterfaceStyleLight && style != UIUserInterfaceStyleDark) return;
    static NSInteger lastPublished;
    if (!requested && lastPublished == style) return;
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID) notify_register_check(CP26_APPEARANCE_STATE, &token);
    if (token != NOTIFY_TOKEN_INVALID) notify_set_state(token, style);
    notify_post(style == UIUserInterfaceStyleDark ? CP26_APPEARANCE_DARK : CP26_APPEARANCE_LIGHT);
    lastPublished = style;
}

%group AppearanceUpdates
%hook UIUserInterfaceStyleArbiter
- (void)_updateCurrentStyleAndNotify:(BOOL)notify forReason:(NSInteger)reason {
    %orig;
    PublishAppearance(self.currentStyle, NO);
}
%end
%end

%ctor {
    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = NSClassFromString(@"UIUserInterfaceStyleArbiter");
        if (![cls respondsToSelector:@selector(sharedInstance)] ||
            !class_getInstanceMethod(cls, @selector(currentStyle))) return;
        if (class_getInstanceMethod(cls, @selector(_updateCurrentStyleAndNotify:forReason:))) {
            %init(AppearanceUpdates);
        }
        int token;
        notify_register_dispatch(CP26_APPEARANCE_REQUEST, &token, dispatch_get_main_queue(), ^(int ignored) {
            PublishAppearance([(UIUserInterfaceStyleArbiter *)[cls sharedInstance] currentStyle], YES);
        });
        PublishAppearance([(UIUserInterfaceStyleArbiter *)[cls sharedInstance] currentStyle], YES);
    });
}
