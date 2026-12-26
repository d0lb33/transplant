/* Standalone probe. No SDK, store, or third-party DLL needed. */
#define API(t) __declspec(dllimport) t
API(void *) LoadLibraryA(const char *);
API(void *) LoadLibraryExA(const char *, void *, unsigned);
API(void *) GetProcAddress(void *, const char *);
API(unsigned) GetModuleFileNameA(void *, char *, unsigned);
API(unsigned) GetLastError(void);
API(unsigned) GetFileAttributesA(const char *);
API(void *) GetStdHandle(unsigned);
API(int) WriteFile(void *, const void *, unsigned, unsigned *, void *);
API(void) ExitProcess(unsigned);
API(int) answer(void);
API(int) IdnToAscii(unsigned, const unsigned short *, int, unsigned short *, int);
static int check(void) {
    /* Real PE import and the fifth argument on the Windows stack. */
    unsigned short ascii[14];
    if (IdnToAscii(0, L"b\u00fccher", -1, 0, 0) != 14 ||
        IdnToAscii(0, L"b\u00fccher", -1, ascii, 13) || GetLastError() != 122 ||
        IdnToAscii(0, L"b\u00fccher", -1, ascii, 14) != 14) return 1;
    for (int i = 0; i < 14; i++) if (ascii[i] != L"xn--bcher-kva"[i]) return 1;
    if (answer() != 42) return 1;
    void *proxy = LoadLibraryA("VERSION");
    if (!proxy || !GetProcAddress(proxy, "GetFileVersionInfoSizeA")) return 2;
    if (GetProcAddress(proxy, "GetFileVersionInfoSizeW") || GetLastError() != 127) return 3;
    /* How a proxy reaches the library it replaces. The replacement lacks the W function. */
    void *own = LoadLibraryA("C:\\Windows\\System32\\version.dll");
    if (!own || own == proxy || !GetProcAddress(own, "GetFileVersionInfoSizeW") || GetProcAddress(own, "answer")) return 3;
    if (LoadLibraryExA("version.dll", 0, 0x800) != own || LoadLibraryExA("version.dll", 0, 0) != proxy ||
        LoadLibraryA("version.dll") != proxy) return 3;
    if (LoadLibraryA("C:\\Windows\\System32\\broken.dll") || GetLastError() != 126 ||
        LoadLibraryA("C:\\Elsewhere\\version.dll")) return 3;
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
