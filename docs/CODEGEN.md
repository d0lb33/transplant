# Programs that generate code at run time

DAISY converts programs ahead of time. A converted program never has its code translated, interpreted or compiled by
DAISY while it runs. Some programs generate machine code themselves while they run (a JIT compiler, a hooking
library). This page says what each kind of generator gets instead. The decision is made in `tools/codegen.py`; the
run-time side is `w64/codegen.c` (Windows programs) and `linux/lx_sys.c` (Linux programs).

## Rules

- Ahead of time only: no JIT, no IL or bytecode interpreter supplied by DAISY, no run-time translation. The Unity
  runtime is checked for interpreter code and refused if it has any.
- A program's own script interpreters stay (Lua, QML, a game's virtual machine). They are part of the program.
- A program is never refused for being hard to convert. What stays a named stop is what has no Mac counterpart
  (kernel anti-cheat drivers) or must not be bypassed (DRM and copy protection).

## Generators

| generator | what the program gets |
|---|---|
| LuaJIT 2.1 | the Mac build of LuaJIT 2.1 (pinned, JIT disabled) in its place |
| LuaJIT 2.0, bytecode the Mac build cannot load, FFI calls to Windows functions | its own LuaJIT converted; the JIT is refused code memory, so LuaJIT runs its interpreter, as on a CPU without JIT support |
| Chromium Embedded Framework (CEF) | the Mac CEF of the same major version, bridged |
| PCRE2 JIT, SLJIT | The library falls back to its interpreter when code memory is refused. |
| MinHook, Detours | Transplant translates the library. A request for writable executable memory outside a module fails. The caller may stop if it requires the hook. |
| 64-bit Windows V8 DLL with the exported jitless flag and string setter | Transplant passes `--jitless` through the public API after DLL startup, before dependent libraries initialize V8 |
| V8, SpiderMonkey, JavaScriptCore, asmjit, Xbyak, LLVM, the Mono or CoreCLR JIT, HotSpot, emulator dynarecs | stopped by name when they ask for writable code memory |

The scanner recognizes library names and function strings. A statically linked
copy may lack those strings. An executable memory refusal by itself does not
identify a library or establish why the program stopped. In a translated program,
changing the original instruction bytes leaves the compiled ARM64 code unchanged.
