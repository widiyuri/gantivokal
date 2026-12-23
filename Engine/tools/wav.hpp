#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>

// WAV sederhana untuk alat uji: baca PCM16/24/32/float32, tulis float32. Data planar.
struct Wav {
    int sr = 44100;
    int ch = 1;
    std::vector<std::vector<float>> data;
    long frames() const { return data.empty() ? 0 : (long)data[0].size(); }
};

inline Wav read_wav(const std::string &path) {
    FILE *f = std::fopen(path.c_str(), "rb");
    if (!f) throw std::runtime_error("tidak bisa membuka " + path);
    std::vector<uint8_t> b;
    uint8_t tmp[65536];
    size_t r;
    while ((r = std::fread(tmp, 1, sizeof tmp, f)) > 0) b.insert(b.end(), tmp, tmp + r);
    std::fclose(f);
    auto u16 = [&](size_t o) { return (uint32_t)b[o] | ((uint32_t)b[o + 1] << 8); };
    auto u32 = [&](size_t o) { return u16(o) | (u16(o + 2) << 16); };
    if (b.size() < 12 || std::memcmp(b.data(), "RIFF", 4) || std::memcmp(b.data() + 8, "WAVE", 4))
        throw std::runtime_error("bukan WAV: " + path);
    size_t pos = 12;
    int tag = 0, bits = 0;
    Wav w;
    while (pos + 8 <= b.size()) {
        uint32_t sz = u32(pos + 4);
        size_t body = pos + 8;
        if (!std::memcmp(&b[pos], "fmt ", 4)) {
            tag = u16(body);
            w.ch = u16(body + 2);
            w.sr = u32(body + 4);
            bits = u16(body + 14);
            if (tag == 0xFFFE && sz >= 26) tag = u16(body + 24);
        } else if (!std::memcmp(&b[pos], "data", 4)) {
            int bps = bits / 8;
            size_t n = std::min<size_t>(sz, b.size() - body) / (bps * w.ch);
            w.data.assign(w.ch, std::vector<float>(n));
            for (size_t i = 0; i < n; i++)
                for (int c = 0; c < w.ch; c++) {
                    size_t o = body + (i * w.ch + c) * bps;
                    float v;
                    if (tag == 3 && bits == 32) {
                        uint32_t x = u32(o);
                        std::memcpy(&v, &x, 4);
                    } else if (bits == 16) {
                        v = (int16_t)u16(o) / 32768.0f;
                    } else if (bits == 24) {
                        int32_t x = (int32_t)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16));
                        if (x & 0x800000) x -= 0x1000000;
                        v = x / 8388608.0f;
                    } else if (bits == 32) {
                        v = (int32_t)u32(o) / 2147483648.0f;
                    } else
                        throw std::runtime_error("format WAV tidak didukung");
                    w.data[c][i] = v;
                }
            return w;
        }
        pos = body + sz + (sz & 1);
    }
    throw std::runtime_error("data WAV tidak ditemukan");
}

inline void write_wav(const std::string &path, const std::vector<std::vector<float>> &d, int sr = 44100) {
    FILE *f = std::fopen(path.c_str(), "wb");
    if (!f) throw std::runtime_error("tidak bisa menulis " + path);
    uint32_t ch = (uint32_t)d.size(), n = d.empty() ? 0 : (uint32_t)d[0].size();
    uint32_t bytes = n * ch * 4;
    auto w32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
    auto w16 = [&](uint16_t v) { std::fwrite(&v, 2, 1, f); };
    std::fwrite("RIFF", 1, 4, f);
    w32(36 + bytes);
    std::fwrite("WAVEfmt ", 1, 8, f);
    w32(16);
    w16(3);
    w16((uint16_t)ch);
    w32((uint32_t)sr);
    w32((uint32_t)sr * ch * 4);
    w16((uint16_t)(ch * 4));
    w16(32);
    std::fwrite("data", 1, 4, f);
    w32(bytes);
    std::vector<float> inter((size_t)n * ch);
    for (uint32_t i = 0; i < n; i++)
        for (uint32_t c = 0; c < ch; c++) inter[(size_t)i * ch + c] = d[c][i];
    std::fwrite(inter.data(), 4, inter.size(), f);
    std::fclose(f);
}
