"""Uji dengan rekaman nyata bebas hak cipta (domain publik):
"Ain't We Got Fun" - Billy Jones (1921), Wikimedia Commons.

Membuat:
  real/mix.wav           potongan 60 dtk lagu asli (44,1 kHz stereo)
  real/take.wav          "rekaman pengguna" buatan: vokal hasil Demucs yang digeser 150 ms,
                         dipotong per 4 dtk dan di-resample (nada +-25..60 sen, tempo ikut berubah),
                         jadi timbre/nada/waktunya berbeda dari aslinya.
Berkas lagu tidak disimpan di repo; diunduh saat CI.
"""
import json
import os
import sys

import numpy as np
import torch
from scipy.signal import resample_poly

sys.path.insert(0, os.path.dirname(__file__))
from wavio import read_wav, write_wav  # noqa: E402


def main(song_wav, weights, out):
    from demucs.states import load_model
    from demucs.apply import apply_model
    os.makedirs(out, exist_ok=True)
    import soundfile as sf
    from math import gcd
    data, sr = sf.read(song_wav, dtype='float32', always_2d=True)
    wav = data.T
    if sr != 44100:
        g = gcd(44100, sr)
        wav = resample_poly(wav, 44100 // g, sr // g, axis=1).astype(np.float32)
        sr = 44100
    print('lagu', wav.shape, 'detik', wav.shape[1] / sr)
    if wav.shape[0] == 1:
        wav = np.repeat(wav, 2, 0)
    seg = wav[:, : 60 * sr].astype(np.float32)
    write_wav(os.path.join(out, 'mix.wav'), seg)
    model = load_model(torch.load(weights, map_location='cpu', weights_only=False)).eval()
    x = torch.from_numpy(seg)
    ref = x.mean(0)
    m, s = ref.mean(), ref.std()
    with torch.no_grad():
        o = apply_model(model, ((x - m) / s)[None], shifts=0, split=True, overlap=0.25, progress=False)[0]
    voc = (o[model.sources.index('vocals')] * s + m).numpy()
    write_wav(os.path.join(out, 'vocal_demucs.wav'), voc)
    v = voc.mean(0)
    rng = np.random.default_rng(5)
    chunk = 4 * sr
    parts, plan = [], []
    for i, st in enumerate(range(0, len(v), chunk)):
        c = v[st:st + chunk]
        cents = float(rng.choice([-1, 1]) * rng.uniform(25, 60))
        # resample: nada naik `cents`, durasi memendek dengan rasio yang sama
        up, down = 1000, int(round(1000 * 2 ** (cents / 1200)))
        parts.append(resample_poly(c, up, down))
        plan.append(dict(start=st / sr, cents=cents))
    take = np.concatenate(parts)
    take = np.concatenate([np.zeros(int(0.15 * sr)), take])  # jeda 150 ms
    take = 0.7 * take + 0.002 * rng.standard_normal(len(take))
    write_wav(os.path.join(out, 'take.wav'), take.astype(np.float32))
    json.dump(dict(plan=plan, latency=0.15), open(os.path.join(out, 'plan.json'), 'w'), indent=1)
    print('rekaman nyata siap', seg.shape, len(take) / sr)


if __name__ == '__main__':
    main(*sys.argv[1:4])
