// Vzor: JNI side of VzorDenoise.java.
#include <android/log.h>
#include <jni.h>

#include "vzor_denoise.h"
#include "vzor_echo.h"

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeSetEnabled(JNIEnv* env, jclass cls, jboolean on) {
  vzor_denoise_set_enabled(on ? 1 : 0);
}

JNIEXPORT jfloat JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeVoice(JNIEnv* env, jclass cls) {
  return vzor_denoise_voice();
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeProcessDirect(JNIEnv* env, jclass cls, jobject buffer, jint frames, jint rate) {
  float* data = (float*)(*env)->GetDirectBufferAddress(env, buffer);
  jlong capacity = (*env)->GetDirectBufferCapacity(env, buffer);
  if (!data || capacity < (jlong)frames * (jlong)sizeof(float)) return;
  vzor_denoise_process(data, frames, rate);
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeProcessArray(JNIEnv* env, jclass cls, jfloatArray samples, jint frames, jint rate) {
  jfloat* data = (*env)->GetFloatArrayElements(env, samples, NULL);
  if (!data) return;
  vzor_denoise_process(data, frames, rate);
  (*env)->ReleaseFloatArrayElements(env, samples, data, 0);
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeFilmOpen(JNIEnv* env, jclass cls, jstring path, jint rate) {
  if (path == NULL) {
    vzor_film_open(NULL, rate);
    return;
  }
  const char* p = (*env)->GetStringUTFChars(env, path, NULL);
  vzor_film_open(p, rate);
  (*env)->ReleaseStringUTFChars(env, path, p);
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeFilmMap(JNIEnv* env, jclass cls, jdouble start) {
  vzor_film_map(start);
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeFilmClock(JNIEnv* env, jclass cls, jdouble moment, jdouble speed, jboolean playing, jfloat gain) {
  vzor_film_clock(moment, speed, playing ? 1 : 0, gain);
}

JNIEXPORT jfloat JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeFilmTaken(JNIEnv* env, jclass cls) {
  return vzor_film_taken();
}

JNIEXPORT jdoubleArray JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeFilmStats(JNIEnv* env, jclass cls) {
  double v[VZOR_FILM_STATS];
  int n = vzor_film_stats(v, VZOR_FILM_STATS);
  jdoubleArray a = (*env)->NewDoubleArray(env, n);
  if (a) (*env)->SetDoubleArrayRegion(env, a, 0, n, v);
  return a;
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeSpeakerFeed(JNIEnv* env, jclass cls, jobject buffer, jint frames, jint rate) {
  float* data = (float*)(*env)->GetDirectBufferAddress(env, buffer);
  jlong capacity = (*env)->GetDirectBufferCapacity(env, buffer);
  if (!data || capacity < (jlong)frames * (jlong)sizeof(float)) return;
  vzor_speaker_feed(data, frames, rate);
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeDump(JNIEnv* env, jclass cls, jstring dir, jint seconds) {
  if (!dir) return;
  const char* d = (*env)->GetStringUTFChars(env, dir, NULL);
  if (!d) return;
  vzor_denoise_dump(d, seconds);
  (*env)->ReleaseStringUTFChars(env, dir, d);
}

JNIEXPORT void JNICALL Java_com_cloudwebrtc_webrtc_audio_VzorDenoise_nativeEarly(JNIEnv* env, jclass cls, jobject buffer, jint bytes, jint channels, jint rate) {
  short* data = (short*)(*env)->GetDirectBufferAddress(env, buffer);
  jlong capacity = (*env)->GetDirectBufferCapacity(env, buffer);
  if (!data || channels < 1 || bytes <= 0 || bytes > capacity) return;
  vzor_denoise_early(data, bytes / 2 / channels, channels, rate);
  /* Once, for adb logcat: the raw microphone reaches the film canceller, and in what shape. */
  static int said = 0;
  if (!said) {
    said = 1;
    __android_log_print(ANDROID_LOG_INFO, "Vzor", "early capture: %d bytes, %d ch, %d Hz", (int)bytes, (int)channels, (int)rate);
  }
}
