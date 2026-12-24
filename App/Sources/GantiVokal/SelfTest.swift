import AVFoundation
import Foundation
import GVEngine

/// Uji mandiri: `GantiVokal --selftest` (dipakai di CI).
enum SelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ cond: Bool, _ detail: String = "") {
            print((cond ? "LULUS " : "GAGAL ") + name + (detail.isEmpty ? "" : " — " + detail))
            if !cond { ok = false }
        }
        let sr = 44100
        // 1. Model AI ada dan bisa memisahkan
        if let model = Engine.modelURL(), FileManager.default.fileExists(atPath: model.path) {
            check("model AI ada di dalam aplikasi", true, model.lastPathComponent)
            let n = sr * 9
            var l = [Float](repeating: 0, count: n), r = l
            for i in 0..<n {
                let t = Float(i) / Float(sr)
                let music = 0.2 * sinf(2 * .pi * 110 * t) + 0.1 * sinf(2 * .pi * 165 * t)
                let voice = 0.25 * sinf(2 * .pi * 440 * t + 2 * sinf(2 * .pi * 5 * t)) * (sinf(2 * .pi * 0.5 * t) > 0 ? 1 : 0)
                l[i] = music + voice
                r[i] = 0.9 * music + voice
            }
            do {
                let sep = try VocalSeparator(modelURL: model, threads: Engine.performanceCores())
                var vl: [Float] = [], vr: [Float] = []
                let t0 = Date()
                try sep.separate(left: l, right: r, vocalLeft: &vl, vocalRight: &vr, quality: 0) { _ in true }
                let dt = Date().timeIntervalSince(t0)
                let finite = vl.allSatisfy { $0.isFinite } && vr.allSatisfy { $0.isFinite }
                let energy = vl.reduce(0) { $0 + $1 * $1 }
                check("pemisahan vokal berjalan", finite && energy > 0,
                      String(format: "%.1f dtk untuk 9 dtk audio, %d inti", dt, Engine.performanceCores()))
            } catch {
                check("pemisahan vokal berjalan", false, error.localizedDescription)
            }
        } else {
            check("model AI ada di dalam aplikasi", false)
        }

        // 2. Penyelarasan: rekaman terlambat 100 ms & sumbang 50 sen
        func tone(_ notes: [(Double, Double, Double)], total: Double, delay: Double, cents: Double) -> [Float] {
            var y = [Float](repeating: 0, count: Int(total * Double(sr)))
            for (st, du, midi) in notes {
                let f = 440 * pow(2, (midi - 69 + cents / 100) / 12)
                let s0 = Int((st + delay) * Double(sr)), len = Int(du * Double(sr))
                for k in 0..<len where s0 + k < y.count {
                    let t = Double(k) / Double(sr)
                    let env = min(1, t / 0.02) * min(1, (du - t) / 0.05)
                    var v = 0.0
                    for h in 1...8 { v += sin(2 * .pi * f * Double(h) * t) / Double(h) }
                    y[s0 + k] += Float(0.2 * env * v)
                }
            }
            return y
        }
        var notes: [(Double, Double, Double)] = []
        var t = 0.5
        let mel: [Double] = [57, 60, 64, 62, 60, 59, 57, 64, 65, 64, 62, 60]
        for (i, m) in mel.enumerated() {
            let d = i % 3 == 2 ? 0.6 : 0.35
            notes.append((t, d, m))
            t += d + (i % 4 == 3 ? 0.5 : 0.08)
        }
        let ref = tone(notes, total: t + 1, delay: 0, cents: 0)
        let take = tone(notes, total: t + 1, delay: 0.1, cents: 50)
        do {
            var st = AlignSettings()
            st.time = 1
            st.pitch = 1
            let r = try Engine.align(take: take, start: 0, reference: ref, settings: st) { _ in true }
            let rms = sqrt(r.samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, r.samples.count)))
            check("penyelarasan menemukan jeda 100 ms", abs(r.report.latency_ms - 100) < 35,
                  String(format: "%.0f ms", r.report.latency_ms))
            check("koreksi nada sekitar 50 sen", abs(r.report.mean_pitch_shift_cents - 50) < 20,
                  String(format: "%.0f sen, nada dasar %@", r.report.mean_pitch_shift_cents, r.report.keyText))
            check("hasil penyelarasan bersuara", rms > 0.01, String(format: "rms %.3f", rms))
        } catch {
            check("penyelarasan", false, error.localizedDescription)
        }

        // 3. Ekspor campuran ke M4A dan WAV, lalu baca ulang
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gv-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let n = sr * 4
            var a = [Float](repeating: 0, count: n), b = a, c = a
            for i in 0..<n {
                a[i] = 0.2 * sinf(2 * .pi * 220 * Float(i) / Float(sr))
                b[i] = 0.1 * sinf(2 * .pi * 330 * Float(i) / Float(sr))
                c[i] = 0.2 * sinf(2 * .pi * 440 * Float(i) / Float(sr))
            }
            let mu = dir.appendingPathComponent("m.caf"), vo = dir.appendingPathComponent("v.caf"), mi = dir.appendingPathComponent("s.caf")
            try AudioIO.writeCAF(url: mu, channels: [a, a])
            try AudioIO.writeCAF(url: vo, channels: [b, b])
            try AudioIO.writeCAF(url: mi, channels: [c])
            var mix = MixSettings()
            mix.muted[.original] = true
            // tujuan di folder bernama dengan spasi, seperti folder pengguna sungguhan
            let destDir = dir.appendingPathComponent("Folder Hasil", isDirectory: true)
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            for fmt in ExportFormat.allCases {
                let out = destDir.appendingPathComponent("Lagu uji - versi suaraku.\(fmt.ext)")
                let size = try Exporter.export(files: [.music: mu, .original: vo, .mine: mi], mix: mix, frames: n,
                                               format: fmt, to: out, workDir: dir) { _ in }
                let (l, _) = try AudioIO.loadStereo(url: out)
                let secs = Double(l.count) / Double(sr)
                let rms = sqrt(l.reduce(0) { $0 + $1 * $1 } / Float(max(1, l.count)))
                check("simpan \(fmt.title)", FileManager.default.fileExists(atPath: out.path) && abs(secs - 5.0) < 0.25 && rms > 0.05,
                      String(format: "%.2f dtk, rms %.3f, %lld bita", secs, rms, size))
            }
            check("LAME tersedia", !MP3.lameVersion.isEmpty, "LAME \(MP3.lameVersion)")
        } catch {
            check("ekspor", false, error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: dir)
        print(ok ? "SEMUA UJI LULUS" : "ADA UJI YANG GAGAL")
        return ok
    }
}
