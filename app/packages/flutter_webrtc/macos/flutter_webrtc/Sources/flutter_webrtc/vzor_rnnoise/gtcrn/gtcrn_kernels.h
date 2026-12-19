// The few compute kernels GTCRN's generated step uses (see gen.py). Plain C, float.
#ifndef GTCRN_KERNELS_H
#define GTCRN_KERNELS_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

/* out = a (op) b with broadcasting: [sa], [sb] are element strides per output dimension (0 where
 * broadcast), [shape] the output's. op: 0 add, 1 sub, 2 mul, 3 div, 4 prelu (b the slope). */
static void k_binary(int op, const float* a, const int32_t* sa, const float* b, const int32_t* sb, float* out,
                     const int32_t* shape, int nd) {
  int32_t idx[8] = {0};
  size_t total = 1;
  for (int d = 0; d < nd; d++) total *= (size_t)shape[d];
  size_t ia = 0, ib = 0;
  for (size_t i = 0; i < total; i++) {
    float x = a[ia], y = b[ib], r;
    switch (op) {
      case 0: r = x + y; break;
      case 1: r = x - y; break;
      case 2: r = x * y; break;
      case 3: r = x / y; break;
      default: r = x >= 0 ? x : x * y; break;
    }
    out[i] = r;
    for (int d = nd - 1; d >= 0; d--) {
      idx[d]++;
      ia += sa[d];
      ib += sb[d];
      if (idx[d] < shape[d]) break;
      ia -= (size_t)sa[d] * shape[d];
      ib -= (size_t)sb[d] * shape[d];
      idx[d] = 0;
    }
  }
}

/* op: 0 sqrt, 1 sigmoid, 2 tanh, 3 square */
static void k_unary(int op, const float* a, float* out, int n) {
  for (int i = 0; i < n; i++) {
    float x = a[i];
    out[i] = op == 0 ? sqrtf(x) : op == 1 ? 1.f / (1.f + expf(-x)) : op == 2 ? tanhf(x) : x * x;
  }
}

static void k_mean(const float* a, float* out, int n, int inner) {
  for (int i = 0; i < n; i++) {
    float s = 0;
    for (int j = 0; j < inner; j++) s += a[i * inner + j];
    out[i] = s / inner;
  }
}

static void k_matmul(const float* a, const float* w, float* out, int rows, int K, int N) {
  for (int r = 0; r < rows; r++) {
    float* o = out + (size_t)r * N;
    for (int n = 0; n < N; n++) o[n] = 0;
    for (int k = 0; k < K; k++) {
      float x = a[(size_t)r * K + k];
      const float* wr = w + (size_t)k * N;
      for (int n = 0; n < N; n++) o[n] += x * wr[n];
    }
  }
}

static void k_affine(const float* x, const float* s, const float* t, float* out, int C, int inner) {
  for (int c = 0; c < C; c++)
    for (int i = 0; i < inner; i++) out[c * inner + i] = x[c * inner + i] * s[c] + t[c];
}

/* NCHW, batch 1. Weight [O, C/group, kh, kw]. */
static void k_conv(const float* x, int C, int H, int W, const float* w, const float* b, float* out, int O, int OH,
                   int OW, int kh, int kw, int dh, int dw, int sh, int sw, int pt, int pl, int group) {
  int cg = C / group, og = O / group;
  for (int o = 0; o < O; o++) {
    int g = o / og;
    for (int y = 0; y < OH; y++)
      for (int z = 0; z < OW; z++) {
        float s = b ? b[o] : 0.f;
        for (int c = 0; c < cg; c++) {
          int ci = g * cg + c;
          for (int i = 0; i < kh; i++) {
            int hy = y * sh - pt + i * dh;
            if (hy < 0 || hy >= H) continue;
            for (int j = 0; j < kw; j++) {
              int wx = z * sw - pl + j * dw;
              if (wx < 0 || wx >= W) continue;
              s += w[((o * cg + c) * kh + i) * kw + j] * x[(ci * H + hy) * W + wx];
            }
          }
        }
        out[(o * OH + y) * OW + z] = s;
      }
  }
}

/* Transposed: weight [C, O/group, kh, kw]. */
static void k_convt(const float* x, int C, int H, int W, const float* w, const float* b, float* out, int O, int OH,
                    int OW, int kh, int kw, int dh, int dw, int sh, int sw, int pt, int pl, int group) {
  int cg = C / group, og = O / group;
  for (int o = 0; o < O; o++)
    for (int i = 0; i < OH * OW; i++) out[o * OH * OW + i] = b ? b[o] : 0.f;
  for (int c = 0; c < C; c++) {
    int g = c / cg;
    for (int hy = 0; hy < H; hy++)
      for (int wx = 0; wx < W; wx++) {
        float v = x[(c * H + hy) * W + wx];
        for (int oo = 0; oo < og; oo++) {
          int o = g * og + oo;
          for (int i = 0; i < kh; i++) {
            int y = hy * sh - pt + i * dh;
            if (y < 0 || y >= OH) continue;
            for (int j = 0; j < kw; j++) {
              int z = wx * sw - pl + j * dw;
              if (z < 0 || z >= OW) continue;
              out[(o * OH + y) * OW + z] += v * w[((c * og + oo) * kh + i) * kw + j];
            }
          }
        }
      }
  }
}

static float k_sig(float x) { return 1.f / (1.f + expf(-x)); }

/* ONNX GRU, linear_before_reset = 1. x [T, B, I]; W [dirs, 3H, I]; R [dirs, 3H, H]; Bias [dirs, 6H];
 * h0 [dirs, B, H] or NULL; y [T, dirs, B, H] or NULL; yh [dirs, B, H] or NULL. Gates z, r, h. */
static void k_gru(const float* x, int T, int B, int I, const float* W, const float* R, const float* Bias,
                  const float* h0, int H, int dirs, float* y, float* yh) {
  float h[64], hn[64], gx[192], gh[192];
  for (int d = 0; d < dirs; d++) {
    const float* Wd = W + (size_t)d * 3 * H * I;
    const float* Rd = R + (size_t)d * 3 * H * H;
    const float* Wb = Bias + (size_t)d * 6 * H;
    const float* Rb = Wb + 3 * H;
    for (int bb = 0; bb < B; bb++) {
      for (int k = 0; k < H; k++) h[k] = h0 ? h0[((size_t)d * B + bb) * H + k] : 0.f;
      for (int s = 0; s < T; s++) {
        int t = d == 0 ? s : T - 1 - s;
        const float* xt = x + ((size_t)t * B + bb) * I;
        for (int g = 0; g < 3 * H; g++) {
          float a = Wb[g], c = Rb[g];
          for (int i = 0; i < I; i++) a += Wd[(size_t)g * I + i] * xt[i];
          for (int i = 0; i < H; i++) c += Rd[(size_t)g * H + i] * h[i];
          gx[g] = a;
          gh[g] = c;
        }
        for (int k = 0; k < H; k++) {
          float z = k_sig(gx[k] + gh[k]);
          float r = k_sig(gx[H + k] + gh[H + k]);
          float n = tanhf(gx[2 * H + k] + r * gh[2 * H + k]);
          hn[k] = (1 - z) * n + z * h[k];
        }
        memcpy(h, hn, sizeof(float) * H);
        if (y) memcpy(y + (((size_t)t * dirs + d) * B + bb) * H, h, sizeof(float) * H);
      }
      if (yh) memcpy(yh + ((size_t)d * B + bb) * H, h, sizeof(float) * H);
    }
  }
}

#endif
