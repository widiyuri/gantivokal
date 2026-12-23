"""WAV float32 sederhana (tanpa dependensi selain numpy)."""
import struct
import numpy as np


def write_wav(path, data, sr=44100):
    """data: (channels, n) atau (n,) float32. Ditulis sebagai IEEE float 32-bit."""
    a = np.asarray(data, dtype=np.float32)
    if a.ndim == 1:
        a = a[None]
    ch, n = a.shape
    inter = a.T.reshape(-1).astype('<f4').tobytes()
    with open(path, 'wb') as f:
        f.write(b'RIFF')
        f.write(struct.pack('<I', 36 + len(inter)))
        f.write(b'WAVEfmt ')
        f.write(struct.pack('<IHHIIHH', 16, 3, ch, sr, sr * ch * 4, ch * 4, 32))
        f.write(b'data')
        f.write(struct.pack('<I', len(inter)))
        f.write(inter)


def read_wav(path):
    """Mengembalikan (data (channels, n) float32, sr). Mendukung PCM16/24/32 dan float32."""
    with open(path, 'rb') as f:
        buf = f.read()
    assert buf[:4] == b'RIFF' and buf[8:12] == b'WAVE'
    pos = 12
    fmt = None
    while pos + 8 <= len(buf):
        cid = buf[pos:pos + 4]
        size = struct.unpack('<I', buf[pos + 4:pos + 8])[0]
        body = buf[pos + 8:pos + 8 + size]
        if cid == b'fmt ':
            fmt = list(struct.unpack('<HHIIHH', body[:16]))
            if fmt[0] == 0xFFFE and len(body) >= 26:
                fmt[0] = struct.unpack('<H', body[24:26])[0]
        elif cid == b'data':
            tag, ch, sr, _, _, bits = fmt
            if tag == 3 and bits == 32:
                x = np.frombuffer(body, dtype='<f4')
            elif bits == 16:
                x = np.frombuffer(body, dtype='<i2').astype(np.float32) / 32768.0
            elif bits == 32:
                x = np.frombuffer(body, dtype='<i4').astype(np.float32) / 2147483648.0
            elif bits == 24:
                b = np.frombuffer(body, dtype=np.uint8).reshape(-1, 3)
                v = (b[:, 0].astype(np.int32) | (b[:, 1].astype(np.int32) << 8) | (b[:, 2].astype(np.int32) << 16))
                v = np.where(v >= 1 << 23, v - (1 << 24), v)
                x = v.astype(np.float32) / 8388608.0
            else:
                raise ValueError('format WAV tidak didukung')
            n = len(x) // ch
            return x[:n * ch].reshape(n, ch).T.copy(), sr
        pos += 8 + size + (size & 1)
    raise ValueError('chunk data tidak ditemukan')
