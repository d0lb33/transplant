/* Included by loader.c. Only the existing ARM64 attach trace enters here.
   Keep the normal dispatcher, generated thunks and guest objects unchanged. */
#pragma once
#include <errno.h>
#include <mach/mach.h>
#include <stdarg.h>
#include <time.h>

static unsigned attach_detail_limit(void) {
    const char *detail = getenv("W64_ATTACH_DETAIL");
    if (!detail || strcmp(detail, "1")) return 0;
    const char *limit = getenv("W64_ATTACH_LIMIT");
    if (limit && *limit && !limit[strspn(limit, "0123456789")] && strlen(limit) <= 6) {
        unsigned n = (unsigned)atoi(limit);
        if (n && n <= 100000) return n;
    }
    return 16384;
}

/* Never chase arbitrary pointer arguments. Each description specifies the
   integer/pointer slots actually used, including those above shadow space. */
typedef enum {
    D_SCALAR, D_PATH, D_SYMBOL, D_MODULE, D_MODULE_EX, D_DIRECTORY, D_FULL,
    D_FOLDER, D_REMOVE, D_ENUM, D_TRANSFER, D_FILE_INFO, D_ATTRIBUTES, D_SIZE,
    D_COUNTER, D_CLOCK, D_SYSTEM, D_TIME, D_LOCAL, D_ZONE, D_STARTUP, D_SOCKET, D_PROTECT,
    D_CONVERT, D_HANDLE, D_POINTER, D_QUERY, D_SYSINFO
} detail_kind;
typedef struct { const char *name, *args; detail_kind kind; } detail_api;
#define D_K(fn, args, kind) {"w_KERNEL32_" #fn, args, D_##kind}
#define D_AW(fn, args, kind) D_K(fn##A, args, kind), D_K(fn##W, args, kind)
static const detail_api detail_apis[] = {
    D_AW(CreateFile, "path access share security disposition flags template", PATH),
    D_AW(CreateDirectory, "path security", PATH),
    D_AW(GetFileAttributes, "path", PATH),
    D_AW(GetFileAttributesEx, "path level out", ATTRIBUTES),
    D_K(ReadFile, "handle buffer requested transferred overlapped", TRANSFER),
    D_K(WriteFile, "handle buffer requested transferred overlapped", TRANSFER),
    D_K(GetFileInformationByHandle, "handle out", FILE_INFO),
    D_K(GetFileSizeEx, "handle out", SIZE),
    D_K(SetFilePointerEx, "handle distance position method", POINTER),
    D_K(GetFileType, "handle", SCALAR),
    D_K(CloseHandle, "handle", SCALAR),
    D_K(GetStdHandle, "which", SCALAR),
    D_AW(GetFullPathName, "path capacity buffer filePart", FULL),
    D_AW(GetCurrentDirectory, "capacity buffer", DIRECTORY),
    D_AW(GetTempPath, "capacity buffer", DIRECTORY),
    D_AW(GetModuleFileName, "module buffer capacity", MODULE),
    D_AW(K32GetModuleFileNameEx, "process module buffer capacity", MODULE_EX),
    D_AW(K32GetModuleBaseName, "process module buffer capacity", MODULE_EX),
    D_K(K32EnumProcessModules, "process modules bytes needed", ENUM),
    D_K(K32EnumProcessModulesEx, "process modules bytes needed filter", ENUM),
    D_AW(GetModuleHandle, "name", PATH),
    D_AW(GetModuleHandleEx, "flags nameOrAddress out", HANDLE),
    D_AW(LoadLibrary, "name", PATH),
    D_AW(LoadLibraryEx, "name file flags", PATH),
    D_K(GetProcAddress, "module symbol", SYMBOL),
    D_K(FreeLibrary, "module", SCALAR),
    D_K(DisableThreadLibraryCalls, "module", SCALAR),
    D_K(QueryPerformanceCounter, "out", COUNTER),
    D_K(QueryPerformanceFrequency, "out", COUNTER),
    D_K(GetSystemTimeAsFileTime, "out", CLOCK),
    D_K(GetSystemTimePreciseAsFileTime, "out", CLOCK),
    D_K(GetSystemTime, "out", SYSTEM),
    D_K(GetLocalTime, "out", SYSTEM),
    D_K(FileTimeToSystemTime, "filetime out", TIME),
    D_K(SystemTimeToTzSpecificLocalTime, "zone utc out", LOCAL),
    D_K(GetTimeZoneInformation, "out", ZONE),
    D_AW(GetStartupInfo, "out", STARTUP),
    D_K(VirtualProtect, "base bytes protection old", PROTECT),
    D_K(VirtualQuery, "address info bytes", QUERY),
    D_K(GetSystemInfo, "info", SYSINFO),
    D_K(GetNativeSystemInfo, "info", SYSINFO),
    D_K(VirtualAlloc, "base bytes type protection", SCALAR),
    D_K(VirtualFree, "base bytes type", SCALAR),
    D_K(MultiByteToWideChar, "codePage flags src length dst capacity", CONVERT),
    D_K(WideCharToMultiByte, "codePage flags src length dst capacity defaultChar usedDefault", CONVERT),
    D_K(IsValidCodePage, "codePage", SCALAR),
    D_K(FreeEnvironmentStringsW, "block", SCALAR),
    D_K(HeapAlloc, "heap flags bytes", SCALAR),
    D_K(HeapReAlloc, "heap flags ptr bytes", SCALAR),
    D_K(HeapFree, "heap flags ptr", SCALAR),
    D_K(HeapSize, "heap flags ptr", SCALAR),
    D_K(HeapCreate, "options initial maximum", SCALAR),
    D_K(InitializeCriticalSection, "section", SCALAR),
    D_K(InitializeCriticalSectionEx, "section spin flags", SCALAR),
    D_K(EnterCriticalSection, "section", SCALAR),
    D_K(LeaveCriticalSection, "section", SCALAR),
    D_K(InitializeSListHead, "list", SCALAR),
    D_K(FlsAlloc, "callback", SCALAR),
    D_K(FlsGetValue, "index", SCALAR),
    D_K(FlsGetValue2, "index", SCALAR),
    D_K(FlsSetValue, "index value", SCALAR),
    D_K(TlsGetValue, "index", SCALAR),
    D_K(TlsSetValue, "index value", SCALAR),
    D_K(SetLastError, "error", SCALAR),
    D_K(EncodePointer, "pointer", SCALAR),
    D_K(DecodePointer, "pointer", SCALAR),
    D_K(GetLastError, "", SCALAR),
    D_K(GetCurrentThreadId, "", SCALAR),
    D_K(GetCurrentProcess, "", SCALAR),
    D_K(GetCurrentProcessId, "", SCALAR),
    D_K(GetProcessHeap, "", SCALAR),
    D_K(GetACP, "", SCALAR),
    D_K(AreFileApisANSI, "", SCALAR),
    D_AW(GetCommandLine, "", SCALAR),
    D_AW(GetEnvironmentStrings, "", SCALAR),
    {"w_psapi_GetModuleFileNameExW", "process module buffer capacity", D_MODULE_EX},
    {"w_shell32_SHGetFolderPathA", "window folder token flags out", D_FOLDER},
    {"w_shell32_SHGetFolderPathW", "window folder token flags out", D_FOLDER},
    {"w_SHLWAPI_PathRemoveFileSpecA", "path", D_REMOVE},
    {"w_shlwapi_PathRemoveFileSpecW", "path", D_REMOVE},
    {"w_SHLWAPI_PathFindFileNameA", "path", D_PATH},
    {"w_SHLWAPI_PathFindFileNameW", "path", D_PATH},
    {"w_wsock32_WSAStartup", "version out", D_SOCKET},
    {"w_WS2_32_WSAStartup", "version out", D_SOCKET},
};
#undef D_AW
#undef D_K

/* Copy from this task with a checked read. A bad or protected guest address
   must not fault while collecting diagnostics. */
static int detail_copy(void *dst, uint64_t src, size_t bytes) {
    vm_size_t got = 0;
    return src && bytes && src <= UINT64_MAX - bytes &&
        vm_read_overwrite(mach_task_self(), src, bytes, (vm_address_t)dst, &got) == KERN_SUCCESS && got == bytes;
}
typedef struct { char text[3072]; size_t used; } detail_line;
static void detail_add(detail_line *l, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void detail_add(detail_line *l, const char *fmt, ...) {
    size_t left = sizeof l->text - l->used;
    if (left < 2) return;
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(l->text + l->used, left, fmt, ap);
    va_end(ap);
    if (n > 0) l->used += (size_t)n < left ? (size_t)n : left - 1;
}

/* Escape control characters and UTF-16 code units so each event stays on
   one line. Stop at the first NUL or the documented output length. */
static void detail_text(detail_line *l, const char *key, uint64_t p, int wide, uint32_t units) {
    if (!p) { detail_add(l, " %s=null", key); return; }
    detail_add(l, " %s=\"", key);
    unsigned width = wide ? 2 : 1;
    for (unsigned i = 0; i < units && i < 384; ) {
        uint8_t block[64];
        unsigned count = sizeof block / width;
        if (units - i < count) count = units - i;
        if (384 - i < count) count = 384 - i;
        /* Retry one unit at a time at the end of a readable mapping. */
        if (!detail_copy(block, p, count * width)) {
            count = 1;
            if (!detail_copy(block, p, width)) { detail_add(l, "\"<unreadable>"); return; }
        }
        for (unsigned j = 0; j < count; j++) {
            unsigned ch = wide ? block[2*j] | ((unsigned)block[2*j+1] << 8) : block[j];
            if (!ch) { detail_add(l, "\""); return; }
            if (ch == '"' || ch == '\\') detail_add(l, "\\%c", ch);
            else if (ch >= 32 && ch < 127) detail_add(l, "%c", ch);
            else detail_add(l, wide ? "\\u%04x" : "\\x%02x", ch);
        }
        p += count * width;
        i += count;
    }
    detail_add(l, units > 384 ? "\"<truncated>" : "\"");
}

static void detail_number(detail_line *l, const char *key, uint64_t p, size_t bytes) {
    uint64_t n = 0;
    if (detail_copy(&n, p, bytes)) detail_add(l, " %s=%llu", key, n);
    else detail_add(l, " %s=<unreadable>", key);
}
static void detail_data(detail_line *l, const char *key, uint64_t p, size_t bytes) {
    uint8_t data[172];
    if (bytes > sizeof data || !detail_copy(data, p, bytes)) { detail_add(l, " %s=<unreadable>", key); return; }
    detail_add(l, " %s[%zu]=", key, bytes);
    for (size_t i = 0; i < bytes; i++) detail_add(l, "%02x", data[i]);
}

typedef struct {
    const detail_api *api;
    uint64_t a[8];
    unsigned id;
    int wide, complete;
} detail_call;
static void detail_enter(detail_call *d, const char *name, cpu_t *c, uint32_t before) {
    detail_line l = {0};
    for (unsigned i = 0; i < sizeof detail_apis / sizeof *detail_apis; i++)
        if (!strcmp(name, detail_apis[i].name)) { d->api = &detail_apis[i]; break; }
    const char *args = d->api ? d->api->args : "rcx rdx r8 r9";
    d->wide = d->api && name[strlen(name)-1] == 'W';
    d->complete = 1;
    for (unsigned i = 0; *args; i++) {
        size_t n = strcspn(args, " ");
        if (i >= 8) { d->complete = 0; break; }
        if (i < 4) d->a[i] = a64_slot(c, i);
        else if (c->r[4] > UINT64_MAX - 8*(i+1) || !detail_copy(&d->a[i], c->r[4] + 8*(i+1), 8)) {
            detail_add(&l, " %.*s=<unreadable>", (int)n, args);
            d->complete = 0;
            break;
        }
        detail_add(&l, " %.*s=%#llx", (int)n, args, d->a[i]);
        args += n;
        if (*args) args++;
    }
    if (d->api) switch (d->api->kind) {
    case D_PATH: case D_FULL: case D_REMOVE: case D_ATTRIBUTES:
        detail_text(&l, "input", d->a[0], d->wide, UINT32_MAX);
        break;
    case D_HANDLE:
        if (!(d->a[0] & 4)) detail_text(&l, "input", d->a[1], d->wide, UINT32_MAX);
        break;
    case D_SYMBOL:
        if (d->a[1] < 65536) detail_add(&l, " ordinal=%llu", d->a[1]);
        else detail_text(&l, "symbolName", d->a[1], 0, UINT32_MAX);
        break;
    case D_TIME: detail_data(&l, "input", d->a[0], 8); break;
    case D_LOCAL: detail_data(&l, "input", d->a[1], 16); break;
    default: break;
    }
    fprintf(stderr, "w64: detail %s #%u %s enter %s last-error=%u%s\n",
            tracing->dll, d->id, attaching_phase, name, before, l.text);
}

static void detail_modules(detail_line *l, const uint64_t *a) {
    uint32_t needed;
    if (!detail_copy(&needed, a[3], 4)) { detail_add(l, " needed=<unreadable>"); return; }
    uint32_t capacity = (uint32_t)a[2], bytes = needed < capacity ? needed : capacity;
    detail_add(l, " needed=%u capacity=%u short=%u", needed, capacity, needed > capacity);
    uint64_t handles[64];
    size_t count = bytes / sizeof *handles;
    if (!count) return;
    if (count > 64) count = 64;
    if (!detail_copy(handles, a[1], count * sizeof *handles)) { detail_add(l, " handles=<unreadable>"); return; }
    detail_add(l, " handles=");
    for (size_t i = 0; i < count; i++) detail_add(l, "%s%#llx", i ? "," : "", handles[i]);
    if (bytes / sizeof *handles > count) detail_add(l, ",<truncated>");
}

static void detail_file_info(detail_line *l, uint64_t p) {
    /* BY_HANDLE_FILE_INFORMATION packs its FILETIME fields on 4-byte boundaries. */
    uint32_t f[13];
    if (!detail_copy(f, p, sizeof f)) { detail_add(l, " fileInfo=<unreadable>"); return; }
    detail_add(l, " attributes=%#x created=%llu accessed=%llu written=%llu volume=%#x size=%llu links=%u index=%#llx",
               f[0], f[1] | ((uint64_t)f[2] << 32), f[3] | ((uint64_t)f[4] << 32),
               f[5] | ((uint64_t)f[6] << 32), f[7], ((uint64_t)f[8] << 32) | f[9],
               f[10], ((uint64_t)f[11] << 32) | f[12]);
}

/* Only read documented outputs on success. Size queries can return a
   required length without writing any of the destination buffer. */
static void detail_output(detail_line *l, const detail_call *d, uint32_t r) {
    if (!d->api || !d->complete) return;
    const uint64_t *a = d->a;
    switch (d->api->kind) {
    case D_MODULE: case D_MODULE_EX: {
        int i = d->api->kind == D_MODULE ? 1 : 2;
        uint32_t cap = (uint32_t)a[i+1];
        if (r && cap) detail_text(l, "output", a[i], d->wide, r < cap ? r : cap);
        if (r && r >= cap) detail_add(l, " full=1");
        break;
    }
    case D_DIRECTORY: case D_FULL: {
        int i = d->api->kind == D_FULL;
        if (r && r < (uint32_t)a[i]) {
            detail_text(l, "output", a[i+1], d->wide, r);
            if (i && a[3]) detail_number(l, "filePart", a[3], 8);
        } else if (r) detail_add(l, " required=%u", r);
        break;
    }
    case D_REMOVE: if (r) detail_text(l, "output", a[0], d->wide, 260); break;
    case D_FOLDER: if (!r) detail_text(l, "output", a[4], d->wide, 260); break;
    case D_HANDLE: if (r) detail_number(l, "module", a[2], 8); break;
    case D_ENUM: if (r) detail_modules(l, a); break;
    case D_TRANSFER:
        if (r && a[3] && !a[4]) detail_number(l, "transferred", a[3], 4);
        break;
    case D_FILE_INFO: if (r) detail_file_info(l, a[1]); break;
    case D_ATTRIBUTES: if (r && !a[1]) detail_data(l, "attributes", a[2], 36); break;
    case D_SIZE: if (r) detail_number(l, "size", a[1], 8); break;
    case D_POINTER: if (r && a[2]) detail_number(l, "position", a[2], 8); break;
    case D_COUNTER: if (r) detail_number(l, "value", a[0], 8); break;
    case D_CLOCK: detail_number(l, "filetime", a[0], 8); break;
    case D_SYSTEM: detail_data(l, "systemtime", a[0], 16); break;
    case D_TIME: if (r) detail_data(l, "systemtime", a[1], 16); break;
    case D_LOCAL: if (r) detail_data(l, "systemtime", a[2], 16); break;
    case D_ZONE: if (r != UINT32_MAX) detail_data(l, "timezone", a[0], 172); break;
    case D_STARTUP: detail_data(l, "startup", a[0], 104); break;
    case D_SOCKET: if (!r) detail_data(l, "versions", a[1], 4); break;
    case D_PROTECT: if (r) detail_number(l, "oldProtection", a[3], 4); break;
    case D_SYSINFO: {
        uint64_t info[6];
        if (!detail_copy(info, a[0], sizeof info)) { detail_add(l, " info=<unreadable>"); break; }
        detail_add(l, " arch=%u page=%u min=%#llx max=%#llx mask=%#llx processors=%u granularity=%u",
                   (uint16_t)info[0], (uint32_t)(info[0] >> 32), info[1], info[2], info[3],
                   (uint32_t)info[4], (uint32_t)info[5]);
        break;
    }
    case D_QUERY: {
        uint64_t info[6];
        if (r < sizeof info || a[2] < sizeof info) break;
        if (!detail_copy(info, a[1], sizeof info)) { detail_add(l, " info=<unreadable>"); break; }
        detail_add(l, " base=%#llx allocation=%#llx initial=%#x region=%llu state=%#x protection=%#x type=%#x",
                   info[0], info[1], (uint32_t)info[2], info[3], (uint32_t)info[4],
                   (uint32_t)(info[4] >> 32), (uint32_t)info[5]);
        break;
    }
    case D_CONVERT:
        if (r) detail_add(l, " %s=%u", (uint32_t)a[5] ? "written" : "required", r);
        break;
    default: break;
    }
}

static __attribute__((noinline)) void detail_thunk(const a64_thunk *t, cpu_t *c, uint32_t *error) {
    int saved = errno;
    uint32_t before = *error;
    detail_call d = {.id = tracing->entered};
    const char *name = t->name ? t->name : "?";
    detail_enter(&d, name, c, before);
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    errno = saved;
    t->thunk(c);
    saved = errno;
    uint32_t after = *error;
    uint64_t elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    detail_line l = {0};
    detail_output(&l, &d, (uint32_t)c->r[0]);
    fprintf(stderr, "w64: detail %s #%u %s leave %s rax=%#llx last-error=%u->%u elapsed-ns=%llu%s\n",
            tracing->dll, d.id, attaching_phase, name, c->r[0], before, after, elapsed, l.text);
    w64_attach_call(name, c->r[0], before, after, d.a[1], d.a[2], d.a[3]);
    errno = saved;
}

void w64_attach_thunk(const a64_thunk *t, cpu_t *c) {
    uint32_t *error = w64_attach_error();
    if (!error) { t->thunk(c); return; }
    if (tracing->detail_limit && ++tracing->entered <= tracing->detail_limit) {
        detail_thunk(t, c, error);
        return;
    }
    uint32_t before = *error, a2 = c->r[2], a3 = c->r[8], a4 = c->r[9];
    t->thunk(c);
    int saved = errno;
    w64_attach_call(t->name, c->r[0], before, *error, a2, a3, a4);
    errno = saved;
}
