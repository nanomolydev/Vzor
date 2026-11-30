// Vzor: JNI side of VzorDenoise.java.
#include <jni.h>

#include "vzor_denoise.h"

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
