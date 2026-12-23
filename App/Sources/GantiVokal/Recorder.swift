import AVFoundation
import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    let bluetooth: Bool
}

enum AudioDevices {
    private static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func inputs() -> [AudioDevice] {
        var a = addr(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            inputChannels(id) > 0 ? AudioDevice(id: id, name: name(id), bluetooth: isBluetooth(id)) : nil
        }
    }

    static func inputChannels(_ id: AudioDeviceID) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func name(_ id: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyName)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var result: CFString? = nil
        let st = withUnsafeMutablePointer(to: &result) { ptr in
            AudioObjectGetPropertyData(id, &a, 0, nil, &size, ptr)
        }
        if st == noErr, let s = result { return s as String }
        return "Mikrofon"
    }

    static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        var a = addr(kAudioDevicePropertyTransportType)
        var t: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &t) == noErr else { return false }
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    static func defaultInput() -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDefaultInputDevice)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0
        else { return nil }
        return id
    }
}

/// Merekam mikrofon ke mono 44,1 kHz, dengan cap waktu sampel pertama.
final class Recorder {
    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var firstHost: UInt64 = 0
    private var converter: AVAudioConverter?
    private var peak: Float = 0
    private(set) var inputLatency: Double = 0

    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        let p = peak
        peak *= 0.6
        return p
    }

    func start(device: AudioDeviceID?) throws {
        let eng = AVAudioEngine()
        let input = eng.inputNode
        if let dev = device, let au = input.audioUnit {
            var d = dev
            AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw EngineError.message("Mikrofon tidak ditemukan. Sambungkan mikrofon atau headset dulu.")
        }
        guard let monoSrc = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 1, interleaved: false)
        else { throw EngineError.message("Format mikrofon tidak didukung.") }
        converter = fmt.sampleRate == 44100 ? nil : AVAudioConverter(from: monoSrc, to: AudioIO.mono)
        converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(44100 * 240)
        firstHost = 0
        peak = 0
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, time in
            self?.handle(buf, time, monoSrc)
        }
        eng.prepare()
        try eng.start()
        inputLatency = input.presentationLatency
        engine = eng
    }

    private func handle(_ buf: AVAudioPCMBuffer, _ time: AVAudioTime, _ monoSrc: AVAudioFormat) {
        let n = Int(buf.frameLength)
        guard n > 0, let d = buf.floatChannelData,
              let m = AVAudioPCMBuffer(pcmFormat: monoSrc, frameCapacity: AVAudioFrameCount(n)) else { return }
        m.frameLength = AVAudioFrameCount(n)
        let ch = Int(buf.format.channelCount)
        // pilih kanal terkeras (antarmuka audio sering memakai satu kanal saja)
        var best = 0
        var bestE: Float = -1
        for c in 0..<ch {
            var e: Float = 0
            for i in stride(from: 0, to: n, by: 4) { e += d[c][i] * d[c][i] }
            if e > bestE { bestE = e; best = c }
        }
        let mp = m.floatChannelData![0]
        var pk: Float = 0
        for i in 0..<n {
            let s = d[best][i]
            mp[i] = s
            pk = max(pk, abs(s))
        }
        var out = m
        if let conv = converter {
            let cap = AVAudioFrameCount(Double(n) * 44100 / monoSrc.sampleRate) + 64
            guard let o = AVAudioPCMBuffer(pcmFormat: AudioIO.mono, frameCapacity: cap) else { return }
            var given = false
            conv.convert(to: o, error: nil) { _, st in
                if given {
                    st.pointee = .noDataNow
                    return nil
                }
                given = true
                st.pointee = .haveData
                return m
            }
            out = o
        }
        let cnt = Int(out.frameLength)
        lock.lock()
        if firstHost == 0 && time.isHostTimeValid { firstHost = time.hostTime }
        samples.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: cnt))
        peak = max(peak, pk)
        lock.unlock()
    }

    func stop() -> (samples: [Float], firstHostTime: UInt64) {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        lock.lock()
        defer { lock.unlock() }
        let s = samples
        samples = []
        return (s, firstHost)
    }
}
