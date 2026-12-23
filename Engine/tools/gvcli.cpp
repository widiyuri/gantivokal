// Alat baris perintah untuk menguji mesin Ganti Vokal tanpa antarmuka.
//   gvcli separate MODEL in.wav vokal.wav musik.wav [kualitas]
//   gvcli align ref_vokal.wav take.wav take_start_detik out.wav [waktu nada mode]
//   gvcli selftest-chunk MODEL dir   (bandingkan tahap per tahap dengan dump PyTorch)
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "../src/demucs_spec.hpp"
#include "../src/separator.hpp"
#include "gv_engine.h"
#include "wav.hpp"

static std::vector<float> load_f32(const std::string &p) {
    FILE *f = std::fopen(p.c_str(), "rb");
    if (!f) throw std::runtime_error("tak ada " + p);
    std::fseek(f, 0, SEEK_END);
    long sz = std::ftell(f);
    std::fseek(f, 0, SEEK_SET);
    std::vector<float> v(sz / 4);
    if (std::fread(v.data(), 4, v.size(), f) != v.size()) throw std::runtime_error("baca gagal");
    std::fclose(f);
    return v;
}

static double rel_err(const float *a, const float *b, long n) {
    double num = 0, den = 0;
    for (long i = 0; i < n; i++) {
        double d = (double)a[i] - b[i];
        num += d * d;
        den += (double)b[i] * b[i];
    }
    return std::sqrt(num / (den + 1e-30));
}

static int progress_print(void *, float f) {
    static int last = -1;
    int p = (int)(f * 10);
    if (p != last) {
        std::fprintf(stderr, "  %d%%\n", p * 10);
        last = p;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "pakai: gvcli separate|align|selftest-chunk ...\n");
        return 2;
    }
    std::string cmd = argv[1];
    try {
        if (cmd == "selftest-chunk" && argc >= 4) {
            std::string dir = argv[3];
            const int L = gv::kSegment, T = gv::demucs_frames(L);
            auto mix = load_f32(dir + "/chunk0_mix.f32");
            auto mag = load_f32(dir + "/chunk0_mag.f32");
            auto spec_out = load_f32(dir + "/chunk0_spec_out.f32");
            auto voc = load_f32(dir + "/chunk0_vocals.f32");
            gv::FFT fft(gv::kNfft);
            const long plane = (long)gv::kBins * T;
            std::vector<float> m(4 * plane);
            for (int c = 0; c < 2; c++)
                gv::demucs_spec(mix.data() + (long)c * L, L, m.data() + 2 * c * plane, m.data() + (2 * c + 1) * plane, fft);
            double e1 = rel_err(m.data(), mag.data(), 4 * plane);
            std::printf("STFT vs PyTorch: galat relatif %.3g\n", e1);
            // iSTFT dari spektrum keluaran PyTorch
            auto wave = load_f32(dir + "/chunk0_wave_out.f32");
            std::vector<float> x(L), recon(2L * L);
            for (int c = 0; c < 2; c++) {
                gv::demucs_ispec(spec_out.data() + 2 * c * plane, spec_out.data() + (2 * c + 1) * plane, L, x.data(), fft);
                for (int i = 0; i < L; i++) recon[(long)c * L + i] = x[i] + wave[(long)c * L + i];
            }
            double e2 = rel_err(recon.data(), voc.data(), 2L * L);
            std::printf("iSTFT vs PyTorch: galat relatif %.3g\n", e2);
            // roundtrip
            std::vector<float> rt(L);
            gv::demucs_ispec(m.data(), m.data() + plane, L, rt.data(), fft);
            double e3 = rel_err(rt.data(), mix.data(), L);
            std::printf("STFT->iSTFT bolak-balik: galat relatif %.3g\n", e3);
            // segmen penuh lewat ONNX
            gv::Separator sep(argv[2], 0);
            std::vector<float> out(2L * L);
            auto t0 = std::chrono::steady_clock::now();
            sep.run_segment(mix.data(), out.data());
            double dt = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            double e4 = rel_err(out.data(), voc.data(), 2L * L);
            std::printf("Segmen ONNX vs PyTorch: galat relatif %.3g (%.2f dtk untuk 7,8 dtk audio)\n", e4, dt);
            // bolak-balik tidak persis karena Demucs membuang bin Nyquist; cukup dekat
            bool ok = e1 < 1e-4 && e2 < 1e-4 && e3 < 0.05 && e4 < 2e-3;
            std::printf(ok ? "LULUS\n" : "GAGAL\n");
            return ok ? 0 : 1;
        }
        if (cmd == "separate" && argc >= 6) {
            Wav in = read_wav(argv[3]);
            if (in.sr != 44100) throw std::runtime_error("butuh 44,1 kHz");
            if (in.ch == 1) in.data.push_back(in.data[0]);
            int q = argc >= 7 ? std::atoi(argv[6]) : 0;
            char err[512] = {0};
            int accel = std::getenv("GV_ACCEL") ? 1 : 0;
            gv_separator *s = gv_separator_create_ex(argv[2], 0, accel, err, sizeof err);
            if (!s) throw std::runtime_error(err);
            std::printf("Akselerasi Core ML: %s\n", gv_separator_accelerated(s) ? "aktif" : "tidak");
            long n = in.frames();
            std::vector<std::vector<float>> voc(2, std::vector<float>(n)), mus(2, std::vector<float>(n));
            auto t0 = std::chrono::steady_clock::now();
            int r = gv_separate(s, in.data[0].data(), in.data[1].data(), n, voc[0].data(), voc[1].data(), q,
                                progress_print, nullptr, err, sizeof err);
            double dt = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            if (r != 0) throw std::runtime_error(err);
            for (int c = 0; c < 2; c++)
                for (long i = 0; i < n; i++) mus[c][i] = in.data[c][i] - voc[c][i];
            write_wav(argv[4], voc);
            write_wav(argv[5], mus);
            std::printf("Pemisahan selesai: %.1f dtk audio dalam %.1f dtk (%.2fx waktu nyata)\n", n / 44100.0, dt,
                        dt / (n / 44100.0));
            gv_separator_destroy(s);
            return 0;
        }
        if (cmd == "align" && argc >= 6) {
            Wav ref = read_wav(argv[2]);
            Wav take = read_wav(argv[3]);
            long start = (long)std::llround(std::atof(argv[4]) * 44100);
            gv_align_params p;
            gv_default_params(&p);
            if (argc >= 8) {
                p.time_strength = (float)std::atof(argv[6]);
                p.pitch_strength = (float)std::atof(argv[7]);
            }
            if (argc >= 9) p.pitch_mode = std::atoi(argv[8]);
            std::vector<float> refm(ref.frames()), takem(take.frames());
            for (long i = 0; i < ref.frames(); i++) {
                double s = 0;
                for (int c = 0; c < ref.ch; c++) s += ref.data[c][i];
                refm[i] = (float)(s / ref.ch);
            }
            for (long i = 0; i < take.frames(); i++) {
                double s = 0;
                for (int c = 0; c < take.ch; c++) s += take.data[c][i];
                takem[i] = (float)(s / take.ch);
            }
            std::vector<std::vector<float>> out(1, std::vector<float>(refm.size()));
            gv_align_report rep;
            auto t0 = std::chrono::steady_clock::now();
            int r = gv_align(takem.data(), (long long)takem.size(), start, refm.data(), (long long)refm.size(), &p,
                             out[0].data(), &rep, nullptr, nullptr);
            double dt = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            if (r != 0) throw std::runtime_error("align gagal");
            write_wav(argv[5], out);
            static const char *names[12] = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"};
            std::printf(
                "{\"latency_ms\": %.1f, \"mean_time_shift_ms\": %.1f, \"max_time_shift_ms\": %.1f, "
                "\"mean_pitch_shift_cents\": %.1f, \"before_offkey_cents\": %.1f, \"key\": \"%s %s\", "
                "\"gain_db\": %.1f, \"voiced_fraction\": %.2f, \"seconds\": %.2f}\n",
                rep.latency_ms, rep.mean_time_shift_ms, rep.max_time_shift_ms, rep.mean_pitch_shift_cents,
                rep.before_offkey_cents, rep.key_tonic >= 0 ? names[rep.key_tonic] : "?",
                rep.key_minor ? "minor" : "mayor", rep.gain_db, rep.voiced_fraction, dt);
            return 0;
        }
    } catch (const std::exception &e) {
        std::fprintf(stderr, "GALAT: %s\n", e.what());
        return 1;
    }
    std::fprintf(stderr, "perintah tidak dikenal\n");
    return 2;
}
