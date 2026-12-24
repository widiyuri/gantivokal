import AVFoundation
import Foundation
import GVMp3

enum ExportFormat: String, CaseIterable, Identifiable {
    case m4a, mp3, wav
    var id: String { rawValue }
    var title: String {
        switch self {
        case .m4a: return "M4A"
        case .mp3: return "MP3"
        case .wav: return "WAV"
        }
    }
    var ext: String { rawValue }
}

/// Catatan kejadian di ~/Library/Logs/Ganti Vokal/ganti-vokal.log (untuk melacak masalah).
enum Log {
    static let url: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Logs/Ganti Vokal", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ganti-vokal.log")
    }()
    private static let q = DispatchQueue(label: "gantivokal.log")

    static func write(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(s)\n"
        NSLog("GantiVokal: %@", s)
        q.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

enum MP3 {
    static var lameVersion: String { String(cString: gv_mp3_lame_version()) }

    static func encode(left: [Float], right: [Float], to url: URL, kbps: Int = 320,
                       progress: @escaping (Float) -> Void) throws {
        let box = ProgressBox { f in progress(f); return true }
        let cb: gv_mp3_progress_fn = { user, f in
            guard let user = user else { return 0 }
            return Unmanaged<ProgressBox>.fromOpaque(user).takeUnretainedValue().fn(f) ? 0 : 1
        }
        let rc: Int32 = withExtendedLifetime(box) {
            left.withUnsafeBufferPointer { l in
                right.withUnsafeBufferPointer { r in
                    gv_mp3_encode(l.baseAddress, r.baseAddress, Int64(min(l.count, r.count)), 44100, Int32(kbps),
                                  url.path, cb, Unmanaged.passUnretained(box).toOpaque())
                }
            }
        }
        if rc != 0 { throw EngineError.message("Penyandian MP3 gagal (kode \(rc)).") }
    }
}

enum Exporter {
    /// Merender campuran ke berkas sementara, memeriksanya, lalu menyalinnya ke tujuan.
    /// Mengembalikan ukuran berkas akhir.
    @discardableResult
    static func export(files: [TrackID: URL], mix: MixSettings, frames: Int, format: ExportFormat, to dest: URL,
                       workDir: URL, progress: @escaping (Float) -> Void) throws -> Int64 {
        let fm = FileManager.default
        let tmpDir = workDir.appendingPathComponent("ekspor-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }
        let tmp = tmpDir.appendingPathComponent("hasil.\(format.ext)")
        Log.write("ekspor mulai: \(format.title) -> \(dest.path)")
        switch format {
        case .mp3:
            let caf = tmpDir.appendingPathComponent("render.caf")
            try PlaybackEngine.render(files: files, mix: mix, frames: AVAudioFramePosition(frames), to: caf,
                                      settings: AudioIO.stereo.settings) { progress($0 * 0.7) }
            let ch = try AudioIO.readChannels(url: caf)
            guard ch.count == 2 else { throw EngineError.message("Hasil render tidak stereo.") }
            try MP3.encode(left: ch[0], right: ch[1], to: tmp) { progress(0.7 + 0.3 * $0) }
        case .m4a, .wav:
            try PlaybackEngine.render(files: files, mix: mix, frames: AVAudioFramePosition(frames), to: tmp,
                                      settings: AudioIO.settings(wav: format == .wav)) { progress($0) }
        }
        let size = ((try? fm.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 1024 else { throw EngineError.message("Berkas hasil kosong (\(size) bita).") }
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        do {
            try fm.copyItem(at: tmp, to: dest)
        } catch {
            throw EngineError.message("Tidak bisa menulis ke \(dest.deletingLastPathComponent().path): \(error.localizedDescription)")
        }
        let final = ((try? fm.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard final == size else {
            throw EngineError.message("Berkas tidak tersimpan utuh di \(dest.path) (\(final) dari \(size) bita).")
        }
        Log.write("ekspor selesai: \(dest.path) (\(size) bita)")
        return size
    }

    /// Folder bawaan hasil simpanan: ~/Music/Ganti Vokal
    static var defaultFolder: URL {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let dir = music.appendingPathComponent("Ganti Vokal", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
