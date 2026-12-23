import AVFoundation
import Foundation

enum AudioIO {
    static let sr: Double = 44100
    static let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 2, interleaved: false)!
    static let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 1, interleaved: false)!

    static func fail(_ msg: String) -> Error { EngineError.message(msg) }

    /// Membaca berkas audio apa pun (MP3, M4A, WAV, AIFF, FLAC, ...) menjadi 44,1 kHz stereo.
    static func loadStereo(url: URL) throws -> ([Float], [Float]) {
        let file = try AVAudioFile(forReading: url)
        let inFmt = file.processingFormat
        guard file.length > 0 else { throw fail("Berkas audio kosong.") }
        guard file.length < Int64(sr * 60 * 20) else { throw fail("Lagu terlalu panjang (maksimal 20 menit).") }
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw fail("Memori tidak cukup untuk membaca lagu.")
        }
        try file.read(into: inBuf)
        var buf = inBuf
        if inFmt.sampleRate != sr {
            let target: AVAudioFormat?
            if inFmt.channelCount <= 2 {
                target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: inFmt.channelCount, interleaved: false)
            } else if let layout = inFmt.channelLayout {
                target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, interleaved: false, channelLayout: layout)
            } else {
                target = nil
            }
            guard let t = target else { throw fail("Format kanal audio tidak didukung.") }
            buf = try convert(inBuf, to: t)
        }
        let n = Int(buf.frameLength)
        guard let d = buf.floatChannelData else { throw fail("Data audio tidak terbaca.") }
        let l = Array(UnsafeBufferPointer(start: d[0], count: n))
        let r = buf.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: d[1], count: n)) : l
        return (l, r)
    }

    static func loadMono(url: URL) throws -> [Float] {
        let (l, r) = try loadStereo(url: url)
        var m = [Float](repeating: 0, count: l.count)
        for i in 0..<l.count { m[i] = 0.5 * (l[i] + r[i]) }
        return m
    }

    static func convert(_ input: AVAudioPCMBuffer, to fmt: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard let conv = AVAudioConverter(from: input.format, to: fmt) else { throw fail("Konversi audio tidak tersedia.") }
        conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let ratio = fmt.sampleRate / input.format.sampleRate
        let cap = AVAudioFrameCount(Double(input.frameLength) * ratio) + 8192
        guard let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: cap) else { throw fail("Memori tidak cukup.") }
        var given = false
        var error: NSError?
        let status = conv.convert(to: out, error: &error) { _, st in
            if given {
                st.pointee = .endOfStream
                return nil
            }
            given = true
            st.pointee = .haveData
            return input
        }
        if status == .error { throw error ?? fail("Konversi audio gagal.") }
        return out
    }

    /// Menulis CAF float32 (1 atau 2 kanal) dari larik planar.
    static func writeCAF(url: URL, channels: [[Float]]) throws {
        let fmt = channels.count == 1 ? mono : stereo
        let n = channels.first?.count ?? 0
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(chunk)) else { return }
        var off = 0
        while off < n {
            let m = min(chunk, n - off)
            for c in 0..<channels.count {
                channels[c].withUnsafeBufferPointer { src in
                    buf.floatChannelData![c].update(from: src.baseAddress! + off, count: m)
                }
            }
            buf.frameLength = AVAudioFrameCount(m)
            try file.write(from: buf)
            off += m
        }
    }

    /// Membaca CAF/WAV kita menjadi larik per kanal.
    static func readChannels(url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw fail("Memori tidak cukup.")
        }
        try file.read(into: buf)
        let n = Int(buf.frameLength)
        return (0..<Int(buf.format.channelCount)).map { Array(UnsafeBufferPointer(start: buf.floatChannelData![$0], count: n)) }
    }

    static func readMono(url: URL) throws -> [Float] {
        let ch = try readChannels(url: url)
        guard ch.count > 1 else { return ch.first ?? [] }
        var m = [Float](repeating: 0, count: ch[0].count)
        for i in 0..<m.count { m[i] = 0.5 * (ch[0][i] + ch[1][i]) }
        return m
    }

    /// Ringkasan gelombang (nilai puncak tiap kotak) untuk digambar.
    static func peaks(_ channels: [[Float]], bins: Int = 1600) -> [Float] {
        guard let n = channels.first?.count, n > 0 else { return [] }
        var out = [Float](repeating: 0, count: bins)
        for b in 0..<bins {
            let i0 = b * n / bins, i1 = max(i0 + 1, (b + 1) * n / bins)
            var m: Float = 0
            for c in channels {
                var i = i0
                while i < min(i1, n) {
                    m = max(m, abs(c[i]))
                    i += 1
                }
            }
            out[b] = m
        }
        let mx = out.max() ?? 0
        if mx > 0.0001 { for i in 0..<bins { out[i] = min(1, out[i] / mx) } }
        return out
    }

    static func settings(wav: Bool) -> [String: Any] {
        if wav {
            return [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false]
        }
        return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256000]
    }
}
