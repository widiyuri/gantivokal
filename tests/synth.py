"""Penyintesis lagu & "vokal" buatan untuk pengujian.

Tidak memakai lagu berhak cipta: semua bunyi dibuat dari rumus.
Vokal dibuat dengan sintesis formant (vokal a/i/u/e/o + desis konsonan),
cukup mirip suara nyanyian untuk menguji pemisahan, penyelarasan waktu dan koreksi nada.
"""
import numpy as np
from scipy.signal import lfilter

SR = 44100
VOWELS = {
    'a': [(800, 80), (1150, 90), (2900, 120), (3900, 130)],
    'e': [(400, 70), (1600, 80), (2700, 120), (3300, 130)],
    'i': [(270, 60), (2300, 90), (3000, 120), (3700, 130)],
    'o': [(450, 70), (800, 80), (2830, 100), (3500, 130)],
    'u': [(325, 50), (700, 60), (2530, 120), (3500, 130)],
}
FORMANT_GAIN = [1.0, 0.5, 0.25, 0.12]


def midi_hz(m):
    return 440.0 * 2 ** ((m - 69) / 12.0)


def resonator(x, f, bw, sr=SR):
    r = np.exp(-np.pi * bw / sr)
    th = 2 * np.pi * f / sr
    b = [1 - r]
    a = [1, -2 * r * np.cos(th), r * r]
    return lfilter(b, a, x)


def glottal(f0_track, sr=SR, seed=0):
    """Sumber suara: deret pulsa bandlimited mengikuti f0 per sampel."""
    phase = np.cumsum(f0_track / sr)
    out = np.zeros_like(f0_track)
    # jumlah harmonik terbatas agar tidak aliasing
    fmax = max(1.0, float(np.max(f0_track)))
    nh = int(min(40, (sr / 2 - 500) / fmax))
    for h in range(1, nh + 1):
        amp = 1.0 / h ** 1.1
        out += amp * np.sin(2 * np.pi * h * phase)
    return out


def render_vocal(notes, total_s, formant_scale=1.0, vib_rate=5.5, vib_depth=0.25,
                 breath=0.01, seed=0, sr=SR):
    """notes: list of dict(start, dur, midi, vowel, cent). Mengembalikan mono float32."""
    rng = np.random.default_rng(seed)
    n = int(total_s * sr)
    y = np.zeros(n)
    for nt in notes:
        s0 = int(nt['start'] * sr)
        ln = int(nt['dur'] * sr)
        if ln <= 0 or s0 >= n:
            continue
        ln = min(ln, n - s0)
        t = np.arange(ln) / sr
        cent = nt.get('cent', 0.0)
        f0 = midi_hz(nt['midi'] + cent / 100.0)
        # vibrato muncul pelan setelah 0,25 dtk
        vib = vib_depth * np.clip((t - 0.25) / 0.3, 0, 1) * np.sin(2 * np.pi * vib_rate * t)
        # sedikit "scoop" di awal not
        scoop = -0.4 * np.exp(-t / 0.04)
        f0t = f0 * 2 ** ((vib + scoop) / 12.0)
        src = glottal(f0t, sr)
        voc = np.zeros(ln)
        for (f, bw), g in zip(VOWELS[nt['vowel']], FORMANT_GAIN):
            voc += g * resonator(src, f * formant_scale, bw * formant_scale, sr)
        env = np.minimum(1, t / 0.03) * np.minimum(1, (ln / sr - t) / 0.06)
        env = np.clip(env, 0, 1)
        voc *= env
        # konsonan: desis pendek sebelum not
        c_len = int(0.05 * sr)
        cs = max(0, s0 - c_len // 2)
        noise = rng.standard_normal(c_len)
        hp = lfilter([1, -1], [1, -0.6], noise)
        hp = resonator(hp, 5000 * formant_scale, 2500, sr) * 6
        cenv = np.hanning(c_len)
        seg = (hp * cenv)[: max(0, min(c_len, n - cs))]
        y[cs:cs + len(seg)] += 0.15 * seg
        y[s0:s0 + ln] += voc
    y += breath * rng.standard_normal(n) * 0.1
    peak = np.max(np.abs(y)) + 1e-9
    return (0.5 * y / peak).astype(np.float32)


def melody(total_s=20.0, seed=1, start=1.0):
    """Melodi acak dalam A minor, dengan jeda di antara frasa."""
    rng = np.random.default_rng(seed)
    scale = [57, 59, 60, 62, 64, 65, 67, 69, 71, 72]
    vowels = list('aeiou')
    notes = []
    t = start
    while t < total_s - 1.0:
        phrase = rng.integers(3, 7)
        for _ in range(phrase):
            dur = float(rng.choice([0.25, 0.35, 0.5, 0.75]))
            if t + dur > total_s - 0.5:
                break
            notes.append(dict(start=t, dur=dur * 0.92, midi=int(rng.choice(scale)),
                              vowel=str(rng.choice(vowels))))
            t += dur
        t += float(rng.choice([0.4, 0.6, 0.8]))
    return notes


def backing(total_s=20.0, seed=2, bpm=100, sr=SR):
    """Iringan: kick, hi-hat, bass, dan akor pad. Stereo."""
    rng = np.random.default_rng(seed)
    n = int(total_s * sr)
    L = np.zeros(n)
    R = np.zeros(n)
    beat = 60.0 / bpm
    # drum
    for k in range(int(total_s / beat)):
        s = int(k * beat * sr)
        ln = min(int(0.25 * sr), n - s)
        t = np.arange(ln) / sr
        kick = np.sin(2 * np.pi * (50 + 80 * np.exp(-t / 0.03)) * t) * np.exp(-t / 0.12)
        L[s:s + ln] += 0.6 * kick
        R[s:s + ln] += 0.6 * kick
        hs = int((k + 0.5) * beat * sr)
        hl = min(int(0.05 * sr), n - hs)
        if hl > 0:
            hh = lfilter([1, -1], [1, 0.3], rng.standard_normal(hl)) * np.exp(-np.arange(hl) / sr / 0.015)
            L[hs:hs + hl] += 0.08 * hh
            R[hs:hs + hl] += 0.12 * hh
    # akor & bass: Am F C G
    chords = [[57, 60, 64], [53, 57, 60], [48, 52, 55], [55, 59, 62]]
    bar = 4 * beat
    for b in range(int(total_s / bar) + 1):
        ch = chords[b % 4]
        s = int(b * bar * sr)
        ln = min(int(bar * sr), n - s)
        if ln <= 0:
            break
        t = np.arange(ln) / sr
        env = np.minimum(1, t / 0.05) * np.exp(-t / 3.0)
        pad = np.zeros(ln)
        for m in ch:
            f = midi_hz(m)
            for h in range(1, 12):
                pad += np.sin(2 * np.pi * f * h * t + h) / h ** 1.5
        pad *= 0.05 * env
        bass = 0.25 * np.sin(2 * np.pi * midi_hz(ch[0] - 12) * t) * env
        L[s:s + ln] += pad * 1.1 + bass
        R[s:s + ln] += pad * 0.9 + bass
    return np.stack([L, R]).astype(np.float32)


def song(total_s=20.0, seed=1):
    notes = melody(total_s, seed)
    voc = render_vocal(notes, total_s, seed=seed)
    bk = backing(total_s)
    mix = bk + 0.6 * voc[None]
    peak = np.max(np.abs(mix))
    mix = 0.8 * mix / peak
    return mix.astype(np.float32), notes
