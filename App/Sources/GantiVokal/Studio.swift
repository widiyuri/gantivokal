import AVFoundation
import AppKit
import CoreAudio
import CryptoKit
import Foundation
import GVEngine
import UniformTypeIdentifiers

struct SongInfo {
    let name: String
    let frames: Int
    let dir: URL
    var musicURL: URL { dir.appendingPathComponent("musik.caf") }
    var vocalURL: URL { dir.appendingPathComponent("vokal.caf") }
    var duration: Double { Double(frames) / AudioIO.sr }
}

struct Take: Identifiable {
    let id = UUID()
    var raw: [Float]
    var start: Int
    var alignedStart = 0
    var aligned: [Float] = []
    var report: gv_align_report?
    var isImported = false
    var duration: Double { Double(raw.count) / AudioIO.sr }
}

struct BusyState {
    var message: String
    var detail: String = ""
    var progress: Double? = nil
    var cancel: CancelToken? = nil
}

enum ExportKind: Int, CaseIterable, Identifiable {
    case newSong, karaoke, original, mine
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .newSong: return "Lagu baru (musik + suaraku)"
        case .karaoke: return "Musik saja (karaoke)"
        case .original: return "Vokal asli saja"
        case .mine: return "Suaraku saja"
        }
    }
    var suffix: String {
        switch self {
        case .newSong: return "versi suaraku"
        case .karaoke: return "musik"
        case .original: return "vokal asli"
        case .mine: return "suaraku"
        }
    }
}

/// Seluruh keadaan aplikasi.
final class Studio: ObservableObject {
    @Published var song: SongInfo?
    @Published var peaks: [TrackID: [Float]] = [:]
    @Published var busy: BusyState?
    @Published var mix = MixSettings() { didSet { if !isRecording { player.graph.apply(mix) } } }
    @Published var settings = AlignSettings()
    @Published var takes: [Take] = []
    @Published var position: Double = 0
    @Published var isPlaying = false
    @Published var isRecording = false
    @Published var recordLevel: Float = 0
    @Published var inputDevices: [AudioDevice] = []
    @Published var selectedInput: AudioDeviceID = 0
    @Published var guideVolume: Float = 0.3
    @Published var quality = 0
    @Published var accelerate = UserDefaults.standard.object(forKey: "accelerate") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(accelerate, forKey: "accelerate")
            work.async { self.separator = nil }
        }
    }
    @Published var exportFormat = ExportFormat(rawValue: UserDefaults.standard.string(forKey: "exportFormat") ?? "") ?? .m4a {
        didSet { UserDefaults.standard.set(exportFormat.rawValue, forKey: "exportFormat") }
    }
    @Published var lastExport: URL?
    @Published var listenRaw = false { didSet { if oldValue != listenRaw { rebuildMine() } } }
    @Published var notice: String?
    @Published var alert: String?
    @Published var settingsDirty = false

    let player = PlaybackEngine()
    let recorder = Recorder()
    private let work = DispatchQueue(label: "gantivokal.work", qos: .userInitiated)
    private var separator: VocalSeparator?
    private var timer: Timer?
    private var recordStartFrame = 0
    private var playHost: UInt64 = 0
    private var mineVersion = 0
    private let sessionDir: URL

    init() {
        sessionDir = FileManager.default.temporaryDirectory.appendingPathComponent("GantiVokal-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        player.graph.apply(mix)
        player.onFinished = { [weak self] in
            guard let self = self else { return }
            self.isPlaying = false
            if self.isRecording { self.stopRecording() } else { self.position = self.song?.duration ?? 0 }
        }
        refreshDevices()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        if player.isPlaying {
            position = Double(player.currentFrame) / AudioIO.sr
        }
        if isRecording { recordLevel = recorder.level }
    }

    func refreshDevices() {
        inputDevices = AudioDevices.inputs()
        if selectedInput != 0 && !inputDevices.contains(where: { $0.id == selectedInput }) { selectedInput = 0 }
    }

    var selectedInputIsBluetooth: Bool {
        let id = selectedInput != 0 ? selectedInput : (AudioDevices.defaultInput() ?? 0)
        return inputDevices.first(where: { $0.id == id })?.bluetooth ?? false
    }

    // MARK: - Lagu

    func openSongPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Pilih lagu (MP3, M4A, WAV, AIFF, FLAC)"
        if panel.runModal() == .OK, let url = panel.url { openSong(url) }
    }

    private static let cacheRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Ganti Vokal/Cache", isDirectory: true)
    }()

    private func cacheKey(_ url: URL, quality: Int) -> String {
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let s = "\(url.path)|\(size)|\(mtime)|q\(quality)|htdemucs_ft_vocals_v1"
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined().prefix(20).description
    }

    private func pruneCache(keep: Int = 6) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: Studio.cacheRoot, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let sorted = items.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for u in sorted.dropFirst(keep) { try? fm.removeItem(at: u) }
    }

    func openSong(_ url: URL, forceSeparate: Bool = false, completion: (() -> Void)? = nil) {
        guard busy == nil else { return }
        stopPlayback()
        let quality = self.quality
        let accel = self.accelerate
        let key = cacheKey(url, quality: quality)
        let dir = Studio.cacheRoot.appendingPathComponent(key, isDirectory: true)
        let name = url.deletingPathExtension().lastPathComponent
        let cancel = CancelToken()
        busy = BusyState(message: "Membaca lagu…", detail: name, progress: nil, cancel: cancel)
        work.async { [weak self] in
            guard let self = self else { return }
            do {
                let fm = FileManager.default
                let info = SongInfo(name: name, frames: 0, dir: dir)
                var music: [[Float]]
                var vocal: [[Float]]
                if !forceSeparate, fm.fileExists(atPath: info.musicURL.path), fm.fileExists(atPath: info.vocalURL.path) {
                    music = try AudioIO.readChannels(url: info.musicURL)
                    vocal = try AudioIO.readChannels(url: info.vocalURL)
                    try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
                } else {
                    let (l, r) = try AudioIO.loadStereo(url: url)
                    if self.separator == nil {
                        self.post { self.busy?.message = "Menyiapkan AI pemisah vokal…" }
                        guard let model = Engine.modelURL() else { throw EngineError.message("Model AI tidak ditemukan di dalam aplikasi.") }
                        self.separator = try VocalSeparator(modelURL: model, threads: Engine.performanceCores(),
                                                            accelerate: accel)
                    }
                    let usingAccel = self.separator!.accelerated
                    let t0 = Date()
                    let secs = Double(l.count) / AudioIO.sr
                    self.post {
                        self.busy?.message = "Memisahkan vokal dari musik (AI, offline)…"
                        self.busy?.progress = 0
                    }
                    var vl: [Float] = [], vr: [Float] = []
                    try self.separator!.separate(left: l, right: r, vocalLeft: &vl, vocalRight: &vr, quality: quality) { f in
                        let el = Date().timeIntervalSince(t0)
                        let hw = usingAccel ? "GPU/Neural Engine" : "CPU"
                        let detail = f > 0.04
                            ? String(format: "Sisa sekitar %@ · lagu %@ · %@", Studio.mmss(el / Double(f) - el), Studio.mmss(secs), hw)
                            : "Lagu \(Studio.mmss(secs)) · \(hw)"
                        self.post {
                            self.busy?.progress = Double(f)
                            self.busy?.detail = detail
                        }
                        return !cancel.isCancelled
                    }
                    var ml = [Float](repeating: 0, count: l.count), mr = ml
                    for i in 0..<l.count {
                        ml[i] = l[i] - vl[i]
                        mr[i] = r[i] - vr[i]
                    }
                    music = [ml, mr]
                    vocal = [vl, vr]
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try AudioIO.writeCAF(url: info.musicURL, channels: music)
                    try AudioIO.writeCAF(url: info.vocalURL, channels: vocal)
                    self.pruneCache()
                    Log.write(String(format: "pemisahan %.1f dtk audio dalam %.1f dtk (%@)", secs, Date().timeIntervalSince(t0), usingAccel ? "Core ML" : "CPU"))
                }
                let frames = music.first?.count ?? 0
                let pm = AudioIO.peaks(music), pv = AudioIO.peaks(vocal)
                let song = SongInfo(name: name, frames: frames, dir: dir)
                self.post {
                    self.song = song
                    self.takes = []
                    self.peaks = [.music: pm, .original: pv, .mine: []]
                    self.position = 0
                    self.mix.muted[.original] = false
                    self.player.setFile(song.musicURL, for: .music)
                    self.player.setFile(song.vocalURL, for: .original)
                    self.player.setFile(nil, for: .mine)
                    self.busy = nil
                    self.notice = "Vokal dan musik sudah terpisah. Tekan Rekam untuk mulai bernyanyi."
                    completion?()
                }
            } catch EngineError.cancelled {
                self.post { self.busy = nil; self.notice = "Pemisahan dibatalkan." }
            } catch {
                self.post { self.busy = nil; self.alert = "Lagu tidak bisa diproses: \(error.localizedDescription)" }
            }
        }
    }

    func resplit() {
        guard let song = song else { return }
        // berkas asli tidak disimpan; minta pengguna memilih ulang bila perlu
        _ = song
        openSongPanel()
    }

    // MARK: - Putar

    func frame(_ seconds: Double) -> AVAudioFramePosition { AVAudioFramePosition(max(0, seconds) * AudioIO.sr) }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let song = song, busy == nil, !isRecording else { return }
        if position >= song.duration - 0.05 { position = 0 }
        do {
            try player.play(from: frame(position))
            isPlaying = true
        } catch {
            alert = "Tidak bisa memutar audio: \(error.localizedDescription)"
        }
    }

    func pause() {
        if player.isPlaying { position = Double(player.currentFrame) / AudioIO.sr }
        player.stop()
        isPlaying = false
    }

    func stopPlayback() {
        if isRecording { stopRecording() }
        pause()
    }

    func seek(_ seconds: Double) {
        guard let song = song, !isRecording else { return }
        position = min(max(0, seconds), song.duration)
        if isPlaying { play() }
    }

    // MARK: - Rekam

    func toggleRecord() { isRecording ? stopRecording() : startRecording() }

    func startRecording() {
        guard song != nil, busy == nil else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginRecording()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { ok ? self.beginRecording() : self.micDenied() }
            }
        default:
            micDenied()
        }
    }

    private func micDenied() {
        alert = "Ganti Vokal belum diizinkan memakai mikrofon. Buka Pengaturan Sistem › Privasi & Keamanan › Mikrofon, nyalakan Ganti Vokal, lalu buka ulang aplikasinya."
    }

    private func beginRecording() {
        if isPlaying { pause() }
        do {
            try recorder.start(device: selectedInput == 0 ? nil : selectedInput)
            var m = mix
            m.solo = [:]
            m.muted[.music] = false
            m.muted[.original] = guideVolume <= 0.001
            m.volume[.original] = guideVolume
            m.muted[.mine] = true
            player.graph.apply(m)
            recordStartFrame = Int(frame(position))
            isRecording = true
            playHost = try player.play(from: frame(position), startDelay: 0.3)
            isPlaying = true
            notice = "Merekam… nyanyikan bersama musik. Tekan Rekam lagi (atau R) untuk berhenti."
        } catch {
            _ = recorder.stop()
            isRecording = false
            player.graph.apply(mix)
            alert = "Tidak bisa mulai merekam: \(error.localizedDescription)"
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        let rec = recorder.stop()
        let endFrame = player.currentFrame
        player.stop()
        isPlaying = false
        isRecording = false
        player.graph.apply(mix)
        position = Double(endFrame) / AudioIO.sr
        guard let song = song else { return }
        guard rec.samples.count > Int(AudioIO.sr) else {
            notice = "Rekaman terlalu pendek (kurang dari 1 detik)."
            return
        }
        // posisi awal rekaman pada garis waktu lagu (perkiraan; sisanya dikoreksi otomatis)
        var startD = Double(recordStartFrame)
        if rec.firstHostTime > 0 && playHost > 0 {
            let dt = AVAudioTime.seconds(forHostTime: rec.firstHostTime) - AVAudioTime.seconds(forHostTime: playHost)
            startD += (dt - player.outputLatency - recorder.inputLatency) * AudioIO.sr
        }
        var raw = rec.samples
        var start = Int(startD.rounded())
        if start < 0 {
            raw.removeFirst(min(raw.count, -start))
            start = 0
        }
        if start + raw.count > song.frames { raw = Array(raw.prefix(max(0, song.frames - start))) }
        guard raw.count > Int(AudioIO.sr) / 2 else { return }
        addTake(Take(raw: raw, start: start))
    }

    func importTakePanel() {
        guard song != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Pilih rekaman suaramu (dinyanyikan dari awal lagu)"
        if panel.runModal() == .OK, let url = panel.url { importTake(url) }
    }

    func importTake(_ url: URL, start: Int = 0, completion: (() -> Void)? = nil) {
        guard let song = song else { return }
        do {
            var raw = try AudioIO.loadMono(url: url)
            if start + raw.count > song.frames { raw = Array(raw.prefix(max(0, song.frames - start))) }
            var t = Take(raw: raw, start: start)
            t.isImported = true
            addTake(t, completion: completion)
        } catch {
            alert = "Rekaman tidak bisa dibaca: \(error.localizedDescription)"
        }
    }

    private func addTake(_ t: Take, completion: (() -> Void)? = nil) {
        takes.append(t)
        alignTakes(ids: [t.id], completion: completion)
        if mix.muted[.original] != true {
            mix.muted[.original] = true
            notice = "Vokal asli dibisukan supaya suaramu yang terdengar. Nyalakan lagi lewat tombol M di jalur Vokal asli."
        }
    }

    func removeTake(_ id: UUID) {
        takes.removeAll { $0.id == id }
        rebuildMine()
    }

    func removeAllTakes() {
        takes.removeAll()
        rebuildMine()
    }

    // MARK: - Selaraskan

    func alignTakes(ids: [UUID]? = nil, completion: (() -> Void)? = nil) {
        guard let song = song, !takes.isEmpty else { return }
        let which = takes.filter { ids == nil || ids!.contains($0.id) }
        let settings = self.settings
        busy = BusyState(message: "Menyelaraskan suaramu dengan musik…", detail: "Waktu, nada dan keras suara", progress: 0)
        settingsDirty = false
        work.async { [weak self] in
            guard let self = self else { return }
            do {
                let ref = try AudioIO.readMono(url: song.vocalURL)
                var results: [UUID: (Int, [Float], gv_align_report)] = [:]
                for (k, t) in which.enumerated() {
                    let r = try Engine.align(take: t.raw, start: t.start, reference: ref, settings: settings) { f in
                        let p = (Double(k) + Double(f)) / Double(which.count)
                        self.post { self.busy?.progress = p }
                        return true
                    }
                    results[t.id] = (r.start, r.samples, r.report)
                }
                self.post {
                    for i in self.takes.indices {
                        if let r = results[self.takes[i].id] {
                            self.takes[i].alignedStart = r.0
                            self.takes[i].aligned = r.1
                            self.takes[i].report = r.2
                        }
                    }
                    self.busy = nil
                    self.rebuildMine(completion: completion)
                }
            } catch {
                self.post { self.busy = nil; self.alert = "Penyelarasan gagal: \(error.localizedDescription)" }
            }
        }
    }

    var lastReport: gv_align_report? { takes.last?.report }

    /// Menyusun jalur Suaraku dari semua rekaman (rekaman terbaru menimpa bagian yang sama).
    func rebuildMine(completion: (() -> Void)? = nil) {
        guard let song = song else { return }
        let takes = self.takes
        let raw = listenRaw
        mineVersion += 1
        let url = sessionDir.appendingPathComponent("suaraku-\(mineVersion).caf")
        work.async { [weak self] in
            guard let self = self else { return }
            var mine = [Float](repeating: 0, count: song.frames)
            for t in takes {
                let s = raw ? t.start : t.alignedStart
                let data = raw ? t.raw : t.aligned
                let fade = 441
                for i in 0..<data.count {
                    let p = s + i
                    if p < 0 || p >= song.frames { continue }
                    let w = min(1, Float(min(i, data.count - 1 - i)) / Float(fade))
                    mine[p] = mine[p] * (1 - w) + data[i] * w
                }
            }
            let pk = takes.isEmpty ? [] : AudioIO.peaks([mine])
            do { try AudioIO.writeCAF(url: url, channels: [mine]) } catch {
                self.post { self.alert = "Gagal menyimpan jalur Suaraku: \(error.localizedDescription)" }
                return
            }
            self.post {
                let wasPlaying = self.isPlaying
                if wasPlaying { self.pause() }
                self.player.setFile(takes.isEmpty ? nil : url, for: .mine)
                self.peaks[.mine] = pk
                if wasPlaying { self.play() }
                completion?()
            }
        }
    }

    // MARK: - Ekspor

    func export(_ kind: ExportKind) {
        guard let song = song else { return }
        if (kind == .newSong || kind == .mine) && takes.isEmpty {
            alert = "Belum ada rekaman suaramu. Rekam dulu, lalu simpan."
            return
        }
        if isPlaying { pause() }
        let fmt = exportFormat
        let panel = NSSavePanel()
        panel.title = "Simpan \(kind.title.lowercased())"
        panel.prompt = "Simpan"
        panel.allowedContentTypes = [fmt == .wav ? .wav : (fmt == .mp3 ? .mp3 : .mpeg4Audio)]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let last = UserDefaults.standard.string(forKey: "exportDir").map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let l = last, FileManager.default.fileExists(atPath: l.path) {
            panel.directoryURL = l
        } else {
            panel.directoryURL = Exporter.defaultFolder
        }
        panel.nameFieldStringValue = "\(song.name) - \(kind.suffix).\(fmt.ext)"
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != fmt.ext { url.appendPathExtension(fmt.ext) }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "exportDir")
        exportTo(url, kind: kind, format: fmt)
    }

    func exportTo(_ url: URL, kind: ExportKind, format: ExportFormat? = nil, completion: ((Bool) -> Void)? = nil) {
        guard let song = song else { return }
        let fmt = format ?? (ExportFormat(rawValue: url.pathExtension.lowercased()) ?? .m4a)
        var files: [TrackID: URL] = [:]
        var m = mix
        switch kind {
        case .newSong:
            files = [.music: song.musicURL, .original: song.vocalURL]
            if let f = player.files[.mine] { files[.mine] = f.url }
        case .karaoke:
            files = [.music: song.musicURL]
            m = MixSettings()
        case .original:
            files = [.original: song.vocalURL]
            m = MixSettings()
        case .mine:
            if let f = player.files[.mine] { files[.mine] = f.url }
            m.solo = [:]
            m.muted = [:]
        }
        busy = BusyState(message: "Menyimpan \(kind.title.lowercased()) (\(fmt.title))…", detail: url.lastPathComponent, progress: 0)
        let workDir = sessionDir
        work.async { [weak self] in
            guard let self = self else { return }
            do {
                let size = try Exporter.export(files: files, mix: m, frames: song.frames, format: fmt, to: url,
                                               workDir: workDir) { f in
                    self.post { self.busy?.progress = Double(f) }
                }
                self.post {
                    self.busy = nil
                    self.lastExport = url
                    let mb = Double(size) / 1_000_000
                    self.notice = String(format: "Tersimpan: %@ (%.1f MB) di folder %@", url.lastPathComponent, mb,
                                         url.deletingLastPathComponent().path)
                    if completion == nil { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    completion?(true)
                }
            } catch {
                Log.write("ekspor gagal: \(url.path): \(error.localizedDescription)")
                self.post {
                    self.busy = nil
                    self.alert = "Gagal menyimpan \(url.lastPathComponent): \(error.localizedDescription)"
                    completion?(false)
                }
            }
        }
    }

    func revealLastExport() {
        guard let u = lastExport else { return }
        if FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else {
            alert = "Berkas \(u.lastPathComponent) tidak ditemukan lagi di \(u.deletingLastPathComponent().path)."
        }
    }

    // MARK: - Bantuan

    func post(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }

    static func mmss(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// --demo FOLDER: buka FOLDER/mix.wav, pisahkan, impor FOLDER/take.wav sebagai rekaman (untuk uji & tangkapan layar).
    func handleLaunchArguments() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--demo"), i + 1 < args.count {
            let dir = URL(fileURLWithPath: args[i + 1])
            openSong(dir.appendingPathComponent("mix.wav")) { [weak self] in
                guard let self = self else { return }
                let take = dir.appendingPathComponent("take.wav")
                if FileManager.default.fileExists(atPath: take.path) {
                    self.importTake(take) {
                        self.position = 24
                        if args.contains("--demo-export") {
                            let m4a = dir.appendingPathComponent("demo-hasil.m4a")
                            let mp3 = dir.appendingPathComponent("demo-hasil.mp3")
                            self.exportTo(m4a, kind: .newSong) { ok1 in
                                self.exportTo(mp3, kind: .newSong) { ok2 in
                                    print(ok1 && ok2 ? "DEMO-EKSPOR-OK" : "DEMO-EKSPOR-GAGAL")
                                    fflush(stdout)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
