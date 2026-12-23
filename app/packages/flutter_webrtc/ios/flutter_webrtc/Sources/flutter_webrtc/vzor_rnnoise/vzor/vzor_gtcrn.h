// Vzor: GTCRN for the voice band joined with RNNoise above it (see vzor_gtcrn.c).
#ifndef VZOR_GTCRN_H
#define VZOR_GTCRN_H

#ifdef __cplusplus
extern "C" {
#endif

/// 16, 32 and 48 kHz (whole multiples of GTCRN's 16 kHz).
int vzor_gtcrn_supported(int sample_rate);

/// One capture frame: [in] the microphone (float, int16 range), [rn] the same frame after RNNoise;
/// [want]: the network's share in the voice band (1: all of it, 0: RNNoise, delayed alike).
/// [out] gets GTCRN's voice band plus RNNoise's top band, 34 ms later (at 48 kHz). [out] may be [in].
/* 0: nothing above the network's band goes out (only the film is up there while one plays), 1: as it is. */
void vzor_gtcrn_high(float want);
void vzor_gtcrn_process(const float* in, const float* rn, float* out, int frames, int sample_rate, float want);

#ifdef __cplusplus
}
#endif

#endif
