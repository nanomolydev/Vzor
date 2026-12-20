package com.cloudwebrtc.webrtc.audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;

/** Vzor: RNNoise on the microphone (capture post-processing), plus speech detection. */
public class VzorDenoise implements AudioProcessingAdapter.ExternalAudioFrameProcessing {
  private static boolean loaded;

  static {
    try {
      System.loadLibrary("vzor_denoise");
      loaded = true;
    } catch (Throwable t) {
      loaded = false;
    }
  }

  private int rate = 48000;
  private float[] scratch = new float[960];

  private static native void nativeSetEnabled(boolean on);

  private static native float nativeVoice();

  private static native void nativeProcessDirect(ByteBuffer buffer, int frames, int rate);

  private static native void nativeProcessArray(float[] samples, int frames, int rate);

  public static void setEnabled(boolean on) {
    if (loaded) nativeSetEnabled(on);
  }

  private static native void nativeFilmOpen(String path, int rate);

  private static native void nativeFilmMap(double start);

  private static native void nativeFilmClock(double moment, double speed, boolean playing, float gain);

  private static native float nativeFilmTaken();

  /** The film's sound for taking it out of the microphone (see vzor_echo.h); null path ends it. */
  public static void filmOpen(String path, int rate) {
    if (loaded) nativeFilmOpen(path, rate);
  }

  public static void filmMap(double start) {
    if (loaded) nativeFilmMap(start);
  }

  public static void filmClock(double moment, double speed, boolean playing, float gain) {
    if (loaded) nativeFilmClock(moment, speed, playing, gain);
  }

  public static float filmTaken() {
    return loaded ? nativeFilmTaken() : 0f;
  }

  private static native double[] nativeFilmStats();

  /** What the film canceller works with, for the report (see vzor_film_stats); null without the library. */
  public static double[] filmStats() {
    return loaded ? nativeFilmStats() : null;
  }

  private static native void nativeSpeakerFeed(ByteBuffer buffer, int frames, int rate);

  /** The WebRTC renderer's output: the other person's voice, fed to the speaker echo canceller. */
  public static void speakerFeed(ByteBuffer buffer, int frames, int rate) {
    if (loaded && buffer != null && frames > 0) nativeSpeakerFeed(buffer, frames, rate);
  }

  private static native void nativeEarly(ByteBuffer buffer, int bytes, int channels, int rate);

  private static native void nativeDump(String dir, int seconds);

  /** Test builds: the next seconds of the call recorded at four points (see vzor_denoise_dump). */
  public static void dump(String dir, int seconds) {
    if (loaded && dir != null) nativeDump(dir, seconds);
  }

  /**
   * The raw microphone (16-bit PCM, from WebRTC's AudioRecord thread, before its own processing):
   * the film and the speaker echo taken out here, in place (see vzor_denoise_early).
   */
  public static void early(ByteBuffer buffer, int bytes, int channels, int rate) {
    if (loaded && buffer != null && buffer.isDirect() && bytes > 0) nativeEarly(buffer, bytes, channels, rate);
  }

  /** Voice probability of the last ~100 ms, or -1 when the library didn't load. */
  public static float voice() {
    return loaded ? nativeVoice() : -1f;
  }

  @Override
  public void initialize(int sampleRateHz, int numChannels) {
    rate = sampleRateHz;
  }

  @Override
  public void reset(int newRate) {
    rate = newRate;
  }

  @Override
  public void process(int numBands, int numFrames, ByteBuffer buffer) {
    if (!loaded || buffer == null || numFrames <= 0 || numFrames > scratch.length) return;
    if (buffer.isDirect()) {
      nativeProcessDirect(buffer, numFrames, rate);
      return;
    }
    FloatBuffer f = buffer.duplicate().order(ByteOrder.nativeOrder()).asFloatBuffer();
    if (f.remaining() < numFrames) return;
    f.get(scratch, 0, numFrames);
    nativeProcessArray(scratch, numFrames, rate);
    FloatBuffer out = buffer.duplicate().order(ByteOrder.nativeOrder()).asFloatBuffer();
    out.put(scratch, 0, numFrames);
  }
}
