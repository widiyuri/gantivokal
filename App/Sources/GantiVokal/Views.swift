import AppKit
import CoreAudio
import GVEngine
import SwiftUI
import UniformTypeIdentifiers

enum Palette {
    static let bg = Color(red: 0.075, green: 0.075, blue: 0.095)
    static let panel = Color(red: 0.11, green: 0.11, blue: 0.135)
    static let lane = Color(red: 0.13, green: 0.13, blue: 0.16)
    static let music = Color(red: 0.25, green: 0.88, blue: 0.48)
    static let vocal = Color(red: 0.47, green: 0.42, blue: 0.96)
    static let mine = Color(red: 1.0, green: 0.62, blue: 0.22)
    static let record = Color(red: 0.95, green: 0.27, blue: 0.27)

    static func color(_ t: TrackID) -> Color {
        switch t {
        case .music: return music
        case .original: return vocal
        case .mine: return mine
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var s: Studio

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Divider().overlay(Color.white.opacity(0.06))
            if s.song == nil {
                WelcomeView()
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TransportBar()
                        TracksView()
                        NoticeBar()
                    }
                    .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                    Divider().overlay(Color.white.opacity(0.06))
                    SidePanel()
                        .frame(width: 320)
                        .frame(maxHeight: .infinity)
                        .background(Palette.panel)
                }
            }
        }
        .frame(minWidth: 940, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .background(Palette.bg)
        .overlay { if let b = s.busy { BusyOverlay(state: b) } }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url = url { DispatchQueue.main.async { s.openSong(url) } }
            }
            return true
        }
        .alert("Ganti Vokal", isPresented: Binding(get: { s.alert != nil }, set: { if !$0 { s.alert = nil } })) {
            Button("OK") { s.alert = nil }
        } message: {
            Text(s.alert ?? "")
        }
        .preferredColorScheme(.dark)
    }
}

struct TopBar: View {
    @EnvironmentObject var s: Studio
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.and.mic")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.mine)
            Text("Ganti Vokal").font(.system(size: 16, weight: .semibold))
            if let song = s.song {
                Text("·").foregroundStyle(.secondary)
                Text(song.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                s.openSongPanel()
            } label: {
                Label("Buka Lagu…", systemImage: "music.note")
            }
            .disabled(s.busy != nil || s.isRecording)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Palette.panel)
    }
}

struct WelcomeView: View {
    @EnvironmentObject var s: Studio
    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 10)
            Image(systemName: "waveform.and.mic")
                .font(.system(size: 54, weight: .medium))
                .foregroundStyle(Palette.mine)
            Text("Ganti vokal lagu dengan suaramu").font(.system(size: 26, weight: .semibold))
            Text("Pisahkan vokal dari musik, rekam suaramu, lalu Ganti Vokal menyelaraskan waktu dan nadanya dengan lagu secara otomatis.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 560)
            Button {
                s.openSongPanel()
            } label: {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 28))
                    Text("Seret lagu ke sini atau klik untuk memilih").font(.system(size: 15, weight: .medium))
                    Text("MP3, M4A, WAV, AIFF, FLAC").font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: 460, height: 150)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                    .foregroundStyle(Color.white.opacity(0.25)))
            }
            .buttonStyle(.plain)
            HStack(alignment: .top, spacing: 18) {
                StepCard(n: 1, title: "Pisahkan", text: "AI di Mac-mu memisahkan vokal dan musik. Tanpa internet.", color: Palette.music)
                StepCard(n: 2, title: "Rekam", text: "Nyanyikan bersama musik. Pakai headphone supaya musik tidak ikut terekam.", color: Palette.record)
                StepCard(n: 3, title: "Selaraskan & simpan", text: "Waktu, nada dan keras suaramu disesuaikan, lalu simpan jadi lagu baru.", color: Palette.mine)
            }
            .frame(maxWidth: 760)
            Spacer(minLength: 10)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StepCard: View {
    let n: Int
    let title: String
    let text: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(n)").font(.system(size: 13, weight: .bold)).frame(width: 22, height: 22)
                    .background(Circle().fill(color.opacity(0.85))).foregroundStyle(.black)
                Text(title).font(.system(size: 14, weight: .semibold))
            }
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.panel))
    }
}

struct TransportBar: View {
    @EnvironmentObject var s: Studio
    var body: some View {
        HStack(spacing: 14) {
            Button { s.seek(0) } label: { Image(systemName: "backward.end.fill") }
                .buttonStyle(RoundButton(color: Color.white.opacity(0.12)))
                .help("Ke awal")
                .disabled(s.isRecording)
            Button { s.togglePlay() } label: { Image(systemName: s.isPlaying && !s.isRecording ? "pause.fill" : "play.fill") }
                .buttonStyle(RoundButton(color: Color.white.opacity(0.18), size: 40))
                .keyboardShortcut(.space, modifiers: [])
                .help("Putar / jeda (spasi)")
                .disabled(s.isRecording)
            Button { s.toggleRecord() } label: {
                HStack(spacing: 6) {
                    Image(systemName: s.isRecording ? "stop.fill" : "circle.fill")
                    Text(s.isRecording ? "Berhenti" : "Rekam")
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(Palette.record.opacity(s.isRecording ? 1 : 0.85)))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: [])
            .help("Rekam dari posisi sekarang (R)")
            Text("\(Studio.mmss(s.position)) / \(Studio.mmss(s.song?.duration ?? 0))")
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            if s.isRecording {
                LevelMeter(level: s.recordLevel).frame(width: 120, height: 8)
            }
            Spacer()
            if !s.takes.isEmpty {
                Picker("", selection: $s.listenRaw) {
                    Text("Sesudah diselaraskan").tag(false)
                    Text("Sebelum").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 250)
                .help("Bandingkan suaramu sebelum dan sesudah diselaraskan")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

struct RoundButton: ButtonStyle {
    var color: Color
    var size: CGFloat = 32
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.4, weight: .semibold))
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(configuration.isPressed ? 0.6 : 1)))
            .foregroundStyle(.white)
    }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(level > 0.9 ? Palette.record : Palette.music)
                    .frame(width: g.size.width * CGFloat(min(1, sqrt(level))))
            }
        }
    }
}

struct TracksView: View {
    @EnvironmentObject var s: Studio
    let headerWidth: CGFloat = 190

    var body: some View {
        VStack(spacing: 10) {
            ForEach(TrackID.allCases) { t in
                HStack(spacing: 0) {
                    TrackHeader(track: t).frame(width: headerWidth)
                    WaveLane(track: t)
                }
                .frame(height: 96)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TrackHeader: View {
    @EnvironmentObject var s: Studio
    let track: TrackID
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(Palette.color(track)).frame(width: 8, height: 8)
                Text(track.title).font(.system(size: 15, weight: .medium))
                Spacer()
            }
            HStack(spacing: 6) {
                Slider(value: Binding(get: { Double(s.mix.volume[track] ?? 1) },
                                      set: { s.mix.volume[track] = Float($0) }), in: 0...1.5)
                    .controlSize(.small)
                    .frame(width: 92)
                    .help("Volume \(track.title)")
                ToggleChip(label: "M", on: s.mix.muted[track] == true, color: .orange) {
                    s.mix.muted[track] = !(s.mix.muted[track] == true)
                }
                .help("Bisukan")
                ToggleChip(label: "S", on: s.mix.solo[track] == true, color: .yellow) {
                    s.mix.solo[track] = !(s.mix.solo[track] == true)
                }
                .help("Solo (dengarkan jalur ini saja)")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
        .padding(.trailing, 8)
    }
}

struct ToggleChip: View {
    let label: String
    let on: Bool
    let color: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? color : Color.white.opacity(0.1)))
                .foregroundStyle(on ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
    }
}

struct WaveLane: View {
    @EnvironmentObject var s: Studio
    let track: TrackID
    var body: some View {
        GeometryReader { g in
            let dur = max(0.001, s.song?.duration ?? 1)
            let color = Palette.color(track)
            let gain = s.mix.gain(track)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.16))
                if track == .mine {
                    ForEach(s.takes) { t in
                        let st = Double(s.listenRaw ? t.start : t.alignedStart) / AudioIO.sr
                        let len = Double(s.listenRaw ? t.raw.count : max(t.aligned.count, 1)) / AudioIO.sr
                        Rectangle().fill(color.opacity(0.14))
                            .frame(width: max(2, g.size.width * CGFloat(len / dur)), height: g.size.height)
                            .offset(x: g.size.width * CGFloat(st / dur))
                    }
                    if s.takes.isEmpty {
                        Text(s.isRecording ? "Merekam…" : "Belum ada rekaman. Tekan Rekam dan bernyanyilah.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                WaveformShape(peaks: s.peaks[track] ?? [])
                    .fill(color.opacity(gain > 0 ? 0.95 : 0.3))
                    .padding(.vertical, 8)
                Rectangle().fill(Color.white)
                    .frame(width: 2, height: g.size.height)
                    .offset(x: max(0, min(g.size.width - 2, g.size.width * CGFloat(s.position / dur))))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                s.seek(Double(v.location.x / max(1, g.size.width)) * dur)
            })
        }
    }
}

struct WaveformShape: Shape {
    let peaks: [Float]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let n = peaks.count
        guard n > 0, rect.width > 1 else { return p }
        let cols = Int(rect.width / 2)
        let mid = rect.midY
        for x in 0..<max(1, cols) {
            let i0 = x * n / cols, i1 = max(i0 + 1, (x + 1) * n / cols)
            var m: Float = 0
            var i = i0
            while i < min(i1, n) { m = max(m, peaks[i]); i += 1 }
            let h = CGFloat(m) * rect.height / 2
            p.addRect(CGRect(x: rect.minX + CGFloat(x) * 2, y: mid - h, width: 1.4, height: max(0.6, 2 * h)))
        }
        return p
    }
}

struct NoticeBar: View {
    @EnvironmentObject var s: Studio
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(s.notice ?? "Spasi = putar/jeda, R = rekam. Klik gelombang untuk pindah posisi.")
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if s.lastExport != nil {
                Button("Tampilkan di Finder") { s.revealLastExport() }.controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Palette.panel.opacity(0.6))
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Float
    var range: ClosedRange<Double> = 0...1
    var format: (Float) -> String = { String(format: "%.0f%%", $0 * 100) }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 12))
                Spacer()
                Text(format(value)).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(value) }, set: { value = Float($0) }), in: range).controlSize(.small)
        }
    }
}

struct SidePanel: View {
    @EnvironmentObject var s: Studio

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                recordSection
                alignSection
                if !s.takes.isEmpty { takesSection }
                soundSection
                exportSection
            }
            .padding(12)
        }
    }

    private var recordSection: some View {
        PanelSection(title: "Rekam", icon: "mic.fill") {
            Picker("Mikrofon", selection: $s.selectedInput) {
                Text("Bawaan sistem").tag(AudioDeviceID(0))
                ForEach(s.inputDevices) { d in Text(d.name).tag(d.id) }
            }
            .controlSize(.small)
            LabeledSlider(title: "Vokal asli di headphone saat merekam", value: $s.guideVolume)
            Text(s.selectedInputIsBluetooth
                 ? "Mikrofon Bluetooth (mis. AirPods) menurunkan kualitas suara. Lebih baik pakai mikrofon kabel/USB."
                 : "Pakai headphone supaya musik tidak ikut terekam. Rekaman dimulai dari posisi garis putih.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Button("Impor rekaman…") { s.importTakePanel() }.controlSize(.small)
                Button { s.refreshDevices() } label: { Image(systemName: "arrow.clockwise") }
                    .controlSize(.small).help("Muat ulang daftar mikrofon")
            }
        }
    }

    private var alignSection: some View {
        PanelSection(title: "Penyelarasan otomatis", icon: "wand.and.stars") {
            LabeledSlider(title: "Ketepatan waktu", value: $s.settings.time)
            LabeledSlider(title: "Koreksi nada", value: $s.settings.pitch)
            Picker("Nada", selection: $s.settings.mode) {
                ForEach(AlignSettings.PitchMode.allCases) { m in Text(m.title).tag(m) }
            }
            .controlSize(.small)
            Text("Kecepatan koreksi nada").font(.system(size: 12))
            Picker("", selection: $s.settings.speed) {
                ForEach(AlignSettings.Speed.allCases) { m in Text(m.title).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            Toggle("Samakan keras suara dengan vokal asli", isOn: $s.settings.matchLevel).controlSize(.small)
            Toggle("Hapus jeda (latensi) otomatis", isOn: $s.settings.autoLatency).controlSize(.small)
            LabeledSlider(title: "Peredam derau saat diam", value: $s.settings.gate)
            Button {
                s.alignTakes()
            } label: {
                Label("Terapkan ke semua rekaman", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.regular)
            .disabled(s.takes.isEmpty || s.busy != nil || s.isRecording)
            if let r = s.lastReport {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hasil rekaman terakhir").font(.system(size: 11, weight: .semibold))
                    Text("Nada dasar lagu: \(r.keyText)")
                    Text(String(format: "Jeda rekaman disesuaikan: %.0f ms", abs(r.latency_ms)))
                    Text(String(format: "Koreksi waktu rata-rata: %.0f ms (maks %.0f ms)", r.mean_time_shift_ms, r.max_time_shift_ms))
                    Text(String(format: "Sebelumnya meleset ±%.0f sen dari melodi asli", r.before_offkey_cents))
                    Text(String(format: "Koreksi nada rata-rata: %.0f sen", r.mean_pitch_shift_cents))
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private var takesSection: some View {
        PanelSection(title: "Rekaman", icon: "list.bullet") {
            ForEach(Array(s.takes.enumerated()), id: \.element.id) { i, t in
                HStack {
                    Circle().fill(Palette.mine).frame(width: 6, height: 6)
                    Text("Rekaman \(i + 1)").font(.system(size: 12, weight: .medium))
                    Text("\(Studio.mmss(Double(t.start) / AudioIO.sr))–\(Studio.mmss(Double(t.start) / AudioIO.sr + t.duration))")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    Spacer()
                    Button { s.removeTake(t.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Hapus rekaman ini")
                }
            }
            Text("Rekaman baru menimpa bagian lagu yang sama, jadi kamu bisa merekam ulang bagian tertentu saja.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var soundSection: some View {
        PanelSection(title: "Suara", icon: "slider.horizontal.3") {
            LabeledSlider(title: "Gema pada suaraku", value: $s.mix.reverb, range: 0...60,
                          format: { String(format: "%.0f", $0) })
            Toggle("Kompresor (suara lebih rata dan jelas)", isOn: $s.mix.compressor).controlSize(.small)
            Picker("Kualitas pemisahan", selection: $s.quality) {
                Text("Standar").tag(0)
                Text("Tinggi (2x lebih lama)").tag(1)
            }
            .controlSize(.small)
            .help("Berlaku saat membuka lagu berikutnya")
            Toggle("Percepat AI dengan GPU/Neural Engine", isOn: $s.accelerate).controlSize(.small)
                .help("Bila gagal, otomatis kembali memakai CPU")
        }
    }

    private var exportSection: some View {
        PanelSection(title: "Simpan", icon: "square.and.arrow.up") {
            Picker("Format", selection: $s.exportFormat) {
                ForEach(ExportFormat.allCases) { f in Text(f.title).tag(f) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            Text(s.exportFormat == .mp3 ? "MP3 320 kbps, bisa diputar di mana saja."
                 : s.exportFormat == .wav ? "WAV 24-bit, kualitas penuh (berkas besar)." : "M4A (AAC 256 kbps), kecil dan jernih.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            ForEach(ExportKind.allCases) { k in
                Button {
                    s.export(k)
                } label: {
                    Text(k.title).frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .disabled(s.busy != nil || s.isRecording)
            }
        }
    }
}

struct BusyOverlay: View {
    let state: BusyState
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(state.message).font(.system(size: 15, weight: .semibold))
                if let p = state.progress {
                    ProgressView(value: p).frame(width: 320)
                    Text("\(Int(p * 100))%").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                if !state.detail.isEmpty {
                    Text(state.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if let c = state.cancel {
                    Button("Batal") { c.cancel() }.controlSize(.small)
                }
            }
            .padding(26)
            .background(RoundedRectangle(cornerRadius: 16).fill(Palette.panel))
        }
    }
}
