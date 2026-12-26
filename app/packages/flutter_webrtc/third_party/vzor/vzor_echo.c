// Vzor: the film taken out of the microphone (see vzor_echo.h).
//
// SpeexDSP's echo canceller in one file: float maths and its small FFT, so nothing clashes with
// RNNoise's kiss_fft in the same library.
#define FLOATING_POINT
#define USE_SMALLFT
#define EXPORT
#include "../speex/smallft.inc"
#include "../speex/fftwrap.inc"
#include "../speex/mdf.inc"
#include "../speex/filterbank.inc"
#include "../speex/preprocess.inc"

#include "vzor_echo.h"
#include "vzor_dtln.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
typedef CRITICAL_SECTION vz_lock;
static void lock_init(vz_lock* l) { InitializeCriticalSection(l); }
static void lock(vz_lock* l) { EnterCriticalSection(l); }
static int try_lock(vz_lock* l) { return TryEnterCriticalSection(l) ? 1 : 0; }
static void unlock(vz_lock* l) { LeaveCriticalSection(l); }
static double now_s(void) {
  LARGE_INTEGER f, c;
  QueryPerformanceFrequency(&f);
  QueryPerformanceCounter(&c);
  return (double)c.QuadPart / (double)f.QuadPart;
}
static int seek(FILE* f, long long at) { return _fseeki64(f, at, SEEK_SET); }
static long long file_size(FILE* f) { return _fseeki64(f, 0, SEEK_END) == 0 ? _ftelli64(f) : -1; }
/* The path comes as UTF-8 (a user folder named in Cyrillic too). */
static FILE* open_read(const char* path) {
  wchar_t w[1024];
  if (!MultiByteToWideChar(CP_UTF8, 0, path, -1, w, 1024)) return NULL;
  return _wfopen(w, L"rb");
}
#else
#include <pthread.h>
#include <time.h>
typedef pthread_mutex_t vz_lock;
static void lock_init(vz_lock* l) { pthread_mutex_init(l, NULL); }
static void lock(vz_lock* l) { pthread_mutex_lock(l); }
static int try_lock(vz_lock* l) { return pthread_mutex_trylock(l) == 0; }
static void unlock(vz_lock* l) { pthread_mutex_unlock(l); }
static double now_s(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}
static int seek(FILE* f, long long at) { return fseeko(f, (off_t)at, SEEK_SET); }
static long long file_size(FILE* f) { return fseeko(f, 0, SEEK_END) == 0 ? (long long)ftello(f) : -1; }
static FILE* open_read(const char* path) { return fopen(path, "rb"); }
#endif

#ifdef VZOR_ECHO_TEST
/* Tests run faster than real time: their clock instead of the system's. */
double vzor_echo_test_now = 0;
#define now_s() vzor_echo_test_now
#endif

/* The reference is taken this much later in the film than what plays now: the microphone hears a
 * moment after it was played (output and capture latency, a Bluetooth speaker), and the canceller
 * only models a reference that comes first. With TAIL it covers the clock being off by -0.15..+0.6 s. */
#define LEAD 0.15
/* The canceller's span. The reference is moved to just before the echo (see the delay estimate
 * below), so it models only the room's tail: 0.8 s with the delay inside it took a minute to learn
 * on Android and again after each pause (the sound's way through the phone changes then, 20.12).
 * A shorter tail follows the lost samples sooner (23.12: 0.25 took out 1-3 dB more than 0.4). */
#define TAIL 0.25
/* A clock not heard from for this long: the film counts as stopped (no reference). */
#define STALE 2.0
#define MAX_FRAME 960

static vz_lock mu;
static int mu_ready = 0;
static FILE* file = NULL;
static int file_rate = 48000;
static double map_start = 0;
static double clock_moment = 0, clock_at = 0, clock_speed = 1;
static int clock_playing = 0;
static float clock_gain = 1;

/* The film's volume as it was set, with when: the speaker plays a change some time later (the
 * sound already on its way), so the reference takes the volume of that moment. Taken at once, each
 * duck under a voice (5x quieter, every few seconds while someone talks) put the reference half a
 * second off the echo and the canceller lost its hold (20.12, Android). */
#define GAIN_N 32
static double gain_t[GAIN_N];
static float gain_v[GAIN_N];
static int gain_n = 0;

/* From the volume set to the microphone hearing it. It was taken for as long as the film's delay, but that is
 * mostly the player's clock being off: with 760 ms of it the reference had each change 0.35 s late, the
 * film turned up again stood 13 dB over what was expected, was taken for a voice and turned down again,
 * round and round every 3 s (measured on a phone's calls, 23.12). */
#define GAIN_LATE 0.25
static volatile double risen_at = -1000; /* when the film was last turned up */

static float gain_at(double t) {
  for (int k = 0; k < GAIN_N && k < gain_n; k++) {
    int i = (gain_n - 1 - k) % GAIN_N;
    if (gain_t[i] <= t || k == GAIN_N - 1 || k == gain_n - 1) return gain_v[i];
  }
  return clock_gain;
}
static int reset = 0;

static SpeexEchoState* mdf = NULL;
/* What the canceller leaves of the film, pressed down further from its own estimate of it (SpeexDSP's
 * residual echo suppression; its noise removal, gain and speech detection off: RNNoise does those).
 * The canceller alone took 12-16 dB on Android (20.12) and a loud film still came through. */
static SpeexPreprocessState* pp = NULL;
static int mdf_rate = 0, mdf_frames = 0;
static float last_ref = 0;
static double e_in = 0, e_out = 0;
static float taken = 0;

static void ensure_lock(void) {
  if (!mu_ready) {
    lock_init(&mu);
    mu_ready = 1;
  }
}

/* What was learnt of the film's way from this device's speaker to its microphone, kept in a file beside
 * the film's sound: every start of the app learnt it anew, the film heard for 15 s and more, though it
 * is 80-94% the same from call to call (23.12). Read once, at the first film; written every 15 s or so
 * while the film is removed well (vzor_film_stats). */
#define ROOM_MAGIC 0x335a5652
#define BANDS 3
#define ROOM_MAX (1 << 17)
typedef struct {
  int magic, rate, frames, len, shift;
  float couple[BANDS];
} room_head;
static char room_path[1024];
static int room_tried = 0, room_known = 0;
static room_head room_in, room_out;
static float *room_in_w = NULL, *room_out_w = NULL;
static volatile int room_ask = 0; /* 1: the capture thread puts a copy into room_out, 2: it is there */

static void room_load(const char* film) {
  if (room_tried) return;
  const char *a = strrchr(film, '/'), *b = strrchr(film, '\\');
  const char* cut = a > b ? a : b;
  if (!cut || cut - film > 990) return;
  room_tried = 1;
  memcpy(room_path, film, cut - film + 1);
  strcpy(room_path + (cut - film) + 1, "vzor-room-2.bin");
  FILE* f = fopen(room_path, "rb");
  if (!f) return;
  room_head h;
  if (fread(&h, sizeof(h), 1, f) == 1 && h.magic == ROOM_MAGIC && h.len > 0 && h.len <= ROOM_MAX && h.shift >= 0 &&
      h.shift < 200 && (room_in_w = malloc(sizeof(float) * h.len)) != NULL) {
    if (fread(room_in_w, sizeof(float), h.len, f) == (size_t)h.len) {
      int ok = 1;
      for (int i = 0; i < BANDS; i++) ok &= h.couple[i] > -46 && h.couple[i] < 46;
      for (int i = 0; i < h.len; i++) ok &= room_in_w[i] > -1e4f && room_in_w[i] < 1e4f;
      if (ok) {
        room_in = h;
        room_known = 1;
      }
    }
  }
  fclose(f);
}

static void room_save(void) {
  if (room_ask == 2) {
    char tmp[1040];
    strcpy(tmp, room_path);
    strcat(tmp, ".new");
    FILE* f = fopen(tmp, "wb");
    if (f) {
      int ok = fwrite(&room_out, sizeof(room_out), 1, f) == 1 && fwrite(room_out_w, sizeof(float), room_out.len, f) == (size_t)room_out.len;
      ok = fclose(f) == 0 && ok;
#ifdef _WIN32
      if (ok) remove(room_path);
#endif
      if (!ok || rename(tmp, room_path) != 0) remove(tmp);
    }
    room_ask = 0;
  }
  if (room_ask == 0 && room_path[0]) room_ask = 1;
}

#define SY_FFT 32768
static struct drft_lookup sy_fft; /* for the search of the film's shift, see sy_frame */
static volatile int sy_fft_on = 0;

void vzor_film_open(const char* path, int rate) {
  ensure_lock();
  if (path) room_load(path);
  /* Its tables take longer than a frame of the microphone may. */
  if (path) vzor_dtln_load();
  if (path && !sy_fft_on) {
    spx_drft_init(&sy_fft, SY_FFT);
    sy_fft_on = 1;
  }
  lock(&mu);
  if (file) fclose(file);
  file = path ? open_read(path) : NULL;
  file_rate = rate > 0 ? rate : 48000;
  map_start = 0;
  clock_playing = 0;
  reset = 1;
  unlock(&mu);
}

void vzor_film_map(double start) {
  ensure_lock();
  lock(&mu);
  map_start = start;
  unlock(&mu);
}

void vzor_film_clock(double moment, double speed, int playing, float gain) {
  ensure_lock();
  lock(&mu);
  clock_moment = moment;
  clock_speed = speed > 0 ? speed : 1;
  clock_playing = playing;
  clock_gain = gain < 0 ? 0 : gain;
  clock_at = now_s();
  if (gain_n == 0 || gain_v[(gain_n - 1) % GAIN_N] != clock_gain) {
    if (gain_n > 0 && clock_gain > gain_v[(gain_n - 1) % GAIN_N]) risen_at = clock_at;
    gain_t[gain_n % GAIN_N] = clock_at;
    gain_v[gain_n % GAIN_N] = clock_gain;
    gain_n++;
  }
  unlock(&mu);
}

float vzor_film_taken(void) { return taken; }

/* The film plays, but its sound to compare with is not here (yet): nothing tells it from a voice. At most
 * BLIND_MAX frames in a row, and only where the microphone is known to hear the film. */
#define BLIND_MAX 1200
static volatile int blind = 0;
static int blind_n = 0;
int vzor_film_blind(void) { return blind; }
int vzor_film_risen(void) { return now_s() - risen_at < 0.8; }

int vzor_film_paused(void) { return file != NULL && !(clock_playing && now_s() - clock_at < STALE); }

/* The film's own loudness in the microphone, to tell a voice from the film the canceller has not
 * taken out yet: after a pause, a stall or a jump it learns the room anew for some seconds, and the
 * film's voices went out as this person's and even paused the film (23.12). [couple] is how much
 * louder the microphone hears the film than the file has it, near its loudest moments (a voice moves it
 * by 1 dB a second at most); [left] what the canceller leaves of it. Capture thread only. */
#define COUPLE_VOICE 0.01f /* dB a frame: this far over it is most likely a voice */
#define COUPLE_UP 0.04f
#define COUPLE_DOWN 0.015f
/* How much of the film the canceller leaves is read between the words: the quiet fifth (LEFT_PCT) of
 * the last LEFT_WIN frames, and LEFT_OVER dB on top. An average took a long talk for film that is not
 * removed: the more this person said, the less went out, and speech never lasted over 1.8 s, so the
 * film was not paused (23.12). When the film starts again all of it counts as left. */
#define LEFT_WIN 250
#define LEFT_PCT 20
#define LEFT_OVER 3
#define LEFT_MIN -30
/* In bands: a phone's speaker gives 3-10 dB less of the lows and 17-24 dB more of the highs than the
 * film has, so in one number a quiet ringing sound of the film was louder than the film could be and
 * went out as a voice (23.12, three recordings). */
static const float band_hz[BANDS] = {250, 600, 1200};
/* All below 1.5 kHz: the speaker distorts the film's loud hisses, 3-19 dB of them is taken out at
 * 2-8 kHz and 20-40 dB below in the same moment, and each went out as a voice (the same ones in two
 * runs of a film, 23.12). A person's words are there below as well. Steep (6th order): a hiss is 40 dB
 * louder than what is left under it. */
#define LOW_HZ 1500
#define LOWS 3
static const float low_q[LOWS] = {0.5176f, 0.7071f, 1.9319f};
static float couple[BANDS] = {-14, -8, 0}, ref_peak[BANDS], mic_b[BANDS];
static float left = 0, mic_db = 0, out_db = 0, full_db = 0;
#define HISS_FROM 2
typedef struct {
  float x1[BANDS], x2[BANDS], y1[BANDS], y2[BANDS], l1[LOWS], l2[LOWS];
} band_state;
static band_state bs_mic, bs_ref, bs_out;
static float band_c[BANDS][3]; /* b0, a1, a2 of a band-pass (Q 1, 0 dB at its middle) */
static float low_c[LOWS][5];   /* b0, b1, b2, a1, a2 of the low-pass's three steps */
static int band_rate = 0;

static void band_energy(band_state* s, const float* in, int n, float* e) {
  float x[MAX_FRAME];
  memcpy(x, in, sizeof(float) * n);
  for (int k = 0; k < LOWS; k++) {
    const float* c = low_c[k];
    float d1 = s->l1[k], d2 = s->l2[k];
    for (int i = 0; i < n; i++) {
      float v = x[i], y = c[0] * v + d1;
      d1 = c[1] * v - c[3] * y + d2;
      d2 = c[2] * v - c[4] * y;
      x[i] = y;
    }
    s->l1[k] = fabsf(d1) < 1e-15f ? 0 : d1;
    s->l2[k] = fabsf(d2) < 1e-15f ? 0 : d2;
  }
  for (int b = 0; b < BANDS; b++) {
    float b0 = band_c[b][0], a1 = band_c[b][1], a2 = band_c[b][2];
    float x1 = s->x1[b], x2 = s->x2[b], y1 = s->y1[b], y2 = s->y2[b], sum = 0;
    for (int i = 0; i < n; i++) {
      float y = b0 * (x[i] - x2) - a1 * y1 - a2 * y2;
      x2 = x1;
      x1 = x[i];
      y2 = y1;
      y1 = y;
      sum += y * y;
    }
    s->x1[b] = x1;
    s->x2[b] = x2;
    s->y1[b] = fabsf(y1) < 1e-15f ? 0 : y1;
    s->y2[b] = fabsf(y2) < 1e-15f ? 0 : y2;
    e[b] = sum / n;
  }
}

/* How loud the film can be in the microphone now, in the bands it is told by. */
static float film_db(void) {
  float e = 1;
  for (int b = 0; b < BANDS; b++) e += powf(10, 0.1f * (ref_peak[b] + couple[b]));
  return 10 * log10f(e);
}
static int film_hold = 0;
/* The film starts after standing still, a jump or anew: what is left of it is not known. A quiet scene
 * is not that: after each one all of the film counted as left, and this person was silent for the next
 * seconds (23.12, a known voice put into a phone's microphone). */
static int left_anew = 1;
static unsigned char left_was[LEFT_WIN]; /* 0..39: -39..0 dB */
static int left_i = 0;
static volatile float margin = 100;

static volatile int net_on = 0;
float vzor_film_margin(void) { return margin; }
/* How loud the voice is that the neural canceller found under the film, dB; below 0: it isn't at work. */
float vzor_film_voice(void) { return net_on ? vzor_dtln_level() : -1; }
float vzor_film_left(void) { return left; }

/* The last frame's reference, for the test recording (silence where there was none). */
static float ref_was[MAX_FRAME];
const float* vzor_film_ref(void) { return ref_was; }

static void margin_update(const float* mic, const float* film, const float* res, double eref, int frames, int rate, int playing) {
  if (band_rate != rate) {
    band_rate = rate;
    for (int b = 0; b < BANDS; b++) {
      double w = 2 * M_PI * band_hz[b] / rate, al = sin(w) / 2, a0 = 1 + al;
      band_c[b][0] = (float)(al / a0);
      band_c[b][1] = (float)(-2 * cos(w) / a0);
      band_c[b][2] = (float)((1 - al) / a0);
    }
    for (int k = 0; k < LOWS; k++) {
      double w = 2 * M_PI * LOW_HZ / rate, al = sin(w) / (2 * low_q[k]), a0 = 1 + al;
      low_c[k][0] = low_c[k][2] = (float)((1 - cos(w)) / 2 / a0);
      low_c[k][1] = (float)((1 - cos(w)) / a0);
      low_c[k][3] = (float)(-2 * cos(w) / a0);
      low_c[k][4] = (float)((1 - al) / a0);
    }
    memset(&bs_mic, 0, sizeof(bs_mic));
    memset(&bs_ref, 0, sizeof(bs_ref));
    memset(&bs_out, 0, sizeof(bs_out));
  }
  float em[BANDS], er[BANDS], eo[BANDS], sm = 0, so = 0;
  band_energy(&bs_mic, mic, frames, em);
  band_energy(&bs_ref, film, frames, er);
  band_energy(&bs_out, res, frames, eo);
  for (int b = 0; b < BANDS; b++) sm += em[b], so += eo[b];
  float r = (float)(10 * log10(eref / frames + 1));
  float m = 10 * log10f(sm + 1), o = 10 * log10f(so + 1);
  mic_db += (m - mic_db) * 0.3f;
  out_db += (o - out_db) * 0.3f;
  float all = 0;
  for (int i = 0; i < frames; i++) all += res[i] * res[i];
  full_db += (10 * log10f(all / frames + 1) - full_db) * 0.3f;
  /* The loudest of the last half second or so: the echo comes later than the reference. */
  for (int b = 0; b < BANDS; b++) {
    float v = 10 * log10f(er[b] + 1);
    ref_peak[b] = v > ref_peak[b] ? v : ref_peak[b] - 0.15f;
    mic_b[b] += (10 * log10f(em[b] + 1) - mic_b[b]) * 0.3f;
  }
  if (playing && r > 40 && left_anew) {
    left_anew = 0;
    memset(left_was, 39, sizeof(left_was));
    left = 0;
  }
  if (playing && r > 40) film_hold = 60;
  else if (film_hold > 0) film_hold--;
  if (film_hold == 0) {
    margin = 100;
    return;
  }
  if (playing && r > 40) {
    for (int b = 0; b < BANDS; b++) {
      if (ref_peak[b] < 25) continue;
      float c = mic_b[b] - ref_peak[b];
      couple[b] += c > couple[b] + 10 ? COUPLE_VOICE : c > couple[b] ? COUPLE_UP : -COUPLE_DOWN;
      if (couple[b] < -45) couple[b] = -45;
      if (couple[b] > 45) couple[b] = 45;
    }
    /* Only frames that are the film's alone tell what is left of it. */
    if (mic_db < film_db() + 6 && mic_db > 30) {
      float l = out_db - mic_db;
      left_was[left_i] = l < -39 ? 0 : l >= 0 ? 39 : (unsigned char)(l + 39);
      left_i = (left_i + 1) % LEFT_WIN;
      int hist[40] = {0}, k = 0;
      for (int i = 0; i < LEFT_WIN; i++) hist[left_was[i]]++;
      for (int sum = hist[0]; sum <= LEFT_WIN * LEFT_PCT / 100 && k < 39; sum += hist[++k]) {}
      left = k - 39 + LEFT_OVER;
      if (left > 0) left = 0;
      if (left < LEFT_MIN) left = LEFT_MIN;
    }
  }
  margin = out_db - (film_db() + left);
  /* Nearly all of it a hiss: the film's, distorted by the speaker; a person's words have their weight
   * below (23.12: 17-45 dB there under a hiss of 60-77, and a little more than expected opened the
   * way for all of it). */
  float hiss = full_db - out_db - HISS_FROM;
  if (hiss > 0) margin -= hiss;
}

/* Since the last vzor_film_stats: capture frames seen, frames with a file, their mean square. */
static long long st_calls = 0, st_used = 0;
static double st_ref = 0, st_mic = 0;
static int st_rate = 0, st_frames = 0;
static double rpos_seen = 0;

/* The reference's own place in the file (samples), moved on evenly frame by frame: the app's clock
 * comes every 200 ms with tens of ms of jitter, and a reference that jumped with it was never the
 * same path twice (nothing taken out with 30 ms of jitter). The clock, averaged over seconds, only
 * moves it when it is off by more than SNAP: a jump in the film, a new file, or two sound cards'
 * clocks drifting apart (at 50 ppm once in half an hour). Even a slow slew to follow the clock
 * took half the effect away (the canceller follows a path that changes, not a reference that does). */
static double rpos = 0;
static int rvalid = 0;

/* How late the microphone hears the film after the reference, from the two loudness lines (10 ms
 * frames) compared every 250 ms over the last 3 s: the reference is then read that much earlier,
 * MARGIN frames before the echo. Only the capture thread touches these. */
#define ENV_N 512
#define EST_WIN 300
#define LAG_MIN (-20)
#define LAG_MAX 100
#define MARGIN 4
static float env_mic[ENV_N], env_ref[ENV_N];
static int env_at = 0, env_count = 0, env_tick = 0, env_loud = 0;
static int lag_seen = -10000;
static int shift_frames = 0; /* frames the reference is read earlier than LEAD says */
static int was_playing = 0;
static int paused_frames = 0;
static int st_lag = 0; /* for the stats: the shift in force, ms */
static long long st_clip = 0; /* microphone samples at full scale */
static float st_conf = 0;

static void env_clear(void) {
  env_count = 0;
  env_loud = 0;
  env_tick = 0;
  lag_seen = -10000;
}

/* The lag of the microphone's loudness changes behind the reference's (frames), or -10000 when it
 * isn't clear. */
static int env_lag(float* conf) {
  int newest = (env_at - 1 + ENV_N) % ENV_N;
  int end = newest + LAG_MIN; /* the microphone's window ends this early: refs up to newest */
  double best = -1, second = -1;
  int bl = 0;
  double cs[LAG_MAX - LAG_MIN + 1];
  for (int L = LAG_MIN; L <= LAG_MAX; L++) {
    double mr = 0, mm = 0, rr = 0;
    for (int k = 0; k < EST_WIN; k++) {
      int i = (end - k + 2 * ENV_N) % ENV_N, i1 = (i - 1 + ENV_N) % ENV_N;
      int j = (end - k - L + 2 * ENV_N) % ENV_N, j1 = (j - 1 + ENV_N) % ENV_N;
      double dm = env_mic[i] - env_mic[i1], dr = env_ref[j] - env_ref[j1];
      mr += dm * dr;
      mm += dm * dm;
      rr += dr * dr;
    }
    double c = mm > 0 && rr > 0 ? mr / sqrt(mm * rr) : 0;
    cs[L - LAG_MIN] = c;
    if (c > best) {
      best = c;
      bl = L;
    }
  }
  for (int L = LAG_MIN; L <= LAG_MAX; L++)
    if (abs(L - bl) > 3 && cs[L - LAG_MIN] > second) second = cs[L - LAG_MIN];
  *conf = (float)best;
  if (best < 0.35 || best - second < 0.06) return -10000;
  return bl;
}
static double rerr = 0; /* smoothed difference to the clock, seconds */
#define SNAP 0.1

/* [n] samples of the film from file sample [from] on, [step] file samples per output sample, at
 * [gain], into [out] (zeros where there is none). */
static void reference(double from, double step, float gain, float* out, int n) {
  memset(out, 0, sizeof(float) * n);
  if (!file || gain <= 0) return;
  int need = (int)ceil(n * step) + 2;
  if (need > 4 * MAX_FRAME) return;
  long long at = (long long)floor(from);
  double frac0 = from - (double)at;
  short raw[4 * MAX_FRAME];
  memset(raw, 0, sizeof(raw));
  int skip = 0;
  if (at < 0) {
    skip = (int)(-at < need ? -at : need);
    at = 0;
  }
  if (skip < need && seek(file, at * 2) == 0) {
    size_t got = fread(raw + skip, 2, need - skip, file);
    (void)got; /* short at the end of what is written so far: the rest stays silent */
    clearerr(file);
  }
  for (int j = 0; j < n; j++) {
    double p = frac0 + j * step;
    int i = (int)p;
    double f = p - i;
    out[j] = (float)((raw[i] * (1 - f) + raw[i + 1] * f) * gain);
  }
}


/* Speaker reference: the other person's voice from the WebRTC renderer, taken out of the
 * microphone the same way the film is. A ring buffer holds the last SP_RING_MS ms of rendered
 * audio; vzor_speaker_cancel reads its newest frame and feeds it to a second SpeexDSP MDF instance.
 * The renderer hands audio over before the speaker plays it, so the echo always comes later, and
 * TAIL (0.8 s) covers the roundtrip whatever the phone: MDF only models an echo that comes after
 * its reference, so a fixed delay longer than a fast phone's roundtrip would cancel nothing.
 * With no new speaker audio for SP_STALE frames the old ring isn't used. */
#define SP_RING_MS 1500
#define SP_TAIL 0.4
#define SP_DELAY_MS 0
#define SP_STALE 30
#define SP_RING_CAP (48000 * SP_RING_MS / 1000)

static vz_lock sp_mu;
static int sp_mu_ready = 0;
static short sp_ring[SP_RING_CAP];
static int sp_ring_rate = 0;
static int sp_ring_cap = 0;
static int sp_write = 0;
static long long sp_written = 0;
static int sp_fresh = 0;   /* new stream: the canceller starts over (set by feed, used by cancel) */
static int sp_idle = 0;    /* capture frames since the last feed */
static SpeexEchoState* mdf_sp = NULL; /* only touched by vzor_speaker_cancel (the capture thread) */
static int mdf_sp_rate = 0, mdf_sp_frames = 0;

void vzor_speaker_feed(const float* pcm, int frames, int rate) {
    if (frames <= 0 || frames > MAX_FRAME || rate <= 0) return;
    if (!sp_mu_ready) { lock_init(&sp_mu); sp_mu_ready = 1; }
    lock(&sp_mu);
    int cap = rate < 48000 ? rate * SP_RING_MS / 1000 : SP_RING_CAP;
    if (rate != sp_ring_rate) {
        sp_ring_rate = rate;
        sp_ring_cap = cap;
        sp_write = 0;
        sp_written = 0;
        sp_fresh = 1;
    }
    for (int i = 0; i < frames; i++) {
        float a = pcm[i];
        sp_ring[sp_write] = (short)(a > 32767 ? 32767 : a < -32768 ? -32768 : a);
        sp_write = (sp_write + 1) % sp_ring_cap;
    }
    sp_written += frames;
    sp_idle = 0;
    unlock(&sp_mu);
}

void vzor_speaker_cancel(float* x, int frames, int rate) {
    if (!sp_mu_ready || frames <= 0 || frames > MAX_FRAME) return;
    if (!try_lock(&sp_mu)) return;
    if (sp_ring_rate != rate || sp_ring_cap <= 0 || sp_written < 2 * frames || ++sp_idle > SP_STALE) {
        unlock(&sp_mu);
        return;
    }
    int fresh = sp_fresh;
    sp_fresh = 0;
    int delay = SP_DELAY_MS * rate / 1000;
    int start = (sp_write - delay - frames + sp_ring_cap * 4) % sp_ring_cap;
    short ref[MAX_FRAME];
    for (int i = 0; i < frames; i++)
        ref[i] = sp_ring[(start + i) % sp_ring_cap];
    unlock(&sp_mu);

    if (!mdf_sp || fresh || mdf_sp_rate != rate || mdf_sp_frames != frames) {
        if (mdf_sp) speex_echo_state_destroy(mdf_sp);
        mdf_sp = speex_echo_state_init(frames, (int)(rate * SP_TAIL));
        speex_echo_ctl(mdf_sp, SPEEX_ECHO_SET_SAMPLING_RATE, &rate);
        mdf_sp_rate = rate;
        mdf_sp_frames = frames;
    }
    short in[MAX_FRAME], out[MAX_FRAME];
    for (int i = 0; i < frames; i++) {
        float a = x[i];
        in[i] = (short)(a > 32767 ? 32767 : a < -32768 ? -32768 : a);
    }
    speex_echo_cancellation(mdf_sp, in, ref, out);
    for (int i = 0; i < frames; i++)
        x[i] = out[i];
}

/* Lost microphone samples. Some phones lose pieces of the microphone's sound while the film plays (23.12,
 * TECNO: 2..7 ms about once a second, 47808 samples a second instead of 48000). After each the film
 * in the microphone comes that much earlier than the canceller learnt, and it took out 0.3 dB instead
 * of 12-20. The lost length is found by comparing the microphone with the echo the canceller
 * expects (the same but for the shift), and as many samples are put into the canceller's
 * input and left out of its output: what it has learnt and the film's own past both stay true. */
#ifndef TRK_MIN
#define TRK_MIN 0.40f  /* a match this good at least */
#endif
#define TRK_DEC 4      /* compared at a quarter of the rate */
#define TRK_N 8192     /* full-rate samples kept, a power of two */
#define TRK_MS 9       /* the longest loss looked for */
#define TRK_WIN 5760   /* full-rate samples compared: 120 ms at 48 kHz */
static float trk_mic[TRK_N], trk_echo[TRK_N];
static unsigned trk_at = 0;
static int trk_tick = 0, trk_last = 0, trk_found = 0;
static long long st_lost = 0; /* samples put back since the last stats */

static void trk_clear(void) {
  memset(trk_mic, 0, sizeof(trk_mic));
  memset(trk_echo, 0, sizeof(trk_echo));
  trk_tick = trk_last = trk_found = 0;
}

static float trk_corr(const float* a, const float* b, int n, int lag) {
  /* a: the microphone, b: the echo; lag > 0: the microphone is ahead (it lost that much). */
  double ab = 0, aa = 1, bb = 1;
  for (int i = 0; i < n; i++) {
    float u = a[i], v = b[i + lag];
    ab += u * v;
    aa += u * u;
    bb += v * v;
  }
  return (float)(ab / sqrt(aa * bb));
}

/* The canceller as it was while it removed the film well. A loud voice over the film (or the film turned
 * down under it) can lead the canceller astray: it added the film instead of taking it out, SpeexDSP
 * then wiped it, and it learnt anew for some 4 s, the film heard whole at the end of a phrase (23.12),
 * while what it knew before fitted again two seconds later. So the copy runs along: when it takes out
 * more than the canceller does, the canceller goes on from it. Lost samples are looked for with it too.
 * The copy in use is at least half a second older than the newest, so that a slip that has just
 * begun is not in it. */
#ifndef KEEP_AT
#define KEEP_AT 0.16f /* what is left, to keep a copy: -8 dB */
#endif
static float *keep_good = NULL, *keep_next = NULL;
#ifndef KEEP_BETTER
#define KEEP_BETTER 1.26 /* 1 dB */
#endif
static int st_back = 0; /* times gone back to the copy, for the stats */
static int keep_len = 0, keep_have = 0, keep_age = 0;
static double keep_in = 0, keep_out = 0;

static void keep_drop(void) {
  keep_have = keep_age = 0;
  keep_in = keep_out = 0;
}

/* After a canceller frame: its energies; moves the copies on. */
static void keep_frame(double ein, double eout) {
  int len = mdf->window_size * mdf->M;
  if (keep_len != len) {
    free(keep_good);
    free(keep_next);
    keep_good = malloc(sizeof(float) * len);
    keep_next = malloc(sizeof(float) * len);
    keep_len = keep_good && keep_next ? len : 0;
    keep_drop();
    if (!keep_len) return;
  }
  keep_in = keep_in * 0.95 + ein * 0.05;
  keep_out = keep_out * 0.95 + eout * 0.05;
  if (++keep_age < 50 || keep_in < 1e5 || keep_out > keep_in * KEEP_AT) return;
  if (keep_have > 0) {
    float* t = keep_good;
    keep_good = keep_next;
    keep_next = t;
  }
  memcpy(keep_next, mdf->foreground, sizeof(float) * len);
  if (keep_have < 2) keep_have++;
  keep_age = 0;
}

/* The canceller just made: with what the last call learnt. */
static void room_use(int rate);
static void keep_restore(void) {
  if (keep_have < 2) return;
  memcpy(mdf->foreground, keep_good, sizeof(float) * keep_len);
  memcpy(mdf->W, keep_good, sizeof(float) * keep_len);
  mdf->Davg1 = mdf->Davg2 = 0;
  mdf->Dvar1 = mdf->Dvar2 = 0;
  mdf->screwed_up = 0;
}

/* The film comes back from a pause (a jump, a new file) that many ms later or earlier than before: the
 * player's sound starts with a delay of its own each time (+27, +30, +36, +72 ms in one call, 23.12).
 * What was learnt holds but for that shift (0.94 alike with it, 0 without), yet the canceller learnt
 * anew for 5 s, the film whole in the microphone or the voice shut off with it. So while the kept copy
 * matches nothing, its film is looked for in the microphone up to SY_SPAN either way, the reference is
 * moved by that much and the canceller goes on from the copy.
 * Looked for by the phases alone (a whitened correlation of the last half second at 16 kHz): right in 98-100%
 * of tries on four recordings, where loudness and waveform together took 4-6 s and longer; till then
 * nothing of the film was taken out (23.12: 12 s after its start). A step a frame. */
#define SY_RATE 16000
#define SY_N 65536 /* full-rate samples kept, a power of two */
/* Half a second: the player moves the film's sound in the middle too, and all of it went out for 1-2.5 s
 * till it was found (23.12). With 0.3 s a wrong place was taken once and the film never went. */
#define SY_WIN 8000
#define SY_AGAIN 5
#define SY_MS 900 /* a film started or gone on after a pause came 400 ms later than before (23.12) */
#define SY_SURE 1.6f /* the peak against the next one: taken at once; from SY_MIN on when found twice */
#define SY_MIN 1.2f
static float sy_mic[SY_N], sy_echo[SY_N];
static float sy_a[SY_FFT], sy_b[SY_FFT];
static unsigned sy_at = 0;
static int sy_have = 0, sy_part = 0, sy_wait = 0, sy_last = 1 << 30;
/* Found in the microphone itself: surer than the app's clock, which settles for seconds after a start. */
#define SNAP_SYNCED 0.3
static int synced = 0;
static double sync_off = 0; /* what was found, in the film file's samples, on top of the app's clock */
static int sy_move = 0;     /* found, to be applied to the reference: samples at the microphone's rate */
static int st_sync = 0, st_sync_ms = 0;

static void sy_clear(void) { sy_have = sy_part = 0; sy_last = 1 << 30; }

/* The newest SY_WIN samples of a ring, at SY_RATE. */
static void sy_take(const float* from_ring, float* out, int dec) {
  int n = SY_WIN;
  unsigned from = sy_at - (unsigned)(n * dec);
  for (int i = 0; i < n; i++) {
    float u = 0;
    for (int j = 0; j < dec; j++) u += from_ring[(from + i * dec + j) & (SY_N - 1)];
    out[i] = u;
  }
  memset(out + n, 0, sizeof(float) * (SY_FFT - n));
}

static void sy_frame(const float* mic, const float* echo_y, int n, int rate, int bad) {
  for (int i = 0; i < n; i++) {
    unsigned k = sy_at++ & (SY_N - 1);
    sy_mic[k] = mic[i];
    sy_echo[k] = echo_y[i];
  }
  if (sy_have < SY_N) sy_have += n;
  if (sy_wait > 0) sy_wait--;
  int dec = rate / SY_RATE;
  if (!sy_fft_on || dec < 1 || dec * SY_RATE != rate) return;
  if (sy_part == 0) {
    if (!bad || sy_wait > 0 || sy_have < SY_WIN * dec || SY_WIN * dec > SY_N) return;
    sy_take(sy_mic, sy_a, dec);
    sy_take(sy_echo, sy_b, dec);
    sy_part = 1;
    return;
  }
  if (sy_part == 1 || sy_part == 2) {
    spx_drft_forward(&sy_fft, sy_part == 1 ? sy_a : sy_b);
    sy_part++;
    return;
  }
  if (sy_part == 3) {
    /* mic x conj(echo), each frequency by its phase only, 400-5000 Hz; packed r0, r1, i1, r2, i2... */
    sy_a[0] = sy_a[SY_FFT - 1] = 0;
    for (int k = 1; k < SY_FFT / 2; k++) {
      float *p = sy_a + 2 * k - 1, *q = sy_b + 2 * k - 1;
      float re = p[0] * q[0] + p[1] * q[1], im = p[1] * q[0] - p[0] * q[1];
      float hz = (float)k * SY_RATE / SY_FFT, g = 0;
      if (hz > 400 && hz < 5000) g = 1.0f / (sqrtf(re * re + im * im) + 1e-3f);
      p[0] = re * g;
      p[1] = im * g;
    }
    spx_drft_backward(&sy_fft, sy_a);
    sy_part = 4;
    return;
  }
  sy_part = 0;
  sy_wait = SY_AGAIN;
  int span = SY_RATE * SY_MS / 1000, close = SY_RATE / 200; /* not "near": a macro in windows.h */
  float best = 0, next = 0;
  int at = 0;
  for (int L = -span; L <= span; L++) {
    float c = fabsf(sy_a[L & (SY_FFT - 1)]);
    if (c > best) best = c, at = L;
  }
  for (int L = -span; L <= span; L++) {
    float c = fabsf(sy_a[L & (SY_FFT - 1)]);
    if (abs(L - at) > close && c > next) next = c;
  }
  if (best < SY_MIN * next || abs(at) * 1000 < 3 * SY_RATE) { /* under 3 ms: lost samples, see trk */
    sy_last = 1 << 30;
    return;
  }
  int twice = abs(at - sy_last) <= 2;
  sy_last = at;
  if (best < SY_SURE * next && !twice) return;
  /* To the sample: the top of the peak lies between the points of 16 kHz. */
  float l = fabsf(sy_a[(at - 1) & (SY_FFT - 1)]), h = fabsf(sy_a[(at + 1) & (SY_FFT - 1)]), d = l - 2 * best + h;
  sy_move = at * dec + (int)lrintf(d < 0 ? dec * 0.5f * (l - h) / d : 0);
  sy_clear();
  sy_wait = 20;
}

/* The canceller's past of the reference, as if it had been read from the new place all along. */
static float sy_past[(64 + 2) * MAX_FRAME];
static void sy_refill(int frames) {
  int M = mdf->M, N = mdf->window_size;
  float mem = 0;
  static float x[2 * MAX_FRAME];
  memset(x, 0, sizeof(x));
  /* The oldest frame first; X[1] is the last one done, X[0] is made by the canceller itself. */
  for (int j = M + 1; j >= 1; j--) {
    const float* p = sy_past + (M + 1 - j) * frames;
    memmove(x, x + frames, sizeof(float) * frames);
    for (int i = 0; i < frames; i++) {
      x[frames + i] = p[i] - mdf->preemph * mem;
      mem = p[i];
    }
    if (j <= M) spx_fft(mdf->fft_table, x, mdf->X + (j - 1) * N);
  }
  memcpy(mdf->x, x, sizeof(float) * N);
  mdf->memX[0] = mem;
}

/* One canceller frame's microphone and expected echo (the kept copy's, or before there is one the
 * canceller's own); sets trk_found to the samples lost. */
static void trk_frame(const short* mic, const short* echo_out, int n, int rate) {
  static float kept_y[2 * MAX_FRAME], kept_Y[2 * MAX_FRAME];
  int kept = keep_have == 2 && mdf->window_size <= 2 * MAX_FRAME;
  if (kept) {
    spectral_mul_accum(mdf->X, keep_good, kept_Y, mdf->window_size, mdf->M);
    spx_ifft(mdf->fft_table, kept_Y, kept_y);
    static float now_y[2 * MAX_FRAME], now_Y[2 * MAX_FRAME];
    static double e_good = 0, e_now = 0;
    double a = 0, b = 0;
    spectral_mul_accum(mdf->X, mdf->foreground, now_Y, mdf->window_size, mdf->M);
    spx_ifft(mdf->fft_table, now_Y, now_y);
    for (int i = 0; i < n; i++) {
      double u = mdf->input[i] - kept_y[i + n], v = mdf->input[i] - now_y[i + n];
      a += u * u;
      b += v * v;
    }
    e_good = e_good * 0.9 + a * 0.1;
    e_now = e_now * 0.9 + b * 0.1;
    if (e_now > e_good * KEEP_BETTER) {
      keep_restore();
      e_now = e_good;
      st_back++;
    }
    double in_e = 0, y_e = 0;
    static double e_mic = 0, e_y = 0;
    for (int i = 0; i < n; i++) {
      in_e += (double)mdf->input[i] * mdf->input[i];
      y_e += (double)kept_y[i + n] * kept_y[i + n];
    }
    e_mic = e_mic * 0.9 + in_e * 0.1;
    e_y = e_y * 0.9 + y_e * 0.1;
    sy_frame(mdf->input, kept_y + n, n, rate, e_y > n * 100.0 && e_good > e_mic * 0.6);
  }
  static float pm = 0, pe = 0;
  for (int i = 0; i < n; i++) {
    float m = mic[i], e = (float)mic[i] - echo_out[i];
    unsigned k = trk_at++ & (TRK_N - 1);
    if (kept) { /* both as the canceller has them, the low end down already */
      trk_mic[k] = mdf->input[i];
      trk_echo[k] = kept_y[i + n];
      pm = m;
      pe = e;
      continue;
    }
    /* Differences: the low end alone would make every shift look alike. */
    trk_mic[k] = m - pm;
    trk_echo[k] = e - pe;
    pm = m;
    pe = e;
  }
  if (++trk_tick % 3) return;
  int span = rate * TRK_MS / 1000 / TRK_DEC, w = TRK_WIN / TRK_DEC;
  if ((w + span + 2) * TRK_DEC > TRK_N) return;
  static float a[TRK_N / TRK_DEC], b[TRK_N / TRK_DEC];
  int total = w + span + 1;
  unsigned from = trk_at - (unsigned)(total * TRK_DEC);
  for (int i = 0; i < total; i++) {
    float u = 0, v = 0;
    for (int j = 0; j < TRK_DEC; j++) {
      unsigned k = (from + i * TRK_DEC + j) & (TRK_N - 1);
      u += trk_mic[k];
      v += trk_echo[k];
    }
    a[i] = u;
    b[i] = v;
  }
  /* The microphone's window ends [span] before now, so the echo's later samples are there. */
  float here = trk_corr(a, b, w, 0), best = here;
  int lag = 0;
  for (int L = 2; L <= span; L++) {
    float c = trk_corr(a, b, w, L);
    if (c > best) {
      best = c;
      lag = L;
    }
  }
  if (lag < 2 || best < TRK_MIN || best < here * 1.3f + 0.05f) {
    trk_last = 0;
    return;
  }
  if (abs(lag - trk_last) > 1) { /* the same twice in a row */
    trk_last = lag;
    return;
  }
  trk_last = 0;
  /* To the sample. */
  float fb = -1;
  int fine = lag * TRK_DEC;
  unsigned f0 = trk_at - (unsigned)((w + span) * TRK_DEC);
  for (int L = (lag - 1) * TRK_DEC; L <= (lag + 1) * TRK_DEC; L++) {
    double c = 0;
    for (int i = 0; i < w * TRK_DEC; i++) c += trk_mic[(f0 + i) & (TRK_N - 1)] * trk_echo[(f0 + i + L) & (TRK_N - 1)];
    if (c > fb || L == (lag - 1) * TRK_DEC) {
      fb = (float)c;
      fine = L;
    }
  }
  trk_found = fine;
  keep_restore();
}

static void film_frame(float* x, int frames, int rate);
static void film_net(float* x, int frames, int rate);

/* The canceller's frames, with the lost samples put back: [q_in] waits for a whole frame, [q_out]
 * gives back exactly as many samples as came (one frame later). */
#define Q_CAP 8192
static float q_in[Q_CAP], q_out[Q_CAP];
static int q_in_n = 0, q_out_n = 0, q_frames = 0;
static long long q_seen = 0;            /* samples put into q_in */
static long long q_done = 0;            /* samples the canceller gave back */
static long long q_skip_at = 0;
static int q_skip = 0;                  /* of them, from q_skip_at on, to leave out */

void vzor_film_cancel(float* x, int frames, int rate) {
  if (!mu_ready || !file || frames <= 0 || frames > MAX_FRAME) {
    q_frames = 0;
    net_on = 0;
    film_frame(x, frames, rate);
    return;
  }
  if (q_frames != frames) {
    q_frames = frames;
    q_in_n = 0;
    q_out_n = frames;
    memset(q_out, 0, sizeof(float) * frames);
    q_seen = q_done = 0;
    q_skip = 0;
    trk_clear();
  }
  if (trk_found > 0 && q_skip == 0) {
    int d = trk_found;
    float from = q_in_n > 0 ? q_in[q_in_n - 1] : x[0];
    for (int i = 0; i < d; i++) q_in[q_in_n++] = from + (x[0] - from) * (i + 1) / (d + 1);
    q_skip_at = q_seen;
    q_skip = d;
    q_seen += d;
    st_lost += d;
    trk_clear();
  }
  memcpy(q_in + q_in_n, x, sizeof(float) * frames);
  q_in_n += frames;
  q_seen += frames;
  while (q_in_n >= frames) {
    float y[MAX_FRAME];
    memcpy(y, q_in, sizeof(float) * frames);
    q_in_n -= frames;
    memmove(q_in, q_in + frames, sizeof(float) * q_in_n);
    film_net(y, frames, rate);
    for (int i = 0; i < frames; i++, q_done++) {
      if (q_skip > 0 && q_done >= q_skip_at) {
        q_skip--;
        continue;
      }
      q_out[q_out_n++] = y[i];
    }
  }
  memcpy(x, q_out, sizeof(float) * frames);
  q_out_n -= frames;
  memmove(q_out, q_out + frames, sizeof(float) * q_out_n);
}

/* The neural canceller after this one (vzor_dtln.c): what it gets, and whether its voice goes out. */
static float net_in[MAX_FRAME];
static float net_echo[MAX_FRAME]; /* the film as the canceller found it there */
static float net_want = 0;
/* The film's sound for it, this much ahead: it tells best with the film 30-60 ms before its echo. */
#define NET_AHEAD 0.06
static float net_ref[MAX_FRAME];

static void film_net(float* x, int frames, int rate) {
  if (!vzor_dtln_ready(rate)) {
    net_on = 0;
    film_frame(x, frames, rate);
    return;
  }
  memcpy(net_in, x, sizeof(float) * frames);
  net_want = 0;
  memset(net_ref, 0, sizeof(net_ref));
  memset(net_echo, 0, sizeof(net_echo));
  film_frame(x, frames, rate);
  /* Always through it while there is a film, so that the voice doesn't jump in time as it stops. */
  vzor_dtln_process(net_in, net_echo, net_ref, x, frames, rate, net_want);
  net_on = net_want > 0;
}

static void film_frame(float* x, int frames, int rate) {
  st_calls++;
  memset(ref_was, 0, sizeof(ref_was));
  st_rate = rate;
  st_frames = frames;
  if (!mu_ready || frames <= 0 || frames > MAX_FRAME) return;
  if (!try_lock(&mu)) return;
  int is_blind = clock_playing && now_s() - clock_at < STALE && couple[2] > -20 && (mdf || room_known);
  if (is_blind && file) {
    long long size = file_size(file);
    is_blind = rvalid && size >= 0 && rpos > size / 2;
  }
  blind_n = is_blind ? blind_n + 1 : 0;
  blind = is_blind && blind_n < BLIND_MAX;
  if (!file) {
    unlock(&mu);
    margin = 100;
    return;
  }
  double now = now_s();
  int playing = clock_playing && now - clock_at < STALE;
  double t = clock_moment + (playing ? (now - clock_at) * clock_speed : 0) + LEAD - (double)shift_frames * frames / rate;
  double target = (t - map_start) * file_rate + sync_off;
  double step = (double)file_rate / rate * clock_speed;
  int fresh = reset;
  reset = 0;
  float ref[MAX_FRAME];
  int moved = 0;
  if (playing) {
    double off = (target - rpos) / file_rate;
    rerr = rerr * 0.995 + off * 0.005; /* about 2 s of frames */
    if (!rvalid || fresh || fabs(off) > 1.0 || fabs(rerr) > (synced ? SNAP_SYNCED : SNAP)) {
      synced = 0;
      rpos = target;
      rerr = 0;
      rvalid = 1;
    }
    if (sy_move && mdf && mdf->frame_size == frames && mdf->M < 64) {
      double by = (double)sy_move * file_rate / rate;
      rpos -= by;
      sync_off -= by;
      float g = gain_at(now - GAIN_LATE);
      for (int j = mdf->M + 1; j >= 1; j--) reference(rpos - step * frames * j, step, g, sy_past + (mdf->M + 1 - j) * frames, frames);
      moved = 1;
      synced = 1;
      rerr = 0;
      st_sync++;
      st_sync_ms = sy_move * 1000 / rate;
    }
    sy_move = 0;
    reference(rpos, step, gain_at(now - GAIN_LATE), ref, frames);
    reference(rpos + NET_AHEAD * file_rate, step, gain_at(now - GAIN_LATE), net_ref, frames);
    rpos += step * frames;
    rpos_seen = rpos;
  } else {
    memset(ref, 0, sizeof(ref));
  }
  if (fresh) rvalid = 0;
  if (fresh) left_anew = 1;
  if (fresh || !playing) synced = 0;
  unlock(&mu);
  memcpy(ref_was, ref, sizeof(float) * frames);

  /* The film stopped longer than the canceller reaches back: the microphone passes untouched (it
   * went through the canceller anyway, and the voice sounded worse with the film paused, 20.12). */
  paused_frames = playing ? 0 : paused_frames + 1;
  if (paused_frames > (int)((TAIL + 0.1) * rate / frames)) {
    if (!playing) env_clear();
    was_playing = 0;
    /* The canceller starts on the next piece of film with what it learnt before it, if that still
     * holds: until it shows, all of the film counts as left. */
    left = 0;
    left_anew = 1;
    margin = 100;
    film_hold = 0;
    return;
  }

  /* A new file (the next piece of the same film, or another film) keeps what was learnt of the room. */
  if (!mdf || mdf_rate != rate || mdf_frames != frames) {
    if (pp) speex_preprocess_state_destroy(pp);
    pp = NULL;
    if (mdf) speex_echo_state_destroy(mdf);
    keep_drop();
    mdf = speex_echo_state_init(frames, (int)(rate * TAIL));
    room_use(rate);
    speex_echo_ctl(mdf, SPEEX_ECHO_SET_SAMPLING_RATE, &rate);
    pp = speex_preprocess_state_init(frames, rate);
    if (pp) {
      /* Its "denoise" stays on (its gains are applied only then) with the noise left as it is (0 dB):
       * only the echo is pressed down. */
      int off = 0, suppress = -45, active = -12;
      speex_preprocess_ctl(pp, SPEEX_PREPROCESS_SET_NOISE_SUPPRESS, &off);
      speex_preprocess_ctl(pp, SPEEX_PREPROCESS_SET_AGC, &off);
      speex_preprocess_ctl(pp, SPEEX_PREPROCESS_SET_DEREVERB, &off);
      speex_preprocess_ctl(pp, SPEEX_PREPROCESS_SET_ECHO_STATE, mdf);
      speex_preprocess_ctl(pp, SPEEX_PREPROCESS_SET_ECHO_SUPPRESS, &suppress);
      speex_preprocess_ctl(pp, SPEEX_PREPROCESS_SET_ECHO_SUPPRESS_ACTIVE, &active);
    }
    mdf_rate = rate;
    mdf_frames = frames;
    e_in = e_out = 0;
  }
  float mic_was[MAX_FRAME];
  memcpy(mic_was, x, sizeof(float) * frames);
  short in[MAX_FRAME], filmref[MAX_FRAME], out[MAX_FRAME];  /* not "far": a macro in windows.h */
  double ein = 0, eref = 0, eout = 0;
  for (int i = 0; i < frames; i++) {
    float a = x[i], b = ref[i];
    in[i] = (short)(a > 32767 ? 32767 : a < -32768 ? -32768 : a);
    if (a >= 32000 || a <= -32000) st_clip++;
    filmref[i] = (short)(b > 32767 ? 32767 : b < -32768 ? -32768 : b);
    ein += a * a;
    eref += b * b;
  }

  /* The delay: loudness lines while the film plays; a pause, a jump or a new file starts them anew
   * (the sound's way through the phone may be another after them). */
  if (!playing || fresh || !was_playing) env_clear();
  was_playing = playing;
  if (playing) {
    env_mic[env_at] = (float)log10(1 + ein / frames);
    env_ref[env_at] = (float)log10(1 + eref / frames);
    env_at = (env_at + 1) % ENV_N;
    if (env_count < ENV_N) env_count++;
    if (eref > frames * 100.0 * 100.0) env_loud++;
    if (env_count >= EST_WIN + LAG_MAX + 2 && ++env_tick >= 25) {
      env_tick = 0;
      float conf = 0;
      int L = env_loud > EST_WIN / 3 ? env_lag(&conf) : -10000;
      st_conf = conf;
      /* Inside the canceller's span already: left where it is. Each move starts its learning anew,
       * and unsure measures moved it 330, 450, 370, 410 ms within a minute (20.12). */
      int span = (int)(TAIL * rate / frames);
      if (L > -10000 && L >= 1 && L <= span - 10) {
        lag_seen = L;
      } else if (L > -10000) {
        /* Taken when two estimates in a row agree. */
        if (abs(L - lag_seen) <= 2) {
          int want = shift_frames + L - MARGIN;
          if (want < 0) want = 0;
          if (abs(want - shift_frames) > 2) {
            shift_frames = want;
            st_lag = shift_frames * 1000 * frames / rate;
            env_clear();
            /* The echo is somewhere else now; the kept copy finds its place (sy_frame). */
            if (mdf) speex_echo_state_reset(mdf);
            if (keep_have < 2) keep_drop();
            sy_clear();
          }
        }
        lag_seen = L;
      }
    }
  }
  if (moved) {
    sy_refill(frames);
    keep_restore();
    trk_clear();
    env_clear();
  }
  speex_echo_cancellation(mdf, in, filmref, out);
  if (playing) {
    double left_e = 0;
    for (int i = 0; i < frames; i++) left_e += (double)out[i] * out[i];
    if (mdf->frame_size == frames) keep_frame(ein, left_e);
    trk_frame(in, out, frames, rate);
  }
  if (room_ask == 1 && playing && keep_have == 2 && keep_len > 0 && keep_len <= ROOM_MAX && keep_in > 1e5 &&
      keep_out < keep_in * KEEP_AT) {
    if (!room_out_w) room_out_w = malloc(sizeof(float) * ROOM_MAX);
    if (room_out_w) {
      memcpy(room_out_w, keep_good, sizeof(float) * keep_len);
      room_out.magic = ROOM_MAGIC;
      room_out.rate = rate;
      room_out.frames = frames;
      room_out.len = keep_len;
      room_out.shift = shift_frames;
      memcpy(room_out.couple, couple, sizeof(couple));
      room_ask = 2;
    }
  }
  /* To the network goes what the canceller leaves, not pressed down: it tells the voice from it better
   * (voice against the rest 15 dB, 13.4 with it pressed down first; 23.12). */
  for (int i = 0; i < frames; i++) {
    net_in[i] = out[i];
    net_echo[i] = (float)in[i] - out[i];
  }
  net_want = 1;
  if (pp && playing) speex_preprocess_run(pp, out);
  for (int i = 0; i < frames; i++) {
    x[i] = out[i];
    eout += (double)out[i] * out[i];
  }
  margin_update(mic_was, ref, x, eref, frames, rate, playing);
  st_used++;
  st_ref += eref / frames;
  st_mic += ein / frames;
  /* What was taken out, over frames where the film sounds (about the last 2 s of them). */
  if (eref > frames * 100.0 * 100.0) {
    e_in = e_in * 0.995 + ein;
    e_out = e_out * 0.995 + eout;
    taken = (float)(10 * log10((e_out + 1) / (e_in + 1)));
  }
  last_ref = ref[frames - 1];
}

static void room_use(int rate) {
  int len = mdf ? mdf->window_size * mdf->M : 0;
  if (!room_known || room_in.rate != rate || room_in.frames != mdf->frame_size || room_in.len != len) return;
  float *a = malloc(sizeof(float) * len), *b = malloc(sizeof(float) * len);
  if (!a || !b) {
    free(a);
    free(b);
    return;
  }
  free(keep_good);
  free(keep_next);
  keep_good = a;
  keep_next = b;
  memcpy(a, room_in_w, sizeof(float) * len);
  memcpy(b, room_in_w, sizeof(float) * len);
  keep_len = len;
  keep_have = 2;
  keep_age = 0;
  shift_frames = room_in.shift;
  st_lag = shift_frames * 1000 * mdf->frame_size / rate;
  memcpy(couple, room_in.couple, sizeof(couple));
  keep_restore();
}

int vzor_film_stats(double* out, int n) {
  double v[VZOR_FILM_STATS] = {0};
  ensure_lock();
  lock(&mu);
  v[0] = file ? 1 : 0;
  if (file) {
    long long size = file_size(file);
    v[1] = size < 0 ? -1 : (double)size / 2 / file_rate;
  }
  v[2] = map_start;
  v[3] = map_start + rpos_seen / file_rate;
  v[4] = clock_moment;
  v[5] = clock_at > 0 ? now_s() - clock_at : -1;
  v[6] = clock_playing;
  v[7] = clock_gain;
  unlock(&mu);
  v[8] = (double)st_calls;
  v[9] = (double)st_used;
  v[10] = st_used ? sqrt(st_ref / st_used) : 0;
  v[11] = st_used ? sqrt(st_mic / st_used) : 0;
  v[12] = st_rate;
  v[13] = st_frames;
  v[14] = st_lag;
  v[15] = st_conf;
  v[16] = st_calls > 0 && st_frames > 0 ? 100.0 * st_clip / ((double)st_calls * st_frames) : 0;
  v[17] = st_rate > 0 ? 1000.0 * st_lost / st_rate : 0;
  st_lost = 0;
  st_calls = st_used = 0;
  st_clip = 0;
  st_ref = st_mic = 0;
  room_save();
  int k = n < VZOR_FILM_STATS ? n : VZOR_FILM_STATS;
  for (int i = 0; i < k; i++) out[i] = v[i];
  return k;
}
