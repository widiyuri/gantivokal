#pragma once
#include <complex>
#include <vector>
#include "fft.hpp"

namespace gv {
constexpr int kNfft = 4096;
constexpr int kHop = 1024;
constexpr int kBins = 2048;

// Meniru HTDemucs._spec: x (L sampel, satu kanal) -> spektrum [bin][frame], T = ceil(L/hop)
// Disimpan sebagai float terpisah: re/im ditulis ke out_re/out_im (ukuran kBins*T).
int demucs_frames(int L);
void demucs_spec(const float *x, int L, float *out_re, float *out_im, const FFT &fft);
// Meniru HTDemucs._ispec: spektrum [bin][frame] -> L sampel
void demucs_ispec(const float *re, const float *im, int L, float *out, const FFT &fft);
}  // namespace gv
