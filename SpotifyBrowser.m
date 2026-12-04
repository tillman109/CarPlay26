#import "SpotifyReference.h"
#import <CarPlay/CarPlay.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

static char browseKey, faceKey, nativeRowKey;
static NSHashTable<UITableView *> *tables;
static NSHashTable<UITableView *> *restrictedTables;
static char restrictedKey, restrictedCellKey;

// Decorative rail treatment shared by parked and restricted native tables.
// Native controls still own their frames, enabled state, focus and actions.
@interface CP26RailFace : NSObject
@property(nonatomic,strong) UIImage *originalImage, *appliedImage;
@property(nonatomic,strong) UIColor *originalTint, *appliedTint;
@end
@implementation CP26RailFace
@end

static void RestoreRailImage(UIImageView *image, CP26RailFace *face) {
    if (image.image==face.appliedImage) image.image=face.originalImage;
    if ([image.tintColor isEqual:face.appliedTint]) image.tintColor=face.originalTint;
}
static void RestoreRail(NSMapTable<UIImageView *,CP26RailFace *> *faces) {
    for (UIImageView *image in faces.keyEnumerator.allObjects)
        RestoreRailImage(image,[faces objectForKey:image]);
    [faces removeAllObjects];
}
static void PaintRail(UITableView *table, NSMapTable<UIImageView *,CP26RailFace *> *faces) {
    NSMutableSet<UIImageView *> *seen=[NSMutableSet set];
    BOOL dark=table.window.windowScene.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark;
    UIColor *ink=[UIColor colorWithWhite:dark ? .90 : .25 alpha:1];
    for (UIView *rail in table.subviews) {
        if (![NSStringFromClass(rail.class) isEqualToString:@"_UIStaticScrollBar"] || rail.hidden || rail.alpha<=.01) continue;
        for (UIView *button in rail.subviews) {
            if (![NSStringFromClass(button.class) isEqualToString:@"_UIStaticScrollbarButton"] || button.hidden || button.alpha<=.01) continue;
            for (UIView *child in button.subviews) {
                if (![child isKindOfClass:UIImageView.class] || child.hidden || child.alpha<=.01) continue;
                UIImageView *image=(UIImageView *)child;
                if (!image.image || CGRectIsEmpty(image.bounds)) continue;
                [seen addObject:image];
                CP26RailFace *face=[faces objectForKey:image];
                if (!face) { face=[CP26RailFace new]; [faces setObject:face forKey:image]; }
                if (image.image!=face.appliedImage) {
                    face.originalImage=image.image;
                    face.appliedImage=[image.image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                }
                if (!face.appliedTint || ![image.tintColor isEqual:face.appliedTint]) face.originalTint=image.tintColor;
                face.appliedTint=ink;
                if (image.image!=face.appliedImage) image.image=face.appliedImage;
                if (![image.tintColor isEqual:ink]) image.tintColor=ink;
            }
        }
    }
    for (UIImageView *image in faces.keyEnumerator.allObjects) if (![seen containsObject:image]) {
        RestoreRailImage(image,[faces objectForKey:image]); [faces removeObjectForKey:image];
    }
}

@interface CP26RestrictedCell : NSObject
@property(nonatomic,strong) NSMapTable<UIView *, NSArray *> *fills;
@property(nonatomic,strong) UIBackgroundConfiguration *originalConfig, *appliedConfig;
@property(nonatomic,strong) NSMapTable<UILabel *, NSArray *> *labels;
@property(nonatomic,strong) CALayer *divider;
@property(nonatomic,strong) NSMapTable<UIImageView *, NSArray *> *headingIcons;
@property(nonatomic,strong) NSMapTable<UILabel *, NSArray *> *headingFrames;
@property(nonatomic,strong) NSMapTable<UIImageView *, NSArray *> *detailArtFrames;
@end
@implementation CP26RestrictedCell
@end

@interface CP26RestrictedHeader : NSObject
@property(nonatomic,strong) NSMapTable<UIView *,NSArray *> *fills;
@property(nonatomic,strong) NSMapTable<UILabel *,NSArray *> *labels;
@property(nonatomic,strong) UIBackgroundConfiguration *originalConfig, *appliedConfig;
@end
@implementation CP26RestrictedHeader
@end

@interface CP26RestrictedTable : NSObject
@property(nonatomic,strong) UIView *canvas, *originalBackground, *continuation, *underlay;
@property(nonatomic,strong) UIColor *originalColor;
@property(nonatomic,strong) NSHashTable<UITableViewCell *> *cells;
@property(nonatomic,strong) NSMapTable<UITableViewHeaderFooterView *,CP26RestrictedHeader *> *headers;
@property(nonatomic,strong) NSMapTable<UIImageView *,CP26RailFace *> *railFaces;
@property(nonatomic) BOOL originalOpaque, applying;
@end
@implementation CP26RestrictedTable
@end

static void RestoreRestrictedCell(UITableViewCell *cell) {
    CP26RestrictedCell *s=objc_getAssociatedObject(cell,&restrictedCellKey);
    if (!s) return;
    [s.divider removeFromSuperlayer];
    for (UIImageView *art in s.detailArtFrames.keyEnumerator.allObjects) {
        NSArray *pair=[s.detailArtFrames objectForKey:art];
        if (CGRectEqualToRect(art.frame,[pair[1] CGRectValue])) art.frame=[pair[0] CGRectValue];
    }
    for (UIImageView *icon in s.headingIcons.keyEnumerator.allObjects) {
        NSArray *pair=[s.headingIcons objectForKey:icon];
        if (CGRectEqualToRect(icon.frame,[pair[1] CGRectValue])) icon.frame=[pair[0] CGRectValue];
    }
    for (UILabel *label in s.headingFrames.keyEnumerator.allObjects) {
        NSArray *pair=[s.headingFrames objectForKey:label];
        if (CGRectEqualToRect(label.frame,[pair[1] CGRectValue])) label.frame=[pair[0] CGRectValue];
    }
    objc_setAssociatedObject(cell,&restrictedCellKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (s.appliedConfig && [cell.backgroundConfiguration isEqual:s.appliedConfig])
        cell.backgroundConfiguration=s.originalConfig;
    for (UILabel *label in s.labels.keyEnumerator.allObjects) {
        NSArray *pair=[s.labels objectForKey:label];
        if ([label.font isEqual:pair[1]]) label.font=pair[0];
    }
    for (UIView *v in s.fills.keyEnumerator.allObjects) {
        NSArray *pair=[s.fills objectForKey:v];
        if ([v.backgroundColor isEqual:pair[1]]) v.backgroundColor=pair[0];
    }
}

static BOOL NeutralFill(UIColor *color, UITraitCollection *traits) {
    CGFloat r=0,g=0,b=0,a=0;
    return color && [[color resolvedColorWithTraitCollection:traits] getRed:&r green:&g blue:&b alpha:&a] &&
        a>.05 && MAX(r,MAX(g,b))-MIN(r,MIN(g,b))<.10;
}

// Only recolour an existing native card fill. No new cells, frame changes,
// masks, hidden content, replacement buttons, or focus changes.
static BOOL PaintRestrictedFill(CP26RestrictedCell *s, UIView *v, UIColor *tint) {
    if (!v) return NO;
    NSArray *prior=[s.fills objectForKey:v];
    if (prior && [v.backgroundColor isEqual:prior[1]]) {
        if (![prior[1] isEqual:tint]) { [s.fills setObject:@[prior[0],tint] forKey:v]; v.backgroundColor=tint; }
        return YES;
    }
    if (!NeutralFill(v.backgroundColor,v.traitCollection)) return NO;
    [s.fills setObject:@[v.backgroundColor,tint] forKey:v];
    v.backgroundColor=tint;
    return YES;
}
// Native section headings can arrive independently of artwork cells (e.g.
// Wrapped). Remove only neutral backing fills; leave text, bounds, focus,
// accessibility and header interaction unchanged.
static void RestoreRestrictedHeader(UITableViewHeaderFooterView *header, CP26RestrictedHeader *state) {
    for (UILabel *label in state.labels.keyEnumerator.allObjects) {
        NSArray *pair=[state.labels objectForKey:label];
        if ([label.font isEqual:pair[1]]) label.font=pair[0];
    }
    [state.labels removeAllObjects];
    if (state.appliedConfig && [header.backgroundConfiguration isEqual:state.appliedConfig])
        header.backgroundConfiguration=state.originalConfig;
    for (UIView *view in state.fills.keyEnumerator.allObjects) {
        NSArray *pair=[state.fills objectForKey:view];
        if ([view.backgroundColor isEqual:pair[1]]) view.backgroundColor=pair[0];
    }
}
static void NativeHeaderLabels(UIView *view, NSMutableArray<UILabel *> *labels, NSUInteger depth) {
    if (!view || depth>4 || view.hidden || view.alpha<=.01 || [view isKindOfClass:UIControl.class]) return;
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label=(UILabel *)view;
        if (label.text.length && label.font) [labels addObject:label];
        return;
    }
    for (UIView *child in view.subviews) NativeHeaderLabels(child,labels,depth+1);
}
static void PaintRestrictedHeader(UITableViewHeaderFooterView *header, CP26RestrictedHeader *state, BOOL home) {
    // Native section labels (e.g. Wrapped) share the parked shelf font.
    // Keep native header frames, actions, accessibility and visible contents.
    UILabel *label=header.textLabel;
    if (!label.text.length || label.hidden || label.alpha<=.01) {
        NSMutableArray<UILabel *> *candidates=[NSMutableArray array];
        NativeHeaderLabels(header.contentView,candidates,0);
        if (candidates.count==1) label=candidates.firstObject;
    }
    if (home && label && label.text.length && label.font && !label.hidden && label.alpha>.01) {
        for (UILabel *previous in state.labels.keyEnumerator.allObjects) {
            if (previous==label) continue;
            NSArray *pair=[state.labels objectForKey:previous];
            if ([previous.font isEqual:pair[1]]) previous.font=pair[0];
            [state.labels removeObjectForKey:previous];
        }
        NSArray *old=[state.labels objectForKey:label];
        UIFont *original=old && [label.font isEqual:old[1]] ? old[0] : label.font;
        UIFont *font=CP26HomeHeadingFont(header.bounds.size.width);
        [state.labels setObject:@[original,font] forKey:label];
        if (![label.font isEqual:font]) label.font=font;
    } else {
        for (UILabel *previous in state.labels.keyEnumerator.allObjects) {
            NSArray *pair=[state.labels objectForKey:previous];
            if ([previous.font isEqual:pair[1]]) previous.font=pair[0];
        }
        [state.labels removeAllObjects];
    }
    UIBackgroundConfiguration *bg=header.backgroundConfiguration;
    if (bg && !bg.customView && ![bg isEqual:state.appliedConfig] &&
        NeutralFill(bg.backgroundColor,header.traitCollection)) {
        state.originalConfig=bg;
        UIBackgroundConfiguration *clear=[bg copy];
        clear.backgroundColor=UIColor.clearColor;
        header.backgroundConfiguration=clear;
        state.appliedConfig=header.backgroundConfiguration;
    }
    NSMutableArray<UIView *> *surfaces=[NSMutableArray arrayWithObjects:header,header.contentView,nil];
    if (header.backgroundView) [surfaces addObject:header.backgroundView];
    for (UIView *view in surfaces) {
        if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UIImageView.class] ||
            [view isKindOfClass:UIVisualEffectView.class]) continue;
        if (!NeutralFill(view.backgroundColor,view.traitCollection)) continue;
        [state.fills setObject:@[view.backgroundColor,UIColor.clearColor] forKey:view];
        view.backgroundColor=UIColor.clearColor;
    }
}

static BOOL RestrictedCellClass(UITableViewCell *cell) {
    return [cell isKindOfClass:NSClassFromString(@"CPSImageRowCell")] ||
        [cell isKindOfClass:NSClassFromString(@"CPSTableCell")] ||
        [NSStringFromClass(cell.class) hasPrefix:@"CPSAssistant"];
}

// Only native text labels; keep their frames, actions, and visibility intact.
static void PaintRestrictedLabels(CP26RestrictedCell *s, UIView *view, NSUInteger depth) {
    if (!view || depth>4 || view.hidden || view.alpha<.01) return;
    if ([view isKindOfClass:UIControl.class]) return;
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label=(UILabel *)view;
        if (![NSStringFromClass(label.class) isEqualToString:@"UITableViewLabel"] ||
            !label.font || !label.textColor) return;
        NSArray *old=[s.labels objectForKey:label];
        UIFont *original=old && [label.font isEqual:old[1]] ? old[0] : label.font;
        BOOL secondary=original.pointSize<13.0;
        UIFont *font=[original fontWithSize:MIN(original.pointSize,secondary ? 9.2 : 12.5)];
        [s.labels setObject:@[original,font] forKey:label];
        if (![label.font isEqual:font]) label.font=font;
        return;
    }
    for (UIView *child in view.subviews) PaintRestrictedLabels(s,child,depth+1);
}
// Cosmetic shelf heading: use the existing native heading and disclosure image.
// Keep the native artwork buttons, row height, focus and hit regions untouched.
static void PaintRestrictedShelfHeading(CP26RestrictedCell *s, UITableViewCell *cell) {
    UILabel *heading=nil;
    for (UIView *v in cell.contentView.subviews) {
        if ([NSStringFromClass(v.class) isEqualToString:@"UITableViewLabel"] && !v.hidden && v.alpha>.01) {
            heading=(UILabel *)v; break;
        }
    }
    if (!heading || !heading.text.length || !heading.font) return;
    NSArray *old=[s.labels objectForKey:heading];
    UIFont *original=old && [heading.font isEqual:old[1]] ? old[0] : heading.font;
    CGFloat u=MIN(1.2,MAX(.85,cell.window.bounds.size.width/400.0));
    UIFont *font=CP26HomeHeadingFont(cell.bounds.size.width);
    [s.labels setObject:@[original,font] forKey:heading];
    if (![heading.font isEqual:font]) heading.font=font;
    // Use the actual header and artwork geometry, not a hard-coded label
    // width. Restrict any repositioning to noninteractive visual elements.
    if (heading.userInteractionEnabled || heading.superview!=cell.contentView) return;
    CGRect header=CGRectNull, artwork=CGRectNull;
    for (UIView *v in cell.subviews) {
        if (v.hidden || v.alpha<.01) continue;
        if ([v isKindOfClass:UIControl.class] && v.frame.size.width>=cell.bounds.size.width*.8)
            header=v.frame;
        if ([v isKindOfClass:UIStackView.class]) artwork=v.frame;
    }
    if (CGRectIsNull(header) || CGRectIsNull(artwork)) return;
    NSArray *priorFrame=[s.headingFrames objectForKey:heading];
    CGRect nativeLabel=priorFrame && CGRectEqualToRect(heading.frame,[priorFrame[1] CGRectValue]) ?
        [priorFrame[0] CGRectValue] : heading.frame;
    CGRect nativeText=[cell.contentView convertRect:nativeLabel toView:cell];
    // First align the existing label with the actual artwork image inset.
    // This remains valid when a header has no recognizable disclosure icon.
    CGRect available=CGRectIntersection(header,[cell.contentView convertRect:cell.contentView.bounds toView:cell]);
    if (CGRectIsNull(available) || CGRectIsEmpty(available)) return;
    CGFloat left=MAX(CGRectGetMinX(available),CGRectGetMinX(artwork)+3*u);
    CGFloat right=CGRectGetMaxX(available)-5*u;
    CGFloat desired=ceil([heading sizeThatFits:CGSizeMake(CGFLOAT_MAX,CGRectGetHeight(nativeText))].width);
    if (right-left<1 || desired<1 || CGRectGetHeight(available)<CGRectGetHeight(nativeText)) return;
    CGRect targetText=nativeText;
    targetText.origin.x=left;
    targetText.size.width=MIN(desired,right-left);
    CGFloat limit=MIN(CGRectGetMaxY(available),CGRectGetMinY(artwork)-3*u);
    targetText.origin.y=MAX(CGRectGetMinY(available),MIN(CGRectGetMinY(nativeText),limit-CGRectGetHeight(nativeText)));
    if (!CGRectContainsRect(available,targetText) || CGRectGetMaxY(targetText)>limit) return;
    CGRect labelFrame=[cell convertRect:targetText toView:cell.contentView];
    [s.headingFrames setObject:@[[NSValue valueWithCGRect:nativeLabel],[NSValue valueWithCGRect:labelFrame]] forKey:heading];
    if (!CGRectEqualToRect(heading.frame,labelFrame)) heading.frame=labelFrame;
    for (UIView *v in cell.subviews) {
        if (![v isKindOfClass:UIImageView.class] || v.userInteractionEnabled || v.hidden || v.alpha<.01) continue;
        UIImageView *icon=(UIImageView *)v;
        NSArray *prior=[s.headingIcons objectForKey:icon];
        CGRect native=prior && CGRectEqualToRect(icon.frame,[prior[1] CGRectValue]) ? [prior[0] CGRectValue] : icon.frame;
        if (native.size.width<6 || native.size.width>18 || native.size.height<8 || native.size.height>22 ||
            CGRectGetMinX(native)<cell.bounds.size.width*.75 || fabs(CGRectGetMidY(native)-CGRectGetMidY(nativeText))>12) continue;
        CGRect target=native;
        target.origin.x=MIN(CGRectGetMinX(native),CGRectGetMaxX(targetText)+5*u);
        target.origin.y=CGRectGetMidY(targetText)-CGRectGetHeight(native)/2;
        if (CGRectGetMinX(target)<CGRectGetMaxX(targetText) || !CGRectContainsRect(header,target)) break;
        [s.headingIcons setObject:@[[NSValue valueWithCGRect:native],[NSValue valueWithCGRect:target]] forKey:icon];
        if (!CGRectEqualToRect(icon.frame,target)) icon.frame=target;
        break;
    }
}
// Reduce only the decorative square artwork in ordinary detail rows.
// The full native cell, focus bounds and control geometry remain unchanged.
static void PaintDetailArtwork(CP26RestrictedCell *s, UITableViewCell *cell) {
    for (UIView *view in cell.contentView.subviews) {
        if (![view isKindOfClass:UIImageView.class] || view.userInteractionEnabled || view.hidden || view.alpha<=.05 || !CGAffineTransformIsIdentity(view.transform)) continue;
        UIImageView *art=(UIImageView *)view;
        if (!art.image) continue;
        NSArray *saved=[s.detailArtFrames objectForKey:art];
        CGRect native=saved && CGRectEqualToRect(art.frame,[saved[1] CGRectValue]) ? [saved[0] CGRectValue] : art.frame;
        if (native.size.width<38 || native.size.width>64 || fabs(native.size.width-native.size.height)>2 || native.origin.x>20 || native.origin.x<0) continue;
        CGFloat side=MIN(native.size.width,34);
        CGRect target=CGRectMake(native.origin.x,CGRectGetMidY(native)-side/2,side,side);
        [s.detailArtFrames setObject:@[[NSValue valueWithCGRect:native],[NSValue valueWithCGRect:target]] forKey:art];
        if (!CGRectEqualToRect(art.frame,target)) art.frame=target;
    }
}
static void PaintRestrictedCell(UITableViewCell *cell, BOOL detail) {
    if (!RestrictedCellClass(cell) || cell.hidden) return;
    if (cell.highlighted || cell.selected || cell.focused) { RestoreRestrictedCell(cell); return; }
    CP26RestrictedCell *s=objc_getAssociatedObject(cell,&restrictedCellKey);
    if (!s) {
        s=[CP26RestrictedCell new]; s.fills=[NSMapTable weakToStrongObjectsMapTable];
        s.labels=[NSMapTable weakToStrongObjectsMapTable];
        s.headingIcons=[NSMapTable weakToStrongObjectsMapTable];
        s.headingFrames=[NSMapTable weakToStrongObjectsMapTable];
        s.detailArtFrames=[NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(cell,&restrictedCellKey,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL dark=cell.window.windowScene.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark;
    UIColor *ink=dark ? UIColor.whiteColor : UIColor.blackColor;
    BOOL imageRow=[cell isKindOfClass:NSClassFromString(@"CPSImageRowCell")];
    BOOL assistant=[NSStringFromClass(cell.class) containsString:@"Assistant"];
    // Match the parked flat lists and open artwork shelves visually, without
    // changing the native layout, selection, item count or hit regions.
    UIColor *tint=assistant ? [ink colorWithAlphaComponent:.13] : UIColor.clearColor;
    if (imageRow) PaintRestrictedShelfHeading(s,cell);
    if (!imageRow && !assistant) {
        PaintRestrictedLabels(s,cell.contentView,0);
        if (detail && [NSStringFromClass(cell.class) isEqualToString:@"CPSTableCell"]) PaintDetailArtwork(s,cell);
    }
    UIBackgroundConfiguration *bg=cell.backgroundConfiguration;
    if (s.appliedConfig && [bg isEqual:s.appliedConfig]) {
        if (![bg.backgroundColor isEqual:tint]) {
            UIBackgroundConfiguration *paint=[bg copy]; paint.backgroundColor=tint;
            cell.backgroundConfiguration=paint; s.appliedConfig=cell.backgroundConfiguration;
        }
    } else if (bg && !bg.customView && NeutralFill(bg.backgroundColor,cell.traitCollection)) {
        s.originalConfig=bg;
        UIBackgroundConfiguration *paint=[bg copy]; paint.backgroundColor=tint;
        cell.backgroundConfiguration=paint; s.appliedConfig=cell.backgroundConfiguration;
    }
    // The device report shows the opaque fill on CPSTableCell itself.
    // Clear that backing even when a separate configuration exists.
    PaintRestrictedFill(s,cell,tint);
    PaintRestrictedFill(s,cell.backgroundView,tint);
    PaintRestrictedFill(s,cell.contentView,tint);
    for (UIView *parent in @[cell,cell.contentView]) for (UIView *v in parent.subviews) {
        if (v==cell.contentView || v==cell.backgroundView || v==cell.selectedBackgroundView ||
            [v isKindOfClass:UIControl.class] || [v isKindOfClass:UILabel.class] ||
            [v isKindOfClass:UIImageView.class] || [v isKindOfClass:UIVisualEffectView.class]) continue;
        if (v.layer.cornerRadius>0 && v.bounds.size.width>=cell.bounds.size.width*.60 &&
            v.bounds.size.height>=cell.bounds.size.height*.60) PaintRestrictedFill(s,v,tint);
    }
    // Decorative separator only; no extra views participate in hit testing.
    if (!imageRow && !assistant) {
        if (!s.divider) { s.divider=[CALayer layer]; [cell.layer addSublayer:s.divider]; }
        CGFloat left=46;
        for (UIView *v in cell.contentView.subviews) if ([v isKindOfClass:UILabel.class] && !v.hidden) {
            left=CGRectGetMinX([v convertRect:v.bounds toView:cell]); break;
        }
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        s.divider.backgroundColor=[ink colorWithAlphaComponent:.18].CGColor;
        s.divider.frame=CGRectMake(left,MAX(0,cell.bounds.size.height-.5),MAX(0,cell.bounds.size.width-left-8),.5);
        [CATransaction commit];
    } else { [s.divider removeFromSuperlayer]; s.divider=nil; }

}

void CP26UpdateRestrictedBrowse(UITableView *table, BOOL enabled, BOOL home) {
    if (!table) return;
    CP26RestrictedTable *s=objc_getAssociatedObject(table,&restrictedKey);
    if (s.applying) return;
    if (!enabled || !table.window) {
        if (!s) return;
        s.applying=YES;
        for (UITableViewCell *cell in s.cells.allObjects) RestoreRestrictedCell(cell);
        RestoreRail(s.railFaces);
        for (UITableViewHeaderFooterView *header in s.headers.keyEnumerator.allObjects)
            RestoreRestrictedHeader(header,[s.headers objectForKey:header]);
        [s.headers removeAllObjects];
        [s.continuation removeFromSuperview];
        [s.underlay removeFromSuperview];
        if (table.backgroundView==s.canvas) table.backgroundView=s.originalBackground;
        if ([table.backgroundColor isEqual:UIColor.clearColor]) table.backgroundColor=s.originalColor;
        if (!table.opaque) table.opaque=s.originalOpaque;
        CP26SpotifyAppearance(table,NO);
        objc_setAssociatedObject(table,&restrictedKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [restrictedTables removeObject:table];
        return;
    }
    if (!s) {
        s=[CP26RestrictedTable new]; s.canvas=CP26ReferenceCanvas(); s.underlay=CP26ReferenceCanvas();
        s.originalBackground=table.backgroundView; s.originalColor=table.backgroundColor; s.originalOpaque=table.opaque;
        s.cells=[NSHashTable weakObjectsHashTable];
        s.headers=[NSMapTable weakToStrongObjectsMapTable];
        s.railFaces=[NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(table,&restrictedKey,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!restrictedTables) restrictedTables=[NSHashTable weakObjectsHashTable];
        [restrictedTables addObject:table];
    }
    s.applying=YES;
    CP26SpotifyAppearance(table,YES);
    if (table.backgroundView!=s.canvas) { s.originalBackground=table.backgroundView; table.backgroundView=s.canvas; }
    if (![table.backgroundColor isEqual:UIColor.clearColor]) { s.originalColor=table.backgroundColor; table.backgroundColor=UIColor.clearColor; }
    if (table.opaque) table.opaque=NO;
    // Fill the existing native parent surface behind the list (including
    // the header band). Do not move or resize any native view.
    if (table.superview && s.underlay.superview!=table.superview)
        [table.superview insertSubview:s.underlay belowSubview:table];
    if (table.superview && !CGRectEqualToRect(s.underlay.frame,table.superview.bounds))
        s.underlay.frame=table.superview.bounds;
    // Fill only the native reserved bottom strip, without resizing the table.
    UIWindow *window=table.window;
    CGRect body=[table convertRect:table.bounds toView:window];
    CGFloat gap=CGRectGetMaxY(window.bounds)-CGRectGetMaxY(body);
    if (!table.hidden && gap>=1 && gap<=window.bounds.size.width*.15 &&
        fabs(CGRectGetWidth(body)-CGRectGetWidth(window.bounds))<2 &&
        fabs(CGRectGetMinX(body)-CGRectGetMinX(window.bounds))<2) {
        if (!s.continuation) s.continuation=CP26ReferenceCanvas();
        if (s.continuation.superview!=window) [window addSubview:s.continuation];
        s.continuation.frame=CGRectMake(CGRectGetMinX(window.bounds),CGRectGetMaxY(body),CGRectGetWidth(window.bounds),gap);
        [s.continuation setNeedsLayout];
    } else [s.continuation removeFromSuperview];
    PaintRail(table,s.railFaces);
    NSArray *visible=table.visibleCells;
    for (UITableViewCell *cell in s.cells.allObjects) if (![visible containsObject:cell]) {
        RestoreRestrictedCell(cell); [s.cells removeObject:cell];
    }
    for (UITableViewCell *cell in visible) {
        if (!RestrictedCellClass(cell) || cell.hidden) continue;
        NSIndexPath *path=[table indexPathForCell:cell];
        [s.cells addObject:cell];
        id owner=table.delegate;
        BOOL detail=[owner isKindOfClass:UIViewController.class] && CP26IsBrowseDetail((UIViewController *)owner);
        PaintRestrictedCell(cell,detail);
        CP26RestrictedCell *paint=objc_getAssociatedObject(cell,&restrictedCellKey);
        if (paint.divider) paint.divider.hidden=path && path.section+1==table.numberOfSections &&
            path.row+1==[table numberOfRowsInSection:path.section];
    }
    NSMutableSet<UITableViewHeaderFooterView *> *visibleHeaders=[NSMutableSet set];
    for (NSIndexPath *path in table.indexPathsForVisibleRows) {
        UITableViewHeaderFooterView *header=[table headerViewForSection:path.section];
        if (!header || header.hidden || header.alpha<=.01 || !header.window || [visibleHeaders containsObject:header]) continue;
        [visibleHeaders addObject:header];
        CP26RestrictedHeader *state=[s.headers objectForKey:header];
        if (!state) {
            state=[CP26RestrictedHeader new]; state.fills=[NSMapTable weakToStrongObjectsMapTable];
            state.labels=[NSMapTable weakToStrongObjectsMapTable];
            [s.headers setObject:state forKey:header];
        }
        PaintRestrictedHeader(header,state,home);
    }
    for (UITableViewHeaderFooterView *header in s.headers.keyEnumerator.allObjects) {
        if ([visibleHeaders containsObject:header]) continue;
        RestoreRestrictedHeader(header,[s.headers objectForKey:header]);
        [s.headers removeObjectForKey:header];
    }
    s.applying=NO;
}


@interface CP26ListFace : UIView
@property(nonatomic,strong) UIImageView *cover, *accessory, *playing;
@property(nonatomic,strong) UILabel *title, *detail;
@property(nonatomic,strong) UIView *separator, *progressTrack, *progressFill;
@property(nonatomic,strong) UILabel *explicitMark;
@property(nonatomic) CGFloat progress, accessoryInset;
@property(nonatomic,strong) NSMapTable<UIView *,NSNumber *> *nativeAlpha;
@property(nonatomic,strong) UIColor *nativeColor;
@property(nonatomic,strong) UIBackgroundConfiguration *nativeConfiguration;
@property(nonatomic) BOOL nativeOpaque, nativeElement;
@property(nonatomic,copy) NSString *nativeLabel;
@property(nonatomic,weak) UITableViewCell *cell;
@property(nonatomic) CGFloat unit;
@property(nonatomic) BOOL homeCategory;
@end

@implementation CP26ListFace
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.userInteractionEnabled=NO;
        self.accessibilityElementsHidden=YES;
        _nativeAlpha=[NSMapTable weakToStrongObjectsMapTable];
        _cover=[UIImageView new]; _accessory=[UIImageView new]; _playing=[UIImageView new];
        _cover.contentMode=UIViewContentModeScaleAspectFill; _cover.clipsToBounds=YES;
        _accessory.contentMode=_playing.contentMode=UIViewContentModeScaleAspectFit;
        _accessory.tintColor=_playing.tintColor=[UIColor.labelColor colorWithAlphaComponent:.61];
        _title=[UILabel new]; _detail=[UILabel new]; _separator=[UIView new];
        _explicitMark=[UILabel new]; _explicitMark.text=@"E"; _explicitMark.textAlignment=NSTextAlignmentCenter;
        _explicitMark.backgroundColor=[UIColor.labelColor colorWithAlphaComponent:.58]; _explicitMark.textColor=UIColor.systemBackgroundColor;
        _explicitMark.clipsToBounds=YES;
        _progressTrack=[UIView new]; _progressFill=[UIView new];
        _progressTrack.backgroundColor=[UIColor.labelColor colorWithAlphaComponent:.23]; _progressFill.backgroundColor=UIColor.labelColor;
        _progressTrack.clipsToBounds=YES; [_progressTrack addSubview:_progressFill];
        _title.textColor=UIColor.labelColor; _detail.textColor=[UIColor.labelColor colorWithAlphaComponent:.68];
        _separator.backgroundColor=[UIColor.labelColor colorWithAlphaComponent:.18];
        for (UIView *view in @[_cover,_title,_detail,_accessory,_playing,_explicitMark,_separator,_progressTrack]) [self addSubview:view];
        _playing.image=[UIImage systemImageNamed:@"waveform"];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat u=_unit, w=self.bounds.size.width, h=self.bounds.size.height;
    CGFloat side=MIN(33*u,h-2*u), x=6*u, textX=_cover.image ? x+side+6*u : x;
    _cover.frame=CGRectMake(x,(h-side)/2,side,side);
    _cover.layer.cornerRadius=4*u;
    CGFloat right=w-7*u-_accessoryInset;
    _accessory.frame=CGRectMake(right-11*u,(h-11*u)/2,11*u,11*u);
    if (!_accessory.hidden) right-=17*u;
    _playing.frame=CGRectMake(right-12*u,(h-12*u)/2,12*u,12*u);
    if (!_playing.hidden) right-=15*u;
    if (!_explicitMark.hidden) {
        _explicitMark.frame=CGRectMake(right-8*u,(h-8*u)/2,8*u,8*u);
        _explicitMark.layer.cornerRadius=1.4*u; _explicitMark.font=[UIFont systemFontOfSize:6*u weight:UIFontWeightBold];
        right-=12*u;
    }
    CGFloat textW=MAX(1,right-textX);
    _title.font=[UIFont systemFontOfSize:11.8*u weight:UIFontWeightMedium];
    _detail.font=[UIFont systemFontOfSize:8.9*u];
    _title.frame=CGRectMake(textX,_detail.hidden ? 0 : h/2-14*u,textW,_detail.hidden ? h : 16*u);
    _detail.frame=CGRectMake(textX,h/2+2*u,textW,12.5*u);
    CGFloat progressWidth=MIN(textW,56*u);
    _progressTrack.frame=CGRectMake(textX,h-3*u,progressWidth,1.4*u);
    _progressTrack.layer.cornerRadius=.7*u;
    _progressFill.frame=CGRectMake(0,0,progressWidth*_progress,1.4*u);
    _separator.frame=CGRectMake(textX,h-.6*u,MAX(0,w-textX),.6*u);
    BOOL active=_cell.highlighted || _cell.selected || _cell.focused;
    self.backgroundColor=_homeCategory ? [UIColor.labelColor colorWithAlphaComponent:active ? .28 : .16] :
        (active ? [UIColor.labelColor colorWithAlphaComponent:.15] : UIColor.clearColor);
}
@end

static void RestoreFace(UITableViewCell *cell) {
    CP26ListFace *face=objc_getAssociatedObject(cell,&faceKey);
    if (!face) return;
    for (UIView *view in face.nativeAlpha.keyEnumerator)
        if (view.alpha==0) view.alpha=[face.nativeAlpha objectForKey:view].doubleValue;
    cell.backgroundConfiguration=face.nativeConfiguration;
    cell.backgroundColor=face.nativeColor; cell.opaque=face.nativeOpaque;
    cell.isAccessibilityElement=face.nativeElement; cell.accessibilityLabel=face.nativeLabel;
    [face removeFromSuperview];
    objc_setAssociatedObject(cell,&faceKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void RestoreNativeRow(UITableViewCell *cell) {
    NSDictionary *before=objc_getAssociatedObject(cell,&nativeRowKey);
    if (!before) return;
    cell.backgroundConfiguration=before[@"configuration"]==NSNull.null ? nil : before[@"configuration"];
    cell.backgroundColor=before[@"color"]==NSNull.null ? nil : before[@"color"];
    cell.opaque=[before[@"opaque"] boolValue];
    objc_setAssociatedObject(cell,&nativeRowKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void ClearNativeRow(UITableViewCell *cell) {
    if (!objc_getAssociatedObject(cell,&nativeRowKey)) {
        NSDictionary *before=@{@"configuration":(id)cell.backgroundConfiguration ?: NSNull.null,
            @"color":(id)cell.backgroundColor ?: NSNull.null,@"opaque":@(cell.opaque)};
        objc_setAssociatedObject(cell,&nativeRowKey,before,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIBackgroundConfiguration *bg=[UIBackgroundConfiguration clearConfiguration];
    bg.backgroundColor=(cell.isFocused || cell.isSelected || cell.isHighlighted) ?
        [UIColor.labelColor colorWithAlphaComponent:.15] : UIColor.clearColor;
    if (![cell.backgroundConfiguration isEqual:bg]) cell.backgroundConfiguration=bg;
    cell.opaque=NO;
    if (![cell.backgroundColor isEqual:UIColor.clearColor]) cell.backgroundColor=UIColor.clearColor;
}
void CP26BrowseCellReused(UITableViewCell *cell) { RestoreRestrictedCell(cell); RestoreFace(cell); RestoreNativeRow(cell); }
void CP26BrowseCellStateChanged(UITableViewCell *cell) {
    CP26ListFace *face=objc_getAssociatedObject(cell,&faceKey);
    [face setNeedsLayout];
    if (objc_getAssociatedObject(cell,&nativeRowKey)) ClearNativeRow(cell);
    if (objc_getAssociatedObject(cell,&restrictedCellKey) && (cell.highlighted || cell.selected || cell.focused)) RestoreRestrictedCell(cell);
}

static void SuppressNativePart(CP26ListFace *face, UIView *view, UIView *accessory) {
    if (view==accessory || view==face) return;
    if (accessory && [accessory isDescendantOfView:view]) {
        for (UIView *child in view.subviews) SuppressNativePart(face,child,accessory);
        return;
    }
    if (![face.nativeAlpha objectForKey:view]) [face.nativeAlpha setObject:@(view.alpha) forKey:view];
    if (view.alpha!=0) view.alpha=0;
}

static void PaintFace(UITableViewCell *cell, CPListItem *item, NSUInteger tab, CGFloat u, BOOL last) {
    UIView *nativeAccessory=cell.accessoryView;
    BOOL separatelyActionable=([nativeAccessory isKindOfClass:UIControl.class] &&
        ((UIControl *)nativeAccessory).allControlEvents!=0) || nativeAccessory.gestureRecognizers.count>0;
    if (!item.text.length) { RestoreFace(cell); ClearNativeRow(cell); return; }
    RestoreNativeRow(cell);
    CP26ListFace *face=objc_getAssociatedObject(cell,&faceKey);
    if (!face) {
        face=[[CP26ListFace alloc] initWithFrame:cell.bounds];
        face.cell=cell; face.nativeColor=cell.backgroundColor; face.nativeOpaque=cell.opaque;
        face.nativeElement=cell.isAccessibilityElement; face.nativeLabel=cell.accessibilityLabel;
        face.nativeConfiguration=cell.backgroundConfiguration;
        objc_setAssociatedObject(cell,&faceKey,face,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        cell.backgroundConfiguration=[UIBackgroundConfiguration clearConfiguration];
        [cell addSubview:face];
    }
    cell.opaque=NO; cell.backgroundColor=UIColor.clearColor;
    UIView *action=separatelyActionable ? nativeAccessory : nil;
    if (action) for (UIView *v in face.nativeAlpha.keyEnumerator.allObjects) {
        if (v!=action && ![action isDescendantOfView:v] && ![v isDescendantOfView:action]) continue;
        if (v.alpha==0) v.alpha=[face.nativeAlpha objectForKey:v].doubleValue;
        [face.nativeAlpha removeObjectForKey:v];
    }
    for (UIView *v in cell.subviews)
        if (v!=face && v!=cell.selectedBackgroundView) SuppressNativePart(face,v,action);
    face.accessoryInset=action ? MAX(0,cell.bounds.size.width-CGRectGetMinX([action convertRect:action.bounds toView:cell])) : 0;
    if (cell.subviews.lastObject!=face) [cell bringSubviewToFront:face];
    face.unit=u; face.homeCategory=(tab==0);
    face.layer.cornerRadius=face.homeCategory ? 9*u : 0;
    face.frame=face.homeCategory ? CGRectInset(cell.bounds,2*u,2*u) : cell.bounds; face.cover.image=item.image ?: cell.imageView.image;
    face.title.text=item.text; face.detail.text=item.detailText; face.detail.hidden=!item.detailText.length;
    UIImage *accessory=item.accessoryImage;
    if (!accessory) {
        if (item.accessoryType==CPListItemAccessoryTypeCloud) accessory=[UIImage systemImageNamed:@"icloud"];
        else if (item.accessoryType==CPListItemAccessoryTypeDisclosureIndicator || tab==0 || tab==2 || tab==3)
            accessory=[UIImage systemImageNamed:@"chevron.right"];
    }
    face.accessory.image=accessory; face.accessory.hidden=action || !accessory;
    face.playing.hidden=!item.playing; face.separator.hidden=last;
    face.alpha=item.enabled ? 1 : .55;
    face.explicitMark.hidden=!item.isExplicitContent;
    face.progress=isfinite(item.playbackProgress) ? MIN(1,MAX(0,item.playbackProgress)) : 0;
    face.progressTrack.hidden=face.progress<=0;
    cell.isAccessibilityElement=action ? face.nativeElement : YES;
    cell.accessibilityLabel=action ? face.nativeLabel : item.detailText.length ?
        [NSString stringWithFormat:@"%@, %@",item.text,item.detailText] : item.text;
    [face setNeedsLayout];
}

@interface CP26BrowseState : NSObject
@property(nonatomic,weak) UITableView *table;
@property(nonatomic,strong) UIView *canvas, *originalBackground, *underlay;
@property(nonatomic,strong) CP26PlacedViews *geometry;
@property(nonatomic,strong) NSHashTable<UITableViewCell *> *visible;
@property(nonatomic,strong) NSMapTable<UITableViewCell *,id> *assistantBackgrounds;
@property(nonatomic,strong) NSMapTable<UIImageView *,NSValue *> *railTransforms;
@property(nonatomic,strong) NSMapTable<UIImageView *,CP26RailFace *> *railFaces;
@property(nonatomic,strong) UIColor *tableColor;
@property(nonatomic) UITableViewCellSeparatorStyle separators;
@property(nonatomic) BOOL tableOpaque, applying, resolvingRow;
@property(nonatomic) NSUInteger tab;
@property(nonatomic,strong) NSMapTable<UITableViewHeaderFooterView *,id> *headers;
@property(nonatomic) CGFloat insetDelta, appliedInsetTop;
@end
@implementation CP26BrowseState
@end

static void HeaderInset(CP26BrowseState *s, CGFloat delta) {
    UITableView *t=s.table;
    if (s.insetDelta!=0 && fabs(t.contentInset.top-s.appliedInsetTop)>.1) s.insetDelta=0;
    if (fabs(delta-s.insetDelta)<.1) return;
    CGFloat oldTop=t.adjustedContentInset.top;
    BOOL atTop=!t.tracking && !t.decelerating && fabs(t.contentOffset.y+oldTop)<1.5;
    UIEdgeInsets inset=t.contentInset; inset.top+=delta-s.insetDelta;
    s.insetDelta=delta; s.appliedInsetTop=inset.top; t.contentInset=inset;
    if (atTop) t.contentOffset=CGPointMake(t.contentOffset.x,-t.adjustedContentInset.top);
}

static void RestoreAssistant(CP26BrowseState *s, UITableViewCell *cell) {
    id original=[s.assistantBackgrounds objectForKey:cell];
    if (original) {
        cell.backgroundConfiguration=original==NSNull.null ? nil : original;
        [s.assistantBackgrounds removeObjectForKey:cell];
    }
}
static void RestoreTable(UITableView *table) {
    CP26BrowseState *s=objc_getAssociatedObject(table,&browseKey);
    if (!s || s.applying) return;
    s.applying=YES;
    for (UITableViewCell *cell in s.visible.allObjects) { CP26BrowseCellReused(cell); RestoreAssistant(s,cell); }
    RestoreRail(s.railFaces);
    for (UIImageView *image in s.railTransforms.keyEnumerator) image.transform=[s.railTransforms objectForKey:image].CGAffineTransformValue;
    for (UITableViewHeaderFooterView *header in s.headers.keyEnumerator) {
        id old=[s.headers objectForKey:header]; header.backgroundConfiguration=old==NSNull.null ? nil : old;
    }
    CP26SpotifyAppearance(table,NO);
    HeaderInset(s,0);
    [s.geometry restore];
    if (table.backgroundView==s.canvas) table.backgroundView=s.originalBackground;
    [s.underlay removeFromSuperview];
    table.backgroundColor=s.tableColor; table.opaque=s.tableOpaque; table.separatorStyle=s.separators;
    objc_setAssociatedObject(table,&browseKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [tables removeObject:table];
}
static void LayoutRail(CP26BrowseState *s, UIView *rail, CGFloat u) {
    for (UIView *button in rail.subviews) {
        if (![NSStringFromClass(button.class) isEqualToString:@"_UIStaticScrollbarButton"]) continue;
        for (UIImageView *image in button.subviews) {
            if (![image isKindOfClass:UIImageView.class] || !image.image || image.bounds.size.width<1) continue;
            NSValue *prior=[s.railTransforms objectForKey:image];
            if (!prior) {
                prior=[NSValue valueWithCGAffineTransform:image.transform]; [s.railTransforms setObject:prior forKey:image];
            }
            // Keep the native button, focus ring and enabled/disabled presentation.
            CGFloat scale=MIN(1,(11*u)/MAX(1,MIN(image.image.size.width,image.bounds.size.width)));
            CGAffineTransform tr=CGAffineTransformScale(prior.CGAffineTransformValue,scale,scale);
            if (!CGAffineTransformEqualToTransform(image.transform,tr)) image.transform=tr;
        }
    }
}
void CP26UpdateBrowseTable(UITableView *table, NSUInteger tab, BOOL compactHeader) {
    CP26BrowseState *s=objc_getAssociatedObject(table,&browseKey);
    if (tab==NSNotFound || !table.window) { RestoreTable(table); return; }
    if (s.applying) return;
    if (!s) {
        s=[CP26BrowseState new]; s.table=table; s.geometry=[CP26PlacedViews new];
        s.originalBackground=table.backgroundView; s.separators=table.separatorStyle;
        s.tableColor=table.backgroundColor; s.tableOpaque=table.opaque;
        s.canvas=CP26ReferenceCanvas(); s.underlay=CP26ReferenceCanvas();
        s.railTransforms=[NSMapTable weakToStrongObjectsMapTable]; s.railFaces=[NSMapTable weakToStrongObjectsMapTable]; s.visible=[NSHashTable weakObjectsHashTable];
        s.assistantBackgrounds=[NSMapTable weakToStrongObjectsMapTable];
        s.headers=[NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(table,&browseKey,s,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!tables) tables=[NSHashTable weakObjectsHashTable]; [tables addObject:table];
        if (tab>0) {
            __weak UITableView *weakTable=table;
            dispatch_async(dispatch_get_main_queue(), ^{
                UITableView *t=weakTable;
                if (t.window && objc_getAssociatedObject(t,&browseKey)==s && !t.hasUncommittedUpdates)
                    [UIView performWithoutAnimation:^{ [t beginUpdates]; [t endUpdates]; }];
            });
        }
    }
    s.applying=YES; s.tab=tab;
    CP26SpotifyAppearance(table,YES);
    UIWindow *window=table.window;
    CGFloat w=window.bounds.size.width, u=w/400;
    if (table.backgroundView!=s.canvas) table.backgroundView=s.canvas;
    if (table.separatorStyle!=UITableViewCellSeparatorStyleNone) table.separatorStyle=UITableViewCellSeparatorStyleNone;
    if (table.opaque) table.opaque=NO;
    if (![table.backgroundColor isEqual:UIColor.clearColor]) table.backgroundColor=UIColor.clearColor;
    if (table.superview && s.underlay.superview!=table.superview) [table.superview insertSubview:s.underlay belowSubview:table];
    if (!CGRectEqualToRect(s.underlay.frame,table.superview.bounds)) s.underlay.frame=table.superview.bounds;
    if (w<320 || w>560 || window.bounds.size.height<w) {
        // Retain the established Home shelves on other CarPlay displays. UIKit
        // supplies their viewport, rail and row widths on those displays.
        HeaderInset(s,0); [s.geometry restore]; PaintRail(table,s.railFaces); s.applying=NO; return;
    }
    CGRect visible=[table convertRect:table.bounds toView:window];
    CGFloat nativeBottom=CGRectGetHeight(window.bounds)-CGRectGetMaxY(visible);
    CGFloat desiredBottom=CGRectGetHeight(window.bounds)-42*u;
    if (nativeBottom>=33*u && nativeBottom<=53*u &&
        CGRectGetMaxY([table.superview convertRect:table.superview.bounds toView:window])>=desiredBottom) {
        visible.size.height=desiredBottom-CGRectGetMinY(visible);
        [s.geometry place:table in:window rect:visible];
    }
    if (s.insetDelta!=0 && fabs(table.contentInset.top-s.appliedInsetTop)>.1) s.insetDelta=0;
    CGFloat nativeTop=table.adjustedContentInset.top-s.insetDelta;
    CGFloat wantedTop=33*u-CGRectGetMinY(visible);
    CGFloat delta=compactHeader && nativeTop>wantedTop && wantedTop>=0 ? wantedTop-nativeTop : 0;
    HeaderInset(s,delta);
    UIView *wrapper=nil, *rail=nil;
    for (UIView *view in table.subviews) {
        NSString *name=NSStringFromClass(view.class);
        if ([name isEqualToString:@"UITableViewWrapperView"]) wrapper=view;
        if ([name isEqualToString:@"_UIStaticScrollBar"] && !view.hidden && view.alpha>.01) rail=view;
    }
    BOOL scrolling=table.contentSize.height+table.adjustedContentInset.top+table.adjustedContentInset.bottom>table.bounds.size.height+1;
    CGFloat right=(scrolling ? 368 : 393)*u;
    if (wrapper) {
        CGRect frame=wrapper.frame; frame.origin.x=9*u; frame.size.width=right-frame.origin.x;
        [s.geometry place:wrapper in:table rect:frame];
    }
    if (rail && scrolling) {
        CGRect frame=rail.frame; frame.origin.x=370*u; frame.size.width=30*u;
        [s.geometry place:rail in:table rect:frame]; LayoutRail(s,rail,u);
    }
    PaintRail(table,s.railFaces);
    NSArray *visibleCells=table.visibleCells;
    for (UITableViewCell *cell in s.visible.allObjects) if (![visibleCells containsObject:cell]) {
        CP26BrowseCellReused(cell); RestoreAssistant(s,cell); [s.visible removeObject:cell];
        [s.geometry restoreView:cell];
    }
    for (UITableViewCell *cell in visibleCells) {
        [s.visible addObject:cell];
        if (wrapper && cell.superview==wrapper) {
            CGRect frame=cell.frame; frame.origin.x=0; frame.size.width=wrapper.bounds.size.width;
            [s.geometry place:cell in:wrapper rect:frame];
        }

        NSIndexPath *path=[table indexPathForCell:cell];
        id item=path ? CP26BrowseModel(table,path) : nil;
        if (tab==0) {
            if ([item isKindOfClass:CPListItem.class] && [item text].length && ![item image] && ![item detailText].length)
                PaintFace(cell,item,0,u,YES);
            else { RestoreFace(cell); RestoreNativeRow(cell); }
            continue;
        }
        if ([item isKindOfClass:CPListItem.class]) {
            RestoreAssistant(s,cell);
            BOOL last=path.section+1==table.numberOfSections && path.row+1==[table numberOfRowsInSection:path.section];
            PaintFace(cell,item,tab,u,last);
        } else {
            RestoreFace(cell);
            if ([NSStringFromClass(cell.class) rangeOfString:@"Assistant" options:NSCaseInsensitiveSearch].location!=NSNotFound) {
                if (![s.assistantBackgrounds objectForKey:cell])
                    [s.assistantBackgrounds setObject:(id)cell.backgroundConfiguration ?: NSNull.null forKey:cell];
                UIBackgroundConfiguration *bg=[UIBackgroundConfiguration clearConfiguration];
                bg.backgroundColor=[UIColor.labelColor colorWithAlphaComponent:(cell.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark ? .12 : .10)]; bg.cornerRadius=16*u;
                if (![cell.backgroundConfiguration isEqual:bg]) cell.backgroundConfiguration=bg;
            } else { RestoreAssistant(s,cell); if (tab==CP26BrowseDetail) ClearNativeRow(cell); }
        }
    }
    if (tab==CP26BrowseDetail) {
        for (NSIndexPath *path in table.indexPathsForVisibleRows) {
            UITableViewHeaderFooterView *header=[table headerViewForSection:path.section];
            if (!header) continue;
            if (![s.headers objectForKey:header]) [s.headers setObject:(id)header.backgroundConfiguration ?: NSNull.null forKey:header];
            UIBackgroundConfiguration *clear=[UIBackgroundConfiguration clearConfiguration];
            if (![header.backgroundConfiguration isEqual:clear]) header.backgroundConfiguration=clear;
        }
    }
    s.applying=NO;
}
NSIndexPath *CP26BrowsePathAtPoint(UITableView *t, CGPoint p, NSIndexPath *native) {
    CP26BrowseState *s=objc_getAssociatedObject(t,&browseKey);
    if (!s || s.applying || s.resolvingRow || s.tab==0 || !CGRectContainsPoint(t.bounds,p)) return native;
    for (UITableViewHeaderFooterView *header in s.headers.keyEnumerator)
        if (header.window && !header.hidden && CGRectContainsPoint(header.bounds,[header convertPoint:p fromView:t])) return native;
    // Keep UIKit's vertical row lookup and block selection in the scroll rail.
    // The visible native cells may be wider than the original wrapper.
    for (UITableViewCell *cell in s.visible.allObjects) {
        if (cell.hidden || !cell.window || !objc_getAssociatedObject(cell,&faceKey)) continue;
        CGRect box=[cell convertRect:cell.bounds toView:t];
        if (p.y<CGRectGetMinY(box) || p.y>=CGRectGetMaxY(box)) continue;
        if (!CGRectContainsPoint(box,p)) return nil;
        if (native) return native;
        s.resolvingRow=YES;
        NSIndexPath *path=[t indexPathForCell:cell];
        s.resolvingRow=NO;
        return path;
    }
    return native;
}
BOOL CP26BrowseHasCanvas(UIWindow *window) {
    for (UITableView *table in tables.allObjects) {
        CP26BrowseState *s=objc_getAssociatedObject(table,&browseKey);
        if (table.window==window && !table.hidden && s.canvas.superview) return YES;
    }
    return NO;
}
void CP26RefreshBrowseGeometry(void) {
    for (UITableView *t in tables.allObjects) [t setNeedsLayout];
    for (UITableView *t in restrictedTables.allObjects) [t setNeedsLayout];
}
void CP26RestoreBrowseTables(void) {
    for (UITableView *t in restrictedTables.allObjects) CP26UpdateRestrictedBrowse(t,NO,NO);
    for (UITableView *t in tables.allObjects) { RestoreTable(t); [t reloadData]; }
}
void CP26BrowseReport(NSMutableString *report) {
    for (UITableView *t in restrictedTables.allObjects) {
        CP26RestrictedTable *s=objc_getAssociatedObject(t,&restrictedKey);
        if (!t.window || !s) continue;
        NSUInteger painted=0, alignedHeadings=0, sectionHeadings=0;
        for (UITableViewCell *cell in s.cells.allObjects) {
            CP26RestrictedCell *face=objc_getAssociatedObject(cell,&restrictedCellKey);
            if (face.appliedConfig || face.fills.count) painted++;
            alignedHeadings+=face.headingFrames.count;
        }
        for (CP26RestrictedHeader *header in s.headers.objectEnumerator)
            sectionHeadings+=header.labels.count;
        [report appendFormat:@"RESTRICTED BROWSE cosmeticOnly=1 gradient=%d nativeRows=%lu styledCards=%lu railGlyphs=%lu alignedHeadings=%lu sectionHeadings=%lu\n",
            t.backgroundView==s.canvas,(unsigned long)t.visibleCells.count,(unsigned long)painted,(unsigned long)s.railFaces.count,(unsigned long)alignedHeadings,(unsigned long)sectionHeadings];
    }
    for (UITableView *t in tables.allObjects) {
        CP26BrowseState *s=objc_getAssociatedObject(t,&browseKey);
        if (!t.window || !s) continue;
        NSUInteger painted=0;
        for (UITableViewCell *cell in t.visibleCells) if (objc_getAssociatedObject(cell,&faceKey)) painted++;
        for (UITableViewCell *cell in t.visibleCells) CP26ReportHit(report,@"browse row",cell);
        [report appendFormat:@"BROWSE tab=%lu viewport=%@ topInset=%.1f visibleRows=%lu styledListRows=%lu assistantRows=%lu\n",
            (unsigned long)s.tab,NSStringFromCGRect([t convertRect:t.bounds toView:t.window]),t.adjustedContentInset.top,
            (unsigned long)t.visibleCells.count,(unsigned long)painted,(unsigned long)s.assistantBackgrounds.count];
    }
}
