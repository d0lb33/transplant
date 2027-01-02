#pragma once
// Frame, thread and device measurements for every program, whatever it draws with. A renderer calls
// daisy_next_drawable, daisy_gpu_ran and daisy_frame_shown; the settings sheet, the HUD and the log follow from those.
#include <stdint.h>
#ifdef __OBJC__
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
id<CAMetalDrawable> daisy_next_drawable(CAMetalLayer *layer);   // [layer nextDrawable], measured. nil: this picture is not shown
void daisy_show(id<MTLCommandBuffer> work, id<CAMetalDrawable> drawable);   // presentDrawable, at the frame rate below
#endif

// What a renderer knows about the frame it is about to show: seconds of the presenting thread, then counts. Optional.
typedef struct {
    double shaders, pipelines, uploads, screen, draws, files, idle, clock, running;
    uint32_t calls, passes, upload_count, upload_kb, textures, new_pipelines;
} daisy_frame_parts;
void daisy_frame_detail(const daisy_frame_parts *parts);
void daisy_frame_shown(void);                                    // once per frame, on the thread that presents; waits until the next one is due
void daisy_gpu_ran(double start, double end);                    // a finished command buffer's GPU times

enum { DAISY_GRAPH = 120 };
typedef struct {
    double fps, frame, low, thread, cores, ghz, gpu;             // ms per frame, except fps, low (1% low, fps), cores and GHz
    uint32_t memory, available, width, height;                   // MB; available is 0 where the system does not say
    int thermal, count;
    const char *limit;                                           // what holds the frame rate now
    float times[DAISY_GRAPH];                                    // the latest frames, oldest first, ms
} daisy_perf_stats;
// The lines a program draws, on the short side of the screen, for renderers whose window can change size while it runs.
// 0 chooses by how busy the graphics chip is. DaisyResolutionChanged is posted on the main queue when the answer changes.
enum { DAISY_LINES = 720, DAISY_LINES_MOST = 1080, DAISY_LINES_SCREEN = -1 };   // the first automatic choice, the most without a choice, and the choice of the screen's own
int daisy_lines(void);
int daisy_lines_most(void);                                      // the ones chosen, or the most that could be
void daisy_set_lines(int lines, int most);                       // most: the screen's own, never exceeded
void daisy_keep_lines(int lines);                                // the program cannot follow a new size: these (0: what they are now) until it ends
int daisy_lines_used(void);                                      // whether the program was told them (runtime/modes.h) or its renderer asks for them
int daisy_lines_fixed(void);                                     // the program takes a new size only when it starts
enum { DAISY_LINE_CHOICES = 8 };
int daisy_line_choices(int screen, int *o);                      // what the menu offers on a screen of so many lines; 0: Auto
typedef struct { int calm, hold, wait; int from, vain, rest, again; double before; } daisy_steps;
int daisy_next_lines(int lines, int most, double busy, double fps, uint32_t free_mb, daisy_steps *s);
// The most frames a second a program gets to draw. 0 chooses the highest of 30, 40 and 60 that the device holds: an even
// rate looks smoother than a higher one that keeps changing, and leaves the device cooler. Above 60 only when the player
// chose it, because an older program may run too fast there. The program is then told the screen's own rate (runtime/refresh.h).
enum { DAISY_UNCAPPED = 1000 };                                  // as fast as it can. An iPhone or iPad still waits for its screen, a Mac does not
double daisy_step(void);                                         // seconds a frame at the rate that holds now, a sixtieth at least
void daisy_set_rate(int rate);                                   // main thread
typedef struct { int calm, hold, wait, low, since, rose; } daisy_pace;
int daisy_next_rate(int rate, int forty, double fps, double work, daisy_pace *s);   // work: ms a frame of whatever is busiest; forty: the screen can show 40
void daisy_draw_first(int on);                                   // the thread that shows the pictures gets the class of the first thread, if the program left its priority as it was
// Which pictures of a program that is faster than its screen are shown. next: when the screen has time for the next one. A
// picture may be half of that time early, and is made up for by the one after it: counted from the last one shown, a program
// a little faster than the screen had every second picture left out.
int daisy_picture_due(double now, double period, const double *next);
void daisy_picture_shown(double now, double period, double *next);
double daisy_steady_fps(const double *took, uint32_t n);          // seconds a frame, shortest first; the rate without the slowest tenth
uint64_t daisy_frames(void);
void daisy_perf_read(daisy_perf_stats *stats);
void daisy_metal_hud(int on);                                    // Apple's own HUD on every layer the program draws to, at any time
extern NSString *const DaisyMetalHUDKey;                         // the setting, read as the app is loaded
int daisy_metal_hud_waits(void);                                 // it could not be loaded while the program runs, and shows when it starts again
