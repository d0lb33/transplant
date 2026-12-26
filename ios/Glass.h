/* Liquid Glass for the controls of every screen, and what stands in for it before iOS 26. Glass is for what is pressed and what
 * floats over a picture. Lists and text stay on plain surfaces. */
#pragma once
#import <UIKit/UIKit.h>

static inline UIVisualEffect *daisy_glass(BOOL pressed) {      /* pressed: it answers to a finger */
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *g = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        g.interactive = pressed;
        return g;
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial];
}
static inline UIVisualEffectView *daisy_glass_card(CGFloat radius) {
    UIVisualEffect *effect = daisy_glass(NO);
    if (@available(iOS 26.0, *)) if ([effect isKindOfClass:UIGlassEffect.class])        // words on it stay readable over a bright picture
        ((UIGlassEffect *)effect).tintColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
            return t.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:0 alpha:.45] : [UIColor colorWithWhite:1 alpha:.45]; }];
    UIVisualEffectView *v = [[UIVisualEffectView alloc] initWithEffect:effect];
    if (@available(iOS 26.0, *)) v.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:radius]];
    else { v.layer.cornerRadius = radius; v.layer.cornerCurve = kCACornerCurveContinuous; v.clipsToBounds = YES; }
    return v;
}
/* The one thing to do on a screen. It is solid: prominent glass always writes in white, which a light color cannot carry. */
static inline UIButtonConfiguration *daisy_glass_main(UIColor *fill, UIColor *text) {
    UIButtonConfiguration *c = UIButtonConfiguration.filledButtonConfiguration;
    c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    c.baseBackgroundColor = fill;
    c.baseForegroundColor = text;
    return c;
}
static inline UIButtonConfiguration *daisy_glass_button(UIColor *text) {
    UIButtonConfiguration *c;
    if (@available(iOS 26.0, *)) c = UIButtonConfiguration.glassButtonConfiguration;
    else { c = UIButtonConfiguration.filledButtonConfiguration; c.baseBackgroundColor = [text colorWithAlphaComponent:.16]; }
    c.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    c.baseForegroundColor = text;
    return c;
}
/* Where a folding screen bends while it is half open, in v; CGRectNull when it is flat or has no fold. Ask while v lays out. */
static inline CGRect daisy_fold(UIView *v) {
#if !TARGET_OS_MACCATALYST
    if (@available(iOS 27.1, *))
        for (UIViewReservedRegion *r in [v reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind])
            if (r.active) return CGRectInset(r.frame, -r.margins.left, -r.margins.top);
#endif
    return CGRectNull;
}
