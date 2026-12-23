"""Membuat berkas uji: lagu buatan (campuran), vokal asli, dan rekaman "pengguna"
yang sengaja meleset waktu & nadanya. Plus kebenaran (truth.json) untuk menilai hasil."""
import json
import os
import sys
import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from synth import song, render_vocal, backing, melody, SR  # noqa: E402
from wavio import write_wav  # noqa: E402


def main(out):
    os.makedirs(out, exist_ok=True)
    total = 20.0
    mix, notes = song(total, seed=1)
    write_wav(os.path.join(out, 'mix.wav'), mix)

    # Vokal acuan (yang sudah "dipisah") & rekaman pengguna yang meleset.
    ref = render_vocal(notes, total, seed=3)
    rng = np.random.default_rng(7)
    take_notes = []
    shift = 0.0
    for nt in notes:
        d = dict(nt)
        shift = float(np.clip(shift + rng.normal(0, 0.05), -0.18, 0.18))
        d['start'] = nt['start'] + shift
        d['dur'] = nt['dur'] * float(rng.uniform(0.85, 1.15))
        d['cent'] = float(rng.choice([-1, 1]) * rng.uniform(25, 70))
        take_notes.append(d)
    latency = 0.150
    for d in take_notes:
        d['start'] += latency
    take = render_vocal(take_notes, total + 0.5, formant_scale=1.07, vib_rate=4.8,
                        vib_depth=0.3, seed=11)
    take *= 0.6
    write_wav(os.path.join(out, 'ref_vocal.wav'), ref)
    write_wav(os.path.join(out, 'take.wav'), take)
    # Rekaman pengguna satu oktaf lebih rendah (mis. pria menyanyikan lagu wanita)
    low_notes = [dict(d, midi=d['midi'] - 12) for d in take_notes]
    write_wav(os.path.join(out, 'take_octave.wav'),
              0.6 * render_vocal(low_notes, total + 0.5, formant_scale=0.95, seed=12))
    with open(os.path.join(out, 'truth.json'), 'w') as f:
        json.dump(dict(notes=notes, take_notes=take_notes, latency=latency, sr=SR), f, indent=1)
    print('ok', out, len(notes), 'not')


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else 'testdata')
