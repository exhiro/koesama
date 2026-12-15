#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/// 実数の FFT。in は rows 行 × n 点の float32（行が続いて並ぶ）、out は rows 行 × (n/2+1) 個の複素数（実部・虚部の順の float32）。
/// numpy の np.fft.rfft(x, axis=-1) に float32 を渡したときと同じ値: 倍精度の pocketfft で計算し、結果を float32 に丸める
/// （numpy 2.5 の結果は、倍精度の FFT を丸めたものと全部一致した。README の開発メモ）。失敗したら 0 以外
int kd_rfft_f32(const float *in, size_t rows, size_t n, float *out);
#ifdef __cplusplus
}
#endif
