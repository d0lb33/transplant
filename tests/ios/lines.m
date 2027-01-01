// Drives daisy_next_lines and daisy_next_rate (ios/PerfMonitor.m) with five-second windows; one failed expectation ends the test.
#include <pthread.h>
#include "PerfMonitor.h"
int daisy_lines_told(void);
int daisy_refresh(void);
#include <stdio.h>
#include <stdlib.h>
int pe2_resting(int which) { return -1; }
void pe2_spin_times(double *t) { t[0] = t[1] = t[2] = 0; }
static void want(const char *what, int got, int expected) { if (got != expected) { fprintf(stderr, "%s: %d, not %d\n", what, got, expected); exit(1); } }
static int run(int lines, int most, double busy, double fps, uint32_t mb, int windows, daisy_steps *s) { while (windows--) lines = daisy_next_lines(lines, most, busy, fps, mb, s); return lines; }
static int hold(int rate, int forty, double fps, double work, int windows, daisy_pace *s) { while (windows--) rate = daisy_next_rate(rate, forty, fps < rate ? fps : rate, work, s); return rate; }
// The thread that shows the pictures gets the class of the first thread, and its own back; one that the program moved keeps its own.
typedef struct { qos_class_t given; int below; qos_class_t on, off; } turn;
static void *shows(void *p) {
    turn *t = p; int low;
    pthread_set_qos_class_self_np(t->given, t->below);
    daisy_draw_first(1); daisy_frame_shown(); pthread_get_qos_class_np(pthread_self(), &t->on, &low);
    if (t->given == QOS_CLASS_USER_INITIATED && !t->below) { pthread_set_qos_class_self_np(t->given, 0); daisy_frame_shown(); pthread_get_qos_class_np(pthread_self(), &t->on, &low); }   // the program sets it again
    daisy_draw_first(0); daisy_frame_shown(); pthread_get_qos_class_np(pthread_self(), &t->off, &low);
    return NULL;
}
static turn shown(qos_class_t given, int below) { turn t = {given, below}; pthread_t h; pthread_create(&h, NULL, shows, &t); pthread_join(h, NULL); return t; }
// pictures a second that a screen of so many shows of a program that draws so many
static int seen(double fps, double screen) {
    double next = 0, last = -1; int n = 0;
    for (int i = 0; i < fps * 10; i++) {
        double now = i / fps + (i % 3) * .0004;                  // (frames are not even)
        if (!daisy_picture_due(now, 1 / screen, &next)) continue;
        if (last >= 0 && now - last < .45 / screen) return -1;      // two at once
        daisy_picture_shown(now, 1 / screen, &next); last = now; n++;
    }
    return (n + 5) / 10;
}
int main(void) {
    daisy_steps s = {0};
    want("steady", run(720, 1080, .7, 60, 2000, 50, &s), 720);
    want("too busy", run(720, 1080, .95, 40, 2000, 1, &s), 660);
    s = (daisy_steps){0};
    int lines = 720; for (int i = 0; i < 40; i++) lines = daisy_next_lines(lines, 1080, .95, 20. * 720 / lines, 2000, &s);          // each step helps
    want("busy for long stops at the smallest", lines, 480);
    s = (daisy_steps){0};
    want("steps that do not help", run(900, 1080, .95, 57, 2000, 3, &s), 720);
    want("the size from before them", run(720, 1080, .95, 57, 2000, 2, &s), 900);
    want("and it stays", run(900, 1080, .95, 57, 2000, 24, &s), 900);
    int moves = 0; for (int i = 0, l = 900; i < 720; i++) { int next = daisy_next_lines(l, 1080, .95, 57, 2000, &s); moves += next != l; l = next; }     // an hour
    if (moves > 20) { fprintf(stderr, "%d changes for nothing in an hour\n", moves); return 1; }
    s = (daisy_steps){0};
    want("no memory: down without a look back", run(720, 1080, .95, 20, 100, 40, &s), 480);
    s = (daisy_steps){0};
    want("no memory left", run(720, 1080, .3, 60, 100, 1, &s), 660);
    s = (daisy_steps){0};
    want("little memory left", run(720, 1080, .3, 60, 400, 50, &s), 720);
    want("calm, but not for long", run(720, 1080, .3, 60, 2000, 2, &s), 720);
    want("calm", run(720, 1080, .3, 60, 2000, 1, &s), 810);
    want("room for as many as it may have", run(720, 1080, .3, 60, 2000, 50, &(daisy_steps){0}), 1080);
    want("and no more on a phone", run(720, 900, .3, 60, 2000, 50, &(daisy_steps){0}), 900);
    want("the screen's own size is the most", run(720, 750, .3, 60, 2000, 50, &(daisy_steps){0}), 720);
    // a step up that is too much is taken back, and tried less and less often
    s = (daisy_steps){0};
    int changes = 0; lines = 720;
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
    // what the menu offers: the usual ones below the screen's own, and that one
    int o[DAISY_LINE_CHOICES], n = daisy_line_choices(2260, o);
    want("choices on a large screen", n, 8); want("the most of the usual ones", o[6], 2160); want("the screen's own", o[7], DAISY_LINES_SCREEN);
    want("choices on a phone", daisy_line_choices(1206, o), 6); want("no 1440 there", o[4], 1080);
    want("1080 is its own", daisy_line_choices(1080, o), 5);
    // more than 1080 only for who chose it
    daisy_set_lines(0, 2260); want("Auto", daisy_lines_most(), 1080); want("Auto, for old programs", daisy_lines_told(), 0);
    want("a program that was only told takes it at its start", daisy_lines_fixed(), 1);
    daisy_set_lines(1440, 2260); want("1440", daisy_lines_most(), 1440); want("told", daisy_lines_told(), 1440);
    daisy_set_lines(2160, 1206); want("not above the screen", daisy_lines_told(), 1206);
    daisy_set_lines(DAISY_LINES_SCREEN, 2260); want("the screen's own", daisy_lines_told(), 2260);
    want("one that asks as it draws follows", daisy_lines() == 2260 && !daisy_lines_fixed(), 1);
    // a program that did not take the new size gets the old one back, and no other
    daisy_set_lines(900, 1080);
    want("chosen", daisy_lines(), 900);
    daisy_keep_lines(720);
    want("back to the size of its picture", daisy_lines(), 720);
    daisy_set_lines(1080, 1080);
    daisy_keep_lines(540);
    want("kept", daisy_lines(), 720); want("until it starts again", daisy_lines_fixed(), 1);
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
    daisy_set_rate(40); want("40", daisy_refresh(), 60);
    daisy_set_rate(120); want("120", daisy_refresh(), 120);
    daisy_set_rate(DAISY_UNCAPPED); want("uncapped, at least 60", daisy_refresh() >= 60, 1);
    daisy_set_rate(0); want("Auto again", daisy_refresh(), 60);
    // Without a limit on a Mac: as many pictures as the screen shows, also where the program is only a little faster.
    want("100 on 120", seen(100, 120), 100); want("119 on 120", seen(119, 120), 119); want("121 on 120", seen(121, 120), 120);
    want("127 on 120", seen(127, 120), 120); want("150 on 120", seen(150, 120), 120); want("239 on 120", seen(239, 120), 120);
    want("560 on 120", seen(560, 120), 120); want("100 on 60", seen(100, 60), 60); want("64 on 60", seen(64, 60), 60);
    double next = 0; daisy_picture_shown(0, 1 / 120., &next); daisy_picture_shown(3, 1 / 120., &next);
    want("no rush after a long frame", next > 3, 1);
    turn t = shown(QOS_CLASS_USER_INITIATED, 0);
    want("drawing first", t.on, QOS_CLASS_USER_INTERACTIVE); want("as it was", t.off, QOS_CLASS_USER_INITIATED);
    t = shown(QOS_CLASS_USER_INITIATED, -5); want("below normal stays", t.on, QOS_CLASS_USER_INITIATED);
    t = shown(QOS_CLASS_DEFAULT, 0); want("low stays", t.on, QOS_CLASS_DEFAULT);
    t = shown(QOS_CLASS_USER_INTERACTIVE, 0); want("high stays", t.off, QOS_CLASS_USER_INTERACTIVE);
    return 0;
}
