#include <stdlib.h>
#include <string.h>
extern int getpid(void) __attribute__((weak_import));
static int state = 1;
static _Thread_local int tick;
static void __attribute__((constructor)) prepare(void) { state += 6; }
__attribute__((noinline)) int display(int x) { return x; }
static int (*volatile callback)(int) = display;
int main(int argc, char **argv) {
    if (!getpid || getpid() <= 0) return -1;
    return callback(state + argc + (int)strlen(argv[0]) + ++tick);
}
