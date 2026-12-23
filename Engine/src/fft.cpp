#include "fft.hpp"
#include <cmath>
#include <stdexcept>
#include <utility>

namespace gv {
FFT::FFT(int n) : n_(n) {
    int lg = 0;
    while ((1 << lg) < n) lg++;
    if ((1 << lg) != n || n < 2) throw std::runtime_error("ukuran FFT harus pangkat 2");
    rev_.assign(n, 0);
    for (int i = 1; i < n; i++) rev_[i] = (rev_[i >> 1] >> 1) | ((i & 1) << (lg - 1));
    tw_.resize(n / 2);
    for (int k = 0; k < n / 2; k++) tw_[k] = std::polar(1.0, -2.0 * M_PI * k / n);
}

void FFT::transform(cd *a, bool inverse) const {
    const int n = n_;
    for (int i = 0; i < n; i++)
        if (i < rev_[i]) std::swap(a[i], a[rev_[i]]);
    for (int len = 2; len <= n; len <<= 1) {
        const int half = len >> 1, step = n / len;
        for (int i = 0; i < n; i += len) {
            for (int j = 0; j < half; j++) {
                cd w = tw_[j * step];
                if (inverse) w = std::conj(w);
                cd u = a[i + j];
                cd v = a[i + j + half] * w;
                a[i + j] = u + v;
                a[i + j + half] = u - v;
            }
        }
    }
}
}  // namespace gv
