# Vzor: RNNoise noise removal and speech detection for the microphone.
cmake_minimum_required(VERSION 3.18)
project(vzor_denoise C)

set(RN ${CMAKE_CURRENT_SOURCE_DIR}/../third_party/rnnoise)
set(VZ ${CMAKE_CURRENT_SOURCE_DIR}/../third_party/vzor)

add_library(vzor_denoise SHARED
  src/main/cpp/vzor_jni.c
  ${VZ}/vzor_denoise.c
  ${VZ}/vzor_echo.c
  ${VZ}/vzor_gtcrn.c
  ${VZ}/vzor_dtln.c
  ${RN}/src/denoise.c
  ${RN}/src/rnn.c
  ${RN}/src/pitch.c
  ${RN}/src/kiss_fft.c
  ${RN}/src/celt_lpc.c
  ${RN}/src/nnet.c
  ${RN}/src/nnet_default.c
  ${RN}/src/parse_lpcnet_weights.c
  ${RN}/src/rnnoise_data.c
  ${RN}/src/rnnoise_tables.c
)
target_include_directories(vzor_denoise PRIVATE ${VZ} ${RN}/include ${RN}/src)
target_compile_options(vzor_denoise PRIVATE -O2 -w)
target_link_libraries(vzor_denoise m log)
