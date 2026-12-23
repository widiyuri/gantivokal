"""Ekspor model pemisah vokal HTDemucs (fine-tuned, spesialis vokal) ke ONNX.

Model: htdemucs_ft sub-model 04573f0d (Demucs v4, Meta AI, lisensi MIT).
STFT/iSTFT dikeluarkan dari graf (dikerjakan mesin C++ aplikasi), sehingga
graf ONNX hanya berisi jaringan saraf:
  input  mix [1,2,343980]  (gelombang, 7,8 dtk @44,1 kHz)
         mag [1,4,2048,336] (spektrum kompleks sebagai 4 kanal riil: L.re L.im R.re R.im)
  output spec_out [1,4,2048,336] (spektrum vokal, susunan sama)
         wave_out [1,2,343980]   (cabang waktu vokal)
Hasil akhir vokal = iSTFT(spec_out) + wave_out.

Juga membuat data acuan (keluaran Demucs asli di PyTorch) untuk menguji mesin C++.
"""
import copy
import json
import math
import os
import sys

import numpy as np
import torch

from demucs.states import load_model
from demucs.apply import apply_model

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'tests'))
from wavio import read_wav, write_wav  # noqa: E402


# Jalur cepat MultiheadAttention (aten::_native_multi_head_attention) tidak bisa diekspor ke ONNX.
torch.backends.mha.set_fastpath_enabled(False)


def load(path):
    pkg = torch.load(path, map_location='cpu', weights_only=False)
    m = load_model(pkg)
    m.eval()
    return m


class Core(torch.nn.Module):
    def __init__(self, m, src_index):
        super().__init__()
        self.m = m
        self.src = src_index

    def forward(self, mix, mag):
        m = self.m
        store = {}
        m._spec = lambda x: None
        m._magnitude = lambda z: mag

        def _mask(z, x):
            store['x'] = x
            return x

        def _ispec(z, length=None, scale=0):
            return torch.zeros(z.shape[0], z.shape[1], 2, length, dtype=mix.dtype)

        m._mask = _mask
        m._ispec = _ispec
        xt = m(mix)
        x = store['x']  # [B,S,4,F,T]
        return x[:, self.src], xt[:, self.src]


def dump(path, t):
    np.ascontiguousarray(t.detach().cpu().numpy().astype('<f4')).tofile(path)


def main(weights, outdir, testdir):
    os.makedirs(outdir, exist_ok=True)
    model = load(weights)
    src = model.sources.index('vocals')
    seg_len = int(float(model.segment) * model.samplerate)
    print('sources', model.sources, 'segment', model.segment, seg_len, 'sr', model.samplerate,
          'nfft', model.nfft, 'cac', model.cac, 'train_seg', model.use_train_segment)
    assert model.cac and model.samplerate == 44100 and model.nfft == 4096
    T = int(math.ceil(seg_len / model.hop_length))

    core = Core(copy.deepcopy(model), src).eval()
    mix = torch.randn(1, 2, seg_len) * 0.1
    with torch.no_grad():
        z = model._spec(mix)
        mag = model._magnitude(z)
    assert tuple(mag.shape) == (1, 4, 2048, T), mag.shape
    onnx_path = os.path.join(outdir, 'htdemucs_vocals.onnx')
    with torch.no_grad():
        torch.onnx.export(core, (mix, mag), onnx_path, opset_version=17,
                          input_names=['mix', 'mag'], output_names=['spec_out', 'wave_out'],
                          do_constant_folding=True, dynamo=False)
    print('ONNX ditulis', os.path.getsize(onnx_path) / 1e6, 'MB')

    # Cek ONNX == PyTorch untuk satu segmen
    import onnxruntime as ort
    sess = ort.InferenceSession(onnx_path, providers=['CPUExecutionProvider'])
    o_spec, o_wave = sess.run(None, {'mix': mix.numpy(), 'mag': mag.numpy()})
    with torch.no_grad():
        t_spec, t_wave = core(mix, mag)
    e1 = float(np.max(np.abs(o_spec - t_spec.numpy())))
    e2 = float(np.max(np.abs(o_wave - t_wave.numpy())))
    print('selisih ONNX vs torch', e1, e2)
    assert e1 < 1e-2 * float(t_spec.abs().max()) and e2 < 1e-2 * float(t_wave.abs().max())

    # Data acuan: Demucs asli memisahkan lagu uji (tanpa acak "shifts").
    wav, sr = read_wav(os.path.join(testdir, 'mix.wav'))
    assert sr == 44100
    wav = torch.from_numpy(wav)
    ref = wav.mean(0)
    mean, std = ref.mean(), ref.std()
    norm = (wav - mean) / std
    with torch.no_grad():
        out = apply_model(model, norm[None], shifts=0, split=True, overlap=0.25, progress=False)[0]
    out = out * std + mean
    voc = out[src]
    write_wav(os.path.join(outdir, 'ref_vocals_demucs.wav'), voc.numpy())

    # Dump satu segmen (segmen pertama) untuk uji tahap demi tahap.
    chunk = norm[None, :, :seg_len]
    if chunk.shape[-1] < seg_len:
        chunk = torch.nn.functional.pad(chunk, (0, seg_len - chunk.shape[-1]))
    with torch.no_grad():
        z = model._spec(chunk)
        mg = model._magnitude(z)
        s_out, w_out = core(chunk, mg)
        full = model(chunk)[0, src]
    dump(os.path.join(outdir, 'chunk0_mix.f32'), chunk[0])
    dump(os.path.join(outdir, 'chunk0_mag.f32'), mg[0])
    dump(os.path.join(outdir, 'chunk0_spec_out.f32'), s_out[0])
    dump(os.path.join(outdir, 'chunk0_wave_out.f32'), w_out[0])
    dump(os.path.join(outdir, 'chunk0_vocals.f32'), full)
    with open(os.path.join(outdir, 'model.json'), 'w') as f:
        json.dump(dict(name='htdemucs_ft-04573f0d-vocals', segment_samples=seg_len, frames=T,
                       nfft=4096, hop=1024, samplerate=44100, sources=list(model.sources),
                       norm_mean=float(mean), norm_std=float(std)), f, indent=1)
    print('selesai')


if __name__ == '__main__':
    main(*sys.argv[1:4])
