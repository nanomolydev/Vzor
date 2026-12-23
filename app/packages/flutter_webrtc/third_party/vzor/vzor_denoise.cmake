# Vzor: RNNoise for the microphone as a small static library, kept apart from the plugin target
# so Flutter's warnings-as-errors settings don't apply to third-party C code.
enable_language(C)
set(VZOR_DIR ${CMAKE_CURRENT_LIST_DIR})
set(VZOR_RN ${CMAKE_CURRENT_LIST_DIR}/../rnnoise)
add_library(vzor_denoise STATIC
  ${VZOR_DIR}/vzor_denoise.c
  ${VZOR_DIR}/vzor_echo.c
  ${VZOR_DIR}/vzor_gtcrn.c
  ${VZOR_DIR}/vzor_dtln.c
  ${VZOR_RN}/src/denoise.c
  ${VZOR_RN}/src/rnn.c
  ${VZOR_RN}/src/pitch.c
  ${VZOR_RN}/src/kiss_fft.c
  ${VZOR_RN}/src/celt_lpc.c
  ${VZOR_RN}/src/nnet.c
  ${VZOR_RN}/src/nnet_default.c
  ${VZOR_RN}/src/parse_lpcnet_weights.c
  ${VZOR_RN}/src/rnnoise_data.c
  ${VZOR_RN}/src/rnnoise_tables.c
)
target_include_directories(vzor_denoise PRIVATE ${VZOR_DIR} ${VZOR_RN}/include ${VZOR_RN}/src)
set_target_properties(vzor_denoise PROPERTIES POSITION_INDEPENDENT_CODE ON)
if(MSVC)
  target_compile_options(vzor_denoise PRIVATE /W0 /O2)
  target_compile_definitions(vzor_denoise PRIVATE _CRT_SECURE_NO_WARNINGS)
else()
  target_compile_options(vzor_denoise PRIVATE -w -O2)
  target_link_libraries(vzor_denoise PRIVATE m)
endif()
