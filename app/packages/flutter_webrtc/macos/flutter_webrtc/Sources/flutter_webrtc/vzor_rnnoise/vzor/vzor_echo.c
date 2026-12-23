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

void vzor_film_open(const char* path, int rate) {
  ensure_lock();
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
    gain_t[gain_n % GAIN_N] = clock_at;
    gain_v[gain_n % GAIN_N] = clock_gain;
    gain_n++;
  }
  unlock(&mu);
}

float vzor_film_taken(void) { return taken; }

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
static float couple = -10, left = 0, ref_peak = 0, mic_db = 0, out_db = 0;
static int film_hold = 0;
static unsigned char left_was[LEFT_WIN]; /* 0..39: -39..0 dB */
static int left_i = 0;
static volatile float margin = 100;

float vzor_film_margin(void) { return margin; }
float vzor_film_left(void) { return left; }

/* The last frame's reference, for the test recording (silence where there was none). */
static float ref_was[MAX_FRAME];
const float* vzor_film_ref(void) { return ref_was; }

static void margin_update(double ein, double eref, double eout, int frames, int playing) {
  float m = (float)(10 * log10(ein / frames + 1)), r = (float)(10 * log10(eref / frames + 1));
  float o = (float)(10 * log10(eout / frames + 1));
  mic_db += (m - mic_db) * 0.3f;
  out_db += (o - out_db) * 0.3f;
  /* The loudest of the last half second or so: the echo comes later than the reference. */
  ref_peak = r > ref_peak ? r : ref_peak - 0.15f;
  if (playing && r > 40 && film_hold == 0) {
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
    float c = mic_db - ref_peak;
    couple += c > couple + 10 ? COUPLE_VOICE : c > couple ? COUPLE_UP : -COUPLE_DOWN;
    if (couple < -45) couple = -45;
    if (couple > 25) couple = 25;
    /* Only frames that are the film's alone tell what is left of it. */
    if (mic_db < ref_peak + couple + 6 && mic_db > 30) {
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
  margin = out_db - (ref_peak + couple + left);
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
#define TRK_MIN 0.55f  /* a match this good at least */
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

/* One canceller frame's microphone and expected echo; sets trk_found to the samples lost. */
static void trk_frame(const short* mic, const short* echo_out, int n, int rate) {
  static float pm = 0, pe = 0;
  for (int i = 0; i < n; i++) {
    float m = mic[i], e = (float)mic[i] - echo_out[i];
    unsigned k = trk_at++ & (TRK_N - 1);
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
}

static void film_frame(float* x, int frames, int rate);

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
    film_frame(y, frames, rate);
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

static void film_frame(float* x, int frames, int rate) {
  st_calls++;
  memset(ref_was, 0, sizeof(ref_was));
  st_rate = rate;
  st_frames = frames;
  if (!mu_ready || frames <= 0 || frames > MAX_FRAME) return;
  if (!try_lock(&mu)) return;
  if (!file) {
    unlock(&mu);
    margin = 100;
    return;
  }
  double now = now_s();
  int playing = clock_playing && now - clock_at < STALE;
  double t = clock_moment + (playing ? (now - clock_at) * clock_speed : 0) + LEAD - (double)shift_frames * frames / rate;
  double target = (t - map_start) * file_rate;
  double step = (double)file_rate / rate * clock_speed;
  int fresh = reset;
  reset = 0;
  float ref[MAX_FRAME];
  if (playing) {
    double off = (target - rpos) / file_rate;
    rerr = rerr * 0.995 + off * 0.005; /* about 2 s of frames */
    if (!rvalid || fresh || fabs(off) > 1.0 || fabs(rerr) > SNAP) {
      rpos = target;
      rerr = 0;
      rvalid = 1;
    }
    double late = (double)shift_frames * frames / rate - LEAD;
    reference(rpos, step, gain_at(now - (late > 0 ? late : 0) - 0.05), ref, frames);
    rpos += step * frames;
    rpos_seen = rpos;
  } else {
    memset(ref, 0, sizeof(ref));
  }
  if (fresh) rvalid = 0;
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
    margin = 100;
    film_hold = 0;
    return;
  }

  /* A new file (the next piece of the same film, or another film) keeps what was learnt of the room. */
  if (!mdf || mdf_rate != rate || mdf_frames != frames) {
    if (pp) speex_preprocess_state_destroy(pp);
    pp = NULL;
    if (mdf) speex_echo_state_destroy(mdf);
    mdf = speex_echo_state_init(frames, (int)(rate * TAIL));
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
            /* The echo is somewhere else now: what was learnt is of no use. */
            if (mdf) speex_echo_state_reset(mdf);
          }
        }
        lag_seen = L;
      }
    }
  }
  speex_echo_cancellation(mdf, in, filmref, out);
  if (playing) trk_frame(in, out, frames, rate);
  if (pp && playing) speex_preprocess_run(pp, out);
  for (int i = 0; i < frames; i++) {
    x[i] = out[i];
    eout += (double)out[i] * out[i];
  }
  margin_update(ein, eref, eout, frames, playing);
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
  int k = n < VZOR_FILM_STATS ? n : VZOR_FILM_STATS;
  for (int i = 0; i < k; i++) out[i] = v[i];
  return k;
}
