#include "dsp.hpp"

#include <algorithm>
#include <cmath>
#include <numeric>

#include "fft.hpp"

namespace gv {

static std::vector<float> downsample2(const float *x, long n) {
    // FIR lolos-bawah (sinc berjendela, 63 tap, potong ~10 kHz) lalu ambil tiap 2 sampel
    const int taps = 63, mid = taps / 2;
    static std::vector<double> h = [] {
        std::vector<double> v(63);
        const double fc = 10000.0 / 44100.0;
        double s = 0;
        for (int i = 0; i < 63; i++) {
            int k = i - 31;
            double sinc = k == 0 ? 2 * fc : std::sin(2 * M_PI * fc * k) / (M_PI * k);
            double w = 0.42 - 0.5 * std::cos(2 * M_PI * i / 62) + 0.08 * std::cos(4 * M_PI * i / 62);
            v[i] = sinc * w;
            s += v[i];
        }
        for (auto &a : v) a /= s;
        return v;
    }();
    long m = n / 2;
    std::vector<float> y(m);
    for (long j = 0; j < m; j++) {
        long c = 2 * j;
        double acc = 0;
        for (int i = 0; i < taps; i++) {
            long k = c + i - mid;
            if (k >= 0 && k < n) acc += h[i] * x[k];
        }
        y[j] = (float)acc;
    }
    return y;
}

float PitchTrack::at_f0(double sample, bool *v) const {
    if (f0.empty()) {
        if (v) *v = false;
        return 0;
    }
    double k = sample / hop;
    long i = (long)std::floor(k);
    if (i < 0) i = 0;
    if (i >= (long)f0.size() - 1) {
        long j = (long)f0.size() - 1;
        if (v) *v = voiced[j];
        return f0[j];
    }
    double fr = k - i;
    long nn = fr < 0.5 ? i : i + 1;
    bool vv = voiced[nn];
    if (v) *v = vv;
    if (!vv) return 0;
    if (voiced[i] && voiced[i + 1]) {
        double l = std::log(f0[i]) * (1 - fr) + std::log(f0[i + 1]) * fr;
        return (float)std::exp(l);
    }
    return f0[nn];
}

PitchTrack yin_track(const float *x44, long n44, int hop44, double fmin, double fmax) {
    PitchTrack pt;
    pt.hop = hop44;
    std::vector<float> x = downsample2(x44, n44);
    const long n = (long)x.size();
    const double sr = SR / 2.0;
    const int hop = hop44 / 2;
    const int W = 512;
    const int tmax = (int)std::ceil(sr / fmin);
    const int tmin = std::max(2, (int)std::floor(sr / fmax));
    const int N = 1024;
    FFT fft(N);
    const long frames = n44 / hop44 + 1;
    pt.f0.assign(frames, 0);
    pt.aperiod.assign(frames, 1);
    pt.db.assign(frames, -120);
    pt.voiced.assign(frames, 0);
    std::vector<cd> A(N), B(N);
    std::vector<double> seg(W + tmax + 1), d(tmax + 1), cm(tmax + 1);
    for (long k = 0; k < frames; k++) {
        long s = (long)k * hop - (W + tmax) / 2;
        for (int i = 0; i < W + tmax + 1; i++) {
            long j = s + i;
            seg[i] = (j >= 0 && j < n) ? x[j] : 0.0;
        }
        double e = 0;
        for (int i = 0; i < W; i++) e += seg[(tmax) / 2 + i] * seg[(tmax) / 2 + i];
        double rms = std::sqrt(e / W);
        pt.db[k] = (float)(20 * std::log10(rms + 1e-9));
        if (rms < 1e-5) continue;
        for (int i = 0; i < N; i++) {
            A[i] = cd(i < W ? seg[i] : 0.0, 0);
            B[i] = cd(i < W + tmax ? seg[i] : 0.0, 0);
        }
        fft.transform(A.data(), false);
        fft.transform(B.data(), false);
        for (int i = 0; i < N; i++) A[i] = std::conj(A[i]) * B[i];
        fft.transform(A.data(), true);
        // energi bergeser: E(tau) = sum_{j<W} seg[j+tau]^2
        std::vector<double> cs(W + tmax + 2, 0.0);
        for (int i = 0; i < W + tmax; i++) cs[i + 1] = cs[i] + seg[i] * seg[i];
        double e0 = cs[W];
        for (int t = 0; t <= tmax; t++) {
            double r = A[t].real() / N;
            double et = cs[t + W] - cs[t];
            d[t] = std::max(0.0, e0 + et - 2 * r);
        }
        cm[0] = 1;
        double run = 0;
        for (int t = 1; t <= tmax; t++) {
            run += d[t];
            cm[t] = run > 0 ? d[t] * t / run : 1;
        }
        int best = -1;
        const double thr = 0.15;
        for (int t = tmin; t < tmax; t++) {
            if (cm[t] < thr) {
                while (t + 1 < tmax && cm[t + 1] < cm[t]) t++;
                best = t;
                break;
            }
        }
        if (best < 0) {
            best = tmin;
            for (int t = tmin; t < tmax; t++)
                if (cm[t] < cm[best]) best = t;
        }
        double tau = best;
        if (best > tmin && best < tmax - 1) {
            double a = cm[best - 1], b = cm[best], c = cm[best + 1];
            double den = a - 2 * b + c;
            if (std::fabs(den) > 1e-12) tau = best + 0.5 * (a - c) / den;
        }
        pt.aperiod[k] = (float)cm[best];
        pt.f0[k] = (float)(sr / tau);
        pt.voiced[k] = cm[best] < 0.25 ? 1 : 0;
    }
    // ambang energi relatif: abaikan frame jauh di bawah puncak
    std::vector<float> dbs = pt.db;
    std::sort(dbs.begin(), dbs.end());
    float p95 = dbs[(size_t)(0.95 * (dbs.size() - 1))];
    float gate = std::max(p95 - 40.0f, -70.0f);
    for (long k = 0; k < frames; k++)
        if (pt.db[k] < gate) pt.voiced[k] = 0;
    // median 5 pada log f0 di dalam rangkaian bersuara, buang rangkaian < 30 ms
    std::vector<float> f = pt.f0;
    for (long k = 0; k < frames; k++) {
        if (!pt.voiced[k]) continue;
        float w[5];
        int c = 0;
        for (long j = k - 2; j <= k + 2; j++)
            if (j >= 0 && j < frames && pt.voiced[j]) w[c++] = pt.f0[j];
        std::sort(w, w + c);
        f[k] = w[c / 2];
    }
    pt.f0 = f;
    const long minrun = std::max(1L, (long)std::lround(0.03 * SR / hop44));
    for (long k = 0; k < frames;) {
        if (!pt.voiced[k]) {
            k++;
            continue;
        }
        long e = k;
        while (e < frames && pt.voiced[e]) e++;
        if (e - k < minrun)
            for (long j = k; j < e; j++) pt.voiced[j] = 0;
        k = e;
    }
    for (long k = 0; k < frames; k++)
        if (!pt.voiced[k]) pt.f0[k] = 0;
    return pt;
}

Features mfcc_features(const float *x, long n, long start, long frames, int hop) {
    Features F;
    const int N = 2048, M = 40, D = 12;
    F.dim = D;
    F.mfcc.assign(frames * D, 0.f);
    F.db.assign(frames, -120.f);
    F.onset.assign(frames, 0.f);
    FFT fft(N);
    std::vector<double> win(N);
    for (int i = 0; i < N; i++) win[i] = 0.5 - 0.5 * std::cos(2 * M_PI * i / N);
    // filter mel
    auto mel = [](double f) { return 2595.0 * std::log10(1 + f / 700.0); };
    auto imel = [](double m) { return 700.0 * (std::pow(10.0, m / 2595.0) - 1); };
    std::vector<double> edges(M + 2);
    for (int i = 0; i < M + 2; i++) edges[i] = imel(mel(80) + (mel(7600) - mel(80)) * i / (M + 1)) * N / SR;
    std::vector<cd> buf(N);
    std::vector<double> pw(N / 2 + 1), logm(M);
    for (long f = 0; f < frames; f++) {
        long c = start + f * (long)hop;
        double e = 0;
        bool any = false;
        for (int i = 0; i < N; i++) {
            long j = c - N / 2 + i;
            double v = (j >= 0 && j < n) ? x[j] : 0.0;
            if (v != 0) any = true;
            e += v * v;
            buf[i] = cd(v * win[i], 0);
        }
        F.db[f] = (float)(10 * std::log10(e / N + 1e-12));
        if (!any) {
            for (int k = 0; k < D; k++) F.mfcc[f * D + k] = 0;
            continue;
        }
        fft.transform(buf.data(), false);
        for (int k = 0; k <= N / 2; k++) pw[k] = std::norm(buf[k]);
        for (int m = 0; m < M; m++) {
            double lo = edges[m], ce = edges[m + 1], hi = edges[m + 2], acc = 0;
            for (int k = (int)std::ceil(lo); k <= (int)std::floor(hi) && k <= N / 2; k++) {
                double w = k <= ce ? (k - lo) / (ce - lo) : (hi - k) / (hi - ce);
                if (w > 0) acc += w * pw[k];
            }
            logm[m] = std::log(acc + 1e-9);
        }
        for (int k = 1; k <= D; k++) {
            double s = 0;
            for (int m = 0; m < M; m++) s += logm[m] * std::cos(M_PI * k * (m + 0.5) / M);
            F.mfcc[f * D + (k - 1)] = (float)s;
        }
    }
    // onset: kenaikan energi (dB) yang dihaluskan
    for (long f = 1; f < frames; f++) F.onset[f] = std::max(0.f, F.db[f] - F.db[f - 1]);
    return F;
}

std::vector<float> zero_phase_lowpass(const float *x, long n, double fc) {
    std::vector<double> y(x, x + n);
    const double a = std::exp(-2 * M_PI * fc / SR);
    for (int pass = 0; pass < 2; pass++) {
        double s = 0;
        for (long i = 0; i < n; i++) s = y[i] = (1 - a) * y[i] + a * s;
        s = 0;
        for (long i = n - 1; i >= 0; i--) s = y[i] = (1 - a) * y[i] + a * s;
    }
    return std::vector<float>(y.begin(), y.end());
}
}  // namespace gv
