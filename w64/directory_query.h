/* Synchronous NtQueryDirectoryFile on an open directory. The search belongs
   to the handle. Use the same mod and zip view and ordering as FindFirstFile. */
typedef struct { uint16_t length, capacity; const uint16_t *text; } query_pattern;
static pthread_mutex_t directory_lock = PTHREAD_MUTEX_INITIALIZER;
static fobj *directories[0x10000 - 0x100];

static void directory_closed(int fd) {
    pthread_mutex_lock(&directory_lock);
    fobj *old = directories[fd];
    directories[fd] = NULL;
    pthread_mutex_unlock(&directory_lock);
    if (old) find_free(old);
}

static uint32_t directory_start(int fd, const query_pattern *pattern) {
    struct stat st;
    if (fstat(fd, &st)) return 0xc0000008;
    if (!S_ISDIR(st.st_mode)) return 0xc0000103;
    fobj *f = calloc(1, sizeof *f);
    if (!f) return 0xc0000017;
    if (fcntl(fd, F_GETPATH, f->dir) < 0) { free(f); return 0xc0000008; }
    if (directories[fd]) {
        /* A restart refreshes the entries but keeps the first search mask. */
        strcpy(f->pat, directories[fd]->pat);
    } else if (pattern && pattern->length) {
        if (!pattern->text || (pattern->length & 1) || pattern->length > pattern->capacity ||
            !w_KERNEL32_WideCharToMultiByte(65001, 0, pattern->text, pattern->length / 2,
                                           (uint8_t *)f->pat, sizeof f->pat - 1, NULL, NULL)) {
            free(f);
            return 0xc000000d;
        }
        if (!strcmp(f->pat, "*.*")) strcpy(f->pat, "*");
    } else strcpy(f->pat, "*");
    f->d = daisy_mod_open(f->dir);
    if (!f->d) { free(f); return 0xc0000022; }
    flist(f);
    if (directories[fd]) find_free(directories[fd]);
    directories[fd] = f;
    return 0;
}

static uint32_t directory_query(int fd, uint8_t *out, uint32_t size, uint32_t kind,
                                int single, const query_pattern *pattern, int restart, uint64_t *written) {
    /* FileDirectoryInformation, FileFullDirectoryInformation,
       FileBothDirectoryInformation and FileNamesInformation. */
    uint32_t header = kind == 1 ? 64 : kind == 2 ? 68 : kind == 3 ? 94 : kind == 12 ? 12 : 0;
    *written = 0;
    if (!header) return 0xc0000003;
    if (!out || size < header) return 0xc0000004;
    pthread_mutex_lock(&directory_lock);
    int first = !directories[fd];
    uint32_t status = (first || restart) ? directory_start(fd, pattern) : 0;
    if (!status) {
        fobj *f = directories[fd];
        uint32_t last = 0;
        status = first ? 0xc000000f : 0x80000006;  /* no such file / no more files */
        while (f->at < f->n) {
            uint8_t info[592];
            int before = f->at;
            if (!fnext(f, info, 1)) break;
            uint32_t n = 0;
            while (n < 518 && (info[44 + n] || info[45 + n])) n += 2;
            uint64_t pos = (*written + 7) & ~7ull;
            if (pos + header + n > size) {
                f->at = before;
                if (!*written) status = 0x80000005;
                break;
            }
            if (*written) {
                uint32_t next = (uint32_t)pos - last;
                memcpy(out + last, &next, 4);
            }
            uint8_t *p = out + pos;
            memset(out + *written, 0, pos + header - *written);
            if (kind != 12) {
                memcpy(p + 8, info + 4, 24);     /* creation, access, write */
                memcpy(p + 32, info + 20, 8);    /* change */
                memcpy(p + 40, info + 32, 4);    /* file size, low then high */
                memcpy(p + 44, info + 28, 4);
                memcpy(p + 48, p + 40, 8);
                memcpy(p + 56, info, 4);
            }
            memcpy(p + (kind == 12 ? 8 : 60), &n, 4);
            memcpy(p + header, info + 44, n);
            last = (uint32_t)pos;
            *written = pos + header + n;
            status = 0;
            if (single) break;
        }
    }
    pthread_mutex_unlock(&directory_lock);
    return status;
}
