#include "gv_mp3.h"

#include <lame/lame.h>
#include <stdio.h>
#include <stdlib.h>

const char *gv_mp3_lame_version(void) { return get_lame_version(); }

int gv_mp3_encode(const float *left, const float *right, long long n, int sample_rate, int kbps,
                  const char *path, gv_mp3_progress_fn cb, void *user) {
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    lame_t gf = lame_init();
    if (!gf) {
        fclose(f);
        return -2;
    }
    lame_set_in_samplerate(gf, sample_rate);
    lame_set_out_samplerate(gf, sample_rate);
    lame_set_num_channels(gf, 2);
    lame_set_mode(gf, JOINT_STEREO);
    lame_set_VBR(gf, vbr_off);
    lame_set_brate(gf, kbps);
    lame_set_quality(gf, 2);
    lame_set_bWriteVbrTag(gf, 1); /* tag Info: durasi & pemutaran tanpa jeda */
    if (lame_init_params(gf) < 0) {
        lame_close(gf);
        fclose(f);
        return -3;
    }
    const int chunk = 8192;
    const int bufsize = (int)(1.25 * chunk + 7200);
    unsigned char *buf = (unsigned char *)malloc((size_t)bufsize);
    int rc = 0;
    for (long long off = 0; off < n; off += chunk) {
        int m = (int)((n - off) < chunk ? (n - off) : chunk);
        int w = lame_encode_buffer_ieee_float(gf, left + off, right + off, m, buf, bufsize);
        if (w < 0) {
            rc = -4;
            break;
        }
        if (w > 0 && fwrite(buf, 1, (size_t)w, f) != (size_t)w) {
            rc = -5;
            break;
        }
        if (cb && cb(user, (float)(off + m) / (float)(n > 0 ? n : 1))) {
            rc = 1;
            break;
        }
    }
    if (rc == 0) {
        int w = lame_encode_flush(gf, buf, bufsize);
        if (w > 0 && fwrite(buf, 1, (size_t)w, f) != (size_t)w) rc = -5;
        if (rc == 0) lame_mp3_tags_fid(gf, f);
    }
    free(buf);
    lame_close(gf);
    if (fclose(f) != 0 && rc == 0) rc = -6;
    return rc;
}
