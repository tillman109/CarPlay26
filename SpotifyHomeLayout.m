#import "SpotifyHomeLayout.h"
#import "SpotifyReference.h"
#import <CarPlay/CarPlay.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <math.h>
#import <Vision/VNRecognizeTextRequest.h>
#import <Vision/VNRequestHandler.h>
#import <Vision/VNObservation.h>

// These are the iOS 16 host's list model and its configured image-row controls.
// Test each optional getter at the call site. The source of every action is the
// displayed Spotify template. Only the presentation lives in this file.
@protocol CP26ListHost <NSObject>
@optional
- (CPListTemplate *)listTemplate;
- (CPTabBarTemplate *)tabBarTemplate;
- (UITableView *)tableView;
- (id)itemAtIndexPath:(NSIndexPath *)path;
- (NSUUID *)identifier;
- (NSArray *)imageTitles;
- (BOOL)isLimitingLists;
- (void (^)(NSInteger))selectGridItemBlock;
- (void (^)(void))selectTitleBlock;
@end

static BOOL CP26HomeEnabled;
static char sessionKey, rowKey, printKey;
static const NSUInteger maxTiles = 6;

static BOOL HostClass(id value, NSString *name) {
    Class cls = NSClassFromString(name);
    return cls && [value isKindOfClass:cls];
}

static id<CP26ListHost> Host(id value) {
    return (id<CP26ListHost>)value;
}

static CPListTemplate *List(UIViewController *vc) {
    id<CP26ListHost> host = Host(vc);
    return [host respondsToSelector:@selector(listTemplate)] ? host.listTemplate : nil;
}

static NSUUID *Identifier(id item) {
    return [item respondsToSelector:@selector(identifier)] ? Host(item).identifier : nil;
}

static UIViewController *ListController(UITableView *table) {
    id owner = table.delegate;
    if (HostClass(owner, @"CPSListTemplateViewController")) return owner;
    for (UIResponder *r = table.nextResponder; r; r = r.nextResponder)
        if (HostClass(r, @"CPSListTemplateViewController")) return (UIViewController *)r;
    return nil;
}

static UITabBarController *HomeTabs(UIViewController *list) {
    UITabBarController *tabs = list.tabBarController;
    if (!HostClass(tabs, @"CPSTabBarViewController") || tabs.selectedIndex != 0) return nil;
    UIViewController *first = tabs.viewControllers.firstObject;
    if (first == list) return tabs;
    if ([first isKindOfClass:UINavigationController.class]) {
        UINavigationController *nav = (UINavigationController *)first;
        if (nav.viewControllers.firstObject == list && nav.topViewController == list) return tabs;
    }
    return nil;
}

static BOOL CarWindow(UIWindow *window) {
    return window && !window.hidden &&
        [window.windowScene.session.role isEqualToString:@"UIWindowSceneSessionRoleCarPlay"];
}

id CP26BrowseModel(UITableView *table, NSIndexPath *path) {
    id<CP26ListHost> source = Host(table.dataSource);
    id<UITableViewDataSource> ds = table.dataSource;
    if (!path || !ds || path.section < 0 || path.row < 0) return nil;
    NSInteger sections = [ds respondsToSelector:@selector(numberOfSectionsInTableView:)] ?
        [ds numberOfSectionsInTableView:table] : 1;
    if (path.section >= sections) return nil;
    NSInteger rows = [ds tableView:table numberOfRowsInSection:path.section];
    if (path.row >= rows) return nil;
    id item = [source respondsToSelector:@selector(itemAtIndexPath:)] ? [source itemAtIndexPath:path] : nil;
    if ([item isKindOfClass:CPListImageRowItem.class] || [item isKindOfClass:CPListItem.class]) return item;
    // Some host revisions wrap their data source items. Use the public template
    // only when its section/row map agrees with the currently exposed table.
    CPListTemplate *list = List(ListController(table));
    NSInteger contentSections=(NSInteger)list.sections.count;
    NSInteger section=path.section, row=path.row;
    CPAssistantCellConfiguration *assistant=list.assistantCellConfiguration;
    if (assistant && sections==contentSections+1) {
        NSInteger assistantSection=assistant.position==CPAssistantCellPositionTop ? 0 : sections-1;
        if (section==assistantSection || [ds tableView:table numberOfRowsInSection:assistantSection]!=1) return nil;
        if (section>assistantSection) section--;
    } else if (sections!=contentSections) return nil;
    if (section<0 || section>=contentSections) return nil;
    NSArray *items=list.sections[section].items;
    if (sections==contentSections && assistant && rows==(NSInteger)items.count+1) {
        if (assistant.position==CPAssistantCellPositionTop && section==0) row--;
        else if (!(assistant.position==CPAssistantCellPositionBottom && section==contentSections-1)) return nil;
    } else if (rows!=(NSInteger)items.count) return nil;
    return row>=0 && row<(NSInteger)items.count ? items[row] : nil;
}

// Compare small rendered RGB thumbnails across the differently sized versions
// that Spotify sends for the same artwork. Reject flat placeholders and ties.
static NSData *ArtworkPrint(UIImage *image) {
    if (!image.CGImage) return nil;
    id saved = objc_getAssociatedObject(image, &printKey);
    if (saved) return saved == NSNull.null ? nil : saved;
    enum { side = 10, pixels = side * side };
    uint8_t rgba[pixels*4] = {0}, rgb[pixels*3];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba, side, side, 8, side*4, space,
        kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0,0,side,side), image.CGImage);
    CGContextRelease(ctx);
    unsigned spread = 0;
    for (unsigned c = 0; c < 3; c++) {
        unsigned lo = 255, hi = 0;
        for (unsigned i = 0; i < pixels; i++) {
            unsigned v = rgba[4*i+c]; rgb[3*i+c] = v;
            lo = MIN(lo,v); hi = MAX(hi,v);
        }
        spread += hi-lo;
    }
    NSData *key = spread >= 60 ? [NSData dataWithBytes:rgb length:sizeof(rgb)] : nil;
    objc_setAssociatedObject(image, &printKey, key ?: (id)NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return key;
}

// Central 8x8 of the 10x10 RGB print of the confirmed Liked Songs icon.
// Ignore the rounded outer corners. Check the white heart separately so a
// similarly coloured gradient alone cannot satisfy the artwork comparison.
static BOOL IsLikedSongsArtwork(UIImage *art) {
    static const uint8_t reference[8*8*3] = {
        84,36,243, 91,47,241, 97,58,239, 105,70,238, 112,83,238, 118,95,235, 123,107,233, 129,118,232,
        91,47,241, 98,58,240, 104,70,239, 111,82,237, 117,94,236, 124,107,234, 130,118,232, 136,129,231,
        98,58,239, 104,69,239, 129,102,236, 152,135,231, 162,150,234, 134,123,228, 137,130,231, 142,141,229,
        105,72,238, 111,83,237, 202,191,245, 255,254,255, 255,254,255, 169,167,222, 144,142,230, 150,154,228,
        112,84,237, 118,96,237, 149,135,233, 247,245,253, 224,224,242, 148,148,224, 151,155,228, 157,167,227,
        118,98,235, 124,109,235, 130,120,233, 162,159,231, 152,153,224, 152,157,228, 157,168,225, 164,180,225,
        124,109,233, 130,120,232, 136,131,232, 144,144,229, 151,156,228, 157,169,227, 163,180,224, 170,192,223,
        132,120,232, 138,131,231, 143,144,229, 150,157,228, 157,169,226, 164,181,224, 169,192,223, 176,203,223
    };
    NSData *signature = ArtworkPrint(art);
    if (signature.length != 10*10*3) return NO;
    const uint8_t *rgb = signature.bytes;
    for (int flip = 0; flip < 2; flip++) {
        unsigned total = 0, centre = 0;
        for (int y = 0; y < 8; y++) {
            for (int x = 0; x < 8; x++) {
                int src = 3*((flip ? 8-y : y+1)*10+x+1);
                int dst = 3*(y*8+x);
                for (int c = 0; c < 3; c++) {
                    unsigned error = abs((int)rgb[src+c]-reference[dst+c]);
                    total += error;
                    if (x >= 2 && x < 6 && y >= 2 && y < 6) centre += error;
                }
            }
        }
        if (total < 13*64*3 && centre < 22*16*3) return YES;
    }
    return NO;
}

static double Difference(NSData *a, NSData *b) {
    if (!a || !b || a.length != b.length) return INFINITY;
    const uint8_t *x = a.bytes, *y = b.bytes;
    unsigned sum = 0;
    for (NSUInteger i = 0; i < a.length; i++) sum += abs((int)x[i]-(int)y[i]);
    return (double)sum / a.length;
}

static BOOL SameText(NSString *a, NSString *b) {
    return a == b || [(a ?: @"") isEqualToString:(b ?: @"")];
}

// UIKit can use the image's UUID as its spoken label on iOS 16.
static NSString *DisplayText(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) return nil;
    static NSRegularExpression *identifier;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        identifier = [NSRegularExpression regularExpressionWithPattern:
            @"^(?:[0-9a-f]{8}(?:[- ]?[0-9a-f]{4}){3}[- ]?[0-9a-f]{12}|[0-9a-f -]{24,40}|spotify:[^ ]+)$"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return [identifier firstMatchInString:text options:0 range:NSMakeRange(0,text.length)] ? nil : text;
}

static CPListItem *MatchArtwork(UIImage *image, NSArray<CPListItem *> *options) {
    NSData *key = ArtworkPrint(image);
    if (!key) return nil;
    CPListItem *winner = nil;
    double best = INFINITY, next = INFINITY;
    for (CPListItem *candidate in options) {
        if (!DisplayText(candidate.text)) continue;
        double d = Difference(key, ArtworkPrint(candidate.image));
        if (d > 6.0) continue;
        BOOL same = winner && SameText(winner.text,candidate.text) &&
                               SameText(winner.detailText,candidate.detailText);
        if (d < best) {
            if (!same) next = MIN(next,best);
            best = d; winner = candidate;
        } else if (!same) next = MIN(next,d);
    }
    return best <= 4.0 && next-best >= 1.2 ? winner : nil;
}

@interface CP26HomeEntry : NSObject
@property(nonatomic,strong) UIImage *art;
@property(nonatomic,copy) NSString *title;
@property(nonatomic,copy) NSString *subtitle;
@property(nonatomic,strong) CPListItem *detail;
@property(nonatomic) NSInteger nativeIndex;
@property(nonatomic) BOOL enabled;
@end
@implementation CP26HomeEntry
@end

@interface CP26HomeShelf : NSObject
@property(nonatomic,copy) NSString *title;
@property(nonatomic,copy) NSArray<UIImage *> *nativeCovers;
@property(nonatomic,copy) NSArray<CPListItem *> *items;
@end
@implementation CP26HomeShelf
@end

@interface CP26HomeSession : NSObject
@property(nonatomic,weak) UITableView *table;
@property(nonatomic,weak) UIViewController *home;
@property(nonatomic,weak) UITabBarController *tabs;
@property(nonatomic,weak) UIWindow *window;
@property(nonatomic,strong) NSMutableDictionary<NSUUID *,CP26HomeShelf *> *shelves;
@property(nonatomic,copy) NSArray<CPListItem *> *catalogue;
@property(nonatomic,copy) NSDictionary *recentCaptions;
@property(nonatomic,strong) NSMutableOrderedSet<CPListItem *> *visitedItems;
@property(nonatomic) NSUInteger revision;
@property(nonatomic) BOOL reloadQueued;
// This request exists only after a person opens a Home heading or picks an
// expanded item. It is bound to the originating window, Home row and detail list.
@property(nonatomic,strong) NSUUID *requestedShelf;
@property(nonatomic,copy) NSString *requestedTitle;
@property(nonatomic,strong) CPListItem *requestedItem;
@property(nonatomic,weak) UIViewController *detailController;
@property(nonatomic) NSTimeInterval requestTime;
@end
@implementation CP26HomeSession
@end

static NSHashTable<CP26HomeSession *> *sessions;

static BOOL Limited(UITableView *table) {
    id<CP26ListHost> source = Host(table.dataSource);
    return [source respondsToSelector:@selector(isLimitingLists)] && [source isLimitingLists];
}

static NSArray<CPListItem *> *ShelfItems(CP26HomeSession *s, CPListImageRowItem *row) {
    NSUUID *key = Identifier(row);
    CP26HomeShelf *shelf = key ? s.shelves[key] : nil;
    if (!shelf) return nil;
    NSArray<UIImage *> *images = row.gridImages;
    BOOL same = SameText(shelf.title,row.text) && shelf.nativeCovers.count == images.count;
    for (NSUInteger i=0; same && i<MIN(images.count,maxTiles); i++) {
        UIImage *a = shelf.nativeCovers[i], *b = images[i];
        same = a == b || (a.CGImage && a.CGImage == b.CGImage) ||
               Difference(ArtworkPrint(a),ArtworkPrint(b)) <= 4.0;
    }
    if (same) return shelf.items;
    [s.shelves removeObjectForKey:key];
    return nil;
}

static void CancelRequest(CP26HomeSession *s) {
    s.requestedShelf = nil; s.requestedTitle = nil; s.requestedItem = nil;
    s.detailController = nil; s.requestTime = 0;
}

static void QueueLayout(CP26HomeSession *s) {
    if (s.reloadQueued) return;
    s.reloadQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        s.reloadQueued = NO;
        UITableView *table = s.table;
        if (!CP26HomeEnabled || !table || objc_getAssociatedObject(table,&sessionKey) != s ||
            !HomeTabs(s.home) || !CarWindow(table.window) || Limited(table)) return;
        [table reloadData];
    });
}

// A shortcut's position can change between launches. Cache only titles
// confirmed against Recents, keyed by the Home artwork actually displayed.
static NSDictionary<NSString *,NSString *> *parkedShortcutCaptions;
static NSString *const recentsCacheKey = @"com.tillman109.carplay26.spotify.recentsCaptions.v1";

static BOOL IsRecents(CPListTemplate *list, NSString *tabTitle) {
    for (NSString *name in @[tabTitle ?: @"", list.tabTitle ?: @"", list.title ?: @""]) {
        if ([name caseInsensitiveCompare:@"Recents"] == NSOrderedSame) return YES;
    }
    return NO;
}

static void SaveRecentCaptions(CP26HomeSession *session, CPListTemplate *recent) {
    NSMutableArray *items = [NSMutableArray array];
    for (CPListSection *section in recent.sections) {
        for (id item in section.items) {
            if ([item isKindOfClass:CPListItem.class] && items.count < 192) [items addObject:item];
        }
    }
    if (!items.count) return;
    NSMutableDictionary *captions = [NSMutableDictionary dictionary];
    NSMutableSet *conflicts = [NSMutableSet set];
    for (CPListSection *section in List(session.home).sections) {
        for (CPListImageRowItem *row in section.items) {
            if (![row isKindOfClass:CPListImageRowItem.class]) continue;
            for (UIImage *art in row.gridImages) {
                if (captions.count >= 96) break;
                CPListItem *match = MatchArtwork(art,items);
                NSString *title = DisplayText(match.text);
                if (!title) continue;
                NSString *key = [ArtworkPrint(art) base64EncodedStringWithOptions:0];
                if (!key || [conflicts containsObject:key]) continue;
                if (captions[key] && ![captions[key] isEqual:title]) {
                    [conflicts addObject:key];
                    [captions removeObjectForKey:key];
                } else captions[key] = title;
            }
        }
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *merged=[[defaults dictionaryForKey:recentsCacheKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    [merged removeObjectsForKeys:conflicts.allObjects];
    if (merged.count+captions.count>384) [merged removeAllObjects];
    [merged addEntriesFromDictionary:captions];
    if (![session.recentCaptions isEqual:merged]) [defaults setObject:merged forKey:recentsCacheKey];
    session.recentCaptions=merged;
}

// Reuse only titles explicitly paired with the same cover by a loaded Spotify template.
static void IndexTemplateCaptions(CPListTemplate *list, NSMutableDictionary *names, NSMutableSet *ambiguous) {
    for (CPListSection *section in list.sections) for (id model in section.items) {
        if (![model isKindOfClass:CPListImageRowItem.class]) continue;
        CPListImageRowItem *row=model;
        NSArray *titles=[row respondsToSelector:@selector(imageTitles)] ? Host(row).imageTitles : nil;
        NSArray *slots=[row.userInfo isKindOfClass:NSDictionary.class] ? [(NSDictionary *)row.userInfo objectForKey:@"items"] : nil;
        NSArray *images=row.gridImages;
        if (![titles isKindOfClass:NSArray.class] || titles.count!=images.count) titles=nil;
        if (![slots isKindOfClass:NSArray.class] || slots.count!=images.count) slots=nil;
        if (!titles && !slots) continue;
        for (NSUInteger i=0;i<images.count && names.count<384;i++) {
            NSDictionary *slot=[slots[i] isKindOfClass:NSDictionary.class] ? slots[i] : nil;
            NSString *title=DisplayText(titles[i]) ?: DisplayText(slot[@"title"]) ?: DisplayText(slot[@"name"]);
            if (!title) continue;
            NSString *key=[ArtworkPrint(images[i]) base64EncodedStringWithOptions:0];
            if (!key || [ambiguous containsObject:key]) continue;
            if (names[key] && ![names[key] isEqual:title]) { [names removeObjectForKey:key]; [ambiguous addObject:key]; }
            else names[key]=title;
        }
    }
}

static void UpdateCatalogue(CP26HomeSession *s) {
    NSMutableDictionary *names=[NSMutableDictionary dictionary];
    NSMutableSet *ambiguous=[NSMutableSet set];
    NSMutableSet *indexed=[NSMutableSet set];
    NSMutableArray<CPListItem *> *catalogue = [NSMutableArray array];
    id<CP26ListHost> host = Host(s.tabs);
    CPTabBarTemplate *tabs = [host respondsToSelector:@selector(tabBarTemplate)] ? host.tabBarTemplate : nil;
    if ([tabs isKindOfClass:CPTabBarTemplate.class]) {
        for (CPListTemplate *list in tabs.templates) {
            if (![list isKindOfClass:CPListTemplate.class]) continue;
            IndexTemplateCaptions(list,names,ambiguous); [indexed addObject:list];
            for (CPListSection *section in list.sections)
                for (id item in section.items)
                    if ([item isKindOfClass:CPListItem.class] && catalogue.count < 192)
                        [catalogue addObject:item];
        }
    }
    for (UIViewController *child in s.tabs.viewControllers) {
        UIViewController *vc = child;
        if ([vc isKindOfClass:UINavigationController.class])
            vc = ((UINavigationController *)vc).viewControllers.firstObject;
        CPListTemplate *list=List(vc);
        if (list && ![indexed containsObject:list]) IndexTemplateCaptions(list,names,ambiguous);
        for (CPListSection *section in list.sections) {
            for (id item in section.items) {
                if ([item isKindOfClass:CPListItem.class] && catalogue.count < 192)
                    [catalogue addObject:item];
            }
        }
    }
    for (CP26HomeShelf *shelf in s.shelves.allValues) [catalogue addObjectsFromArray:shelf.items];
    [catalogue addObjectsFromArray:s.visitedItems.array];
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSDictionary *saved=[defaults dictionaryForKey:recentsCacheKey];
    NSMutableDictionary *merged=[saved mutableCopy] ?: [NSMutableDictionary dictionary];
    [merged removeObjectsForKeys:ambiguous.allObjects];
    [merged addEntriesFromDictionary:names];
    if (merged.count>384) merged=names;
    if (![merged isEqual:saved] && (merged.count || saved.count)) [defaults setObject:merged forKey:recentsCacheKey];
    s.recentCaptions=merged;
    s.catalogue = catalogue;
    s.revision++;
}

static CP26HomeSession *Session(UITableView *table) {
    if (!CP26HomeEnabled || !NSThread.isMainThread || !CarWindow(table.window) ||
        !HostClass(table,@"CPSTableView")) return nil;
    UIViewController *home = ListController(table);
    UITabBarController *tabs = HomeTabs(home);
    if (!tabs || Limited(table)) return nil;
    CP26HomeSession *s = objc_getAssociatedObject(table,&sessionKey);
    if (s) return s;
    // Don't alter a loading/empty list or a different template that has taken
    // over tab zero. Wait until the native data source actually has image rows.
    BOOL hasImages = NO;
    for (NSInteger section = 0; section < table.numberOfSections && !hasImages; section++) {
        NSInteger count = [table numberOfRowsInSection:section];
        for (NSInteger row = 0; row < MIN(count,6); row++) {
            if ([CP26BrowseModel(table,[NSIndexPath indexPathForRow:row inSection:section])
                    isKindOfClass:CPListImageRowItem.class]) { hasImages = YES; break; }
        }
    }
    if (!hasImages) return nil;
    s = [CP26HomeSession new];
    s.table = table; s.home = home; s.tabs = tabs; s.window = table.window;
    s.shelves = [NSMutableDictionary dictionary];
    s.visitedItems = [NSMutableOrderedSet orderedSet];
    s.recentCaptions = [NSUserDefaults.standardUserDefaults dictionaryForKey:recentsCacheKey];
    objc_setAssociatedObject(table,&sessionKey,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!sessions) sessions = [NSHashTable weakObjectsHashTable];
    [sessions addObject:s];
    UpdateCatalogue(s);
    QueueLayout(s);
    return s;
}

static BOOL IsShortcut(NSIndexPath *path) { return path.section == 0 && path.row == 0; }

typedef struct {
    CGFloat inset, gap, tile, thumb, art, tileHeight, header, title, subtitle;
    CGFloat captionGap, shortcutBottom, shelfBottom;
} HomeMetrics;

static HomeMetrics Metrics(CGFloat width) {
    // The visible wrapper starts at x=9, with content from x=15 to x=368.
    CGFloat u = MIN(1.4,MAX(.72,width/359.0));
    CGFloat inset = 6*u, gap = 6*u, inner = width-inset;
    return (HomeMetrics){inset,gap,(inner-gap)/2,23*u,(inner-5*gap)/6,
        32*u,26*u,9*u,9*u,3*u,11*u,7.5*u};
}

static CGFloat RowHeight(CGFloat width, BOOL shortcut, NSUInteger count) {
    HomeMetrics m = Metrics(width);
    if (shortcut) {
        NSUInteger rows = (MIN(count,maxTiles)+1)/2;
        return rows ? 9*m.tileHeight/32 + rows*m.tileHeight + (rows-1)*m.gap + m.shortcutBottom : 0;
    }
    return m.header + m.art + m.captionGap + m.title + m.subtitle + m.shelfBottom;
}

static CGFloat ColumnWidth(UITableView *table) {
    for (UIView *v in table.subviews)
        if (HostClass(v,@"UITableViewWrapperView") && v.bounds.size.width > 80)
            return v.bounds.size.width;
    return MAX(100,table.bounds.size.width - 54); // measured native arrow rail + leading inset
}

// A pushed CPS list can sit on the outer navigation controller after the
// tab controller has left the responder chain (Library -> Playlists).
BOOL CP26IsBrowseDetail(UIViewController *list) {
    if (!HostClass(list,@"CPSListTemplateViewController") || !CarWindow(list.viewIfLoaded.window)) return NO;
    UINavigationController *nav=list.navigationController;
    UIViewController *top=nav.topViewController;
    if (!nav || !top || list.presentedViewController) return NO;
    for (UIViewController *root in list.tabBarController.viewControllers) {
        if (root==list || ([root isKindOfClass:UINavigationController.class] &&
            ((UINavigationController *)root).viewControllers.firstObject==list)) return NO;
    }
    for (UIViewController *p=list; p; p=p.parentViewController) {
        if (p==top) return nav.viewControllers.count>1 || nav.presentingViewController!=nil;
    }
    return NO;
}
// Restricted mode uses native cells only; identify the selected root without
// querying list models or modifying the native restriction state.
static BOOL RestrictedRoot(UIViewController *list) {
    UITabBarController *tabs=list.tabBarController;
    if (!HostClass(tabs,@"CPSTabBarViewController") || tabs.viewControllers.count!=4) return NO;
    UIViewController *selected=tabs.selectedViewController;
    if (selected==list && list) return YES;
    if ([selected isKindOfClass:UINavigationController.class]) {
        UINavigationController *nav=(UINavigationController *)selected;
        return list && nav.topViewController==list && nav.viewControllers.firstObject==list;
    }
    return NO;
}
static NSUInteger BrowseTab(UITableView *table) {
    if (!CP26HomeEnabled || !CarWindow(table.window) || Limited(table) ||
        table.window.bounds.size.width > table.window.bounds.size.height ||
        table.window.bounds.size.width < 320 || table.window.bounds.size.width > 560) return NSNotFound;
    UIViewController *list=ListController(table);
    if (CP26IsBrowseDetail(list)) return CP26BrowseDetail;
    UITabBarController *tabs=list.tabBarController;
    if (!HostClass(tabs,@"CPSTabBarViewController") || tabs.viewControllers.count!=4) return NSNotFound;
    UIViewController *selected=tabs.selectedViewController;
    if (selected==list) return tabs.selectedIndex;
    if ([selected isKindOfClass:UINavigationController.class]) {
        UINavigationController *nav=(UINavigationController *)selected;
        if (nav.topViewController==list && nav.viewControllers.firstObject==list) return tabs.selectedIndex;
    }
    return NSNotFound;
}

static BOOL NativeGridPath(UITableView *table, NSIndexPath *path);
CGFloat CP26HomeHeight(UITableView *table, NSIndexPath *path, CGFloat original) {
    if (Limited(table)) {
        // Allow enough vertical space for two rows of original-size targets;
        // never alter the native data source's item or section counts.
        if (NativeGridPath(table,path) && original>=110 && original<=150 &&
            [CP26BrowseModel(table,path) isKindOfClass:CPListImageRowItem.class])
            return MAX(original,180);
        return original;
    }
    NSUInteger tab=BrowseTab(table);
    if (tab!=NSNotFound && tab>0) {
        id item=CP26BrowseModel(table,path);
        CGFloat u=table.bounds.size.width/400;
        if ([item isKindOfClass:CPListItem.class]) return 42.4*u;
        if (tab==2 && List(ListController(table)).assistantCellConfiguration) {
            CPAssistantCellConfiguration *assistant=List(ListController(table)).assistantCellConfiguration;
            if (assistant.position==CPAssistantCellPositionTop && path.section==0 && path.row==0) return 34*u;
        }
        return original;
    }
    CP26HomeSession *s = objc_getAssociatedObject(table,&sessionKey);
    if (!CP26HomeEnabled || !s || !HomeTabs(s.home) || Limited(table)) return original;
    id model = CP26BrowseModel(table,path);
    if ([model isKindOfClass:CPListItem.class]) {
        CPListItem *item = model;
        if (!item.image && !item.detailText.length && item.text.length)
            return MIN(original > 0 ? original : 44, 44);
    }
    CPListImageRowItem *row = model;
    if (![row isKindOfClass:CPListImageRowItem.class] || !row.gridImages.count) return original;
    NSUInteger count = ShelfItems(s,row).count;
    return ceil(RowHeight(ColumnWidth(table),IsShortcut(path),count ?: row.gridImages.count));
}

static void (^GridAction(UITableViewCell *cell))(NSInteger) {
    return [cell respondsToSelector:@selector(selectGridItemBlock)] ? Host(cell).selectGridItemBlock : nil;
}

static void (^HeadingAction(UITableViewCell *cell))(void) {
    return [cell respondsToSelector:@selector(selectTitleBlock)] ? Host(cell).selectTitleBlock : nil;
}

static NSArray<UIControl *> *NativeButtons(UITableViewCell *cell) {
    for (UIView *v in cell.subviews) {
        if (![v isKindOfClass:UIStackView.class]) continue;
        NSMutableArray *buttons = [NSMutableArray array];
        for (UIView *b in ((UIStackView *)v).arrangedSubviews)
            if (HostClass(b,@"CPUIHighlightButton") && [b isKindOfClass:UIControl.class])
                [buttons addObject:b];
        if (buttons.count) return buttons;
    }
    return @[];
}

static BOOL CanPress(UIControl *control) {
    return control.enabled && (control.allControlEvents &
        (UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered));
}

static void Press(UIControl *control) {
    if (!CanPress(control)) return;
    UIControlEvents events = control.allControlEvents;
    [control sendActionsForControlEvents:(events & UIControlEventTouchUpInside) ?
        UIControlEventTouchUpInside : UIControlEventPrimaryActionTriggered];
}

static UIControl *NativeHeading(UITableViewCell *cell) {
    for (UIView *v in cell.subviews)
        if (HostClass(v,@"CPUIHighlightButton") && [v isKindOfClass:UIControl.class])
            return (UIControl *)v;
    return nil;
}

static NSInteger NativeIndex(UIImage *image, NSArray<UIImage *> *images) {
    NSData *key = ArtworkPrint(image);
    if (!key) return NSNotFound;
    NSInteger hit = NSNotFound;
    for (NSUInteger i=0; i<images.count; i++) {
        if (Difference(key,ArtworkPrint(images[i])) > 4) continue;
        if (hit != NSNotFound) return NSNotFound;
        hit = (NSInteger)i;
    }
    return hit;
}

static NSString *AccessibleTitle(UIImage *image, UIControl *button, NSString *heading) {
    UIButton *b=[button isKindOfClass:UIButton.class] ? (UIButton *)button : nil;
    for (NSString *value in @[b.currentTitle ?: @"", b.configuration.title ?: @"", image.accessibilityLabel ?: @"", button.accessibilityLabel ?: @""]) {
        if (![value isKindOfClass:NSString.class] || !value.length || SameText(value,heading)) continue;
        NSString *s = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (DisplayText(s) && ![@[@"image", @"button", @"album artwork", @"artwork", @"cover art"]
                containsObject:s.lowercaseString]) return s;
    }
    return nil;
}

// Spotify prints the mix name along the bottom of its personalised covers.
// Read this band only when the template supplies no display title.
static NSString *MixCoverTitle(UIImage *image, CP26HomeSession *session) {
    NSData *key = ArtworkPrint(image);
    if (!key || !image.CGImage) return nil;
    static NSCache *titles;
    static NSMutableSet *pending;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        titles = [NSCache new]; titles.countLimit = 96;
        pending = [NSMutableSet set];
        queue = dispatch_queue_create("com.tillman109.carplay26.mix-titles",DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue,dispatch_get_global_queue(QOS_CLASS_UTILITY,0));
    });
    id saved = [titles objectForKey:key];
    if (saved || [pending containsObject:key] || pending.count >= 12)
        return [saved isKindOfClass:NSString.class] ? saved : nil;
    [pending addObject:key];
    __weak CP26HomeSession *weakSession = session;
    dispatch_async(queue, ^{
        @autoreleasepool {
            VNRecognizeTextRequest *request = [VNRecognizeTextRequest new];
            request.regionOfInterest = CGRectMake(0,0,1,.29);
            request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
            request.usesLanguageCorrection = NO;
            VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image.CGImage options:@{}];
            NSString *title = nil;
            if ([handler performRequests:@[request] error:nil]) {
                for (VNRecognizedTextObservation *line in request.results) {
                    VNRecognizedText *candidate = [line topCandidates:1].firstObject;
                    NSString *text = DisplayText(candidate.string);
                    if (candidate.confidence >= .65 && [text.lowercaseString hasSuffix:@" mix"]) {
                        title = text; break;
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [pending removeObject:key];
                [titles setObject:title ?: (id)NSNull.null forKey:key];
                CP26HomeSession *live = weakSession;
                if (!title || !live || !CP26HomeEnabled || !HomeTabs(live.home) ||
                    objc_getAssociatedObject(live.table,&sessionKey) != live) return;
                for (UITableViewCell *cell in live.table.visibleCells)
                    CP26HomeInvalidateRow(cell);
            });
        }
    });
    return nil;
}

static NSArray<CP26HomeEntry *> *Entries(CPListImageRowItem *row, UITableViewCell *cell,
                                        CP26HomeSession *s, BOOL shortcut) {
    NSArray<UIImage *> *images = row.gridImages;
    NSArray<CPListItem *> *details = ShelfItems(s,row);
    NSArray<UIControl *> *buttons = NativeButtons(cell);
    NSArray *titles = [row respondsToSelector:@selector(imageTitles)] ? Host(row).imageTitles : nil;
    if (![titles isKindOfClass:NSArray.class] || titles.count != images.count) titles = nil;
    // Some templates carry per-image display metadata in userInfo. Only
    // consume explicitly named fields and require a full one-to-one slot map.
    NSDictionary *info = [row.userInfo isKindOfClass:NSDictionary.class] ? row.userInfo : nil;
    NSArray *slots = info[@"items"];
    if (![slots isKindOfClass:NSArray.class] || slots.count != images.count) slots = nil;
    BOOL gridAction = GridAction(cell) != nil;
    BOOL hasHeader = HeadingAction(cell) != nil || CanPress(NativeHeading(cell));
    NSMutableArray *entries = [NSMutableArray array];
    NSUInteger count = MIN(maxTiles,details.count ?: images.count);
    for (NSUInteger i=0; i<count; i++) {
        CPListItem *detail = details.count ? details[i] : nil;
        NSInteger index = (NSInteger)i;
        if (detail) {
            // Never redirect a reordered detail item to a different Home slot.
            // Ambiguous or different covers use the verified native detail list.
            BOOL sameSlot = i < images.count && NativeIndex(detail.image,images) == (NSInteger)i &&
                MatchArtwork(images[i],details) == detail;
            if (!sameSlot) index = NSNotFound;
        }
        UIControl *native = index >= 0 && (NSUInteger)index < buttons.count ? buttons[index] : nil;
        BOOL direct = index != NSNotFound && (gridAction || CanPress(native));
        if (!direct && !(detail && hasHeader)) continue;
        UIImage *art = detail.image ?: (index != NSNotFound ? images[index] : nil);
        CPListItem *caption = detail ?: MatchArtwork(art,s.catalogue);
        CP26HomeEntry *entry = [CP26HomeEntry new];
        entry.art = art;
        id slot = index != NSNotFound && (NSUInteger)index < slots.count ? slots[index] : nil;
        NSDictionary *metadata = [slot isKindOfClass:NSDictionary.class] ? slot : nil;
        entry.title = DisplayText(caption.text) ?: DisplayText(metadata[@"title"]) ?:
            DisplayText(metadata[@"name"]) ?:
            (index != NSNotFound && (NSUInteger)index < titles.count ? DisplayText(titles[index]) : nil) ?:
            AccessibleTitle(art,native,row.text);
        if (!entry.title && s.recentCaptions.count) {
            NSString *key = [ArtworkPrint(art) base64EncodedStringWithOptions:0];
            if (key) entry.title = DisplayText(s.recentCaptions[key]);
        }
        if (shortcut && !entry.title && IsLikedSongsArtwork(art)) entry.title = @"Liked Songs";
        entry.subtitle = DisplayText(metadata[@"artist"]) ?: DisplayText(caption.detailText) ?: DisplayText(metadata[@"subtitle"]);
        NSRange by = [entry.subtitle rangeOfString:@" • by " options:NSCaseInsensitiveSearch];
        if (entry.subtitle && by.location != NSNotFound && NSMaxRange(by) < entry.subtitle.length)
            entry.subtitle = [entry.subtitle substringFromIndex:NSMaxRange(by)];
        if (!shortcut && !entry.title && [row.text.lowercaseString isEqualToString:@"your top mixes"])
            entry.title = MixCoverTitle(art,s);
        entry.nativeIndex = direct ? index : NSNotFound;
        entry.detail = detail;
        entry.enabled = row.isEnabled && (!detail || detail.isEnabled);
        [entries addObject:entry];
    }
    // Keep only the display titles of native-matched, enabled shortcuts that
    // actually rendered while parked. No model objects or actions survive.
    if (shortcut && s.table && !Limited(s.table)) {
        NSMutableDictionary *captions=[NSMutableDictionary dictionary];
        for (CP26HomeEntry *entry in entries) {
            NSInteger i=entry.nativeIndex;
            if (!entry.enabled || !entry.title.length || i<0 || i==NSNotFound || (NSUInteger)i>=images.count) continue;
            UIImage *cover=images[i];
            if (NativeIndex(cover,images)!=i) continue;
            NSString *key=[ArtworkPrint(cover) base64EncodedStringWithOptions:0];
            if (key.length) captions[key]=entry.title;
        }
        parkedShortcutCaptions=[captions copy];
    }
    return entries;
}

// The native table remains the scroll/focus container, including its arrow rail.
// Each visible button corresponds to a real selectable entry from the current row.
@interface CP26HomeButton : UIButton
@property(nonatomic,strong) UIImageView *cover;
@property(nonatomic,strong) UILabel *caption;
@property(nonatomic,strong) UILabel *byline;
@property(nonatomic,strong) UILongPressGestureRecognizer *sectionHold;
@property(nonatomic) BOOL shortcut;
@end

@implementation CP26HomeButton
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _cover = [UIImageView new];
        _cover.contentMode = UIViewContentModeScaleAspectFill;
        _cover.clipsToBounds = YES;
        _caption = [UILabel new];
        _caption.textColor = UIColor.labelColor;
        _byline = [UILabel new];
        _byline.textColor = [UIColor.labelColor colorWithAlphaComponent:.72];
        for (UIView *v in @[_cover,_caption,_byline]) {
            v.userInteractionEnabled = NO; v.isAccessibilityElement = NO;
            [self addSubview:v];
        }
        self.isAccessibilityElement = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
    }
    return self;
}
- (BOOL)canBecomeFocused { return self.enabled; }
- (void)paint {
    BOOL focused = self.isFocused || self.isHighlighted;
    self.backgroundColor = focused ? [UIColor.labelColor colorWithAlphaComponent:.30] :
        (self.shortcut ? [UIColor.labelColor colorWithAlphaComponent:.148] : UIColor.clearColor);
    self.layer.borderWidth = self.isFocused ? 1.5 : 0;
    self.layer.borderColor = UIColor.labelColor.CGColor;
    self.alpha = self.enabled ? 1 : .48;
}
- (void)setHighlighted:(BOOL)highlighted { [super setHighlighted:highlighted]; [self paint]; }
- (void)didUpdateFocusInContext:(UIFocusUpdateContext *)context
       withAnimationCoordinator:(UIFocusAnimationCoordinator *)coordinator {
    [super didUpdateFocusInContext:context withAnimationCoordinator:coordinator]; [self paint];
}
@end

@interface CP26HomeRow : UIView
@property(nonatomic,weak) UITableViewCell *cell;
@property(nonatomic,weak) CP26HomeSession *session;
@property(nonatomic,strong) CPListImageRowItem *model;
@property(nonatomic,strong) NSArray<CP26HomeEntry *> *entries;
@property(nonatomic,strong) NSMutableArray<CP26HomeButton *> *buttons;
@property(nonatomic,strong) UIButton *heading;
@property(nonatomic,strong) UILabel *headingText;
@property(nonatomic,strong) UIImageView *chevron;
@property(nonatomic,strong) NSMapTable<UIView *,NSNumber *> *alphaBefore;
@property(nonatomic,strong) UIColor *colorBefore;
@property(nonatomic) BOOL opaqueBefore;
@property(nonatomic) UITableViewCellSelectionStyle selectionBefore;
@property(nonatomic) BOOL accessibilityBefore;
@property(nonatomic,copy) NSArray *elementsBefore;
@property(nonatomic) BOOL shortcut;
@property(nonatomic) BOOL needsContent;
@property(nonatomic,weak) CPListImageRowItem *captionModel;
@property(nonatomic) NSUInteger captionAttempt;
@property(nonatomic) NSUInteger captionGeneration;
@property(nonatomic) BOOL captionCheckPending;
@property(nonatomic) NSUInteger revision;
@end

@implementation CP26HomeRow
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _buttons = [NSMutableArray array];
        _alphaBefore = [NSMapTable weakToStrongObjectsMapTable];
        _heading = [UIButton buttonWithType:UIButtonTypeCustom];
        _heading.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        _headingText = [UILabel new]; _headingText.textColor = UIColor.labelColor;
        _headingText.isAccessibilityElement = NO;
        _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
        _chevron.contentMode = UIViewContentModeScaleAspectFit;
        _chevron.tintColor = [UIColor.labelColor colorWithAlphaComponent:.75];
        [_heading addSubview:_headingText]; [_heading addSubview:_chevron];
        [_heading addTarget:self action:@selector(openHeading) forControlEvents:UIControlEventPrimaryActionTriggered];
        [self addSubview:_heading];
        self.backgroundColor = UIColor.clearColor;
        self.isAccessibilityElement = NO;
    }
    return self;
}
- (CPListImageRowItem *)currentModel {
    UITableView *table = self.session.table;
    if (!CP26HomeEnabled || !self.window || !HomeTabs(self.session.home) ||
        Limited(table) || self.needsContent) return nil;
    id current = CP26BrowseModel(table,[table indexPathForCell:self.cell]);
    if (![current isKindOfClass:CPListImageRowItem.class] || ![(CPListImageRowItem *)current isEnabled])
        return nil;
    return current == self.model || [Identifier(current) isEqual:Identifier(self.model)] ? current : nil;
}
- (void)openShelfSelecting:(CPListItem *)desired {
    CPListImageRowItem *current = [self currentModel];
    if (!current) return;
    UITableViewCell *cell = self.cell;
    void (^action)(void) = HeadingAction(cell);
    UIControl *native = NativeHeading(cell);
    if (!action && !CanPress(native)) return;
    CP26HomeSession *s = self.session;
    CancelRequest(s);
    s.requestedShelf = Identifier(current); s.requestedTitle = current.text;
    s.requestedItem = desired; s.requestTime = CACurrentMediaTime();
    if (action) action(); else Press(native);
}
- (void)openHeading { [self openShelfSelecting:nil]; }
- (BOOL)accessibilityOpenHeading:(UIAccessibilityCustomAction *)action {
    if (![self currentModel]) return NO;
    [self openHeading]; return YES;
}
- (void)heldShortcut:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) [self openHeading];
}
- (void)selectEntry:(UIButton *)sender {
    CPListImageRowItem *current = [self currentModel];
    if (!current || sender.tag < 0 || (NSUInteger)sender.tag >= self.entries.count) return;
    CP26HomeEntry *entry = self.entries[sender.tag];
    if (!entry.enabled) return;
    CancelRequest(self.session);
    NSInteger index = entry.nativeIndex;
    NSArray<UIImage *> *images = current.gridImages;
    if (index != NSNotFound && (NSUInteger)index < images.count) {
        UIImage *liveImage = images[index];
        if (entry.art && entry.art != liveImage && !(entry.art.CGImage && entry.art.CGImage == liveImage.CGImage) &&
            Difference(ArtworkPrint(entry.art),ArtworkPrint(liveImage)) > 4.0) {
            CP26HomeInvalidateRow(self.cell); return;
        }
        void (^action)(NSInteger) = GridAction(self.cell);
        if (action) { action(index); return; }
        NSArray *buttons = NativeButtons(self.cell);
        if ((NSUInteger)index < buttons.count && CanPress(buttons[index])) {
            Press(buttons[index]); return;
        }
    }
    if (entry.detail) [self openShelfSelecting:entry.detail];
}
// Image rows can precede their readable metadata. Recheck only visible,
// incomplete rows, with a finite budget per displayed model.
- (void)scheduleCaptionCheck {
    if (self.captionModel != self.model) {
        self.captionGeneration++;
        self.captionModel = self.model;
        self.captionAttempt = 0;
        self.captionCheckPending = NO;
    }
    static const NSTimeInterval delays[] = {0.25, 0.75, 2, 4, 8};
    if (self.captionCheckPending || self.captionAttempt >= sizeof(delays)/sizeof(delays[0])) return;
    BOOL missing = NO;
    for (CP26HomeEntry *entry in self.entries) {
        if (!entry.title.length) { missing = YES; break; }
    }
    if (!missing) return;

    NSUInteger generation = self.captionGeneration;
    NSTimeInterval delay = delays[self.captionAttempt++];
    self.captionCheckPending = YES;
    __weak CP26HomeRow *weakRow = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(), ^{
        CP26HomeRow *row = weakRow;
        if (!row || generation != row.captionGeneration) return;
        row.captionCheckPending = NO;
        CP26HomeSession *session = row.session;
        UITableView *table = session.table;
        if (!CP26HomeEnabled || !CarWindow(table.window) || !row.window ||
            objc_getAssociatedObject(table,&sessionKey) != session || !HomeTabs(session.home) ||
            Limited(table) || ![table.visibleCells containsObject:row.cell] ||
            objc_getAssociatedObject(row.cell,&rowKey) != row) return;
        UpdateCatalogue(session);
        CP26HomeLayoutRow(row.cell);
    });
}

- (void)configure {
    NSArray *entries = Entries(self.model,self.cell,self.session,self.shortcut);
    self.entries = entries;
    self.heading.hidden = self.shortcut;
    self.headingText.text = self.model.text;
    self.heading.enabled = self.model.isEnabled &&
        (HeadingAction(self.cell) || CanPress(NativeHeading(self.cell)));
    self.heading.accessibilityLabel = self.model.text;
    while (self.buttons.count > entries.count) {
        [self.buttons.lastObject removeFromSuperview]; [self.buttons removeLastObject];
    }
    for (NSUInteger i = 0; i < entries.count; i++) {
        CP26HomeButton *b;
        if (i < self.buttons.count) b = self.buttons[i];
        else {
            b = [[CP26HomeButton alloc] initWithFrame:CGRectZero];
            [b addTarget:self action:@selector(selectEntry:) forControlEvents:UIControlEventPrimaryActionTriggered];
            UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(heldShortcut:)];
            hold.cancelsTouchesInView = YES; [b addGestureRecognizer:hold]; b.sectionHold = hold;
            [self.buttons addObject:b]; [self addSubview:b];
        }
        CP26HomeEntry *entry = entries[i];
        b.tag = i; b.shortcut = self.shortcut; b.enabled = entry.enabled;
        b.cover.image = entry.art; b.caption.text = entry.title; b.byline.text = entry.subtitle;
        b.caption.numberOfLines = self.shortcut ? 2 : 1;
        b.caption.lineBreakMode = NSLineBreakByTruncatingTail;
        b.byline.hidden = self.shortcut || !entry.subtitle.length;
        b.sectionHold.enabled = self.shortcut && self.heading.enabled;
        b.accessibilityLabel = entry.title.length ? entry.title : [NSString stringWithFormat:@"%@, %lu",
            self.model.text ?: @"Spotify", (unsigned long)i+1];
        b.accessibilityValue = entry.subtitle;
        b.accessibilityCustomActions = self.shortcut && self.heading.enabled ? @[
            [[UIAccessibilityCustomAction alloc] initWithName:self.model.text ?: @"Open section"
                target:self selector:@selector(accessibilityOpenHeading:)]] : nil;
        [b paint];
    }
    NSMutableArray *targets = [NSMutableArray array];
    if (!self.shortcut) [targets addObject:self.heading];
    [targets addObjectsFromArray:self.buttons];
    self.cell.isAccessibilityElement = NO;
    self.cell.accessibilityElements = targets;
    self.revision = self.session.revision; self.needsContent = NO;
    [self scheduleCaptionCheck];
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    HomeMetrics m = Metrics(self.bounds.size.width);
    CGFloat u = m.tileHeight / 32;

    self.headingText.font = CP26HomeHeadingFont(self.bounds.size.width);
    CGFloat textWidth = MIN(MAX(0,self.bounds.size.width-2*m.inset-20*u),
        ceil([self.headingText sizeThatFits:CGSizeMake(CGFLOAT_MAX,m.header)].width));
    self.heading.frame = CGRectMake(m.inset,0,MIN(self.bounds.size.width,textWidth+22*u),m.header);
    self.headingText.frame = CGRectMake(0,0,textWidth,m.header);
    self.chevron.frame = CGRectMake(textWidth+5*u,(m.header-12*u)/2,8*u,12*u);
    for (NSUInteger i=0; i<self.buttons.count; i++) {
        CP26HomeButton *b = self.buttons[i];
        b.caption.font = [UIFont systemFontOfSize:(self.shortcut ? 10.1 : 8.1)*u
            weight:self.shortcut ? UIFontWeightMedium : UIFontWeightSemibold];
        b.byline.font = [UIFont systemFontOfSize:7.9*u weight:UIFontWeightRegular];
        if (self.shortcut) {
            b.frame = CGRectMake(m.inset+(i%2)*(m.tile+m.gap),9*u+(i/2)*(m.tileHeight+m.gap),m.tile,m.tileHeight);
            b.layer.cornerRadius = 7*u;
            b.cover.frame = CGRectMake(4.5*u,(m.tileHeight-m.thumb)/2,m.thumb,m.thumb);
            b.cover.layer.cornerRadius = 3.5*u;
            CGFloat x = CGRectGetMaxX(b.cover.frame)+4.5*u;
            b.caption.frame = CGRectMake(x,0,MAX(0,m.tile-x-5*u),m.tileHeight);
        } else {
            b.frame = CGRectMake(m.inset+i*(m.art+m.gap),m.header,m.art,m.art+m.captionGap+m.title+m.subtitle);
            b.layer.cornerRadius = 4*u;
            b.cover.frame = CGRectMake(0,0,m.art,m.art); b.cover.layer.cornerRadius = 3.5*u;
            b.caption.frame = CGRectMake(0,m.art+m.captionGap,m.art,m.title);
            b.byline.frame = CGRectMake(0,m.art+m.captionGap+m.title,m.art,m.subtitle);
        }
    }
}
@end

// Native-only restricted shortcut layout. The host still owns the list, its
// four enabled controls, their actions, accessibility and focus order. Never
// consult the parked catalogue, synthesize a control, or expose hidden items.
@interface CP26GridFrame : NSObject
@property(nonatomic) CGRect before, applied;
@end
@implementation CP26GridFrame
@end
@interface CP26NativeGrid : NSObject
@property(nonatomic,weak) UITableView *table;
@property(nonatomic,weak) UIStackView *stack;
@property(nonatomic,strong) NSMapTable<UIView *,CP26GridFrame *> *frames;
@property(nonatomic,strong) NSMapTable<UIControl *,UILabel *> *captions;
@property(nonatomic,strong) NSMapTable<UIControl *,CALayer *> *backings;
@property(nonatomic) BOOL applying;
@end
@implementation CP26NativeGrid
@end
static char nativeGridKey, nativeGridRejectedKey;
static NSHashTable<UITableViewCell *> *nativeGridCells;
static void GridFrame(CP26NativeGrid *g, UIView *v, CGRect frame) {
    CP26GridFrame *saved=[g.frames objectForKey:v];
    if (!saved) { saved=[CP26GridFrame new]; saved.before=v.frame; [g.frames setObject:saved forKey:v]; }
    saved.applied=frame;
    if (!CGRectEqualToRect(v.frame,frame)) v.frame=frame;
}
static void RestoreNativeGrid(UITableViewCell *cell) {
    CP26NativeGrid *g=objc_getAssociatedObject(cell,&nativeGridKey);
    if (!g || g.applying) return;
    objc_setAssociatedObject(cell,&nativeGridKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (UILabel *label in g.captions.objectEnumerator) [label removeFromSuperview];
    for (CALayer *back in g.backings.objectEnumerator) [back removeFromSuperlayer];
    for (UIView *v in g.frames.keyEnumerator.allObjects) {
        CP26GridFrame *f=[g.frames objectForKey:v];
        if (CGAffineTransformIsIdentity(v.transform) && CGRectEqualToRect(v.frame,f.applied)) v.frame=f.before;
    }
    [nativeGridCells removeObject:cell];
}
void CP26HomeNativeGridReset(UITableViewCell *cell) {
    RestoreNativeGrid(cell);
    objc_setAssociatedObject(cell,&nativeGridRejectedKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void RestoreNativeGrids(UITableView *table) {
    for (UITableViewCell *cell in nativeGridCells.allObjects) {
        CP26NativeGrid *g=objc_getAssociatedObject(cell,&nativeGridKey);
        if (!table || g.table==table) RestoreNativeGrid(cell);
    }
}
static BOOL NativeGridPath(UITableView *table, NSIndexPath *path) {
    return CP26HomeEnabled && path && IsShortcut(path) && HostClass(table,@"CPSTableView") && CarWindow(table.window) &&
        Limited(table) && HomeTabs(ListController(table)) &&
        table.window.bounds.size.width>=320 && table.window.bounds.size.width<=560 &&
        table.window.bounds.size.width<=table.window.bounds.size.height;
}
static UIImageView *NativeGridArt(UIControl *button, CP26NativeGrid *g) {
    UIImageView *art=nil;
    for (UIView *child in button.subviews) {
        if (child==[g.captions objectForKey:button] || child.hidden || child.alpha<=.05) continue;
        if ([child isKindOfClass:UIImageView.class] && ((UIImageView *)child).image && !child.userInteractionEnabled) {
            if (art) return nil;
            art=(UIImageView *)child;
        } else if ([child isKindOfClass:UILabel.class] && ((UILabel *)child).text.length) return nil;
    }
    return art;
}
static void LayoutNativeGrid(UITableViewCell *cell, UITableView *table) {
    CP26NativeGrid *g=objc_getAssociatedObject(cell,&nativeGridKey);
    if (g.applying || objc_getAssociatedObject(cell,&nativeGridRejectedKey)) return;
    NSIndexPath *path=[table indexPathForCell:cell];
    if (!NativeGridPath(table,path) || cell.hidden || cell.alpha<=.05 || !cell.window || !HostClass(cell,@"CPSImageRowCell")) {
        RestoreNativeGrid(cell); return;
    }
    UIStackView *stack=nil;
    for (UIView *v in cell.subviews) if ([v isKindOfClass:UIStackView.class] && !v.hidden && v.alpha>.05) {
        if (stack) { RestoreNativeGrid(cell); return; } stack=(UIStackView *)v;
    }
    NSArray<UIControl *> *buttons=NativeButtons(cell);
    if (!stack || !stack.userInteractionEnabled || buttons.count!=4 || stack.arrangedSubviews.count!=4 ||
        (g && (g.stack!=stack || g.table!=table))) { RestoreNativeGrid(cell); return; }
    NSMutableArray<UIImageView *> *arts=[NSMutableArray arrayWithCapacity:4];
    CGFloat minWidth=61,minHeight=61;
    for (UIControl *b in buttons) {
        UIImageView *art=NativeGridArt(b,g);
        if ((g && ![g.frames objectForKey:b]) || b.superview!=stack || b.hidden || b.alpha<=.05 || !b.enabled || !b.userInteractionEnabled || !art) {
            RestoreNativeGrid(cell); return;
        }
        // Let the native focus animation finish; never write a transformed
        // control's frame while UIKit is animating it.
        if (!CGAffineTransformIsIdentity(b.transform)) return;
        CP26GridFrame *saved=[g.frames objectForKey:b];
        CGRect native=saved ? saved.before : b.frame;
        // Don't mistake the previously expanded card for the native button.
        if (native.size.width<40 || native.size.width>90 || native.size.height<40 || native.size.height>90) {
            RestoreNativeGrid(cell); return;
        }
        minWidth=MAX(minWidth,native.size.width); minHeight=MAX(minHeight,native.size.height);
        [arts addObject:art];
    }
    CP26GridFrame *oldStack=[g.frames objectForKey:stack];
    CGRect nativeStack=oldStack ? oldStack.before : stack.frame;
    UIControl *heading=NativeHeading(cell);
    CGRect head=heading ? heading.frame : CGRectZero;
    if (CGRectIsEmpty(head) || CGRectGetMaxY(head)>CGRectGetHeight(cell.bounds)-2*minHeight-6) {
        RestoreNativeGrid(cell); return;
    }
    CGFloat gap=4, left=MAX(8,CGRectGetMinX(nativeStack)), top=CGRectGetMaxY(head)+2;
    CGFloat width=MIN(CGRectGetWidth(nativeStack),CGRectGetWidth(cell.bounds)-left-8);
    CGFloat cardWidth=floor((width-gap)/2), height=ceil(minHeight);
    CGRect grid=CGRectMake(left,top,2*cardWidth+gap,2*height+gap);
    if (cardWidth<minWidth || !CGRectContainsRect(cell.bounds,grid) || !CGRectContainsRect(cell.bounds,head)) {
        RestoreNativeGrid(cell); return;
    }
    if (!g) {
        g=[CP26NativeGrid new]; g.table=table; g.stack=stack;
        g.frames=[NSMapTable weakToStrongObjectsMapTable]; g.captions=[NSMapTable weakToStrongObjectsMapTable];
        g.backings=[NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(cell,&nativeGridKey,g,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!nativeGridCells) nativeGridCells=[NSHashTable weakObjectsHashTable];
        [nativeGridCells addObject:cell];
    }
    g.applying=YES;
    BOOL dark=cell.window.windowScene.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark;
    UIColor *ink=dark ? UIColor.whiteColor : UIColor.blackColor;
    // Read metadata only for the four existing enabled buttons. A unique
    // artwork match permits display of its title, never another slot/action.
    CPListImageRowItem *model=CP26BrowseModel(table,path);
    if (![model isKindOfClass:CPListImageRowItem.class]) {
        CPListTemplate *list=List(ListController(table));
        // Restricted data sources can omit the public model getter. Only
        // inspect the first shelf, and require all four covers to match.
        id candidate=list.sections.firstObject.items.firstObject;
        if ([candidate isKindOfClass:CPListImageRowItem.class]) {
            CPListImageRowItem *row=candidate;
            NSArray *covers=row.gridImages;
            NSMutableIndexSet *matched=[NSMutableIndexSet indexSet];
            if (covers.count>=4 && covers.count<=8) {
                for (UIImageView *art in arts) {
                    NSInteger index=NativeIndex(art.image,covers);
                    if (index==NSNotFound || [matched containsIndex:(NSUInteger)index]) break;
                    [matched addIndex:(NSUInteger)index];
                }
                if (matched.count==4) model=row;
            }
        }
    }
    NSArray *images=nil, *titles=nil, *slots=nil;
    if ([model isKindOfClass:CPListImageRowItem.class] && model.gridImages.count>=4 && model.gridImages.count<=8) {
        images=model.gridImages;
        NSMutableIndexSet *matched=[NSMutableIndexSet indexSet];
        for (UIImageView *art in arts) {
            NSInteger index=NativeIndex(art.image,images);
            if (index==NSNotFound || [matched containsIndex:(NSUInteger)index]) break;
            [matched addIndex:(NSUInteger)index];
        }
        if (matched.count!=4) images=nil;
        if (images && [model respondsToSelector:@selector(imageTitles)]) {
            id candidate=Host(model).imageTitles;
            if ([candidate isKindOfClass:NSArray.class] && [candidate count]==images.count) titles=candidate;
        }
        NSDictionary *info=[model.userInfo isKindOfClass:NSDictionary.class]?model.userInfo:nil;
        id candidate=info[@"items"];
        if (images && [candidate isKindOfClass:NSArray.class] && [candidate count]==images.count) slots=candidate;
    }
    // Reuse display-only captions learned by the parked renderer. No cached
    // items, actions, additional slots or approximate positional matches.
    NSDictionary *knownCaptions=[NSUserDefaults.standardUserDefaults dictionaryForKey:recentsCacheKey];
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        GridFrame(g,stack,grid);
        for (NSUInteger i=0;i<4;i++) {
            UIControl *b=buttons[i]; UIImageView *art=arts[i];
            CGRect card=CGRectMake((i%2)*(cardWidth+gap),(i/2)*(height+gap),cardWidth,height);
            GridFrame(g,b,card);
            NSString *shelfTitle=[model isKindOfClass:CPListImageRowItem.class]?model.text:@"";
            NSString *title=AccessibleTitle(art.image,b,shelfTitle);
            if (!title && !SameText(art.accessibilityLabel,shelfTitle)) {
                NSString *label=DisplayText(art.accessibilityLabel);
                if (label && ![@[@"image",@"button",@"artwork",@"album artwork",@"cover art"] containsObject:label.lowercaseString]) title=label;
            }
            NSInteger index=images.count ? NativeIndex(art.image,images) : NSNotFound;
            if (!title && index!=NSNotFound) {
                if (titles.count) title=DisplayText(titles[index]);
                id slot=slots.count ? slots[index] : nil;
                if (!title && [slot isKindOfClass:NSDictionary.class])
                    title=DisplayText(slot[@"title"]) ?: DisplayText(slot[@"name"]);
            }
            if (!title && IsLikedSongsArtwork(art.image)) title=@"Liked Songs";
            if (!title) {
                NSString *key=[ArtworkPrint(art.image) base64EncodedStringWithOptions:0];
                // Require a unique cover among the four current controls.
                NSUInteger matches=0;
                if (key.length) for (UIImageView *candidate in arts)
                    if ([ArtworkPrint(candidate.image) isEqual:ArtworkPrint(art.image)]) matches++;
                if (matches==1) title=DisplayText(parkedShortcutCaptions[key]) ?: DisplayText(knownCaptions[key]);
            }
            CALayer *back=[g.backings objectForKey:b];
            if (!back) {
                back=[CALayer layer]; back.cornerRadius=8;
                [b.layer insertSublayer:back atIndex:0]; [g.backings setObject:back forKey:b];
            }
            // Compact visible face, preserving the confirmed native 61pt hit area.
            CGFloat faceHeight=MIN(height,50);
            // Move the two visible card faces toward the middle gap, without
            // moving their artwork outside the original-size native buttons.
            CGFloat faceTop=(i/2==0) ? height-faceHeight-2 : 2;
            back.frame=CGRectMake(0,faceTop,cardWidth,faceHeight); back.backgroundColor=[ink colorWithAlphaComponent:dark?.13:.12].CGColor;
            back.hidden=b.highlighted || b.focused;
            CGFloat side=MIN(34,faceHeight-10), x=6;
            GridFrame(g,art,CGRectMake(x,faceTop+(faceHeight-side)/2,side,side));
            UILabel *caption=[g.captions objectForKey:b];
            if (!caption) {
                caption=[UILabel new]; caption.userInteractionEnabled=NO; caption.accessibilityElementsHidden=YES;
                caption.numberOfLines=2; caption.lineBreakMode=NSLineBreakByTruncatingTail;
                [b addSubview:caption]; [g.captions setObject:caption forKey:b];
            }
            caption.text=title; caption.hidden=!title.length; caption.textColor=ink;
            caption.font=[UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
            caption.frame=CGRectMake(side+12,faceTop,MAX(0,cardWidth-side-18),faceHeight);
        }
    }];
    [CATransaction commit];
    // Fail closed if UIKit does not route the actual native hit test to each
    // original button. No forwarding, synthetic events or action rewiring.
    BOOL valid=YES;
    for (UIControl *b in buttons) {
        CGRect r=b.bounds;
        CGPoint points[]={CGPointMake(CGRectGetMidX(r),CGRectGetMidY(r)),
            CGPointMake(CGRectGetMinX(r)+8,CGRectGetMinY(r)+8),
            CGPointMake(CGRectGetMaxX(r)-8,CGRectGetMinY(r)+8),
            CGPointMake(CGRectGetMinX(r)+8,CGRectGetMaxY(r)-8),
            CGPointMake(CGRectGetMaxX(r)-8,CGRectGetMaxY(r)-8)};
        for (NSUInteger j=0;j<sizeof(points)/sizeof(points[0]);j++) {
            UIView *hit=[cell hitTest:[b convertPoint:points[j] toView:cell] withEvent:nil];
            if (hit!=b && ![hit isDescendantOfView:b]) { valid=NO; break; }
        }
        if (!valid) break;
    }
    g.applying=NO;
    if (!valid) {
        RestoreNativeGrid(cell);
        // Avoid continually fighting the native layout after a failed check.
        objc_setAssociatedObject(cell,&nativeGridRejectedKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
void CP26HomeNativeGridRefresh(UIView *view) {
    if (!NSThread.isMainThread) return;
    for (UIView *v=view;v;v=v.superview) {
        if (!HostClass(v,@"CPSImageRowCell")) continue;
        CP26NativeGrid *g=objc_getAssociatedObject(v,&nativeGridKey);
        if (g && !g.applying) LayoutNativeGrid((UITableViewCell *)v,g.table);
        break;
    }
}

void CP26HomeRestoreRow(UITableViewCell *cell) {
    CP26HomeNativeGridReset(cell);
    CP26HomeRow *row = objc_getAssociatedObject(cell,&rowKey);
    if (!row) return;
    for (UIView *child in row.alphaBefore.keyEnumerator)
        child.alpha = [row.alphaBefore objectForKey:child].doubleValue;
    cell.backgroundColor = row.colorBefore; cell.opaque = row.opaqueBefore;
    cell.selectionStyle = row.selectionBefore;
    cell.accessibilityElements = row.elementsBefore; cell.isAccessibilityElement = row.accessibilityBefore;
    [row removeFromSuperview];
    objc_setAssociatedObject(cell,&rowKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void CP26HomeInvalidateRow(UITableViewCell *cell) {
    RestoreNativeGrid(cell);
    CP26HomeRow *row = objc_getAssociatedObject(cell,&rowKey);
    if (row) { row.needsContent = YES; [cell setNeedsLayout]; }
}

void CP26HomeLayoutRow(UITableViewCell *cell) {
    if (!NSThread.isMainThread) return;
    CP26HomeRow *row = objc_getAssociatedObject(cell,&rowKey);
    if (!CP26HomeEnabled || !CarWindow(cell.window)) { CP26HomeRestoreRow(cell); return; }
    UITableView *table = row.session.table;
    if (!table || ![cell isDescendantOfView:table]) {
        for (UIView *v = cell.superview; v; v = v.superview) {
            if ([v isKindOfClass:UITableView.class]) { table = (UITableView *)v; break; }
        }
    }
    if (Limited(table)) {
        if (row) CP26HomeRestoreRow(cell);
        LayoutNativeGrid(cell,table);
        return;
    }
    CP26HomeNativeGridReset(cell);
    CP26HomeSession *s = table ? objc_getAssociatedObject(table,&sessionKey) : nil;
    NSIndexPath *path = s && HomeTabs(s.home) && !Limited(table) ? [table indexPathForCell:cell] : nil;
    CPListImageRowItem *model = path ? CP26BrowseModel(table,path) : nil;
    if (![model isKindOfClass:CPListImageRowItem.class]) { if (row) CP26HomeRestoreRow(cell); return; }
    if (!row) {
        row = [[CP26HomeRow alloc] initWithFrame:cell.bounds]; row.cell = cell;
        row.opaqueBefore = cell.opaque; row.colorBefore = cell.backgroundColor;
        row.selectionBefore = cell.selectionStyle;
        row.accessibilityBefore = cell.isAccessibilityElement; row.elementsBefore = cell.accessibilityElements;
        row.needsContent = YES;
        objc_setAssociatedObject(cell,&rowKey,row,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL shortcut = IsShortcut(path);
    if (row.needsContent || row.model != model || row.session != s ||
        row.shortcut != shortcut || row.revision != s.revision) {
        row.session = s; row.model = model; row.shortcut = shortcut;
        [row configure];
    }
    if (!row.entries.count) { CP26HomeRestoreRow(cell); return; }
    if (row.superview != cell) [cell addSubview:row];
    if (cell.subviews.lastObject != row) [cell bringSubviewToFront:row];
    for (UIView *child in cell.subviews) {
        if (child == row) continue;
        if (![row.alphaBefore objectForKey:child]) [row.alphaBefore setObject:@(child.alpha) forKey:child];
        if (child.alpha != 0) child.alpha = 0;
    }
    if (cell.selectionStyle != UITableViewCellSelectionStyleNone) cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (cell.opaque) cell.opaque = NO;
    if (![cell.backgroundColor isEqual:UIColor.clearColor]) cell.backgroundColor = UIColor.clearColor;
    if (!CGRectEqualToRect(row.frame,cell.bounds)) row.frame = cell.bounds;
}

NSArray *CP26HomeFocusTargets(UITableViewCell *cell) {
    CP26HomeRow *row = objc_getAssociatedObject(cell,&rowKey);
    return row.superview == cell && CP26HomeEnabled ? cell.accessibilityElements : nil;
}

void CP26HomeNativeSelection(UITableView *table) {
    for (CP26HomeSession *s in sessions.allObjects)
        if (s.requestedItem && table != s.table && table.window == s.window) s.requestedItem = nil;
}

static UITableView *NativeTable(UIViewController *vc) {
    if (!vc.isViewLoaded) return nil;
    UITableView *t = [vc respondsToSelector:@selector(tableView)] ? Host(vc).tableView : nil;
    if (HostClass(t,@"CPSTableView")) return t;
    if (HostClass(vc.viewIfLoaded,@"CPSTableView")) return (UITableView *)vc.viewIfLoaded;
    for (UIView *child in vc.viewIfLoaded.subviews)
        if (HostClass(child,@"CPSTableView")) return (UITableView *)child;
    return nil;
}

static BOOL DetailVisible(UIViewController *vc, CP26HomeSession *s) {
    if (!vc || vc == s.home || HomeTabs(vc) || s.tabs.selectedIndex != 0 ||
        vc.viewIfLoaded.window != s.window || !CarWindow(s.window)) return NO;
    if ([s.tabs.viewControllers containsObject:vc]) return NO;
    UINavigationController *nav = vc.navigationController;
    if (nav && nav.topViewController != vc && nav.topViewController != vc.parentViewController) return NO;
    for (UIView *v=vc.viewIfLoaded; v; v=v.superview) if (v.hidden || v.alpha < .01) return NO;
    return YES;
}

static BOOL SameDetailItem(CPListItem *a, CPListItem *b) {
    NSUUID *identifier = Identifier(a);
    if (identifier && [identifier isEqual:Identifier(b)]) return YES;
    if (!a.text.length || !SameText(a.text,b.text) || !SameText(a.detailText,b.detailText)) return NO;
    NSData *p = ArtworkPrint(a.image), *q = ArtworkPrint(b.image);
    return !p || !q || Difference(p,q) <= 4.0;
}

static CPListImageRowItem *RequestedRow(CP26HomeSession *s) {
    for (CPListSection *section in List(s.home).sections) {
        for (id item in section.items)
            if ([item isKindOfClass:CPListImageRowItem.class] &&
                [Identifier(item) isEqual:s.requestedShelf]) return item;
    }
    return nil;
}

// Read the same rows CarPlay currently exposes, including vehicle list limits.
// Never open a template to collect data. Only the user's own navigation arms this.
static void ReadDetail(CP26HomeSession *s, UIViewController *vc, UITableView *table) {
    if (Limited(table) || Limited(s.table)) { CancelRequest(s); return; }
    if (!s.requestedShelf || !DetailVisible(vc,s) || !table || table.window != s.window ||
        (s.detailController && s.detailController != vc)) return;
    NSTimeInterval elapsed = CACurrentMediaTime()-s.requestTime;
    if (!s.detailController && elapsed > 10) { CancelRequest(s); return; }
    if (elapsed > 4) s.requestedItem = nil;
    CPListImageRowItem *origin = RequestedRow(s);
    if (!origin) { CancelRequest(s); return; }
    CPListTemplate *list = List(vc);
    NSMutableArray<CPListItem *> *first = [NSMutableArray array];
    NSIndexPath *match = nil;
    NSUInteger matches = 0, seen = 0;
    NSUInteger budget = s.requestedItem ? NSUIntegerMax : 64;
    for (NSInteger section = 0; section < table.numberOfSections && seen < budget; section++) {
        NSInteger count = [table numberOfRowsInSection:section];
        for (NSInteger row = 0; row<count && seen<budget; row++,seen++) {
            NSIndexPath *path = [NSIndexPath indexPathForRow:row inSection:section];
            CPListItem *item = CP26BrowseModel(table,path);
            if (![item isKindOfClass:CPListItem.class] || !item.text.length) continue;
            if (first.count < maxTiles && item.image && !item.image.isSymbolImage) [first addObject:item];
            if (s.requestedItem && SameDetailItem(s.requestedItem,item)) { match = path; matches++; }
        }
    }
    if (!first.count) return;
    // A custom Spotify list may use a different navigation title. In that case
    // require two distinct native covers in common before associating the list.
    BOOL titleMatches = list.title.length && s.requestedTitle.length &&
        [list.title caseInsensitiveCompare:s.requestedTitle] == NSOrderedSame;
    if (!titleMatches) {
        NSMutableIndexSet *overlap = [NSMutableIndexSet indexSet];
        NSArray *images = origin.gridImages;
        for (CPListItem *item in first) {
            NSInteger i = NativeIndex(item.image,images);
            if (i != NSNotFound) [overlap addIndex:(NSUInteger)i];
        }
        if (overlap.count < 2) return;
    }
    s.detailController = vc;
    CP26HomeShelf *shelf = [CP26HomeShelf new];
    shelf.title = origin.text; shelf.nativeCovers = origin.gridImages; shelf.items = first;
    // A partially loaded detail page must not shrink an already populated Home row.
    NSUInteger previous = s.shelves[s.requestedShelf].items.count;
    if (first.count >= MAX(previous,MIN(maxTiles,origin.gridImages.count))) {
        s.shelves[s.requestedShelf] = shelf;
        s.revision++;
    }
    if (table.dragging || table.tracking || Limited(table) || Limited(s.table)) s.requestedItem = nil;
    if (!s.requestedItem || matches != 1) return;
    CPListItem *live = CP26BrowseModel(table,match);
    if (![live isKindOfClass:CPListItem.class] || !live.isEnabled || !table.allowsSelection ||
        !SameDetailItem(s.requestedItem,live) ||
        ![table.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) return;
    CancelRequest(s); // disarm before Spotify can push a template or start playback
    [table selectRowAtIndexPath:match animated:NO scrollPosition:UITableViewScrollPositionNone];
    [table.delegate tableView:table didSelectRowAtIndexPath:match];
}

static void Detach(CP26HomeSession *s) {
    UITableView *table = s.table;
    CancelRequest(s);
    for (UITableViewCell *cell in table.visibleCells) CP26HomeRestoreRow(cell);
    if (table) objc_setAssociatedObject(table,&sessionKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sessions removeObject:s];
}

void CP26HomeTableLayout(UITableView *table) {
    if (!CP26HomeEnabled || !NSThread.isMainThread) return;
    UIViewController *owner=ListController(table);
    if (Limited(table)) {
        CP26HomeSession *parked=objc_getAssociatedObject(table,&sessionKey);
        if (parked) Detach(parked);
        CP26UpdateBrowseTable(table,NSNotFound,NO);
        // Keep the parked renderer detached. The separate native grid only
        // arranges the exposed first-row controls; no custom actions or content.
        BOOL root=CarWindow(table.window) && RestrictedRoot(owner);
        BOOL detail=CarWindow(table.window) && CP26IsBrowseDetail(owner);
        CP26UpdateRestrictedBrowse(table,root || detail,root && owner.tabBarController.selectedIndex==0);
        for (UITableViewCell *cell in table.visibleCells)
            if (HostClass(cell,@"CPSImageRowCell")) LayoutNativeGrid(cell,table);
        for (UITableViewCell *cell in nativeGridCells.allObjects) {
            CP26NativeGrid *g=objc_getAssociatedObject(cell,&nativeGridKey);
            if (g.table==table && ![table.visibleCells containsObject:cell]) RestoreNativeGrid(cell);
        }
        return;
    }
    RestoreNativeGrids(table);
    CP26UpdateRestrictedBrowse(table,NO,NO);
    NSUInteger tab=BrowseTab(table);
    BOOL existingHome=tab==NSNotFound && CarWindow(table.window) && !Limited(table) && HomeTabs(owner);
    CP26UpdateBrowseTable(table,existingHome ? 0 : tab,tab!=NSNotFound && tab!=CP26BrowseDetail && CP26HasCompactHeader(owner.tabBarController.tabBar));
    if (table.tracking || table.dragging)
        for (CP26HomeSession *s in sessions.allObjects)
            if (s.requestedItem && table != s.table && table.window == s.window) s.requestedItem = nil;
    CP26HomeSession *prior = objc_getAssociatedObject(table,&sessionKey);
    if (prior && (prior.home != ListController(table) ||
                  (table.window && prior.window != table.window))) {
        Detach(prior);
        dispatch_async(dispatch_get_main_queue(), ^{ if (!Limited(table)) [table reloadData]; });
        return;
    }
    CP26HomeSession *s = Session(table);
    if (!s) return;
    NSArray *visible = table.visibleCells;
    if (!HomeTabs(s.home)) return;
    for (UITableViewCell *cell in visible) {
        if (!HostClass(cell,@"CPSImageRowCell")) continue;
        CP26HomeRow *row = objc_getAssociatedObject(cell,&rowKey);
        if (!row || row.needsContent || row.revision != s.revision) CP26HomeLayoutRow(cell);
    }
}

void CP26HomeListAppeared(UIViewController *vc) {
    if (!CP26HomeEnabled || !NSThread.isMainThread || !CarWindow(vc.viewIfLoaded.window)) return;
    UITableView *table = NativeTable(vc);
    if (Limited(table)) {
        // Style eligible pushed lists immediately, without reading parked metadata.
        if (table) CP26HomeTableLayout(table);
        return;
    }
    if (table && CP26IsBrowseDetail(vc)) CP26HomeTableLayout(table);
    CP26HomeSession *home = table ? Session(table) : nil;
    if (home) {
        CancelRequest(home);
        UpdateCatalogue(home);
        QueueLayout(home);
        return;
    }
    for (CP26HomeSession *s in sessions.allObjects) {
        if (s.window != vc.viewIfLoaded.window) continue;
        if (s.tabs.selectedIndex != 0) { CancelRequest(s); continue; }
        ReadDetail(s,vc,table);
    }
}

void CP26HomeListDisappeared(UIViewController *vc) {
    UITableView *departing=NativeTable(vc);
    if (departing) {
        RestoreNativeGrids(departing);
        CP26UpdateRestrictedBrowse(departing,NO,NO);
        CP26UpdateBrowseTable(departing,NSNotFound,NO);
    }
    // Retain display metadata from lists the user actually visited, including
    // Recents and Library. Match by artwork only when the match is unambiguous.
    for (CP26HomeSession *s in sessions.allObjects) {
        if (vc == s.home || vc.tabBarController != s.tabs) continue;
        CPListTemplate *list = List(vc);
        if (list && IsRecents(list,vc.navigationController.tabBarItem.title ?: vc.tabBarItem.title))
            SaveRecentCaptions(s,list);
        for (CPListSection *section in List(vc).sections) {
            for (CPListItem *item in section.items) {
                if (![item isKindOfClass:CPListItem.class] || !item.image || !DisplayText(item.text)) continue;
                [s.visitedItems addObject:item];
                if (s.visitedItems.count > 192) [s.visitedItems removeObjectAtIndex:0];
            }
        }
    }
    for (CP26HomeSession *s in sessions.allObjects)
        if (s.detailController == vc) CancelRequest(s);
}

void CP26HomeMetadataChanged(void) {
    static BOOL queued;
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ CP26HomeMetadataChanged(); }); return; }
    if (!CP26HomeEnabled || queued) return;
    queued=YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        queued=NO;
        if (!CP26HomeEnabled) return;
        for (CP26HomeSession *s in sessions.allObjects) {
            if (!CarWindow(s.table.window) || !HomeTabs(s.home) || Limited(s.table)) continue;
            UpdateCatalogue(s); [s.table setNeedsLayout];
        }
    });
}
void CP26HomeTableReloaded(UITableView *table) {
    if (!CP26HomeEnabled || !NSThread.isMainThread) return;
    CP26HomeMetadataChanged();
    if (Limited(table)) return;
    CP26HomeSession *home = objc_getAssociatedObject(table,&sessionKey);
    if (home) UpdateCatalogue(home);
    // Detail lists can arrive after viewDidAppear. Recheck only while a user
    // navigation to this particular shelf is pending.
    for (CP26HomeSession *s in sessions.allObjects) {
        if (!s.requestedShelf || table == s.table || !CarWindow(table.window)) continue;
        __weak UITableView *weakTable = table;
        dispatch_async(dispatch_get_main_queue(), ^{
            UITableView *t = weakTable;
            if (CP26HomeEnabled && s.requestedShelf && t.window == s.window)
                ReadDetail(s,ListController(t),t);
        });
    }
}

void CP26HomeSetEnabled(BOOL enabled) {
    if (!NSThread.isMainThread || CP26HomeEnabled == enabled) return;
    CP26HomeEnabled = enabled;
    if (enabled) return;
    RestoreNativeGrids(nil);
    CP26RestoreBrowseTables();
    for (CP26HomeSession *s in sessions.allObjects) {
        UITableView *table = s.table;
        Detach(s);
        [table reloadData];
    }
    [sessions removeAllObjects];
}

UIView *CP26HomeHit(UITableView *table, CGPoint p, UIEvent *event, UIView *native) {
    CP26HomeSession *s=objc_getAssociatedObject(table,&sessionKey);
    if (!s || !CP26HomeEnabled || !HomeTabs(s.home) || !CGRectContainsPoint(table.bounds,p) || Limited(table)) return native;
    for (UIView *v=native; v && v!=table; v=v.superview)
        if ([NSStringFromClass(v.class) containsString:@"ScrollBar"] || [NSStringFromClass(v.class) containsString:@"Scrollbar"]) return native;
    for (UITableViewCell *cell in table.visibleCells) {
        CP26HomeRow *row=objc_getAssociatedObject(cell,&rowKey);
        if (!row || !CGRectContainsPoint(row.bounds,[row convertPoint:p fromView:table])) continue;
        for (UIButton *button in row.buttons) {
            UIView *hit=CP26HitVisibleControl(button,table,p,event);
            if (hit) return hit;
        }
        return CP26HitVisibleControl(row.heading,table,p,event) ?: row;
    }
    return native;
}

// Manual snapshot only. Compare aggregate template and exposed table counts;
// never enumerate hidden item contents, fetch additional content or alter limits.
static void AppendHomeInventory(UIViewController *vc, NSMutableString *report,
                                NSUInteger depth, NSUInteger *budget) {
    if (!vc || !*budget || depth>12) return;
    --*budget;
    if (HomeTabs(vc) && CarWindow(vc.viewIfLoaded.window)) {
        UITableView *table=NativeTable(vc);
        if (table.window && !table.hidden) {
            id<CP26ListHost> source=Host(table.dataSource);
            BOOL known=[source respondsToSelector:@selector(isLimitingLists)];
            CPListTemplate *template=List(vc);
            NSArray<CPListSection *> *sections=template.sections;
            NSInteger tableSections=table.numberOfSections;
            NSUInteger templateRows=0, exposedRows=0;
            for (CPListSection *section in sections) templateRows+=section.items.count;
            for (NSInteger i=0;i<MIN(tableSections,256);i++) exposedRows+=[table numberOfRowsInSection:i];
            [report appendFormat:@"HOME_INVENTORY limiting=%@ templateAvailable=%d templateSections=%lu templateRows=%lu tableSections=%ld exposedRows=%lu visibleCells=%lu tableCountCapped=%d\n",
                known ? ([source isLimitingLists] ? @"yes" : @"no") : @"unknown",
                template!=nil,(unsigned long)sections.count,(unsigned long)templateRows,
                (long)tableSections,(unsigned long)exposedRows,(unsigned long)table.visibleCells.count,tableSections>256];
            NSUInteger inspected=0, artworkRows=0, otherRows=0;
            for (UITableViewCell *cell in table.visibleCells) {
                if (inspected++>=20) break;
                NSIndexPath *path=[table indexPathForCell:cell];
                if (!path || cell.hidden) continue;
                NSUInteger visibleButtons=0, enabledButtons=0;
                for (UIControl *button in NativeButtons(cell)) {
                    if (!button.hidden && button.alpha>.05 && button.window) {
                        visibleButtons++;
                        if (button.enabled && button.userInteractionEnabled) enabledButtons++;
                    }
                }
                if (HostClass(cell,@"CPSImageRowCell")) artworkRows++; else otherRows++;
                CP26HomeRow *custom=objc_getAssociatedObject(cell,&rowKey);
                [report appendFormat:@"HOME_VISIBLE section=%ld row=%ld class=%@ height=%.1f nativeButtonsVisible=%lu nativeButtonsEnabled=%lu customAttached=%d nativeGrid=%d gridRejected=%d\n",
                    (long)path.section,(long)path.row,NSStringFromClass(cell.class),cell.bounds.size.height,
                    (unsigned long)visibleButtons,(unsigned long)enabledButtons,custom && custom.superview==cell,objc_getAssociatedObject(cell,&nativeGridKey)!=nil,objc_getAssociatedObject(cell,&nativeGridRejectedKey)!=nil];
                CP26NativeGrid *grid=objc_getAssociatedObject(cell,&nativeGridKey);
                if (grid) {
                    NSUInteger captions=0;
                    for (UILabel *label in grid.captions.objectEnumerator) if (!label.hidden && label.text.length) captions++;
                    [report appendFormat:@"HOME_NATIVE_GRID section=%ld row=%ld stack=%@ titles=%lu\n",
                        (long)path.section,(long)path.row,NSStringFromCGRect(grid.stack.frame),(unsigned long)captions];
                    for (UIControl *button in NativeButtons(cell))
                        [report appendFormat:@"HOME_NATIVE_GRID_BUTTON frame=%@ enabled=%d caption=%d\n",NSStringFromCGRect(button.frame),button.enabled,[grid.captions objectForKey:button].text.length>0];
                }
            }
            [report appendFormat:@"HOME_ROW_TYPES visibleArtworkRows=%lu visibleOtherRows=%lu inspected=%lu\n",
                (unsigned long)artworkRows,(unsigned long)otherRows,(unsigned long)MIN(inspected,20)];
        }
    }
    for (UIViewController *child in vc.childViewControllers) {
        if (!*budget) break;
        AppendHomeInventory(child,report,depth+1,budget);
    }
}

void CP26HomeAppendReport(NSMutableString *report) {
    [report appendFormat:@"\nSPOTIFY_HOME_LAYOUT enabled=%d\n",CP26HomeEnabled];
    NSUInteger budget=80;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            ![scene.session.role isEqualToString:@"UIWindowSceneSessionRoleCarPlay"]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!budget) break;
            if (!window.hidden) AppendHomeInventory(window.rootViewController,report,0,&budget);
        }
    }

    for (CP26HomeSession *s in sessions.allObjects) {
        if (!HomeTabs(s.home) || !CarWindow(s.table.window)) continue;
        [report appendFormat:@"HOME tableWidth=%.1f shelfDetails=%lu\n",s.table.bounds.size.width,
            (unsigned long)s.shelves.count];
        for (UITableViewCell *cell in s.table.visibleCells) {
            CP26HomeRow *row = objc_getAssociatedObject(cell,&rowKey);
            NSIndexPath *path = [s.table indexPathForCell:cell];
            for (CP26HomeButton *button in row.buttons)
                CP26ReportHit(report,@"home item",button);
            CP26ReportHit(report,@"home heading",row.heading);
            NSUInteger titles = 0, subtitles = 0;
            for (CP26HomeEntry *e in row.entries) {
                if (e.title.length) titles++;
                if (e.subtitle.length) subtitles++;
            }
            id item = CP26BrowseModel(s.table,path);
            NSUInteger imageCount = [item isKindOfClass:CPListImageRowItem.class] ?
                ((CPListImageRowItem *)item).gridImages.count : 0;
            [report appendFormat:@"HOME section=%ld row=%ld modelImages=%lu controls=%lu displayed=%lu titles=%lu subtitles=%lu\n",
                (long)path.section,(long)path.row,(unsigned long)imageCount,
                (unsigned long)NativeButtons(cell).count,(unsigned long)row.entries.count,
                (unsigned long)titles,(unsigned long)subtitles];
        }
    }
}
