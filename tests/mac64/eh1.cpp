/* tests/mac64 eh1: a program with its own language's exceptions, as LuaJIT and Rust have them: raised with
   _Unwind_RaiseException, and taken by a personality routine of the program's, among C++ frames. */
#include <cstdint>
#include <cstdio>
#include <unwind.h>
extern "C" int catcher(void (*f)(void *), void *a);        /* calls f(a): 0, or the code of what it caught */
extern "C" const uintptr_t catcher_land;                     /* where it goes on then */
#if defined(__x86_64__)
__asm__(".text\n.globl _catcher\n.p2align 4\n_catcher:\n.cfi_startproc\n.cfi_personality 155, _mine\n sub $24, %rsp\n.cfi_def_cfa_offset 32\n"
        " mov %rdi, %rax\n mov %rsi, %rdi\n call *%rax\n xor %eax, %eax\nLland:\n add $24, %rsp\n ret\n.cfi_endproc\n.data\n.p2align 3\n.globl _catcher_land\n_catcher_land: .quad Lland\n.text\n");
#else
__asm__(".text\n.globl _catcher\n.p2align 2\n_catcher:\n.cfi_startproc\n.cfi_personality 155, _mine\n stp x29, x30, [sp, #-16]!\n.cfi_def_cfa_offset 16\n"
        ".cfi_offset w30, -8\n.cfi_offset w29, -16\n mov x9, x0\n mov x0, x1\n blr x9\n mov w0, #0\nLland:\n ldp x29, x30, [sp], #16\n ret\n.cfi_endproc\n.data\n.p2align 3\n.globl _catcher_land\n_catcher_land: .quad Lland\n.text\n");
#endif
static const uint64_t MINE = 0x4d494e4500000000ull;
static int skip;                                            /* how many catchers let it pass */
static int asked;
extern "C" _Unwind_Reason_Code mine(int, _Unwind_Action a, uint64_t cls, _Unwind_Exception *e, _Unwind_Context *c) {
    static uintptr_t frame;
    if (_Unwind_GetRegionStart(c) != (uintptr_t)catcher || _Unwind_GetIP(c) - (uintptr_t)catcher > 64) printf("not its frame\n");
    if (a & _UA_SEARCH_PHASE) {
        if (asked++ < skip) return _URC_CONTINUE_UNWIND;
        frame = _Unwind_GetCFA(c); return _URC_HANDLER_FOUND;
    }
    if (!(a & _UA_HANDLER_FRAME)) { printf("passes a catcher\n"); return _URC_CONTINUE_UNWIND; }
    if (_Unwind_GetCFA(c) != frame) printf("another frame\n");
    int code = 99;
    if ((cls & ~0xffffffffull) == MINE) code = (int)(cls & 0xffffffff); else _Unwind_DeleteException(e);
    _Unwind_SetGR(c, 0, (uintptr_t)code); _Unwind_SetIP(c, catcher_land);
    return _URC_INSTALL_CONTEXT;
}
struct S { const char *n; ~S() { printf("~%s\n", n); } };
static _Unwind_Exception ex;
static void gone(_Unwind_Reason_Code, _Unwind_Exception *) { printf("let go\n"); }
__attribute__((noinline)) static void raise_mine(int code, bool clean) {
    ex = {}; ex.exception_class = MINE | (uint64_t)code; ex.exception_cleanup = clean ? gone : nullptr;
    printf("not taken: %d\n", (int)_Unwind_RaiseException(&ex));
}
static void through(void *a) { S s{"through"}; raise_mine((int)(intptr_t)a, false); }
static void nested(void *a) { S s{"nested"}; printf("inner %d\n", catcher(through, a)); }
static void cxx(void *) { S s{"cxx"}; throw 5; }
static void both(void *a) { try { through(a); } catch (int) { printf("not an int\n"); } }
int main() {
    printf("own: %d\n", catcher(through, (void *)7));
    asked = 0; skip = 1; printf("outer: %d\n", catcher(nested, (void *)8));
    asked = 0; skip = 0; printf("C++ in a catcher: %d\n", catcher(cxx, nullptr));
    asked = 0; printf("past catch (int): %d\n", catcher(both, (void *)9));
    try { S s{"main"}; raise_mine(3, true); } catch (...) { printf("catch (...)\n"); }
    try { throw 6; } catch (int i) { printf("C++ still: %d\n", i); }
    asked = 0; skip = 9; printf("nobody: %d\n", catcher([](void *) { raise_mine(4, false); }, nullptr));
    return 0;
}
