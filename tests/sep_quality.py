"""Kualitas pemisahan pada lagu uji buatan: SI-SDR vokal hasil vs vokal sebenarnya di dalam campuran."""
import os
import sys
import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from synth import melody, render_vocal, backing  # noqa: E402
from wavio import read_wav  # noqa: E402

est, _ = read_wav(sys.argv[1])
notes = melody(20.0, 1)
voc = render_vocal(notes, 20.0, seed=1)
bk = backing(20.0)
mix = bk + 0.6 * voc[None]
k = 0.8 / np.max(np.abs(mix))
true_voc = (0.6 * k * voc)[None].repeat(2, 0)
n = min(est.shape[1], true_voc.shape[1])
e, t = est[:, :n].ravel().astype(np.float64), true_voc[:, :n].ravel().astype(np.float64)
a = np.dot(e, t) / np.dot(t, t)
sisdr = 10 * np.log10(np.sum((a * t) ** 2) / np.sum((e - a * t) ** 2))
print(f"Kualitas pemisahan pada lagu buatan: SI-SDR vokal {sisdr:.1f} dB, skala {a:.2f}")
