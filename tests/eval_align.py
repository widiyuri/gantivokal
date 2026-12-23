"""Menilai hasil penyelarasan: ketepatan waktu tiap not dan ketepatan nadanya.

pakai: python eval_align.py truth.json ref_vocal.wav sebelum.wav sesudah.wav [--octave]
Keluar dengan kode 1 bila hasil tidak memenuhi ambang.
"""
import json
import sys
import os
import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from wavio import read_wav  # noqa: E402

SR = 44100


def env_db(x, hop=220, win=882):
    n = len(x) // hop
    e = np.empty(n)
    for i in range(n):
        s = x[i * hop: i * hop + win]
        e[i] = 10 * np.log10(np.mean(s * s) + 1e-10) if len(s) else -100
    return np.maximum(e, np.max(e) - 50)


def lag_at(ref_env, out_env, t, hop=220):
    c = int(t * SR / hop)
    w0, w1 = c - 40, c + 80
    if w0 < 0 or w1 >= len(ref_env):
        return None
    a = ref_env[w0:w1] - ref_env[w0:w1].mean()
    best, bl = -1e9, 0
    for lag in range(-60, 61):
        if w0 + lag < 0 or w1 + lag >= len(out_env):
            continue
        b = out_env[w0 + lag:w1 + lag]
        b = b - b.mean()
        s = float(np.dot(a, b) / (np.linalg.norm(a) * np.linalg.norm(b) + 1e-9))
        if s > best:
            best, bl = s, lag
    return bl * hop / SR * 1000.0


def yin_f0(x, fmin=70, fmax=1000):
    W = 1024
    tmax = int(SR / fmin)
    tmin = int(SR / fmax)
    if len(x) < W + tmax:
        return None
    d = np.array([np.sum((x[:W] - x[t:t + W]) ** 2) for t in range(tmax)])
    cm = np.ones_like(d)
    cs = np.cumsum(d[1:])
    cm[1:] = d[1:] * np.arange(1, tmax) / np.maximum(cs, 1e-12)
    cand = np.where(cm[tmin:] < 0.15)[0]
    if len(cand) == 0:
        return None
    t = cand[0] + tmin
    while t + 1 < tmax and cm[t + 1] < cm[t]:
        t += 1
    a, b, c = cm[t - 1], cm[t], cm[t + 1]
    den = a - 2 * b + c
    tau = t + (0.5 * (a - c) / den if abs(den) > 1e-12 else 0)
    return SR / tau


def note_pitch_err(x, nt, octave=False):
    ests = []
    for frac in (0.35, 0.45, 0.55, 0.65):
        s = int((nt['start'] + nt['dur'] * frac) * SR)
        f = yin_f0(x[s:s + 2400])
        if f:
            ests.append(69 + 12 * np.log2(f / 440.0))
    if len(ests) < 2:
        return None
    m = float(np.median(ests))
    d = (m - nt['midi']) * 100
    if octave:
        d = d - 1200 * round(d / 1200)
    return d


def main():
    truth = json.load(open(sys.argv[1]))
    octave = '--octave' in sys.argv
    ref, _ = read_wav(sys.argv[2])
    before, _ = read_wav(sys.argv[3])
    after, _ = read_wav(sys.argv[4])
    ref, before, after = ref.mean(0), before.mean(0), after.mean(0)
    re_, be, ae = env_db(ref), env_db(before), env_db(after)
    lb, la, pb, pa = [], [], [], []
    for nt in truth['notes']:
        x = lag_at(re_, be, nt['start'])
        y = lag_at(re_, ae, nt['start'])
        if x is not None and y is not None:
            lb.append(abs(x))
            la.append(abs(y))
        q = note_pitch_err(after, nt, octave)
        if q is not None:
            pa.append(abs(q))
    for tn in truth['take_notes']:
        q = note_pitch_err(before, tn, octave)
        if q is not None:
            pb.append(abs(q - tn['cent']) if False else abs(q))
    res = dict(timing_before_ms=float(np.median(lb)), timing_after_ms=float(np.median(la)),
               timing_after_p90_ms=float(np.percentile(la, 90)),
               pitch_before_cents=float(np.median(pb)) if pb else None,
               pitch_after_cents=float(np.median(pa)) if pa else None,
               pitch_after_p90_cents=float(np.percentile(pa, 90)) if pa else None,
               notes_timed=len(la), notes_pitched=len(pa))
    print(json.dumps(res, indent=1))
    limits = dict(timing_after_ms=30, pitch_after_cents=20)
    if '--no-pitch' in sys.argv:
        limits.pop('pitch_after_cents')
    ok = all(res[k] is not None and res[k] <= v for k, v in limits.items())
    print('LULUS' if ok else 'GAGAL')
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
