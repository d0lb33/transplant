// The sizes a screen says it has (runtime/modes.h), one list for DirectDraw, Direct3D 9 and Windows' own calls, and one for DXGI.
#include <stdio.h>
#include "../../runtime/modes.h"
static void print(const char *what, int n, uint32_t (*o)[2]) { printf("%s:", what); for (int i = 0; i < n; i++) printf(" %ux%u", o[i][0], o[i][1]); puts(""); }
static void usual(const char *what, int w, int h, int chosen, int who) { uint32_t o[MODES_ROOM][2]; print(what, usual_modes(w, h, chosen, who, o), o); }
int main(void) {
    uint32_t o[16][2];
    usual("Auto", 1280, 720, 0, MODES_D3D);
    usual("DirectDraw", 0, 0, 0, MODES_DDRAW);
    usual("540", 960, 540, 540, MODES_D3D);
    usual("1440", 2304, 1440, 1440, MODES_D3D);
    usual("Native", 3616, 2260, 2260, MODES_D3D);
    usual("DirectDraw 1440", 0, 0, 1440, MODES_DDRAW);
    print("DXGI 1440", screen_modes(2294, 1440, o, 16), o);
}
