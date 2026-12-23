#include "gv_engine.h"

#include <cstdio>
#include <cstring>
#include <exception>
#include <functional>
#include <memory>
#include <string>

#include "separator.hpp"

namespace gv {
int align_take(const float *take, long n_take, long take_start, const float *ref, long n_song,
               const gv_align_params &p, float *out, gv_align_report *rep,
               const std::function<bool(float)> &progress);
}

struct gv_separator {
    std::unique_ptr<gv::Separator> s;
    std::string path;
    int threads = 0;
};

static void set_err(char *err, int len, const char *msg) {
    if (err && len > 0) {
        std::snprintf(err, (size_t)len, "%s", msg);
    }
}

extern "C" {
const char *gv_version(void) { return "1.0.0"; }

gv_separator *gv_separator_create(const char *model_path, int threads, char *err, int errlen) {
    return gv_separator_create_ex(model_path, threads, 0, err, errlen);
}

int gv_separator_accelerated(gv_separator *s) { return s && s->s->accelerated() ? 1 : 0; }

gv_separator *gv_separator_create_ex(const char *model_path, int threads, int accel, char *err, int errlen) {
    try {
        auto *h = new gv_separator;
        h->path = model_path;
        h->threads = threads;
        h->s.reset(new gv::Separator(model_path, threads, accel != 0));
        return h;
    } catch (const std::exception &e) {
        set_err(err, errlen, e.what());
    } catch (...) {
        set_err(err, errlen, "galat tak dikenal saat memuat model");
    }
    return nullptr;
}

void gv_separator_destroy(gv_separator *s) { delete s; }

int gv_separate(gv_separator *s, const float *left, const float *right, long long n, float *vl, float *vr,
                int quality, gv_progress_fn cb, void *user, char *err, int errlen) {
    if (!s) {
        set_err(err, errlen, "model belum dimuat");
        return -1;
    }
    try {
        bool ok;
        try {
            ok = s->s->separate(left, right, (long)n, vl, vr, quality, [&](float f) { return !(cb && cb(user, f)); });
        } catch (const std::exception &) {
            if (!s->s->accelerated()) throw;
            // akselerasi gagal saat berjalan: ulangi di CPU
            s->s->disable_acceleration(s->path, s->threads);
            ok = s->s->separate(left, right, (long)n, vl, vr, quality, [&](float f) { return !(cb && cb(user, f)); });
        }
        return ok ? 0 : 1;
    } catch (const std::exception &e) {
        set_err(err, errlen, e.what());
    } catch (...) {
        set_err(err, errlen, "galat tak dikenal saat memisahkan");
    }
    return -1;
}

void gv_default_params(gv_align_params *p) {
    p->time_strength = 0.8f;
    p->pitch_strength = 0.7f;
    p->pitch_mode = GV_PITCH_MELODY;
    p->retune_ms = 60.0f;
    p->match_level = 1;
    p->gate = 0.6f;
    p->auto_latency = 1;
}

int gv_align(const float *take, long long n_take, long long take_start, const float *ref, long long n_song,
             const gv_align_params *p, float *out, gv_align_report *rep, gv_progress_fn cb, void *user) {
    gv_align_params def;
    gv_default_params(&def);
    try {
        return gv::align_take(take, (long)n_take, (long)take_start, ref, (long)n_song, p ? *p : def, out, rep,
                              [&](float f) { return !(cb && cb(user, f)); });
    } catch (...) {
        return -1;
    }
}
}
