// Vzor: GTCRN (a small neural network, 48 K parameters, github.com/Xiaobin-Rong/gtcrn, MIT) for the
// voice band, RNNoise for the rest. GTCRN keeps the voice cleaner than RNNoise (on real speech and
// noises: PESQ 2.21 against 1.85, SI-SDR 14.1 against 8.3 dB) but works at 16 kHz only, so the
// microphone is taken down to 16 kHz for it and back up, and above 8 kHz RNNoise's output is used.
// Both paths are delayed alike, so the two halves meet where they should: 34 ms at 48 kHz.
#include "vzor_gtcrn.h"

#include <math.h>
#include <string.h>

/* The generated network: one 16 ms frame of 257 bins, its caches in and out (gtcrn_step). */
#include "../gtcrn/gtcrn_model.inc"
/* SpeexDSP's real FFT (smallft, built in vzor_echo.c). */
struct drft_lookup {
  int n;
  float* trigcache;
  int* splitcache;
};
void spx_drft_init(struct drft_lookup* l, int n);
void spx_drft_forward(struct drft_lookup* l, float* data);
void spx_drft_backward(struct drft_lookup* l, float* data);

#define VZ_PI 3.14159265358979323846
#define NFFT 512
#define HOP 256
#define TAPS_MAX 97
#define MAX_FRAME 960
#define FIFO 4096
#define DELAY_MAX 2048

static int rate_ = 0, f_ = 0, taps = 0, dfir = 0, extra = 0;
static float h[TAPS_MAX];
static struct drft_lookup fft;
static int fft_ready = 0;
static float win[NFFT];
static float cc[16896], tc[96], ic[1056], cco[16896], tco[96], ico[1056];

/* The 16 kHz side: input window, overlap-add, finished samples. */
static float in16[NFFT];
static int in16_new = 0;
static float ola[NFFT];
static float fifo16[FIFO];
static int fifo_r = 0, fifo_w = 0;
/* Down: history of the full-rate input; phase of the decimation. Up: history of the stuffed signal. */
static float down_hist[TAPS_MAX + MAX_FRAME];
static int down_phase = 0;
static float up_hist[TAPS_MAX + MAX_FRAME];
/* RNNoise's output: history for the low-pass, delay line for the high band. */
static float rn_hist[TAPS_MAX + MAX_FRAME];
static float delay[DELAY_MAX], delay_lo[DELAY_MAX];
static float share = 1; /* of the network in the voice band, moving to what is asked */
static int delay_i = 0;

int vzor_gtcrn_supported(int rate) { return rate == 16000 || rate == 32000 || rate == 48000; }

/* Windowed-sinc low-pass at 7.6 kHz for [rate], [n] taps (odd), Blackman window, unity gain. */
static void design(int rate, int n) {
  double fc = 7600.0 / rate, sum = 0;
  int mid = (n - 1) / 2;
  for (int i = 0; i < n; i++) {
    int k = i - mid;
    double s = k == 0 ? 2 * fc : sin(2 * VZ_PI * fc * k) / (VZ_PI * k);
    double w = 0.42 - 0.5 * cos(2 * VZ_PI * i / (n - 1)) + 0.08 * cos(4 * VZ_PI * i / (n - 1));
    h[i] = (float)(s * w);
    sum += s * w;
  }
  for (int i = 0; i < n; i++) h[i] = (float)(h[i] / sum);
}

static void reset(int rate) {
  rate_ = rate;
  f_ = rate / 16000;
  taps = f_ == 3 ? 97 : f_ == 2 ? 65 : 1;
  dfir = (taps - 1) / 2;
  if (f_ > 1) design(rate, taps);
  /* GTCRN path: dfir (down) + 512 at 16 kHz + dfir (up). RNNoise path: 2 frames + dfir (high-pass). */
  extra = f_ > 1 ? dfir + NFFT * f_ - 2 * (rate / 100) : 0;
  if (!fft_ready) {
    spx_drft_init(&fft, NFFT);
    for (int i = 0; i < NFFT; i++) win[i] = (float)sqrt(0.5 - 0.5 * cos(2 * VZ_PI * i / NFFT));
    fft_ready = 1;
  }
  memset(cc, 0, sizeof cc);
  memset(tc, 0, sizeof tc);
  memset(ic, 0, sizeof ic);
  memset(in16, 0, sizeof in16);
  memset(ola, 0, sizeof ola);
  memset(fifo16, 0, sizeof fifo16);
  in16_new = 0;
  fifo_r = 0;
  /* 256 samples of silence first: with the first window's half before the start (another 256) the
   * 16 kHz side is a steady 512 samples late, and never runs dry. */
  fifo_w = HOP;
  memset(down_hist, 0, sizeof down_hist);
  memset(up_hist, 0, sizeof up_hist);
  memset(rn_hist, 0, sizeof rn_hist);
  memset(delay, 0, sizeof delay);
  memset(delay_lo, 0, sizeof delay_lo);
  down_phase = 0;
  delay_i = 0;
}

/* One hop of 256 new samples at 16 kHz through the network into the fifo. */
static void step16(void) {
  float buf[NFFT], mix[514], enh[514];
  for (int i = 0; i < NFFT; i++) buf[i] = in16[i] * win[i];
  spx_drft_forward(&fft, buf);
  /* smallft's order: r0, r1, i1, r2, i2, ..., r(n/2) */
  mix[0] = buf[0];
  mix[1] = 0;
  for (int k = 1; k < NFFT / 2; k++) {
    mix[2 * k] = buf[2 * k - 1];
    mix[2 * k + 1] = buf[2 * k];
  }
  mix[2 * (NFFT / 2)] = buf[NFFT - 1];
  mix[2 * (NFFT / 2) + 1] = 0;
  gtcrn_step(mix, cc, tc, ic, enh, cco, tco, ico);
  memcpy(cc, cco, sizeof cc);
  memcpy(tc, tco, sizeof tc);
  memcpy(ic, ico, sizeof ic);
  buf[0] = enh[0];
  for (int k = 1; k < NFFT / 2; k++) {
    buf[2 * k - 1] = enh[2 * k];
    buf[2 * k] = enh[2 * k + 1];
  }
  buf[NFFT - 1] = enh[2 * (NFFT / 2)];
  spx_drft_backward(&fft, buf);
  for (int i = 0; i < NFFT; i++) ola[i] += buf[i] / NFFT * win[i];
  for (int i = 0; i < HOP; i++) {
    fifo16[fifo_w % FIFO] = ola[i];
    fifo_w++;
  }
  memmove(ola, ola + HOP, sizeof(float) * (NFFT - HOP));
  memset(ola + NFFT - HOP, 0, sizeof(float) * HOP);
}

static void push16(float v) {
  memmove(in16, in16 + 1, sizeof(float) * (NFFT - 1));
  in16[NFFT - 1] = v;
  if (++in16_new == HOP) {
    in16_new = 0;
    step16();
  }
}

static float pop16(void) {
  if (fifo_r >= fifo_w) return 0; /* never: see reset() */
  float v = fifo16[fifo_r % FIFO];
  fifo_r++;
  return v;
}

static float high = 1, high_want = 1;
void vzor_gtcrn_high(float want) { high_want = want; }

void vzor_gtcrn_process(const float* in, const float* rn, float* out, int frames, int rate, float want) {
  if (!vzor_gtcrn_supported(rate) || frames > MAX_FRAME) return;
  if (rate != rate_) reset(rate);
  if (f_ == 1) {
    for (int i = 0; i < frames; i++) {
      push16(in[i] / 32768.f);
      out[i] = pop16() * 32768.f;
    }
    return;
  }
  /* Down: low-pass, every f-th sample to the network. */
  memmove(down_hist, down_hist + frames, sizeof(float) * (taps - 1));
  memcpy(down_hist + taps - 1, in, sizeof(float) * frames);
  memmove(rn_hist, rn_hist + frames, sizeof(float) * (taps - 1));
  memcpy(rn_hist + taps - 1, rn, sizeof(float) * frames);
  for (int i = 0; i < frames; i++) {
    if (down_phase == 0) {
      const float* x = down_hist + i; /* x[taps-1] is in[i] */
      float s = 0;
      for (int k = 0; k < taps; k++) s += h[k] * x[taps - 1 - k];
      push16(s / 32768.f);
    }
    down_phase = (down_phase + 1) % f_;
  }
  /* Up: every f-th sample is the network's, the rest zeros; the same low-pass, gain f. */
  memmove(up_hist, up_hist + frames, sizeof(float) * (taps - 1));
  for (int i = 0; i < frames; i++) up_hist[taps - 1 + i] = (i % f_ == 0) ? pop16() * 32768.f * f_ : 0.f;
  for (int i = 0; i < frames; i++) {
    const float* u = up_hist + i;
    const float* r = rn_hist + i;
    float lo = 0, rlo = 0;
    for (int k = 0; k < taps; k++) {
      lo += h[k] * u[taps - 1 - k];
      rlo += h[k] * r[taps - 1 - k];
    }
    /* RNNoise above the cut: its sample dfir ago minus its low-pass, delayed to meet the low band. */
    float hi = r[taps - 1 - dfir] - rlo;
    delay[delay_i] = hi;
    delay_lo[delay_i] = rlo;
    int j = delay_i - extra;
    if (j < 0) j += DELAY_MAX;
    delay_i = (delay_i + 1) % DELAY_MAX;
    /* To RNNoise in 10 ms (this path is 34 ms late, so a word's start is not lost), back in 100. */
    if (share > want) share = share - 1.0f / (rate * 0.01f) < want ? want : share - 1.0f / (rate * 0.01f);
    else if (share < want) share = share + 1.0f / (rate * 0.1f) > want ? want : share + 1.0f / (rate * 0.1f);
    high += (high_want - high) * (50.0f / rate); /* in some 40 ms */
    out[i] = lo * share + delay_lo[j] * (1 - share) + delay[j] * high;
  }
}
