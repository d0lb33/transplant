/* The small parts of AppKit that games touch: cursors, menus, pictures, the clipboard, alerts. */
#import "Kit.h"
#import <objc/message.h>
#define FILE_PANEL KitFilePanel
#import "../../runtime/file_panel.h"

// ---- names and numbers ---------------------------------------------------------------------------------------------

const double NSAppKitVersionNumber = 2575;          // macOS 15
#define NAME(n) NSString *const n = @#n;
#define NOTES(X) X(ApplicationDidBecomeActive) X(ApplicationDidResignActive) X(ApplicationWillResignActive) X(ApplicationDidFinishLaunching) \
    X(ApplicationWillFinishLaunching) X(ApplicationWillTerminate) X(ApplicationDidChangeScreenParameters) X(ViewFrameDidChange) X(WindowDidBecomeKey) \
    X(WindowDidResignKey) X(WindowDidBecomeMain) X(WindowDidResignMain) X(WindowDidResize) X(WindowDidMove) X(WindowWillClose) X(WindowDidExpose) \
    X(WindowWillEnterFullScreen) X(WindowDidEnterFullScreen) X(WindowWillExitFullScreen) X(WindowDidExitFullScreen) X(WindowDidChangeOcclusionState)
#define ONE(n) NSString *const NS##n##Notification = @"NS" #n "Notification";
NOTES(ONE)
NSString *const NSPasteboardTypeString = @"public.utf8-plain-text", *const NSStringPboardType = @"NSStringPboardType";
NSString *const NSPasteboardTypePNG = @"public.png", *const NSPasteboardTypeTIFF = @"public.tiff", *const NSPasteboardTypeFileURL = @"public.file-url", *const NSPasteboardTypeURL = @"public.url";
NSString *const NSDeviceRGBColorSpace = @"NSDeviceRGBColorSpace", *const NSCalibratedRGBColorSpace = @"NSCalibratedRGBColorSpace";
NSString *const NSDeviceSize = @"NSDeviceSize", *const NSDeviceResolution = @"NSDeviceResolution";
NAME(NSEventTrackingRunLoopMode) NAME(NSModalPanelRunLoopMode)

// ---- cursors -------------------------------------------------------------------------------------------------------

@interface NSCursor : KitObject
@property(nonatomic, strong) NSImage *image;
@property(nonatomic) NSPoint hotSpot;
@end
static NSCursor *cursorNow;
@implementation NSCursor
- (instancetype)initWithImage:(NSImage *)i hotSpot:(NSPoint)p { if ((self = [super init])) { _image = i; _hotSpot = p; } return self; }
+ (NSCursor *)plain { static NSCursor *c; static dispatch_once_t once; dispatch_once(&once, ^{ c = [NSCursor new]; }); return c; }
#define KIND(n) + (NSCursor *)n { return self.plain; }
KIND(arrowCursor) KIND(IBeamCursor) KIND(crosshairCursor) KIND(pointingHandCursor) KIND(openHandCursor) KIND(closedHandCursor) KIND(resizeLeftCursor)
KIND(resizeRightCursor) KIND(resizeLeftRightCursor) KIND(resizeUpCursor) KIND(resizeDownCursor) KIND(resizeUpDownCursor) KIND(operationNotAllowedCursor)
KIND(dragCopyCursor) KIND(dragLinkCursor) KIND(contextualMenuCursor) KIND(disappearingItemCursor) KIND(IBeamCursorForVerticalLayout) KIND(currentSystemCursor)
KIND(_windowResizeNorthWestSouthEastCursor) KIND(_windowResizeNorthEastSouthWestCursor) KIND(_windowResizeNorthSouthCursor) KIND(_windowResizeEastWestCursor) KIND(busyButClickableCursor)
+ (NSCursor *)currentCursor { return cursorNow ?: self.plain; }
/* The app draws a pointer while its trackpad is in use, unless the game hid its own or has one that nobody sees. */
static int cursorHides;
static void cursorTell(void) { id i = cursorNow.image; NSSize s = i ? [[i valueForKey:@"size"] CGSizeValue] : NSZeroSize; kit_show_pointer(cursorHides <= 0 && !(cursorNow.image && s.width <= 2 && s.height <= 2)); }
+ (void)hide { cursorHides++; cursorTell(); }
+ (void)unhide { if (cursorHides > 0) cursorHides--; cursorTell(); }
+ (void)setHiddenUntilMouseMoves:(BOOL)h { }
+ (void)pop { }
- (void)push { [self set]; }
- (void)pop { }
- (void)set { cursorNow = self; cursorTell(); }
@end

// ---- menus: kept, never shown --------------------------------------------------------------------------------------

@interface NSMenuItem : KitObject
@property(nonatomic, copy) NSString *title, *keyEquivalent;
@property(nonatomic) SEL action;
@property(nonatomic, strong) id target, representedObject, image;
@property(nonatomic, strong) NSMenu *submenu;
@property(nonatomic) NSInteger tag, state;
@property(nonatomic) NSUInteger keyEquivalentModifierMask;
@property(nonatomic, getter=isEnabled) BOOL enabled;
@property(nonatomic, getter=isHidden) BOOL hidden;
@property(nonatomic, unsafe_unretained) NSMenu *menu;
@end
@implementation NSMenuItem
+ (NSMenuItem *)separatorItem { return [self new]; }
- (instancetype)initWithTitle:(NSString *)t action:(SEL)a keyEquivalent:(NSString *)k { if ((self = [super init])) { _title = t; _action = a; _keyEquivalent = k; _enabled = YES; _keyEquivalentModifierMask = 1 << 20; } return self; }
- (BOOL)hasSubmenu { return _submenu != nil; }
- (BOOL)isSeparatorItem { return !_title; }
@end
@interface NSMenu : KitObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic, unsafe_unretained) id delegate;
@property(nonatomic) BOOL autoenablesItems;
@end
@implementation NSMenu { NSMutableArray<NSMenuItem *> *_items; }
- (instancetype)init { return [self initWithTitle:@""]; }
- (instancetype)initWithTitle:(NSString *)t { if ((self = [super init])) { _title = t; _items = [NSMutableArray new]; } return self; }
- (NSArray *)itemArray { return [_items copy]; }
- (NSInteger)numberOfItems { return _items.count; }
- (NSMenuItem *)itemAtIndex:(NSInteger)i { return i >= 0 && i < (NSInteger)_items.count ? _items[i] : nil; }
- (NSMenuItem *)itemWithTag:(NSInteger)t { for (NSMenuItem *i in _items) if (i.tag == t) return i; return nil; }
- (NSMenuItem *)itemWithTitle:(NSString *)t { for (NSMenuItem *i in _items) if ([i.title isEqual:t]) return i; return nil; }
- (NSInteger)indexOfItem:(id)i { NSUInteger n = [_items indexOfObjectIdenticalTo:i]; return n == NSNotFound ? -1 : (NSInteger)n; }
- (NSInteger)indexOfItemWithTag:(NSInteger)t { NSMenuItem *i = [self itemWithTag:t]; return i ? [self indexOfItem:i] : -1; }
- (NSInteger)indexOfItemWithTitle:(NSString *)t { NSMenuItem *i = [self itemWithTitle:t]; return i ? [self indexOfItem:i] : -1; }
- (NSInteger)indexOfItemWithSubmenu:(NSMenu *)m { for (NSMenuItem *i in _items) if (i.submenu == m) return [self indexOfItem:i]; return -1; }
- (void)addItem:(NSMenuItem *)i { if (i) { [_items addObject:i]; i.menu = self; } }
- (void)insertItem:(NSMenuItem *)i atIndex:(NSInteger)n { if (i) { [_items insertObject:i atIndex:MIN(MAX(n, 0), (NSInteger)_items.count)]; i.menu = self; } }
- (NSMenuItem *)addItemWithTitle:(NSString *)t action:(SEL)a keyEquivalent:(NSString *)k { NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:t action:a keyEquivalent:k]; [self addItem:i]; return i; }
- (NSMenuItem *)insertItemWithTitle:(NSString *)t action:(SEL)a keyEquivalent:(NSString *)k atIndex:(NSInteger)n { NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:t action:a keyEquivalent:k]; [self insertItem:i atIndex:n]; return i; }
- (void)setSubmenu:(NSMenu *)m forItem:(NSMenuItem *)i { i.submenu = m; }
- (void)removeItem:(id)i { [_items removeObjectIdenticalTo:i]; }
- (void)removeItemAtIndex:(NSInteger)i { if (i >= 0 && i < (NSInteger)_items.count) [_items removeObjectAtIndex:i]; }
- (void)removeAllItems { [_items removeAllObjects]; }
- (void)update { }
@end

@interface NSTrackingArea : KitObject
@property(nonatomic, readonly) NSRect rect;
@property(nonatomic, readonly) NSUInteger options;
@property(nonatomic, readonly, unsafe_unretained) id owner;
@property(nonatomic, readonly) NSDictionary *userInfo;
@end
@implementation NSTrackingArea
- (instancetype)initWithRect:(NSRect)r options:(NSUInteger)o owner:(id)who userInfo:(NSDictionary *)i { if ((self = [super init])) { _rect = r; _options = o; _owner = who; _userInfo = i; } return self; }
@end

@interface NSTextInputContext : KitObject
@end
@implementation NSTextInputContext
+ (NSTextInputContext *)shared { static NSTextInputContext *c; static dispatch_once_t once; dispatch_once(&once, ^{ c = [NSTextInputContext new]; }); return c; }
+ (NSTextInputContext *)currentInputContext { return self.shared; }
- (instancetype)initWithClient:(id)c { return [super init]; }
- (BOOL)handleEvent:(NSEvent *)e { [NSApp.keyWindow.firstResponder performSelector:@selector(interpretKeyEvents:) withObject:@[e]]; return YES; }
- (void)activate { }
- (void)deactivate { }
- (void)discardMarkedText { }
- (void)invalidateCharacterCoordinates { }
- (NSString *)selectedKeyboardInputSource { return @"com.apple.keylayout.US"; }
- (NSArray *)keyboardInputSources { return @[@"com.apple.keylayout.US"]; }
@end

// ---- colours and pictures ------------------------------------------------------------------------------------------

@interface NSColorSpace : KitObject
@property(nonatomic, readonly) CGColorSpaceRef CGColorSpace;
@end
@implementation NSColorSpace
+ (NSColorSpace *)named:(CFStringRef)n { NSColorSpace *s = [self new]; s->_CGColorSpace = CGColorSpaceCreateWithName(n); return s; }
#define SPACE(n, k) + (NSColorSpace *)n { static NSColorSpace *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [self named:k]; }); return s; }
SPACE(sRGBColorSpace, kCGColorSpaceSRGB) SPACE(genericRGBColorSpace, kCGColorSpaceSRGB) SPACE(deviceRGBColorSpace, kCGColorSpaceSRGB) SPACE(displayP3ColorSpace, kCGColorSpaceDisplayP3)
SPACE(extendedSRGBColorSpace, kCGColorSpaceExtendedSRGB) SPACE(genericGrayColorSpace, kCGColorSpaceGenericGrayGamma2_2) SPACE(deviceGrayColorSpace, kCGColorSpaceGenericGrayGamma2_2)
- (instancetype)initWithCGColorSpace:(CGColorSpaceRef)c { if ((self = [super init])) _CGColorSpace = CGColorSpaceRetain(c); return self; }
- (NSInteger)numberOfColorComponents { return CGColorSpaceGetNumberOfComponents(_CGColorSpace); }
- (void)dealloc { CGColorSpaceRelease(_CGColorSpace); }
@end

/* UIKit has a class of this name for itself. The game gets this one by an alias of its symbol (tools/mac_port.py). */
__attribute__((objc_runtime_name("KitColor"))) @interface NSColor : KitObject
@property(nonatomic, readonly) CGFloat redComponent, greenComponent, blueComponent, alphaComponent;
@end
@implementation NSColor
+ (NSColor *)r:(CGFloat)r g:(CGFloat)g b:(CGFloat)b a:(CGFloat)a { NSColor *c = [self new]; c->_redComponent = r; c->_greenComponent = g; c->_blueComponent = b; c->_alphaComponent = a; return c; }
#define MADE(n) + (NSColor *)n##Red:(CGFloat)r green:(CGFloat)g blue:(CGFloat)b alpha:(CGFloat)a { return [self r:r g:g b:b a:a]; }
MADE(colorWithCalibrated) MADE(colorWithDevice) MADE(colorWithSRGB) MADE(colorWithDisplayP3) MADE(colorWith)
#define GREY(n) + (NSColor *)n##White:(CGFloat)w alpha:(CGFloat)a { return [self r:w g:w b:w a:a]; }
GREY(colorWithCalibrated) GREY(colorWithDevice) GREY(colorWithGenericGamma22) GREY(colorWith)
#define TONE(n, x, y, z, w) + (NSColor *)n { return [self r:x g:y b:z a:w]; }
TONE(blackColor, 0, 0, 0, 1) TONE(whiteColor, 1, 1, 1, 1) TONE(clearColor, 0, 0, 0, 0) TONE(redColor, 1, 0, 0, 1) TONE(greenColor, 0, 1, 0, 1) TONE(blueColor, 0, 0, 1, 1)
TONE(yellowColor, 1, 1, 0, 1) TONE(grayColor, .5, .5, .5, 1) TONE(lightGrayColor, .67, .67, .67, 1) TONE(darkGrayColor, .33, .33, .33, 1) TONE(windowBackgroundColor, .93, .93, .93, 1)
TONE(textColor, 0, 0, 0, 1) TONE(controlTextColor, 0, 0, 0, 1) TONE(labelColor, 0, 0, 0, 1) TONE(controlAccentColor, 0, .48, 1, 1) TONE(selectedControlColor, .7, .84, 1, 1) TONE(controlColor, 1, 1, 1, 1)
TONE(selectedTextBackgroundColor, .7, .84, 1, 1) TONE(keyboardFocusIndicatorColor, 0, .4, .96, .5)
- (NSColor *)colorUsingColorSpace:(id)s { return self; }
- (NSColor *)colorUsingColorSpaceName:(id)s { return self; }
- (NSColor *)colorWithAlphaComponent:(CGFloat)a { return [NSColor r:_redComponent g:_greenComponent b:_blueComponent a:a]; }
- (void)getRed:(CGFloat *)r green:(CGFloat *)g blue:(CGFloat *)b alpha:(CGFloat *)a { if (r) *r = _redComponent; if (g) *g = _greenComponent; if (b) *b = _blueComponent; if (a) *a = _alphaComponent; }
- (CGColorRef)CGColor { return [UIColor colorWithRed:_redComponent green:_greenComponent blue:_blueComponent alpha:_alphaComponent].CGColor; }
- (void)fillAndStroke { CGContextRef c = UIGraphicsGetCurrentContext(); if (c) { CGContextSetFillColorWithColor(c, self.CGColor); CGContextSetStrokeColorWithColor(c, self.CGColor); } }
- (void)set { [self fillAndStroke]; }
- (void)setFill { [self fillAndStroke]; }
- (void)setStroke { [self fillAndStroke]; }
@end

@interface NSImageRep : KitObject
@property(nonatomic) NSSize size;
@property(nonatomic) NSInteger pixelsWide, pixelsHigh, bitsPerSample;
@property(nonatomic, getter=hasAlpha) BOOL alpha;
@end
@implementation NSImageRep
@end
@interface NSBitmapImageRep : NSImageRep
@property(nonatomic, readonly) NSInteger bytesPerRow, samplesPerPixel, bitsPerPixel;
@property(nonatomic, readonly) NSUInteger bitmapFormat;
@property(nonatomic, readonly) BOOL isPlanar;
- (unsigned char *)bitmapData;
- (CGImageRef)CGImage;
@end
@implementation NSBitmapImageRep { NSMutableData *_data; unsigned char *_theirs[5]; CGImageRef _image; }
- (instancetype)initWithBitmapDataPlanes:(unsigned char **)planes pixelsWide:(NSInteger)w pixelsHigh:(NSInteger)h bitsPerSample:(NSInteger)bps samplesPerPixel:(NSInteger)spp
                                hasAlpha:(BOOL)a isPlanar:(BOOL)planar colorSpaceName:(id)s bitmapFormat:(NSUInteger)f bytesPerRow:(NSInteger)row bitsPerPixel:(NSInteger)bpp {
    if ((self = [super init])) {
        self.pixelsWide = w; self.pixelsHigh = h; self.size = NSMakeSize(w, h); self.bitsPerSample = bps; self.alpha = a;
        _samplesPerPixel = spp; _bitsPerPixel = bpp ?: bps * (planar ? 1 : spp); _bytesPerRow = row ?: (w * _bitsPerPixel + 7) / 8; _bitmapFormat = f; _isPlanar = planar;
        if (planes && planes[0]) _theirs[0] = planes[0]; else _data = [NSMutableData dataWithLength:_bytesPerRow * h * (planar ? spp : 1)];
    }
    return self;
}
- (instancetype)initWithBitmapDataPlanes:(unsigned char **)p pixelsWide:(NSInteger)w pixelsHigh:(NSInteger)h bitsPerSample:(NSInteger)b samplesPerPixel:(NSInteger)n
                                hasAlpha:(BOOL)a isPlanar:(BOOL)planar colorSpaceName:(id)s bytesPerRow:(NSInteger)row bitsPerPixel:(NSInteger)bpp {
    return [self initWithBitmapDataPlanes:p pixelsWide:w pixelsHigh:h bitsPerSample:b samplesPerPixel:n hasAlpha:a isPlanar:planar colorSpaceName:s bitmapFormat:0 bytesPerRow:row bitsPerPixel:bpp];
}
- (instancetype)initWithCGImage:(CGImageRef)i {
    if (!i) return nil;
    size_t w = CGImageGetWidth(i), h = CGImageGetHeight(i);
    self = [self initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:nil bitmapFormat:0 bytesPerRow:w * 4 bitsPerPixel:32];
    if (self) {
        CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
        CGContextRef c = CGBitmapContextCreate(self.bitmapData, w, h, 8, w * 4, s, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), i);
        CGContextRelease(c); CGColorSpaceRelease(s);
    }
    return self;
}
- (instancetype)initWithData:(NSData *)d { return [self initWithCGImage:[UIImage imageWithData:d].CGImage]; }
+ (instancetype)imageRepWithData:(NSData *)d { return [[self alloc] initWithData:d]; }
- (unsigned char *)bitmapData { return _theirs[0] ?: _data.mutableBytes; }
- (void)getBitmapDataPlanes:(unsigned char **)p { for (int i = 0; i < 5; i++) p[i] = i < (_isPlanar ? _samplesPerPixel : 1) ? self.bitmapData + i * _bytesPerRow * self.pixelsHigh : NULL; }
- (CGImageRef)CGImage {
    if (_isPlanar || self.bitsPerSample != 8 || _samplesPerPixel < 3) return NULL;
    CFDataRef d = CFDataCreate(NULL, self.bitmapData, _bytesPerRow * self.pixelsHigh);
    CGDataProviderRef p = CGDataProviderCreateWithCFData(d);
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (CGBitmapInfo)(!self.hasAlpha ? (_bitsPerPixel == 32 ? kCGImageAlphaNoneSkipLast : kCGImageAlphaNone) : _bitmapFormat & 1 ? (_bitmapFormat & 2 ? kCGImageAlphaFirst : kCGImageAlphaPremultipliedFirst) : _bitmapFormat & 2 ? kCGImageAlphaLast : kCGImageAlphaPremultipliedLast);
    CGImageRelease(_image);
    _image = CGImageCreate(self.pixelsWide, self.pixelsHigh, 8, _bitsPerPixel, _bytesPerRow, s, info, p, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(s); CGDataProviderRelease(p); CFRelease(d);
    return _image;
}
- (NSData *)representationUsingType:(NSUInteger)t properties:(id)p { UIImage *i = [UIImage imageWithCGImage:self.CGImage]; return t == 3 ? UIImageJPEGRepresentation(i, 0.9) : UIImagePNGRepresentation(i); }
- (void)dealloc { CGImageRelease(_image); }
@end

@interface NSImage : KitObject
@property(nonatomic) NSSize size;
@property(nonatomic, getter=isTemplate) BOOL template;
@end
@interface NSGraphicsContext : KitObject
@property(nonatomic, readonly) CGContextRef CGContext;
@property(nonatomic, readonly, getter=isFlipped) BOOL flipped;
@property(nonatomic) NSInteger imageInterpolation;
@property(nonatomic) NSUInteger compositingOperation;
+ (NSGraphicsContext *)currentContext;
+ (void)setCurrentContext:(NSGraphicsContext *)c;
+ (NSGraphicsContext *)graphicsContextWithCGContext:(CGContextRef)c flipped:(BOOL)f;
@end
@implementation NSImage { NSMutableArray<NSImageRep *> *_reps; BOOL (^_draw)(NSRect); BOOL _flipped; }
/* It is drawn when its picture is asked for */
+ (instancetype)imageWithSize:(NSSize)s flipped:(BOOL)f drawingHandler:(BOOL (^)(NSRect))draw { NSImage *i = [[self alloc] initWithSize:s]; i->_draw = [draw copy]; i->_flipped = f; return i; }
- (void)drawn {
    BOOL (^draw)(NSRect) = _draw;
    size_t w = (size_t)ceil(_size.width), h = (size_t)ceil(_size.height);
    if (!draw || !w || !h || w > 8192 || h > 8192) return;
    _draw = nil;
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:nil bytesPerRow:w * 4 bitsPerPixel:32];
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(r.bitmapData, w, h, 8, w * 4, s, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(s);
    if (!c) return;
    if (_flipped) { CGContextTranslateCTM(c, 0, h); CGContextScaleCTM(c, 1, -1); }
    NSGraphicsContext *before = NSGraphicsContext.currentContext;
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:c flipped:_flipped]];
    BOOL good = draw(NSMakeRect(0, 0, _size.width, _size.height));
    [NSGraphicsContext setCurrentContext:before];
    CGContextRelease(c);
    if (good) [_reps addObject:r];
}
- (instancetype)init { return [self initWithSize:NSZeroSize]; }
- (instancetype)initWithSize:(NSSize)s { if ((self = [super init])) { _size = s; _reps = [NSMutableArray new]; } return self; }
- (instancetype)initWithCGImage:(CGImageRef)i size:(NSSize)s { self = [self initWithSize:s]; NSBitmapImageRep *r = i ? [[NSBitmapImageRep alloc] initWithCGImage:i] : nil; if (r) { [_reps addObject:r]; if (!s.width) _size = r.size; } return self; }
- (instancetype)initWithData:(NSData *)d { UIImage *i = d ? [UIImage imageWithData:d] : nil; return i ? [self initWithCGImage:i.CGImage size:NSZeroSize] : nil; }
- (instancetype)initWithContentsOfFile:(NSString *)f { return [self initWithData:[NSData dataWithContentsOfFile:f]]; }
- (instancetype)initByReferencingFile:(NSString *)f { return [self initWithContentsOfFile:f]; }
- (instancetype)initWithContentsOfURL:(NSURL *)u { return u.isFileURL ? [self initWithContentsOfFile:u.path] : nil; }
+ (NSImage *)imageNamed:(NSString *)n {
    if (![n isKindOfClass:NSString.class]) return nil;
    for (NSString *e in @[@"", @"png", @"icns", @"tiff", @"jpg"]) { NSString *f = [[NSBundle bundleWithURL:kit_app] pathForResource:n ofType:e.length ? e : nil]; if (f) return [[self alloc] initWithContentsOfFile:f]; }
    return nil;
}
- (NSArray *)representations { [self drawn]; return [_reps copy]; }
- (void)addRepresentation:(NSImageRep *)r { if (r) { [_reps addObject:r]; if (!_size.width) _size = r.size; } }
- (void)addRepresentations:(NSArray *)all { for (id r in all) [self addRepresentation:r]; }
- (BOOL)isValid { return _draw || _reps.count > 0; }
- (CGImageRef)CGImageForProposedRect:(NSRect *)r context:(id)c hints:(id)h { [self drawn]; for (NSImageRep *p in _reps) if ([p isKindOfClass:NSBitmapImageRep.class]) return ((NSBitmapImageRep *)p).CGImage; return NULL; }
- (NSData *)TIFFRepresentation { [self drawn]; for (NSImageRep *p in _reps) if ([p isKindOfClass:NSBitmapImageRep.class]) return [(NSBitmapImageRep *)p representationUsingType:4 properties:nil]; return nil; }
- (void)lockFocus { }
- (void)unlockFocus { }
@end

@implementation NSBundle (Kit)
- (NSImage *)imageForResource:(NSString *)n { for (NSString *e in @[@"", @"png", @"icns", @"tiff"]) { NSString *f = [self pathForResource:n ofType:e.length ? e : nil]; if (f) return [[NSImage alloc] initWithContentsOfFile:f]; } return nil; }
- (NSString *)pathForImageResource:(NSString *)n { return [self pathForResource:n ofType:@"png"]; }
@end

@implementation NSGraphicsContext
static NSGraphicsContext *context;
+ (NSGraphicsContext *)currentContext { return context; }
+ (void)setCurrentContext:(NSGraphicsContext *)c { if (context) UIGraphicsPopContext(); context = c; if (c) UIGraphicsPushContext(c.CGContext); }
+ (NSGraphicsContext *)graphicsContextWithCGContext:(CGContextRef)c flipped:(BOOL)f { NSGraphicsContext *g = [self new]; g->_CGContext = CGContextRetain(c); g->_flipped = f; return g; }
+ (NSGraphicsContext *)graphicsContextWithGraphicsPort:(void *)c flipped:(BOOL)f { return [self graphicsContextWithCGContext:c flipped:f]; }
+ (NSGraphicsContext *)graphicsContextWithBitmapImageRep:(NSBitmapImageRep *)r {
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(r.bitmapData, r.pixelsWide, r.pixelsHigh, 8, r.bytesPerRow, s, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(s);
    NSGraphicsContext *g = c ? [self graphicsContextWithCGContext:c flipped:NO] : nil;
    CGContextRelease(c);
    return g;
}
+ (void)saveGraphicsState { if (context) CGContextSaveGState(context.CGContext); }
+ (void)restoreGraphicsState { if (context) CGContextRestoreGState(context.CGContext); }
- (void *)graphicsPort { return _CGContext; }
- (void)flushGraphics { }
- (void)saveGraphicsState { CGContextSaveGState(_CGContext); }
- (void)restoreGraphicsState { CGContextRestoreGState(_CGContext); }
- (void)dealloc { CGContextRelease(_CGContext); }
@end
void NSRectFill(NSRect r) { if (context) CGContextFillRect(context.CGContext, r); }
void NSRectFillUsingOperation(NSRect r, NSUInteger op) { NSRectFill(r); }
void NSBeep(void) { }

// ---- the clipboard -------------------------------------------------------------------------------------------------

@interface NSPasteboard : KitObject
@end
@implementation NSPasteboard { NSMutableDictionary *_kept; NSInteger _count; }
+ (NSPasteboard *)generalPasteboard { static NSPasteboard *p; static dispatch_once_t once; dispatch_once(&once, ^{ p = [NSPasteboard new]; }); return p; }
+ (NSPasteboard *)pasteboardWithName:(id)n { return [self new]; }
static BOOL isText(id t) { return [t isEqual:NSPasteboardTypeString] || [t isEqual:NSStringPboardType]; }
- (BOOL)shared { return self == NSPasteboard.generalPasteboard; }
- (NSInteger)changeCount { return self.shared ? UIPasteboard.generalPasteboard.changeCount : _count; }
- (NSInteger)clearContents { _kept = [NSMutableDictionary new]; return ++_count; }
- (NSInteger)declareTypes:(NSArray *)t owner:(id)o { return [self clearContents]; }
- (NSArray *)types { NSMutableArray *t = [_kept.allKeys mutableCopy] ?: [NSMutableArray new]; if (self.shared && UIPasteboard.generalPasteboard.hasStrings) [t addObject:NSPasteboardTypeString]; return t; }
- (NSString *)availableTypeFromArray:(NSArray *)t { NSArray *mine = self.types; for (id x in t) if ([mine containsObject:x] || (isText(x) && [mine containsObject:NSPasteboardTypeString])) return x; return nil; }
- (NSString *)stringForType:(id)t { return isText(t) && self.shared ? UIPasteboard.generalPasteboard.string : [_kept[t] isKindOfClass:NSString.class] ? _kept[t] : nil; }
- (BOOL)setString:(NSString *)s forType:(id)t { if (!s || !t) return NO; if (isText(t) && self.shared) UIPasteboard.generalPasteboard.string = s; else (_kept = _kept ?: [NSMutableDictionary new])[t] = s; return YES; }
- (NSData *)dataForType:(id)t { return isText(t) ? [[self stringForType:t] dataUsingEncoding:NSUTF8StringEncoding] : [_kept[t] isKindOfClass:NSData.class] ? _kept[t] : nil; }
- (BOOL)setData:(NSData *)d forType:(id)t { if (!d || !t) return NO; if (isText(t)) return [self setString:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] forType:t]; (_kept = _kept ?: [NSMutableDictionary new])[t] = d; return YES; }
- (id)propertyListForType:(id)t { return _kept[t]; }
- (NSArray *)pasteboardItems { return @[]; }
- (NSArray *)readObjectsForClasses:(NSArray *)c options:(id)o { NSString *s = [c containsObject:NSString.class] ? [self stringForType:NSPasteboardTypeString] : nil; return s ? @[s] : @[]; }
- (BOOL)writeObjects:(NSArray *)all { for (id x in all) if ([x isKindOfClass:NSString.class]) return [self setString:x forType:NSPasteboardTypeString]; return NO; }
@end

// ---- questions -----------------------------------------------------------------------------------------------------

static UIViewController *kit_top(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) {
        UIViewController *c = w.rootViewController;
        while (c.presentedViewController) c = c.presentedViewController;
        return c;
    }
    return nil;
}
@interface NSAlert : KitObject
@property(nonatomic, copy) NSString *messageText, *informativeText;
@property(nonatomic) NSUInteger alertStyle;
@property(nonatomic, strong) id icon, accessoryView;
@end
@implementation NSAlert { NSMutableArray<NSView *> *_buttons; }
- (NSArray *)buttons { return _buttons ?: @[]; }
- (id)addButtonWithTitle:(NSString *)t {
    NSView *b = [[NSClassFromString(@"NSButton") ?: NSView.class alloc] init];
    [b setValue:t ?: @"" forKey:@"title"];
    [_buttons = _buttons ?: [NSMutableArray new] addObject:b];
    return b;
}
/* Shows it on the device and waits, as the game expects. */
- (NSInteger)runModal {
    if (!NSThread.isMainThread) { __block NSInteger r; dispatch_sync(dispatch_get_main_queue(), ^{ r = [self runModal]; }); return r; }
    SAY(@"alert: %@ %@", _messageText, _informativeText);
    UIAlertController *a = [UIAlertController alertControllerWithTitle:_messageText message:_informativeText preferredStyle:UIAlertControllerStyleAlert];
    __block NSInteger chosen = -1;
    NSArray *titles = _buttons.count ? [_buttons valueForKey:@"title"] : @[@"OK"];
    [titles enumerateObjectsUsingBlock:^(NSString *t, NSUInteger i, BOOL *stop) {
        id b = i < self->_buttons.count ? self->_buttons[i] : nil;
        NSInteger tag = [[b valueForKey:@"tag"] integerValue];
        [a addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(id x) { chosen = b && tag >= 0 ? tag : 1000 + (NSInteger)i; }]];
    }];
    UIViewController *top = kit_top();
    if (!top) return 1000;
    [top presentViewController:a animated:YES completion:nil];
    while (chosen < 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    return chosen;
}
- (void)beginSheetModalForWindow:(id)w completionHandler:(void (^)(NSInteger))done { NSInteger r = [self runModal]; if (done) done(r); }
@end
@interface NSControl : NSView
@property(nonatomic, copy) NSString *stringValue;
@property(nonatomic) NSInteger tag, state;
@property(nonatomic, strong) id target;
@property(nonatomic) SEL action;
@property(nonatomic, getter=isEnabled) BOOL enabled;
@end
@implementation NSControl
@synthesize tag = _tag;
- (instancetype)initWithFrame:(NSRect)f { if ((self = [super initWithFrame:f])) { _tag = -1; _enabled = YES; _stringValue = @""; } return self; }
- (void)sizeToFit { }
@end
@interface NSButton : NSControl
@property(nonatomic, copy) NSString *title, *keyEquivalent;
@end
@implementation NSButton
@end
@interface NSTextField : NSControl
@property(nonatomic, copy) NSString *placeholderString;
@end
@implementation NSTextField
@end

/* The file picker of iOS (runtime/file_panel.h) */
@interface NSSavePanel : NSPanel
@property(nonatomic, copy) NSString *message, *prompt, *nameFieldStringValue, *nameFieldLabel, *requiredFileType;
@property(nonatomic, copy) NSURL *directoryURL;
@property(nonatomic, copy) NSArray *allowedFileTypes, *allowedContentTypes;
@property(nonatomic) BOOL allowsOtherFileTypes, canCreateDirectories, extensionHidden, showsHiddenFiles, canSelectHiddenExtension, treatsFilePackagesAsDirectories, showsTagField;
@property(nonatomic, strong) id accessoryView;
@end
@implementation NSSavePanel { @protected NSArray<NSURL *> *_chosen; }
+ (NSSavePanel *)savePanel { return [self new]; }
- (BOOL)saves { return YES; }
- (BOOL)several { return NO; }
- (BOOL)folders { return NO; }
- (NSArray<NSString *> *)endings {
    NSMutableArray *found = [NSMutableArray new];
    for (id t in _allowedContentTypes) {
        NSArray *its = [t isKindOfClass:UTType.class] ? ((UTType *)t).tags[UTTagClassFilenameExtension] : nil;
        if (!its.count) return @[];                     // a kind such as "any data" has no ending
        [found addObjectsFromArray:its];
    }
    if (!_allowedContentTypes.count) for (NSString *t in _allowedFileTypes ?: (_requiredFileType.length ? @[_requiredFileType] : @[])) {
        UTType *kind = [t containsString:@"."] && ![t hasPrefix:@"."] ? [UTType typeWithIdentifier:t] : nil;        // an ending, or a kind's name
        NSArray *its = kind ? kind.tags[UTTagClassFilenameExtension] : @[[t hasPrefix:@"."] ? [t substringFromIndex:1] : t];
        if (!its.count || [its containsObject:@"*"] || [its containsObject:@""]) return @[];
        [found addObjectsFromArray:its];
    }
    return [found valueForKey:@"lowercaseString"];
}
- (NSInteger)took:(NSArray<NSURL *> *)urls { _chosen = urls; SAY(@"a file window: %@", urls ? @"chosen" : @"cancelled"); return urls ? 1 : 0; }
- (NSInteger)runModal {
    if (!NSThread.isMainThread) { __block NSInteger r; dispatch_sync(dispatch_get_main_queue(), ^{ r = [self runModal]; }); return r; }
    NSArray *e = self.endings;
    return [self took:panel_ask(^{ return kit_top(); }, self.saves, self.several, self.folders, e, panel_name(_nameFieldStringValue, e.firstObject))];
}
- (void)beginWithCompletionHandler:(void (^)(NSInteger))done {
    NSArray *e = self.endings;
    dispatch_async(dispatch_get_main_queue(), ^{
        panel_show(kit_top(), self.saves, self.several, self.folders, e, panel_name(self.nameFieldStringValue, e.firstObject), ^(NSArray<NSURL *> *urls) {
            kit_tell(^{ NSInteger r = [self took:urls]; if (done) done(r); }); });
    });
}
- (void)beginSheetModalForWindow:(id)w completionHandler:(void (^)(NSInteger))done { [self beginWithCompletionHandler:done]; }
- (NSInteger)runModalForDirectory:(NSString *)d file:(NSString *)name { if (name) self.nameFieldStringValue = name; return [self runModal]; }
- (NSURL *)URL { return _chosen.firstObject; }
- (NSString *)filename { return self.URL.path; }
@end
@interface NSOpenPanel : NSSavePanel
@property(nonatomic) BOOL canChooseFiles, canChooseDirectories, allowsMultipleSelection, resolvesAliases;
@end
@implementation NSOpenPanel
- (instancetype)init { if ((self = [super init])) _canChooseFiles = _resolvesAliases = YES; return self; }
+ (NSOpenPanel *)openPanel { return [self new]; }
- (BOOL)saves { return NO; }
- (BOOL)several { return _allowsMultipleSelection; }
- (BOOL)folders { return _canChooseDirectories && !_canChooseFiles; }        // the picker shows files or folders, not both
- (NSInteger)runModalForTypes:(NSArray *)types { if (types) self.allowedFileTypes = types; return [self runModal]; }
- (NSInteger)runModalForDirectory:(NSString *)d file:(NSString *)name types:(NSArray *)types { return [self runModalForTypes:types]; }
- (NSArray *)URLs { return _chosen ?: @[]; }
- (NSArray *)filenames { return [self.URLs valueForKey:@"path"]; }
@end

// ---- the rest of the desktop ---------------------------------------------------------------------------------------

@interface NSRunningApplication : KitObject
@end
@implementation NSRunningApplication
+ (NSRunningApplication *)currentApplication { static NSRunningApplication *a; static dispatch_once_t once; dispatch_once(&once, ^{ a = [NSRunningApplication new]; }); return a; }
+ (NSArray *)runningApplicationsWithBundleIdentifier:(id)i { return @[]; }
- (BOOL)activateWithOptions:(NSUInteger)o { return YES; }
- (BOOL)isActive { return YES; }
- (BOOL)isFinishedLaunching { return YES; }
- (pid_t)processIdentifier { return getpid(); }
- (NSString *)bundleIdentifier { return [NSBundle bundleWithURL:kit_app].bundleIdentifier; }
- (NSString *)localizedName { return [[NSBundle bundleWithURL:kit_app] objectForInfoDictionaryKey:@"CFBundleName"]; }
@end
@interface NSWorkspace : KitObject
@end
@implementation NSWorkspace
+ (NSWorkspace *)sharedWorkspace { static NSWorkspace *w; static dispatch_once_t once; dispatch_once(&once, ^{ w = [NSWorkspace new]; }); return w; }
- (NSNotificationCenter *)notificationCenter { static NSNotificationCenter *c; static dispatch_once_t once; dispatch_once(&once, ^{ c = [NSNotificationCenter new]; }); return c; }
- (NSRunningApplication *)frontmostApplication { return NSRunningApplication.currentApplication; }
- (NSArray *)runningApplications { return @[NSRunningApplication.currentApplication]; }
- (NSURL *)URLForApplicationWithBundleIdentifier:(id)i { return nil; }
- (BOOL)openURL:(NSURL *)u {
    NSString *s = u.scheme.lowercaseString;
    if (![s isEqual:@"https"] && ![s isEqual:@"http"]) { SAY(@"did not open a %@ link", s); return NO; }
    dispatch_async(dispatch_get_main_queue(), ^{ [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil]; });
    return YES;
}
- (BOOL)openFile:(NSString *)f { return NO; }
- (BOOL)selectFile:(NSString *)f inFileViewerRootedAtPath:(NSString *)r { return NO; }
- (void)activateFileViewerSelectingURLs:(NSArray *)u { }
- (BOOL)accessibilityDisplayShouldReduceMotion { return UIAccessibilityIsReduceMotionEnabled(); }
- (NSImage *)iconForFile:(NSString *)f { return [NSImage new]; }
@end
@interface NSAppleEventManager : KitObject
@end
@implementation NSAppleEventManager
+ (NSAppleEventManager *)sharedAppleEventManager { static NSAppleEventManager *m; static dispatch_once_t once; dispatch_once(&once, ^{ m = [NSAppleEventManager new]; }); return m; }
- (void)setEventHandler:(id)h andSelector:(SEL)s forEventClass:(unsigned)c andEventID:(unsigned)i { }
- (void)removeEventHandlerForEventClass:(unsigned)c andEventID:(unsigned)i { }
@end
@interface NSAppearance : KitObject
@property(nonatomic, copy) NSString *name;
@end
@implementation NSAppearance
+ (NSAppearance *)appearanceNamed:(NSString *)n { NSAppearance *a = [self new]; a.name = n; return a; }
+ (NSAppearance *)currentAppearance { return [self appearanceNamed:@"NSAppearanceNameAqua"]; }
+ (NSAppearance *)currentDrawingAppearance { return self.currentAppearance; }
- (NSString *)bestMatchFromAppearancesWithNames:(NSArray *)n { return [n containsObject:_name] ? _name : n.firstObject; }
@end

/* Desktop OpenGL is not part of iOS. A game that has another way to draw takes that when these are nil. */
@interface NSOpenGLPixelFormat : KitObject
@end
@implementation NSOpenGLPixelFormat
- (instancetype)initWithAttributes:(const uint32_t *)a { kit_once(@"the game asked for OpenGL, which iOS does not have"); return nil; }
@end
@interface NSOpenGLContext : KitObject
@end
@implementation NSOpenGLContext
- (instancetype)initWithFormat:(id)f shareContext:(id)c { return nil; }
+ (NSOpenGLContext *)currentContext { return nil; }
+ (void)clearCurrentContext { }
@end
@interface NSOpenGLView : NSView
@end
@implementation NSOpenGLView
@end
