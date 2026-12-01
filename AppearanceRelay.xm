#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <notify.h>
#import "AppearanceRelay.h"
#import "BadgeRelay.h"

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

// Read only the Messages icon's existing badge. No notification contents,
// badge setters, database reads or extra SpringBoard hooks.
static NSInteger CP26ReadMessagesBadge(void) {
    NSString *bundle = @"com.apple.MobileSMS";
    id controller = CP26BadgeObject(NSClassFromString(@"SBIconController"), @"sharedInstance", nil);
    id manager = CP26BadgeObject(controller, @"iconManager", nil);
    id model = CP26BadgeObject(manager, @"iconModel", nil) ?: CP26BadgeObject(manager, @"model", nil) ?:
               CP26BadgeObject(controller, @"model", nil) ?: CP26BadgeObject(controller, @"iconModel", nil);
    id icon = CP26BadgeObject(model, @"applicationIconForBundleIdentifier:", bundle);
    NSInteger count = CP26BadgeCountFrom(icon);
    if (count >= 0) return count;
    id apps = CP26BadgeObject(NSClassFromString(@"SBApplicationController"), @"sharedInstance", nil);
    id application = CP26BadgeObject(apps, @"applicationWithBundleIdentifier:", bundle);
    return CP26BadgeCountFrom(application);
}

static void CP26PublishMessagesBadge(void) {
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID && notify_register_check(CP26_BADGE_STATE, &token) != NOTIFY_STATUS_OK) return;
    NSInteger count = CP26ReadMessagesBadge();
    // High word: freshness; low word: count+1, zero means unavailable.
    uint64_t state = ((uint64_t)NSDate.date.timeIntervalSince1970 << 32) | (count < 0 ? 0 : (uint64_t)count + 1);
    notify_set_state(token, state);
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
        int badgeRequestToken;
        notify_register_dispatch(CP26_BADGE_REQUEST, &badgeRequestToken, dispatch_get_main_queue(), ^(int ignored) {
            CP26PublishMessagesBadge();
        });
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
