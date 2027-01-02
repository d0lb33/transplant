#import <objc/runtime.h>
// Run with tests/ios/touch_ui.sh <booted simulator UDID>, or touch_ui.sh mac to use Mac Catalyst instead.
// Call UIKit's public tracking methods with local sample points to exercise
// the real control-to-XInput path without a guest binary or a paired gamepad.
#import "../../ios/TouchController.m"
#include <assert.h>
#if TARGET_OS_MACCATALYST
int daisy_mac_whole(double *w, double *h) { *w = 1800; *h = 1130; return 1; }     // ios/MacWindow.m
#endif
/* The Resolution menu: up to the screen's own, and a choice made on a larger screen stays until another is made */
static void checkLines(void) {
    NSUserDefaults *d = daisy_game_defaults(); id before = [d objectForKey:linesKey];
    NSArray<NSNumber *> *values; NSInteger at; int screen = daisy_screen_lines();
    [d setInteger:0 forKey:linesKey]; NSArray *names = daisy_line_names(&values, d, &at);
    assert(at == 0 && [names[0] isEqual:@"Auto"] && names.count == values.count && [names.lastObject isEqual:([NSString stringWithFormat:@"Native (%dp)", screen])]);
    for (NSNumber *v in values) assert(v.intValue < screen);
    [d setInteger:DAISY_LINES_SCREEN forKey:linesKey]; daisy_line_names(&values, d, &at); assert(at == (NSInteger)values.count - 1);
    [d setInteger:720 forKey:linesKey]; daisy_line_names(&values, d, &at); assert(values[at].intValue == 720);
    [d setInteger:9000 forKey:linesKey]; daisy_line_names(&values, d, &at); assert(at == (NSInteger)values.count - 1);
    DaisyTouchPad *pad = [[DaisyTouchPad alloc] initWithFrame:CGRectMake(0, 0, 800, 400)];
    [pad changed]; assert([d integerForKey:linesKey] == 9000);
    UISegmentedControl *lines = [pad valueForKey:@"_lines"]; lines.selectedSegmentIndex = 1; [pad changed]; assert([d integerForKey:linesKey] == 540);
    assert([[pad aboutLines] containsString:@"start"]);
    if (before) [d setObject:before forKey:linesKey]; else [d removeObjectForKey:linesKey];
}

dispatch_block_t daisy_launch_home;                       // ios/Launcher.m: set in an app of many games
NSString *daisy_launch_name;
static int held;
void daisy_hold(int on) { held = on; }                    // ios/Background.m

extern char typed_keys[512];
extern int passed_taps, right_taps, game_finger, seconds;
extern double scrolled;
static void settle(double seconds) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static void expectKeys(const char *keys, double seconds) {
    settle(seconds);
    if (strcmp(typed_keys, keys)) { fprintf(stderr, "sent %s\nwant %s\n", typed_keys, keys); abort(); }
    typed_keys[0] = 0;
}

@interface SamplePoint : NSObject
@property CGPoint point;
@property NSTimeInterval timestamp;
@end
@implementation SamplePoint
- (UITouchType)type { return UITouchTypeDirect; }        // UIKit asks
- (CGPoint)locationInView:(UIView *)view { return self.point; }
@end

// simctl spawn has no UIApplication to dispatch UIControl actions.
static void dispatchInput(DaisyTouchPad *hud, UIControl *key, UIControlEvents event) {
    NSArray *actions = [key actionsForTarget:hud forControlEvent:event];
    assert(actions.count == 1);
    if (event == UIControlEventTouchCancel) {
        assert([actions.firstObject isEqual:@"cancel:"]);
        [hud cancel:(DaisyKey *)key];
    } else {
        assert([actions.firstObject isEqual:@"input:"]);
        [hud input:(DaisyKey *)key];
    }
}

static xpad readPad(void) {
    xpad pad;
    uint32_t packet;
    assert(!daisy_touch_poll((xpad){0}, &packet, &pad));
    assert(packet);
    return pad;
}

// The controls changed from the gamepad to keys: nothing stays pressed, and on a Mac player one is gone with them.
static BOOL letGo(void) {
    if (TARGET_OS_MACCATALYST) return daisy_touch_poll((xpad){0}, NULL, NULL) == 1167 && !touch_bits(state.touch);
    return !readPad().b;
}

static void begin(DaisyTouchPad *hud, DaisyKey *key, SamplePoint *touch, double time, CGPoint at) {
    touch.point = at; touch.timestamp = time;
    assert([(UIControl *)key beginTrackingWithTouch:(id)touch withEvent:nil]);
    dispatchInput(hud, key, UIControlEventValueChanged);
}
static void move(DaisyTouchPad *hud, DaisyKey *key, SamplePoint *touch, CGPoint at) {
    touch.point = at;
    assert([(UIControl *)key continueTrackingWithTouch:(id)touch withEvent:nil]);
    dispatchInput(hud, key, UIControlEventValueChanged);
}
static void end(DaisyTouchPad *hud, DaisyKey *key, SamplePoint *touch) {
    [(UIControl *)key endTrackingWithTouch:(id)touch withEvent:nil];
    dispatchInput(hud, key, UIControlEventValueChanged);
}
#define near(a,b) (hypot((a).x-(b).x,(a).y-(b).y) < 1)

// The editor's button with this title, found where a finger would touch it.
static void press(DaisyTouchPad *hud, NSString *title) {
    UIView *panel = [hud valueForKey:@"_editor"];
    [panel layoutIfNeeded];
    UIButton *hit = nil;
    for (CGFloat y=2; y<panel.bounds.size.height; y+=6) for (CGFloat x=2; x<panel.bounds.size.width; x+=6) {
        UIButton *b = (UIButton *)[hud hitTest:[panel convertPoint:CGPointMake(x,y) toView:hud] withEvent:nil];
        if ([b isKindOfClass:UIButton.class] && [b.configuration.title isEqual:title]) hit = b;
    }
    assert(hit && hit.enabled);
    NSArray *actions = [hit actionsForTarget:hud forControlEvent:UIControlEventTouchUpInside];
    assert(actions.count == 1);
    SEL action = NSSelectorFromString(actions.firstObject);
    ((void (*)(id,SEL))[hud methodForSelector:action])(hud,action);
}

@interface SampleEvent : NSObject
@property NSTimeInterval timestamp;
@property UIEventType type;
@property UIEventButtonMask buttonMask;
@end
@implementation SampleEvent
@end
static SampleEvent *sample(double time, UIEventButtonMask buttons) {
    SampleEvent *e = [SampleEvent new];
    e.timestamp = time; e.type = UIEventTypeTouches; e.buttonMask = buttons;
    return e;
}
static SamplePoint *finger(double time, CGFloat x, CGFloat y) {
    SamplePoint *t = [SamplePoint new];
    t.timestamp = time; t.point = CGPointMake(x,y);
    return t;
}
static void checkClicks(int left, int right) {
    settle(.35);
    if (passed_taps-right_taps != left || right_taps != right) { fprintf(stderr,"%d left and %d right clicks, not %d and %d\n",passed_taps-right_taps,right_taps,left,right); abort(); }
    passed_taps = right_taps = 0;
}

// Two fingers together are a right click wherever they land, and never a left one too. The pad is 951 x 669.
static void checkTwoFingers(DaisyTouchPad *hud) {
    NSArray<DaisyKey *> *keys = [[hud valueForKey:@"_controls"] subviews];
    DaisyKey *left = keys[Left], *right = keys[Right];
    [hud reset]; [hud wake]; settle(.4);
    passed_taps = right_taps = 0;
    for (int playing=0; playing<2; playing++) {
        double t = 1000+playing*1000;
        #define in_play() played = playing ? CACurrentMediaTime() : 0
        // Both on one stick's side: at once, one after the other, and lifted in either order
        for (int n=0; n<4; n++, t+=10) {
            SamplePoint *a = finger(t,300,330), *b = finger(t+(n&1)*.06,360,320);
            in_play();
            if (n & 1) {
                [left touchesBegan:(id)[NSSet setWithObject:a] withEvent:nil];
                assert([hud hitTest:b.point withEvent:(id)sample(b.timestamp,0)] == left);
                [left touchesBegan:(id)[NSSet setWithObject:b] withEvent:nil];
            } else [left touchesBegan:(id)[NSSet setWithObjects:a,b,nil] withEvent:nil];
            assert(left.two && left.down && !left.offset.x && !left.offset.y);
            a.timestamp = b.timestamp = t+.3;
            [left touchesEnded:(id)[NSSet setWithObject:n&2 ? a : b] withEvent:nil];
            [left touchesEnded:(id)[NSSet setWithObject:n&2 ? b : a] withEvent:nil];
            assert(!left.down);
            checkClicks(0,1);
        }
        // One on each side
        for (int n=0; n<2; n++, t+=10) {
            SamplePoint *a = finger(t,300,330), *b = finger(t+.05,640,330);
            in_play();
            begin(hud,left,a,t,a.point); begin(hud,right,b,t+.05,b.point);
            a.timestamp = b.timestamp = t+.2;
            if (n) { end(hud,right,b); end(hud,left,a); } else { end(hud,left,a); end(hud,right,b); }
            checkClicks(0,1);
        }
        // One of them pushes its stick: the other's tap is a plain one
        for (int n=0; n<2; n++, t+=10) {
            SamplePoint *a = finger(t,300,330), *b = finger(t+.05,640,330);
            in_play();
            begin(hud,left,a,t,a.point); begin(hud,right,b,t+.05,b.point);
            if (n) move(hud,left,a,CGPointMake(300,280)); else move(hud,right,b,CGPointMake(640,280));
            assert(n ? readPad().ly > 0 : readPad().ry > 0);
            a.timestamp = b.timestamp = t+.2;
            end(hud,left,a); end(hud,right,b);
            checkClicks(1,0);
        }
        // One on the game, which makes the click: first or second
        for (int n=0; n<2; n++, t+=10) {
            SamplePoint *a = finger(t,300,330);
            in_play(); seconds = 0;
            if (n) game_finger = 1;
            begin(hud,left,a,t,a.point);
            game_finger = 1;
            if (!n) { assert(![hud hitTest:CGPointMake(475,300) withEvent:(id)sample(t+.05,0)]); settle(.02); }
            assert(left.second && seconds == 1);
            game_finger = 0;
            a.timestamp = t+.2; end(hud,left,a);
            checkClicks(0,0);
        }
        // It moves after all, and gives the game its finger back
        SamplePoint *a = finger(t,300,330);
        in_play(); seconds = 0; game_finger = 1;
        begin(hud,left,a,t,a.point); move(hud,left,a,CGPointMake(300,280));
        assert(!seconds && !left.second && readPad().ly > 0);
        end(hud,left,a); game_finger = 0; checkClicks(0,0); t += 10;
        // A finger that comes later is the game's, as before, and the stick goes on
        begin(hud,left,a,t,CGPointMake(300,330)); move(hud,left,a,CGPointMake(300,280));
        assert(![hud hitTest:CGPointMake(180,220) withEvent:(id)sample(t+.05,0)]);
        end(hud,left,a); t += 10;
        begin(hud,left,a,t,CGPointMake(300,330));
        assert(![hud hitTest:CGPointMake(180,220) withEvent:(id)sample(t+.5,0)]);
        a.timestamp = t+.6; end(hud,left,a); checkClicks(0,0); t += 10;
        // One finger still taps, and two right clicks in a row are no L3
        in_play(); begin(hud,left,a,t,CGPointMake(300,330)); a.timestamp += .1; end(hud,left,a); checkClicks(1,0); t += 10;
        for (int n=0; n<2; n++) {
            SamplePoint *c = finger(t+n*.2,300,330), *d = finger(t+n*.2,360,320);
            [left touchesBegan:(id)[NSSet setWithObjects:c,d,nil] withEvent:nil];
            assert(!left.bits);
            c.timestamp = d.timestamp = t+n*.2+.1;
            [left touchesEnded:(id)[NSSet setWithObjects:c,d,nil] withEvent:nil];
        }
        checkClicks(0,2); t += 10;
        // Two fingers that drag scroll the game and leave the stick alone
        a = finger(t,300,330); SamplePoint *b = finger(t,360,320);
        [left touchesBegan:(id)[NSSet setWithObjects:a,b,nil] withEvent:nil];
        SamplePoint *first = (id)left.finger;
        scrolled = 0; CGFloat from = first.point.y;
        for (int i=1; i<=5; i++) {
            a.point = CGPointMake(a.point.x,a.point.y+10); b.point = CGPointMake(b.point.x,b.point.y+10);
            [left touchesMoved:(id)[NSSet setWithObjects:a,b,nil] withEvent:nil];
        }
        assert(fabs(scrolled-(first.point.y-from)) < .1 && !left.offset.y);
        [left touchesEnded:(id)[NSSet setWithObjects:a,b,nil] withEvent:nil];
        checkClicks(0,0);
    }
    [hud reset];                             // the probe has no UIApplication to send a stick home
    // A mouse is the game's in the sticks' areas
    assert([hud hitTest:CGPointMake(300,330) withEvent:(id)sample(5000,0)] == left && ![hud hitTest:CGPointMake(300,330) withEvent:(id)sample(5000,UIEventButtonMaskSecondary)]);
}

static int pointer;                         // whether the game shows one
int daisy_deck_pointer(UIWindow *to, CGPoint *at) { return pointer; }
// Floating sticks, forgiving buttons, the mode that shows only what is pressed, and the layout editor. 951 x 669.
// Fades and moves over a game (ios/Ease.h): in steps, without an animation of iOS, and whatever sets the view meanwhile wins
static void checkEases(void) {
    UIView *a = [[UIView alloc] initWithFrame:CGRectMake(0,0,40,40)], *b = [[UIView alloc] initWithFrame:CGRectMake(0,0,40,40)];
    __block int ended = 0;
    daisy_ease(@[a,b],.3,0,^{ a.alpha = 0; b.alpha = .5; },^{ ended++; });
    daisy_ease(@[a],.1,0,^{ a.transform = CGAffineTransformMakeScale(.5,.5); },nil);           // does not stop the fade
    double least = 1; int steps = 0;
    for (double t=CACurrentMediaTime(), was=a.alpha; CACurrentMediaTime()-t < .25;) {
        settle(.005); assert(!a.layer.animationKeys.count && !b.layer.animationKeys.count && a.alpha <= was);
        steps += a.alpha < was; was = a.alpha; least = MIN(least,b.alpha);
    }
    assert(steps > 4 && a.alpha > 0 && least > .5 && a.transform.a == .5);
    settle(.3); assert(a.alpha == 0 && b.alpha == .5 && ended == 1);
    // the same again, while on the way, does not begin anew; something else wins at once, also before the next step
    double t = CACurrentMediaTime();
    while (CACurrentMediaTime()-t < .5) { daisy_ease(@[a],.3,0,^{ a.alpha = 1; },nil); settle(.01); }
    assert(a.alpha == 1);
    daisy_ease(@[a],.3,0,^{ a.alpha = 0; },nil); a.alpha = 1; settle(.5); assert(a.alpha == 1);
    daisy_ease(@[a],.3,0,^{ a.alpha = 0; },nil); settle(.1); daisy_ease(@[a],.1,0,^{ a.alpha = 1; },nil); settle(.4); assert(a.alpha == 1);
    daisy_ease(@[a],.2,.2,^{ a.alpha = 0; },^{ ended++; }); settle(.1); assert(a.alpha == 1); settle(.6); assert(a.alpha == 0 && ended == 2);
    daisy_ease(@[a],.2,0,^{},^{ ended++; }); assert(ended == 3);                                 // nothing to do
    puts("fades ok");
}
static void checkPad(DaisyTouchPad *hud) {
    NSArray<DaisyKey *> *keys = [[hud valueForKey:@"_controls"] subviews];
    DaisyKey *left = keys[Left], *right = keys[Right], *a = keys[AKey], *b = keys[BKey], *x = keys[XKey];
    UISegmentedControl *mode = [hud valueForKey:@"_mode"];
    UISwitch *floating = [hud valueForKey:@"_float"];
    SamplePoint *touch = [SamplePoint new];
    [hud reset];                         // RT was still held
    settle(.05); [hud layoutIfNeeded]; [hud wake];            // the first read posts "ready", which lays it out again
    // A thumb lands well away from the stick. Nothing moves until it does, and the stick is under it
    CGPoint land = CGPointMake(300,330), home = left.home;
    assert(near(left.center,home) && [hud hitTest:land withEvent:nil] == left);
    begin(hud,left,touch,200,land);
    assert(near(left.center,land) && !readPad().lx && !readPad().ly);
    assert(![hud hitTest:CGPointMake(180,220) withEvent:nil]);          // a second finger there is the game's
    CGFloat r = left.bounds.size.width/2-5;
    move(hud,left,touch,CGPointMake(land.x+r*.7,land.y));
    assert(readPad().lx == 32767 && !readPad().ly && near(left.center,land));
    move(hud,left,touch,CGPointMake(land.x+r*4,land.y));                // it drifts: the stick follows
    assert(readPad().lx == 32767 && left.center.x > land.x+r*2.5);
    move(hud,left,touch,CGPointMake(land.x+r*2,land.y));                // and turns at once
    assert(readPad().lx < -20000);
    end(hud,left,touch);
    assert(!readPad().lx); settle(.4); assert(near(left.center,home));
    // Double-tap anywhere for L3, but not two taps far apart
    begin(hud,left,touch,210,land); end(hud,left,touch);
    begin(hud,left,touch,210.2,CGPointMake(land.x+20,land.y)); assert(readPad().b == 64); end(hud,left,touch);
    begin(hud,left,touch,220,land); end(hud,left,touch);
    begin(hud,left,touch,220.2,CGPointMake(land.x-200,land.y)); assert(!readPad().b); end(hud,left,touch);
    // The other side is the right stick's, both work at once, and the top and the middle stay with the game
    assert([hud hitTest:CGPointMake(600,330) withEvent:nil] == right && ![hud hitTest:CGPointMake(475,500) withEvent:nil] && ![hud hitTest:CGPointMake(300,20) withEvent:nil]);
    SamplePoint *other = [SamplePoint new];
    begin(hud,left,touch,230,land); begin(hud,right,other,230,CGPointMake(600,330));
    move(hud,left,touch,CGPointMake(land.x,land.y-60)); move(hud,right,other,CGPointMake(540,330));
    assert(readPad().ly == 32767 && readPad().rx == -32767);
    end(hud,left,touch); end(hud,right,other);
    // Off: only the drawn sticks
    [floating setOn:NO]; [hud changed];
    assert(![hud hitTest:land withEvent:nil] && [hud hitTest:home withEvent:nil] == left);
    begin(hud,left,touch,240,CGPointMake(home.x+40,home.y));
    assert(near(left.center,home) && readPad().lx > 20000);
    end(hud,left,touch);
    [floating setOn:YES]; [hud changed];
    // A near miss counts for the nearest button, and a thumb rolls from A to B and back
    assert([hud hitTest:CGPointMake(a.center.x,a.center.y+a.bounds.size.height/2+9) withEvent:nil] == a);
    begin(hud,a,touch,250,a.center); assert(readPad().b == 4096);
    move(hud,a,touch,b.center); assert(readPad().b == 8192 && !a.down && b.down);
    move(hud,a,touch,a.center); assert(readPad().b == 4096 && a.down && !b.down);
    move(hud,a,touch,x.center); assert(readPad().b == 16384);
    end(hud,a,touch); assert(!readPad().b && !a.down && !x.down);
    // Faded: a floating stick still answers and brings the pad back
    [hud sleepPad];
    UIView *group = [hud valueForKey:@"_controls"];
    assert([hud hitTest:land withEvent:nil] == left); settle(.5); assert(group.alpha == 0 && [hud hitTest:land withEvent:nil] == left);
    begin(hud,left,touch,260,land); assert(group.alpha > 0); end(hud,left,touch);
    // A faded button answers a thumb that lands on it, unless the game shows its pointer: then a menu may be there
    [hud sleepPad];
    pointer = 1; assert([hud hitTest:a.center withEvent:nil] == right);
    pointer = 0; assert([hud hitTest:a.center withEvent:nil] == a && [hud hitTest:keys[Cross].center withEvent:nil] == keys[Cross]);
    begin(hud,a,touch,262,a.center); assert(readPad().b == 4096 && group.alpha > 0); end(hud,a,touch);
    // No hole between A, B, X and Y, where the stick would lie above A
    for (int dx=-3; dx<=3; dx++) for (int dy=-3; dy<=3; dy++) {
        CGPoint in = CGPointMake(a.center.x+dx*6,b.center.y+dy*6);
        assert(((DaisyKey *)[hud hitTest:in withEvent:nil]).part >= AKey && ((DaisyKey *)[hud hitTest:in withEvent:nil]).part <= YKey);
    }
    // A stick that was just let go, or that rests there, does not take a button's finger
    right.center = CGPointMake(a.center.x-4,a.center.y-10);
    assert(!right.held && [hud hitTest:a.center withEvent:nil] == a && [hud hitTest:CGPointMake(a.center.x,a.center.y+a.bounds.size.height/2+9) withEvent:nil] == a);
    CGPoint rest = right.home; right.home = right.center;
    assert([hud hitTest:a.center withEvent:nil] == a);
    right.home = right.center = rest;
    // A stick in use floats onto the buttons and the D-pad: they stay above it and take the other finger
    for (int side=0; side<2; side++) {
        DaisyKey *stick = side ? right : left, *under = side ? x : keys[Cross];
        CGPoint by = CGPointMake(under.center.x+(side ? -1 : 1)*(under.bounds.size.width/2+20),under.center.y);
        if (side) by.y -= 20;
        assert([hud hitTest:by withEvent:nil] == stick);
        begin(hud,stick,touch,265,by);
        assert(CGRectIntersectsRect(stick.frame,under.frame) && [hud hitTest:under.center withEvent:nil] == under);
        assert([hud hitTest:CGPointMake(by.x+(side ? -6 : 6),by.y) withEvent:nil] == stick);
        assert([group.subviews indexOfObject:under] > [group.subviews indexOfObject:stick]);
        end(hud,stick,touch);
    }
    // Opacity goes low, and a pressed button still stands out
    UISlider *opacity = [hud valueForKey:@"_opacity"];
    CGFloat before = opacity.value;
    opacity.value = 0; [hud changed];
    assert(opacity.value < .06 && opacity.value > .04 && fabs(b.alpha-opacity.value) < .01);
    UIView *gear = [hud valueForKey:@"_gear"];
    assert(gear.alpha > .15 && gear.alpha < .25);
    begin(hud,a,touch,268,a.center); assert(a.alpha > .4 && b.alpha < .1); end(hud,a,touch);
    settle(.6); assert(a.alpha < .1);
    opacity.value = before; [hud changed];
    // Minimal: the D-pad and A, B, X and Y stay, the rest shows while it is pressed
    mode.selectedSegmentIndex = Touched; [hud changed];
    DaisyKey *rt = keys[RT];
    for (DaisyKey *key in keys) {
        BOOL stays = key.part >= Cross && key.part <= YKey;
        assert((key.alpha > 0) == stays && [hud hitTest:key.center withEvent:nil] == key);
    }
    begin(hud,rt,touch,270,rt.center); assert(rt.alpha > 0 && keys[LT].alpha == 0);
    begin(hud,left,other,270,land); assert(left.alpha > 0 && rt.alpha > 0);
    end(hud,left,other); end(hud,rt,touch); settle(.6); assert(rt.alpha == 0 && left.alpha == 0 && a.alpha > 0);
    [hud sleepPad]; assert(a.alpha > 0 && [hud hitTest:a.center withEvent:nil] == a);
    [hud preview:.2]; assert(rt.alpha > 0); settle(.9); assert(rt.alpha == 0 && b.alpha > 0);
    mode.selectedSegmentIndex = Hidden; [hud changed];
    assert(daisy_touch_poll((xpad){0}, NULL, NULL) == (TARGET_OS_MACCATALYST ? 1167 : 0));      // off during a game: gone on a Mac
    assert(![hud hitTest:a.center withEvent:nil] && ![hud hitTest:land withEvent:nil]);
    mode.selectedSegmentIndex = Fades; [hud changed]; [hud wake];
    assert(!daisy_touch_poll((xpad){0}, NULL, NULL));
    // The editor: the game is covered, a piece moves as one, stays on the screen, and Cancel forgets
    CGPoint was[Count];
    for (int i=0; i<Count; i++) was[i] = keys[i].center;
    [hud layoutIfNeeded]; [hud startEditing];
    assert(daisy_covered() && [hud hitTest:a.center withEvent:nil] == hud && [hud hitTest:CGPointMake(475,500) withEvent:nil] == hud);
    [hud grab:a.center]; [hud drag:CGPointMake(a.center.x-100,a.center.y-60)];
    for (int i=0; i<Count; i++) {
        BOOL face = i >= AKey && i <= YKey;
        assert(near(keys[i].center,CGPointMake(was[i].x-(face ? 100 : 0),was[i].y-(face ? 60 : 0))));
    }
    [hud drag:CGPointMake(5000,5000)];
    for (int i=AKey; i<=YKey; i++) assert(CGRectContainsRect(hud.bounds,keys[i].frame));
    // Its buttons take taps, though the controls are drawn above it
    for (UIControl *part in @[[hud valueForKey:@"_editorSize"],[hud valueForKey:@"_editorHide"]]) {
        [[hud valueForKey:@"_editor"] layoutIfNeeded];
        assert([[hud hitTest:[part convertPoint:CGPointMake(CGRectGetMidX(part.bounds),CGRectGetMidY(part.bounds)) toView:hud] withEvent:nil] isDescendantOfView:part]);
    }
    // The panel leaves a control that was dropped behind it, which could not be picked up again
    UIView *panel = [hud valueForKey:@"_editor"];
    [hud grab:left.center]; [hud drag:panel.center]; [hud dropped];
    assert(!CGRectIntersectsRect(panel.frame,left.frame) && CGRectContainsRect(hud.bounds,panel.frame));
    press(hud,@"Cancel");
    assert(!daisy_covered());
    for (int i=0; i<Count; i++) assert(near(keys[i].center,was[i]));
    // Done keeps it: a moved and larger stick, a hidden button, in a new pad too
    [hud layoutIfNeeded]; [hud startEditing];
    [hud grab:left.center]; [hud drag:CGPointMake(400,400)];
    UISlider *size = [hud valueForKey:@"_editorSize"];
    CGFloat width = left.bounds.size.width;
    size.value = 1.5; [hud resized];
    [hud grab:keys[Back].center]; press(hud,@"Remove");
    assert(keys[Back].hidden && ![[hud valueForKey:@"_editor"] isHidden]);    // gone here too; the list brings it back
    press(hud,@"Done");
    DaisyTouchPad *again = [[DaisyTouchPad alloc] initWithFrame:hud.bounds];
    [again activate]; [again layoutIfNeeded];
    for (DaisyTouchPad *pad in @[hud,again]) {
        NSArray<DaisyKey *> *k = [[pad valueForKey:@"_controls"] subviews];
        assert(near(k[Left].center,CGPointMake(400,400)) && fabs(k[Left].bounds.size.width-width*1.5) < 1);
        assert(k[Back].hidden && [pad hitTest:was[Back] withEvent:nil] != k[Back]);
    }
    // A narrow screen has a layout of its own
    again.frame = CGRectMake(0,0,390,844); [again layoutIfNeeded];
    assert(![[[again valueForKey:@"_controls"] subviews][Back] isHidden]);
    [hud startEditing]; press(hud,@"Reset"); press(hud,@"Done");
    for (int i=0; i<Count; i++) assert(near(keys[i].center,was[i]) && !keys[i].hidden);
    assert(!daisy_controls().global.layout);
}

// Profiles in play. One that comes with Transplant is not changed: the game gets a copy. Another one takes effect at once and
// lets go of what was held, and a trackpad with keys needs no game that reads a controller. 951 x 669.
extern DaisyControls *daisy_controls_kept;
static void checkProfiles(void) {
    DaisyControls *all = daisy_controls();
    NSString *game = daisy_controls_playing().ident;
    DaisyTouchPad *pad = [[DaisyTouchPad alloc] initWithFrame:CGRectMake(0,0,951,669)];
    DaisyDeck *deck = [pad valueForKey:@"_deck"];
    UIView *group = [pad valueForKey:@"_controls"], *gear = [pad valueForKey:@"_gear"];
    UISlider *opacity = [pad valueForKey:@"_opacity"];
    NSArray<DaisyKey *> *keys = group.subviews;
    [pad appear]; [pad layoutIfNeeded];
    assert(group.hidden && deck.empty && [pad.subviews indexOfObject:deck] > [pad.subviews indexOfObject:group] && [pad.subviews indexOfObject:deck] < [pad.subviews indexOfObject:gear]);
    // The pad was not there and the game reads nothing: the deck is, after one choice
    [all choose:@"preset.wasd" for:game title:@"Probe"]; [pad layoutIfNeeded];
    assert(!deck.empty && !deck.hidden && deck.alpha == 1 && group.hidden && [pad hitTest:gear.center withEvent:nil] == gear);
    [pad activate]; [pad layoutIfNeeded];
    assert(group.hidden && ![[pad hitTest:keys[AKey].home withEvent:nil] isKindOfClass:DaisyKey.class] && ![pad hitTest:CGPointMake(300,300) withEvent:nil]);
    // An option changed on it goes into a copy, and only the first change makes one
    NSUInteger before = all.made.count;
    opacity.value = .5; [pad changed]; opacity.value = .4; [pad changed];
    DaisyProfile *own = daisy_controls_playing().used;
    assert(all.made.count == before+1 && !own.fixed && fabs(own.opacity-.4) < .01 && [own.deck isEqual:deck.layout] && fabs([all profile:@"preset.wasd"].opacity-.84) < .01);
    // Back to the gamepad while something is held
    SamplePoint *touch = [SamplePoint new];
    [all choose:DaisyGlobal for:game title:@"Probe"]; [pad layoutIfNeeded];
    assert(!group.hidden && deck.empty && [pad hitTest:keys[AKey].center withEvent:nil] == keys[AKey]);
    begin(pad,keys[AKey],touch,900,keys[AKey].center); assert(readPad().b == 4096);
    [all choose:own.ident for:game title:@"Probe"]; [pad layoutIfNeeded];
    assert(letGo() && !keys[AKey].down && group.hidden && !deck.empty);
    // Cancel brings a changed deck back, Done keeps it, and Reset has the one the profile began with
    NSDictionary *was = deck.layout;
    [pad startEditing]; assert(deck.editing); deck.layout = nil; press(pad,@"Cancel");
    assert([deck.layout isEqual:was] && !deck.editing);
    [pad startEditing]; deck.layout = [DaisyDeck preset:@"mouse"]; NSDictionary *mouse = deck.layout; press(pad,@"Done");
    assert([daisy_controls_playing().used.deck isEqual:mouse]);
    [pad startEditing]; press(pad,@"Reset"); press(pad,@"Done");
    assert([daisy_controls_playing().used.deck isEqual:was]);
    // Edited for this game alone: a copy at Done, and none for Cancel or if nothing changed
    NSUInteger count = all.made.count;
    for (int how=0; how<3; how++) {
        [pad setValue:@YES forKey:@"_alone"]; [pad startEditing];
        if (how != 1) deck.layout = mouse;
        press(pad,how ? @"Done" : @"Cancel");
        assert(all.made.count == count+(how == 2) && [[pad valueForKey:@"_alone"] boolValue] == NO);
    }
    assert(![daisy_controls_playing().used.ident isEqual:own.ident] && [[all profile:own.ident].deck isEqual:was]);
    [all choose:own.ident for:game title:@"Probe"];
    // Off hides it, Auto fades it but it still works, and it survives a new pad
    UISegmentedControl *mode = [pad valueForKey:@"_mode"];
    mode.selectedSegmentIndex = Hidden; [pad changed]; assert(deck.hidden);
    mode.selectedSegmentIndex = Fades; [pad changed]; settle(.1); [pad sleepPad]; settle(.5); assert(!deck.hidden && deck.alpha > .01 && deck.alpha < .05);
    [pad wake]; assert(deck.alpha == 1);
    DaisyTouchPad *again = [[DaisyTouchPad alloc] initWithFrame:pad.bounds];
    assert([[[again valueForKey:@"_deck"] layout] isEqual:was] && [[again valueForKey:@"_mode"] selectedSegmentIndex] == Fades);
    // Deleted: the game follows Global again
    [all remove:own.ident]; [pad layoutIfNeeded];
    assert([daisy_controls_playing().used.ident isEqual:DaisyGlobal] && !group.hidden && deck.empty);
    // The pages have something in every row
    for (DaisyPadTable *page in @[daisy_controls_picker(daisy_controls_playing()),daisy_controls_list()]) {
        page.view.frame = CGRectMake(0,0,390,800);
        [page viewWillAppear:NO];
        assert(page.tableView.numberOfSections >= 3);
        for (NSInteger s=0; s<page.tableView.numberOfSections; s++) for (NSInteger r=0; r<[page.tableView numberOfRowsInSection:s]; r++)
            assert([page tableView:page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:s]]);
    }
    [pad reset];
}

@interface DeckPicker : UIViewController           // ios/TouchDeck.m
@property(nonatomic, weak) DaisyDeck *deck;
- (void)key:(UIButton *)key;
@end
// Nothing of the gamepad, of the deck and of the buttons at the top lies on something else.
static void checkApart(DaisyTouchPad *pad, BOOL arranged) {      // arranged: on a screen of this size. On another one a corner may touch
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    for (DaisyKey *k in [[pad valueForKey:@"_controls"] subviews]) if (!k.hidden && !k.superview.hidden) [all addObject:k];
    [all addObjectsFromArray:[[pad valueForKey:@"_deck"] valueForKey:@"_items"]];
    for (NSString *name in @[@"_gear",@"_type",@"_quick"]) if (![[pad valueForKey:name] isHidden]) [all addObject:[pad valueForKey:name]];
    for (UIView *a in all) {
        assert(CGRectContainsRect(pad.bounds,a.frame));
        for (UIView *b in all) if (a != b && CGRectIntersectsRect(CGRectInset(a.frame,1.5,1.5),b.frame)) {
            if ([a isKindOfClass:DaisyKey.class] && [b isKindOfClass:DaisyKey.class] && hypot(a.center.x-b.center.x,a.center.y-b.center.y) >= (a.frame.size.height+b.frame.size.height)/2-2) continue;     // round
            CGRect both = CGRectIntersection(a.frame,b.frame);
            if (!arranged && both.size.width*both.size.height <= MIN(a.frame.size.width*a.frame.size.height,b.frame.size.width*b.frame.size.height)*.45) continue;
            printf("%s\n",[NSString stringWithFormat:@"%@ on %@ at %@",a.accessibilityLabel,b.accessibilityLabel,NSStringFromCGSize(pad.bounds.size)].UTF8String); assert(0); }
    }
}
static const CGSize screens[] = {{734,372},{390,740},{951,669},{1194,790},{834,1150}};
static void turn(DaisyTouchPad *pad, CGSize to) { pad.frame = (CGRect){CGPointZero,to}; [pad setNeedsLayout]; [pad layoutIfNeeded]; }
// The button that changes between two profiles, and profiles with both a gamepad and keys.
static void checkMixed(void) {
    DaisyControls *all = daisy_controls();
    NSString *game = daisy_controls_playing().ident;
    [all choose:DaisyGlobal for:game title:@"Probe"];
    DaisyTouchPad *pad = [[DaisyTouchPad alloc] initWithFrame:CGRectMake(0,0,734,372)];
    [pad appear]; [pad activate]; [pad layoutIfNeeded];
    DaisyDeck *deck = [pad valueForKey:@"_deck"];
    UIView *group = [pad valueForKey:@"_controls"];
    UIButton *quick = [pad valueForKey:@"_quick"];
    NSArray<DaisyKey *> *keys = group.subviews;
    SamplePoint *touch = [SamplePoint new];
    // There and back with the same button in the same place, and nothing stays held
    [pad pair:@"preset.wasd"]; [pad layoutIfNeeded];
    assert(!quick.hidden && deck.empty && quick.menu.children.count == 2);
    CGPoint at = quick.center;
    begin(pad,keys[AKey],touch,1900,keys[AKey].center); assert(readPad().b == 4096);
    [pad swap];
    assert(letGo() && group.hidden && !deck.empty && CGPointEqualToPoint(quick.center,at) && [pad hitTest:at withEvent:nil] == quick);
    assert([daisy_controls_playing().used.ident isEqual:@"preset.wasd"]);
    checkApart(pad,YES);
    [pad swap];
    assert(!group.hidden && deck.empty && CGPointEqualToPoint(quick.center,at) && [daisy_controls_playing().used.ident isEqual:DaisyGlobal]);
    [pad pair:nil]; [pad layoutIfNeeded]; assert(quick.hidden && [pad hitTest:at withEvent:nil] != quick);
    [pad pair:@"preset.both"]; [pad layoutIfNeeded]; assert(!quick.hidden);
    [pad swap];
    // The set with both fits every screen
    for (size_t n=0; n<sizeof screens/sizeof *screens; n++) { turn(pad,screens[n]); assert(!group.hidden && !deck.empty); checkApart(pad,YES); }
    // A key and a button at once: each finger gets what it is on
    turn(pad,screens[0]);
    UIView *t = nil; for (UIView *v in [deck valueForKey:@"_items"]) if ([v.accessibilityLabel hasPrefix:@"T"] && ![v.accessibilityLabel hasPrefix:@"Tab"]) t = v;
    assert(t && [[pad hitTest:t.center withEvent:nil] isDescendantOfView:deck] && [pad hitTest:keys[YKey].center withEvent:nil] == keys[YKey]);
    // Gamepad pieces into a set of keys: only those, beside what is there, also when the screen is turned
    [all choose:@"preset.wasd" for:game title:@"Probe"]; [pad layoutIfNeeded];
    [pad startEditing]; [pad flipPiece:Faces]; [pad flipPiece:Left]; checkApart(pad,YES); press(pad,@"Done");
    DaisyProfile *made = daisy_controls_playing().used;
    assert(!made.fixed && made.pad && [made.name hasPrefix:@"My Trackpad and WASD"]);
    int seen = 0; for (DaisyKey *k in keys) seen += !k.hidden;
    assert(seen == 5 && !group.hidden && !deck.empty);
    for (size_t n=0; n<sizeof screens/sizeof *screens; n++) { turn(pad,screens[n]); checkApart(pad,YES); }
    // Turned while it is edited, then taken off there: gone both ways
    turn(pad,screens[0]); [pad startEditing]; turn(pad,screens[1]); checkApart(pad,YES);
    [pad flipPiece:Left]; press(pad,@"Done");
    turn(pad,screens[0]); assert(keys[Left].hidden && !keys[AKey].hidden); checkApart(pad,YES);
    // The last one off leaves the keys alone, and Cancel would have brought it back
    [pad startEditing]; [pad flipPiece:Faces]; press(pad,@"Cancel"); assert(!group.hidden && !keys[AKey].hidden);
    [pad startEditing]; [pad flipPiece:Faces]; press(pad,@"Done"); assert(group.hidden && !deck.empty && !daisy_controls_playing().used.pad);
    // Keys into a gamepad, one after the other
    [all choose:DaisyGlobal for:game title:@"Probe"]; [pad layoutIfNeeded];
    [pad setValue:@YES forKey:@"_alone"]; [pad startEditing];
    DeckPicker *list = [DeckPicker new]; list.deck = deck; list.view.frame = CGRectMake(0,0,734,372); [list.view layoutIfNeeded];
    for (int k=30; k<36; k++) [list key:((NSArray *)[list valueForKey:@"_keys"])[k]];
    checkApart(pad,YES); press(pad,@"Done");
    for (size_t n=0; n<sizeof screens/sizeof *screens; n++) { turn(pad,screens[n]); checkApart(pad,n < 2); }
    // The page that says which one is a tap away
    __block NSString *chosen = @"";
    DaisyPadTable *page = (DaisyPadTable *)daisy_controls_switch([pad everyProfile],nil,^(NSString *ident) { chosen = ident; });
    page.view.frame = CGRectMake(0,0,390,800); [page viewWillAppear:NO];
    [page tableView:page.tableView didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]]; assert(chosen.length);
    [page tableView:page.tableView didSelectRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]]; assert(!chosen);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:quickKey];
    for (DaisyProfile *p in all.made) [all remove:p.ident];
    [all choose:DaisyGlobal for:game title:@"Probe"];
    [pad reset];
}

extern const char *built_options;
// The launch options in the sheet over the launcher: kept as typed, given to the program one by one, and put back.
static void launchOptions(void) {
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    [prefs removeObjectForKey:daisyOptionsKey];
    DaisyTouchPad *pad = [[DaisyTouchPad alloc] initWithFrame:CGRectMake(0,0,951,669)];
    pad.hidden = YES;
    NSUInteger without = [pad settings].groups.count;             // no program: nothing to set
    built_options = "-noip,,+name,two words";
    DaisySettings *list = [pad settings];
    assert(list.groups.count == without+1 && [list.groups[0][0] isEqual:@"Launch Options"]);
    list.view.frame = CGRectMake(0,0,480,1100);
    [list.view layoutIfNeeded];
    UITextField *field = [pad valueForKey:@"_options"];
    CGRect at = [field convertRect:field.bounds toView:list.tableView];
    assert(at.size.height >= 44 && at.size.width > 300 && CGRectGetMaxX(at) < 480);
    assert([field.text isEqual:@"-noip +name \"two words\""] && !list.reset.userInteractionEnabled);
    field.text = @"  -novid  +map \"a, b\"  \"\" C:\\x\\y -q\"1 2\"3 ";
    [pad optionsChanged];
    assert(list.reset.userInteractionEnabled && [daisy_own_options() isEqual:field.text]);
    char *av[8];
    const char *want[] = {"-novid", "+map", "a, b", "C:\\x\\y", "-q1 23"};
    assert(daisy_start_options(av, 8) == 5);
    for (int i=0; i<5; i++) assert(!strcmp(av[i], want[i]));
    assert(daisy_start_options(av, 2) == 2);
    list.restore();
    assert(!daisy_own_options() && [field.text isEqual:@"-noip +name \"two words\""] && !list.reset.userInteractionEnabled);
    assert(daisy_start_options(av, 8) == 3 && !strcmp(av[2], "two words"));
    field.text = @"";                                             // none at all is a choice too
    [pad optionsChanged];
    assert(daisy_own_options() && daisy_start_options(av, 8) == 0);
    field.text = @"-noip  +name \"two words\"";                   // the same as the build: a later build's are used
    [pad optionsChanged];
    assert(!daisy_own_options());
    field.text = [@"" stringByPaddingToLength:daisyOptionsLongest-1 withString:@"a" startingAtIndex:0];
    assert([pad textField:field shouldChangeCharactersInRange:NSMakeRange(0,0) replacementString:@"b"]);
    assert(![pad textField:field shouldChangeCharactersInRange:NSMakeRange(0,0) replacementString:@"bc"]);
    pad.hidden = NO;
    assert([pad settings].groups.count == without && ![[pad settings].groups[0][0] isEqual:@"Launch Options"]);
    built_options = NULL;
}

int main(void) {
    @autoreleasepool { checkLines(); }
    @autoreleasepool {
        launchOptions();
        daisy_controls_kept = nil;
        for (NSString *key in NSUserDefaults.standardUserDefaults.dictionaryRepresentation)      // what an earlier run left
            if ([key hasPrefix:@"DaisyPad"] || [key hasPrefix:@"DaisyControl"] || [key hasPrefix:@"DaisyRest"] || [key hasPrefix:@"DaisyPerf"] || [key hasPrefix:@"DaisyMetal"] || [key hasPrefix:@"DaisyFrame"])
                [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:quickKey];
#if TARGET_OS_MACCATALYST
        DaisyTouchPad *first = [[DaisyTouchPad alloc] initWithFrame:CGRectMake(0,0,951,669)];
        assert([[first valueForKey:@"_mode"] selectedSegmentIndex] == Hidden);                // hidden on a Mac until the player wants them
        __block int asks = 0;
        id heard = [NSNotificationCenter.defaultCenter addObserverForName:@"DaisyTouchReady" object:nil queue:nil usingBlock:^(NSNotification *n) { asks++; }];
        xpad none = {.lx = 7}; uint32_t count = 7;
        for (int i = 0; i < 3; i++) assert(daisy_touch_poll((xpad){0}, &count, &none) == 1167 && none.lx == 7 && count == 7);     // no gamepad then
        assert(daisy_touch_poll((xpad){0}, NULL, NULL) == 1167);
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(asks == 1);                                                                   // but the settings offer one
        [NSNotificationCenter.defaultCenter removeObserver:heard];
        __block int told = 0;            // a game that found no gamepad looks again when Windows says that one came
        heard = [NSNotificationCenter.defaultCenter addObserverForName:@"DaisyPlayerOne" object:nil queue:nil usingBlock:^(NSNotification *n) { told++; }];
        UISegmentedControl *when = [first valueForKey:@"_mode"];
        when.selectedSegmentIndex = Fades; [first changed]; [first changed]; assert(told == 1 && !daisy_touch_poll((xpad){0}, NULL, NULL));
        when.selectedSegmentIndex = Hidden; [first changed]; assert(told == 2 && daisy_touch_poll((xpad){0}, NULL, NULL) == 1167);
        [NSNotificationCenter.defaultCenter removeObserver:heard];
        [NSUserDefaults.standardUserDefaults setObject:@{@"global": @{@"mode": @(Fades), @"base": @"preset.gamepad"}} forKey:@"DaisyControlProfiles"];     // the player wants them
        daisy_controls_kept = nil;
#endif
        DaisyTouchPad *hud = [[DaisyTouchPad alloc] initWithFrame:CGRectMake(0,0,951,669)];
        [hud appear];                        // a game that reads no controller: the settings button alone
        [hud layoutIfNeeded];
        assert(!hud.hidden && [hud settings].groups.count == 5);
        UIView *gear = [hud valueForKey:@"_gear"];
        UIView *type = [hud valueForKey:@"_type"];
        UIView *quick = [hud valueForKey:@"_quick"];
        for (UIView *key in hud.subviews.firstObject.subviews) if (!CGRectContainsPoint(type.frame, key.center) && (quick.hidden || !CGRectContainsPoint(quick.frame, key.center))) assert(![hud hitTest:key.center withEvent:nil]);
        assert([hud hitTest:gear.center withEvent:nil] == gear && [hud hitTest:type.center withEvent:nil] == type);
        [hud activate];
        [hud layoutIfNeeded];
        UISegmentedControl *mode = [hud valueForKey:@"_mode"];
        assert(mode.selectedSegmentIndex == Fades);
        CGPoint gap = CGPointMake(470,330);
        assert(![hud hitTest:gap withEvent:nil]);
        UIView *group = [hud valueForKey:@"_controls"];
        assert(group.subviews.count == Count);
        SamplePoint *touch = [SamplePoint new];
        touch.timestamp = 10;
        for (DaisyKey *key in group.subviews) {
            assert([hud hitTest:key.center withEvent:nil] == key);
            CGPoint home = key.center;                      // points are the pad's, which every control tracks in
            CGFloat y = CGRectGetMidY(key.bounds);
            touch.point = home;
            UIControl *control = key;
            assert([control beginTrackingWithTouch:(id)touch withEvent:nil]);
            if (key.part <= Cross) { touch.point = CGPointMake(home.x, home.y-y+10); assert([control continueTrackingWithTouch:(id)touch withEvent:nil]); }
            dispatchInput(hud, control, UIControlEventValueChanged);
            xpad p = readPad();
            if (key.part <= Right) {                     // the thumb follows, and nothing around it cuts it off
                assert(key.thumb.image && key.thumb.center.y < y);
                assert(!key.clipsToBounds && !group.clipsToBounds && !hud.clipsToBounds);
                CGRect thumb = [hud convertRect:key.thumb.frame fromView:key];
                assert(CGRectContainsRect(hud.bounds, thumb));
            }
            switch (key.part) {
                case Left: assert(p.ly == 32767); break;
                case Right: assert(p.ry == 32767); break;
                case Cross: assert(p.b == 1); break;
                case LT: assert(p.lt == 255); break;
                case RT: assert(p.rt == 255); break;
                default: assert(p.b && p.b == masks[key.part]); break;
            }
            [control endTrackingWithTouch:(id)touch withEvent:nil];
            dispatchInput(hud, control, UIControlEventValueChanged);
            xpad neutral = readPad(), zero = {0};
            assert(!memcmp(&neutral,&zero,sizeof zero));
        }
        UIControl *a = group.subviews[AKey], *rt = group.subviews[RT];
        [a beginTrackingWithTouch:(id)touch withEvent:nil];
        dispatchInput(hud, a, UIControlEventValueChanged);
        [rt beginTrackingWithTouch:(id)touch withEvent:nil];
        dispatchInput(hud, rt, UIControlEventValueChanged);
        xpad both = readPad();
        assert(both.b == 0x1000 && both.rt == 255);
        [a cancelTrackingWithEvent:nil];
        dispatchInput(hud, a, UIControlEventTouchCancel);
        assert(readPad().b == 0 && readPad().rt == 255);
        checkEases(); checkPad(hud);
        checkTwoFingers(hud);
        checkProfiles();
        checkMixed();
        [hud menu];                          // nothing to present it from here: the pad stays usable
        [hud reset];
        assert(!touch_bits(readPad()) && hud.userInteractionEnabled);
        for (NSValue *size in @[[NSValue valueWithCGSize:CGSizeMake(678,466)],
                                [NSValue valueWithCGSize:CGSizeMake(390,844)]]) {
            hud.frame = (CGRect){CGPointZero,size.CGSizeValue};
            [hud layoutIfNeeded];
            for (DaisyKey *key in group.subviews) {
                assert(CGRectContainsRect(hud.bounds, key.frame));
                assert([hud hitTest:key.center withEvent:nil] == key);
                assert(!CGRectIntersectsRect(key.frame, type.frame) && !CGRectIntersectsRect(key.frame, gear.frame));
            }
            assert(CGRectContainsRect(hud.bounds, type.frame) && [hud hitTest:type.center withEvent:nil] == type);
            assert(!CGRectIntersectsRect(type.frame, [[hud valueForKey:@"_fps"] frame]));
        }
        // The on-screen keyboard: keys, their text, and modifiers that hold for one key or until they are released
        DaisyKeyboard *keyboard = [hud valueForKey:@"_keyboard"];
        assert(keyboard.canBecomeFirstResponder && keyboard.autocorrectionType == UITextAutocorrectionTypeNo);
        [keyboard insertText:@"aB"];
        expectKeys("+41 '61 -41 +10 +42 '42 -42 -10 ", .6);
        [keyboard insertText:@"\n"]; [keyboard deleteBackward];
        expectKeys("+d -d +8 -8 ", .6);
        Method board = class_getClassMethod(UIPasteboard.class,@selector(generalPasteboard)); IMP real = method_getImplementation(board);
        method_setImplementation(board,imp_implementationWithBlock(^id(id me) { return @{@"string": @"a\r\nB"}.mutableCopy; }));
        SEL string = @selector(string);                      // a clipboard of the test's own
        class_addMethod(NSDictionary.class,string,imp_implementationWithBlock(^id(id me) { return me[@"string"]; }),"@@:");
        assert([keyboard canPerformAction:@selector(paste:) withSender:nil]);
        [keyboard paste:nil]; [keyboard paste:nil];          // Command+V as the action and as a press is one paste
        expectKeys("+41 '61 -41 +d -d +10 +42 '42 -42 -10 ", .8);
        method_setImplementation(board,real);
        [keyboard control:'A']; [keyboard control:'C'];      // Ctrl is down before the key and until after it
        expectKeys("+11 +41 -41 -11 +11 +43 -43 -11 ", .6);
        [keyboard control:'X']; [keyboard letGo];
        expectKeys("+11 +58 -58 -11 ", .3);
        @autoreleasepool {                                   // Command's keys on a hardware keyboard, and one that is not ours
            Class key = objc_allocateClassPair(UIKey.class,"TestKey",0), press = objc_allocateClassPair(UIPress.class,"TestPress",0);
            __block UIKeyboardHIDUsage code = UIKeyboardHIDUsageKeyboardC; __block UIKeyModifierFlags flags = UIKeyModifierCommand;
            class_addMethod(key,@selector(keyCode),imp_implementationWithBlock(^long(id me) { return code; }),"q@:");
            class_addMethod(key,@selector(modifierFlags),imp_implementationWithBlock(^long(id me) { return flags; }),"q@:");
            objc_registerClassPair(key); id made = [key new];
            class_addMethod(press,@selector(key),imp_implementationWithBlock(^id(id me) { return made; }),"@@:");
            objc_registerClassPair(press); NSSet *one = [NSSet setWithObject:[press new]];
            __weak DaisyTouchPad *before = installed; installed = hud;
            assert(!daisy_touch_command(one).count); expectKeys("+11 +43 -43 -11 ", .3);
            code = UIKeyboardHIDUsageKeyboardQ; assert(daisy_touch_command(one).count == 1);
            code = UIKeyboardHIDUsageKeyboardA; flags = 0; assert(daisy_touch_command(one).count == 1); expectKeys("", .1);
            installed = before;
        }
        [keyboard insertText:@"é😀"];                       // text only: no US key has them, and an emoji is two units
        expectKeys("'e9 'd83d 'de00 ", .8);
        UIView *bar = keyboard.inputAccessoryView;
        bar.frame = CGRectMake(0,0,678,50);
        [bar layoutIfNeeded];
        UIScrollView *scroll = nil;
        UIStackView *row = nil;
        for (UIView *view in bar.subviews) if ([view isKindOfClass:UIScrollView.class]) scroll = (UIScrollView *)view;
        for (UIView *view in scroll.subviews) if ([view isKindOfClass:UIStackView.class]) row = (UIStackView *)view;
        [scroll layoutIfNeeded];
        NSMutableDictionary<NSString *,UIButton *> *keys = [NSMutableDictionary dictionary];
        for (UIButton *key in row.arrangedSubviews) if (key.accessibilityLabel) keys[key.accessibilityLabel] = key;
        assert(keys.count == 22 && keys[@"Paste"] && scroll.contentSize.width > scroll.bounds.size.width && scroll.contentSize.height <= 50);
        for (NSString *name in keys) assert(keys[name].bounds.size.width >= 44 && keys[name].bounds.size.height >= 36);
        [keyboard barKey:keys[@"Escape"]]; [keyboard barKey:keys[@"Up Arrow"]]; [keyboard barKey:keys[@"F12"]];
        expectKeys("+1b -1b +26 -26 +7b -7b ", .8);
        [keyboard modifier:keys[@"Control"]];
        [keyboard insertText:@"cc"];
        expectKeys("+11 +43 -43 -11 +43 '63 -43 ", .6);
        [keyboard modifier:keys[@"Shift"]]; [keyboard modifier:keys[@"Shift"]];
        assert([keys[@"Shift"].accessibilityValue isEqual:@"Locked"]);
        [keyboard insertText:@"a1"];
        expectKeys("+10 +41 '41 -41 +31 '21 -31 ", .6);
        [keyboard insertText:@"x"];
        [keyboard letGo];                                   // closed in the middle of a key
        expectKeys("+58 '58 -58 -10 ", .4);
        assert(!keys[@"Shift"].selected);
        assert(daisy_slide(100,300,669) == 0 && daisy_slide(400,300,669) == 250 && daisy_slide(660,300,669) == 369 && daisy_slide(660,669,669) == 0);
        // An opt-in PC pause key consumes Menu and emits one timed Escape per press.
        [hud setValue:@YES forKey:@"_menuEscape"];
        UIControl *menu = group.subviews[Start];
        assert([menu beginTrackingWithTouch:(id)touch withEvent:nil]);
        dispatchInput(hud, menu, UIControlEventValueChanged);
        dispatchInput(hud, menu, UIControlEventValueChanged);
        assert(!(readPad().b & 16));
        [menu endTrackingWithTouch:(id)touch withEvent:nil];
        dispatchInput(hud, menu, UIControlEventValueChanged);
        expectKeys("+1b -1b ", .3);
        [hud setValue:@NO forKey:@"_menuEscape"];
        // A short, still tap on a stick reaches the game; a second one is L3, and a push is a push
        DaisyKey *stick = [DaisyKey new];
        settle(.4); passed_taps = 0; played = 0;             // in a menu, the game has it at once
        stick.part = Left; stick.frame = CGRectMake(0,0,120,120);
        touch.timestamp = 100; touch.point = CGPointMake(60,60);
        [stick beginTrackingWithTouch:(id)touch withEvent:nil]; touch.timestamp = 100.1; [stick endTrackingWithTouch:(id)touch withEvent:nil];
        settle(.05); assert(passed_taps == 1);
        played = CACurrentMediaTime();                       // in play, it waits to see whether a second tap comes
        for (int i=0; i<2; i++) {
            touch.timestamp = 110+i*.2; [stick beginTrackingWithTouch:(id)touch withEvent:nil];
            touch.timestamp += .05; [stick endTrackingWithTouch:(id)touch withEvent:nil];
        }
        settle(.4); assert(passed_taps == 1);
        touch.timestamp = 120; [stick beginTrackingWithTouch:(id)touch withEvent:nil];
        touch.point = CGPointMake(90,60); [stick continueTrackingWithTouch:(id)touch withEvent:nil];
        touch.timestamp = 120.1; [stick endTrackingWithTouch:(id)touch withEvent:nil];
        settle(.4); assert(passed_taps == 1);
        UILabel *fps = [hud valueForKey:@"_fps"];
        assert(fps.hidden);
        [[hud valueForKey:@"_counter"] setOn:YES]; [hud changed];
        assert(!fps.hidden && [fps.text isEqual:@"– fps"]);
        for (int i=0; i<60; i++) daisy_frame_shown();
        usleep(500000);
        [hud updateFPS];
        assert(fps.text.intValue > 20 && fps.text.intValue <= 120);
        [[hud valueForKey:@"_counter"] setOn:NO]; [hud changed];
        assert(fps.hidden);
        // The 99th percentile includes the 60 counter frames above. It can discard the two
        // longest intervals, so put three late frames before the second sample.
        UIView *details = [hud valueForKey:@"_details"];
        assert(details.hidden && CGRectContainsRect(hud.bounds, details.frame));
        [[hud valueForKey:@"_stats"] setOn:YES]; [hud changed];
        for (int i=0; i<130; i++) {
            usleep(i == 30 || i == 40 || i == 50 ? 90000 : 20000);
            double now = CACurrentMediaTime();
            daisy_gpu_ran(now-.012, now-.002);
            daisy_gpu_ran(now-.008, now-.002);           // overlaps the first: counted once
            daisy_frame_shown();
        }
        daisy_perf_stats stats;
        daisy_perf_read(&stats);
        assert(stats.fps > 10 && stats.fps < 50 && fabs(stats.fps*stats.frame-1000) < 1 && stats.gpu > 7 && stats.gpu < 13);
        assert(stats.low > 0 && stats.low < stats.fps && stats.count == DAISY_GRAPH && stats.memory && strlen(stats.limit));
        [hud updateFPS];
        assert(!details.hidden && ![hud hitTest:details.center withEvent:nil]);
        UILabel *text = details.subviews.firstObject;
        NSString *limit = [NSString stringWithFormat:@"limit: %s", stats.limit];
        assert([text.text containsString:limit] && [text sizeThatFits:CGSizeMake(400,100)].width <= text.bounds.size.width);
        extern int spin_state;
        extern int rest_state;
        UISwitch *rest = [hud valueForKey:@"_rest"];
        assert(rest);
        for (int on=0; on<2; on++) { [rest setOn:on]; [hud changed]; assert(rest_state == on); }
        UISwitch *spin = [hud valueForKey:@"_spin"];
        for (int on=0; on<2; on++) { [spin setOn:on]; [hud changed]; assert(spin_state == on); }
        UISegmentedControl *rate = [hud valueForKey:@"_rate"];
        const int rates[] = {0,30,40,60,120,DAISY_UNCAPPED};
        for (int i=5; i>=0; i--) {
            rate.selectedSegmentIndex = i;
            [hud changed];
            assert([NSUserDefaults.standardUserDefaults integerForKey:@"DaisyFrameRate"] == rates[i]);
        }
        DaisySettings *list = [hud settings];
        list.view.frame = CGRectMake(0,0,480,1400);     // no UIApplication here, so no window
        [list.view layoutIfNeeded];
        assert(list.groups.count == 5 && list.navigationItem.rightBarButtonItem.action == @selector(closeSettings));
        for (NSString *key in @[@"_mode",@"_float",@"_haptics",@"_counter",@"_stats",@"_metal",@"_first",@"_rest",@"_spin",@"_debug",@"_opacity",@"_rate"]) {
            UIView *control = [hud valueForKey:key];
            if (control == rate) {                          // a menu stands for it
                for (NSArray *g in list.groups) for (UITableViewCell *c in g[1]) if ([c.accessoryView.accessibilityLabel isEqual:@"Frame Rate"]) control = c.accessoryView;
                UIButton *menu = (UIButton *)control;
                assert([menu isKindOfClass:UIButton.class] && menu.menu.children.count == 6);
                for (int i=5; i>=0; i--) {
                    [(UIAction *)menu.menu.children[i] performWithSender:menu target:nil];
                    assert(rate.selectedSegmentIndex == i);
                    [hud changed];              // no UIApplication here to pass it on
                    assert([NSUserDefaults.standardUserDefaults integerForKey:@"DaisyFrameRate"] == rates[i]);
                }
            }
            assert([control isDescendantOfView:list.tableView] && control.accessibilityLabel.length);
            CGRect at = [control convertRect:control.bounds toView:list.tableView];
            assert(at.size.width > 40 && CGRectGetMinX(at) > 0 && CGRectGetMaxX(at) < list.tableView.bounds.size.width);
        }
        assert(!list.layout == hud.hidden);
        // Only an app of many games has a way back to them, and it is the first thing in the settings.
        assert(!list.home && !list.resume);
        __block int went = 0;
        daisy_launch_home = ^{ went++; };
        DaisySettings *many = [hud settings];
        UITableViewCell *top = [many tableView:many.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        assert(many.home && top == (hud.hidden ? many.home : many.resume) && !went);
        daisy_launch_home = nil;
        [hud sleepPad];
        assert(![hud hitTest:gap withEvent:nil]);
        assert([hud hitTest:group.subviews[AKey].center withEvent:nil] == group.subviews[AKey]);
        [hud wake];
        assert([hud hitTest:a.center withEvent:nil] == a);
        // Keyboard mode shares a key between the stick and the trigger. Only the
        // last release should lift it. Losing focus must also release mouse buttons.
        [hud setValue:@YES forKey:@"touchKeys"];
        typed_keys[0] = 0;
        [hud sendKeys:(xpad){.ly=22000}];
        [hud sendKeys:(xpad){.ly=30000, .rt=255}];
        [hud sendKeys:(xpad){.rt=255, .b=0x4000}];
        [hud reset];
        expectKeys("+57 +1 -1 -57 ", .01);
        [hud sendKeys:(xpad){.b=0x10}];
        [hud sendKeys:(xpad){.b=0x2000}];
        [hud reset];
        expectKeys("+d -d +1b -1b ", .01);
        puts("Passed UIKit routing, button, stick, combination and cancellation checks");
    }
}
