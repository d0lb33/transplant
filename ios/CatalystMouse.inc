/* All UIKit and GameController callbacks here are on the main queue. */
#import <GameController/GameController.h>
#import <objc/message.h>
#if TARGET_OS_MACCATALYST
#include "../w64/mac_place.h"
#endif
#ifdef DAISY_TOUCH_CONTROLLER
extern int daisy_covered(void);
#endif
static BOOL mouseActive, mouseLock, mouseHidden, mouseFreed, middleIsDown, mouseHeld, mouseMoves, gcLeft, gcRight;
static uint32_t focusWindow;
static CFTimeInterval lastGameMotion;
static unsigned mouseGeneration;
extern UIView *pe2_hwnd_view(uint32_t h);
static bool pointerLocked(void);
static BOOL mouseReaches(void);
/* On a Mac UIKit can call the app active while another app is in front. */
static BOOL appInFront(void) {
#if TARGET_OS_MACCATALYST
    id app=[NSClassFromString(@"NSApplication") valueForKey:@"sharedApplication"];
    if (app) return [[app valueForKey:@"isActive"] boolValue];
#endif
    return UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
}
static BOOL mouseIsLocked(void) {
    return g_root_view.window.windowScene.pointerLockState.isLocked;
}
/* A finger can still point at things while DirectInput or raw input has the mouse. */
static bool relativeMouse(void) {
    pthread_mutex_lock(&g_qlock);
    g_seen.hidden = cursorHidden(g_cursor_show_count);
    bool locked = pointer_mouse_lock(&g_seen, raw_enabled);
    pthread_mutex_unlock(&g_qlock);
    return pe2_mouse_captured || locked;
}
BOOL pe2_ios_wants_mouse_lock(void) { return mouseLock; }
#if TARGET_OS_MACCATALYST
/* the Mac's pointer goes where the program has its own (w64/mac_place.h) */
static void pointerBack(void) {
    if (!appInFront() || !g_root_view.window.isKeyWindow || !mouseReaches()) return;
    pthread_mutex_lock(&g_qlock);
    CGPoint p=CGPointMake(g_cursor_x,g_cursor_y);
    pthread_mutex_unlock(&g_qlock);
    UIView *v=pe2_hwnd_view(pointerWindow);
    if (v) mac_put(v,p);
}
/* SetCursorPos, from any thread. While the mouse is held the place counts once it is let go. */
static void pointerSet(int32_t x,int32_t y) {
    static _Atomic int last;
    int n=++last;
    dispatch_async(dispatch_get_main_queue(),^{
        if (n!=last || mouseHeld) return;
        pthread_mutex_lock(&g_qlock);
        g_cursor_x=x; g_cursor_y=y;
        pthread_mutex_unlock(&g_qlock);
        pointerBack();
    });
}
#endif
/* macOS does not lock the pointer for an app in a window. There the app holds it itself: still, over the game, so
   that clicks still reach it, and apart from the mouse, whose movement watchMac reads. Until there is some the pointer
   stays free. macOS frees it when the app ends. */
static void holdMouse(void) {
#if TARGET_OS_MACCATALYST
    BOOL want=mouseLock && mouseMoves && appInFront() && !mouseIsLocked();
    if (want==mouseHeld) return;
    if (want && !mac_take(pe2_hwnd_view(pointerWindow))) return;
    if (!want) pointerBack();
    mouseHeld=want;
    CGAssociateMouseAndMouseCursorPosition(!want);
    /* No pointer interaction is asked for its style while the pointer stands still. AppKit counts these, so one for one. */
    ((void (*)(id,SEL))objc_msgSend)(NSClassFromString(@"NSCursor"),NSSelectorFromString(want?@"hide":@"unhide"));
    if(getenv("PE2_TRACE_MOUSE")) fprintf(stderr,"mouse: held=%d\n",mouseHeld);
#endif
}
static void lockedButton(BOOL right,BOOL down) {
    BOOL *state=right?&gcRight:&gcLeft;
    if (*state==down || (down && (!mouseLock || !mouseIsLocked()))) return;
    *state=down;
    updatePointer(pointerWindow,CGPointMake(g_cursor_x,g_cursor_y),
                  right?(down?WM_RBUTTONDOWN:WM_RBUTTONUP):(down?WM_LBUTTONDOWN:WM_LBUTTONUP));
}
static BOOL mouseReaches(void) {
#ifdef DAISY_TOUCH_CONTROLLER
    if (daisy_covered()) return NO;
#endif
    return mouseActive && pointerWindow && !mouseFreed;
}
/* AppKit, UIKit and GameController can all report the same press, so only a change counts. */
static void middleButton(BOOL down) {
    if (middleIsDown==down || (down && !mouseReaches())) return;
    middleIsDown=down;
    updatePointer(pointerWindow,CGPointMake(g_cursor_x,g_cursor_y),down?WM_MBUTTONDOWN:WM_MBUTTONUP);
}
/* Windows counts a wheel in notches, and a click of a slow wheel can arrive as a tenth of one: it is a whole one. */
static void wheelClicked(double lines) {
    if (lines && mouseReaches()) turnWheel(pointerWindow,(int)(lines>0?ceil(lines):floor(lines)));
}
/* A trackpad's movement is in points. 40 make a notch, and a movement that ends with none sent is one. */
static void scrolled(double points,BOOL begins,BOOL ends) {
    static double left,all; static BOOL sent;
    if (begins) { left=all=0; sent=NO; }
    left+=points; all+=points;
    int n=(int)(left/40);
    left-=n*40;
    if (!n && ends && !sent && all) n=all>0?1:-1;
    if (n) { sent=YES; if (mouseReaches()) turnWheel(pointerWindow,n); }
}
/* A line of text over the game that goes away by itself and takes no clicks. */
static void mouseNotice(NSString *text) {
    static __weak UILabel *shown;
    UIWindow *window=g_root_view.window;
    if (!window) return;
    [shown removeFromSuperview];
    UILabel *l=[UILabel new];
    l.text=text; l.numberOfLines=0; l.textAlignment=NSTextAlignmentCenter;
    l.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    l.textColor=UIColor.whiteColor; l.backgroundColor=[UIColor colorWithWhite:0 alpha:.75];
    l.layer.cornerRadius=12; l.clipsToBounds=YES;
    CGSize s=[l sizeThatFits:CGSizeMake(window.bounds.size.width-80,CGFLOAT_MAX)];
    l.frame=CGRectMake((window.bounds.size.width-s.width-32)/2,window.safeAreaInsets.top+24,s.width+32,s.height+20);
    l.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin;
    [window addSubview:l];
    shown=l;
    [UIView animateWithDuration:.4 delay:5 options:0 animations:^{l.alpha=0;} completion:^(BOOL done){[l removeFromSuperview];}];
}
static void mouseHint(void) {                       /* in the first three runs in which a game takes the mouse */
    static BOOL said;
    if (said || !GCKeyboard.coalescedKeyboard) return;
    said=YES;
    NSUserDefaults *d=NSUserDefaults.standardUserDefaults;
    NSInteger n=[d integerForKey:@"DaisyMouseHints"];
    if (n>=3) return;
    [d setInteger:n+1 forKey:@"DaisyMouseHints"];
    mouseNotice(@"Control+Command frees the mouse. Command+comma opens settings.");
}
static void applyMouseMode(void);
/* The person's way out, whatever the game asks for. A click on the game, or the same keys, give the mouse back. */
static void freeMouse(BOOL on) {
    if (mouseFreed==on || (on && !mouseLock)) return;
    mouseFreed=on;
    if (on) middleButton(NO);
    applyMouseMode();
    if (!on) return;
    mouseNotice(@"The mouse is free. Click the game to give it back.");
    [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyMouseFreed" object:nil];
}
/* Control and Command together, let go with no other key between: Control+Command+F and the like stay the system's. */
static BOOL chordHeld, chordAlone;
static void chordKeys(BOOL control,BOOL command) {
    if (control && command) { if (!chordHeld) chordHeld=chordAlone=YES; return; }
    BOOL now=chordAlone;
    chordHeld=chordAlone=NO;
    if (now) freeMouse(!mouseFreed);
}
static void openSettings(void) { [NSNotificationCenter.defaultCenter postNotificationName:@"DaisyOpenSettings" object:nil]; }
#if !TARGET_OS_MACCATALYST
/* An iPad's keyboard. On a Mac watchMac sees the keys. YES: the key is not the game's. */
static BOOL mouseKey(UIKey *k,BOOL down) {
    static BOOL control,command;
    switch (k.keyCode) {
        case UIKeyboardHIDUsageKeyboardLeftControl: case UIKeyboardHIDUsageKeyboardRightControl: control=down; break;
        case UIKeyboardHIDUsageKeyboardLeftGUI: case UIKeyboardHIDUsageKeyboardRightGUI: command=down; break;
        default:
            if (!down) return NO;
            chordAlone=NO;
            if (![k.charactersIgnoringModifiers isEqual:@","] || !(k.modifierFlags&UIKeyModifierCommand)) return NO;
            openSettings();
            return YES;
    }
    chordKeys(control,command);
    return NO;
}
#endif
static void applyMouseMode(void) {
    if (mouseFreed && !relativeMouse()) mouseFreed=NO;      /* the game let go of it too */
    BOOL next=!mouseFreed && mouseActive && pointerWindow && relativeMouse() && GCMouse.mice.count>0;
#ifdef DAISY_TOUCH_CONTROLLER
    if (daisy_covered()) next=NO;
#endif
    pthread_mutex_lock(&g_qlock);
    BOOL hidden=!mouseFreed && cursorHidden(g_cursor_show_count);
    pthread_mutex_unlock(&g_qlock);
    BOOL restyle=next!=mouseLock || hidden!=mouseHidden;
    BOOL same=next==mouseLock;
    mouseLock=next; mouseHidden=hidden;
    if (restyle) for (id<UIInteraction> i in pe2_hwnd_view(pointerWindow).interactions)
        if ([i isKindOfClass:UIPointerInteraction.class]) [(UIPointerInteraction *)i invalidate];
    if (same) { holdMouse(); return; }
    mouseGeneration++;
    lastGameMotion=0;
    if (!next) { lockedButton(NO,NO);lockedButton(YES,NO); }
    else mouseHint();
    [g_root_view.window.rootViewController setNeedsUpdateOfPrefersPointerLocked];
    holdMouse();
    if(getenv("PE2_TRACE_MOUSE")) fprintf(stderr,"mouse: requested lock=%d, system lock=%d\n",mouseLock,mouseIsLocked());
}
static void requestMouseMode(void) {
    dispatch_async(dispatch_get_main_queue(), ^{applyMouseMode();});
}
static void gameMoved(double x,double y) {
    if (!x && !y) return;
    if (!mouseMoves) { mouseMoves=YES; holdMouse(); }
    if (!mouseLock) return;
    lastGameMotion=CACurrentMediaTime();
    turnPointer(pointerWindow,x,y);
}
#if TARGET_OS_MACCATALYST
/* GameController reported no movement at all while the Mac was used over a remote desktop. AppKit's events have it however it
   was made, also while the pointer is held. The first one after a warp has the warp's distance in it as well. */
static void watchMac(void) {
    id (^seen)(id)=^id(id e) {
        if (pe2_over) return e;     // a launcher that has ended
        int type=[[e valueForKey:@"type"] intValue];
        if (type==10 || type==12) {                                  /* a key down, a modifier key */
            unsigned long keys=[[e valueForKey:@"modifierFlags"] unsignedLongValue];
            BOOL control=(keys>>18)&1, command=(keys>>20)&1;
            if (type==12) { chordKeys(control,command); return e; }
            chordAlone=NO;
            if (!command || control || (keys>>17&1) || (keys>>19&1) || ![[e valueForKey:@"charactersIgnoringModifiers"] isEqual:@","]) return e;
            if (![[e valueForKey:@"isARepeat"] boolValue]) openSettings();
            return nil;
        }
        if (type==25 || type==26) {                                  /* another button down, up */
            if ([[e valueForKey:@"buttonNumber"] intValue]==2) middleButton(type==25);
        } else if (type==22) {                                       /* the wheel */
            double y=[[e valueForKey:@"scrollingDeltaY"] doubleValue];
            unsigned phase=[[e valueForKey:@"phase"] unsignedIntValue];
            if (![[e valueForKey:@"hasPreciseScrollingDeltas"] boolValue]) wheelClicked(y);
            else if (![[e valueForKey:@"momentumPhase"] unsignedIntValue]) scrolled(y,phase&1,phase&8);   /* not what follows after the fingers left */
        } else if (!mac_first([[e valueForKey:@"timestamp"] doubleValue])) gameMoved([[e valueForKey:@"deltaX"] doubleValue],[[e valueForKey:@"deltaY"] doubleValue]);
        return e;
    };
    unsigned long long moves=1ull<<5|1ull<<6|1ull<<7|1ull<<27|       /* moved, or dragged with the left, right or another button */
                             1ull<<22|1ull<<25|1ull<<26|1ull<<10|1ull<<12;
    ((id (*)(id,SEL,unsigned long long,id))objc_msgSend)(NSClassFromString(@"NSEvent"),
        NSSelectorFromString(@"addLocalMonitorForEventsMatchingMask:handler:"),moves,seen);
}
#endif
static void gameMouseFound(GCMouse *m) {
    m.handlerQueue=dispatch_get_main_queue();
    GCMouseInput *in=m.mouseInput;
#if !TARGET_OS_MACCATALYST
    in.mouseMovedHandler=^(GCMouseInput *sender,float x,float y){gameMoved(x,-y);};
    in.middleButton.pressedChangedHandler=^(GCControllerButtonInput *button,float value,BOOL down){if(!down || mouseIsLocked()) middleButton(down);};
    /* The first axis is the wheel up and down, less than 0 for up. */
    in.scroll.valueChangedHandler=^(GCControllerDirectionPad *pad,float x,float y){if(mouseIsLocked()) wheelClicked(-x);};
#endif
    in.leftButton.pressedChangedHandler=^(GCControllerButtonInput *button,float value,BOOL down){lockedButton(NO,down);};
    in.rightButton.pressedChangedHandler=^(GCControllerButtonInput *button,float value,BOOL down){lockedButton(YES,down);};
}
static void mouseFocus(BOOL active) {
    mouseActive=active;
    if (!active) { middleButton(NO); chordHeld=chordAlone=NO; }
    uint32_t next=active?pointerWindow:0;
    if (focusWindow!=next) {
        if(focusWindow){
            postMessage((GuestMessage){.window=focusWindow,.message=8});
            postMessage((GuestMessage){.window=focusWindow,.message=WM_ACTIVATE});
            postMessage((GuestMessage){.window=focusWindow,.message=WM_ACTIVATEAPP});
        }
        focusWindow=next;
        if(next) {
            postMessage((GuestMessage){.window=next,.message=WM_ACTIVATEAPP,.wparam=1});
            postMessage((GuestMessage){.window=next,.message=WM_ACTIVATE,.wparam=1});
            postMessage((GuestMessage){.window=next,.message=WM_SETFOCUS});
        }
        if(getenv("PE2_TRACE_MOUSE")) fprintf(stderr,"mouse: focus=%#x mice=%lu\n",next,(unsigned long)GCMouse.mice.count);
    }
    applyMouseMode();
}
static void setupGameMouse(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        for(GCMouse *m in GCMouse.mice) gameMouseFound(m);
#if TARGET_OS_MACCATALYST
        watchMac();
#endif
        NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
        for(NSString *name in @[GCMouseDidConnectNotification,GCMouseDidDisconnectNotification,@"DaisyCovered",UIWindowDidBecomeKeyNotification,UIWindowDidResignKeyNotification,UIApplicationDidBecomeActiveNotification,UIApplicationWillResignActiveNotification,UIPointerLockStateDidChangeNotification,@"NSApplicationDidBecomeActiveNotification",@"NSApplicationDidResignActiveNotification"]){
            [nc addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
                if(pe2_over) return;     // a launcher that has ended: the game has the mouse
                if([n.name isEqual:GCMouseDidConnectNotification]) gameMouseFound(n.object);
                if([n.name isEqual:GCMouseDidDisconnectNotification] || ([n.name isEqual:UIPointerLockStateDidChangeNotification] && !mouseIsLocked())) {lockedButton(NO,NO);lockedButton(YES,NO);}
                if([n.name isEqual:UIApplicationWillResignActiveNotification] || [n.name isEqual:@"NSApplicationDidResignActiveNotification"] ||
                   ([n.name isEqual:UIWindowDidResignKeyNotification] && n.object==g_root_view.window)) mouseFocus(NO);
                else mouseFocus(g_root_view.window.isKeyWindow && appInFront());
            }];
        }
    });
    mouseFocus(g_root_view.window.isKeyWindow && appInFront());
}
