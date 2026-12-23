#pragma once
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace gv {
constexpr int kSegment = 343980;  // 7,8 dtk @ 44,1 kHz (panjang latih HTDemucs)

class Separator {
public:
    Separator(const std::string &model_path, int threads, bool accel = false);
    bool accelerated() const { return accelerated_; }
    const std::string &accel_error() const { return accel_error_; }
    void disable_acceleration(const std::string &model_path, int threads);
    ~Separator();
    // progress(fraction) -> false untuk batal. Mengembalikan false bila dibatalkan.
    bool separate(const float *left, const float *right, long n, float *vocal_l, float *vocal_r, int quality,
                  const std::function<bool(float)> &progress);
    // Satu segmen tepat kSegment sampel, planar [2][kSegment] -> vokal planar.
    void run_segment(const float *mix, float *vocals);

private:
    bool apply_split(const std::vector<float> &x, long n, std::vector<float> &out,
                     const std::function<bool(float)> &progress, float p0, float p1);
    struct Impl;
    std::unique_ptr<Impl> impl_;
    bool accelerated_ = false;
    std::string accel_error_;
};
}  // namespace gv
