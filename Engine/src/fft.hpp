#pragma once
#include <complex>
#include <vector>

namespace gv {
using cd = std::complex<double>;

// FFT radix-2 sederhana (ukuran pangkat 2), presisi ganda.
class FFT {
public:
    explicit FFT(int n);
    int size() const { return n_; }
    // forward: e^{-i...}; inverse: e^{+i...} tanpa skala 1/N
    void transform(cd *data, bool inverse) const;

private:
    int n_;
    std::vector<int> rev_;
    std::vector<cd> tw_;
};
}  // namespace gv
