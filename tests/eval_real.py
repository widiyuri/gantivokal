"""Menilai penyelarasan pada rekaman nyata: selisih nada & waktu terhadap vokal acuan.
pakai: python eval_real.py acuan_vokal.wav take.wav hasil.wav"""
import json
import os
import sys
import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from wavio import read_wav  # noqa: E402
from eval_align import env_db, yin_f0  # noqa: E402

SR = 44100


def pitch_track(x, hop=441 * 2):
    out = []
    for s in range(0, len(x) - 3000, hop):
        f = yin_f0(x[s:s + 2400], fmin=80, fmax=900)
        out.append(69 + 12 * np.log2(f / 440) if f else np.nan)
    return np.array(out)


def lags(ref, est, win=1.0):
    re_, ee = env_db(ref), env_db(est)
    out = []
    step = int(win * SR / 220)
    for c in range(step, min(len(re_), len(ee)) - 2 * step, step):
        a = re_[c:c + step] - re_[c:c + step].mean()
        if np.std(re_[c:c + step]) < 3:
            continue
        best, bl = -1e9, 0
        for lag in range(-80, 81):
            b = ee[c + lag:c + lag + step]
            if len(b) < step:
                continue
            b = b - b.mean()
            sc = float(np.dot(a, b) / (np.linalg.norm(a) * np.linalg.norm(b) + 1e-9))
            if sc > best:
                best, bl = sc, lag
        out.append(abs(bl) * 220 / SR * 1000)
    return np.array(out)


def pitch_err(ref, est):
    pr, pe = pitch_track(ref), pitch_track(est)
    n = min(len(pr), len(pe))
    d = pe[:n] - pr[:n]
    d = d[~np.isnan(d)]
    d = d - 12 * np.round(d / 12)
    return np.abs(d) * 100, n


ref = read_wav(sys.argv[1])[0].mean(0)
take = read_wav(sys.argv[2])[0].mean(0)
out = read_wav(sys.argv[3])[0].mean(0)
n = min(len(ref), len(take), len(out))
ref, take, out = ref[:n], take[:n], out[:n]
lb, la = lags(ref, take), lags(ref, out)
pb, _ = pitch_err(ref, take)
pa, _ = pitch_err(ref, out)
res = dict(timing_before_ms=float(np.median(lb)), timing_after_ms=float(np.median(la)),
           pitch_before_cents=float(np.median(pb)), pitch_after_cents=float(np.median(pa)),
           pitch_frames=int(len(pa)), timing_windows=int(len(la)))
print(json.dumps(res, indent=1))
ok = res['timing_after_ms'] < 40 and res['pitch_after_cents'] < 25 and res['timing_after_ms'] < res['timing_before_ms']
print('LULUS' if ok else 'GAGAL')
sys.exit(0 if ok else 1)
