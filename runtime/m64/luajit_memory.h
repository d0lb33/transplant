/* A Mac game's LuaJIT, on iOS or translated, can not run code that it writes. It has an interpreter, and goes on in it after
   some refusals and not after others:
     - it asks for plain memory first (mmap), writes a loop's code there, and then asks to run it (mprotect). A refusal of the
       second ends the game: "runtime code generation failed, restricted kernel?";
     - a refusal of the first is taken well. A newer LuaJIT (2.1.1795877850, for one) switches its compiler off for
       good. An older one (2.1.1710088188) asks for memory near its own code only, and tries each hot loop again and again.
   So the first is refused. Its size is LuaJIT's own (sizemcode, 32 KB or 64 KB), and the code that asks is in an image that
   has the text of that error, which every LuaJIT with such a compiler has. The place that asked is remembered, for a script
   that sets another size later. A newer one whose size is set before its first hot loop is not known, and ends the game. LuaJIT's heap takes 128 KB and more at a time, from another place.
   Used for arm64 (macios/kit/System.m) and x86-64 (m64glue.c). */
#ifndef LUAJIT_MEMORY_H
#define LUAJIT_MEMORY_H
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
/* does the code at `from`, in an image whose text is [lo, hi), ask for n bytes of plain memory to write code into? */
static int luajit_writes_code(uintptr_t from, uintptr_t lo, uintptr_t hi, size_t n) {
    static _Atomic uintptr_t places[8], with[32], without[512];
    static _Atomic unsigned np, nw, no;
    for (unsigned i = 0; i < 8; i++) if (places[i] == from) return 1;
    if (n != 0x8000 && n != 0x10000) return 0;
    int has = 0;
    for (unsigned i = 0; i < 32 && !has; i++) has = with[i] == lo;
    if (!has) {
        for (unsigned i = 0; i < 512 && without[i]; i++) if (without[i] == lo) return 0;
        static const char text[] = "code generation failed, restricted kernel?";
        if (!memmem((const void *)lo, hi - lo, text, sizeof text - 1)) { without[no++ % 512] = lo; return 0; }
        with[nw++ % 32] = lo;
    }
    places[np++ % 8] = from;
    return 1;
}
#endif
