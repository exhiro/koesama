// numpy（numpy/fft/_pocketfft_umath.cpp）と同じく、並列なしの pocketfft の r2c で、実数の FFT を計算する。
// pocketfft_hdronly.h は mreineck/pocketfft のコミット 33ae5dc（numpy v2.5.5 が使っている版、BSD-3-Clause、LICENSE.md）
#define POCKETFFT_NO_MULTITHREADING
#include "pocketfft_hdronly.h"
#include "kd_rfft.h"
#include <vector>

extern "C" int kd_rfft_f32(const float *in, size_t rows, size_t n, float *out) {
    try {
        size_t bins = n / 2 + 1;
        std::vector<double> x(in, in + rows * n);
        std::vector<std::complex<double>> y(rows * bins);
        pocketfft::shape_t shape = {rows, n};
        pocketfft::stride_t strides_in = {ptrdiff_t(n * sizeof(double)), ptrdiff_t(sizeof(double))};
        pocketfft::stride_t strides_out = {ptrdiff_t(bins * sizeof(std::complex<double>)), ptrdiff_t(sizeof(std::complex<double>))};
        pocketfft::shape_t axes = {1};
        pocketfft::r2c(shape, strides_in, strides_out, axes, pocketfft::FORWARD, x.data(), y.data(), 1.0);
        for (size_t i = 0; i < y.size(); i++) {
            out[2 * i] = float(y[i].real());
            out[2 * i + 1] = float(y[i].imag());
        }
        return 0;
    } catch (...) {
        return 1;
    }
}
