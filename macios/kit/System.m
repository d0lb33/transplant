/* Where the game is, where it can write, how it loads its libraries, how it starts and how it ends. */
#import "Kit.h"
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <pthread.h>
#import <pwd.h>
#import <setjmp.h>
#import <spawn.h>
#import <stdatomic.h>
#import <sys/mman.h>
#import <sys/stat.h>
#include "../../runtime/m64/luajit_memory.h"

NSURL *kit_app, *kit_data;
static NSString *program;                           // the game's executable, now a library
static struct { uintptr_t from, to; } code[256];
static atomic_int parts;
static jmp_buf out;
static atomic_int over, back;
static int code_out;

// ---- the log -------------------------------------------------------------------------------------------------------

void kit_say(NSString *line) { fprintf(stderr, "Transplant Mac: %s\n", line.UTF8String); }
void kit_once(NSString *line) {
    static NSMutableSet *said; static dispatch_once_t once;
    dispatch_once(&once, ^{ said = [NSMutableSet new]; });
    @synchronized (said) { if ([said containsObject:line]) return; [said addObject:line]; }
    kit_say(line);
}
/* Called by the entry points that tools/mac_port.py makes for what neither iOS nor this library has. */
void kit_missing(const char *what);
void kit_missing(const char *what) { kit_once([NSString stringWithFormat:@"missing %s", what]); }
/* This library has a dlsym and a dlopen of its own, so a plain call to either would come back here. The app gives iOS's. */
static void *(*find)(void *, const char *);
static void *(*load)(const char *, int);
void *kit_real(const char *name) {
    static void *places[4]; static dispatch_once_t once;
    dispatch_once(&once, ^{
        load = find(RTLD_DEFAULT, "dlopen");
        const char *in[] = {"/usr/lib/libSystem.B.dylib", "/System/Library/Frameworks/Foundation.framework/Foundation", "/System/Library/Frameworks/Metal.framework/Metal", "/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox"};
        for (int i = 0; i < 4; i++) places[i] = load(in[i], RTLD_LAZY);
    });
    void *p = NULL;
    for (int i = 0; i < 4 && !p; i++) p = find(places[i], name);
    return p;
}
void kit_swap(Class cls, SEL sel, IMP (^with)(IMP)) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP old = method_getImplementation(m), made = with(old);
    if (!class_addMethod(cls, sel, made, method_getTypeEncoding(m))) method_setImplementation(m, made);
}

// ---- whose code is asking ------------------------------------------------------------------------------------------

static void loaded(const struct mach_header *h, intptr_t slide) {
    Dl_info i;
    if (!kit_app || !dladdr(h, &i) || !i.dli_fname) return;
    NSString *real = @(i.dli_fname).stringByResolvingSymlinksInPath;
    if (![real hasPrefix:kit_app.path.stringByResolvingSymlinksInPath]) return;
    const struct load_command *c = (const void *)((const struct mach_header_64 *)h + 1);
    uintptr_t end = 0;
    for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) if (c->cmd == LC_SEGMENT_64) {
        const struct segment_command_64 *s = (const void *)c;
        if (!strcmp(s->segname, "__TEXT")) end = s->vmaddr + slide + s->vmsize;
    }
    int n = parts;
    if (n < 256) { code[n].from = (uintptr_t)h; code[n].to = end; parts = n + 1; }
}
/* An Intel game is translated: its code is a library like any other, but its data, and so its classes, lie at addresses of
 * their own (tools/build_m64.py). They are taken before anything else can be there. */
static BOOL take(NSDictionary *images) {
    uint64_t at = [images[@"Base"] unsignedLongLongValue], size = [images[@"Size"] unsignedLongLongValue];
    vm_address_t got = (vm_address_t)at;
    kern_return_t r = vm_allocate(mach_task_self(), &got, (vm_size_t)size, VM_FLAGS_FIXED);
    if (r) { SAY(@"no room for the game at %#llx, %llu MB: %s", at, size >> 20, mach_error_string(r)); return NO; }
    int n = parts;
    code[n].from = (uintptr_t)at; code[n].to = (uintptr_t)(at + size); parts = n + 1;
    return YES;
}
BOOL kit_from_game(const void *p) { for (int i = 0; i < parts; i++) if ((uintptr_t)p >= code[i].from && (uintptr_t)p < code[i].to) return YES; return NO; }
#define CALLER kit_from_game(__builtin_return_address(0))

// ---- places --------------------------------------------------------------------------------------------------------

static NSBundle *bundle(void) { static NSBundle *b; static dispatch_once_t once; dispatch_once(&once, ^{ b = [NSBundle bundleWithURL:kit_app]; }); return b; }
static NSString *home(void) { return kit_data.path; }
NSString *kit_home(void) __asm("_NSHomeDirectory");
NSString *kit_home(void) { return home(); }
NSString *kit_home_of(NSString *u) __asm("_NSHomeDirectoryForUser");
NSString *kit_home_of(NSString *u) { return home(); }
CFBundleRef kit_cfmain(void) __asm("_CFBundleGetMainBundle");
CFBundleRef kit_cfmain(void) { static CFBundleRef b; static dispatch_once_t once; dispatch_once(&once, ^{ b = CFBundleCreate(NULL, (__bridge CFURLRef)kit_app); }); return b; }
CFURLRef kit_cfhome(void) __asm("_CFCopyHomeDirectoryURL");
CFURLRef kit_cfhome(void) { return (CFURLRef)CFBridgingRetain(kit_data); }
int kit_exe(char *buf, uint32_t *size) __asm("__NSGetExecutablePath");
int kit_exe(char *buf, uint32_t *size) {
    const char *p = program.fileSystemRepresentation;
    uint32_t n = (uint32_t)strlen(p) + 1;
    if (!buf || *size < n) { *size = n; return -1; }
    memcpy(buf, p, n);
    return 0;
}
/* The game's home, and only the game's: Transplant and iOS go on in the same process with theirs. */
char *kit_getenv(const char *name) __asm("_getenv");
char *kit_getenv(const char *name) {
    static char *(*real)(const char *);
    if (!real) real = kit_real("getenv");
    if (name && kit_data && (!strcmp(name, "HOME") || !strcmp(name, "CFFIXED_USER_HOME"))) return (char *)kit_data.fileSystemRepresentation;
    return real(name);
}
static struct passwd *mine(struct passwd *p) { if (p) p->pw_dir = (char *)strdup(home().fileSystemRepresentation); return p; }
struct passwd *kit_pw(uid_t u) __asm("_getpwuid");
struct passwd *kit_pw(uid_t u) {
    static struct passwd made = {.pw_name = "player", .pw_passwd = "", .pw_gecos = "Player", .pw_shell = "/bin/sh", .pw_class = ""};
    struct passwd *(*real)(uid_t) = kit_real("getpwuid");
    struct passwd *p = real(u);
    if (p) made.pw_uid = p->pw_uid, made.pw_gid = p->pw_gid; else made.pw_uid = u;
    if (!made.pw_dir) mine(&made);
    return &made;
}
/* The Mac's folders for a user are inside the game's own, so nothing of it lands beside other games' files. */
static NSString *folder(NSUInteger which) {
    switch (which) {
        case NSLibraryDirectory: return @"Library"; case NSDocumentDirectory: return @"Documents"; case NSCachesDirectory: return @"Library/Caches";
        case NSApplicationSupportDirectory: return @"Library/Application Support"; case NSDesktopDirectory: return @"Desktop"; case NSDownloadsDirectory: return @"Downloads";
        case NSMoviesDirectory: return @"Movies"; case NSMusicDirectory: return @"Music"; case NSPicturesDirectory: return @"Pictures";
        case 32 /* NSPreferencePanesDirectory is not here */: return nil;
        default: return nil;
    }
}
static NSString *place(NSUInteger which) {
    NSString *f = folder(which);
    if (!f) return nil;
    NSString *p = [home() stringByAppendingPathComponent:f];
    [NSFileManager.defaultManager createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
    return p;
}
NSArray *kit_places(NSUInteger which, NSUInteger domain, BOOL whole) __asm("_NSSearchPathForDirectoriesInDomains");
NSArray *kit_places(NSUInteger which, NSUInteger domain, BOOL whole) { NSString *p = domain & 1 ? place(which) : nil; return p ? @[p] : @[]; }
int kit_ref(uint32_t t, uint16_t dom, uint8_t c, void *ref) __asm("_FSFindFolder");
int kit_ref(uint32_t t, uint16_t dom, uint8_t c, void *ref) { return -43; }

static IMP tilde_was;
static NSString *tilde(NSString *me, SEL s) {
    if (CALLER && [me hasPrefix:@"~"] && (me.length == 1 || [me characterAtIndex:1] == '/')) return [home() stringByAppendingString:[me substringFromIndex:1]];
    return ((NSString *(*)(id, SEL))tilde_was)(me, s);
}
static void places(void) {
    tilde_was = method_getImplementation(class_getInstanceMethod(NSString.class, @selector(stringByExpandingTildeInPath)));
    method_setImplementation(class_getInstanceMethod(NSString.class, @selector(stringByExpandingTildeInPath)), (IMP)tilde);
    Method m = class_getClassMethod(NSBundle.class, @selector(mainBundle));
    NSBundle *(*old)(id, SEL) = (void *)method_getImplementation(m);
    // The block's own frame is between the game and this code, so the caller is read by a function that has none
    extern IMP kit_main_was; kit_main_was = (IMP)old;
    extern NSBundle *kit_main(id, SEL);
    method_setImplementation(m, (IMP)kit_main);
    m = class_getInstanceMethod(NSFileManager.class, @selector(URLsForDirectory:inDomains:));
    extern IMP kit_urls_was, kit_url_was, kit_home_was; extern NSArray *kit_urls(id, SEL, NSUInteger, NSUInteger); extern NSURL *kit_url(id, SEL, NSUInteger, NSUInteger, NSURL *, BOOL, NSError **); extern NSURL *kit_home_url(id, SEL);
    kit_urls_was = method_setImplementation(m, (IMP)kit_urls);
    kit_url_was = method_setImplementation(class_getInstanceMethod(NSFileManager.class, @selector(URLForDirectory:inDomain:appropriateForURL:create:error:)), (IMP)kit_url);
    m = class_getInstanceMethod(NSFileManager.class, @selector(homeDirectoryForCurrentUser));
    if (m) kit_home_was = method_setImplementation(m, (IMP)kit_home_url);
    else class_addMethod(NSFileManager.class, @selector(homeDirectoryForCurrentUser), (IMP)kit_home_url, "@@:");
}
IMP kit_main_was, kit_urls_was, kit_url_was, kit_home_was;
NSBundle *kit_main(id me, SEL s) { return CALLER ? bundle() : ((NSBundle *(*)(id, SEL))kit_main_was)(me, s); }
NSArray *kit_urls(id me, SEL s, NSUInteger d, NSUInteger dom) {
    if (!CALLER) return ((NSArray *(*)(id, SEL, NSUInteger, NSUInteger))kit_urls_was)(me, s, d, dom);
    NSString *p = dom & 1 ? place(d) : nil;
    return p ? @[[NSURL fileURLWithPath:p isDirectory:YES]] : @[];
}
NSURL *kit_url(id me, SEL s, NSUInteger d, NSUInteger dom, NSURL *near, BOOL create, NSError **e) {
    NSString *p = CALLER && dom == 1 ? place(d) : nil;
    return p ? [NSURL fileURLWithPath:p isDirectory:YES] : ((NSURL *(*)(id, SEL, NSUInteger, NSUInteger, NSURL *, BOOL, NSError **))kit_url_was)(me, s, d, dom, near, create, e);
}
NSURL *kit_home_url(id me, SEL s) { return CALLER || !kit_home_was ? kit_data : ((NSURL *(*)(id, SEL))kit_home_was)(me, s); }

// ---- libraries and programs ----------------------------------------------------------------------------------------

/* The game's own libraries are where they were in its folder. The Mac's are iOS's, or this one. */
static NSArray<NSString *> *libraries;             // all of the game's code, by its place in the package
static NSString *package;
static NSString *library(const char *name, const void *caller) {
    NSString *n = @(name), *dir = program.stringByDeletingLastPathComponent, *near = dir;
    Dl_info who;
    if (kit_from_game(caller) && dladdr(caller, &who) && who.dli_fname) near = @(who.dli_fname).stringByDeletingLastPathComponent;
    if ([n hasPrefix:@"@executable_path/"]) return [dir stringByAppendingPathComponent:[n substringFromIndex:17]].stringByStandardizingPath;
    if ([n hasPrefix:@"@loader_path/"]) return [near stringByAppendingPathComponent:[n substringFromIndex:13]].stringByStandardizingPath;
    if ([n hasPrefix:@"@rpath/"]) {
        for (NSString *at in @[@"../Frameworks", @".", @"../Libraries", @"../PlugIns", @"../Resources", @"../lib"]) {
            NSString *f = [[dir stringByAppendingPathComponent:at] stringByAppendingPathComponent:[n substringFromIndex:7]].stringByStandardizingPath;
            if ([NSFileManager.defaultManager fileExistsAtPath:f]) return f;
        }
        for (NSString *at in libraries) if ([at hasSuffix:[n substringFromIndex:6]]) return [package stringByAppendingPathComponent:at];      // by a search path of its own
        return n;
    }
    if (![n hasPrefix:@"/"] && ![n containsString:@"/"]) for (NSString *at in @[dir, near, [dir stringByAppendingPathComponent:@"../Frameworks"]]) {
        NSString *f = [at stringByAppendingPathComponent:n].stringByStandardizingPath;
        if ([NSFileManager.defaultManager fileExistsAtPath:f]) return f;
    }
    return n;
}
static void *self_handle(void) { static void *h; if (!h) { Dl_info i; dladdr((void *)kit_say, &i); h = ((void *(*)(const char *, int))kit_real("dlopen"))(i.dli_fname, RTLD_NOW | RTLD_LOCAL); } return h; }
void *kit_dlopen(const char *name, int mode) __asm("_dlopen");
void *kit_dlopen(const char *name, int mode) {
    void *(*real)(const char *, int) = kit_real("dlopen");
    if (!name) return real(name, mode);
    if (!strncmp(name, "/System/", 8) || !strncmp(name, "/usr/lib/", 9)) {
        // SDL opens OpenGL's before it chooses Metal. That it can not be used shows when a game asks for a context
        return self_handle();
    }
    void *h = real(library(name, __builtin_return_address(0)).fileSystemRepresentation, mode);
    if (!h) kit_once([NSString stringWithFormat:@"could not load %s", name]);
    return h;
}
bool kit_preflight(const char *name) __asm("_dlopen_preflight");
bool kit_preflight(const char *name) { return !strncmp(name, "/System/", 8) || [NSFileManager.defaultManager fileExistsAtPath:library(name, __builtin_return_address(0))]; }
/* A game finds by name what it would find by linking: this library first, then iOS. */
void *kit_dlsym(void *h, const char *name) __asm("_dlsym");
void *kit_dlsym(void *h, const char *name) {
    if (h == RTLD_DEFAULT || h == RTLD_NEXT || h == RTLD_SELF || h == RTLD_MAIN_ONLY) {
        void *p = find(self_handle(), name);
        if (p) return p;
        for (int i = 0; i < parts; i++) { Dl_info d; if (dladdr((void *)code[i].from, &d)) { void *lib = load(d.dli_fname, RTLD_NOLOAD); if (lib && (p = find(lib, name))) return p; } }
        return NULL;
    }
    return find(h, name);
}
static int refused(void) { kit_once(@"the game tried to start another program, which iOS does not allow"); errno = EPERM; return EPERM; }
int kit_spawn(pid_t *p, const char *f, const void *a, const void *b, char *const v[], char *const e[]) __asm("_posix_spawn");
int kit_spawn(pid_t *p, const char *f, const void *a, const void *b, char *const v[], char *const e[]) { return refused(); }
int kit_spawnp(pid_t *p, const char *f, const void *a, const void *b, char *const v[], char *const e[]) __asm("_posix_spawnp");
int kit_spawnp(pid_t *p, const char *f, const void *a, const void *b, char *const v[], char *const e[]) { return refused(); }
pid_t kit_fork(void) __asm("_fork");
pid_t kit_fork(void) { refused(); return -1; }
int kit_system(const char *c) __asm("_system");
int kit_system(const char *c) { if (!c) return 0; refused(); return -1; }
FILE *kit_popen(const char *c, const char *m) __asm("_popen");
FILE *kit_popen(const char *c, const char *m) { refused(); return NULL; }
void kit_write_protect(int on) __asm("_pthread_jit_write_protect_np");
void kit_write_protect(int on) { }
int kit_can_protect(void) __asm("_pthread_jit_write_protect_supported_np");
int kit_can_protect(void) { return 0; }
/* iOS ends an app that runs code which it wrote itself, without a word. So a game is refused such memory. Most engines for
 * scripts have an interpreter for that case. LuaJIT asks for plain memory beside its own code first and gives up only then in a
 * way that lets the script go on: with that memory in hand it ends the game. So that is refused (runtime/m64/luajit_memory.h).
 * One with a size of its own is not known by it: memory that is wished for beside code comes from farther away, where an older
 * LuaJIT does not take it. A wish is all that it is, for mmap. */
static int written(void) { kit_once(@"the game wanted to write code while it runs, which iOS does not allow. Its scripts may be slower"); errno = EACCES; return -1; }
void *kit_mmap(void *at, size_t n, int prot, int flags, int fd, off_t off) __asm("_mmap");
void *kit_mmap(void *at, size_t n, int prot, int flags, int fd, off_t off) {
    static void *(*real)(void *, size_t, int, int, int, off_t);
    if (!real) real = kit_real("mmap");
    if (prot & PROT_EXEC || flags & MAP_JIT) { written(); return MAP_FAILED; }
    const uintptr_t near = 160 << 20;               // as far as a branch goes, and some more
    uintptr_t from = (uintptr_t)__builtin_return_address(0), wish = (uintptr_t)at;
    if (flags & MAP_ANON && !(flags & MAP_FIXED))
        for (int i = 0; i < parts; i++) if (from >= code[i].from && from < code[i].to && luajit_writes_code(from, code[i].from, code[i].to, n)) { written(); errno = ENOMEM; return MAP_FAILED; }
#define FAR(p) ((p) > from + near || (p) + n + near < from)
    if (!at || flags & MAP_FIXED || !(flags & MAP_ANON) || FAR(wish)) return real(at, n, prot, flags, fd, off);
    static _Atomic uintptr_t last;                  // where there was room before
    const uintptr_t places[] = {last, from + 2 * near, from + 4 * near, from + 8 * near, 0x7000000000, 0x300000000, from - 2 * near};
    for (int i = 0; i < 7; i++) {
        if (!places[i]) continue;
        char *p = real((void *)(places[i] & ~0x3ffful), n, prot, flags, fd, off);
        if (p == MAP_FAILED) return p;
        if (FAR((uintptr_t)p)) { last = (uintptr_t)p + n; return p; }
        munmap(p, n);
    }
    return real(at, n, prot, flags, fd, off);
}
int kit_mprotect(void *at, size_t n, int prot) __asm("_mprotect");
int kit_mprotect(void *at, size_t n, int prot) {
    static int (*real)(void *, size_t, int);
    if (!real) real = kit_real("mprotect");
    return prot & PROT_EXEC ? written() : real(at, n, prot);
}
kern_return_t kit_vm_protect(vm_map_t task, vm_address_t at, vm_size_t n, boolean_t most, vm_prot_t prot) __asm("_vm_protect");
kern_return_t kit_vm_protect(vm_map_t task, vm_address_t at, vm_size_t n, boolean_t most, vm_prot_t prot) {
    static kern_return_t (*real)(vm_map_t, vm_address_t, vm_size_t, boolean_t, vm_prot_t);
    if (!real) real = kit_real("vm_protect");
    if (prot & VM_PROT_EXECUTE && !most) { written(); return KERN_PROTECTION_FAILURE; }
    return real(task, at, n, most, prot);
}
extern void sys_icache_invalidate(void *, size_t);
void kit_cache(char *a, char *b) __asm("___clear_cache");
void kit_cache(char *a, char *b) { sys_icache_invalidate(a, b - a); }

// ---- the end -------------------------------------------------------------------------------------------------------

/* What the game asked to have done at its end, such as saving, and the destructors of its C++ objects. Not those of iOS. */
static void finish(void) {
    static atomic_int once;
    struct range { const void *at; size_t size; } all[256];
    void (*run)(const struct range *, unsigned) = kit_real("__cxa_finalize_ranges");
    if (atomic_exchange(&once, 1) || !run) return;
    int n = parts;
    for (int i = 0; i < n; i++) all[i] = (struct range){(void *)code[i].from, code[i].to - code[i].from};
    run(all, (unsigned)n);
}
/* The game's other threads can not be ended. They wait where they ask for the next picture, and nothing sounds. */
static void rest(void) { kit_keep_prefs(); fflush(NULL); kit_stop_links(); kit_silence(); kit_rest(); atomic_store(&back, 1); }
void kit_check_leave(void) { if (atomic_exchange(&over, 0)) { rest(); longjmp(out, 1); } }
static void leave(int status) __attribute__((noreturn));
static void leave(int status) {
    kit_keep_prefs();
    if (!over) code_out = status;
    over = 1;
    if (NSThread.isMainThread) kit_check_leave();
    kit_wake();
    // If the game's main thread never looks again, there is no way back into the library
    for (int i = 0; i < 60 && !back; i++) [NSThread sleepForTimeInterval:0.05];
    while (back) [NSThread sleepForTimeInterval:3600];
    kit_say(@"the game ended while its main thread was busy");
    ((void (*)(int))kit_real("_exit"))(status);
    __builtin_unreachable();
}
void kit_leave(int status) { finish(); leave(status); }
void kit_exit(int status) __asm("_exit") __attribute__((noreturn));
void kit_exit(int status) { SAY(@"the game ended with code %d", status); kit_leave(status); }
void kit_exit_now(int status) __asm("__exit") __attribute__((noreturn));
void kit_exit_now(int status) { SAY(@"the game ended at once with code %d", status); leave(status); }
void kit_exit_c(int status) __asm("__Exit") __attribute__((noreturn));
void kit_exit_c(int status) { kit_exit_now(status); }

// ---- the start -----------------------------------------------------------------------------------------------------

/* An app whose main program is NSApplicationMain names its first object in a nib. The object that says it is the
 * application's delegate is what the nib would have made. */
int NSApplicationMain(int argc, const char *argv[]) {
    NSDictionary *info = bundle().infoDictionary;
    Class app = NSClassFromString(info[@"NSPrincipalClass"] ?: @"NSApplication") ?: NSApplication.class;
    NSApplication *a = [app performSelector:@selector(sharedApplication)];
    if (!a.delegate) {
        Protocol *p = NSProtocolFromString(@"NSApplicationDelegate");
        unsigned n;
        Class *all = objc_copyClassList(&n);
        for (unsigned i = 0; i < n && !a.delegate; i++) {
            const char *from = class_getImageName(all[i]);
            BOOL its = kit_from_game((__bridge void *)all[i]) || (from && [@(from).stringByResolvingSymlinksInPath hasPrefix:kit_app.path.stringByResolvingSymlinksInPath]);
            if (!its || !p || !class_conformsToProtocol(all[i], p)) continue;
            static id kept;
            kept = [all[i] new];
            a.delegate = kept;
            SAY(@"%s is the application's delegate", class_getName(all[i]));
        }
        free(all);
    }
    [a performSelector:@selector(run)];
    return 0;
}

static int (*entry(const char *image))(int, const char **, const char **, const char **) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        if (![@(_dyld_get_image_name(i)).stringByResolvingSymlinksInPath isEqual:@(image).stringByResolvingSymlinksInPath]) continue;
        const struct load_command *c = (const void *)(h + 1);
        for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize))
            if (c->cmd == LC_MAIN) return (void *)((const char *)h + ((const struct entry_point_command *)c)->entryoff);
    }
    return NULL;
}

/* Runs the game until it ends and returns its exit code. The main thread is the game's meanwhile, and lets UIKit work
 * whenever the game asks for events. */
__attribute__((visibility("default"))) int transplant_mac_start(UIView *view, NSBundle *from, NSURL *data, NSArray<NSString *> *options, void *(*lookup)(void *, const char *)) {
    find = lookup;
    package = from.bundlePath;
    NSDictionary *images = [from objectForInfoDictionaryKey:@"TransplantImages"];
    if (images && !take(images)) return -1;
    libraries = [from objectForInfoDictionaryKey:@"TransplantCode"];
    NSString *exe = [from objectForInfoDictionaryKey:@"TransplantProgram"], *app = [from objectForInfoDictionaryKey:@"TransplantApp"];
    kit_app = [from.bundleURL URLByAppendingPathComponent:app];
    kit_data = data;
    program = [from.bundlePath stringByAppendingPathComponent:exe];
    for (NSString *f in @[@"Library/Application Support", @"Library/Preferences", @"Library/Caches", @"Documents"])
        [NSFileManager.defaultManager createDirectoryAtURL:[data URLByAppendingPathComponent:f] withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *more = [from objectForInfoDictionaryKey:@"TransplantEnvironment"];
    for (NSString *k in more) setenv(k.UTF8String, [more[k] UTF8String], 1);
    NSDictionary *links = [from objectForInfoDictionaryKey:@"TransplantLinks"];      // a package holds files only
    for (NSString *name in links) {
        NSString *at = [from.bundlePath stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(at.fileSystemRepresentation, &st) && symlink([links[name] fileSystemRepresentation], at.fileSystemRepresentation)) SAY(@"no link at %@: %s", name, strerror(errno));
    }
    places();
    kit_prefs();
    kit_metal();
    kit_frames();
    kit_pads();
    kit_forward();
    kit_open(view);
    _dyld_register_func_for_add_image(loaded);
    if (setjmp(out)) return code_out;               // from here on the game can end: loading runs its constructors
    // What those may ask for is ready by now
    SAY(@"loading %@", exe.lastPathComponent);
    void *lib = ((void *(*)(const char *, int))kit_real("dlopen"))(program.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (!lib) { SAY(@"%s", dlerror()); return -1; }
    int (*start)(int, const char **, const char **, const char **) = entry(program.fileSystemRepresentation);
    int (*translated)(const char *, int, const char **, const char **, const char **) = images ? find(lib, "transplant_intel_main") : NULL;
    if (!start && !translated) { kit_say(@"no start in the game's program"); return -1; }
    BOOL inside = [app.pathExtension isEqual:@"app"];
    // An app that is opened from the Finder starts in the root folder. A plain program is started from its own
    [NSFileManager.defaultManager changeCurrentDirectoryPath:inside ? data.path : program.stringByDeletingLastPathComponent];
    NSArray<NSString *> *extra = options ?: [from objectForInfoDictionaryKey:@"DAISYArguments"];
    const char **argv = calloc(extra.count + 2, sizeof *argv);
    argv[0] = strdup(program.fileSystemRepresentation);
    for (NSUInteger i = 0; i < extra.count; i++) argv[i + 1] = strdup(extra[i].UTF8String);
    extern char **environ;
    int count = 0;
    while (environ[count]) count++;
    const char **env = calloc((size_t)count + 2, sizeof *env), *mine = strdup([@"HOME=" stringByAppendingString:data.path].UTF8String);
    int n = 0;
    for (int i = 0; i < count; i++) if (strncmp(environ[i], "HOME=", 5)) env[n++] = environ[i];
    env[n] = mine;
    const char *apple[] = {argv[0], NULL};
    SAY(@"starting, with a stack of %zu KB", pthread_get_stacksize_np(pthread_self()) >> 10);
    int code = translated ? translated([package stringByAppendingPathComponent:images[@"Folder"]].fileSystemRepresentation, (int)extra.count + 1, argv, env, apple)
                          : start((int)extra.count + 1, argv, env, apple);
    finish();
    rest();
    return code;
}
