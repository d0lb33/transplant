/* conv12 asks Apple's converter for macOS 14 and leaves its other choices as they are. Loaded with DYLD_INSERT_LIBRARIES,
   this has it make iOS or iOS simulator libraries instead (DAISY_SC_OS is the converter's number for the system: 1 iOS,
   3 iOS simulator; DAISY_SC_MIN the version), and shaders that read a typed view of a buffer from where it starts.
   Metal makes such a view at multiples of 16 bytes only, so w64/d3d12.h gives the elements before the view's start in
   its descriptor. Without the switch the shaders ignore them. The switch is a C++ name in the converter's library: an
   older one may lack it. tools/convert_learned_stages.py (converter) builds and uses this for every conversion. */
#include <dlfcn.h>
#include <stdbool.h>
#include <stdlib.h>
void IRCompilerSetMinimumDeploymentTarget(void *compiler, int os, const char *version);
static void target(void *compiler, int os, const char *version) {
    const char *o = getenv("DAISY_SC_OS"), *v = getenv("DAISY_SC_MIN");
    void (*whole)(void *, bool) = (void (*)(void *, bool))dlsym(RTLD_DEFAULT, "_Z38IRCompilerSupportUnAlignedTypedBuffersP10IRCompilerb");
    IRCompilerSetMinimumDeploymentTarget(compiler, o ? atoi(o) : os, v ? v : version);
    if (whole) whole(compiler, true);
}
__attribute__((used, section("__DATA,__interpose"))) static const struct { void *now, *was; } swap[] = {
    {(void *)target, (void *)IRCompilerSetMinimumDeploymentTarget}};
