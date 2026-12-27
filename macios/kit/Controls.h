/* What the Transplant app and the Mac library in a game's package ask of each other while the game runs. Both sides include
 * this file (ios/Library.m, macios/kit/Controls.m). A package can be older or newer than the app, so fields are only added at
 * the end, and size says which of them the other side has. All of it is for the main thread, except where it says so. */
#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>

typedef struct { uint16_t b; uint8_t lt, rt; int16_t lx, ly, rx, ry; } __attribute__((packed)) TransplantPad;     /* as w64/xpad_state.h */

typedef struct {                                                /* the app's, for the library */
    uint32_t size;
    id<CAMetalDrawable> (*drawable)(CAMetalLayer *layer);       /* any thread: a frame ends and the next one begins */
    void (*gpu)(double start, double end);                      /* any thread: when a finished command buffer ran */
    void (*wantsPad)(void);                                     /* any thread: the game looked for a controller */
} TransplantApp;

typedef struct {                                                /* the library's, for the app. Keys are Windows' virtual keys */
    uint32_t size;
    void (*hold)(int on);                                       /* the game stands still and is silent */
    void (*pad)(TransplantPad pad);                             /* the gamepad on the screen */
    void (*key)(int vk, int down, int ch);
    int (*tap)(UIWindow *from, CGPoint at, int right);
    int (*scroll)(UIWindow *from, CGPoint at, double by);
    void (*move)(double dx, double dy);                         /* points of the screen */
    void (*wheel)(int notches);
    int (*pointer)(UIWindow *to, CGPoint *at);                  /* 0: the game shows none, 1: it is there, 2: the game holds it */
    int (*locked)(void);
    int (*presses)(NSSet<UIPress *> *presses, BOOL down);       /* 1: they are the game's */
} TransplantControls;

/* Before transplant_mac_start. The app's table has to stay. */
const TransplantControls *transplant_mac_controls(const TransplantApp *app);
