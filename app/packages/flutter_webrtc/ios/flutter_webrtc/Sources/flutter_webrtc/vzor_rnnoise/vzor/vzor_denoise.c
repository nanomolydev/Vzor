#include "vzor_denoise.h"

#include <string.h>

#include "rnnoise.h"

#define RN_FRAME 480 /* RNNoise works on 10 ms at 48 kHz */
#define MAX_FRAME 960

static DenoiseState* st = 0;
static int st_rate = 0;
static volatile int enabled = 1;
static volatile int bypass = 0;
static volatile float voice = 0;
static float recent[10];
static int recent_i = 0;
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

  float p = rnnoise_process_frame(st, out, in);
  recent[recent_i] = p;
  recent_i = (recent_i + 1) % 10;
  float best = 0;
  for (int i = 0; i < 10; i++) {
    if (recent[i] > best) best = recent[i];
  }
  voice = best;

  if (!enabled) return;
  if (frames == RN_FRAME) {
    memcpy(x, out, sizeof(out));
  } else {
    resample(out, RN_FRAME, last_out, x, frames);
  }
  last_out = out[RN_FRAME - 1];
}
