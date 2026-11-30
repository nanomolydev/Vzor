/* Vzor: the few helpers RNNoise takes from Opus's os_support.h, which its release tarball and
   repository don't ship (vec.h and vec_neon.h include it). Same definitions as in Opus. */
#ifndef OS_SUPPORT_H
#define OS_SUPPORT_H

#include <stdlib.h>
#include <string.h>

#ifndef OPUS_INLINE
#if defined(_MSC_VER)
#define OPUS_INLINE __inline
#else
#define OPUS_INLINE inline
#endif
#endif

/** Copy n elements from src to dst. The 0* term provides compile-time type checking. */
#ifndef OPUS_COPY
#define OPUS_COPY(dst, src, n) (memcpy((dst), (src), (n)*sizeof(*(dst)) + 0*((dst)-(src)) ))
#endif

/** Copy n elements from src to dst, allowing overlapping regions. */
#ifndef OPUS_MOVE
#define OPUS_MOVE(dst, src, n) (memmove((dst), (src), (n)*sizeof(*(dst)) + 0*((dst)-(src)) ))
#endif

/** Set n elements of dst to zero. */
#ifndef OPUS_CLEAR
#define OPUS_CLEAR(dst, n) (memset((dst), 0, (n)*sizeof(*(dst))))
#endif

#endif
