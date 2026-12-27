#import <Foundation/Foundation.h>
#import <dlfcn.h>
#define SDL_MAIN_HANDLED
#include "SDL.h"
#include "SDL_syswm.h"
#import <UIKit/UIKit.h>

static __weak UIWindowScene *gameScene;
static NSString *reportFolder;
static NSUInteger frames, touches;
static uint32_t changed, checksum;
static int textureWidth, textureHeight;

// Keep a small on-device checkpoint. No pixels or touch coordinates leave the game.
static void checkpoint(NSString *status) {
    @autoreleasepool {
        NSString *file = [(reportFolder ?: NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject)
                          stringByAppendingPathComponent:@"MacGame.plist"];
        NSDictionary *report = @{@"status": status, @"build": NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"],
                                 @"frames": @(frames), @"changed": @(changed), @"touches": @(touches),
                                 @"width": @(textureWidth), @"height": @(textureHeight)};
        [report writeToFile:file atomically:YES];
    }
}

int tp_update(SDL_Texture *texture, const SDL_Rect *rect, const void *pixels, int pitch) {
    int result = SDL_UpdateTexture(texture, rect, pixels, pitch);
    if (result == 0 && !rect && pitch > 0 && (frames < 120 || frames % 60 == 0)) {
        Uint32 format;
        if (!SDL_QueryTexture(texture, &format, NULL, &textureWidth, &textureHeight) &&
            !SDL_ISPIXELFORMAT_FOURCC(format) && SDL_BYTESPERPIXEL(format) == 4 &&
            textureWidth <= pitch / 4) {
            uint32_t value = 0;
            for (int y = 0; y < textureHeight; y += 3) {
                const uint8_t *row = (const uint8_t *)pixels + (size_t)y * pitch;
                for (int x = 0; x < textureWidth; x += 3) {
                    uint32_t pixel;
                    memcpy(&pixel, row + x * 4, sizeof(pixel));
                    value = (value * 16777619u) ^ pixel;
                }
            }
            if (value != checksum) changed++;
            checksum = value;
        }
    }
    return result;
}

int tp_poll(SDL_Event *event) {
    int got = SDL_PollEvent(event);
    if (got && event && event->type == SDL_FINGERDOWN) touches++;
    return got;
}

void tp_present(SDL_Renderer *renderer) {
    SDL_RenderPresent(renderer);
    frames++;
    if (frames == 1 || frames == 60 || frames == 120 || frames % 600 == 0)
        checkpoint(@"presenting");
}

@interface MacGameScene : UIResponder <UIWindowSceneDelegate>
@end
@implementation MacGameScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    gameScene = (UIWindowScene *)scene;
}
@end

SDL_Window *tp_window(const char *title, int x, int y, int w, int h, Uint32 flags) {
    if (!gameScene) {
        SDL_SetError("No active window scene");
        return NULL;
    }
    SDL_Window *window = SDL_CreateWindow(title, x, y, w, h, flags | SDL_WINDOW_HIDDEN |
                                          SDL_WINDOW_BORDERLESS | SDL_WINDOW_ALLOW_HIGHDPI);
    if (!window) return NULL;
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_UIKIT) {
        SDL_DestroyWindow(window);
        return NULL;
    }
    UIWindow *ui = info.info.uikit.window;
    ui.windowScene = gameScene;
    ui.frame = gameScene.coordinateSpace.bounds;
    if (!(flags & SDL_WINDOW_HIDDEN)) SDL_ShowWindow(window);
    fprintf(stderr, "DAISY Mac: window %d x %d\n", w, h);
    return window;
}

#ifdef TRANSPLANT_PACKAGE
int transplant_mac_start(UIView *view, NSBundle *bundle, NSURL *root, int (*entry)(int, char **)) {
    gameScene = view.window.windowScene;
    reportFolder = root.path;
    if (![NSFileManager.defaultManager changeCurrentDirectoryPath:root.path]) return 1;
    SDL_SetMainReady();
    SDL_iPhoneSetEventPump(SDL_TRUE);
    const char *program = [bundle.infoDictionary[@"DaisyProgram"] UTF8String];
#else
static int run(int argc, char **argv) {
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"MacGame.dylib"];
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (![[NSFileManager defaultManager] changeCurrentDirectoryPath:documents]) return 1;
    checkpoint(@"loading");
    fprintf(stderr, "DAISY Mac: loading game\n");
    void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        fprintf(stderr, "DAISY Mac: %s\n", dlerror());
        return 1;
    }
    int (*entry)(int, char **) = dlsym(handle, "transplant_main");
    if (!entry) {
        fprintf(stderr, "DAISY Mac: %s\n", dlerror());
        return 1;
    }
    NSBundle *bundle = NSBundle.mainBundle;
    const char *program = argv[0];
#endif
    NSArray<NSString *> *options = [bundle objectForInfoDictionaryKey:@"DAISYArguments"];
    int count = 1 + (int)options.count;
    char **args = calloc(count + 1, sizeof(*args));
    if (!args) return 1;
    args[0] = strdup(program ?: "Game");
    for (int i = 1; i < count; i++) args[i] = strdup(options[i-1].UTF8String);
    SDL_SetHint(SDL_HINT_IOS_HIDE_HOME_INDICATOR, "1");
    SDL_SetHint(SDL_HINT_TOUCH_MOUSE_EVENTS, "1");
    checkpoint(@"starting");
    fprintf(stderr, "DAISY Mac: starting game\n");
    int result = entry(count, args);
#ifdef TRANSPLANT_PACKAGE
    SDL_iPhoneSetEventPump(SDL_FALSE);
#endif
    return result;
}

#ifndef TRANSPLANT_PACKAGE
int main(int argc, char **argv) {
    @autoreleasepool {
        return SDL_UIKitRunApp(argc, argv, run);
    }
}
#endif
