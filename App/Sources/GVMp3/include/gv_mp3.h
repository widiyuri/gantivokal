#ifndef GV_MP3_H
#define GV_MP3_H
#ifdef __cplusplus
extern "C" {
#endif
/* Menyandikan stereo float (-1..1) ke MP3 CBR memakai LAME. 0 = berhasil. */
typedef int (*gv_mp3_progress_fn)(void *user, float fraction);
int gv_mp3_encode(const float *left, const float *right, long long n, int sample_rate, int kbps,
                  const char *path, gv_mp3_progress_fn cb, void *user);
const char *gv_mp3_lame_version(void);
#ifdef __cplusplus
}
#endif
#endif
