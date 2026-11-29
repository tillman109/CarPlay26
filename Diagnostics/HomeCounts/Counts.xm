#import <CarPlay/CarPlay.h>
#import <UIKit/UIKit.h>

@protocol CountHost <NSObject>
- (id<CountHost>)_scene;
- (id<CountHost>)settings;
- (NSString *)proxiedApplicationBundleIdentifier;
- (NSString *)identifier;
- (CPListTemplate *)listTemplate;
- (UITableView *)tableView;
- (BOOL)isLimitingLists;
@end

static BOOL spotify;
static NSMutableDictionary *last;
static unsigned long samples;
static void Record(NSString *kind, NSString *value) {
    if ([last[kind] isEqual:value]) return;
    NSString *dir=NSSearchPathForDirectoriesInDomains(NSCachesDirectory,NSUserDomainMask,YES).firstObject;
    NSString *name=spotify ? @"CarPlay26-HomeCounts-Spotify.txt" : @"CarPlay26-HomeCounts-Host.txt";
    NSString *path=[dir stringByAppendingPathComponent:name];
    NSString *old=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    if (old.length>180000) {
        NSRange line=[old rangeOfString:@"\n" options:0 range:NSMakeRange(old.length/2,old.length-old.length/2)];
        if (line.location!=NSNotFound) old=[old substringFromIndex:NSMaxRange(line)];
    }
    NSString *entry=[NSString stringWithFormat:@"%.3f %@ %@ %@\n",NSDate.date.timeIntervalSince1970,spotify?@"app":@"host",kind,value];
    if ([[old stringByAppendingString:entry] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) last[kind]=value;
}
static NSString *Counts(NSArray<CPListSection *> *sections) {
    NSMutableArray *result=[NSMutableArray array];
    for (CPListSection *s in sections) {
        NSMutableArray *art=[NSMutableArray array]; NSUInteger index=0;
        for (id item in s.items) {
            if ([item isKindOfClass:CPListImageRowItem.class])
                [art addObject:[NSString stringWithFormat:@"%lu=%lu",(unsigned long)index,(unsigned long)((CPListImageRowItem *)item).gridImages.count]];
            index++;
        }
        [result addObject:[NSString stringWithFormat:@"%lu{%@}",(unsigned long)index,[art componentsJoinedByString:@","]]];
    }
    return [result componentsJoinedByString:@";"];
}
static CPListTemplate *AppHome(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:CPTemplateApplicationScene.class]) continue;
        CPTemplate *root=((CPTemplateApplicationScene *)scene).interfaceController.rootTemplate;
        if (![root isKindOfClass:CPTabBarTemplate.class]) continue;
        CPTemplate *first=((CPTabBarTemplate *)root).templates.firstObject;
        if ([first isKindOfClass:CPListTemplate.class]) return (CPListTemplate *)first;
    }
    return nil;
}
static BOOL SpotifyScene(UIWindowScene *scene) {
    id<CountHost> client=(id)scene;
    id<CountHost> native=[client respondsToSelector:@selector(_scene)] ? client._scene : nil;
    id<CountHost> settings=[native respondsToSelector:@selector(settings)] ? native.settings : nil;
    NSString *owner=[settings respondsToSelector:@selector(proxiedApplicationBundleIdentifier)] ? settings.proxiedApplicationBundleIdentifier : nil;
    if (owner.length) return [owner caseInsensitiveCompare:@"com.spotify.client"]==NSOrderedSame;
    NSString *identifier=[native respondsToSelector:@selector(identifier)] ? native.identifier : nil;
    NSCharacterSet *delims=[NSCharacterSet characterSetWithCharactersInString:@":/-_[] "];
    for (NSString *s in @[identifier ?: @"",scene.session.persistentIdentifier ?: @""])
        if ([[s.lowercaseString componentsSeparatedByCharactersInSet:delims] containsObject:@"com.spotify.client"]) return YES;
    return NO;
}
static UIViewController *FindHome(UIViewController *vc) {
    if (!vc.viewIfLoaded.window) return nil;
    if ([vc isKindOfClass:NSClassFromString(@"CPSTabBarViewController")]) {
        UITabBarController *tabs=(id)vc;
        if (tabs.selectedIndex!=0) return nil;
        UIViewController *list=tabs.selectedViewController;
        if ([list isKindOfClass:UINavigationController.class]) {
            UINavigationController *nav=(id)list;
            if (nav.topViewController!=nav.viewControllers.firstObject) return nil;
            list=nav.topViewController;
        }
        return list;
    }
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *found=FindHome(child); if (found) return found;
    }
    return nil;
}
static void HostCounts(void) {
    for (UIScene *raw in UIApplication.sharedApplication.connectedScenes) {
        if (![raw isKindOfClass:UIWindowScene.class] || !SpotifyScene((UIWindowScene *)raw)) continue;
        for (UIWindow *win in ((UIWindowScene *)raw).windows) {
            if (win.hidden) continue;
            id<CountHost> vc=(id)FindHome(win.rootViewController);
            if (![vc respondsToSelector:@selector(listTemplate)] || ![vc respondsToSelector:@selector(tableView)]) continue;
            UITableView *t=vc.tableView;
            if (!t.window || !vc.listTemplate) continue;
            id<CountHost> source=(id)t.dataSource;
            NSString *limited=[source respondsToSelector:@selector(isLimitingLists)] ? (source.isLimitingLists?@"yes":@"no") : @"unknown";
            NSMutableArray *rows=[NSMutableArray array], *tiles=[NSMutableArray array];
            for (NSInteger i=0;i<t.numberOfSections;i++) [rows addObject:@([t numberOfRowsInSection:i])];
            for (UITableViewCell *cell in t.visibleCells) {
                NSIndexPath *ix=[t indexPathForCell:cell]; if (!ix) continue;
                for (UIView *v in cell.subviews) if ([v isKindOfClass:UIStackView.class]) {
                    NSUInteger count=0,total=0;
                    for (UIView *b in ((UIStackView *)v).arrangedSubviews) {
                        if (![b isKindOfClass:NSClassFromString(@"CPUIHighlightButton")]) continue;
                        total++;
                        if (!b.hidden && b.alpha>.01 && !v.hidden && v.alpha>.01 && CGRectIntersectsRect([b convertRect:b.bounds toView:t],t.bounds)) count++;
                    }
                    if (total) [tiles addObject:[NSString stringWithFormat:@"%ld.%ld=%lu/%lu",(long)ix.section,(long)ix.row,(unsigned long)count,(unsigned long)total]];
                }
            }
            Record(@"home",[NSString stringWithFormat:@"limited=%@ sections=%@ table=%@ nativeVisibleTiles=%@",limited,Counts(vc.listTemplate.sections),[rows componentsJoinedByString:@","],[tiles componentsJoinedByString:@","]]);
            return;
        }
    }
    Record(@"home",@"unavailable");
}
%group SpotifyInput
%hook CPListTemplate
- (void)updateSections:(NSArray *)sections {
    if (NSThread.isMainThread && AppHome()==self) Record(@"input",Counts(sections));
    %orig;
}
%end
%end
%ctor {
    spotify=[NSBundle.mainBundle.bundleIdentifier.lowercaseString isEqualToString:@"com.spotify.client"];
    if (!spotify && ![NSProcessInfo.processInfo.processName isEqual:@"CarPlayTemplateUIHost"]) return;
    last=[NSMutableDictionary dictionary];
    if (spotify) { %init(SpotifyInput); }
    dispatch_async(dispatch_get_main_queue(), ^{
        Record(@"start",@"capture active");
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
            if (spotify) {
                CPListTemplate *home=AppHome();
                Record(@"home",home ? Counts(home.sections) : @"unavailable");
            } else HostCounts();
            if (++samples%30==0) Record(@"alive",[NSString stringWithFormat:@"%lu",samples]);
        }];
    });
}
