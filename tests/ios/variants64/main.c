/* Standalone probe. No SDK, store, or third-party DLL needed. */
#define API(t) __declspec(dllimport) t
API(void *) LoadLibraryA(const char *);
API(void *) GetProcAddress(void *, const char *);
API(unsigned) GetModuleFileNameA(void *, char *, unsigned);
API(unsigned) GetLastError(void);
API(unsigned) GetFileAttributesA(const char *);
API(void *) GetStdHandle(unsigned);
API(int) WriteFile(void *, const void *, unsigned, unsigned *, void *);
API(void) ExitProcess(unsigned);
API(int) answer(void);
static int check(void) {
    if (answer() != 42) return 1;
    void *proxy = LoadLibraryA("VERSION");
    if (!proxy || !GetProcAddress(proxy, "GetFileVersionInfoSizeA")) return 2;
    if (GetProcAddress(proxy, "GetFileVersionInfoSizeW") || GetLastError() != 127) return 3;
    void *a = LoadLibraryA("One\\plugin.dll"), *b = LoadLibraryA("two/plugin.DLL");
    if (!a || !b || a == b || LoadLibraryA("ONE/plugin.dll") != a) return 4;
    if (LoadLibraryA("absent\\plugin.dll") || GetLastError() != 126) return 5;
    void *optional = LoadLibraryA("steam_api64.dll");
#ifdef OWN
    if (!optional || !GetProcAddress(optional, "answer") || GetProcAddress(optional, "SteamAPI_Init")) return 5;
#else
    if (optional) return 5;
#endif
    if (((int (*)(void))GetProcAddress(a, "answer"))() != 1 ||
        ((int (*)(void))GetProcAddress(b, "answer"))() != 2) return 6;
    char path[512];
    if (!GetModuleFileNameA(a, path, sizeof path) || path[9] != 'O') return 7;
    if (GetFileAttributesA("near.txt") == ~0u) return 8;
    if (LoadLibraryA("broken.dll") || GetLastError() != 1114 || LoadLibraryA("broken.dll")) return 9;
    return 0;
}
void entry(void) {
    int code = check();
    char message[] = "variants64: 0\n";
    message[12] += code;
    unsigned wrote;
    WriteFile(GetStdHandle(-12), message, sizeof message - 1, &wrote, 0);
    ExitProcess(code);
}
