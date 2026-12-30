/* An engine walks up from its EXE, asking Windows for each directory's actual spelling. */
#include "../../w64/k32.c"
#include <assert.h>

const w64_mod *w64_main;
int w64_argc;
char **w64_argv;
uint8_t *w64_teb(void) { static uint8_t teb[8192]; return teb; }
const char *w64_planned_path(const w64_mod *m) { return m == w64_main ? "Engine/Binaries/Win64/MixedCase.exe" : NULL; }
const char *w64_native_image(uint64_t addr) { return NULL; }
const w64_mod *w64_mod_at(uint64_t addr) { return NULL; }

static void command_line(void) {
    static _Alignas(8) uint8_t image[sizeof(w64_mod) + 32];
    w64_mod *exe = (void *)image;
    strcpy(exe->name, "mixedcase.exe");
    char *args[] = {"mixedcase.exe", "one two", "-private-argument", NULL};
    w64_main = exe; w64_argv = args; w64_argc = 3;
    char path[512], expected[1024], actual[1024];
    assert(w_KERNEL32_GetModuleFileNameA(NULL, path, sizeof path));
    assert(!strcmp(path, W64_INSTALL "\\Engine\\Binaries\\Win64\\MixedCase.exe"));
    snprintf(expected, sizeof expected, "\"%s\" \"one two\" -private-argument", path);
    assert(!strcmp(w_KERNEL32_GetCommandLineA(), expected));
    assert(wide(w_KERNEL32_GetCommandLineW(), actual, sizeof actual) && !strcmp(actual, expected));
}

static void search(const uint16_t *path, const char *expected) {
    uint8_t result[592];
    fobj *find = (void *)w_KERNEL32_FindFirstFileExW(path, 0, result, 0, NULL, 0);
    assert(find != (void *)-1 && (result[0] & 0x10));
    char name[256];
    assert(wide((uint16_t *)(result + 44), name, sizeof name));
    if (strcmp(name, expected)) fprintf(stderr, "Found %s, expected %s\n", name, expected);
    assert(!strcmp(name, expected));
    assert(!w_KERNEL32_FindNextFileW(find, result) && *(uint32_t *)(w64_teb() + 0x68) == 18);
    assert(w_KERNEL32_FindClose(find));
}

static void final_path(const char *path, const char *expected) {
    int fd = open(path, O_RDONLY);
    assert(fd >= 0);
    uint64_t h = fd + 0x100;
    uint16_t result[1100] = {1};
    uint32_t size = w_KERNEL32_GetFinalPathNameByHandleW(h, NULL, 0, 0);
    assert(size > 1 && size <= 1100);
    assert(w_KERNEL32_GetFinalPathNameByHandleW(h, result, size - 1, 0) == size && result[0] == 1);
    assert(w_KERNEL32_GetFinalPathNameByHandleW(h, result, size, 0) == size - 1);
    char win[1100], host[1024];
    assert(wide(result, win, sizeof win));
    if (expected && strcmp(win, expected)) fprintf(stderr, "Got %s, expected %s\n", win, expected);
    if (expected) assert(!strcmp(win, expected));
    assert(hpath(win, host, sizeof host));
    struct stat a, b;
    assert(!fstat(fd, &a) && !stat(host, &b) && a.st_dev == b.st_dev && a.st_ino == b.st_ino);
    close(fd);
}

int main(int argc, char **argv) {
    assert(!setenv("W64_ROOT", argv[1], 1));
    if (!strcmp(argv[2], "flat")) {
        unsetenv("W64_SUB");
        search(u"C:/DAISY", "daisy");
        final_path(".", "\\\\?\\C:\\daisy");
        return 0;
    }
    assert(!setenv("W64_SUB", "Engine/Binaries/Win64", 1));
    if (!strcmp(argv[2], "command")) {
        command_line();
        return 0;
    }
    if (!strcmp(argv[2], "handle")) {
        final_path(".", "\\\\?\\C:\\Games\\Transplant");
        final_path("Content/雪.pak", "\\\\?\\C:\\Games\\Transplant\\Content\\雪.pak");
        final_path("../data-old", NULL);  /* a sibling sharing the host prefix */
        return 0;
    }
    assert(!chdir("Engine/Binaries/Win64"));
    const char *cwd = W64_INSTALL "\\Engine\\Binaries\\Win64";
    char path[1024], *part = NULL;
    assert(w_KERNEL32_GetFullPathNameA("C:.", sizeof path, path, &part) == strlen(cwd));
    assert(!strcmp(path, cwd) && part && !strcmp(part, "Win64"));
    assert(w_KERNEL32_GetFullPathNameA("c:", sizeof path, path, NULL) == strlen(cwd));
    assert(!strcmp(path, cwd));
    w_KERNEL32_GetFullPathNameA("C:..", sizeof path, path, NULL);
    assert(!strcmp(path, W64_INSTALL "\\Engine\\Binaries"));
    w_KERNEL32_GetFullPathNameA("C:\\", sizeof path, path, NULL);
    assert(!strcmp(path, "C:\\"));
    w_KERNEL32_GetFullPathNameA("D:child", sizeof path, path, NULL);
    assert(!strcmp(path, "D:\\child"));
    uint16_t root[1024];
    assert(w_KERNEL32_GetFullPathNameW(u"C:.", 0, NULL, NULL) == strlen(cwd) + 1);
    assert(w_KERNEL32_GetFullPathNameW(u"C:.", 1024, root, NULL) == strlen(cwd));
    assert(wide(root, path, sizeof path) && !strcmp(path, cwd));
    w_KERNEL32_GetFullPathNameW(u"c:child", 1024, root, NULL);
    assert(wide(root, path, sizeof path) && !strcmp(path, W64_INSTALL "\\Engine\\Binaries\\Win64\\child"));
    assert(w_KERNEL32_GetFullPathNameW(u"../../..", 1024, root, NULL) == strlen(W64_INSTALL));
    search(root, "Transplant");
    search(u"\\\\?\\c:\\GaMeS\\TRANSPLANT", "Transplant");
    search(u"C:/Games/Transplant/", "Transplant");
    search(u"C:/Games/Transplant/Content", "Content");
    search(u"C:/Games/Transplant/con*", "Content");
    search(u"C:/daisy", "daisy");
    uint8_t result[320];
    fobj *find = (void *)w_KERNEL32_FindFirstFileA("C:/Games/Transplant", result);
    assert(find != (void *)-1 && !strcmp((char *)result + 44, "Transplant"));
    assert(w_KERNEL32_FindClose(find));
}
