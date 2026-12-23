/* Ganti Vokal - mesin audio (C API).
 * Semua audio: float32, 44.100 Hz.
 */
#ifndef GV_ENGINE_H
#define GV_ENGINE_H
#ifdef __cplusplus
extern "C" {
#endif

#define GV_SAMPLE_RATE 44100

/* Mengembalikan nilai bukan-nol untuk membatalkan proses. fraction 0..1 */
typedef int (*gv_progress_fn)(void *user, float fraction);

typedef struct gv_separator gv_separator;

const char *gv_version(void);

/* Memuat model ONNX pemisah vokal. NULL jika gagal (pesan di err). */
gv_separator *gv_separator_create(const char *model_path, int threads, char *err, int errlen);
/* accel = 1: coba Core ML (GPU/Neural Engine) di macOS, otomatis kembali ke CPU bila gagal. */
gv_separator *gv_separator_create_ex(const char *model_path, int threads, int accel, char *err, int errlen);
int gv_separator_accelerated(gv_separator *s);
void gv_separator_destroy(gv_separator *s);

/* Memisahkan vokal dari lagu stereo (n sampel per kanal).
 * Keluaran: vokal kiri/kanan (n sampel). Musik = campuran - vokal.
 * quality: 0 = standar (1x), 1 = tinggi (rata-rata 2 pergeseran, 2x lebih lama).
 * Hasil: 0 berhasil, 1 dibatalkan, -1 galat. */
int gv_separate(gv_separator *s, const float *left, const float *right, long long n,
                float *vocal_left, float *vocal_right, int quality,
                gv_progress_fn cb, void *user, char *err, int errlen);

enum { GV_PITCH_OFF = 0, GV_PITCH_MELODY = 1, GV_PITCH_SCALE = 2 };

typedef struct {
    float time_strength;  /* 0..1  penyelarasan waktu ke vokal asli */
    float pitch_strength; /* 0..1  koreksi nada */
    int pitch_mode;       /* GV_PITCH_* */
    float retune_ms;      /* kecepatan koreksi nada; kecil = cepat (efek robot) */
    int match_level;      /* 1: samakan kekerasan suara dengan vokal asli */
    float gate;           /* 0..1 peredam derau saat tidak bernyanyi */
    int auto_latency;     /* 1: geser rekaman otomatis untuk menghapus jeda/latensi */
} gv_align_params;

typedef struct {
    float latency_ms;              /* geseran awal rekaman yang ditemukan (+ = rekaman terlambat) */
    float mean_time_shift_ms;      /* rata-rata koreksi waktu per bagian */
    float max_time_shift_ms;
    float mean_pitch_shift_cents;  /* rata-rata koreksi nada yang diberikan */
    float before_offkey_cents;     /* median selisih nada terhadap vokal asli sebelum koreksi */
    int key_tonic;                 /* 0=C .. 11=B, -1 tak diketahui */
    int key_minor;
    float gain_db;                 /* penguatan untuk menyamakan kekerasan */
    float voiced_fraction;         /* porsi rekaman yang berisi nyanyian */
} gv_align_report;

void gv_default_params(gv_align_params *p);

/* take     : rekaman mono pengguna (n_take sampel), dimulai kira-kira pada sampel lagu take_start.
 * ref      : vokal asli hasil pemisahan, mono, sepanjang lagu (n_song).
 * out      : penampung n_song sampel, diisi vokal pengguna yang sudah diselaraskan (di luar rekaman = 0).
 * Hasil: 0 berhasil, 1 dibatalkan, -1 galat. */
int gv_align(const float *take, long long n_take, long long take_start,
             const float *ref, long long n_song, const gv_align_params *p,
             float *out, gv_align_report *rep, gv_progress_fn cb, void *user);

#ifdef __cplusplus
}
#endif
#endif
