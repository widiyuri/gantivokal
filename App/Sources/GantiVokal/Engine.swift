import Foundation
import GVEngine

/// Jembatan ke mesin C++ (pemisahan vokal & penyelarasan).
enum EngineError: LocalizedError {
    case message(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .cancelled: return "Dibatalkan"
        }
    }
}

final class ProgressBox {
    let fn: (Float) -> Bool
    init(_ fn: @escaping (Float) -> Bool) { self.fn = fn }
}

private let progressThunk: gv_progress_fn = { user, fraction in
    guard let user = user else { return 0 }
    let box = Unmanaged<ProgressBox>.fromOpaque(user).takeUnretainedValue()
    return box.fn(fraction) ? 0 : 1
}

final class CancelToken {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}

enum Engine {
    static let sampleRate = 44100

    static func modelURL() -> URL? {
        if let env = ProcessInfo.processInfo.environment["GV_MODEL"] { return URL(fileURLWithPath: env) }
        return Bundle.main.url(forResource: "htdemucs_vocals", withExtension: "onnx")
    }

    /// Jumlah inti performa (Apple silicon), dipakai untuk AI.
    static func performanceCores() -> Int {
        var n: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nil, 0) == 0, n > 0 { return Int(n) }
        return max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
    }

    static func align(take: [Float], start: Int, reference: [Float], settings: AlignSettings,
                      progress: @escaping (Float) -> Bool) throws -> (start: Int, samples: [Float], report: gv_align_report) {
        var out = [Float](repeating: 0, count: reference.count)
        var report = gv_align_report()
        var params = settings.cParams
        let box = ProgressBox(progress)
        let r: Int32 = withExtendedLifetime(box) {
            take.withUnsafeBufferPointer { tp in
                reference.withUnsafeBufferPointer { rp in
                    out.withUnsafeMutableBufferPointer { op in
                        gv_align(tp.baseAddress, Int64(tp.count), Int64(start), rp.baseAddress, Int64(rp.count),
                                 &params, op.baseAddress, &report, progressThunk,
                                 Unmanaged.passUnretained(box).toOpaque())
                    }
                }
            }
        }
        if r == 1 { throw EngineError.cancelled }
        if r != 0 { throw EngineError.message("Penyelarasan gagal") }
        // ambil hanya bagian yang berisi suara
        var first = -1, last = -1
        for i in 0..<out.count where out[i] != 0 { first = i; break }
        if first >= 0 {
            var i = out.count - 1
            while i > first && out[i] == 0 { i -= 1 }
            last = i
        }
        if first < 0 { return (start, [], report) }
        return (first, Array(out[first...last]), report)
    }
}

final class VocalSeparator {
    private let handle: OpaquePointer

    let accelerated: Bool

    init(modelURL: URL, threads: Int, accelerate: Bool = false) throws {
        var err = [CChar](repeating: 0, count: 1024)
        guard let h = gv_separator_create_ex(modelURL.path, Int32(threads), accelerate ? 1 : 0, &err, Int32(err.count)) else {
            throw EngineError.message("Model AI tidak bisa dimuat: " + String(cString: err))
        }
        handle = h
        accelerated = gv_separator_accelerated(h) != 0
    }

    deinit { gv_separator_destroy(handle) }

    /// Memisahkan vokal; vokal ditulis ke vocalLeft/vocalRight.
    func separate(left: [Float], right: [Float], vocalLeft: inout [Float], vocalRight: inout [Float],
                  quality: Int, progress: @escaping (Float) -> Bool) throws {
        let n = left.count
        vocalLeft = [Float](repeating: 0, count: n)
        vocalRight = [Float](repeating: 0, count: n)
        var err = [CChar](repeating: 0, count: 1024)
        let box = ProgressBox(progress)
        let r: Int32 = withExtendedLifetime(box) {
            left.withUnsafeBufferPointer { lp in
                right.withUnsafeBufferPointer { rp in
                    vocalLeft.withUnsafeMutableBufferPointer { vl in
                        vocalRight.withUnsafeMutableBufferPointer { vr in
                            gv_separate(handle, lp.baseAddress, rp.baseAddress, Int64(n), vl.baseAddress, vr.baseAddress,
                                        Int32(quality), progressThunk, Unmanaged.passUnretained(box).toOpaque(),
                                        &err, Int32(err.count))
                        }
                    }
                }
            }
        }
        if r == 1 { throw EngineError.cancelled }
        if r != 0 { throw EngineError.message("Pemisahan gagal: " + String(cString: err)) }
    }
}

/// Pengaturan penyelarasan yang terlihat di layar.
struct AlignSettings: Equatable {
    enum PitchMode: Int, CaseIterable, Identifiable {
        case melody = 1, scale = 2, off = 0
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .melody: return "Ikuti melodi asli"
            case .scale: return "Ikuti nada dasar lagu"
            case .off: return "Tanpa koreksi nada"
            }
        }
    }

    enum Speed: Int, CaseIterable, Identifiable {
        case gentle, medium, fast, robot
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .gentle: return "Halus"
            case .medium: return "Sedang"
            case .fast: return "Cepat"
            case .robot: return "Robot"
            }
        }
        var ms: Float {
            switch self {
            case .gentle: return 120
            case .medium: return 60
            case .fast: return 20
            case .robot: return 3
            }
        }
    }

    var time: Float = 0.8
    var pitch: Float = 0.7
    var mode: PitchMode = .melody
    var speed: Speed = .medium
    var matchLevel = true
    var gate: Float = 0.6
    var autoLatency = true

    var cParams: gv_align_params {
        var p = gv_align_params()
        gv_default_params(&p)
        p.time_strength = time
        p.pitch_strength = pitch
        p.pitch_mode = Int32(mode.rawValue)
        p.retune_ms = speed.ms
        p.match_level = matchLevel ? 1 : 0
        p.gate = gate
        p.auto_latency = autoLatency ? 1 : 0
        return p
    }
}

extension gv_align_report {
    static let keyNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    var keyText: String {
        guard key_tonic >= 0 && key_tonic < 12 else { return "tidak terdeteksi" }
        return gv_align_report.keyNames[Int(key_tonic)] + (key_minor != 0 ? " minor" : " mayor")
    }
}
