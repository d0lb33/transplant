/* Files Test: a small Windows game that opens a file and saves one through the windows of its system (files_game.sh). It says in
 * its log what it was given: "files: opened <path>", what stands in the file, and "files: saved <path>". */
#ifdef _WIN64
#define API(t) __declspec(dllimport) t
typedef unsigned long long W; typedef long long L;
#else
#define API(t) __declspec(dllimport) t __stdcall
typedef unsigned W; typedef int L;
#endif
typedef unsigned U; typedef void *H; typedef unsigned char B;
API(H) GetStdHandle(U); API(int) WriteFile(H, const void *, U, U *, void *); API(int) ReadFile(H, void *, U, U *, void *); API(void) ExitProcess(U); API(void) Sleep(U);
API(H) CreateFileA(const char *, U, U, void *, U, U, H); API(int) CloseHandle(H);
typedef struct { U style; L (__stdcall *proc)(H, U, W, L); int extra[2]; H instance, icon, cursor, back; const char *menu, *name; } CLASS;
typedef struct { H window; U message; W w; L l; U time; int x, y; } MESSAGE;
API(unsigned short) RegisterClassA(const CLASS *); API(L) DefWindowProcA(H, U, W, L); API(H) CreateWindowExA(U, const char *, const char *, U, int, int, int, int, H, H, H, void *);
API(int) PeekMessageA(MESSAGE *, H, U, U, U); API(L) DispatchMessageA(const MESSAGE *);
typedef struct { U size; H owner, instance; const char *filter; char *custom; U ncustom, index; char *file; U nfile; char *title; U ntitle; const char *folder, *caption; U flags; unsigned short at, end; const char *ending; L data; void *hook, *more; void *r; U r2, ex; } OFN;
API(int) GetOpenFileNameA(OFN *); API(int) GetSaveFileNameA(OFN *);
void *memset(void *d, int c, __SIZE_TYPE__ n) { volatile B *p = d; while (n--) *p++ = (B)c; return d; }

static U len(const char *s) { U n = 0; while (s[n]) n++; return n; }
static void say(const char *a, const char *b) { U n; H o = GetStdHandle((U)-12); WriteFile(o, "files: ", 7, &n, 0); WriteFile(o, a, len(a), &n, 0); WriteFile(o, b, len(b), &n, 0); WriteFile(o, "\n", 1, &n, 0); }
static L __stdcall proc(H w, U m, W wp, L lp) { return DefWindowProcA(w, m, wp, lp); }
static void turn(int times) { MESSAGE m; while (times--) { while (PeekMessageA(&m, 0, 0, 0, 1)) DispatchMessageA(&m); Sleep(16); } }
static OFN o; static char path[600], title[100], in[200];
static int ask(int save) { path[0] = 0; o.size = sizeof o; o.filter = "Test files\0*.cps;*.txt\0"; o.file = path; o.nfile = sizeof path; o.title = title; o.ntitle = sizeof title; o.ending = "cps"; return save ? GetSaveFileNameA(&o) : GetOpenFileNameA(&o); }

void __stdcall entry(void) {
    CLASS c = {0}; c.proc = proc; c.name = "files"; RegisterClassA(&c);
    H w = CreateWindowExA(0, "files", "Files Test", 0x10cf0000, 0, 0, 1280, 720, 0, 0, 0, 0); U n;
    turn(120); say("ready", "");
    if (ask(0)) {
        say("opened ", path); say("named ", title);
        H f = CreateFileA(path, 0xc0000000u, 3, 0, 3, 0, 0);        /* to read and to write, as it is there */
        n = 0; if (f != (H)-1) { ReadFile(f, in, 190, &n, 0); in[n] = 0; WriteFile(f, "+", 1, &n, 0); CloseHandle(f); say("it says ", in); } else say("FAILED to open", "");
    } else say("cancelled", "");
    turn(60);
    if (ask(1)) {
        H f = CreateFileA(path, 0x40000000u, 0, 0, 2, 0, 0);
        n = 0; if (f != (H)-1) { WriteFile(f, "saved by the game", 17, &n, 0); CloseHandle(f); }
        say(n == 17 ? "saved " : "FAILED to save ", path);
    } else say("cancelled", "");
    say("end", ""); for (;;) turn(60);
}
