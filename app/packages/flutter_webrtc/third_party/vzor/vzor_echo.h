// Vzor: the film taken out of the microphone. The film's own sound (decoded by a hidden player into
// a file, see the app's film_tap.dart) is the reference of an echo canceller (SpeexDSP's MDF), as a
// friend's voice from the speaker is in a call: what of it the microphone picks up is subtracted,
// whatever the room, the speaker or its delay do to it. Only subtracted, never ducked: the voice
// under it stays as it is.
#ifndef VZOR_ECHO_H
#define VZOR_ECHO_H

#ifdef __cplusplus
extern "C" {
#endif

/// The film's sound: raw signed 16-bit mono samples at [rate] Hz, still being written. NULL ends it.
void vzor_film_open(const char* path, int rate);

/// The film's moment (seconds) of the file's first sample.
void vzor_film_map(double start);

/// Where the film is now: its moment in seconds, its speed, whether it plays, and its volume as a
/// gain (0..1, the player's volume and ducking: what reaches the speakers).
void vzor_film_clock(double moment, double speed, int playing, float gain);

/// How much of the film was taken out over the last seconds (dB, negative), 0 when nothing to say.
float vzor_film_taken(void);

/// For the app's report, reset on each call: [0] a file open, [1] seconds written in it, [2] the
/// film's moment at its start, [3] the film's moment the reference reads, [4] the app's last clock,
/// [5] its age (s), [6] playing, [7] gain, [8] capture frames since the last call, [9] of them with
/// a file, [10] the reference's RMS, [11] the microphone's RMS (int16 scale), [12] capture rate,
/// [13] samples per frame, [14] how much earlier the reference is read for the measured delay (ms),
/// [15] how sure that measure was (correlation), [16] microphone samples at full scale (%),
/// [17] milliseconds of the microphone the phone had lost, put back for the canceller.
/// Returns how many were written.
#define VZOR_FILM_STATS 18

/// 1 while the film the microphone is cleaned of is open but paused (or its clock went quiet).
int vzor_film_paused(void);
/* 1 while the film plays and its sound to compare the microphone with is missing. */
int vzor_film_blind(void);
/* 1 for a moment after the film was turned up: what sounds louder then is the film. */
int vzor_film_risen(void);
/// How far (dB) the last capture frame is above what the film alone would leave in it now: the
/// film's loudness at the microphone is learnt (it is known at once after a pause, while the
/// canceller learns the room anew), less what the canceller takes out. 100 when no film sounds.
float vzor_film_margin(void);
/* What the canceller leaves of the film, dB (0: all of it). Capture thread only. */
float vzor_film_left(void);
float vzor_film_voice(void);
/// The film's sound the last capture frame was compared with (its length is that frame's).
const float* vzor_film_ref(void);
int vzor_film_stats(double* out, int n);

/// One capture frame (float samples in int16 range, changed in place): the film taken out.
/// Called from vzor_denoise_process.
void vzor_film_cancel(float* samples, int frames, int sample_rate);

/// Speaker reference: the WebRTC renderer's output (the other person's voice from the speaker),
/// fed here before playback so a second echo canceller can remove it from the microphone.
/// Called from renderPreProcessing (Android only).
void vzor_speaker_feed(const float* pcm, int frames, int rate);

/// One capture frame: the speaker echo taken out (called from vzor_denoise_process, after vzor_film_cancel).
void vzor_speaker_cancel(float* samples, int frames, int sample_rate);

#ifdef __cplusplus
}
#endif

#endif
