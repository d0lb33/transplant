#pragma once
#include <stdlib.h>
#include <ctype.h>
#include <string.h>

/* A program installed under a subdirectory (often an architecture folder)
   can walk up from its executable before examining the install path. Give
   it a normal Windows install directory, separate from the user profile.
   Keep the original spelling usable in persisted paths and flat installs. */
#define W64_INSTALL "C:\\Games\\Transplant"
#define W64_LEGACY "C:\\daisy"
static inline const char *w64_install_dir(void) {
#ifndef DAISY_MANAGED
    const char *sub = getenv("W64_SUB");
    if (sub && *sub) return W64_INSTALL;
#endif
    return W64_LEGACY;
}

static inline int w64_sep(char c) { return c == '/' || c == '\\'; }

static inline const char *w64_unprefix(const char *path) {
    return !strncmp(path, "\\\\?\\", 4) || !strncmp(path, "\\\\.\\", 4) ? path + 4 : path;
}

/* Return the relative part, including an empty string for the root itself.
   A directory search also needs the canonical spelling of the alias used. */
static inline const char *w64_match_install(const char *path, const char **root) {
    if (path[0] != 'C' && path[0] != 'c') return NULL;
    const char *roots[] = { W64_LEGACY, W64_INSTALL };
    for (int i = 0; i < 2; i++) {
        const char *p = path, *r = roots[i];
        while (*r && (*r == '\\' ? w64_sep(*p) : tolower((unsigned char)*p) == tolower((unsigned char)*r))) { p++; r++; }
        if (!*r && (!*p || w64_sep(*p))) {
            if (root) *root = roots[i];
            return *p ? p + 1 : p;
        }
    }
    return NULL;
}

static inline const char *w64_install_relative(const char *path) {
    return w64_match_install(path, NULL);
}
