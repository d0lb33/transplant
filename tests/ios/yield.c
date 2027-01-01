/* A thread that gives its turn away in a loop (runtime/yield.h). yield on | off | late */
#include "../../runtime/yield.h"
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static _Atomic int done;
static void *other(void *a) { usleep(200000); done = 1; return a; }
static double cpu(void) { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1e6; }
static double ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
int main(void) {
    int rested = 0, n; double t = ms();
    for (n = 0; ms() - t < .02; n++) rested += yield_turn();                    /* a short wait */
    printf("short: %s\n", rested ? "rested" : "no rest");
    usleep(1000);                                                               /* (on a busy Mac the wait above may not be over yet) */
    rested = 0; for (n = 0; n < 200; n++) { rested += yield_turn(); double w = ms(); while (ms() - w < .03); }     /* work between two turns */
    printf("work: %s\n", rested ? "rested" : "no rest");
    pthread_t p; pthread_create(&p, 0, other, 0); double c = cpu(); rested = 0; t = ms();
    while (!done) rested += yield_turn();
    c = cpu() - c; t = ms() - t; pthread_join(p, 0);
    printf("long: %s\n", rested ? "rested" : "no rest");
    fprintf(stderr, "%.1f of %.1f ms on the processor, %d rests\n", c, t, rested);
    printf("idle: %s\n", c < t / 2 ? "yes" : "no");
}
