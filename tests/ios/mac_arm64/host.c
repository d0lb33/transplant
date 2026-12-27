#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>

static int (*entry)(int, char **);
int present(int x) { return 2 * x; }

static void *check(void *context) {
    char *args[] = {"test", NULL};
    // 7 (initialized state) + 1 argument + 4 letters + a per-thread counter.
    if (entry(1, args) != 26 || entry(1, args) != 28) return context;
    return NULL;
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    void *handle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!handle) { fprintf(stderr, "%s\n", dlerror()); return 2; }
    entry = dlsym(handle, "transplant_main");
    if (!entry || check(argv)) return 3;
    pthread_t thread;
    void *result;
    if (pthread_create(&thread, NULL, check, argv) || pthread_join(thread, &result) || result) return 4;
    puts("Mac arm64: constructor, callback, host call, system import and thread locals passed");
    return 0;
}
