/* Turns files into the blocks of ios/zip_blocks.h and back, on all cores. tools/game_data.py compiles and runs it.
 *
 *   pack_blocks pack <in> <out>       out has the file in blocks; prints "raw" and leaves no out when it does not shrink
 *   pack_blocks unpack <in> <out>
 *   pack_blocks from <zip>            reads "<offset>\t<length>\t<out>" lines from stdin, answers each with the file's SHA-256, and
 *                                     writes it to <out> unless that is empty (tools/game_kept.py)
 *   pack_blocks speed <in.daisyz>     one core, from memory
 * pack reads "<in>\t<out>" lines from stdin when both names are "-", and answers each with a line, after a "+<bytes>" line for
 * each part of the file it is done with. Every block is unpacked
 * again and compared with the file before it is written. */
#include "../ios/zip_blocks.h"
#include <CommonCrypto/CommonDigest.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

enum { AT_ONCE = 256 };                                 /* 64 MB */
static void die(const char *what, const char *path) { fprintf(stderr, "%s %s: %s\n", what, path, strerror(errno ?: EIO)); exit(1); }
static void all(int out, int fd, void *p, size_t n, off_t at, const char *path) {
    for (char *c = p; n;) {
        ssize_t r = out ? pwrite(fd, c, n, at) : pread(fd, c, n, at);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) die(out ? "Could not write" : "Could not read", path);
        c += r; at += r; n -= (size_t)r;
    }
}
static daisy_block_room **rooms(size_t n) {
    static daisy_block_room *r[AT_ONCE];
    for (size_t i = 0; i < n; i++) if (!r[i] && !(r[i] = daisy_block_room_new())) die("No memory for", "a block");
    return r;
}
static size_t length(const daisy_blocks *h, uint32_t i) { return i + 1 < h->count ? h->block : (size_t)(h->size - (uint64_t)i * h->block); }

static int telling;
static int pack(const char *from, const char *to) {     /* 1 packed, 0 not worth it */
    int in = open(from, O_RDONLY);
    struct stat st;
    if (in < 0 || fstat(in, &st)) die("Could not open", from);
    daisy_blocks h = {.size = (uint64_t)st.st_size, .block = DAISY_BLOCK, .count = (uint32_t)((st.st_size + DAISY_BLOCK - 1) / DAISY_BLOCK)};
    memcpy(h.magic, DAISY_BLOCKS_MAGIC, 8);
    daisy_block *table = calloc(h.count + 1, sizeof *table);
    static uint8_t *raw, *packed, *again;
    if (!raw && (!(raw = malloc((size_t)AT_ONCE * DAISY_BLOCK)) || !(packed = malloc((size_t)AT_ONCE * DAISY_BLOCK)) ||
                 !(again = malloc((size_t)AT_ONCE * DAISY_BLOCK)))) die("No memory for", from);
    int out = open(to, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (out < 0) die("Could not create", to);
    off_t start = (off_t)(sizeof h + h.count * sizeof *table), end = start;
    CC_SHA256_CTX sha, *shap = &sha;
    CC_SHA256_Init(shap);
    uLong crc = crc32(0, NULL, 0);
    for (uint32_t first = 0; first < h.count; first += AT_ONCE) {
        uint32_t n = h.count - first < AT_ONCE ? h.count - first : AT_ONCE;
        size_t bytes = (size_t)(n - 1) * DAISY_BLOCK + length(&h, first + n - 1);
        all(0, in, raw, bytes, (off_t)first * DAISY_BLOCK, from);
        daisy_block_room **r = rooms(n);
        dispatch_apply(n + 1u, DISPATCH_APPLY_AUTO, ^(size_t i) {
            if (i == 0) { CC_SHA256_Update(shap, raw, (CC_LONG)bytes); return; }
            i--;
            size_t len = length(&h, first + (uint32_t)i), at = i * DAISY_BLOCK;
            daisy_block_pack(r[i], raw + at, len, packed + at, &table[first + i]);
            errno = 0;
            if (!daisy_block_unpack(r[i], &table[first + i], packed + at, again + at, len) || memcmp(raw + at, again + at, len)) die("Could not pack", from);
        });
        for (uint32_t i = 0; i < n; i++) {
            daisy_block *b = &table[first + i];
            crc = crc32_combine(crc, b->crc, (z_off_t)length(&h, first + i));
            all(1, out, packed + (size_t)i * DAISY_BLOCK, b->packed, end, to);
            end += b->packed;
        }
        if (telling) { printf("+%zu\n", bytes); fflush(stdout); }
    }
    CC_SHA256_Final(h.sha256, shap);
    h.crc = (uint32_t)crc;
    all(1, out, &h, sizeof h, 0, to);
    all(1, out, table, h.count * sizeof *table, sizeof h, to);
    free(table);
    close(in);
    if (close(out)) die("Could not write", to);
    if (end < st.st_size - st.st_size / 100) return 1;
    unlink(to);
    return 0;
}

/* span: how long the packed file is, which starts at base. 0 for all of from. */
static daisy_block *open_packed(const char *from, off_t base, uint64_t span, int *fd, daisy_blocks *h, uint64_t **at) {
    struct stat st;
    *fd = open(from, O_RDONLY);
    if (*fd < 0 || fstat(*fd, &st)) die("Could not open", from);
    errno = 0;
    if (!span) span = (uint64_t)st.st_size;
    if (span < sizeof *h || base < 0 || (uint64_t)base + span > (uint64_t)st.st_size) die("Not a packed file", from);
    all(0, *fd, h, sizeof *h, base, from);
    if (!daisy_blocks_valid(h, NULL, span)) die("Not a packed file", from);
    daisy_block *b = calloc(h->count + 1, sizeof *b);
    all(0, *fd, b, h->count * sizeof *b, base + (off_t)sizeof *h, from);
    if (!daisy_blocks_valid(h, b, span)) die("Damaged", from);
    *at = calloc(h->count + 1, sizeof **at);
    (*at)[0] = (uint64_t)base + sizeof *h + h->count * sizeof *b;
    for (uint32_t i = 0; i < h->count; i++) (*at)[i + 1] = (*at)[i] + b[i].packed;
    return b;
}
/* to: NULL to only read it. d gets the file's SHA-256. */
static void unpack(const char *from, off_t base, uint64_t span, const char *to, uint8_t d[32]) {
    daisy_blocks h;
    int in;
    uint64_t *at;
    daisy_block *b = open_packed(from, base, span, &in, &h, &at);
    if (!to) fcntl(in, F_NOCACHE, 1);
    int out = to ? open(to, O_RDWR | O_CREAT | O_EXCL, 0644) : -1;
    if (to && (out < 0 || ftruncate(out, (off_t)h.size))) die("Could not create", to);
    uint8_t *raw = malloc((size_t)AT_ONCE * DAISY_BLOCK);
    CC_SHA256_CTX sha;
    CC_SHA256_Init(&sha);
    const daisy_blocks *hp = &h;
    for (uint32_t first = 0; first < h.count; first += AT_ONCE) {
        uint32_t n = h.count - first < AT_ONCE ? h.count - first : AT_ONCE;
        daisy_block_room **r = rooms(n);
        dispatch_apply(n, DISPATCH_APPLY_AUTO, ^(size_t i) {
            uint32_t k = first + (uint32_t)i;
            all(0, in, daisy_block_packed(r[i]), b[k].packed, (off_t)at[k], from);
            errno = 0;
            if (!daisy_block_unpack(r[i], &b[k], daisy_block_packed(r[i]), raw + i * DAISY_BLOCK, length(hp, k))) die("Damaged", from);
        });
        size_t bytes = (size_t)(n - 1) * DAISY_BLOCK + length(&h, first + n - 1);
        CC_SHA256_Update(&sha, raw, (CC_LONG)bytes);
        if (to) all(1, out, raw, bytes, (off_t)first * DAISY_BLOCK, to);
    }
    CC_SHA256_Final(d, &sha);
    errno = 0;
    if (memcmp(d, h.sha256, 32)) { if (to) unlink(to); die("Damaged", from); }
    free(raw); free(b); free(at);
    close(in);
    if (to && close(out)) die("Could not write", to);
}
static void speed(const char *from) {
    daisy_blocks h;
    int in;
    uint64_t *at;
    daisy_block *b = open_packed(from, 0, 0, &in, &h, &at);
    daisy_block_room *r = daisy_block_room_new();
    uint8_t *out = malloc(DAISY_BLOCK);
    double bytes[256] = {0}, spent[256] = {0}, kept[256] = {0}, worst = 0, sum = 0, time = 0;
    uint32_t step = h.count / 4000 + 1;
    for (uint32_t i = 0; i < h.count; i += step) {
        all(0, in, daisy_block_packed(r), b[i].packed, (off_t)at[i], from);
        uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (!daisy_block_unpack(r, &b[i], daisy_block_packed(r), out, length(&h, i))) die("Damaged", from);
        double s = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1e9;
        int l = b[i].layout;
        bytes[l] += (double)length(&h, i); kept[l] += b[i].packed; spent[l] += s; sum += (double)length(&h, i); time += s;
        if (s > worst) worst = s;
    }
    for (int l = 0; l < 256; l++) if (bytes[l] > 0) printf("  layout %3d: %5.1f%% of the file, %3.0f%% kept, %5.0f MB/s\n", l, 100 * bytes[l] / sum, 100 * kept[l] / bytes[l], bytes[l] / spent[l] / 1e6);
    printf("%s: %.0f MB/s, slowest block %.2f ms\n", from, sum / time / 1e6, worst * 1e3);
}

int main(int argc, char **argv) {
    if (argc == 4 && !strcmp(argv[1], "pack")) {
        if (strcmp(argv[2], "-")) { puts(pack(argv[2], argv[3]) ? "packed" : "raw"); return 0; }
        char *line = NULL, *tab;
        size_t cap = 0;
        telling = 1;
        for (ssize_t n; (n = getline(&line, &cap, stdin)) > 0;) {
            line[n - 1] = 0;
            if (!(tab = strchr(line, '\t'))) return 2;
            *tab = 0;
            puts(pack(line, tab + 1) ? "packed" : "raw");
            fflush(stdout);
        }
    } else if (argc == 4 && !strcmp(argv[1], "unpack")) { uint8_t d[32]; unpack(argv[2], 0, 0, argv[3], d); }
    else if (argc == 3 && !strcmp(argv[1], "from")) {
        char *line = NULL, *to;
        size_t cap = 0;
        for (ssize_t n; (n = getline(&line, &cap, stdin)) > 0;) {
            line[n - 1] = 0;
            uint8_t d[32];
            off_t at = strtoll(line, &to, 10);
            uint64_t span = *to == '\t' ? strtoull(to + 1, &to, 10) : 0;
            if (*to++ != '\t' || !span) return 2;
            unpack(argv[2], at, span, *to ? to : NULL, d);
            for (int i = 0; i < 32; i++) printf("%02x", d[i]);
            puts("");
            fflush(stdout);
        }
    }
    else if (argc == 3 && !strcmp(argv[1], "speed")) speed(argv[2]);
    else return 2;
    return 0;
}
