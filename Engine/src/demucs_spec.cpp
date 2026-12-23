#include "demucs_spec.hpp"
#include <cmath>
#include <vector>

namespace gv {
namespace {
inline long reflect(long i, long n) {
    // seperti numpy/torch mode "reflect" (tepi tidak diulang)
    if (n == 1) return 0;
    while (i < 0 || i >= n) {
        if (i < 0) i = -i;
        if (i >= n) i = 2 * (n - 1) - i;
    }
    return i;
}
const std::vector<double> &hann() {
    static std::vector<double> w = [] {
        std::vector<double> v(kNfft);
        for (int n = 0; n < kNfft; n++) v[n] = 0.5 - 0.5 * std::cos(2.0 * M_PI * n / kNfft);  // periodik
        return v;
    }();
    return w;
}
}  // namespace

int demucs_frames(int L) { return (L + kHop - 1) / kHop; }

void demucs_spec(const float *x, int L, float *out_re, float *out_im, const FFT &fft) {
    const int le = demucs_frames(L);
    const int pad = kHop / 2 * 3;
    const long L1 = (long)le * kHop + 2 * pad;
    std::vector<double> p1(L1);
    for (long i = 0; i < L1; i++) p1[i] = x[reflect(i - pad, L)];
    const long L2 = L1 + kNfft;
    std::vector<double> p2(L2);
    for (long i = 0; i < L2; i++) p2[i] = p1[reflect(i - kNfft / 2, L1)];
    const auto &w = hann();
    const double norm = 1.0 / std::sqrt((double)kNfft);
    std::vector<cd> buf(kNfft);
    for (int t = 0; t < le; t++) {
        const long start = (long)(t + 2) * kHop;
        for (int n = 0; n < kNfft; n++) buf[n] = cd(p2[start + n] * w[n], 0.0);
        fft.transform(buf.data(), false);
        for (int k = 0; k < kBins; k++) {
            out_re[(long)k * le + t] = (float)(buf[k].real() * norm);
            out_im[(long)k * le + t] = (float)(buf[k].imag() * norm);
        }
    }
}

void demucs_ispec(const float *re, const float *im, int L, float *out, const FFT &fft) {
    const int T = demucs_frames(L);
    const int pad = kHop / 2 * 3;
    const long lenp = (long)kHop * T + 2 * pad;
    const int nfr = T + 4;
    const long full = kNfft + (long)kHop * (nfr - 1);
    std::vector<double> y(full, 0.0), env(full, 0.0);
    const auto &w = hann();
    const double scale = std::sqrt((double)kNfft) / kNfft;
    std::vector<cd> buf(kNfft);
    for (int fr = 0; fr < nfr; fr++) {
        const int t = fr - 2;
        const long off = (long)fr * kHop;
        if (t >= 0 && t < T) {
            buf[0] = cd(re[t], 0.0);
            for (int k = 1; k < kBins; k++) {
                cd v(re[(long)k * T + t], im[(long)k * T + t]);
                buf[k] = v;
                buf[kNfft - k] = std::conj(v);
            }
            buf[kBins] = cd(0.0, 0.0);  // bin Nyquist ditambahkan nol
            fft.transform(buf.data(), true);
            for (int n = 0; n < kNfft; n++) y[off + n] += buf[n].real() * scale * w[n];
        }
        for (int n = 0; n < kNfft; n++) env[off + n] += w[n] * w[n];
    }
    const long base = kNfft / 2 + pad;
    for (int i = 0; i < L; i++) {
        const long j = base + i;
        (void)lenp;
        out[i] = env[j] > 1e-11 ? (float)(y[j] / env[j]) : 0.0f;
    }
}
}  // namespace gv
