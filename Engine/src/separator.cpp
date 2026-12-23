// Pemisahan vokal dengan HTDemucs (ONNX Runtime), meniru demucs.apply.apply_model
// (split=True, overlap=0.25, transisi linear) dan normalisasi separate.py.
#include "separator.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <stdexcept>

#include <onnxruntime_cxx_api.h>

#include "demucs_spec.hpp"

namespace gv {

struct Separator::Impl {
    Ort::Env env{ORT_LOGGING_LEVEL_WARNING, "gantivokal"};
    Ort::SessionOptions opts;
    std::unique_ptr<Ort::Session> sess;
    Ort::MemoryInfo mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    FFT fft{kNfft};
};

Separator::Separator(const std::string &model_path, int threads, bool accel) : impl_(new Impl) {
    auto make = [&](bool use_accel) {
        Ort::SessionOptions o;
        if (threads > 0) o.SetIntraOpNumThreads(threads);
        o.SetInterOpNumThreads(1);
        o.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
#ifdef __APPLE__
        if (use_accel) {
            // Core ML (GPU / Neural Engine). Bagian yang tak didukung tetap di CPU.
            o.AppendExecutionProvider("CoreML", {{"ModelFormat", "MLProgram"}, {"MLComputeUnits", "ALL"}});
        }
#else
        (void)use_accel;
#endif
        impl_->sess.reset(new Ort::Session(impl_->env, model_path.c_str(), o));
    };
    if (accel) {
        try {
            make(true);
            accelerated_ = true;
            return;
        } catch (const std::exception &e) {
            accel_error_ = e.what();
        }
    }
    make(false);
}

void Separator::disable_acceleration(const std::string &model_path, int threads) {
    Ort::SessionOptions o;
    if (threads > 0) o.SetIntraOpNumThreads(threads);
    o.SetInterOpNumThreads(1);
    o.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
    impl_->sess.reset(new Ort::Session(impl_->env, model_path.c_str(), o));
    accelerated_ = false;
}

Separator::~Separator() = default;

void Separator::run_segment(const float *mix, float *vocals) {
    const int L = kSegment;
    const int T = demucs_frames(L);
    const long plane = (long)kBins * T;
    std::vector<float> mag(4 * plane);
    for (int c = 0; c < 2; c++)
        demucs_spec(mix + (long)c * L, L, mag.data() + (2 * c) * plane, mag.data() + (2 * c + 1) * plane,
                    impl_->fft);
    std::vector<float> mixv(mix, mix + 2L * L);
    int64_t shape_mix[3] = {1, 2, L};
    int64_t shape_mag[4] = {1, 4, kBins, T};
    Ort::Value in[2] = {
        Ort::Value::CreateTensor<float>(impl_->mem, mixv.data(), mixv.size(), shape_mix, 3),
        Ort::Value::CreateTensor<float>(impl_->mem, mag.data(), mag.size(), shape_mag, 4)};
    const char *in_names[2] = {"mix", "mag"};
    const char *out_names[2] = {"spec_out", "wave_out"};
    auto outs = impl_->sess->Run(Ort::RunOptions{nullptr}, in_names, in, 2, out_names, 2);
    const float *spec = outs[0].GetTensorData<float>();
    const float *wave = outs[1].GetTensorData<float>();
    std::vector<float> tmp(L);
    for (int c = 0; c < 2; c++) {
        demucs_ispec(spec + (2 * c) * plane, spec + (2 * c + 1) * plane, L, tmp.data(), impl_->fft);
        for (int i = 0; i < L; i++) vocals[(long)c * L + i] = wave[(long)c * L + i] + tmp[i];
    }
}

// apply_model(split=True) pada sinyal ternormalisasi x[2][n] -> out[2][n]
bool Separator::apply_split(const std::vector<float> &x, long n, std::vector<float> &out,
                            const std::function<bool(float)> &progress, float p0, float p1) {
    const int seg = kSegment;
    const long stride = (long)(0.75 * seg);
    std::vector<double> weight(seg);
    const int half = seg / 2;
    for (int i = 0; i < half; i++) weight[i] = i + 1;
    for (int i = half; i < seg; i++) weight[i] = seg - i;
    const double wmax = *std::max_element(weight.begin(), weight.end());
    for (auto &w : weight) w /= wmax;

    std::vector<double> acc(2 * n, 0.0), sumw(n, 0.0);
    std::vector<float> chunk(2L * seg), res(2L * seg);
    long nseg = (n + stride - 1) / stride;
    long done = 0;
    for (long off = 0; off < n; off += stride) {
        const long cl = std::min<long>(seg, n - off);
        const long delta = seg - cl;
        const long start = off - delta / 2;
        for (int c = 0; c < 2; c++)
            for (int i = 0; i < seg; i++) {
                long j = start + i;
                chunk[(long)c * seg + i] = (j >= 0 && j < n) ? x[(long)c * n + j] : 0.0f;
            }
        run_segment(chunk.data(), res.data());
        const long trim = delta / 2;
        for (long i = 0; i < cl; i++) {
            const double w = weight[i];
            for (int c = 0; c < 2; c++) acc[(long)c * n + off + i] += w * res[(long)c * seg + trim + i];
            sumw[off + i] += w;
        }
        done++;
        if (progress && !progress(p0 + (p1 - p0) * (float)done / (float)nseg)) return false;
    }
    out.assign(2 * n, 0.0f);
    for (int c = 0; c < 2; c++)
        for (long i = 0; i < n; i++) out[(long)c * n + i] = (float)(acc[(long)c * n + i] / sumw[i]);
    return true;
}

bool Separator::separate(const float *left, const float *right, long n, float *vl, float *vr, int quality,
                         const std::function<bool(float)> &progress) {
    if (n <= 0) return true;
    // normalisasi seperti demucs/separate.py
    double mean = 0;
    for (long i = 0; i < n; i++) mean += 0.5 * ((double)left[i] + right[i]);
    mean /= n;
    double var = 0;
    for (long i = 0; i < n; i++) {
        double d = 0.5 * ((double)left[i] + right[i]) - mean;
        var += d * d;
    }
    double sd = n > 1 ? std::sqrt(var / (n - 1)) : 1.0;
    if (sd < 1e-8) sd = 1e-8;
    std::vector<float> x(2 * n);
    for (long i = 0; i < n; i++) {
        x[i] = (float)((left[i] - mean) / sd);
        x[n + i] = (float)((right[i] - mean) / sd);
    }
    std::vector<double> acc(2 * n, 0.0);
    std::vector<int> shifts;
    if (quality <= 0)
        shifts = {-1};  // tanpa pergeseran
    else
        shifts = {0, 11025};  // dua pergeseran tetap (deterministik)
    const long max_shift = 22050;
    std::vector<float> out;
    for (size_t si = 0; si < shifts.size(); si++) {
        float p0 = (float)si / shifts.size(), p1 = (float)(si + 1) / shifts.size();
        if (shifts[si] < 0) {
            if (!apply_split(x, n, out, progress, p0, p1)) return false;
            for (long i = 0; i < 2 * n; i++) acc[i] += out[i];
        } else {
            const long o = shifts[si];
            const long len = n + max_shift - o;
            std::vector<float> xs(2 * len);
            for (int c = 0; c < 2; c++)
                for (long i = 0; i < len; i++) {
                    long j = o + i - max_shift;  // posisi dalam x (berisi nol di luar)
                    xs[(long)c * len + i] = (j >= 0 && j < n) ? x[(long)c * n + j] : 0.0f;
                }
            if (!apply_split(xs, len, out, progress, p0, p1)) return false;
            for (int c = 0; c < 2; c++)
                for (long i = 0; i < n; i++) acc[(long)c * n + i] += out[(long)c * len + (max_shift - o) + i];
        }
    }
    const double k = 1.0 / shifts.size();
    for (long i = 0; i < n; i++) {
        vl[i] = (float)(acc[i] * k * sd + mean);
        vr[i] = (float)(acc[n + i] * k * sd + mean);
    }
    return true;
}
}  // namespace gv
