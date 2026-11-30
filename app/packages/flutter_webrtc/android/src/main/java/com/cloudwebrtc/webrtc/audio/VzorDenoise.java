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
