/* pinned.h: the registers of a Windows program stay in registers of the phone or Mac from one block to the next.

   A block has five instructions on average, so loading its registers from cpu_t and storing them again cost several times
   the work itself. Here a block takes them as arguments and hands them on in a tail call; preserve_none gives a function
   enough argument registers for all of them. cpu_t holds them only while code of ours runs (A64_SYNC, A64_RELOAD).

   In a 64-bit program a fault still finds every register: each guest access that can fault is one asm instruction with the guest registers as
   operands in the registers they were passed in, and a row in a table of the module gives the guest address of that
   instruction. Nothing is stored for it, except the flags where something still reads them.
   xmm8 to xmm15 are not passed: they live in cpu_t, and rows after the access's own say where those are that it does not have yet. A 32-bit program does not go on
   after a fault: its accesses are ordinary ones, and there is room to pass every register and the start of its memory. */
#pragma once
#define A64_BLOCK __attribute__((preserve_none))
typedef uint8_t a64_v __attribute__((vector_size(16)));
/* name, number, and the register preserve_none passes it in (c comes first, in x20) */
#ifdef GUEST64
#define A64_GPRS(X) X(rax, 0, 21) X(rcx, 1, 22) X(rdx, 2, 23) X(rbx, 3, 24) X(rsp, 4, 25) X(rbp, 5, 26) X(rsi, 6, 27) X(rdi, 7, 28) \
    X(r8, 8, 0) X(r9, 9, 1) X(r10, 10, 2) X(r11, 11, 3) X(r12, 12, 4) X(r13, 13, 5) X(r14, 14, 6) X(r15, 15, 7)
#define A64_XMMS(X) X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7)
#define A64_REG "x"
#define A64_MPARAM
#define A64_MARG
#define A64_MLOCAL uint8_t *const M = 0;
#define A64_NOFLAGS A64_ANY(greg_t, 10), A64_ANY(greg_t, 11), A64_ANY(greg_t, 12), A64_ANY(uint32_t, 13), A64_ANY(uint32_t, 14)
#define A64_MPIN
#define A64_MPINNED
#define A64_NFL 10
#define A64_NFA 11
#define A64_NOP 13
#define A64_NCF 14
#define A64_RFL "x10"                   /* fres, fb and fop, where a return leaves its flags and address */
#define A64_RTO "x12"
#define A64_ROP "x13"
#define A64_CALL_CHANGES "x9", "x11", "x14", "x15", "x16", "x17", "x19"
#else
#define A64_GPRS(X) X(eax, 0, 21) X(ecx, 1, 22) X(edx, 2, 23) X(ebx, 3, 24) X(esp, 4, 25) X(ebp, 5, 26) X(esi, 6, 27) X(edi, 7, 28)
#define A64_XMMS(X) X(0) X(1) X(2) X(3) X(4) X(5) X(6) X(7)
#define A64_REG "w"                     /* (as "x" the compiler clears the upper half first) */
#define A64_MPARAM , uint8_t *M           /* x0 */
#define A64_MARG , M
#define A64_MLOCAL
#define A64_NOFLAGS A64_ANY(greg_t, 1), A64_ANY(greg_t, 2), A64_ANY(greg_t, 3), A64_ANY(uint32_t, 4), A64_ANY(uint32_t, 5)
#define A64_MPIN register uint8_t *p_M __asm__("x0") = M;
#define A64_MPINNED , "r"(p_M)
#define A64_NFL 1
#define A64_NFA 2
#define A64_NOP 4
#define A64_NCF 5
#define A64_RFL "x1"
#define A64_RTO "x3"
#define A64_ROP "x4"
#define A64_CALL_CHANGES "x2", "x5", "x6", "x7", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x19"
#endif

#define A64_GPARAM(n, k, h) , greg_t n
#define A64_XPARAM(k) , a64_v a64v##k
#define A64_PARAMS cpu_t *restrict c A64_GPRS(A64_GPARAM) A64_MPARAM, greg_t fres, greg_t fa, greg_t fb, uint32_t fop, uint32_t fcf A64_XMMS(A64_XPARAM)
#define A64_GARG(n, k, h) , n
#define A64_XARG(k) , a64x##k.v
#define A64_ARGS c A64_GPRS(A64_GARG) A64_MARG, fres, fa, fb, fop, fcf A64_XMMS(A64_XARG)
/* the same where nothing reads the flags any more: whatever is in their registers (__builtin_nondeterministic_value
   would be a zero, set for every branch) */
#define A64_ANY(T, h) A64_ANY_(T, h)
#define A64_ANY_(T, h) ({ register T v_ __asm__("x" #h); __asm__("" : "=r"(v_)); v_; })
/* a register nothing reads any more: from here on whatever is in it (n: a number of its own, or the compiler takes two of
   these for the same value and keeps it) */
#define A64_DEAD(r, h, n) { register greg_t v_ __asm__("x" #h); __asm__("" : "=r"(v_) : "i"(n)); r = v_; }
#define A64_XDEAD(k, n) { register a64_v v_ __asm__("v" #k); __asm__("" : "=w"(v_) : "i"(n)); a64x##k.v = v_; }
/* a value put in its register once, when it is made. The compiler does not know that it is still there after an access or a
   branch, which need every register in its place, and moved or made it again for each */
#define A64_HOME(r, h) { register greg_t v_ __asm__("x" #h) = r; __asm__("" : "+r"(v_)); r = v_; }
#define A64_HOMEW(r, h) { register greg_t v_ __asm__("x" #h) = r; __asm__("" : "+r"(v_)); __builtin_assume(v_ <= 0xffffffffu); r = v_; }
#define A64_XHOME(k) { register a64_v v_ __asm__("v" #k) = a64x##k.v; __asm__("" : "+w"(v_)); a64x##k.v = v_; }
#define A64_ARGS_NF c A64_GPRS(A64_GARG) A64_MARG, A64_NOFLAGS A64_XMMS(A64_XARG)
#define A64_XLOCAL(k) xmm_t a64x##k; a64x##k.v = a64v##k;
#define A64_LOCALS A64_XMMS(A64_XLOCAL) A64_MLOCAL (void)M;

#define A64_GSYNC(n, k, h) c->r[k] = n;
#define A64_XSYNC(k) c->x[k] = a64x##k;
#define A64_FSYNC c->fop = fop; c->fres = fres; c->fa = fa; c->fb = fb; c->fcf = fcf;
#define A64_SYNC A64_GPRS(A64_GSYNC) A64_XMMS(A64_XSYNC) A64_FSYNC
#define A64_GRELOAD(n, k, h) n = c->r[k];
#define A64_XRELOAD(k) a64x##k = c->x[k];
#define A64_RELOAD A64_GPRS(A64_GRELOAD) A64_XMMS(A64_XRELOAD) fop = c->fop; fres = c->fres; fa = c->fa; fb = c->fb; fcf = c->fcf;

/* ---------------------------------------------------------------- blocks and the way to them */
typedef A64_BLOCK void (*a64_blk)(A64_PARAMS);
A64_BLOCK void a64_leave(A64_PARAMS);     /* to c->eip, wherever that is (A64_DISPATCHER) */
/* where each address of the program leads, for returns and indirect calls. One table for all threads: a pair is read and
   written whole (16 aligned bytes, one ldp or stp, are atomic from the A13 and the M1 on) */
#define A64_NWAY 131072
typedef struct { uint64_t a; a64_blk fn; } __attribute__((aligned(16))) a64_way;
#define A64_GLOAD(n, k, h) greg_t n = c->r[k];
#define A64_XLOAD(k) xmm_t a64x##k = c->x[k];
/* FPCR.AH, for the program's own code only (A64_AFP). A NaN's sign does not change there, and compilers make constants by
   negating one, so the Mac's code runs without it. Reading the register is free, writing it takes some 40 cycles */
#define A64_AH 2ull
static inline uint64_t a64_fpcr(void) { uint64_t v; __asm__ volatile("mrs %0, fpcr" : "=r"(v)); return v; }
static inline void a64_fpmode(uint64_t v) { if (a64_fpcr() != v) __asm__ volatile("msr fpcr, %0" : : "r"(v)); }
/* A call of the program is a call of the processor, and its return a return, so the processor knows where a return leads
   before it is there: as jumps through the table every one was a guess. Nothing depends on the two matching. A return
   hands on the address it goes to (in fb; the flags whole in fres where the caller reads them), and a caller that finds
   another than its own goes there (A64_CALLED). A program that leaves calls without returning (longjmp, an exception, a
   change of stacks) leaves their frames on our stack, which A64_DISPATCHER clears when they are many */
#define A64_PIN(n, k, h) register greg_t p_##n __asm__(A64_REG #h) = n;
#define A64_PINNED(n, k, h) , "r"(p_##n)
#define A64_XPIN(k) register a64_v p_x##k __asm__("v" #k) = a64x##k.v;
#define A64_XPINNED(k) , "w"(p_x##k)
/* the end of a function: each register in its place, and nothing after that but what the function has on our stack */
#define A64_RETURN(to, PUT, ...) { A64_GPRS(A64_PIN) A64_XMMS(A64_XPIN) A64_MPIN register cpu_t *p_c __asm__("x20") = c; register greg_t p_to __asm__(A64_RTO) = to; PUT \
    __asm__ volatile("" : : "r"(p_c), "r"(p_to) A64_GPRS(A64_PINNED) A64_XMMS(A64_XPINNED) A64_MPINNED __VA_ARGS__); return; }
#define A64_RET(to) A64_RETURN(to, )
#define A64_RET_FLAGS(to, fl) A64_RETURN(to, register greg_t p_fl __asm__(A64_RFL) = fl; register uint32_t p_op __asm__(A64_ROP) = FOP(F_RAW, 2);, , "r"(p_fl), "r"(p_op))
#define A64_PINIO(n, k, h) , "+r"(p_##n)
#define A64_XPINIO(k) , "+w"(p_x##k)
#define A64_BACK(n, k, h) n = p_##n;
#define A64_XBACK(k) a64x##k.v = p_x##k;
/* where the program goes on after a call, made once (the compiler would make it again behind the call) */
#define A64_FROM_HERE(at) greg_t ra_ = (at); __asm__("" : "+r"(ra_));
/* the call: every register goes with it and comes back; back_ is where the program goes on. The asm keeps the return address of the processor on
   our stack, and ra_ beside it, so the compiler makes no frame for a call. (It keeps nothing below the stack pointer: GUEST_CC in
   tools/buildcache.py says so.) FLAGS says whether the flags go with it too ("+r"): no function reads those of its caller, so a call of the
   program only brings some back ("=r") */
#define A64_BL(insn, FLAGS, INIT, ...) greg_t back_; { register greg_t p_ra __asm__("x8") = ra_; A64_GPRS(A64_PIN) A64_XMMS(A64_XPIN) A64_MPIN register cpu_t *p_c __asm__("x20") = c; \
    register greg_t p_to __asm__(A64_RTO), p_fl __asm__(A64_RFL); register uint32_t p_op __asm__(A64_ROP); INIT \
    __asm__ volatile("stp x8, x30, [sp, #-16]!\n\t" insn "\n\tldp x8, x30, [sp], #16" : "+r"(p_ra), "=r"(p_to), FLAGS(p_fl), FLAGS(p_op) A64_GPRS(A64_PINIO) A64_XMMS(A64_XPINIO) : "r"(p_c) A64_MPINNED, __VA_ARGS__ : A64_CALL_CHANGES, \
        "v8", "v9", "v10", "v11", "v12", "v13", "v14", "v15", "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23", "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31", "cc", "memory"); \
    ra_ = p_ra; back_ = p_to; fres = p_fl; fop = p_op; fa = fb = 0; fcf = 0; A64_GPRS(A64_BACK) A64_XMMS(A64_XBACK) }
#define A64_CALL(fn_) A64_BL("bl %[f]", "=r", , [f] "S"(fn_))
#define A64_CALL_AT(to) greg_t t_ = (to); a64_way w_ = a64_way_read(a64_way_of(t_)); \
    if (__builtin_expect(w_.a != t_, 0)) { c->eip = t_; w_.fn = a64_leave; } A64_BL("blr %[f]", "=r", , [f] "r"(w_.fn))
#define A64_CALLED(ARGS) if (__builtin_expect(back_ != ra_, 0)) { c->eip = back_; MUSTTAIL return a64_leave(ARGS); }
extern __attribute__((visibility("hidden"))) a64_way a64_ways[A64_NWAY];
#define A64_WAYS A64_STOPS a64_way a64_ways[A64_NWAY] = {{~0ull, 0}}      /* the one definition; address 0 is not a match for an empty entry */
/* an error of the program at an address (a64_trap). Compilers put an int3 behind every call that does not return, so there are many */
#define A64_STOP(at, kind) { c->eip = (at); MUSTTAIL return a64_stop##kind(A64_ARGS); }
#define A64_STOP_FN(kind) __attribute__((visibility("hidden"), noinline)) A64_BLOCK void a64_stop##kind(A64_PARAMS)
A64_STOP_FN(0); A64_STOP_FN(1); A64_STOP_FN(2); A64_STOP_FN(3);
#define A64_STOP_IS(kind) A64_STOP_FN(kind) { A64_LOCALS A64_SYNC a64_trap(c, c->eip, kind); }
#define A64_STOPS A64_STOP_IS(0) A64_STOP_IS(1) A64_STOP_IS(2) A64_STOP_IS(3)
static inline a64_way *a64_way_of(uint64_t a) { return (a64_way *)((char *)a64_ways + ((a ^ a >> 16) & 2 * (A64_NWAY - 1)) * (sizeof(a64_way) / 2)); }
static inline a64_way a64_way_read(const a64_way *w) { a64_way v; __asm__("ldp %0, %1, [%2]" : "=r"(v.a), "=r"(v.fn) : "r"(w), "m"(*w)); return v; }
static inline void a64_way_write(a64_way *w, uint64_t a, a64_blk fn) { __asm__("stp %1, %2, [%3]" : "=m"(*w) : "r"(a), "r"(fn), "r"(w)); }
static inline a64_blk a64_known(uint64_t a) { a64_way w = a64_way_read(a64_way_of(a)); return w.a == a ? w.fn : 0; }
#define A64_JUMP(ARGS, to) do { greg_t t_ = (to); a64_way w_ = a64_way_read(a64_way_of(t_)); \
    if (__builtin_expect(w_.a == t_, 1)) MUSTTAIL return w_.fn(ARGS); c->eip = t_; MUSTTAIL return a64_leave(ARGS); } while (0)
/* out of the program's code with its registers and back into it, and into it from ours. next(c) gives the block c->eip leads
   to, or runs the function of ours there (0; c->eip is then its return address). ended(a): whether a is where a call from
   here returns to. level: the innermost such call, whose jb starts it again from cpu_t with nothing on the stack above it */
#define A64_DISPATCHER(next, ended, level) A64_WAYS; \
    static __attribute__((noinline)) void a64_shed(void) { \
        static __thread uintptr_t floor; uintptr_t here = (uintptr_t)__builtin_frame_address(0); pthread_t me = pthread_self(); \
        if (!floor) floor = (uintptr_t)pthread_get_stackaddr_np(me) - pthread_get_stacksize_np(me) / 2; \
        if (here < floor && (uintptr_t)level - here > 65536) _longjmp(level->jb, 1); } \
    A64_BLOCK void a64_leave(A64_PARAMS) { A64_LOCALS A64_SYNC a64_blk f = next(c); a64_shed(); A64_RELOAD if (f) MUSTTAIL return f(A64_ARGS); A64_RET(c->eip); } \
    void a64_go(cpu_t *c) { do { a64_blk f = next(c); if (f) a64_enter(c, f); } while (!ended(c->eip)); }

#ifdef GUEST64
/* ---------------------------------------------------------------- guest accesses that can fault */
/* a row: where the instruction is, from the row itself, and the guest address of what it does, from the module's base.
   A64_ROWS is the module's own section (lift_a64.py). Rows with an odd pc belong to the one before them
   and name up to three of xmm8 to xmm15: 4 bits each from bit 4 on, and at is an instruction with the v registers that have them */
typedef struct { int32_t pc; uint32_t at; } a64_row;
#define A64_LATE
#define A64_LATE_IN
static inline void a64_late(cpu_t *c, a64_row w, const void *v) {
    static const uint8_t at[3] = {0, 5, 16}; for (int k = 0, x; k < 3; k++) if ((x = w.pc >> (4 + 4 * k) & 15)) memcpy(&c->x[x], (const char *)v + 16 * (w.at >> at[k] & 31), sizeof *c->x); }
/* after a fault at pc, with the host registers x and v: the guest registers into c, the way a stored block leaves them.
   0: pc is not in this table, and c has them already */
#define A64_FROM(n, k, h) c->r[k] = (greg_t)x[h];
static inline int a64_faulted(cpu_t *c, const a64_row *w, const a64_row *end, uint64_t base, uint64_t pc, const uint64_t *x, const void *v) {
    for (; w && w < end; w++) if ((uint64_t)(uintptr_t)w + (int64_t)w->pc == pc) {
        A64_GPRS(A64_FROM) memcpy(c->x, v, 8 * sizeof *c->x); c->eip = (greg_t)(base + w->at);
        while (++w < end && w->pc & 1) a64_late(c, *w, v);
        return 1; }
    return 0;
}
#define A64_AT(insn, out, at_, ...) { A64_GPRS(A64_PIN) A64_XMMS(A64_XPIN) \
    __asm__ volatile("1: " insn "\n.pushsection " A64_ROWS "\n.p2align 2\n.long 1b - ., %c[at]" A64_LATE "\n.popsection" \
        : out : [at] "i"(at_), "r"(c), A64_LATE_IN __VA_ARGS__ A64_GPRS(A64_PINNED) A64_XMMS(A64_XPINNED) : "memory"); }
#define A64_OFF(p_, o_) [p] "r"(p_), [o] "i"(o_)
#define A64_MISO(p_, o_, n) A64_MIS((uintptr_t)(p_) + ((o_) & ((n) - 1)), n)
#define A64_NONE
#define A64_PLD(insn, R, a, o_, at) ({ uint8_t *p_ = MEM(a); R v_; A64_AT(insn ", [%[p], #%c[o]]", [v] "=r"(v_), at, A64_OFF(p_, o_)) v_; })
#define A64_PLDO(n, plain, ord, R, a, o_, at) ({ uint8_t *p_ = MEM(a); R v_; \
    if (A64_MISO(p_, o_, n)) { A64_AT(plain ", [%[p], #%c[o]]", [v] "=r"(v_), at, A64_OFF(p_, o_)) __atomic_thread_fence(__ATOMIC_ACQUIRE); } \
    else A64_AT(ord ", [%[p], #%c[o]]", [v] "=r"(v_), at, A64_OFF(p_, o_)) v_; })
#define A64_PST(insn, C, a, o_, at, val) do { uint8_t *p_ = MEM(a); A64_AT(insn ", [%[p], #%c[o]]", A64_NONE, at, A64_OFF(p_, o_), [v] C(val)) } while (0)
#define A64_PSTO(n, plain, ord, a, o_, at, val) do { uint8_t *p_ = MEM(a); \
    if (A64_MISO(p_, o_, n) && A64_APART((uintptr_t)(p_) + (o_), n)) { __atomic_thread_fence(__ATOMIC_RELEASE); A64_AT(plain ", [%[p], #%c[o]]", A64_NONE, at, A64_OFF(p_, o_), [v] "r"(val)) } \
    else A64_AT(ord ", [%[p], #%c[o]]", A64_NONE, at, A64_OFF(p_, o_), [v] "r"(val)) } while (0)
/* the helpers of x86cpu.h with a constant offset and the instruction's place added: p plain, op ordered */
/* (the instruction clears the bits above what it loads; the compiler is told so) */
#define A64_NARROW(T, x) ({ uint64_t n_ = (x); __builtin_assume(n_ <= (T)~0ull); (T)n_; })
#define LD8p(a, o, at) A64_NARROW(uint8_t, A64_PLD("ldrb %w[v]", uint64_t, a, o, at))
#define LD16p(a, o, at) A64_NARROW(uint16_t, A64_PLD("ldrh %w[v]", uint64_t, a, o, at))
#define LD32p(a, o, at) A64_NARROW(uint32_t, A64_PLD("ldr %w[v]", uint64_t, a, o, at))
#define LD64p(a, o, at) A64_PLD("ldr %x[v]", uint64_t, a, o, at)
#define LD8op(a, o, at) A64_NARROW(uint8_t, A64_PLD("ldapurb %w[v]", uint64_t, a, o, at))
#define LD16op(a, o, at) A64_NARROW(uint16_t, A64_PLDO(2, "ldrh %w[v]", "ldapurh %w[v]", uint64_t, a, o, at))
#define LD32op(a, o, at) A64_NARROW(uint32_t, A64_PLDO(4, "ldr %w[v]", "ldapur %w[v]", uint64_t, a, o, at))
#define LD64op(a, o, at) A64_PLDO(8, "ldr %x[v]", "ldapur %x[v]", uint64_t, a, o, at)
#define ST8p(a, o, at, v) A64_PST("strb %w[v]", "r", a, o, at, (uint32_t)(v))
#define ST16p(a, o, at, v) A64_PST("strh %w[v]", "r", a, o, at, (uint32_t)(v))
#define ST32p(a, o, at, v) A64_PST("str %w[v]", "r", a, o, at, (uint32_t)(v))
#define ST64p(a, o, at, v) A64_PST("str %x[v]", "r", a, o, at, (uint64_t)(v))
#define ST8op(a, o, at, v) A64_PST("stlurb %w[v]", "r", a, o, at, (uint32_t)(v))
#define ST16op(a, o, at, v) A64_PSTO(2, "strh %w[v]", "stlurh %w[v]", a, o, at, (uint32_t)(v))
#define ST32op(a, o, at, v) A64_PSTO(4, "str %w[v]", "stlur %w[v]", a, o, at, (uint32_t)(v))
#define ST64op(a, o, at, v) A64_PSTO(8, "str %x[v]", "stlur %x[v]", a, o, at, (uint64_t)(v))
/* a locked instruction on an aligned address: v goes in, what memory held comes out */
#define A64_AMO(insn, x, T, a, at, val) ({ uint8_t *p_ = MEM(a); uint64_t i_ = (T)(val), o_; A64_AT(insn " %" x "[i], %" x "[o], [%[p]]", [o] "=r"(o_), at, [p] "r"(p_), [i] "r"(i_)) (T)o_; })
#define A64_AMOS(insn, T, a, at, val) (sizeof(T) == 8 ? A64_AMO(insn, "x", T, a, at, val) : sizeof(T) == 4 ? A64_AMO(insn, "w", T, a, at, val) : \
    sizeof(T) == 2 ? A64_AMO(insn "h", "w", T, a, at, val) : A64_AMO(insn "b", "w", T, a, at, val))
#define A64_fetch_add(T, a, at, v) A64_AMOS("ldaddal", T, a, at, v)
#define A64_fetch_sub(T, a, at, v) A64_AMOS("ldaddal", T, a, at, 0 - (v))
#define A64_fetch_or(T, a, at, v) A64_AMOS("ldsetal", T, a, at, v)
#define A64_fetch_and(T, a, at, v) A64_AMOS("ldclral", T, a, at, ~(v))
#define A64_fetch_xor(T, a, at, v) A64_AMOS("ldeoral", T, a, at, v)
#define A64_add_fetch(T, a, at, v) (T)(A64_fetch_add(T, a, at, v) + (v))
#define A64_sub_fetch(T, a, at, v) (T)(A64_fetch_sub(T, a, at, v) - (v))
#define A64_exchange_n(T, a, at, v) A64_AMOS("swpal", T, a, at, v)
#define A64_CAS_(insn, x, T, a, at, old, new) { uint8_t *p_ = MEM(a); uint64_t n_ = (T)(new), e_ = (T)(old); A64_AT(insn " %" x "[e], %" x "[n], [%[p]]", [e] "+r"(e_), at, [p] "r"(p_), [n] "r"(n_)) old = (T)e_; }
#define A64_CAS(T, a, at, old, new) do { if (sizeof(T) == 8) A64_CAS_("casal", "x", T, a, at, old, new) else if (sizeof(T) == 4) A64_CAS_("casal", "w", T, a, at, old, new) \
    else if (sizeof(T) == 2) A64_CAS_("casalh", "w", T, a, at, old, new) else A64_CAS_("casalb", "w", T, a, at, old, new) } while (0)
#define A64_PLDV(insn, R, a, o_, at) ({ uint8_t *p_ = MEM(a); R v_; A64_AT(insn ", [%[p], #%c[o]]", [v] "=w"(v_), at, A64_OFF(p_, o_)) v_; })
#define LDFp(a, o, at) A64_PLDV("ldr %s[v]", float, a, o, at)
#define LDDp(a, o, at) A64_PLDV("ldr %d[v]", double, a, o, at)
#define LDXp(a, o, at, x) ((x)->v = A64_PLDV("ldr %q[v]", a64_v, a, o, at))
#define STFp(a, o, at, v) A64_PST("str %s[v]", "w", a, o, at, (float)(v))
#define STD_p(a, o, at, v) A64_PST("str %d[v]", "w", a, o, at, (double)(v))
#define STXp(a, o, at, x) A64_PST("str %q[v]", "w", a, o, at, (x)->v)
#define LDFop(a, o, at) ({ union { uint32_t u; float f; } f_ = {LD32op(a, o, at)}; f_.f; })
#define LDDop(a, o, at) ({ union { uint64_t u; double f; } f_ = {LD64op(a, o, at)}; f_.f; })
#define LDXop(a, o, at, x) do { xmm_t *x_ = (x); uint64_t l_ = LD64op(a, o, at), h_ = LD64op(a, (o) + 8, at); x_->q[0] = l_; x_->q[1] = h_; } while (0)
#define STFop(a, o, at, v) do { union { float f; uint32_t u; } f_ = {v}; ST32op(a, o, at, f_.u); } while (0)
#define STD_op(a, o, at, v) do { union { double f; uint64_t u; } f_ = {v}; ST64op(a, o, at, f_.u); } while (0)
#define STXop(a, o, at, x) do { const xmm_t s_ = *(x); ST64op(a, o, at, s_.q[0]); ST64op(a, (o) + 8, at, s_.q[1]); } while (0)
#endif
