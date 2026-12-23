import AVFoundation
import AudioToolbox
import Foundation

enum TrackID: Int, CaseIterable, Identifiable {
    case music, original, mine
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .music: return "Musik"
        case .original: return "Vokal asli"
        case .mine: return "Suaraku"
        }
    }
}

struct MixSettings: Equatable {
    var volume: [TrackID: Float] = [.music: 1, .original: 1, .mine: 1]
    var muted: [TrackID: Bool] = [:]
    var solo: [TrackID: Bool] = [:]
    var reverb: Float = 18          // 0..100 (% basah)
    var compressor = true

    func gain(_ t: TrackID) -> Float {
        if muted[t] == true { return 0 }
        if solo.values.contains(true) && solo[t] != true { return 0 }
        return volume[t] ?? 1
    }
}

private func appleUnit(_ subType: OSType) -> AudioComponentDescription {
    AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: subType,
                              componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
}

/// Rangkaian mixer: Musik + Vokal asli + Suaraku (kompresor + gema) -> limiter.
final class MixGraph {
    let music = AVAudioPlayerNode()
    let original = AVAudioPlayerNode()
    let mine = AVAudioPlayerNode()
    let mineMixer = AVAudioMixerNode()
    let comp = AVAudioUnitEffect(audioComponentDescription: appleUnit(kAudioUnitSubType_DynamicsProcessor))
    let reverb = AVAudioUnitReverb()
    let bus = AVAudioMixerNode()
    let limiter = AVAudioUnitEffect(audioComponentDescription: appleUnit(kAudioUnitSubType_PeakLimiter))

    init(engine: AVAudioEngine) {
        for n in [music, original, mine, mineMixer, comp, reverb, bus, limiter] as [AVAudioNode] { engine.attach(n) }
        let st = AudioIO.stereo
        engine.connect(music, to: bus, format: st)
        engine.connect(original, to: bus, format: st)
        engine.connect(mine, to: mineMixer, format: AudioIO.mono)
        engine.connect(mineMixer, to: comp, format: st)
        engine.connect(comp, to: reverb, format: st)
        engine.connect(reverb, to: bus, format: st)
        engine.connect(bus, to: limiter, format: st)
        engine.connect(limiter, to: engine.mainMixerNode, format: st)
        reverb.loadFactoryPreset(.mediumHall)
        let au = comp.audioUnit
        AudioUnitSetParameter(au, AudioUnitParameterID(kDynamicsProcessorParam_Threshold), kAudioUnitScope_Global, 0, -24, 0)
        AudioUnitSetParameter(au, AudioUnitParameterID(kDynamicsProcessorParam_HeadRoom), kAudioUnitScope_Global, 0, 6, 0)
        AudioUnitSetParameter(au, AudioUnitParameterID(kDynamicsProcessorParam_AttackTime), kAudioUnitScope_Global, 0, 0.008, 0)
        AudioUnitSetParameter(au, AudioUnitParameterID(kDynamicsProcessorParam_ReleaseTime), kAudioUnitScope_Global, 0, 0.15, 0)
        AudioUnitSetParameter(au, 6 /* overall gain (dB) */, kAudioUnitScope_Global, 0, 4, 0)
    }

    func node(_ t: TrackID) -> AVAudioPlayerNode {
        switch t {
        case .music: return music
        case .original: return original
        case .mine: return mine
        }
    }

    func apply(_ m: MixSettings) {
        music.volume = m.gain(.music)
        original.volume = m.gain(.original)
        mine.volume = m.gain(.mine)
        reverb.wetDryMix = m.reverb
        comp.bypass = !m.compressor
    }
}

final class PlaybackEngine {
    let engine = AVAudioEngine()
    let graph: MixGraph
    private(set) var files: [TrackID: AVAudioFile] = [:]
    private(set) var isPlaying = false
    private var startFrame: AVAudioFramePosition = 0
    private var token = 0
    var onFinished: (() -> Void)?

    init() {
        graph = MixGraph(engine: engine)
        engine.prepare()
    }

    func setFile(_ url: URL?, for t: TrackID) {
        if let url = url { files[t] = try? AVAudioFile(forReading: url) } else { files[t] = nil }
    }

    /// Mulai memutar dari frame tertentu. Mengembalikan host time saat sampel pertama dimainkan.
    @discardableResult
    func play(from frame: AVAudioFramePosition, startDelay: Double = 0.06) throws -> UInt64 {
        stop()
        if !engine.isRunning { try engine.start() }
        token += 1
        let my = token
        for t in TrackID.allCases {
            guard let f = files[t] else { continue }
            let n = graph.node(t)
            if frame < f.length {
                n.scheduleSegment(f, startingFrame: frame, frameCount: AVAudioFrameCount(f.length - frame), at: nil,
                                  completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    guard t == .music else { return }
                    DispatchQueue.main.async {
                        guard let self = self, self.token == my, self.isPlaying else { return }
                        self.isPlaying = false
                        self.onFinished?()
                    }
                }
            }
        }
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: startDelay)
        let when = AVAudioTime(hostTime: host)
        for t in TrackID.allCases where files[t] != nil { graph.node(t).play(at: when) }
        startFrame = frame
        isPlaying = true
        return host
    }

    func stop() {
        token += 1
        for t in TrackID.allCases { graph.node(t).stop() }
        isPlaying = false
    }

    var currentFrame: AVAudioFramePosition {
        guard isPlaying, let nt = graph.music.lastRenderTime, let pt = graph.music.playerTime(forNodeTime: nt) else {
            return startFrame
        }
        return startFrame + max(0, pt.sampleTime)
    }

    var outputLatency: Double { engine.outputNode.presentationLatency }

    /// Merender campuran secara offline ke berkas (M4A/WAV) dengan pengaturan mixer yang sama.
    static func render(files: [TrackID: URL], mix: MixSettings, frames: AVAudioFramePosition, to url: URL,
                       wav: Bool, progress: (Float) -> Void) throws {
        let eng = AVAudioEngine()
        try eng.enableManualRenderingMode(.offline, format: AudioIO.stereo, maximumFrameCount: 4096)
        let g = MixGraph(engine: eng)
        g.apply(mix)
        try eng.start()
        var opened: [TrackID: AVAudioFile] = [:]
        for (t, u) in files {
            let f = try AVAudioFile(forReading: u)
            opened[t] = f
            g.node(t).scheduleFile(f, at: nil)
        }
        for t in opened.keys { g.node(t).play() }
        guard let out = AVAudioPCMBuffer(pcmFormat: eng.manualRenderingFormat, frameCapacity: 4096) else {
            throw EngineError.message("Memori tidak cukup.")
        }
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: AudioIO.settings(wav: wav), commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        let total = frames + 44100  // ekor gema 1 dtk
        var stalls = 0
        while eng.manualRenderingSampleTime < total {
            let n = AVAudioFrameCount(min(4096, total - eng.manualRenderingSampleTime))
            let st = try eng.renderOffline(n, to: out)
            switch st {
            case .success:
                try file.write(from: out)
                stalls = 0
            case .error:
                throw EngineError.message("Render audio gagal.")
            default:
                stalls += 1
                if stalls > 100 { throw EngineError.message("Render audio macet.") }
            }
            progress(Float(eng.manualRenderingSampleTime) / Float(total))
        }
        eng.stop()
    }
}
