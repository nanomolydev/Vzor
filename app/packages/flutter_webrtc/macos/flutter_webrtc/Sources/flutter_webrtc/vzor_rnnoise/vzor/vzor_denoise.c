#include "vzor_denoise.h"

#include <math.h>
#include <string.h>

#include "rnnoise.h"

#define RN_FRAME 480 /* RNNoise works on 10 ms at 48 kHz */
#define MAX_FRAME 960

static DenoiseState* st = 0;
static int st_rate = 0;
static volatile int enabled = 1;
static volatile int bypass = 0;
static volatile float voice = 0;
/* Held voice: the longest run of 10 ms frames that RNNoise calls voice (p > 0.5) and whose loudness
 * stays within HOLD_DB of the run's loudest frame, over the last WINDOW frames. A vowel holds for
 * 100 ms and more; a knock on the mic, however loud and however RNNoise rates it, dies away in a
 * few frames. Tested on the server with this RNNoise: speech scores 96% of the time, knocks of
 * every kind (short, ringing, fast) 0%. */
#define WINDOW 50
#define HOLD_DB 9.0f
#define FULL_RUN 24 /* frames of held voice that give 1.0 */
static int runs[WINDOW];
static int runs_i = 0;
static int run = 0;
static float run_peak = 0;
static float last_in = 0, last_out = 0; /* continuity for the resampler between frames */

void vzor_denoise_set_enabled(int on) { enabled = on ? 1 : 0; }
void vzor_denoise_set_bypass(int on) {
  bypass = on ? 1 : 0;
  if (bypass) voice = -1;
}
int vzor_denoise_enabled(void) { return enabled; }
float vzor_denoise_voice(void) { return voice; }

/* Linear resampling of one frame; [prev] is the sample before x[0] so frames join smoothly. */
static void resample(const float* x, int n, float prev, float* y, int m) {
  for (int j = 0; j < m; j++) {
    /* Position of output sample j in input samples, aligned to the frame end. */
    float pos = (float)(j + 1) * n / m - 1;
    int i = pos < 0 ? -1 : (int)pos;
    float frac = pos - i;
    float a = i < 0 ? prev : x[i];
    float b = i + 1 < n ? x[i + 1] : x[n - 1];
    y[j] = a + (b - a) * frac;
  }
}

void vzor_denoise_process(float* x, int frames, int rate) {
  if (bypass) return;
  if (!x || frames <= 0 || frames > MAX_FRAME || rate / 100 != frames) return;
  if (!st || st_rate != rate) {
    if (st) rnnoise_destroy(st);
    st = rnnoise_create(0);
    st_rate = rate;
    last_in = last_out = 0;
  }
  if (!st) return;

  float in[RN_FRAME], out[RN_FRAME];
  if (frames == RN_FRAME) {
    memcpy(in, x, sizeof(in));
  } else {
    resample(x, frames, last_in, in, RN_FRAME);
  }
  last_in = x[frames - 1];

  float e = 0;
  for (int i = 0; i < RN_FRAME; i++) e += in[i] * in[i];
  float db = 10.0f * log10f(e / RN_FRAME + 1.0f);
  float p = rnnoise_process_frame(st, out, in);
  if (p > 0.5f && db > 40.0f) {
    if (run > 0 && db >= run_peak - HOLD_DB) {
      run++;
      if (db > run_peak) run_peak = db;
    } else {
      run = 1;
      run_peak = db;
    }
  } else {
    run = 0;
  }
  runs[runs_i] = run;
  runs_i = (runs_i + 1) % WINDOW;
  int longest = 0;
  for (int i = 0; i < WINDOW; i++) {
    if (runs[i] > longest) longest = runs[i];
  }
  voice = longest >= FULL_RUN ? 1.0f : (float)longest / FULL_RUN;

  if (!enabled) return;
  if (frames == RN_FRAME) {
    memcpy(x, out, sizeof(out));
  } else {
    resample(out, RN_FRAME, last_out, x, frames);
  }
  last_out = out[RN_FRAME - 1];
}
