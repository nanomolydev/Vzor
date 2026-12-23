#include "vzor_denoise.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "rnnoise.h"
#include "vzor_echo.h"
#include "vzor_gtcrn.h"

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

/* Voice gate (Discord's "voice activity"): the mic sends only while this person speaks. The film
 * leaking from the speakers into the mic (its dialogue too, which noise removal keeps as voice) went
 * to the friends all the time; now only under one's own speech, when the film is ducked anyway.
 * A voice at the mic is louder than the film's voices from the speakers: [others] follows how loud
 * the voices are that the gate let by (the film's), and the gate opens on GATE_OPEN frames of voice
 * GATE_ABOVE over them; it stays open GATE_HANG frames after the last voice, and fades in and out
 * so nothing clicks. With no film [others] sinks back within some seconds. */
#define GATE_OPEN 5      /* 50 ms */
#define GATE_HANG 50     /* 500 ms */
#define GATE_ABOVE 2.0f  /* dB over the film's voices to open */
#define GATE_KEEP 2.0f   /* dB over them to stay open */
/* While a film plays the gate stays open for less after a word, and after TAIL_AT frames only quietly:
 * the film was heard at the end of every phrase (23.12). A voice SURE dB over what is left of the film
 * opens it whatever [others] says. */
#define FILM_HANG 35
#define TAIL_AT 14
#define TAIL_GAIN 0.25f
#define SURE 10.0f
#define BLIND_GAIN 0.3f
#define FREE_AFTER 60 /* frames: the last sound is up to 0.4 s on its way, and the room rings on */
/* And while a film plays. What is left of it now and then sounds like a voice, at 36-58 dB, crackles
 * at the friend's side; this person's words over a film came at 59-80 dB (a phone's calls, 23.12: half as
 * many sounds let through, every word still there). */
#define FILM_MIN 46.0f
#define GATE_MIN 40.0f   /* a voice quieter than this never opens it */
static float others = GATE_MIN;
static int gate_run = 0, gate_hang = 0;
static float gain = 0, gain_to = 0;
static int clear_hang = 0; /* frames a clear voice still counts as such */

/* A voice must stand this much above what the film alone would sound like at the microphone. On a real
 * talk over a film (23.12) loud words were let through 16% of the time with 6 and the old LEFT_UP,
 * 96% with these; the film alone opens the gate a little more often, so talking needs SCORE_ABOVE. */
#define OWN_ABOVE 4.0f
#define CLEAR_ABOVE 8.0f  /* this much to go without GTCRN */
#define SCORE_ABOVE 10.0f /* and this much to count as talking (the film is turned down, or paused) */
/* Over a film also talking: a voice DENSE_ABOVE dB over what is left of it in DENSE of the last
 * DENSE_WIN frames, once the film is well removed (DENSE_LEFT dB). Vowels alone broke up there. */
#define DENSE_ABOVE 7.0f
#define DENSE_LEFT -10.0f
#define DENSE 0.3f
#define DENSE_WIN 100
static unsigned char dense[DENSE_WIN];
static int dense_i = 0, dense_n = 0;

/* Behind the neural canceller (vzor_dtln.c) no more guessing is needed: with the film alone its output
 * is 0-27 dB (99% of the time, two films' loud parts), a quiet voice beside the phone is 36 (23.12). */
#define NET_ABOVE 30.0f
#define NET_OPEN 2
static int net_run = 0;
static void gate_net(float level) {
  net_run = level > NET_ABOVE ? net_run + 1 : 0;
  if (net_run >= NET_OPEN) gate_hang = FILM_HANG;
  else if (gate_hang > 0) gate_hang--;
  gain_to = gate_hang > 0 ? 1.0f : 0.0f;
}

static void gate_update(float p, float db, float over) {
  int film = over < 99, own = over > OWN_ABOVE;
  float need = others + GATE_ABOVE;
  int voice_now = p > (film ? 0.75f : 0.6f) && db > GATE_MIN;
  int open = voice_now && own && (db > need || (film && over > SURE)) && (!film || db > FILM_MIN);
  gate_run = open ? gate_run + 1 : 0;
  if (gate_run >= GATE_OPEN || (gain_to > 0 && own && p > 0.4f && db > others + GATE_KEEP && (!film || db > FILM_MIN - 6))) {
    gate_hang = film ? FILM_HANG : GATE_HANG;
  } else if (gate_hang > 0) {
    gate_hang--;
  }
  if (vzor_film_paused()) {
    /* The film is paused: no film voices to keep out, down in about half a second (it took some
     * 20 s and cut the voice that long after a pause, 20.12). */
    others += (GATE_MIN - others) * 0.02f;
  } else if (voice_now) {
    /* A voice no louder than the others: the film's (or someone far away), followed within about
     * 0.5 s. A louder one is most likely this person, followed only slowly (about 10 s): a film
     * that opened the gate at its start still raises it soon enough to be kept out. */
    float rate = db < need ? (db > others ? 0.02f : 0.005f) : 0.001f;
    others += (db - others) * rate;
  } else {
    /* Down to the minimum in about 20 s with no voices. */
    others += (GATE_MIN - others) * 0.0005f;
  }
  gain_to = gate_hang <= 0 ? 0.0f : film && gate_hang < FILM_HANG - TAIL_AT ? TAIL_GAIN : 1.0f;
}

/* The gate's gain on one frame: up in about 5 ms, down in about 60 ms. */
static void gate_apply(float* x, int n) {
  float up = 1.0f / (n * 0.5f), down = 1.0f / (n * 6.0f);
  for (int i = 0; i < n; i++) {
    if (gain < gain_to) gain = gain + up > gain_to ? gain_to : gain + up;
    else if (gain > gain_to) gain = gain - down < gain_to ? gain_to : gain - down;
    x[i] *= gain;
  }
}

void vzor_denoise_set_enabled(int on) { enabled = on ? 1 : 0; }
static volatile int gtcrn = 1, gate = 1;
void vzor_denoise_set_gtcrn(int on) { gtcrn = on ? 1 : 0; }
void vzor_denoise_set_gate(int on) { gate = on ? 1 : 0; }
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

/* Test builds: the first seconds of a call written down at four points (raw microphone, the film
 * out, after the platform's processing, what is sent) as int16 mono PCM, to hear where the voice
 * suffers. Each point's file is opened and written only on the thread that feeds it. */
static char dump_dir[512];
static volatile int dump_gen = 0;
static volatile int dump_secs = 0;
static FILE* dump_f[6]; /* the fifth: the film as the canceller got it; the sixth: the test voice */
static int dump_at_gen[6];
static long dump_left[6];

void vzor_denoise_dump(const char* dir, int seconds) {
  if (!dir) return;
  snprintf(dump_dir, sizeof(dump_dir), "%s", dir);
  dump_secs = seconds;
  dump_gen++;
}

static void dump(int k, const float* x, const short* s, int n, int rate) {
  int g = dump_gen;
  if (dump_at_gen[k] != g) {
    dump_at_gen[k] = g;
    if (dump_f[k]) fclose(dump_f[k]);
    char p[600];
    snprintf(p, sizeof(p), "%s/vzor-%d-%d.pcm", dump_dir, k, rate);
    dump_f[k] = fopen(p, "wb");
    dump_left[k] = (long)dump_secs * rate;
  }
  if (!dump_f[k]) return;
  if (dump_left[k] <= 0) {
    fclose(dump_f[k]);
    dump_f[k] = NULL;
    return;
  }
  short b[MAX_FRAME];
  if (n > MAX_FRAME) n = MAX_FRAME;
  for (int i = 0; i < n; i++) {
    float v = x ? x[i] : s[i];
    b[i] = (short)(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
  }
  fwrite(b, 2, n, dump_f[k]);
  dump_left[k] -= n;
}

/* A self-check of the voice: "voice-test.pcm" (int16 mono, 48 kHz) put into the recordings' folder is
 * added to one call's microphone and taken away from the folder, so what goes out can be held
 * against a voice that is known. The sixth recording is that voice, in step with the others. */
static FILE* test_f = NULL;
static int test_gen = 0;

static void test_voice(float* x, int n, int rate) {
  if (test_gen != dump_gen) {
    test_gen = dump_gen;
    if (test_f) fclose(test_f);
    char p[600];
    snprintf(p, sizeof(p), "%s/voice-test.pcm", dump_dir);
    test_f = fopen(p, "rb");
    if (test_f) remove(p);
  }
  if (!test_f || rate != 48000) return;
  short b[MAX_FRAME];
  int got = (int)fread(b, 2, n, test_f);
  memset(b + got, 0, (n - got) * sizeof(short));
  for (int i = 0; i < n; i++) x[i] += b[i];
  dump(5, NULL, b, n, rate);
  if (got < n) {
    fclose(test_f);
    test_f = NULL;
  }
}

/* Set once the platform hands the raw microphone over (vzor_denoise_early): the film is then taken
 * out there, before the platform's own processing. */
static volatile int early = 0;

void vzor_denoise_early(short* pcm, int frames, int channels, int rate) {
  if (!pcm || frames <= 0 || frames > MAX_FRAME || channels < 1 || channels > 2) return;
  early = 1;
  float x[MAX_FRAME];
  for (int i = 0; i < frames; i++) x[i] = channels == 1 ? pcm[i] : 0.5f * ((float)pcm[2 * i] + pcm[2 * i + 1]);
  if (dump_gen) test_voice(x, frames, rate);
  if (dump_gen) dump(0, x, NULL, frames, rate);
  vzor_film_cancel(x, frames, rate);
  if (dump_gen) dump(1, x, NULL, frames, rate);
  if (dump_gen) dump(4, vzor_film_ref(), NULL, frames, rate);
  for (int i = 0; i < frames; i++) {
    float v = x[i];
    short s = (short)(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
    for (int c = 0; c < channels; c++) pcm[channels * i + c] = s;
  }
}

void vzor_denoise_process(float* x, int frames, int rate) {
  /* The film out first (it is not noise: its voices would pass as speech), whatever the noise mode. */
  if (dump_gen && x && frames > 0) dump(2, x, NULL, frames, rate);
  if (!early) vzor_film_cancel(x, frames, rate);
  /* The other person's voice after the platform's own echo canceller, as before: on the raw
   * microphone it had all of the echo to take and the voice sounded worse (20.12, Android). */
  vzor_speaker_cancel(x, frames, rate);
  if (bypass) return;
  if (!x || frames <= 0 || frames > MAX_FRAME || rate / 100 != frames) return;
  if (!st || st_rate != rate) {
    if (st) rnnoise_destroy(st);
    st = rnnoise_create(0);
    st_rate = rate;
    last_in = last_out = 0;
  }
  if (!st) return;

  float in[RN_FRAME], out[RN_FRAME], mic[MAX_FRAME];
  memcpy(mic, x, sizeof(float) * frames);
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
  float net = vzor_film_voice();
  float over = net >= 0 ? net - NET_ABOVE : vzor_film_margin();
  int risen = vzor_film_risen() && over < 99;
  if (!risen && p > 0.5f && db > (over < 99 ? FILM_MIN : 40.0f) && over > SCORE_ABOVE) {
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
  int hit = !risen && over < 99 && over > DENSE_ABOVE && p > 0.7f && db > GATE_MIN && vzor_film_left() < DENSE_LEFT;
  dense_n += hit - dense[dense_i];
  dense[dense_i] = (unsigned char)hit;
  dense_i = (dense_i + 1) % DENSE_WIN;
  float score = (float)longest / FULL_RUN, often = dense_n / (DENSE * DENSE_WIN);
  if (often > score) score = often;
  int blind = vzor_film_blind();
  if (blind) score = 0; /* may be the film itself: it paused itself so */
  voice = score > 1 ? 1.0f : score;
  if (net >= 0) gate_net(net);
  else gate_update(p, db, over);
  /* The film stands still (its sound has died away too): nothing of it to keep out, so the voice goes
   * out whole, with the noise and the other person taken out only (23.12, asked for by ear). */
  static int still = 0;
  still = vzor_film_paused() ? still + 1 : 0;
  if (still > FREE_AFTER) {
    gain_to = 1;
    gate_hang = 0;
    others = GATE_MIN;
  }
  if (blind && gain_to > BLIND_GAIN) gain_to = BLIND_GAIN;
  vzor_gtcrn_high(blind || over < 99 ? 0.0f : 1.0f);
  /* A clear voice at the microphone goes through RNNoise alone: GTCRN took 13-16 dB off a loud one
   * and nearly all of it above 1 kHz, with no film playing (23.12, a phone's recording). GTCRN
   * keeps the rest: noise, and what is left of the film. */
  if (still > FREE_AFTER) clear_hang = 30;
  else if (net >= 0) clear_hang = 30;
  else if (over > CLEAR_ABOVE && p > 0.5f && db > others + GATE_ABOVE) clear_hang = 30;
  else if (clear_hang > 0) clear_hang--;

  /* The neural canceller's voice goes past RNNoise: it is clean of noise already, and RNNoise took 3 dB
   * of its clearness away (23.12). As late as RNNoise makes it (two frames), so that nothing jumps when
   * the film stops. */
  static float late[3 * RN_FRAME];
  static float past = 0;
  memmove(late, late + RN_FRAME, sizeof(float) * 2 * RN_FRAME);
  memcpy(late + 2 * RN_FRAME, in, sizeof(in));
  for (int i = 0; i < RN_FRAME; i++) {
    past += net >= 0 ? 1.0f / RN_FRAME : -1.0f / RN_FRAME;
    past = past > 1 ? 1 : past < 0 ? 0 : past;
    out[i] = late[i] * past + out[i] * (1 - past);
  }
  if (enabled) {
    if (frames == RN_FRAME) {
      memcpy(x, out, sizeof(out));
    } else {
      resample(out, RN_FRAME, last_out, x, frames);
    }
    last_out = out[RN_FRAME - 1];
    /* GTCRN for the voice band, RNNoise above it (see vzor_gtcrn.c). */
    if (gtcrn && vzor_gtcrn_supported(rate)) vzor_gtcrn_process(mic, x, x, frames, rate, clear_hang > 0 ? 0.0f : 1.0f);
  }
  if (gate) gate_apply(x, frames);
  if (dump_gen) dump(3, x, NULL, frames, rate);
}
