// Penyelarasan rekaman pengguna ke vokal asli:
// 1) geser global (latensi), 2) DTW berpita pada fitur MFCC -> peta waktu,
// 3) koreksi nada ke melodi asli / skala lagu, 4) resintesis TD-PSOLA (waktu + nada sekaligus),
// 5) peredam derau & penyamaan kekerasan suara.
#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <limits>
#include <numeric>
#include <vector>

#include "dsp.hpp"
#include "gv_engine.h"

namespace gv {
namespace {

constexpr int H = 441;   // hop fitur (10 ms)
constexpr int PH = 220;  // hop nada (5 ms)

struct Mark {
    double pos;
    int P;
    bool voiced;
};

double percentile(std::vector<float> v, double p) {
    if (v.empty()) return -120;
    std::sort(v.begin(), v.end());
    return v[(size_t)(p * (v.size() - 1))];
}

void normalize_mfcc(Features &F, const std::vector<uint8_t> &act) {
    const int D = F.dim;
    for (int k = 0; k < D; k++) {
        double s = 0, s2 = 0;
        long c = 0;
        for (long f = 0; f < F.frames(); f++)
            if (act[f]) {
                double v = F.mfcc[f * D + k];
                s += v;
                s2 += v * v;
                c++;
            }
        if (c < 2) continue;
        double m = s / c, sd = std::sqrt(std::max(1e-9, s2 / c - m * m));
        for (long f = 0; f < F.frames(); f++) F.mfcc[f * D + k] = (float)((F.mfcc[f * D + k] - m) / sd);
    }
}

std::vector<uint8_t> activity(const Features &F, double rel_db = 35) {
    std::vector<float> d = F.db;
    double p95 = percentile(d, 0.95);
    double thr = std::max(p95 - rel_db, -65.0);
    std::vector<uint8_t> a(F.frames());
    for (long f = 0; f < F.frames(); f++) a[f] = F.db[f] > thr;
    return a;
}

// geser global d (frame): take t <-> ref r = t + d (indeks FR = t + d - r0).
// Skor = korelasi aktivitas bernyanyi + kecocokan kontur nada (oktaf diabaikan) + onset.
int best_offset(const Features &T, const Features &R, const std::vector<uint8_t> &aT, const std::vector<uint8_t> &aR,
                const std::vector<float> &sT, const std::vector<float> &sR, long r0, int range) {
    double best = -1e18;
    int bd = 0;
    for (int d = -range; d <= range; d++) {
        double sxy = 0, sx = 0, sy = 0, sxx = 0, syy = 0, pm = 0, on = 0;
        long c = 0, pc = 0;
        for (long t = 0; t < T.frames(); t++) {
            long r = t + d - r0;
            if (r < 0 || r >= R.frames()) continue;
            double a = aT[t], b = aR[r];
            sxy += a * b;
            sx += a;
            sy += b;
            sxx += a * a;
            syy += b * b;
            c++;
            if (sT[t] >= 0 && sR[r] >= 0) {
                double dd = sT[t] - sR[r];
                dd -= 12 * std::round(dd / 12);
                pm += std::exp(-dd * dd / 2.0);  // ~1 bila nada sama (toleransi +-1 semiton)
                pc++;
            }
            on += std::min(10.0f, T.onset[t]) * std::min(10.0f, R.onset[r]);
        }
        if (c < 50) continue;
        double cov = sxy - sx * sy / c;
        double den = std::sqrt(std::max(1e-12, (sxx - sx * sx / c) * (syy - sy * sy / c)));
        double voicedT = std::max(1.0, sx);
        double score = cov / den + 0.8 * pm / voicedT + 0.002 * on / c - 0.0005 * std::abs(d);
        if (score > best) {
            best = score;
            bd = d;
        }
    }
    return bd;
}

const double KK_MAJOR[12] = {6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88};
const double KK_MINOR[12] = {6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17};

void detect_key(const PitchTrack &pt, int *tonic, int *minor) {
    double hist[12] = {0};
    double tot = 0;
    for (size_t k = 0; k < pt.f0.size(); k++)
        if (pt.voiced[k]) {
            double m = 69 + 12 * std::log2(pt.f0[k] / 440.0);
            int pc = ((int)std::lround(m) % 12 + 12) % 12;
            hist[pc] += 1;
            tot += 1;
        }
    *tonic = -1;
    *minor = 0;
    if (tot < 40) return;
    double best = -1e9;
    for (int mode = 0; mode < 2; mode++)
        for (int t = 0; t < 12; t++) {
            const double *prof = mode ? KK_MINOR : KK_MAJOR;
            double mx = 0, my = 0;
            for (int i = 0; i < 12; i++) {
                mx += hist[i];
                my += prof[(i - t + 12) % 12];
            }
            mx /= 12;
            my /= 12;
            double sxy = 0, sxx = 0, syy = 0;
            for (int i = 0; i < 12; i++) {
                double a = hist[i] - mx, b = prof[(i - t + 12) % 12] - my;
                sxy += a * b;
                sxx += a * a;
                syy += b * b;
            }
            double r = sxy / std::sqrt(sxx * syy + 1e-12);
            if (r > best) {
                best = r;
                *tonic = t;
                *minor = mode;
            }
        }
}

bool in_scale(int pc, int tonic, int minor) {
    static const int MAJ[7] = {0, 2, 4, 5, 7, 9, 11}, MIN[7] = {0, 2, 3, 5, 7, 8, 10};
    const int *s = minor ? MIN : MAJ;
    int rel = ((pc - tonic) % 12 + 12) % 12;
    for (int i = 0; i < 7; i++)
        if (s[i] == rel) return true;
    return false;
}

double snap_to_scale(double midi, int tonic, int minor) {
    if (tonic < 0) return std::round(midi);
    double best = midi, bd = 1e9;
    for (int n = (int)std::floor(midi) - 2; n <= (int)std::ceil(midi) + 2; n++) {
        if (!in_scale(((n % 12) + 12) % 12, tonic, minor)) continue;
        double d = std::fabs(n - midi);
        if (d < bd) {
            bd = d;
            best = n;
        }
    }
    return best;
}

}  // namespace

int align_take(const float *take, long n_take, long take_start, const float *ref, long n_song,
               const gv_align_params &p, float *out, gv_align_report *rep,
               const std::function<bool(float)> &progress) {
    gv_align_report R{};
    R.key_tonic = -1;
    std::fill(out, out + n_song, 0.0f);
    if (n_take < SR / 2 || n_song <= 0) {
        if (rep) *rep = R;
        return 0;
    }
    auto prog = [&](float f) { return !progress || progress(f); };

    // ---------- fitur ----------
    const long Tt = n_take / H + 1;
    const int range = 150;                         // +-1,5 dtk untuk latensi
    const int W = 80;                              // pita DTW +-0,8 dtk
    const long r0 = -(range + W + 20);             // indeks ref relatif terhadap take_start
    const long Tr = Tt + 2 * (range + W + 20);
    Features FT = mfcc_features(take, n_take, 0, Tt, H);
    Features FR = mfcc_features(ref, n_song, take_start + r0 * (long)H, Tr, H);
    if (!prog(0.1f)) return 1;

    // nada (dipakai untuk aktivitas, DTW, dan koreksi)
    PitchTrack pT = yin_track(take, n_take, PH);
    const long a0 = std::max(0L, take_start + r0 * (long)H);
    const long a1 = std::min(n_song, take_start + n_take + (range + W + 20) * (long)H);
    PitchTrack pR = yin_track(ref + a0, std::max(0L, a1 - a0), PH);
    if (!prog(0.25f)) return 1;
    // nada per frame fitur (semiton, <0 = tak bersuara)
    auto semis = [&](const PitchTrack &pt, long frames, long first_sample) {
        std::vector<float> v(frames, -1.f);
        for (long f = 0; f < frames; f++) {
            double smp = first_sample + (double)f * H;
            if (smp < 0) continue;
            bool vv = false;
            double f0 = pt.at_f0(smp, &vv);
            if (vv && f0 > 0) v[f] = (float)(69 + 12 * std::log2(f0 / 440.0));
        }
        return v;
    };
    std::vector<float> stT = semis(pT, Tt, 0);
    std::vector<float> stR = semis(pR, Tr, take_start + r0 * (long)H - a0);
    // aktivitas = bagian bernada (dilebarkan 40 ms untuk konsonan); kebal terhadap bocoran drum
    auto vact = [](const std::vector<float> &st, const std::vector<uint8_t> &en) {
        const long n = (long)st.size();
        std::vector<uint8_t> a(n, 0);
        long voiced = 0;
        for (long i = 0; i < n; i++) voiced += st[i] >= 0;
        if (voiced < 20) return en;  // tak ada nada terdeteksi: pakai energi
        for (long i = 0; i < n; i++)
            if (st[i] >= 0)
                for (long k = std::max(0L, i - 4); k <= std::min(n - 1, i + 4); k++) a[k] = 1;
        return a;
    };
    auto actT = vact(stT, activity(FT)), actR = vact(stR, activity(FR));
    normalize_mfcc(FT, actT);
    normalize_mfcc(FR, actR);

    // ---------- geser global ----------
    int d = p.auto_latency ? best_offset(FT, FR, actT, actR, stT, stR, r0, range) : 0;
    R.latency_ms = (float)(-d * 10.0);  // d<0 berarti suara di rekaman datang terlambat

    // ---------- DTW berpita ----------
    const int BW = 2 * W + 1;
    const float INF = std::numeric_limits<float>::infinity();
    std::vector<float> D((size_t)Tt * BW, INF);
    std::vector<uint8_t> bp((size_t)Tt * BW, 0);
    const int Dm = FT.dim;
    auto cost = [&](long t, long rr) -> float {  // rr indeks dalam FR
        if (rr < 0 || rr >= FR.frames()) return 2.0f;
        bool a = actT[t], b = actR[rr];
        if (!a && !b) return 0.05f;
        if (a != b) return 1.0f;
        const float *x = &FT.mfcc[t * Dm], *y = &FR.mfcc[rr * Dm];
        double sxy = 0, sxx = 0, syy = 0;
        for (int k = 0; k < Dm; k++) {
            sxy += x[k] * y[k];
            sxx += x[k] * x[k];
            syy += y[k] * y[k];
        }
        double cs = sxy / std::sqrt(sxx * syy + 1e-9);
        double on = std::fabs(std::min(10.0f, FT.onset[t]) - std::min(10.0f, FR.onset[rr])) / 10.0;
        double pt = 0.5;  // tidak diketahui
        if (stT[t] >= 0 && stR[rr] >= 0) {
            double dd = stT[t] - stR[rr];
            dd -= 12 * std::round(dd / 12);
            pt = std::min(1.0, std::fabs(dd) / 3.0);
        }
        return (float)(0.4 * (1 - cs) + 0.2 * on + 0.5 * pt);
    };
    const float pen = 0.15f;
    for (long t = 0; t < Tt; t++) {
        long cen = t + d - r0;  // indeks FR di tengah pita
        for (int j = 0; j < BW; j++) {
            long rr = cen - W + j;
            float c = cost(t, rr);
            float best;
            uint8_t b = 0;
            if (t == 0) {
                best = (j > 0 ? D[j - 1] + pen : 0.02f * std::abs(j - W));
                if (j > 0) {
                    float alt = 0.02f * std::abs(j - W);
                    if (alt < best) best = alt;
                    else b = 2;
                }
            } else {
                const float *prev = &D[(size_t)(t - 1) * BW];
                float diag = prev[j];               // (t-1, r-1)
                float up = j + 1 < BW ? prev[j + 1] + pen : INF;  // (t-1, r)
                float left = j > 0 ? D[(size_t)t * BW + j - 1] + pen : INF;  // (t, r-1)
                best = diag;
                b = 0;
                if (up < best) {
                    best = up;
                    b = 1;
                }
                if (left < best) {
                    best = left;
                    b = 2;
                }
            }
            D[(size_t)t * BW + j] = best + c;
            bp[(size_t)t * BW + j] = b;
        }
        if ((t & 1023) == 0 && !prog(0.15f + 0.35f * t / Tt)) return 1;
    }
    // jalur balik dari ujung terbaik (dekat diagonal)
    int jb = W;
    {
        float best = INF;
        for (int j = 0; j < BW; j++) {
            float v = D[(size_t)(Tt - 1) * BW + j] + 0.02f * std::abs(j - W);
            if (v < best) {
                best = v;
                jb = j;
            }
        }
    }
    std::vector<double> rsum(Tt, 0.0), rcnt(Tt, 0.0);
    {
        long t = Tt - 1;
        int j = jb;
        while (t >= 0) {
            long rr = t + d - W + j;  // posisi ref dalam satuan frame relatif take_start
            rsum[t] += rr;
            rcnt[t] += 1;
            uint8_t b = bp[(size_t)t * BW + j];
            if (t == 0 && b != 2) break;
            if (b == 0) {
                t--;
            } else if (b == 1) {
                t--;
                j++;
            } else {
                j--;
                if (j < 0) break;
            }
        }
    }
    // deviasi terhadap diagonal (dalam frame)
    std::vector<double> dev(Tt, 0.0);
    std::vector<uint8_t> valid(Tt, 0);
    for (long t = 0; t < Tt; t++)
        if (rcnt[t] > 0 && actT[t]) {
            dev[t] = rsum[t] / rcnt[t] - (t + d);
            valid[t] = 1;
        }
    // median 9 lalu interpolasi di bagian diam, lalu haluskan (gauss ~60 ms)
    {
        std::vector<double> m = dev;
        for (long t = 0; t < Tt; t++) {
            if (!valid[t]) continue;
            double w[9];
            int c = 0;
            for (long k = t - 4; k <= t + 4; k++)
                if (k >= 0 && k < Tt && valid[k]) w[c++] = dev[k];
            std::sort(w, w + c);
            m[t] = w[c / 2];
        }
        long last = -1;
        for (long t = 0; t < Tt; t++) {
            if (!valid[t]) continue;
            if (last < 0)
                for (long k = 0; k < t; k++) m[k] = m[t];
            else
                for (long k = last + 1; k < t; k++) m[k] = m[last] + (m[t] - m[last]) * (k - last) / (double)(t - last);
            last = t;
        }
        if (last < 0)
            std::fill(m.begin(), m.end(), 0.0);
        else
            for (long k = last + 1; k < Tt; k++) m[k] = m[last];
        const int G = 6;
        std::vector<double> g(2 * 3 * G + 1);
        double gs = 0;
        for (int i = -3 * G; i <= 3 * G; i++) gs += g[i + 3 * G] = std::exp(-0.5 * (i * i) / (G * G));
        for (long t = 0; t < Tt; t++) {
            double acc = 0;
            for (int i = -3 * G; i <= 3 * G; i++) {
                long k = std::clamp<long>(t + i, 0, Tt - 1);
                acc += g[i + 3 * G] * m[k];
            }
            dev[t] = acc / gs;
        }
    }
    // peta: frame take t -> posisi lagu (sampel) = take_start + H*(t + d + s*dev)
    const double s = std::clamp((double)p.time_strength, 0.0, 1.0);
    std::vector<double> map(Tt);
    double sumdev = 0, maxdev = 0;
    long cntdev = 0;
    for (long t = 0; t < Tt; t++) {
        double m = t + d + s * dev[t];
        if (t > 0) m = std::max(m, map[t - 1] + 0.25);  // monoton, kecepatan >= 0,25x
        if (t > 0) m = std::min(m, map[t - 1] + 4.0);   // <= 4x
        map[t] = m;
        if (actT[t]) {
            sumdev += std::fabs(s * dev[t]);
            maxdev = std::max(maxdev, std::fabs(s * dev[t]));
            cntdev++;
        }
    }
    R.mean_time_shift_ms = cntdev ? (float)(sumdev / cntdev * 10.0) : 0;
    R.max_time_shift_ms = (float)(maxdev * 10.0);
    auto fwd = [&](double u) {  // sampel take -> sampel lagu
        double k = u / H;
        long i = (long)std::floor(k);
        if (i < 0) return take_start + H * (map[0] + k);
        if (i >= Tt - 1) return take_start + H * (map[Tt - 1] + (k - (Tt - 1)));
        double fr = k - i;
        return take_start + H * (map[i] * (1 - fr) + map[i + 1] * fr);
    };
    auto inv = [&](double tau) {  // sampel lagu -> sampel take
        double m = (tau - take_start) / H;
        if (m <= map[0]) return (m - map[0]) * H;
        if (m >= map[Tt - 1]) return ((Tt - 1) + (m - map[Tt - 1])) * (double)H;
        long i = std::upper_bound(map.begin(), map.end(), m) - map.begin() - 1;
        double fr = (m - map[i]) / std::max(1e-9, map[i + 1] - map[i]);
        return (i + fr) * (double)H;
    };
    if (!prog(0.55f)) return 1;

    // ---------- nada ----------
    int tonic = -1, minor = 0;
    detect_key(pR, &tonic, &minor);
    if (tonic < 0) detect_key(pT, &tonic, &minor);
    R.key_tonic = tonic;
    R.key_minor = minor;
    if (!prog(0.7f)) return 1;

    const double out0 = std::max(0.0, fwd(0)), out1 = std::min((double)n_song, fwd((double)n_take));
    const long q0 = (long)std::floor(out0 / PH), q1 = (long)std::ceil(out1 / PH) + 1;
    std::vector<double> shift(std::max(0L, q1 - q0), 0.0);  // semiton per frame keluaran
    std::vector<float> beforeOff;
    double sumAbs = 0;
    long cntV = 0;
    {
        const double ps = std::clamp((double)p.pitch_strength, 0.0, 1.0);
        const double tc = std::max(1.0, (double)p.retune_ms) / (1000.0 * PH / SR);  // dalam frame
        const double alpha = 1.0 - std::exp(-1.0 / tc);
        double cur = 0;
        bool wasV = false;
        for (long q = q0; q < q1; q++) {
            double tau = (double)q * PH;
            double u = inv(tau);
            bool vu = false;
            double fu = (u >= 0 && u < n_take) ? pT.at_f0(u, &vu) : 0;
            double target = 0;
            bool has = false;
            if (vu && fu > 0) {
                double mu = 69 + 12 * std::log2(fu / 440.0);
                bool vr = false;
                double fr = (tau - a0 >= 0) ? pR.at_f0(tau - a0, &vr) : 0;
                if (vr && fr > 0) {
                    double dd = 12 * std::log2(fr / fu);
                    dd -= 12 * std::round(dd / 12);
                    beforeOff.push_back((float)std::fabs(dd * 100));
                }
                // Ikuti melodi asli hanya bila nada vokal asli jelas (periodik) dan dekat (<= 2,5 semiton);
                // selain itu (mis. bocoran musik/harmoni) pakai not terdekat di nada dasar lagu.
                bool clear = false;
                double dmel = 0;
                if (vr && fr > 0) {
                    long qi = (long)std::lround((tau - a0) / PH);
                    float ap = (qi >= 0 && qi < (long)pR.aperiod.size()) ? pR.aperiod[qi] : 1.f;
                    dmel = 12 * std::log2(fr / fu);
                    dmel -= 12 * std::round(dmel / 12);
                    clear = ap < 0.18f && std::fabs(dmel) <= 2.5;
                }
                if (p.pitch_mode == GV_PITCH_MELODY && clear) {
                    target = dmel;
                    has = true;
                } else if (p.pitch_mode == GV_PITCH_MELODY || p.pitch_mode == GV_PITCH_SCALE) {
                    target = snap_to_scale(mu, tonic, minor) - mu;
                    has = true;
                }
            }
            double want = has ? ps * target : 0;
            if (vu && !wasV)
                cur = want;  // awal not: langsung
            else
                cur += alpha * (want - cur);
            wasV = vu;
            shift[q - q0] = vu ? cur : 0;
            if (vu) {
                sumAbs += std::fabs(shift[q - q0]);
                cntV++;
            }
        }
    }
    R.mean_pitch_shift_cents = cntV ? (float)(sumAbs / cntV * 100) : 0;
    if (!beforeOff.empty()) {
        std::nth_element(beforeOff.begin(), beforeOff.begin() + beforeOff.size() / 2, beforeOff.end());
        R.before_offkey_cents = beforeOff[beforeOff.size() / 2];
    }
    {
        long v = 0;
        for (auto x : pT.voiced) v += x;
        R.voiced_fraction = pT.voiced.empty() ? 0 : (float)v / pT.voiced.size();
    }

    // ---------- tanda nada (pitch marks) ----------
    std::vector<float> lp = zero_phase_lowpass(take, n_take, 900.0);
    std::vector<Mark> marks;
    {
        double pos = 0;
        bool prevV = false;
        while (pos < n_take) {
            bool v = false;
            double f = pT.at_f0(pos, &v);
            if (v && f > 0) {
                int P = std::clamp((int)std::lround(SR / f), 40, 700);
                long lo, hi;
                if (prevV) {
                    lo = (long)(pos - P / 4);
                    hi = (long)(pos + P / 4);
                } else {
                    lo = (long)pos;
                    hi = (long)pos + P;
                }
                if (!marks.empty()) lo = std::max(lo, (long)(marks.back().pos + marks.back().P / 2));
                lo = std::max(0L, lo);
                hi = std::min(n_take - 1, hi);
                long bi = lo;
                float bv = -1e9f;
                for (long i = lo; i <= hi; i++)
                    if (lp[i] > bv) {
                        bv = lp[i];
                        bi = i;
                    }
                if (hi < lo) bi = (long)pos;
                marks.push_back({(double)bi, P, true});
                pos = bi + P;
                prevV = true;
            } else {
                marks.push_back({pos, PH, false});
                pos += PH;
                prevV = false;
            }
        }
        // periode = jarak ke tanda berikutnya untuk tanda bersuara
        for (size_t i = 0; i + 1 < marks.size(); i++)
            if (marks[i].voiced && marks[i + 1].voiced)
                marks[i].P = std::clamp((int)std::lround(marks[i + 1].pos - marks[i].pos), 40, 700);
    }
    if (!prog(0.8f)) return 1;

    // ---------- PSOLA ----------
    std::vector<double> acc(n_song, 0.0), wsum(n_song, 0.0);
    {
        std::vector<double> mpos(marks.size());
        for (size_t i = 0; i < marks.size(); i++) mpos[i] = marks[i].pos;
        double tau = out0;
        while (tau < out1) {
            double u = inv(tau);
            if (u < 0) {
                tau += 1;
                continue;
            }
            if (u >= n_take) break;
            size_t i = std::lower_bound(mpos.begin(), mpos.end(), u) - mpos.begin();
            if (i >= marks.size()) i = marks.size() - 1;
            if (i > 0 && std::fabs(mpos[i - 1] - u) < std::fabs(mpos[i] - u)) i--;
            const Mark &mk = marks[i];
            const int Pa = mk.P;
            double beta = 1.0;
            if (mk.voiced) {
                long qi = (long)std::floor(tau / PH) - q0;
                if (qi >= 0 && qi < (long)shift.size()) beta = std::pow(2.0, shift[qi] / 12.0);
            }
            const double Ps = Pa / beta;
            const long c = (long)std::lround(tau);
            const long m = (long)std::lround(mk.pos);
            for (int k = -Pa; k <= Pa; k++) {
                long src = m + k, dst = c + k;
                if (src < 0 || src >= n_take || dst < 0 || dst >= n_song) continue;
                double w = 0.5 + 0.5 * std::cos(M_PI * k / Pa);
                acc[dst] += w * take[src];
                wsum[dst] += w;
            }
            tau += std::max(20.0, Ps);
        }
    }
    for (long i = 0; i < n_song; i++)
        if (wsum[i] > 0) out[i] = (float)(acc[i] / std::max(wsum[i], 0.25));
    if (!prog(0.92f)) return 1;

    // ---------- peredam derau (ekspander) ----------
    const long o0 = (long)out0, o1 = std::min(n_song, (long)std::ceil(out1));
    if (p.gate > 0 && o1 > o0) {
        std::vector<float> env(o1 - o0);
        double e = 0;
        const double at = std::exp(-1.0 / (0.005 * SR)), rl = std::exp(-1.0 / (0.08 * SR));
        for (long i = o0; i < o1; i++) {
            double x = std::fabs(out[i]);
            e = x > e ? at * e + (1 - at) * x : rl * e + (1 - rl) * x;
            env[i - o0] = (float)e;
        }
        std::vector<float> sorted = env;
        double p95 = percentile(sorted, 0.95);
        double thr = p95 * std::pow(10.0, -38.0 / 20.0);
        double g = 1;
        const double ga = std::exp(-1.0 / (0.002 * SR)), gr = std::exp(-1.0 / (0.05 * SR));
        const double depth = std::clamp((double)p.gate, 0.0, 1.0);
        for (long i = o0; i < o1; i++) {
            double en = env[i - o0];
            double target = en >= thr ? 1.0 : std::pow(std::max(en, 1e-9) / thr, 2.0);
            target = 1 - depth * (1 - target);
            g = target > g ? ga * g + (1 - ga) * target : gr * g + (1 - gr) * target;
            out[i] = (float)(out[i] * g);
        }
    }

    // ---------- samakan kekerasan suara ----------
    if (p.match_level && o1 > o0) {
        double so = 0, sr2 = 0;
        long c = 0;
        for (long i = o0; i < o1; i += 64) {
            long q = (i - a0) / PH;
            bool vr = q >= 0 && q < (long)pR.voiced.size() && pR.voiced[q];
            if (!vr) continue;
            so += (double)out[i] * out[i];
            sr2 += (double)ref[i] * ref[i];
            c++;
        }
        if (c > 100 && so > 1e-12 && sr2 > 1e-12) {
            double gdb = 10 * std::log10(sr2 / so);
            gdb = std::clamp(gdb, -20.0, 30.0);
            double g = std::pow(10.0, gdb / 20.0);
            for (long i = o0; i < o1; i++) out[i] = (float)(out[i] * g);
            R.gain_db = (float)gdb;
        }
    }
    // pengaman puncak
    float pk = 0;
    for (long i = o0; i < o1; i++) pk = std::max(pk, std::fabs(out[i]));
    if (pk > 0.98f)
        for (long i = o0; i < o1; i++) out[i] *= 0.98f / pk;
    if (rep) *rep = R;
    prog(1.0f);
    return 0;
}
}  // namespace gv
