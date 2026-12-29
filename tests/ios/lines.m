// Drives daisy_next_lines and daisy_next_rate (ios/PerfMonitor.m) with five-second windows; one failed expectation ends the test.
#include "PerfMonitor.h"
int daisy_refresh(void);
#include <stdio.h>
#include <stdlib.h>
int pe2_resting(int which) { return -1; }
void pe2_spin_times(double *t) { t[0] = t[1] = t[2] = 0; }
static void want(const char *what, int got, int expected) { if (got != expected) { fprintf(stderr, "%s: %d, not %d\n", what, got, expected); exit(1); } }
static int run(int lines, int most, double busy, double fps, uint32_t mb, int windows, daisy_steps *s) { while (windows--) lines = daisy_next_lines(lines, most, busy, fps, mb, s); return lines; }
static int hold(int rate, int forty, double fps, double work, int windows, daisy_pace *s) { while (windows--) rate = daisy_next_rate(rate, forty, fps < rate ? fps : rate, work, s); return rate; }
int main(void) {
    daisy_steps s = {0};
    want("steady", run(720, 1080, .7, 60, 2000, 50, &s), 720);
    want("too busy", run(720, 1080, .95, 40, 2000, 1, &s), 660);
    s = (daisy_steps){0};
    want("busy for long stops at the smallest", run(720, 1080, .95, 20, 2000, 40, &s), 480);
    s = (daisy_steps){0};
    want("no memory left", run(720, 1080, .3, 60, 100, 1, &s), 660);
    s = (daisy_steps){0};
    want("little memory left", run(720, 1080, .3, 60, 400, 50, &s), 720);
    want("calm, but not for long", run(720, 1080, .3, 60, 2000, 2, &s), 720);
    want("calm", run(720, 1080, .3, 60, 2000, 1, &s), 810);
    want("the screen's own size is the most", run(720, 750, .3, 60, 2000, 50, &(daisy_steps){0}), 720);
    // a step up that is too much is taken back, and tried less and less often
    s = (daisy_steps){0};
    int lines = 720, changes = 0;
    for (int i = 0; i < 720; i++) { int next = daisy_next_lines(lines, 1080, lines > 720 ? .95 : .5, 60, 2000, &s); changes += next != lines; lines = next; }   // an hour
    if (changes > 40) { fprintf(stderr, "%d changes in an hour\n", changes); return 1; }
    want("holds 60", hold(60, 1, 60, 12, 50, &(daisy_pace){0}), 60);
    want("one slow stretch", hold(60, 1, 45, 20, 1, &(daisy_pace){0}), 60);
    want("nearly 60", hold(60, 1, 48, 20, 50, &(daisy_pace){0}), 40);
    want("nearly 60, on a screen that cannot show 40", hold(60, 0, 48, 20, 50, &(daisy_pace){0}), 30);
    want("far from 60", hold(60, 1, 28, 34, 2, &(daisy_pace){0}), 30);
    want("loading", hold(60, 1, 5, 200, 50, &(daisy_pace){0}), 60);
    want("room again", hold(30, 1, 99, 10, 3, &(daisy_pace){0}), 60);
    want("room for a little more", hold(30, 1, 99, 18, 50, &(daisy_pace){0}), 40);
    want("no room", hold(30, 1, 99, 27, 50, &(daisy_pace){0}), 30);
    // the frames of two windows after a level loaded: 60 a second but for a few long ones. Then a program that is late in two of five.
    double took[218];
    for (int i = 0; i < 218; i++) took[i] = i < 202 ? .0167 : i < 217 ? .07 : .558;
    want("a few long frames", (int)(daisy_steady_fps(took, 218) + .5), 60);
    for (int i = 0; i < 218; i++) took[i] = i < 131 ? .0167 : .0333;
    want("many long frames", hold(60, 1, daisy_steady_fps(took, 218), 20, 2, &(daisy_pace){0}), 40);
    want("no frames", (int)daisy_steady_fps(took, 0), 0);
    // a program that did not take the new size gets the old one back, and no other
    daisy_set_lines(900, 1080);
    want("chosen", daisy_lines(), 900);
    daisy_keep_lines(720);
    want("back to the size of its picture", daisy_lines(), 720);
    daisy_set_lines(1080, 1080);
    daisy_keep_lines(540);
    want("kept", daisy_lines(), 720);
    // slow while it loads, then with room to spare: back at the top within half a minute
    daisy_pace load = {0};
    want("slow while loading", hold(60, 1, 33, 20, 2, &load), 30);
    want("loaded", hold(30, 1, 99, 5, 5, &load), 60);
    // looks as if there were room, but there is not: tried less and less often
    daisy_pace p = {0};
    int rate = 60, turns = 0;
    for (int i = 0; i < 720; i++) { int next = daisy_next_rate(rate, 1, rate == 60 ? 45 : rate, 12, &p); turns += next != rate; rate = next; }
    if (turns > 40) { fprintf(stderr, "%d changes of rate in an hour\n", turns); return 1; }
    // What a program is told of the screen: 60, unless the player asked for more.
    daisy_set_rate(0); want("Auto", daisy_refresh(), 60);
    daisy_set_rate(30); want("30", daisy_refresh(), 60);
    daisy_set_rate(120); want("120", daisy_refresh(), 120);
    daisy_set_rate(DAISY_UNCAPPED); want("uncapped, at least 60", daisy_refresh() >= 60, 1);
    daisy_set_rate(0); want("Auto again", daisy_refresh(), 60);
    return 0;
}
