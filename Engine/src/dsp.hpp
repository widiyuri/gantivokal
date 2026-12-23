#pragma once
#include <cstdint>
#include <vector>

namespace gv {
constexpr int SR = 44100;

// Lacak nada YIN pada grid hop44 sampel (44,1 kHz). Waktu frame k = k*hop44 (pusat).
struct PitchTrack {
    int hop = 220;
    std::vector<float> f0;       // Hz (0 bila tak bersuara)
    std::vector<float> aperiod;  // nilai minimum CMND
    std::vector<float> db;       // energi frame (dBFS)
    std::vector<uint8_t> voiced;
    float at_f0(double sample, bool *v) const;  // f0 pada posisi sampel (nearest voiced flag)
};
PitchTrack yin_track(const float *x, long n, int hop44 = 220, double fmin = 70.0, double fmax = 1000.0);

// Fitur MFCC (c1..c12, dinormalisasi rata-rata/varians) + energi dB pada posisi sampel tertentu.
struct Features {
    int dim = 12;
    std::vector<float> mfcc;  // n_frames * dim
    std::vector<float> db;
    std::vector<float> onset;
    long frames() const { return (long)db.size(); }
};
// Frame ke-i berpusat pada sampel start + i*hop (bisa negatif/di luar -> nol).
Features mfcc_features(const float *x, long n, long start, long frames, int hop);

// Penapis lolos-bawah fase-nol sederhana (dua kali one-pole maju-mundur)
std::vector<float> zero_phase_lowpass(const float *x, long n, double fc);
}  // namespace gv
