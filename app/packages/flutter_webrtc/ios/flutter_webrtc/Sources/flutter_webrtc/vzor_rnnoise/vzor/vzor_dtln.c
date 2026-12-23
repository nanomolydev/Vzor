// Vzor: DTLN-aec (a small neural echo canceller, 1.8 M weights, github.com/breizhn/DTLN-aec, MIT)
// after the linear one. The phone's speaker distorts: above 2 kHz the linear canceller takes only
// 3-19 dB of the film out, and its rest was louder than a voice beside the phone. The network hears
// the film's own sound as well and tells the voice from what is left (23.12, the user's voice over a
// film: 15-17 dB clear of all else against 10). Works at 16 kHz, a step every 8 ms.
#include "vzor_dtln.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "../dtln/dtln_model.inc"
/* SpeexDSP's real FFT (smallft, built in vzor_echo.c). */
struct drft_lookup {
  int n;
  float* trigcache;
  int* splitcache;
};
void spx_drft_init(struct drft_lookup* l, int n);
void spx_drft_forward(struct drft_lookup* l, float* data);
void spx_drft_backward(struct drft_lookup* l, float* data);

#define DT_PI 3.14159265358979323846
#define N 512
#define HOP 128
#define BINS 257
#define U 128
#define TAPS_MAX 97
#define MAX_FRAME 960
#define FIFO 2048
#define DRY 4096

/* A matrix by its inputs: w[in][out], so that a step is a sum of rows and needs no reordering. */
typedef struct {
  int in, out;
  float* w;
} mat;
typedef struct {
  int bins, outs;
  float *g1, *b1, *g2, *b2, *l1, *l2, *d;
  mat W1, U1, W2, U2, D;
  float h[2][U], c[2][U];
} half;

static half p1, p2;
static mat enc, dec;
static struct drft_lookup fft;
static volatile int loaded = 0;
static int loading = 0;

static const unsigned char* at;
static float* vec(int n) {
  float* v = malloc(sizeof(float) * n);
  if (v) memcpy(v, at, sizeof(float) * n);
  at += sizeof(float) * n;
  return v;
}
static int matrix(mat* m, int out, int in) {
  float* s = vec(out);
  m->in = in;
  m->out = out;
  m->w = malloc(sizeof(float) * in * out);
  if (s && m->w)
    for (int o = 0; o < out; o++)
      for (int i = 0; i < in; i++) m->w[i * out + o] = s[o] * (float)((const signed char*)at)[o * in + i];
  at += in * out;
  int ok = s && m->w;
  free(s);
  return ok;
}
static int half_load(half* p, int bins, int outs) {
  int ok = 1;
  p->bins = bins;
  p->outs = outs;
  ok &= (p->g1 = vec(bins)) != 0;
  ok &= (p->b1 = vec(bins)) != 0;
  ok &= (p->g2 = vec(bins)) != 0;
  ok &= (p->b2 = vec(bins)) != 0;
  ok &= matrix(&p->W1, 4 * U, 2 * bins);
  ok &= matrix(&p->U1, 4 * U, U);
  ok &= (p->l1 = vec(4 * U)) != 0;
  ok &= matrix(&p->W2, 4 * U, U);
  ok &= matrix(&p->U2, 4 * U, U);
  ok &= (p->l2 = vec(4 * U)) != 0;
  ok &= matrix(&p->D, outs, U);
  ok &= (p->d = vec(outs)) != 0;
  return ok;
}

void vzor_dtln_load(void) {
  if (loading) return;
  loading = 1;
  unsigned char* b = malloc(DT_BYTES + 4);
  if (!b) return;
  signed char code[256];
  memset(code, -1, sizeof code);
  const char* abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  for (int i = 0; i < 64; i++) code[(unsigned char)abc[i]] = (signed char)i;
  size_t n = 0;
  unsigned acc = 0;
  int bits = 0;
  for (int k = 0; dt_text[k]; k++)
    for (const char* s = dt_text[k]; *s; s++) {
      int v = code[(unsigned char)*s];
      if (v < 0) continue;
      acc = (acc << 6 | (unsigned)v) & 0xffffff;
      bits += 6;
      if (bits >= 8 && n < DT_BYTES) {
        bits -= 8;
        b[n++] = (unsigned char)(acc >> bits);
      }
    }
  at = b;
  int ok = n == DT_BYTES;
  if (ok) {
    ok &= half_load(&p1, BINS, BINS);
    ok &= half_load(&p2, N, N);
    ok &= matrix(&enc, N, N);
    ok &= matrix(&dec, N, N);
    ok &= at == b + DT_BYTES;
    spx_drft_init(&fft, N);
  }
  free(b);
  loaded = ok;
}

int vzor_dtln_ready(int rate) { return loaded && (rate == 16000 || rate == 32000 || rate == 48000); }

/* y += m x, eight inputs at a time. */
static void mul(const mat* m, const float* x, float* y) {
  int n = m->out, i = 0;
  for (; i + 8 <= m->in; i += 8) {
    const float *a = m->w + i * n, *b = a + n, *c = b + n, *d = c + n, *e = d + n, *f = e + n, *g = f + n, *h = g + n;
    float x0 = x[i], x1 = x[i + 1], x2 = x[i + 2], x3 = x[i + 3], x4 = x[i + 4], x5 = x[i + 5], x6 = x[i + 6], x7 = x[i + 7];
    for (int k = 0; k < n; k++)
      y[k] += x0 * a[k] + x1 * b[k] + x2 * c[k] + x3 * d[k] + x4 * e[k] + x5 * f[k] + x6 * g[k] + x7 * h[k];
  }
  for (; i < m->in; i++)
    for (int k = 0; k < n; k++) y[k] += x[i] * m->w[i * n + k];
}
static float sig(float v) { return 1.0f / (1.0f + expf(-v)); }
static void norm(const float* x, const float* g, const float* b, float* y, int n) {
  float m = 0, v = 0;
  for (int i = 0; i < n; i++) m += x[i];
  m /= n;
  for (int i = 0; i < n; i++) v += (x[i] - m) * (x[i] - m);
  v = 1.0f / sqrtf(v / n + 1e-7f);
  for (int i = 0; i < n; i++) y[i] = (x[i] - m) * v * g[i] + b[i];
}
static void lstm(const mat* W, const mat* R, const float* bias, const float* x, float* h, float* c) {
  float a[4 * U];
  memcpy(a, bias, sizeof a);
  mul(W, x, a);
  mul(R, h, a);
  for (int i = 0; i < U; i++) {
    c[i] = sig(a[U + i]) * c[i] + sig(a[i]) * tanhf(a[2 * U + i]);
    if (fabsf(c[i]) < 1e-20f) c[i] = 0;
    h[i] = sig(a[3 * U + i]) * tanhf(c[i]);
  }
}
/* The share of the voice in each of [mic]'s bins. */
static void share_of(half* p, const float* mic, const float* film, float* mask) {
  float z[2 * N];
  norm(mic, p->g1, p->b1, z, p->bins);
  norm(film, p->g2, p->b2, z + p->bins, p->bins);
  lstm(&p->W1, &p->U1, p->l1, z, p->h[0], p->c[0]);
  lstm(&p->W2, &p->U2, p->l2, p->h[0], p->h[1], p->c[1]);
  memcpy(mask, p->d, sizeof(float) * p->outs);
  mul(&p->D, p->h[1], mask);
  for (int i = 0; i < p->outs; i++) mask[i] = sig(mask[i]);
}

static int rate_ = 0, f_ = 0, taps = 0, phase = 0, news = 0, fr = 0, fw = 0, di = 0;
static float h[TAPS_MAX], mic16[N], film16[N], echo16[N], ola[N], fifo[FIFO], dry[DRY];
static float down_m[TAPS_MAX + MAX_FRAME], down_f[TAPS_MAX + MAX_FRAME], down_e[TAPS_MAX + MAX_FRAME], up[TAPS_MAX + MAX_FRAME];
static float share = 0, level = 0;

float vzor_dtln_level(void) { return level; }
int vzor_dtln_delay(int rate) { return rate == 16000 ? N : (rate == 32000 ? 64 : 96) + N * (rate / 16000); }

/* The phone turns its speaker's bands up and down by itself as the sound goes (it presses the loud
 * ones), and the app turns the film down when someone talks: a gain that moves faster than the linear
 * canceller learns. Followed here in each block: how much of the film the canceller found is still in
 * what it left (or taken out too much), first over all bands, then band by band: 8 dB less film left
 * above 2 kHz (23.12). The more there is of a voice in a band, the less its gain is believed. */
#define FB 13
static const int fb[FB + 1] = {3, 13, 23, 33, 48, 64, 80, 96, 112, 128, 160, 192, 224, 256};
static float fb_num[FB], fb_den[FB], fb_pow[FB];
static float hann[N];

/* [y] becomes the spectrum of what to take out of [s]. */
static void follow(const float* s, float* y) {
  float ew[N], yw[N], n[FB], d[FB], p[FB], g[FB], gn = 0, gd = 0;
  for (int i = 0; i < N; i++) {
    ew[i] = s[i] * hann[i];
    yw[i] = y[i] * hann[i];
  }
  spx_drft_forward(&fft, ew);
  spx_drft_forward(&fft, yw);
  for (int b = 0; b < FB; b++) {
    n[b] = d[b] = p[b] = 1e-9f;
    for (int k = 2 * fb[b] - 1; k < 2 * fb[b + 1] - 1; k++) {
      n[b] += ew[k] * yw[k];
      d[b] += yw[k] * yw[k];
      p[b] += ew[k] * ew[k];
    }
    int w = fb[b + 1] - fb[b];
    gn += n[b] / p[b] * w;
    gd += d[b] / p[b] * w;
  }
  float all = gn / gd, var = 1 / (gd * 0.7f);
  all = all * all * all / (all * all + var + 1e-12f);
  all = all < -1 ? -1 : all > 3 ? 3 : all;
  for (int b = 0; b < FB; b++) {
    int w = fb[b + 1] - fb[b];
    fb_num[b] = fb_num[b] * 0.5f + n[b] - all * d[b];
    fb_den[b] = fb_den[b] * 0.5f + d[b];
    fb_pow[b] = fb_pow[b] * 0.5f + p[b] - 2 * all * n[b] + all * all * d[b];
    float v = fb_num[b] / fb_den[b];
    v = v * v * v / (v * v + fb_pow[b] / fb_den[b] / (w * 2.8f) + 1e-12f);
    g[b] = (v < -1 ? -1 : v > 2 ? 2 : v) + all;
  }
  /* The whole block's spectrum, the gain drawn smoothly from band to band. */
  spx_drft_forward(&fft, y);
  int b = 0;
  for (int k = 1; k < N / 2; k++) {
    while (b < FB - 1 && 2 * k > fb[b + 1] + fb[b + 2 > FB ? FB : b + 2]) b++;
    float c0 = 0.5f * (fb[b] + fb[b + 1]), v = g[b];
    if (b + 1 < FB && k > c0) v += (g[b + 1] - g[b]) * (k - c0) / (0.5f * (fb[b + 1] + fb[b + 2]) - c0);
    y[2 * k - 1] *= v;
    y[2 * k] *= v;
  }
  y[0] *= all;
  y[N - 1] *= g[FB - 1];
}

static void step(void) {
  float s[N], F[N], a[BINS], b[BINS], mask[N], e[N], r[N], y[N];
  memcpy(s, mic16, sizeof s);
  memcpy(F, film16, sizeof F);
  memcpy(y, echo16, sizeof y);
  follow(s, y);
  spx_drft_forward(&fft, s);
  for (int i = 0; i < N; i++) s[i] -= y[i];
  spx_drft_forward(&fft, F);
  /* smallft's order: r0, r1, i1, r2, i2, ..., r(n/2) */
  a[0] = logf(s[0] * s[0] + 1e-7f);
  b[0] = logf(F[0] * F[0] + 1e-7f);
  a[N / 2] = logf(s[N - 1] * s[N - 1] + 1e-7f);
  b[N / 2] = logf(F[N - 1] * F[N - 1] + 1e-7f);
  for (int k = 1; k < N / 2; k++) {
    a[k] = logf(s[2 * k - 1] * s[2 * k - 1] + s[2 * k] * s[2 * k] + 1e-7f);
    b[k] = logf(F[2 * k - 1] * F[2 * k - 1] + F[2 * k] * F[2 * k] + 1e-7f);
  }
  share_of(&p1, a, b, mask);
  s[0] *= mask[0] / N;
  s[N - 1] *= mask[N / 2] / N;
  for (int k = 1; k < N / 2; k++) {
    s[2 * k - 1] *= mask[k] / N;
    s[2 * k] *= mask[k] / N;
  }
  spx_drft_backward(&fft, s);
  memset(e, 0, sizeof e);
  memset(r, 0, sizeof r);
  mul(&enc, s, e);
  mul(&enc, film16, r);
  share_of(&p2, e, r, mask);
  for (int i = 0; i < N; i++) e[i] *= mask[i];
  memset(y, 0, sizeof y);
  mul(&dec, e, y);
  float q = 0;
  for (int i = 0; i < N; i++) ola[i] += y[i];
  for (int i = 0; i < HOP; i++) {
    q += ola[i] * ola[i];
    fifo[fw++ % FIFO] = ola[i];
  }
  level = 10 * log10f(q / HOP * 32768.f * 32768.f + 1);
  memmove(ola, ola + HOP, sizeof(float) * (N - HOP));
  memset(ola + N - HOP, 0, sizeof(float) * HOP);
}

static void reset(int rate) {
  rate_ = rate;
  f_ = rate / 16000;
  taps = f_ == 3 ? 97 : f_ == 2 ? 65 : 1;
  double fc = 7600.0 / rate, sum = 0;
  int mid = (taps - 1) / 2;
  h[0] = 1;
  if (f_ > 1) {
    for (int i = 0; i < taps; i++) {
      int k = i - mid;
      double s = k == 0 ? 2 * fc : sin(2 * DT_PI * fc * k) / (DT_PI * k);
      s *= 0.42 - 0.5 * cos(2 * DT_PI * i / (taps - 1)) + 0.08 * cos(4 * DT_PI * i / (taps - 1));
      h[i] = (float)s;
      sum += s;
    }
    for (int i = 0; i < taps; i++) h[i] = (float)(h[i] / sum);
  }
  memset(p1.h, 0, sizeof p1.h);
  memset(p1.c, 0, sizeof p1.c);
  memset(p2.h, 0, sizeof p2.h);
  memset(p2.c, 0, sizeof p2.c);
  memset(mic16, 0, sizeof mic16);
  memset(film16, 0, sizeof film16);
  memset(echo16, 0, sizeof echo16);
  memset(fb_num, 0, sizeof fb_num);
  memset(fb_den, 0, sizeof fb_den);
  memset(fb_pow, 0, sizeof fb_pow);
  for (int i = 0; i < N; i++) hann[i] = (float)(0.5 - 0.5 * cos(2 * DT_PI * i / N));
  memset(ola, 0, sizeof ola);
  memset(fifo, 0, sizeof fifo);
  memset(dry, 0, sizeof dry);
  memset(down_m, 0, sizeof down_m);
  memset(down_f, 0, sizeof down_f);
  memset(down_e, 0, sizeof down_e);
  memset(up, 0, sizeof up);
  phase = news = fr = di = 0;
  fw = HOP; /* never runs dry: one goes out for each that comes in */
  share = level = 0;
}

void vzor_dtln_process(const float* mic, const float* echo, const float* film, float* out, int frames, int rate, float want) {
  if (!vzor_dtln_ready(rate) || frames > MAX_FRAME) return;
  if (rate != rate_) reset(rate);
  int late = vzor_dtln_delay(rate), t = taps - 1;
  memmove(down_m, down_m + frames, sizeof(float) * t);
  memmove(down_f, down_f + frames, sizeof(float) * t);
  memmove(down_e, down_e + frames, sizeof(float) * t);
  memcpy(down_e + t, echo, sizeof(float) * frames);
  memmove(up, up + frames, sizeof(float) * t);
  memcpy(down_m + t, mic, sizeof(float) * frames);
  memcpy(down_f + t, film, sizeof(float) * frames);
  for (int i = 0; i < frames; i++) {
    float v = 0;
    if (phase == 0) {
      float a = 0, b = 0, c = 0;
      for (int k = 0; k < taps; k++) {
        a += h[k] * down_m[i + t - k];
        b += h[k] * down_f[i + t - k];
        c += h[k] * down_e[i + t - k];
      }
      memmove(mic16, mic16 + 1, sizeof(float) * (N - 1));
      memmove(film16, film16 + 1, sizeof(float) * (N - 1));
      mic16[N - 1] = a / 32768.f;
      film16[N - 1] = b / 32768.f;
      memmove(echo16, echo16 + 1, sizeof(float) * (N - 1));
      echo16[N - 1] = c / 32768.f;
      if (++news == HOP) {
        news = 0;
        step();
      }
      v = fifo[fr++ % FIFO] * 32768.f * f_;
    }
    phase = (phase + 1) % f_;
    up[t + i] = v;
  }
  if (fr >= FIFO) {
    fr -= FIFO;
    fw -= FIFO;
  }
  float to = 1.0f / (rate * 0.02f);
  for (int i = 0; i < frames; i++) {
    float lo = 0;
    for (int k = 0; k < taps; k++) lo += h[k] * up[i + t - k];
    dry[di] = mic[i];
    float d = dry[(di - late + DRY) % DRY];
    di = (di + 1) % DRY;
    if (share < want) share = share + to > want ? want : share + to;
    else if (share > want) share = share - to < want ? want : share - to;
    out[i] = lo * share + d * (1 - share);
  }
}
