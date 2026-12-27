/* MetalKit's view, over NSView. iOS has one of the same name, which is a view of UIKit and never shows in a Mac's window. */
#import "Kit.h"
#import <Metal/Metal.h>

@protocol KitMetalDelegate
- (void)mtkView:(id)view drawableSizeWillChange:(CGSize)size;
- (void)drawInMTKView:(id)view;
@end

@interface NSView (Kit)
- (void)setFrameSize:(NSSize)size;
- (void)drawRect:(NSRect)r;
@end

/* The screen's refresh holds what it calls, so it calls this. A view that the game let go is gone. */
@interface KitMetalTick : NSObject { @public __weak id view; } @end
@implementation KitMetalTick
- (void)tick:(CADisplayLink *)l { if (view) [view performSelector:@selector(kitTick)]; else [l invalidate]; }
@end

/* A game finds it as MTKView: tools/mac_port.py gives it that name for linking. */
__attribute__((objc_runtime_name("KitMetalView"))) @interface MTKViewOfKit : NSView
@property(nonatomic, weak) id<KitMetalDelegate> delegate;
@property(nonatomic, strong) id<MTLDevice> device;
@property(nonatomic) MTLPixelFormat colorPixelFormat, depthStencilPixelFormat;
@property(nonatomic) MTLTextureUsage depthStencilAttachmentTextureUsage, multisampleColorAttachmentTextureUsage;
@property(nonatomic) MTLStorageMode depthStencilStorageMode;
@property(nonatomic) NSUInteger sampleCount;
@property(nonatomic) MTLClearColor clearColor;
@property(nonatomic) double clearDepth;
@property(nonatomic) uint32_t clearStencil;
@property(nonatomic) NSInteger preferredFramesPerSecond;
@property(nonatomic) BOOL enableSetNeedsDisplay, autoResizeDrawable, framebufferOnly, presentsWithTransaction;
@property(nonatomic, getter=isPaused) BOOL paused;
@property(nonatomic) CGSize drawableSize;
@property(nonatomic) CGColorSpaceRef colorspace;
@property(nonatomic, readonly) id<CAMetalDrawable> currentDrawable;
@property(nonatomic, readonly) id<MTLTexture> depthStencilTexture, multisampleColorTexture;
@end
@implementation MTKViewOfKit { CADisplayLink *_link; BOOL _told, _drawing; }
@synthesize currentDrawable = _drawable, depthStencilTexture = _depth, multisampleColorTexture = _samples;
- (instancetype)initWithFrame:(NSRect)f device:(id<MTLDevice>)d {
    if ((self = [super initWithFrame:f])) {
        _colorPixelFormat = MTLPixelFormatBGRA8Unorm; _sampleCount = 1; _clearColor = MTLClearColorMake(0, 0, 0, 1); _clearDepth = 1;
        _preferredFramesPerSecond = 60; _autoResizeDrawable = _framebufferOnly = YES;
        _depthStencilAttachmentTextureUsage = _multisampleColorAttachmentTextureUsage = MTLTextureUsageRenderTarget; _depthStencilStorageMode = MTLStorageModePrivate;
        self.wantsLayer = YES;
        self.metal.pixelFormat = _colorPixelFormat;
        self.device = d;
        [self fit];
        [self follow];
    }
    return self;
}
- (instancetype)initWithFrame:(NSRect)f { return [self initWithFrame:f device:nil]; }
- (void)dealloc { [_link invalidate]; }
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (CAMetalLayer *)metal { return (CAMetalLayer *)self.layer; }
- (id<MTLDevice>)preferredDevice { return self.metal.preferredDevice; }
- (CGSize)preferredDrawableSize { return self.bounds.size; }
- (void)setDevice:(id<MTLDevice>)d { _device = d; self.metal.device = d; [self again]; }
- (void)setColorPixelFormat:(MTLPixelFormat)f { _colorPixelFormat = f; self.metal.pixelFormat = f; [self again]; }
- (void)setDepthStencilPixelFormat:(MTLPixelFormat)f { _depthStencilPixelFormat = f; _depth = nil; }
- (void)setDepthStencilAttachmentTextureUsage:(MTLTextureUsage)u { _depthStencilAttachmentTextureUsage = u; _depth = nil; }
- (void)setDepthStencilStorageMode:(MTLStorageMode)m { _depthStencilStorageMode = m; _depth = nil; }
- (void)setSampleCount:(NSUInteger)n { _sampleCount = MAX(n, 1); [self again]; }
- (void)setFramebufferOnly:(BOOL)on { _framebufferOnly = on; self.metal.framebufferOnly = on; }
- (void)setPresentsWithTransaction:(BOOL)on { _presentsWithTransaction = on; self.metal.presentsWithTransaction = on; }
- (void)setColorspace:(CGColorSpaceRef)c { self.metal.colorspace = c; }
- (CGColorSpaceRef)colorspace { return self.metal.colorspace; }
- (void)setDelegate:(id<KitMetalDelegate>)d { _delegate = d; _told = NO; }
- (void)again { _drawable = nil; _depth = _samples = nil; }
- (void)releaseDrawables { [self again]; }
- (CGSize)drawableSize { return self.metal.drawableSize; }
- (void)setDrawableSize:(CGSize)s {
    if (s.width < 1 || s.height < 1 || CGSizeEqualToSize(s, self.metal.drawableSize)) return;
    self.metal.drawableSize = s;
    [self again];
    _told = _delegate != nil;
    if ([(id)_delegate respondsToSelector:@selector(mtkView:drawableSizeWillChange:)]) [_delegate mtkView:self drawableSizeWillChange:s];
}
- (void)fit { if (_autoResizeDrawable) self.drawableSize = self.bounds.size; }
- (void)setFrameSize:(NSSize)s { [super setFrameSize:s]; [self fit]; }

- (id<MTLTexture>)target:(MTLPixelFormat)f usage:(MTLTextureUsage)u mode:(MTLStorageMode)m samples:(NSUInteger)n {
    CGSize s = self.drawableSize;
    if (f == MTLPixelFormatInvalid || !_device || s.width < 1 || s.height < 1) return nil;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:(NSUInteger)s.width height:(NSUInteger)s.height mipmapped:NO];
    d.usage = u; d.storageMode = m;
    if (n > 1) { d.textureType = MTLTextureType2DMultisample; d.sampleCount = n; }
    return [_device newTextureWithDescriptor:d];
}
- (id<MTLTexture>)depthStencilTexture { return _depth ?: (_depth = [self target:_depthStencilPixelFormat usage:_depthStencilAttachmentTextureUsage mode:_depthStencilStorageMode samples:_sampleCount]); }
- (id<MTLTexture>)multisampleColorTexture { return _sampleCount < 2 ? nil : _samples ?: (_samples = [self target:_colorPixelFormat usage:_multisampleColorAttachmentTextureUsage mode:MTLStorageModePrivate samples:_sampleCount]); }
- (id<CAMetalDrawable>)currentDrawable { return _drawable ?: (_drawable = _device ? [self.metal nextDrawable] : nil); }
- (MTLRenderPassDescriptor *)currentRenderPassDescriptor {
    id<MTLTexture> to = self.currentDrawable.texture, many = self.multisampleColorTexture, depth = self.depthStencilTexture;
    if (!to) return nil;
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    MTLRenderPassColorAttachmentDescriptor *c = p.colorAttachments[0];
    c.texture = many ?: to; c.resolveTexture = many ? to : nil;
    c.loadAction = MTLLoadActionClear; c.storeAction = many ? MTLStoreActionMultisampleResolve : MTLStoreActionStore; c.clearColor = _clearColor;
    MTLPixelFormat f = _depthStencilPixelFormat;
    BOOL both = f == MTLPixelFormatDepth32Float_Stencil8 || f == 255 /* Depth24Unorm_Stencil8 */, stencil = f == MTLPixelFormatStencil8;
    if (depth && !stencil) { p.depthAttachment.texture = depth; p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.storeAction = MTLStoreActionDontCare; p.depthAttachment.clearDepth = _clearDepth; }
    if (depth && (stencil || both)) { p.stencilAttachment.texture = depth; p.stencilAttachment.loadAction = MTLLoadActionClear; p.stencilAttachment.storeAction = MTLStoreActionDontCare; p.stencilAttachment.clearStencil = _clearStencil; }
    return p;
}

- (void)draw {
    if (_drawing) return;
    _drawing = YES;
    @autoreleasepool {
        if (!_told && _delegate) { _told = YES; if ([(id)_delegate respondsToSelector:@selector(mtkView:drawableSizeWillChange:)]) [_delegate mtkView:self drawableSizeWillChange:self.drawableSize]; }
        if (_delegate) [_delegate drawInMTKView:self];
        else if ([self methodForSelector:@selector(drawRect:)] != [NSView instanceMethodForSelector:@selector(drawRect:)]) [self drawRect:self.bounds];
        _drawable = nil;
    }
    _drawing = NO;
}
/* Drawn once when asked, if the view does not draw by itself. NSView would paint into a bitmap here. */
- (void)displayIfNeeded { if (self.needsDisplay) { self.needsDisplay = NO; if (_enableSetNeedsDisplay && self.window) [self draw]; } for (NSView *v in self.subviews) [(id)v displayIfNeeded]; }
- (void)kitTick { if (self.window && !kit_waits()) [self draw]; }
- (void)follow {
    BOOL runs = !_paused && !_enableSetNeedsDisplay;
    if (runs && !_link) {
        KitMetalTick *t = [KitMetalTick new];
        t->view = self;
        _link = [CADisplayLink displayLinkWithTarget:t selector:@selector(tick:)];
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    float n = MAX(1, MIN(_preferredFramesPerSecond ?: 60, kit_rate));
    _link.preferredFrameRateRange = CAFrameRateRangeMake(MIN(n, 30), n, n);
    _link.paused = !runs;
}
- (void)setPaused:(BOOL)on { _paused = on; [self follow]; }
- (void)setEnableSetNeedsDisplay:(BOOL)on { _enableSetNeedsDisplay = on; [self follow]; }
- (void)setPreferredFramesPerSecond:(NSInteger)n { _preferredFramesPerSecond = n; [self follow]; }
@end
