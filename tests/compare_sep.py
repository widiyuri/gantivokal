"""Bandingkan vokal hasil mesin C++ dengan vokal hasil Demucs asli (PyTorch).
pakai: python compare_sep.py acuan.wav hasil.wav [min_sdr_db]"""
import sys
import os
import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from wavio import read_wav  # noqa: E402

ref, _ = read_wav(sys.argv[1])
est, _ = read_wav(sys.argv[2])
n = min(ref.shape[1], est.shape[1])
ref, est = ref[:, :n].astype(np.float64), est[:, :n].astype(np.float64)
sdr = 10 * np.log10(np.sum(ref ** 2) / (np.sum((ref - est) ** 2) + 1e-20))
print(f"Kesamaan dengan Demucs asli (SDR): {sdr:.1f} dB")
need = float(sys.argv[3]) if len(sys.argv) > 3 else 40.0
print('LULUS' if sdr >= need else 'GAGAL')
sys.exit(0 if sdr >= need else 1)
