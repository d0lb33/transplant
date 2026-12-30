/* Generic file verification, x64 WINTRUST_DATA. Only a real Authenticode
   provider can accept a signature. Neither a certificate table nor a valid
   X.509 chain by itself establishes the integrity of a Windows executable. */
#include "w64.h"
#include "providers.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int w64_hpath(const char *, char *, int);
int w64_wide(const uint16_t *, char *, int);

#define WT_NOSIGNATURE 0x800b0100u
#define WT_PROVIDER_UNKNOWN 0x800b0001u
#define WT_FILE_ERROR 0x80092003u
#define WT_INVALIDARG 0x80070057u
typedef struct {
    uint32_t size;
    const uint16_t *path;
    void *handle, *subject;
} wt_file;
typedef struct {
    uint32_t size;
    void *policy, *sip;
    uint32_t ui, revoke, choice;
    const wt_file *file;
    uint32_t action;
    void *state;
    const uint16_t *url;
    uint32_t flags, context;
    void *settings;
} wt_data;
_Static_assert(sizeof(wt_file) == 32 && offsetof(wt_data, file) == 40 &&
               offsetof(wt_data, state) == 56 && sizeof(wt_data) == 88, "WinTrust x64 ABI");

static uint16_t wt16(const unsigned char *p) { return p[0] | (uint16_t)p[1] << 8; }
static uint32_t wt32(const unsigned char *p) { return wt16(p) | (uint32_t)wt16(p + 2) << 16; }
static uint32_t wt_pe(int fd) {
    unsigned char dos[64], nt[24], optional[152];
    if (pread(fd, dos, sizeof dos, 0) != sizeof dos || memcmp(dos, "MZ", 2)) return WT_PROVIDER_UNKNOWN;
    off_t at = wt32(dos + 60);
    if (pread(fd, nt, sizeof nt, at) != sizeof nt || memcmp(nt, "PE\0\0", 4)) return WT_PROVIDER_UNKNOWN;
    size_t n = wt16(nt + 20);
    if (n > sizeof optional) n = sizeof optional;
    if (n < 2 || pread(fd, optional, n, at + 24) != (ssize_t)n) return WT_FILE_ERROR;
    unsigned dir = wt16(optional) == 0x20b ? 112 : wt16(optional) == 0x10b ? 96 : 0;
    if (!dir || n < dir) return WT_FILE_ERROR;
    if (wt32(optional + dir - 4) < 5) return WT_NOSIGNATURE;
    if (n < dir + 40) return WT_FILE_ERROR;
    /* IMAGE_DIRECTORY_ENTRY_SECURITY. A signed or malformed object needs
       a verifier. Never turn its presence into a successful trust result. */
    return wt32(optional + dir + 32) || wt32(optional + dir + 36) ? WT_PROVIDER_UNKNOWN : WT_NOSIGNATURE;
}
static uint32_t wt_check(const wt_file *file) {
    if (!file || file->size < sizeof *file) return WT_INVALIDARG;
    if (file->handle || file->subject) return WT_PROVIDER_UNKNOWN;
    char path[4096], host[4096];
    if (!file->path || !w64_wide(file->path, path, sizeof path) || !w64_hpath(path, host, sizeof host))
        return WT_FILE_ERROR;
    int fd = open(host, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return WT_FILE_ERROR;
    struct stat st;
    uint32_t result = !fstat(fd, &st) && S_ISREG(st.st_mode) ? wt_pe(fd) : WT_FILE_ERROR;
    close(fd);
    return result;
}

/* A failed VERIFY can still return a state for CLOSE. Use only handles
   created by this provider and never dereference a caller's opaque value. */
typedef struct wt_state { struct wt_state *next; } wt_state;
static wt_state *wt_states;
static pthread_mutex_t wt_lock = PTHREAD_MUTEX_INITIALIZER;
static uint32_t wt_action(wt_data *data, uint32_t action) {
    if (action == 2) {
        pthread_mutex_lock(&wt_lock);
        wt_state **link = &wt_states;
        while (*link && *link != data->state) link = &(*link)->next;
        wt_state *s = *link;
        if (s) *link = s->next;
        pthread_mutex_unlock(&wt_lock);
        if (!s) return WT_INVALIDARG;
        free(s);
        data->state = NULL;
        return 0;  /* released state only */
    }
    if (data->choice != 1 || action > 1) return WT_PROVIDER_UNKNOWN;
    if (action == 1) {
        if (data->state) return WT_INVALIDARG;
        wt_state *s = malloc(sizeof *s);
        if (!s) return 0x8007000eu;
        pthread_mutex_lock(&wt_lock);
        s->next = wt_states;
        wt_states = s;
        pthread_mutex_unlock(&wt_lock);
        data->state = s;
    }
    return wt_check(data->file);
}
static uint32_t wt_verify(const char *api, const void *id, wt_data *data) {
    static const uint32_t generic[] = {0x00aac56b, 0x11d0cd44, 0xc000c28c, 0xee95c24f};
    int saved = errno;
    uint32_t *err = (uint32_t *)(w64_teb() + 0x68);
    int known = id && !memcmp(id, generic, sizeof generic);
    uint32_t action = 0, result = WT_INVALIDARG;
    if (id && !known) result = WT_PROVIDER_UNKNOWN;
    else if (known && data && data->size >= offsetof(wt_data, action)) {
        if (data->size >= offsetof(wt_data, action) + 4) action = data->action;
        if (!action || data->size >= offsetof(wt_data, state) + sizeof data->state)
            result = wt_action(data, action);
    }
    if (result) *err = id && !known ? 0 : result;
    if (w64_wintrust_log())
        fprintf(stderr, "w64: wintrust call %s policy=%s action=%u result=%#x last-error=%#x\n",
                api, known ? "generic-v2" : "other", action, result, *err);
    errno = saved;
    return result;
}
W64(wintrust, WinVerifyTrust, uint32_t, void *window, const void *id, wt_data *data) {
    return wt_verify("WinVerifyTrust", id, data);
}
W64(wintrust, WinVerifyTrustEx, uint32_t, void *window, const void *id, wt_data *data) {
    return wt_verify("WinVerifyTrustEx", id, data);
}
