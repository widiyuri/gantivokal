# Ganti Vokal

Aplikasi macOS untuk mengganti vokal sebuah lagu dengan suaramu sendiri:

1. **Pisahkan** vokal dan musik dengan AI (HTDemucs, offline di Mac).
2. **Rekam** suaramu sambil mendengarkan musik.
3. **Selaraskan otomatis**: jeda rekaman dihapus, waktu tiap bagian digeser mengikuti vokal asli (DTW),
   nada dibetulkan ke melodi asli atau nada dasar lagu (TD-PSOLA, formant terjaga), keras suara disamakan.
4. **Simpan** lagu baru, musik saja (karaoke), vokal asli, atau suaramu saja (M4A/WAV).

## Struktur

| Folder | Isi |
|---|---|
| `Engine/` | Mesin audio C++17: STFT Demucs, pemisahan via ONNX Runtime, YIN, MFCC, DTW, PSOLA. C API di `include/gv_engine.h`. |
| `Engine/tools/gvcli.cpp` | Alat baris perintah untuk menguji mesin tanpa antarmuka. |
| `App/Sources/GantiVokal/` | Aplikasi SwiftUI + AVAudioEngine (rekam, mixer, ekspor offline). |
| `model/export_onnx.py` | Ekspor HTDemucs (vokal) ke ONNX + data acuan untuk pengujian. |
| `tests/` | Lagu & "vokal" buatan (tanpa lagu berhak cipta) dan skrip penilaian. |

## Build

Semua dibangun di GitHub Actions (`.github/workflows/build.yml`):
model diekspor di Linux, mesin diuji di Linux dan macOS, aplikasi dibangun dan diuji di macOS,
lalu DMG diterbitkan di Releases saat ada push ke `main`.

Lokal (Mac Apple silicon): siapkan model dengan `model/export_onnx.py`, lalu
`GV_MODEL=path/htdemucs_vocals.onnx ./scripts/build-app.sh && ./scripts/make-dmg.sh`.

## Pengujian otomatis

- Tahap STFT/iSTFT dan satu segmen model dibandingkan dengan PyTorch Demucs (galat relatif < 1e-4 / 2e-3).
- Pemisahan seluruh lagu uji dibandingkan dengan Demucs asli (SDR ≥ 35 dB).
- Penyelarasan diuji dengan rekaman buatan yang meleset waktu (±180 ms, jeda 150 ms) dan nadanya (25–70 sen),
  termasuk rekaman satu oktaf lebih rendah.
- `GantiVokal --selftest` menguji model, penyelarasan, dan ekspor M4A/WAV di dalam aplikasi.

Lisensi pihak ketiga: lihat `THIRD_PARTY_NOTICES.txt`.
