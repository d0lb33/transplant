// The deck: a trackpad, mouse buttons and single keys of a keyboard, for games that want a mouse and keyboard.
// One view takes every touch, so a thumb can slide from key to key while another moves the pointer. What is held follows
// from the fingers and the keys that stay down, all of it each time: nothing can be left behind.
#import "TouchDeck.h"
#import "PerfMonitor.h"
#import "Ease.h"
#import <GameController/GameController.h>

// The runtime's own replace these: w64/user32.m and ios/user32_uikit.m.
__attribute__((weak)) void daisy_deck_key(int vk, int down, int twice) { (void)vk; (void)down; (void)twice; }
__attribute__((weak)) void daisy_deck_move(double dx, double dy) { (void)dx; (void)dy; }
__attribute__((weak)) void daisy_deck_wheel(int notches) { (void)notches; }
__attribute__((weak)) int daisy_deck_pointer(UIWindow *to, CGPoint *at) { (void)to; (void)at; return 0; }
#ifdef DAISY_LIBRARY_HOST       // the app has the runtimes of 32-bit and 64-bit games
#import "Engine64.h"
#import "MacControls.h"
#define daisy_deck_key(vk, down, twice) (daisy_mac ? daisy_mac->key(vk, down, 0) : daisy_wide ? daisy_engine64.deck_key(vk, down, twice) : daisy_deck_key(vk, down, twice))
#define daisy_deck_move(dx, dy) (daisy_mac ? daisy_mac->move(dx, dy) : daisy_wide ? daisy_engine64.deck_move(dx, dy) : daisy_deck_move(dx, dy))
#define daisy_deck_wheel(notches) (daisy_mac ? daisy_mac->wheel(notches) : daisy_wide ? daisy_engine64.deck_wheel(notches) : daisy_deck_wheel(notches))
#define daisy_deck_pointer(to, at) (daisy_mac ? daisy_mac->pointer(to, at) : daisy_wide ? daisy_engine64.deck_pointer(to, at) : daisy_deck_pointer(to, at))
#elif defined DAISY_DECK_SINKS  // tests/ios/deck_ui.m records them
#define daisy_deck_key sink_key
#define daisy_deck_move sink_move
#define daisy_deck_wheel sink_wheel
#define daisy_deck_pointer sink_pointer
#endif

static UIColor *ink(unsigned rgb, CGFloat opacity) {
    return [UIColor colorWithRed:(rgb >> 16)/255.0 green:((rgb >> 8)&255)/255.0 blue:(rgb&255)/255.0 alpha:opacity];
}
static UIColor *accent(void) { return ink(0x69efcc, 1); }
static UIImage *symbol(NSString *name, CGFloat size) {
    return [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold]];
}
static CGRect box(CGFloat x, CGFloat y, CGFloat w, CGFloat h) { return CGRectMake(x-w/2,y-h/2,w,h); }

// ---- The keys of a US keyboard. The name is kept in a layout and never changes. 0x100 is added for the keypad's Enter.
typedef struct { const char *name, *label, *spoken; int vk; } Key;
static const Key keys[] = {
    {"Esc","Esc","Escape",0x1b}, {"F1","F1",0,0x70}, {"F2","F2",0,0x71}, {"F3","F3",0,0x72}, {"F4","F4",0,0x73}, {"F5","F5",0,0x74}, {"F6","F6",0,0x75},
    {"F7","F7",0,0x76}, {"F8","F8",0,0x77}, {"F9","F9",0,0x78}, {"F10","F10",0,0x79}, {"F11","F11",0,0x7a}, {"F12","F12",0,0x7b},
    {"`","`","Backquote",0xc0}, {"1","1",0,'1'}, {"2","2",0,'2'}, {"3","3",0,'3'}, {"4","4",0,'4'}, {"5","5",0,'5'}, {"6","6",0,'6'}, {"7","7",0,'7'},
    {"8","8",0,'8'}, {"9","9",0,'9'}, {"0","0",0,'0'}, {"-","-","Minus",0xbd}, {"=","=","Equals",0xbb}, {"Backspace","⌫","Backspace",8},
    {"Tab","Tab",0,9}, {"Q","Q",0,'Q'}, {"W","W",0,'W'}, {"E","E",0,'E'}, {"R","R",0,'R'}, {"T","T",0,'T'}, {"Y","Y",0,'Y'}, {"U","U",0,'U'}, {"I","I",0,'I'},
    {"O","O",0,'O'}, {"P","P",0,'P'}, {"[","[","Left bracket",0xdb}, {"]","]","Right bracket",0xdd}, {"\\","\\","Backslash",0xdc},
    {"Caps Lock","Caps",0,0x14}, {"A","A",0,'A'}, {"S","S",0,'S'}, {"D","D",0,'D'}, {"F","F",0,'F'}, {"G","G",0,'G'}, {"H","H",0,'H'}, {"J","J",0,'J'},
    {"K","K",0,'K'}, {"L","L",0,'L'}, {";",";","Semicolon",0xba}, {"'","'","Quote",0xde}, {"Enter","Enter",0,13},
    {"Shift","Shift","Left Shift",0xa0}, {"Z","Z",0,'Z'}, {"X","X",0,'X'}, {"C","C",0,'C'}, {"V","V",0,'V'}, {"B","B",0,'B'}, {"N","N",0,'N'}, {"M","M",0,'M'},
    {",",",","Comma",0xbc}, {".",".","Period",0xbe}, {"/","/","Slash",0xbf}, {"Right Shift","Shift",0,0xa1},
    {"Ctrl","Ctrl","Left Control",0xa2}, {"Win","Win","Windows",0x5b}, {"Alt","Alt","Left Alt",0xa4}, {"Space","Space",0,0x20},
    {"Right Alt","Alt",0,0xa5}, {"Menu","Menu",0,0x5d}, {"Right Ctrl","Ctrl","Right Control",0xa3},
    {"Print Screen","PrtSc",0,0x2c}, {"Scroll Lock","ScrLk",0,0x91}, {"Pause","Pause",0,0x13},
    {"Insert","Ins",0,0x2d}, {"Home","Home",0,0x24}, {"Page Up","PgUp",0,0x21}, {"Delete","Del",0,0x2e}, {"End","End",0,0x23}, {"Page Down","PgDn",0,0x22},
    {"Up","↑","Up arrow",0x26}, {"Left","←","Left arrow",0x25}, {"Down","↓","Down arrow",0x28}, {"Right","→","Right arrow",0x27},
    {"Num Lock","Num",0,0x90}, {"Num /","N /","Keypad divide",0x6f}, {"Num *","N *","Keypad multiply",0x6a}, {"Num -","N -","Keypad minus",0x6d},
    {"Num 7","N7","Keypad 7",0x67}, {"Num 8","N8","Keypad 8",0x68}, {"Num 9","N9","Keypad 9",0x69}, {"Num +","N +","Keypad plus",0x6b},
    {"Num 4","N4","Keypad 4",0x64}, {"Num 5","N5","Keypad 5",0x65}, {"Num 6","N6","Keypad 6",0x66},
    {"Num 1","N1","Keypad 1",0x61}, {"Num 2","N2","Keypad 2",0x62}, {"Num 3","N3","Keypad 3",0x63}, {"Num Enter","N⏎","Keypad Enter",0x10d},
    {"Num 0","N0","Keypad 0",0x60}, {"Num .","N .","Keypad point",0x6e},
};
enum { Keys = sizeof keys/sizeof *keys, Codes = 0x110 };
// The mouse's buttons are the virtual keys 1, 2 and 4. The wheel is not held but turned.
enum { WheelUp = -1, WheelDown = -2 };
static const Key buttons[] = {{"Left","","Left click",1}, {"Right","","Right click",2}, {"Middle","","Middle click",4}, {"Wheel Up","","Wheel up",WheelUp}, {"Wheel Down","","Wheel down",WheelDown}};
enum { Buttons = sizeof buttons/sizeof *buttons };
static const Key *find(const Key *in, int count, id name) {
    if ([name isKindOfClass:NSString.class]) for (int i=0; i<count; i++) if ([name isEqual:@(in[i].name)]) return in+i;
    return NULL;
}

// ---- One control
typedef NS_ENUM(int, DeckKind) { DeckPad, DeckKey, DeckMouse };
// Where it is on a wide or a narrow screen. The center is a part of the safe area, or so many units from two of its edges,
// so that a preset keeps its shape on every device. The size is in units: a key is one, whatever the screen.
typedef struct { BOOL known, edges, right, bottom; CGFloat x, y, w, h; } Spot;
static const CGFloat least = .7, most = 14;
static const double slowest = .3, fastest = 4, usual = 1.6;
enum { MostItems = 80 };

// ---------------------------------------------------------------- fades and moves (Ease.h)

enum { Alpha, Center, Form, Looks };                     // each goes its own way: a button that is let go grows back and fades
typedef struct { CGFloat n[6]; } Look;
static Look lookOf(UIView *v, int what) {
    CGPoint c = v.center; CGAffineTransform t = v.transform;
    return what == Alpha ? (Look){{v.alpha}} : what == Center ? (Look){{c.x,c.y}} : (Look){{t.a,t.b,t.c,t.d,t.tx,t.ty}};
}
static BOOL sameLook(Look a, Look b) { for (int i=0; i<6; i++) if (fabs(a.n[i]-b.n[i]) > .0005) return NO; return YES; }
static void setLook(UIView *v, int what, Look l) {
    if (what == Alpha) v.alpha = l.n[0];
    else if (what == Center) v.center = CGPointMake(l.n[0],l.n[1]);
    else v.transform = CGAffineTransformMake(l.n[0],l.n[1],l.n[2],l.n[3],l.n[4],l.n[5]);
}
@interface DaisyEase : NSObject { @public __weak UIView *view; int what; Look from, to, last; double start, length; void (^done)(void); }
@end
@implementation DaisyEase @end
static NSMutableArray<DaisyEase *> *eases;              // main thread
static NSTimer *easing;

// The next step of one. NO: it is over, or something else set the view
static BOOL easeOn(DaisyEase *e, double now) {
    UIView *v = e->view;
    if (!v || !sameLook(lookOf(v,e->what),e->last)) return NO;
    if (now < e->start) return YES;
    double p = MIN(1,(now-e->start)/e->length), q = p*p*(3-2*p);
    Look l = e->to;
    if (p < 1) for (int i=0; i<6; i++) l.n[i] = (1-q)*e->from.n[i]+q*e->to.n[i];
    setLook(v,e->what,l);
    e->last = lookOf(v,e->what);
    return p < 1;
}
static void easeAll(void) {
    double now = CACurrentMediaTime();
    for (DaisyEase *e in eases.copy) {
        if ([eases indexOfObjectIdenticalTo:e] == NSNotFound || easeOn(e,now)) continue;
        [eases removeObjectIdenticalTo:e];
        if (e->done) e->done();
    }
    if (!eases.count) { [easing invalidate]; easing = nil; }
}
static DaisyEase *easeOf(UIView *v, int what) { for (DaisyEase *e in eases) if (e->view == v && e->what == what) return e; return nil; }
void daisy_ease_stop(UIView *view) { for (DaisyEase *e in eases.copy) if (e->view == view) [eases removeObjectIdenticalTo:e]; }
void daisy_ease(NSArray<UIView *> *views, double seconds, double delay, void (^changes)(void), void (^done)(void)) {
    NSUInteger count = views.count;
    Look from[(count ?: 1)*Looks];
    for (NSUInteger i=0; i<count; i++) for (int w=0; w<Looks; w++) from[i*Looks+w] = lookOf(views[i],w);
    changes();
    double now = CACurrentMediaTime(), step = daisy_step();
    BOOL going = NO;
    for (NSUInteger i=0; i<count; i++) for (int w=0; w<Looks; w++) {
        UIView *v = views[i];
        Look was = from[i*Looks+w], to = lookOf(v,w);
        DaisyEase *old = easeOf(v,w);
        if (old && !sameLook(old->last,was)) { [eases removeObjectIdenticalTo:old]; old = nil; }
        if (old && sameLook(old->to,to)) { setLook(v,w,was); going = YES; continue; }
        if (sameLook(was,to)) continue;                 // not changed here: what moves it goes on
        if (old) [eases removeObjectIdenticalTo:old];
        if (seconds <= 0) continue;
        setLook(v,w,was);
        DaisyEase *e = [DaisyEase new];
        e->view = v; e->what = w; e->from = was; e->to = to; e->last = lookOf(v,w); e->length = seconds; e->done = done;
        e->start = now+delay-(delay > 0 ? 0 : step);    // the first step is now: whoever sets the view after this is seen to have done it
        done = nil;                                     // with the first that moves
        if (!eases) eases = [NSMutableArray array];
        [eases addObject:e];
        easeOn(e,now);
    }
    if (done && !going) done();                         // nothing moves
    if (!eases.count || easing) return;
    easing = [NSTimer timerWithTimeInterval:step repeats:YES block:^(NSTimer *t) { easeAll(); }];
    [NSRunLoop.mainRunLoop addTimer:easing forMode:NSRunLoopCommonModes];
}

@interface DeckItem : UIView {
@public
    DeckKind kind;
    const Key *key;
    BOOL toggle, on, pressed;
    int group;                                  // moves together with the others of this number; 0: alone
    double speed; BOOL taps, holds, arrow; int zones;       // a trackpad's options; zones: 0, 2 or 3 buttons along its lower edge
    Spot spots[2];
    BOOL drag; int turn; double lastTap; CGPoint tapped;    // a trackpad: the left button is held by it, counts its fingers, its last tap
    CGFloat rolled; int lit;                    // lit: buttons of the zones that are down
}
@property(nonatomic, copy) BOOL (^activate)(DeckItem *item);
@end
@implementation DeckItem
- (BOOL)accessibilityActivate { return _activate ? _activate(self) : NO; }
- (int)code { return kind == DeckPad ? 0 : key->vk; }
- (BOOL)slides { return kind != DeckPad && !toggle && key->vk > 0; }
- (NSString *)title {
    if (kind == DeckPad) return @"Trackpad";
    NSString *name = @(key->spoken ?: key->name);
    return kind == DeckKey ? [name stringByAppendingString:@" key"] : name;
}
- (CGFloat)zoneHeight { return zones ? MIN(46,self.bounds.size.height*.3) : 0; }
- (int)zoneAt:(CGPoint)p {                      // the button there, in the control's own coordinates
    if (!zones || p.y < self.bounds.size.height-[self zoneHeight]) return 0;
    int n = (int)(p.x/self.bounds.size.width*zones);
    return n <= 0 ? 1 : n >= zones-1 ? 2 : 4;
}
- (CGFloat)gap:(CGPoint)p {
    CGRect r = self.frame;
    return hypot(MAX(0,fabs(p.x-CGRectGetMidX(r))-r.size.width/2),MAX(0,fabs(p.y-CGRectGetMidY(r))-r.size.height/2));
}
// A mouse with the part in question filled in: a letter would look like a key.
static void mouse(CGPoint c, CGFloat h, int vk, UIColor *line) {
    CGFloat w = h*.68, thin = MAX(1.2,h/18);
    CGRect r = box(c.x,c.y,w,h);
    UIBezierPath *body = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:w/2];
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat split = CGRectGetMinY(r)+h*.42;
    [line set];
    if (vk == 1 || vk == 2) {
        CGContextSaveGState(ctx);
        [body addClip];
        UIRectFill(CGRectMake(vk == 1 ? r.origin.x : c.x,r.origin.y,w/2,h*.42));
        CGContextRestoreGState(ctx);
    }
    body.lineWidth = thin; [body stroke];
    UIBezierPath *cross = [UIBezierPath bezierPath];
    [cross moveToPoint:CGPointMake(r.origin.x,split)]; [cross addLineToPoint:CGPointMake(CGRectGetMaxX(r),split)];
    if (vk > 0 && vk < 4) { [cross moveToPoint:CGPointMake(c.x,r.origin.y)]; [cross addLineToPoint:CGPointMake(c.x,split)]; }
    cross.lineWidth = thin; [cross stroke];
    if (vk == 4) [[UIBezierPath bezierPathWithRoundedRect:box(c.x,r.origin.y+h*.22,w*.26,h*.26) cornerRadius:w*.13] fill];
}
- (void)drawRect:(CGRect)rect {
    CGRect b = self.bounds, shell = CGRectInset(b,2.5,2.5);
    CGFloat w = b.size.width, h = b.size.height, x = w/2, y = h/2, small = MIN(w,h);
    BOOL pad = kind == DeckPad, bright = !pad && (pressed || on);
    UIColor *fill = pad ? ink(0x0a101b,.3) : ink(0x0a101b,.81), *rim = ink(0xffffff,pad ? .42 : .57), *light = ink(0xffffff,.96);
    if (pressed || drag) rim = accent();
    CGFloat round = pad ? MIN(24,small*.2) : MIN(14,small*.28);
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:shell cornerRadius:round];
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSaveGState(ctx);
    if (!pad) CGContextSetShadowWithColor(ctx,CGSizeMake(0,2),4,ink(0,.75).CGColor);
    [(bright ? accent() : fill) setFill]; [path fill];
    CGContextRestoreGState(ctx);
    path.lineWidth = 1.4; [rim setStroke]; [path stroke];
    UIBezierPath *inner = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(shell,3,3) cornerRadius:MAX(2,round-3)];
    inner.lineWidth = .8; [ink(0xffffff,pad ? .1 : .13) setStroke]; [inner stroke];
    if (bright) light = ink(0x0a101b,1);
    if (pad) {
        CGFloat zone = [self zoneHeight], top = h-zone;
        if (!zone) return;
        CGContextSaveGState(ctx);
        [path addClip];
        for (int i=0; i<zones; i++) {
            int vk = i == 0 ? 1 : i == zones-1 ? 2 : 4;
            CGRect part = CGRectMake(w*i/zones,top,w/zones,zone);
            if (lit & vk) { [[accent() colorWithAlphaComponent:.75] setFill]; UIRectFillUsingBlendMode(part,kCGBlendModeNormal); }
            mouse(CGPointMake(CGRectGetMidX(part),CGRectGetMidY(part)-1),zone*.56,vk,lit & vk ? ink(0x0a101b,1) : ink(0xffffff,.62));
            [ink(0xffffff,.22) setFill];
            if (i) UIRectFillUsingBlendMode(CGRectMake(part.origin.x-.5,top+5,1,zone-12),kCGBlendModeNormal);
        }
        [ink(0xffffff,.22) setFill];
        UIRectFillUsingBlendMode(CGRectMake(0,top,w,1),kCGBlendModeNormal);
        CGContextRestoreGState(ctx);
        return;
    }
    if (kind == DeckMouse) {
        BOOL wheel = key->vk < 0;
        mouse(CGPointMake(x-(wheel ? small*.13 : 0),y),small*.56,wheel ? 4 : key->vk,light);
        if (wheel) {
            UIBezierPath *tip = [UIBezierPath bezierPath];
            CGFloat s = small*.1, d = key->vk == WheelUp ? -1 : 1, ax = x+small*.24;
            [tip moveToPoint:CGPointMake(ax-s,y-d*s/2)]; [tip addLineToPoint:CGPointMake(ax,y+d*s/2)]; [tip addLineToPoint:CGPointMake(ax+s,y-d*s/2)];
            tip.lineWidth = MAX(1.6,small/22); tip.lineCapStyle = kCGLineCapRound; tip.lineJoinStyle = kCGLineJoinRound;
            [light setStroke]; [tip stroke];
        }
    } else {
        NSString *label = @(key->label);
        CGFloat size = MIN(h*.46,label.length == 1 ? 34 : 24);
        CGSize s;
        NSDictionary *look;
        for (;; size *= .92) {
            look = @{NSFontAttributeName:[UIFont systemFontOfSize:size weight:UIFontWeightHeavy],NSForegroundColorAttributeName:light};
            s = [label sizeWithAttributes:look];
            if (s.width <= w-16 || size < 7) break;
        }
        [label drawAtPoint:CGPointMake(x-s.width/2,y-s.height/2) withAttributes:look];
    }
    if (toggle) {                               // a dot in the corner: it stays down
        CGFloat d = MAX(5,small*.12);
        UIBezierPath *dot = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(CGRectGetMaxX(shell)-d-6,shell.origin.y+6,d,d)];
        dot.lineWidth = 1.2; [light set]; [dot stroke];
        if (on) [dot fill];
    }
}
@end

// ---- Layouts: from and to property lists. Whatever a file has in it, only numbers in range and known names come out.
static double number(id v, double other, double low, double high) {
    double n = [v isKindOfClass:NSNumber.class] ? [v doubleValue] : other;
    return isfinite(n) ? MIN(MAX(n,low),high) : other;
}
static BOOL truth(id v, BOOL other) { return [v isKindOfClass:NSNumber.class] ? [v boolValue] : other; }
static Spot spotFrom(id d, CGFloat w, CGFloat h) {
    Spot s = {0};
    if (![d isKindOfClass:NSDictionary.class]) return s;
    s.w = number(d[@"w"],w,least,most); s.h = number(d[@"h"],h,least,most);
    #define has(k) [d[k] isKindOfClass:NSNumber.class]
    if (has(@"x") && has(@"y")) { s.known = YES; s.x = number(d[@"x"],.5,0,1); s.y = number(d[@"y"],.5,0,1); }
    else if ((has(@"left") || has(@"right")) && (has(@"top") || has(@"bottom"))) {
        s.known = s.edges = YES; s.right = has(@"right"); s.bottom = has(@"bottom");
        s.x = number(d[s.right ? @"right" : @"left"],1,0,60); s.y = number(d[s.bottom ? @"bottom" : @"top"],1,0,60);
    }
    #undef has
    return s;
}
static NSNumber *neat(double v) { return @(round(v*10000)/10000); }
static NSDictionary *spotTo(Spot s) {
    return s.edges ? @{s.right ? @"right" : @"left":neat(s.x), s.bottom ? @"bottom" : @"top":neat(s.y), @"w":neat(s.w), @"h":neat(s.h)}
                   : @{@"x":neat(s.x), @"y":neat(s.y), @"w":neat(s.w), @"h":neat(s.h)};
}
static DeckItem *itemNew(DeckKind kind, const Key *key) {
    DeckItem *i = [DeckItem new];
    i->kind = kind; i->key = key; i->speed = usual; i->taps = i->holds = i->arrow = YES; i->zones = kind == DeckPad ? 2 : 0;
    i.opaque = NO; i.backgroundColor = UIColor.clearColor; i.contentMode = UIViewContentModeRedraw; i.userInteractionEnabled = NO;
    i.isAccessibilityElement = YES;
    return i;
}
static CGSize usualSize(DeckItem *i) {
    if (i->kind == DeckPad) return CGSizeMake(5.6,3.8);
    int vk = i->key->vk;
    if (i->kind == DeckMouse) return vk == 1 || vk == 2 ? CGSizeMake(1.4,1.4) : CGSizeMake(1.1,1.1);
    return CGSizeMake(vk == 0x20 ? 2.6 : vk == 0xa0 || vk == 0xa1 || vk == 13 ? 1.5 : @(i->key->label).length > 3 ? 1.3 : 1,1);
}
static DeckItem *itemFrom(id d) {
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    id type = d[@"type"];
    DeckItem *i = nil; const Key *k;
    if ([type isEqual:@"pad"]) i = itemNew(DeckPad,NULL);
    else if ([type isEqual:@"key"] && (k = find(keys,Keys,d[@"key"]))) i = itemNew(DeckKey,k);
    else if ([type isEqual:@"mouse"] && (k = find(buttons,Buttons,d[@"key"]))) i = itemNew(DeckMouse,k);
    if (!i) return nil;
    CGSize s = usualSize(i);
    i->spots[0] = spotFrom(d[@"wide"],s.width,s.height); i->spots[1] = spotFrom(d[@"narrow"],s.width,s.height);
    if (!i->spots[0].known && !i->spots[1].known) return nil;
    i->group = (int)number(d[@"group"],0,0,1000);
    if (i->kind == DeckPad) {
        i->speed = number(d[@"speed"],usual,slowest,fastest);
        i->taps = truth(d[@"tap"],YES); i->holds = truth(d[@"hold"],YES); i->arrow = truth(d[@"pointer"],YES);
        int z = (int)number(d[@"zones"],2,0,3); i->zones = z == 1 ? 0 : z;
    } else if (i->key->vk > 0) i->toggle = truth(d[@"toggle"],NO);
    return i;
}
static NSDictionary *itemTo(DeckItem *i) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"type"] = @[@"pad",@"key",@"mouse"][i->kind];
    if (i->kind != DeckPad) d[@"key"] = @(i->key->name);
    else { d[@"speed"] = neat(i->speed); d[@"tap"] = @(i->taps); d[@"hold"] = @(i->holds); d[@"pointer"] = @(i->arrow); d[@"zones"] = @(i->zones); }
    if (i->toggle) d[@"toggle"] = @YES;
    if (i->group) d[@"group"] = @(i->group);
    if (i->spots[0].known) d[@"wide"] = spotTo(i->spots[0]);
    if (i->spots[1].known) d[@"narrow"] = spotTo(i->spots[1]);
    return d;
}

// ---- One finger
@interface DeckFinger : NSObject {
@public
    UITouch *touch;
    DeckItem *item;                             // nil: it does nothing until it is lifted
    CGPoint start, last; double began, time;
    int button; BOOL moved;                     // button: of a trackpad's zone
}
@end
@implementation DeckFinger
@end
@interface DeckBeat : NSObject                  // a display link keeps its target, and must not keep the deck
@property(weak) DaisyDeck *deck;
@end
@interface DaisyDeck ()
- (void)point;
- (DeckItem *)addKind:(DeckKind)kind key:(const Key *)key;
- (void)addCluster:(NSArray<NSString *> *)names;
- (NSArray<DeckItem *> *)all:(DeckKind)kind key:(const Key *)key;
- (void)removeItems:(NSArray<DeckItem *> *)items;
@end
@implementation DeckBeat
- (void)beat:(CADisplayLink *)link { if (_deck) [_deck point]; else [link invalidate]; }
@end

// ---- The list of what can be added: a keyboard to tap on. What is on the deck is lit, and another tap takes it off.
@interface DeckPicker : UIViewController
@property(weak) DaisyDeck *deck;
@end
typedef struct { int first, count; CGFloat x, y; const float *widths; int block; } Row;      // widths: NULL: one each; block: 0 letters, 1 navigation, 2 keypad
static const float numberRow[] = {1,1,1,1,1,1,1,1,1,1,1,1,1,2}, topRow[] = {1.5,1,1,1,1,1,1,1,1,1,1,1,1,1.5}, homeRow[] = {1.75,1,1,1,1,1,1,1,1,1,1,1,2.25},
    lowRow[] = {2.25,1,1,1,1,1,1,1,1,1,1,2.75}, spaceRow[] = {1.5,1.25,1.25,6.5,1.5,1.5,1.5}, zeroRow[] = {2};
static const Row rows[] = {{0,1,0,0,0,0}, {1,4,2,0,0,0}, {5,4,6.5,0,0,0}, {9,4,11,0,0,0}, {13,14,0,1.2,numberRow,0}, {27,14,0,2.2,topRow,0}, {41,13,0,3.2,homeRow,0},
    {54,12,0,4.2,lowRow,0}, {66,7,0,5.2,spaceRow,0}, {73,3,0,0,0,1}, {76,3,0,1.2,0,1}, {79,3,0,2.2,0,1}, {82,1,1,4.2,0,1}, {83,3,0,5.2,0,1},
    {86,4,0,1.2,0,2}, {90,4,0,2.2,0,2}, {94,3,0,3.2,0,2}, {97,4,0,4.2,0,2}, {101,1,0,5.2,zeroRow,2}, {102,1,2,5.2,0,2}};
@implementation DeckPicker {
    UIScrollView *_scroll, *_wide;
    NSMutableArray<UIButton *> *_keys, *_other, *_pieces;
    UISegmentedControl *_part;                              // one page each, so that no key is far down
    UILabel *_hint;
    CGFloat _made;
}
- (UIButton *)button:(NSString *)title spoken:(NSString *)spoken action:(SEL)action tag:(int)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.layer.cornerRadius = 8;
    b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = .5;
    [b setTitle:title forState:UIControlStateNormal];
    b.accessibilityLabel = spoken;
    b.tag = tag;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Add Controls";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    _scroll = [UIScrollView new]; [self.view addSubview:_scroll];
    _wide = [UIScrollView new]; [_scroll addSubview:_wide];
    _keys = [NSMutableArray array]; _other = [NSMutableArray array]; _pieces = [NSMutableArray array];
    for (NSString *name in _deck.pieces) {
        UIButton *b = [self button:name spoken:name action:@selector(piece:) tag:(int)_pieces.count];
        [_pieces addObject:b]; [_scroll addSubview:b];
    }
    for (int i=0; i<Keys; i++) {
        UIButton *b = [self button:@(keys[i].label) spoken:@(keys[i].spoken ?: keys[i].name) action:@selector(key:) tag:i];
        [_keys addObject:b]; [_scroll addSubview:b];
    }
    [_other addObject:[self button:@"Trackpad" spoken:@"Trackpad" action:@selector(other:) tag:-1]];
    for (int i=0; i<Buttons; i++) [_other addObject:[self button:@(buttons[i].spoken) spoken:@(buttons[i].spoken) action:@selector(other:) tag:i]];
    [_other addObject:[self button:@"W A S D" spoken:@"W, A, S and D together" action:@selector(cluster:) tag:0]];
    [_other addObject:[self button:@"← ↑ ↓ →" spoken:@"The four arrow keys together" action:@selector(cluster:) tag:1]];
    for (UIButton *b in _other) [_scroll addSubview:b];
    _hint = [UILabel new];
    _hint.text = @"Tap to add or take off. Drag it into place when you are back.";
    _hint.font = [UIFont systemFontOfSize:13]; _hint.textColor = UIColor.secondaryLabelColor;
    _hint.adjustsFontSizeToFitWidth = YES;
    [_scroll addSubview:_hint];
    _part = [[UISegmentedControl alloc] initWithItems:_pieces.count ? @[@"Keyboard",@"Mouse",@"Gamepad"] : @[@"Keyboard",@"Mouse"]];
    [_part addTarget:self action:@selector(turn) forControlEvents:UIControlEventValueChanged];
    // Keys for a gamepad, and gamepad pieces for a deck that has none.
    BOOL gamepad = NO;
    for (UIButton *b in _pieces) gamepad |= _deck.hasPiece(b.tag);
    _part.selectedSegmentIndex = _pieces.count && !gamepad && !_deck.empty ? 2 : 0;
    self.navigationItem.titleView = _part;
    [self light];
}
- (void)light {
    void (^show)(UIButton *, BOOL) = ^(UIButton *b, BOOL on) {
        b.backgroundColor = on ? accent() : UIColor.secondarySystemGroupedBackgroundColor;
        [b setTitleColor:on ? ink(0x071018,1) : UIColor.whiteColor forState:UIControlStateNormal];
        b.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
    };
    for (UIButton *b in _pieces) show(b,_deck.hasPiece(b.tag));
    for (UIButton *b in _keys) show(b,[_deck all:DeckKey key:keys+b.tag].count > 0);
    for (int i=0; i<(int)_other.count; i++)
        show(_other[i],i == 0 ? [_deck all:DeckPad key:NULL].count > 0 : i <= Buttons && [_deck all:DeckMouse key:buttons+i-1].count > 0);
}
- (void)flip:(DeckKind)kind key:(const Key *)key {
    NSArray *there = [_deck all:kind key:key];
    if (there.count) [_deck removeItems:there]; else [_deck addKind:kind key:key];
    [self light];
}
- (void)turn { _made = 0; _scroll.contentOffset = CGPointZero; [self.view setNeedsLayout]; }
- (void)piece:(UIButton *)b { _deck.flipPiece(b.tag); [self light]; }
- (void)key:(UIButton *)b { [self flip:DeckKey key:keys+b.tag]; }
- (void)other:(UIButton *)b { if (b.tag < 0) [self flip:DeckPad key:NULL]; else [self flip:DeckMouse key:buttons+b.tag]; }
- (void)cluster:(UIButton *)b { [_deck addCluster:b.tag ? @[@"Up",@"Left",@"Down",@"Right"] : @[@"W",@"A",@"S",@"D"]]; [self light]; }
- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect area = UIEdgeInsetsInsetRect(self.view.bounds,self.view.safeAreaInsets);
    _scroll.frame = CGRectMake(0,area.origin.y,self.view.bounds.size.width,CGRectGetMaxY(self.view.bounds)-area.origin.y);
    CGFloat w = area.size.width-32, x0 = area.origin.x+16, y = 14;
    if (w <= 0 || w == _made) return;
    _made = w;
    NSInteger part = _part.selectedSegmentIndex;
    NSArray<UIButton *> *mouse = [_other subarrayWithRange:NSMakeRange(0,1+Buttons)], *together = [_other subarrayWithRange:NSMakeRange(1+Buttons,2)];
    NSArray<UIButton *> *chips = part == 2 ? _pieces : part == 1 ? mouse : together;
    for (NSArray *some in @[_pieces,mouse,together]) for (UIButton *b in some) b.hidden = some != chips;
    for (UIButton *b in _keys) b.hidden = part != 0;
    _hint.frame = CGRectMake(x0,y,w,18); y += 28;
    CGFloat x = x0;
    for (UIButton *b in chips) {
        CGFloat wide = MAX(64,ceil([b sizeThatFits:CGSizeMake(400,44)].width)+20);
        if (x > x0 && x+wide > x0+w) { x = x0; y += 50; }
        b.frame = CGRectMake(x,y,wide,44);
        x += wide+6;
    }
    y += 54;
    // All of it side by side where it fits. Else the letters first, in a strip that scrolls if they would get too narrow.
    BOOL whole = w/22.8 >= 32;
    CGFloat u = whole ? w/22.8 : MAX(34,w/15), high = MIN(48,MAX(u,40));
    _wide.hidden = whole || part;
    _wide.frame = CGRectMake(area.origin.x,y,area.size.width,6.2*high+10);
    _wide.contentInset = UIEdgeInsetsMake(0,16,0,16);
    _wide.contentSize = CGSizeMake(15*u,6.2*high);
    _wide.contentOffset = CGPointMake(-16,0);
    for (size_t r=0; r<sizeof rows/sizeof *rows; r++) {
        Row row = rows[r];
        BOOL inside = !whole && !row.block;
        CGFloat left = inside ? 0 : x0+(whole ? row.block == 1 ? 15.4*u : row.block == 2 ? 18.8*u : 0 : row.block == 2 ? 3.4*u : 0);
        CGFloat top = inside ? 0 : whole ? y : y+6.4*high+10;
        CGFloat at = row.x;
        for (int i=0; i<row.count; i++) {
            CGFloat keyWide = row.widths ? row.widths[i] : 1;
            UIButton *b = _keys[row.first+i];
            [inside ? _wide : _scroll addSubview:b];
            b.frame = CGRectMake(left+at*u+1.5,top+row.y*high+1.5,keyWide*u-3,high-3);
            at += keyWide;
        }
    }
    _scroll.contentSize = CGSizeMake(self.view.bounds.size.width,y+(part ? 0 : whole ? 6.2 : 12.8)*high+30+self.view.safeAreaInsets.bottom);
}
@end

@implementation DaisyDeck {
    NSMutableArray<DeckItem *> *_items;         // the later ones are on top
    NSMutableArray<DeckFinger *> *_fingers;
    BOOL _sent[Codes]; double _at[Codes]; uint64_t _frame[Codes];      // what the game was told is down, since when
    BOOL _ticking;
    double _clicked, _travel;                   // the last left click, and how far the pointer went since
    UIImageView *_pointer; CADisplayLink *_link; double _used;
    // the editor
    DeckItem *_chosen;
    UITouch *_editor; int _doing; CGPoint _grab; CGRect _from; CGSize _was;          // 1: moves it, 2: pulls at its corner
    CAShapeLayer *_outline, *_handle, *_guides;
    UISlider *_size;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.multipleTouchEnabled = YES;
    _items = [NSMutableArray array]; _fingers = [NSMutableArray array];
    _opacity = .84; _haptics = YES; _avoid = CGRectNull;
    _pointer = [UIImageView new]; _pointer.hidden = YES;
    [self addSubview:_pointer];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(releaseAll) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(releaseAll) name:UISceneWillDeactivateNotification object:nil];
    return self;
}
- (void)dealloc { [_link invalidate]; [self releaseAll]; }
- (void)willMoveToWindow:(UIWindow *)window { [super willMoveToWindow:window]; if (!window) [self releaseAll]; }
- (void)willMoveToSuperview:(UIView *)to { [super willMoveToSuperview:to]; if (!to) [self releaseAll]; }
- (void)didMoveToWindow { [super didMoveToWindow]; [self follow]; }
- (void)setHidden:(BOOL)hidden { if (hidden) [self releaseAll]; [super setHidden:hidden]; [self follow]; }
- (void)tap:(CGFloat)strength {
    static UIImpactFeedbackGenerator *motor;
    if (!_haptics || !UIApplication.sharedApplication) return;
    if (!motor) motor = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [motor impactOccurredWithIntensity:strength];
    [motor prepare];
}

// ---- Places
- (BOOL)narrow { return _safe.size.width < 580; }
static CGFloat unitOf(CGSize s) {               // a thumb's size, less only where the presets would not fit otherwise
    CGFloat u = MAX(44,50*MIN(1.15,MAX(.8,MIN(s.width/820,s.height/435))));
    return s.width < 580 ? MIN(u,MIN(s.width/8.95,s.height/8.7)) : u;
}
- (CGFloat)unit { return unitOf(_safe.size); }
// On a screen it was not arranged for, a control is as far from the nearest edges as on the other. A group stays one.
- (Spot)spotOf:(DeckItem *)i {
    BOOL n = [self narrow];
    if (i->spots[n].known) return i->spots[n];
    Spot s = i->spots[!n], l = s;
    CGSize other = CGSizeMake(_safe.size.height,_safe.size.width);
    CGFloat u = unitOf(other);
    if (i->group) for (DeckItem *o in _items) if (o->group == i->group && o->spots[!n].known) { l = o->spots[!n]; break; }
    CGPoint (^at)(Spot) = ^(Spot p) {
        return !p.edges ? CGPointMake(p.x*other.width,p.y*other.height) :
            CGPointMake(p.right ? other.width-p.x*u : p.x*u,p.bottom ? other.height-p.y*u : p.y*u);
    };
    CGPoint mine = at(s), first = at(l);
    Spot out = {YES,YES,first.x > other.width/2,first.y > other.height/2,0,0,s.w,s.h};
    out.x = (out.right ? other.width-mine.x : mine.x)/u; out.y = (out.bottom ? other.height-mine.y : mine.y)/u;
    return out;
}
- (void)place:(DeckItem *)i {
    if (_safe.size.width < 1 || _safe.size.height < 1) return;
    Spot s = [self spotOf:i];
    CGFloat u = [self unit];
    CGRect room = CGRectInset(_safe,2,2);
    CGSize size = CGSizeMake(MIN(s.w*u-4,room.size.width),MIN(s.h*u-4,room.size.height));       // 4 between neighbours a unit apart
    CGPoint c = s.edges ? CGPointMake(s.right ? CGRectGetMaxX(_safe)-s.x*u : CGRectGetMinX(_safe)+s.x*u,s.bottom ? CGRectGetMaxY(_safe)-s.y*u : CGRectGetMinY(_safe)+s.y*u)
                        : CGPointMake(_safe.origin.x+s.x*_safe.size.width,_safe.origin.y+s.y*_safe.size.height);
    c.x = MIN(MAX(c.x,CGRectGetMinX(room)+size.width/2),CGRectGetMaxX(room)-size.width/2);
    c.y = MIN(MAX(c.y,CGRectGetMinY(room)+size.height/2),CGRectGetMaxY(room)-size.height/2);
    i.bounds = CGRectMake(0,0,size.width,size.height);
    i.center = c;
}
- (void)placeAll { for (DeckItem *i in _items) [self place:i]; [self outline]; }
- (void)setSafe:(CGRect)safe {
    if (CGRectEqualToRect(safe,_safe)) return;
    _safe = safe;
    [self letGo];
    [self placeAll];
}
- (void)setOpacity:(CGFloat)opacity { _opacity = opacity; [self show]; }
- (void)show {
    for (DeckItem *i in _items) i.alpha = _editing ? 1 : i->kind != DeckPad && (i->pressed || i->on) ? MAX(_opacity,.5) : _opacity;
}

// ---- The layout
- (BOOL)empty { return !_items.count; }
- (void)adopt:(DeckItem *)i {
    __weak typeof(self) weak = self;
    i.activate = ^BOOL(DeckItem *item) { return [weak activated:item]; };
    [_items addObject:i];
    [self insertSubview:i belowSubview:_pointer];
    [self name:i];
    [self place:i];
}
- (void)setLayout:(NSDictionary *)layout {
    [self releaseAll];
    [self choose:nil];
    _editor = nil; _doing = 0;
    for (DeckItem *i in _items) [i removeFromSuperview];
    [_items removeAllObjects];
    NSArray *list = [layout isKindOfClass:NSDictionary.class] ? layout[@"items"] : nil;
    if ([list isKindOfClass:NSArray.class]) for (id d in list) {
        DeckItem *i = _items.count < MostItems ? itemFrom(d) : nil;
        if (i) [self adopt:i];
    }
    _layout = [self written];
    [self show]; [self placeAll]; [self follow];
}
- (NSDictionary *)written {
    if (!_items.count) return nil;
    NSMutableArray *list = [NSMutableArray array];
    for (DeckItem *i in _items) [list addObject:itemTo(i)];
    return @{@"version":@1,@"items":list};
}
- (void)keep { _layout = [self written]; [self follow]; if (_changed) _changed(); }

// ---- What the game is told
- (void)send:(int)vk down:(BOOL)down {
    if (_sent[vk] == down) return;
    double now = CACurrentMediaTime();
    BOOL twice = NO;
    if (vk == 1 && down) { twice = now-_clicked < .5 && _travel < 8; _clicked = twice ? 0 : now; _travel = 0; }
    _sent[vk] = down; _at[vk] = now; _frame[vk] = daisy_frames();
    daisy_deck_key(vk,down,twice);
}
- (void)wanted:(BOOL *)want {
    memset(want,0,Codes*sizeof *want);
    for (DeckFinger *f in _fingers) {
        if (f->button) want[f->button] = YES;
        else if (f->item && [f->item slides]) want[f->item.code] = YES;
    }
    for (DeckItem *i in _items) {
        if (i->on) want[i.code] = YES;
        if (i->drag) want[1] = YES;
    }
}
// A key that goes up was down long enough for a game that looks once a frame, unless it has to go now.
- (void)tell:(BOOL)now {
    BOOL want[Codes], waits = NO;
    [self wanted:want];
    double time = CACurrentMediaTime();
    uint64_t frames = daisy_frames();
    for (int vk=1; vk<Codes; vk++) if (_sent[vk] && !want[vk]) {
        double t = time-_at[vk];
        BOOL seen = !frames || frames >= _frame[vk]+2;
        if (now || (t >= .05 && (seen || t >= .15))) [self send:vk down:NO]; else waits = YES;
    }
    for (int vk=1; vk<Codes; vk++) if (want[vk]) [self send:vk down:YES];
    if (!waits || _ticking) return;
    _ticking = YES;
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,8*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        typeof(self) me = weak;
        if (!me) return;
        me->_ticking = NO;
        [me tell:NO];
    });
}
// Pressed again before the last press was over: that one ends now. Call it before the new finger counts.
- (void)again:(int)vk {
    BOOL want[Codes];
    [self wanted:want];
    if (vk > 0 && _sent[vk] && !want[vk]) [self send:vk down:NO];
}
- (void)click:(int)vk {                         // down now, and up when it was seen
    [self again:vk];
    [self send:vk down:YES];
    [self tell:NO];
}
- (void)look {                                  // which controls look pressed
    for (DeckItem *i in _items) {
        BOOL in = NO; int lit = 0;
        for (DeckFinger *f in _fingers) if (f->item == i) { in = YES; lit |= f->button; }
        if (in == i->pressed && lit == i->lit) continue;
        i->pressed = in; i->lit = lit;
        [i setNeedsDisplay];
        if (i->kind != DeckPad) daisy_ease(@[i],in ? 0 : .16,0,^{ i.transform = in ? CGAffineTransformMakeScale(.94,.94) : CGAffineTransformIdentity; },nil);
    }
    [self show];
}
- (BOOL)held {
    if (_fingers.count) return YES;
    for (DeckItem *i in _items) if (i->on) return YES;
    return NO;
}
- (void)letGo {                                 // the fingers, not the keys that stay down
    [_fingers removeAllObjects];
    for (DeckItem *i in _items) { if (i->drag) [i setNeedsDisplay]; i->drag = NO; i->turn++; i->lastTap = 0; }
    [self tell:YES];
    [self look];
}
- (void)releaseAll {
    for (DeckItem *i in _items) if (i->on) { i->on = NO; [i setNeedsDisplay]; [self name:i]; }
    [self letGo];
}

// ---- Touches in the game
- (DeckItem *)itemAt:(CGPoint)p {               // the nearest one a finger is on, or close to: a thumb is not precise
    DeckItem *best = nil;
    CGFloat near = 0;
    for (DeckItem *i in _items) {
        CGFloat gap = [i gap:p];
        if (gap > (i->kind == DeckPad && !_editing ? 4 : 12)) continue;
        if (i->kind == DeckPad) gap += .01;     // a key on top of the trackpad comes first
        if (!best || gap <= near) { best = i; near = gap; }
    }
    return best;
}
- (CGFloat)gapAt:(CGPoint)at {
    if (_editing && [self onHandle:at]) return 0;
    DeckItem *i = [self itemAt:at];
    return !i ? CGFLOAT_MAX : [i gap:at]+(i->kind == DeckPad ? .01 : 0);     // what lies on the trackpad comes first
}
- (UIView *)hitTest:(CGPoint)at withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled) return nil;
    DeckItem *i = [self itemAt:at];
    if (_editing) return i || [self onHandle:at] ? self : nil;
    return i && !(i->kind == DeckPad && event.buttonMask) ? self : nil;     // a real mouse goes to the game there
}
- (NSArray<DeckFinger *> *)fingersOn:(DeckItem *)i {
    NSMutableArray *on = [NSMutableArray array];
    for (DeckFinger *f in _fingers) if (f->item == i && !f->button) [on addObject:f];
    return on;
}
- (int)mode { CGPoint p; return daisy_deck_pointer(self.window,&p); }
- (void)began:(UITouch *)t {
    CGPoint at = [t locationInView:self];
    DeckItem *i = [self itemAt:at];
    if (!i) return;
    DeckFinger *f = [DeckFinger new];
    f->touch = t; f->start = f->last = at; f->began = f->time = t.timestamp;
    if (i->kind != DeckPad) {
        [self tap:.7];
        if (i->toggle) { [self flip:i]; return; }
        [self again:i.code];
        f->item = i;
        [_fingers addObject:f];
        if (i.code < 0) { daisy_deck_wheel(i.code == WheelUp ? 1 : -1); [self roll:f after:380]; }
        return;
    }
    _used = CACurrentMediaTime();
    int zone = [i zoneAt:[self convertPoint:at toView:i]];
    if (zone) {                                 // the finger that holds the button can move the pointer as well
        [self tap:.7]; [self again:zone];
        f->item = i; f->button = zone;
        [_fingers addObject:f];
        return;
    }
    NSArray<DeckFinger *> *others = [self fingersOn:i];
    [_fingers addObject:f];
    if (others.count > 1 || i->drag) return;    // it does nothing
    f->item = i;
    int turn = ++i->turn;
    if (others.count) { i->rolled = 0; return; }
    if (i->taps && t.timestamp-i->lastTap < .3 && hypot(at.x-i->tapped.x,at.y-i->tapped.y) < 60) {      // a tap, and down again: it drags
        [self again:1];
        i->drag = YES; [i setNeedsDisplay]; [self tap:.5];
        return;
    }
    // A finger that rests. Not in a game that holds the pointer: there a thumb often rests, and it would fire.
    if (!i->holds || [self mode] == 2) return;
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,400*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        typeof(self) me = weak;
        if (!me || i->turn != turn || f->moved || ![me->_fingers containsObject:f] || [me mode] == 2) return;
        i->drag = YES; [i setNeedsDisplay];
        [me tap:1]; [me tell:NO];
    });
}
- (void)flip:(DeckItem *)i { i->on = !i->on; [i setNeedsDisplay]; [self name:i]; [self tell:NO]; [self show]; }
- (void)roll:(DeckFinger *)f after:(int)ms {    // a wheel button turns on while it is held
    __weak typeof(self) weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,ms*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        typeof(self) me = weak;
        if (!me || ![me->_fingers containsObject:f]) return;
        daisy_deck_wheel(f->item.code == WheelUp ? 1 : -1);
        [me roll:f after:90];
    });
}
- (void)turn:(DeckFinger *)f to:(CGPoint)at time:(double)time {
    double dx = at.x-f->last.x, dy = at.y-f->last.y, dt = MAX(time-f->time,1/240.);
    f->last = at; f->time = time;
    if (!dx && !dy) return;
    // A slow finger places the pointer, a quick one crosses the screen. Less of that where it turns the view.
    double fast = MIN(1,MAX(0,(hypot(dx,dy)/dt-120)/1000)), gain = f->item->speed*(1+fast*([self mode] == 2 ? .4 : 1));
    _travel += hypot(dx,dy)*gain;
    _used = CACurrentMediaTime();
    daisy_deck_move(dx*gain,dy*gain);
}
- (void)moved:(DeckFinger *)f {
    CGPoint at = [f->touch locationInView:self];
    double time = f->touch.timestamp;
    DeckItem *i = f->item;
    if (!i) return;
    if (i->kind != DeckPad) {                   // a thumb slides from one key to the next without lifting
        if (![i slides] || [i gap:at] <= 0) return;
        DeckItem *to = nil;
        for (DeckItem *o in _items) if (o != i && [o slides] && [o gap:at] <= 0) to = o;
        if (!to) return;
        [self again:to.code];
        f->item = to;
        [self tap:.7];
        return;
    }
    BOOL both = !f->button && [self fingersOn:i].count > 1;
    if (!f->moved) {
        if (hypot(at.x-f->start.x,at.y-f->start.y) < (i->drag || f->button ? 3 : 6)) return;       // a tap is never quite still
        f->moved = YES;
        f->last = at; f->time = time;
        return;
    }
    if (!both) { [self turn:f to:at time:time]; return; }
    i->rolled += (at.y-f->last.y)/2;            // two fingers turn the wheel, the way the page would go
    f->last = at; f->time = time;
    int n = (int)(i->rolled/24);
    if (n) { i->rolled -= n*24; daisy_deck_wheel(n); }
}
- (void)ended:(DeckFinger *)f cancelled:(BOOL)cancelled {
    DeckItem *i = f->item;
    NSArray<DeckFinger *> *both = i && !f->button ? [self fingersOn:i] : @[];
    [_fingers removeObject:f];
    if (!i || i->kind != DeckPad || f->button) return;
    double time = f->touch.timestamp;
    i->turn++;
    i->lastTap = 0;
    if (both.count > 1) {                       // the other finger is part of this, and does no more
        BOOL still = YES;
        double first = time;
        for (DeckFinger *o in both) { still &= !o->moved; first = MIN(first,o->began); if (o != f) o->item = nil; }
        if (still && !cancelled && i->taps && time-first < .45) { [self tap:.5]; [self click:2]; }
        return;
    }
    if (i->drag) { i->drag = NO; [i setNeedsDisplay]; return; }
    if (cancelled || f->moved || !i->taps || time-f->began > .3) return;
    i->lastTap = time; i->tapped = f->start;
    [self tap:.5]; [self click:1];
}
- (DeckFinger *)fingerOf:(UITouch *)t { for (DeckFinger *f in _fingers) if (f->touch == t) return f; return nil; }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_editing) { if (!_editor) { _editor = touches.anyObject; [self grab:[_editor locationInView:self]]; } return; }
    for (UITouch *t in touches) [self began:t];
    [self tell:NO]; [self look];
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_editing) { if (_editor && [touches containsObject:_editor]) [self drag:[_editor locationInView:self]]; return; }
    for (UITouch *t in touches) { DeckFinger *f = [self fingerOf:t]; if (f) [self moved:f]; }
    [self tell:NO]; [self look];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self lifted:touches cancelled:NO]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self lifted:touches cancelled:YES]; }
- (void)lifted:(NSSet<UITouch *> *)touches cancelled:(BOOL)cancelled {
    if (_editor && [touches containsObject:_editor]) { _editor = nil; [self drop]; }
    for (UITouch *t in touches) { DeckFinger *f = [self fingerOf:t]; if (f) [self ended:f cancelled:cancelled]; }
    [self tell:cancelled]; [self look];
}

// ---- The arrow. iOS shows none for a finger, so a game that leaves its pointer to Windows gets one drawn here.
+ (UIImage *)arrow {
    static UIImage *image;
    if (image) return image;
    return image = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(20,26)] imageWithActions:^(UIGraphicsImageRendererContext *c) {
        static const CGFloat p[][2] = {{1.5,1.5},{1.5,19},{5.6,15.2},{8.6,22.2},{11.8,20.8},{8.9,14},{14.4,13.6}};
        UIBezierPath *path = [UIBezierPath bezierPath];
        for (int i=0; i<7; i++) { CGPoint q = CGPointMake(p[i][0],p[i][1]); if (i) [path addLineToPoint:q]; else [path moveToPoint:q]; }
        [path closePath]; path.lineWidth = 1.4; path.lineJoinStyle = kCGLineJoinRound;
        [UIColor.whiteColor setFill]; [path fill]; [UIColor.blackColor setStroke]; [path stroke];
    }];
}
- (void)follow {
    BOOL want = NO;
    for (DeckItem *i in _items) want |= i->kind == DeckPad && i->arrow;
    want = want && self.window && !self.hidden && !_editing;
    if (want && !_link) {
        DeckBeat *beat = [DeckBeat new];
        beat.deck = self;
        _link = [CADisplayLink displayLinkWithTarget:beat selector:@selector(beat:)];
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        _pointer.image = [DaisyDeck arrow];
        [self point];
    } else if (!want && _link) { [_link invalidate]; _link = nil; _pointer.hidden = YES; }
}
- (void)point {
    double idle = CACurrentMediaTime()-_used;
    NSInteger rate = idle < 2 ? 60 : 15;
    if (_link.preferredFramesPerSecond != rate) _link.preferredFramesPerSecond = rate;
    CGPoint at = CGPointZero;
    BOOL shows = daisy_deck_pointer(self.window,&at) == 1 && (idle < 5 || !GCMouse.mice.count);      // a real mouse has the system's arrow
    _pointer.hidden = !shows;
    if (!shows) return;
    at = [self convertPoint:at fromView:nil];
    _pointer.frame = CGRectMake(at.x-1.5,at.y-1.5,20,26);
}

// ---- VoiceOver
- (void)name:(DeckItem *)i {
    i.accessibilityLabel = [i title];
    i.accessibilityValue = i->toggle && !_editing ? (i->on ? @"Down" : @"Up") : nil;
    i.accessibilityTraits = _editing ? UIAccessibilityTraitButton | (i == _chosen ? UIAccessibilityTraitSelected : 0) :
        i->kind == DeckPad ? UIAccessibilityTraitAllowsDirectInteraction : i->kind == DeckKey ? UIAccessibilityTraitKeyboardKey : UIAccessibilityTraitButton;
    i.accessibilityHint = _editing ? @"Double-tap to choose. Actions move, resize and remove it." : i->kind == DeckPad ? @"Moves the game's pointer." : nil;
    if (!_editing) { i.accessibilityCustomActions = nil; return; }
    __weak typeof(self) weak = self; __weak DeckItem *item = i;
    UIAccessibilityCustomAction *(^act)(NSString *, void (^)(DaisyDeck *, DeckItem *)) = ^(NSString *title, void (^does)(DaisyDeck *, DeckItem *)) {
        return [[UIAccessibilityCustomAction alloc] initWithName:title actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
            DaisyDeck *me = weak; DeckItem *it = item;
            if (!me || !it) return NO;
            [me choose:it]; does(me,it); return YES;
        }];
    };
    UIAccessibilityCustomAction *(^step)(NSString *, CGFloat, CGFloat) = ^(NSString *title, CGFloat x, CGFloat y) {
        return act(title,^(DaisyDeck *me, DeckItem *it) { [me shift:[me withGroup:it] by:CGPointMake(x,y)]; [me drop]; });
    };
    i.accessibilityCustomActions = @[step(@"Move left",-20,0),step(@"Move right",20,0),step(@"Move up",0,-20),step(@"Move down",0,20),
        act(@"Larger",^(DaisyDeck *me, DeckItem *it) { [me scaleTo:[me spotOf:it].h*1.15]; [me drop]; }),
        act(@"Smaller",^(DaisyDeck *me, DeckItem *it) { [me scaleTo:[me spotOf:it].h/1.15]; [me drop]; }),
        act(@"Remove",^(DaisyDeck *me, DeckItem *it) { [me removeItems:@[it]]; })];
}
- (BOOL)activated:(DeckItem *)i {
    if (_editing) { [self choose:i]; return YES; }
    if (i->kind == DeckPad) return NO;
    if (i->toggle) [self flip:i];
    else if (i.code < 0) daisy_deck_wheel(i.code == WheelUp ? 1 : -1);
    else [self click:i.code];
    return YES;
}

// ---- The editor
- (void)setEditing:(BOOL)editing {
    if (editing == _editing) return;
    [self releaseAll];
    _editing = editing; _editor = nil; _doing = 0;
    [self choose:nil];
    for (DeckItem *i in _items) [self name:i];
    [self show]; [self follow];
}
- (NSArray<DeckItem *> *)withGroup:(DeckItem *)i {
    if (!i->group) return @[i];
    NSMutableArray *all = [NSMutableArray array];
    for (DeckItem *o in _items) if (o->group == i->group) [all addObject:o];
    return all;
}
static CGRect around(NSArray<DeckItem *> *items) {
    CGRect r = CGRectNull;
    for (DeckItem *i in items) r = CGRectUnion(r,i.frame);
    return r;
}
- (CGPoint)corner { return CGPointMake(CGRectGetMaxX(_chosen.frame)+4,CGRectGetMaxY(_chosen.frame)+4); }
- (BOOL)onHandle:(CGPoint)p {                   // around the corner, but not most of a small key
    if (!_chosen) return NO;
    CGPoint c = [self corner];
    for (DeckItem *i in _items) if (i != _chosen && [i gap:p] <= 0 && hypot(p.x-c.x,p.y-c.y) > 12) return NO;      // another one's place
    return p.x > c.x-14 && p.y > c.y-14 && p.x < c.x+26 && p.y < c.y+26;
}
- (void)outline {
    if (!_outline && !_chosen) return;
    if (!_outline) {
        _guides = [CAShapeLayer layer]; _outline = [CAShapeLayer layer]; _handle = [CAShapeLayer layer];
        _outline.fillColor = nil; _outline.strokeColor = accent().CGColor; _outline.lineWidth = 2; _outline.lineDashPattern = @[@6,@4];
        _handle.fillColor = accent().CGColor; _handle.strokeColor = ink(0x071018,1).CGColor; _handle.lineWidth = 2;
        _guides.fillColor = nil; _guides.strokeColor = ink(0x69efcc,.6).CGColor; _guides.lineWidth = 1;
        for (CALayer *l in @[_guides,_outline,_handle]) { l.zPosition = 10; [self.layer addSublayer:l]; }
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _outline.hidden = _handle.hidden = !_chosen;
    if (!_chosen || !_doing) _guides.path = nil;
    if (_chosen) {
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(_chosen.frame,-4,-4) cornerRadius:MIN(20,_chosen.frame.size.height*.28+4)];
        if (_chosen->group) [path appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectInset(around([self withGroup:_chosen]),-9,-9) cornerRadius:20]];
        _outline.path = path.CGPath;
        CGPoint c = [self corner];
        _handle.path = [UIBezierPath bezierPathWithOvalInRect:box(c.x-1,c.y-1,16,16)].CGPath;
    }
    [CATransaction commit];
}
- (void)choose:(DeckItem *)i {
    if (i == _chosen) return;
    DeckItem *before = _chosen;
    _chosen = i;
    if (before) [self name:before];
    if (i) [self name:i];
    [self outline];
    [self makeTools];
}
- (void)unchoose { [self choose:nil]; }
- (void)grab:(CGPoint)at {
    _doing = 0;
    if ([self onHandle:at]) _doing = 2;
    else {
        [self choose:[self itemAt:at]];
        if (!_chosen) return;
        _doing = 1;
    }
    _from = _chosen.frame;
    Spot s = [self spotOf:_chosen];
    _was = CGSizeMake(s.w,s.h);
    _grab = at;
    [self tap:.5];
}
- (void)free:(DeckItem *)i {                    // it stays where it is seen now, whatever placed it there
    Spot s = [self spotOf:i];
    s.known = YES; s.edges = NO;
    s.x = (i.center.x-_safe.origin.x)/_safe.size.width; s.y = (i.center.y-_safe.origin.y)/_safe.size.height;
    i->spots[[self narrow]] = s;
}
- (void)shift:(NSArray<DeckItem *> *)items by:(CGPoint)d {
    CGRect all = around(items), room = CGRectInset(_safe,2,2);
    d.x = MIN(MAX(d.x,CGRectGetMinX(room)-CGRectGetMinX(all)),CGRectGetMaxX(room)-CGRectGetMaxX(all));
    d.y = MIN(MAX(d.y,CGRectGetMinY(room)-CGRectGetMinY(all)),CGRectGetMaxY(room)-CGRectGetMaxY(all));
    // Sizes first: on a screen it was not arranged for, the first of a group to get a place would take the others along.
    for (DeckItem *i in items) i.center = CGPointMake(i.center.x+d.x,i.center.y+d.y);
    for (DeckItem *i in items) [self free:i];
    [self outline];
}
// How far an edge or the middle is from lining up with another control's, or from standing beside it.
static CGFloat snap(CGFloat low, CGFloat high, CGFloat olow, CGFloat ohigh, CGFloat best, CGFloat *line) {
    CGFloat pairs[][2] = {{low,olow},{high,ohigh},{(low+high)/2,(olow+ohigh)/2},{low,ohigh+4},{high,olow-4}};
    for (int i=0; i<5; i++) { CGFloat d = pairs[i][1]-pairs[i][0]; if (fabs(d) < fabs(best)) { best = d; *line = pairs[i][1]; } }
    return best;
}
- (void)drag:(CGPoint)at {
    if (!_chosen || !_doing || _safe.size.width < 1) return;
    CGFloat u = [self unit];
    if (_doing == 2) {                          // the corner follows the finger, a quarter of a key at a time
        BOOL pad = _chosen->kind == DeckPad;
        CGFloat w = (_from.size.width+4+at.x-_grab.x)/u, h = (_from.size.height+4+at.y-_grab.y)/u;
        CGFloat wide = (CGRectGetMaxX(_safe)-2-_from.origin.x+4)/u, high = (CGRectGetMaxY(_safe)-2-_from.origin.y+4)/u;
        Spot s = [self spotOf:_chosen];
        // A side that was not pulled at keeps its size, which need not be a round one.
        if (fabs(at.x-_grab.x) < u/8) w = _was.width; else w = MIN(MAX(round(w*4)/4,pad ? 2 : .75),MIN(most,wide));
        if (fabs(at.y-_grab.y) < u/8) h = _was.height; else h = MIN(MAX(round(h*4)/4,pad ? 1.5 : .75),MIN(most,high));
        if (s.w == w && s.h == h) return;
        [self tap:.3];
        _chosen.bounds = CGRectMake(0,0,w*u-4,h*u-4);
        _chosen.center = CGPointMake(_from.origin.x+(w*u-4)/2,_from.origin.y+(h*u-4)/2);
        [self free:_chosen];
        _chosen->spots[[self narrow]].w = w; _chosen->spots[[self narrow]].h = h;
        _size.value = [self sizeValue];
        [self outline];
        return;
    }
    if (hypot(at.x-_grab.x,at.y-_grab.y) < 4 && CGRectEqualToRect(_chosen.frame,_from)) return;           // a tap chooses and moves nothing
    NSArray<DeckItem *> *mine = [self withGroup:_chosen];
    CGRect to = CGRectOffset(_from,at.x-_grab.x,at.y-_grab.y);
    CGFloat dx = 6, dy = 6, lineX = 0, lineY = 0;
    for (DeckItem *o in _items) {               // only neighbours: something far away would pull at every step
        CGRect r = o.frame;
        if ([mine containsObject:o]) continue;
        if (CGRectGetMinY(r)-u < CGRectGetMaxY(to) && CGRectGetMaxY(r)+u > CGRectGetMinY(to)) dx = snap(CGRectGetMinX(to),CGRectGetMaxX(to),CGRectGetMinX(r),CGRectGetMaxX(r),dx,&lineX);
        if (CGRectGetMinX(r)-u < CGRectGetMaxX(to) && CGRectGetMaxX(r)+u > CGRectGetMinX(to)) dy = snap(CGRectGetMinY(to),CGRectGetMaxY(to),CGRectGetMinY(r),CGRectGetMaxY(r),dy,&lineY);
    }
    BOOL sx = dx < 6, sy = dy < 6, had = _guides.path != nil;
    if (sx) to.origin.x += dx;
    if (sy) to.origin.y += dy;
    [self shift:mine by:CGPointMake(to.origin.x-_chosen.frame.origin.x,to.origin.y-_chosen.frame.origin.y)];
    UIBezierPath *guides = [UIBezierPath bezierPath];
    if (sx) { [guides moveToPoint:CGPointMake(lineX,CGRectGetMinY(to)-u)]; [guides addLineToPoint:CGPointMake(lineX,CGRectGetMaxY(to)+u)]; }
    if (sy) { [guides moveToPoint:CGPointMake(CGRectGetMinX(to)-u,lineY)]; [guides addLineToPoint:CGPointMake(CGRectGetMaxX(to)+u,lineY)]; }
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _guides.path = sx || sy ? guides.CGPath : nil;
    [CATransaction commit];
    if ((sx || sy) && !had) [self tap:.4];
}
- (void)drop { _doing = 0; [self outline]; [self keep]; }

// ---- The chosen control's name, options and sizes, for the touch pad's bar
- (UIButton *)small:(NSString *)title icon:(NSString *)icon spoken:(NSString *)spoken on:(BOOL)on action:(SEL)action {
    UIButtonConfiguration *look = on ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
    look.title = title;
    if (icon) look.image = symbol(icon,13);
    look.buttonSize = UIButtonConfigurationSizeSmall;
    look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    if (on) look.baseBackgroundColor = accent();
    look.baseForegroundColor = on ? ink(0x071018,1) : UIColor.whiteColor;
    UIButton *b = [UIButton buttonWithConfiguration:look primaryAction:nil];
    b.preferredBehavioralStyle = UIBehavioralStylePad;
    if (action) [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    b.accessibilityLabel = spoken;
    [b setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [b setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return b;
}
- (UISlider *)slider:(NSString *)spoken from:(NSString *)less to:(NSString *)more low:(float)low high:(float)high value:(float)value action:(SEL)action {
    UISlider *s = [UISlider new];
    s.preferredBehavioralStyle = UIBehavioralStylePad;      // a Mac app's own slider takes no colors, and throws
    s.minimumValue = low; s.maximumValue = high; s.value = value;
    s.minimumTrackTintColor = accent();
    s.accessibilityLabel = spoken;
    s.minimumValueImage = [symbol(less,13) imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    s.maximumValueImage = [symbol(more,13) imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
    [s addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [s addTarget:self action:@selector(drop) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return s;
}
- (float)sizeValue { return log([self spotOf:_chosen].h); }            // each step of the slider is the same part larger
- (void)makeTools {
    _tools = nil; _size = nil;
    DeckItem *i = _chosen;
    if (i) {
        BOOL pad = i->kind == DeckPad;
        UILabel *name = [UILabel new];
        name.text = [i title];
        name.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        name.textColor = UIColor.whiteColor;
        name.adjustsFontSizeToFitWidth = YES; name.minimumScaleFactor = .7;
        [name setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        NSMutableArray *top = [NSMutableArray arrayWithObject:name];
        if (!pad && i.code > 0) {
            UIButton *b = [self small:@"Toggle" icon:nil spoken:@"Stays down until tapped again" on:i->toggle action:@selector(flipToggle)];
            if (i->toggle) b.accessibilityTraits |= UIAccessibilityTraitSelected;
            [top addObject:b];
        }
        if (pad || i->group) {
            UIButton *b = [self small:nil icon:@"ellipsis" spoken:@"Options" on:NO action:nil];
            b.menu = [self menu]; b.showsMenuAsPrimaryAction = YES;
            [top addObject:b];
        }
        [top addObject:[self small:nil icon:@"trash" spoken:@"Remove" on:NO action:@selector(removeChosen)]];
        UIStackView *first = [[UIStackView alloc] initWithArrangedSubviews:top];
        first.spacing = 6; first.alignment = UIStackViewAlignmentCenter;
        _size = [self slider:@"Size" from:@"minus.magnifyingglass" to:@"plus.magnifyingglass" low:log(pad ? 1.5 : .75) high:log(pad ? 8 : 3) value:[self sizeValue] action:@selector(sized)];
        NSMutableArray *lines = [NSMutableArray arrayWithObjects:first,_size,nil];
        if (pad) [lines addObject:[self slider:@"Pointer speed" from:@"tortoise.fill" to:@"hare.fill" low:log(slowest) high:log(fastest) value:log(i->speed) action:@selector(speed:)]];
        UIStackView *all = [[UIStackView alloc] initWithArrangedSubviews:lines];
        all.axis = UILayoutConstraintAxisVertical; all.spacing = 8; all.distribution = UIStackViewDistributionFillEqually;
        all.frame = CGRectMake(0,0,272,pad ? 112 : 72);
        _tools = all;
    }
    if (_chose) _chose();
}
- (UIMenu *)menu {
    DeckItem *i = _chosen;
    __weak typeof(self) weak = self;
    UIAction *(^act)(NSString *, NSString *, BOOL, void (^)(void)) = ^(NSString *title, NSString *more, BOOL on, void (^does)(void)) {
        UIAction *a = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *x) {
            does(); [i setNeedsDisplay]; [weak keep]; [weak outline]; [weak makeTools];
        }];
        a.subtitle = more; a.state = on ? UIMenuElementStateOn : UIMenuElementStateOff;
        return a;
    };
    NSMutableArray *all = [NSMutableArray array];
    if (i->kind == DeckPad) {
        [all addObject:act(@"Tap to Click",@"Two fingers: right click",i->taps,^{ i->taps = !i->taps; })];
        [all addObject:act(@"Hold to Drag",@"Not while the game turns the view",i->holds,^{ i->holds = !i->holds; })];
        [all addObject:act(@"Show Pointer",@"An arrow, where the game has none",i->arrow,^{ i->arrow = !i->arrow; })];
        [all addObject:[UIMenu menuWithTitle:@"Buttons Along the Edge" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[
            act(@"No Buttons",nil,!i->zones,^{ i->zones = 0; }), act(@"Left and Right",nil,i->zones == 2,^{ i->zones = 2; }),
            act(@"Left, Middle and Right",nil,i->zones == 3,^{ i->zones = 3; })]]];
    }
    if (i->group) {
        [all addObject:act(@"Move Each by Itself",nil,NO,^{ for (DeckItem *o in [weak withGroup:i]) o->group = 0; })];
        UIAction *gone = [UIAction actionWithTitle:@"Remove All of Them" image:nil identifier:nil handler:^(UIAction *x) { [weak removeItems:[weak withGroup:i]]; }];
        gone.attributes = UIMenuElementAttributesDestructive;
        [all addObject:gone];
    }
    return [UIMenu menuWithChildren:all];
}
- (void)flipToggle { _chosen->toggle = !_chosen->toggle; [_chosen setNeedsDisplay]; [self keep]; [self makeTools]; }
- (void)speed:(UISlider *)s { if (_chosen) _chosen->speed = MIN(MAX(exp(s.value),slowest),fastest); }
- (void)sized { [self scaleTo:exp(_size.value)]; }
- (void)scaleTo:(CGFloat)h {                    // a group grows from its middle, all of it
    if (!_chosen || _safe.size.width < 1) return;
    CGFloat by = h/[self spotOf:_chosen].h, u = [self unit];
    NSArray<DeckItem *> *mine = [self withGroup:_chosen];
    for (DeckItem *i in mine) { Spot s = [self spotOf:i]; by = MIN(MAX(by,least/MIN(s.w,s.h)),most/MAX(s.w,s.h)); }
    CGRect all = around(mine), room = CGRectInset(_safe,2,2);
    by = MIN(by,MIN(room.size.width/all.size.width,room.size.height/all.size.height));
    CGPoint c = CGPointMake(CGRectGetMidX(all),CGRectGetMidY(all));
    [self shift:mine by:CGPointZero];           // each has a place on this screen now
    for (DeckItem *i in mine) {
        Spot *s = &i->spots[[self narrow]];
        s->w *= by; s->h *= by;
        i.bounds = CGRectMake(0,0,s->w*u-4,s->h*u-4);
        i.center = CGPointMake(c.x+(i.center.x-c.x)*by,c.y+(i.center.y-c.y)*by);
    }
    [self shift:mine by:CGPointZero];           // back inside the screen
}
- (void)removeChosen { if (_chosen) [self removeItems:@[_chosen]]; }
- (void)removeItems:(NSArray<DeckItem *> *)items {
    [self releaseAll];
    if (_chosen && [items containsObject:_chosen]) [self choose:nil];
    for (DeckItem *i in items) { [i removeFromSuperview]; [_items removeObject:i]; }
    [self outline]; [self keep];
}
- (NSArray<DeckItem *> *)all:(DeckKind)kind key:(const Key *)key {
    NSMutableArray *all = [NSMutableArray array];
    for (DeckItem *i in _items) if (i->kind == kind && i->key == key) [all addObject:i];
    return all;
}
// The free place nearest to where such a control is usually wanted.
- (CGPoint)roomFor:(CGSize)size near:(CGPoint)want {
    CGRect room = CGRectInset(_safe,2,2);
    CGPoint best = want;
    CGFloat far = CGFLOAT_MAX;
    NSArray<NSValue *> *others = _taken ? _taken() : nil;
    for (CGFloat y=CGRectGetMinY(room)+size.height/2; y<=CGRectGetMaxY(room)-size.height/2; y+=8)
        for (CGFloat x=CGRectGetMinX(room)+size.width/2; x<=CGRectGetMaxX(room)-size.width/2; x+=8) {
            CGFloat d = hypot(x-want.x,y-want.y);
            CGRect r = CGRectInset(box(x,y,size.width,size.height),-3,-3);
            if (d >= far || (!CGRectIsNull(_avoid) && CGRectIntersectsRect(r,_avoid))) continue;
            BOOL taken = NO;
            for (DeckItem *o in _items) taken |= CGRectIntersectsRect(r,o.frame);
            for (NSValue *o in others) taken |= CGRectIntersectsRect(r,o.CGRectValue);
            if (!taken) { best = CGPointMake(x,y); far = d; }
        }
    return best;
}
- (BOOL)clear:(CGRect)rect {
    for (DeckItem *i in _items) if (CGRectIntersectsRect(rect,i.frame)) return NO;
    return YES;
}
// What has a place for the other way to hold the screen only gives way to anything. What was put here is moved if a button
// hides a quarter of it, which is so on a screen of another size: it may well be close to one on purpose, or on the trackpad.
- (void)giveWay {
    BOOL n = [self narrow];
    NSArray<NSValue *> *others = _taken ? _taken() : nil, *solid = _solid && !_editing ? _solid() : nil;
    NSMutableSet *seen = [NSMutableSet set];
    for (DeckItem *i in _items.copy) if (![seen containsObject:i]) {
        BOOL known = i->spots[n].known;
        if (known && i->kind == DeckPad) continue;
        NSMutableArray<DeckItem *> *some = [NSMutableArray array];       // a group stays one
        CGRect all = CGRectNull;
        for (DeckItem *o in _items) if (o == i || (i->group && o->group == i->group && o->spots[n].known == known)) { [some addObject:o]; all = CGRectUnion(all,o.frame); }
        [seen addObjectsFromArray:some];
        BOOL clash = NO;
        if (!known) for (NSValue *o in others) clash |= CGRectIntersectsRect(all,o.CGRectValue);
        else for (DeckItem *o in some) for (NSValue *v in solid) {
            CGRect hidden = CGRectIntersection(o.frame,v.CGRectValue);
            clash |= !CGRectIsEmpty(hidden) && hidden.size.width*hidden.size.height > o.bounds.size.width*o.bounds.size.height/4;
        }
        if (!clash) continue;
        for (DeckItem *o in some) [_items removeObject:o];               // not in the way of themselves
        CGPoint was = CGPointMake(CGRectGetMidX(all),CGRectGetMidY(all)), to = [self roomFor:all.size near:was];
        for (DeckItem *o in some) {
            [_items addObject:o];
            o.center = CGPointMake(o.center.x+to.x-was.x,o.center.y+to.y-was.y);
            if (_editing) { Spot s = [self spotOf:o]; o->spots[n] = [self spotAt:o.center w:s.w h:s.h]; }
        }
    }
    [self outline];
}
- (Spot)spotAt:(CGPoint)c w:(CGFloat)w h:(CGFloat)h {
    return (Spot){YES,NO,NO,NO,(c.x-_safe.origin.x)/MAX(1,_safe.size.width),(c.y-_safe.origin.y)/MAX(1,_safe.size.height),w,h};
}
- (DeckItem *)addKind:(DeckKind)kind key:(const Key *)key {
    if (_items.count >= MostItems) return nil;
    DeckItem *i = itemNew(kind,key);
    CGSize s = usualSize(i);
    CGFloat u = [self unit];
    CGPoint want = kind == DeckPad ? CGPointMake(CGRectGetMaxX(_safe),CGRectGetMaxY(_safe)) :
        CGPointMake(_safe.origin.x+_safe.size.width*(kind == DeckMouse ? .6 : .32),_safe.origin.y+_safe.size.height*.62);
    i->spots[[self narrow]] = [self spotAt:[self roomFor:CGSizeMake(s.width*u-4,s.height*u-4) near:want] w:s.width h:s.height];
    [self adopt:i];
    [self tap:.5]; [self show]; [self choose:i]; [self keep];
    return i;
}
- (void)addCluster:(NSArray<NSString *> *)names {           // the first above the third, as on a keyboard
    if (_items.count+names.count > MostItems) return;
    // Those that are there already join: two of the same would only be in the way.
    int group = 1;
    for (DeckItem *i in _items) group = MAX(group,i->group+1);
    NSMutableArray *old = [NSMutableArray array];
    for (NSString *name in names) [old addObjectsFromArray:[self all:DeckKey key:find(keys,Keys,name)]];
    for (DeckItem *i in old) { [i removeFromSuperview]; [_items removeObject:i]; }
    CGFloat u = [self unit];
    CGPoint c = [self roomFor:CGSizeMake(3*u-4,2*u-4) near:CGPointMake(CGRectGetMinX(_safe)+2.2*u,CGRectGetMaxY(_safe)-2.4*u)];
    static const CGFloat at[4][2] = {{0,-.5},{-1,.5},{0,.5},{1,.5}};
    DeckItem *i = nil;
    for (int n=0; n<4; n++) {
        i = itemNew(DeckKey,find(keys,Keys,names[n]));
        i->group = group;
        i->spots[[self narrow]] = [self spotAt:CGPointMake(c.x+at[n][0]*u,c.y+at[n][1]*u) w:1 h:1];
        [self adopt:i];
    }
    [self tap:.5]; [self show]; [self choose:i]; [self keep];
}
- (void)addFrom:(UIViewController *)over {
    DeckPicker *picker = [DeckPicker new];
    picker.deck = self;
    UINavigationController *sheet = [[UINavigationController alloc] initWithRootViewController:picker];
    sheet.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    sheet.view.tintColor = accent();
    [over presentViewController:sheet animated:YES completion:nil];
}

// ---- Decks to start from. Places are in units from the edges, so they keep their shape on a phone and on an iPad.
+ (NSArray<NSString *> *)presets { return @[@"mouse",@"wasd",@"both"]; }
+ (BOOL)hasPad:(NSString *)preset { return [preset isEqual:@"both"]; }
+ (NSString *)titleOf:(NSString *)preset {
    return @{@"mouse":@"Trackpad",@"wasd":@"Trackpad and WASD",@"both":@"Gamepad and Keys"}[preset] ?: preset;
}
static NSDictionary *put(NSString *h, double x, NSString *v, double y, double w, double tall) { return @{h:@(x),v:@(y),@"w":@(w),@"h":@(tall)}; }
static NSDictionary *one(NSString *type, NSString *key, NSDictionary *wide, NSDictionary *narrow) {
    return key ? @{@"type":type,@"key":key,@"wide":wide,@"narrow":narrow} : @{@"type":type,@"wide":wide,@"narrow":narrow};
}
+ (NSDictionary *)preset:(NSString *)name {
    NSString *const L = @"left", *const R = @"right", *const B = @"bottom", *const T = @"top";
    NSArray *items = nil;
    if ([name isEqual:@"mouse"]) items = @[
        one(@"pad",nil,put(R,3.1,B,2.2,5.8,4),put(L,4.45,B,4.2,8.4,4.4)),
        one(@"mouse",@"Left",put(L,1.1,B,1.1,1.7,1.7),put(L,1.25,B,1.05,1.9,1.5)),
        one(@"mouse",@"Right",put(L,2.9,B,1.1,1.7,1.7),put(L,3.25,B,1.05,1.9,1.5)),
        one(@"mouse",@"Wheel Up",put(L,.9,B,3.7,1.2,1.2),put(L,5.7,B,1.05,1.3,1.3)),
        one(@"mouse",@"Wheel Down",put(L,.9,B,2.5,1.2,1.2),put(L,7.1,B,1.05,1.3,1.3))];
    if ([name isEqual:@"wasd"]) {
        NSMutableArray *all = [NSMutableArray arrayWithArray:@[
            one(@"pad",nil,put(R,3,B,2.15,5.6,3.8),put(L,4.45,B,5.6,8.4,3.8)),
            one(@"mouse",@"Left",put(R,6.6,B,2.9,1.4,1.4),put(R,2.45,B,2.4,1.5,1.5)),
            one(@"mouse",@"Right",put(R,6.6,B,1.4,1.4,1.4),put(R,.95,B,2.4,1.5,1.5)),
            one(@"key",@"Shift",put(L,1,B,.75,1.5,1),put(L,1,B,.75,1.5,1)),
            one(@"key",@"Space",put(L,3.1,B,.75,2.6,1),put(L,3.1,B,.75,2.6,1)),
            one(@"key",@"E",put(L,4.3,B,2.85,1,1),put(R,2.2,B,.95,1.1,1.1)),
            one(@"key",@"R",put(L,4.3,B,1.85,1,1),put(R,.95,B,.95,1.1,1.1)),
            one(@"key",@"Esc",put(L,.75,T,.75,1,1),put(L,.75,B,8.1,1,1))]];
        static const double k[4][2] = {{1.75,2.85},{.75,1.85},{1.75,1.85},{2.75,1.85}};
        for (int i=0; i<4; i++) {
            NSMutableDictionary *d = [one(@"key",@[@"W",@"A",@"S",@"D"][i],put(L,k[i][0],B,k[i][1],1,1),put(L,k[i][0],B,k[i][1],1,1)) mutableCopy];
            d[@"group"] = @1;
            [all addObject:d];
        }
        items = all;
    }
    // Above the stick and above A, B, X and Y, where a thumb gets to them from the control below, and under the shoulder buttons.
    if ([name isEqual:@"both"]) items = @[
        one(@"key",@"Esc",put(L,1.3,B,5.3,1,1),put(L,1.3,B,6.4,1,1)),
        one(@"key",@"Tab",put(L,2.4,B,5.3,1,1),put(L,2.4,B,6.4,1,1)),
        one(@"key",@"T",put(R,2.4,B,5.3,1,1),put(R,2.4,B,6.4,1,1)),
        one(@"key",@"G",put(R,1.3,B,5.3,1,1),put(R,1.3,B,6.4,1,1))];
    if (!items) return nil;
    NSMutableArray *full = [NSMutableArray array];          // as a deck writes it, so that one that was only looked at is no change
    for (id d in items) [full addObject:itemTo(itemFrom(d))];
    return @{@"version":@1,@"items":full};
}
@end
