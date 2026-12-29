/* Where the Unix socket of a named pipe is: in this user's temporary folder, under a hash of the pipe's name.
 *
 * The path of a socket has 103 characters at most, on a Mac and on iOS. The temporary folder of a sandboxed app has the app's
 * bundle ID in it and can be longer than that alone, and the one of an iPhone app leaves 14. A path that was cut off lies in
 * another folder, where the sandbox allows nothing: CreateNamedPipe then said "access denied", and Crashpad, which Unreal
 * Engine games start with, took the game's thread down. So a long path gets a short name, and a longer one is written as the
 * folder's number on its volume, which the system looks up as the same folder. Every process of the app comes to the same path. */
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>

/* dir ends in a slash. An empty path: there is no way to write it. */
static void pipe_place(const char *dir, uint64_t hash, struct sockaddr_un *a) {
    struct stat st; char name[16] = "p"; int n;
    memset(a, 0, sizeof *a); a->sun_family = AF_UNIX;
#define FITS(...) ((n = snprintf(a->sun_path, sizeof a->sun_path, __VA_ARGS__)) > 0 && n < (int)sizeof a->sun_path)
    if (FITS("%sdaisy-pipe-%016llx", dir, (unsigned long long)hash)) return;
    for (int i = 0; i < 13; i++) name[1 + i] = "0123456789abcdefghijklmnopqrstuv"[hash >> (5 * i) & 31];     /* all 64 bits */
    if (FITS("%s%s", dir, name)) return;
    if (!stat(dir, &st) && FITS("/.vol/%d/%llu/%s", st.st_dev, (unsigned long long)st.st_ino, name)) return;
#undef FITS
    a->sun_path[0] = 0;
}
