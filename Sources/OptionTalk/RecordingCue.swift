import AVFoundation
import CoreAudio

enum RecordingCue: Equatable {
    case start, stop

    var wave: Data {
        let sampleRate = 24_000
        let frameCount = self == .start ? 1_296 : 1_632
        let first = self == .start ? 740.0 : 800.0
        let last = self == .start ? 1_250.0 : 420.0
        let duration = Double(frameCount) / Double(sampleRate)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + frameCount * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(frameCount * 2))
        for frame in 0..<frameCount {
            let position = Double(frame) / Double(frameCount - 1)
            let angle = 2 * Double.pi * duration * (first * position + (last - first) * position * position / 2)
            let envelope = min(position / 0.09, 1) * pow(1 - position, 2)
            append(Int16((0.13 * Double(Int16.max) * envelope * sin(angle)).rounded()))
        }
        return data
    }
}

final class RecordingCuePlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Blaaa.recordingCue", qos: .userInitiated)
    private let lock = NSLock()
    private var revision = 0
    private var player: AVAudioPlayer?

    func update(_ cue: RecordingCue?) {
        let pending = lock.withLock {
            revision += 1
            return revision
        }
        queue.async { [self] in
            player?.stop()
            player = nil
            let defaults = UserDefaults.standard
            let soundSetting = "com.apple.sound.uiaudio.enabled"
            guard let cue, lock.withLock({ revision == pending }),
                  defaults.object(forKey: soundSetting) as? Bool != false,
                  CFPreferencesCopyAppValue(soundSetting as CFString, "com.apple.systemsound" as CFString) as? Bool != false
            else { return }
            let volume = defaults.object(forKey: "com.apple.sound.beep.volume") as? Float ?? 1
            guard volume > 0 else { return }
            let device = Self.outputDevice(headphonesOnly: cue == .start)
            // An open speaker would play the start cue into the live microphone.
            guard cue == .stop || device != nil, let sound = try? AVAudioPlayer(data: cue.wave) else { return }
            sound.currentDevice = device
            sound.volume = min(volume, 1)
            guard sound.prepareToPlay(), lock.withLock({ revision == pending }) else { return }
            if sound.play() { player = sound }
        }
    }

    private static func outputDevice(headphonesOnly: Bool) -> String? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        guard read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, into: &device),
              device != kAudioObjectUnknown, !headphonesOnly || isHeadphoneOutput(device) else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: uid))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func isHeadphoneOutput(_ device: AudioDeviceID) -> Bool {
        var source: UInt32 = 0
        if read(device, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput, into: &source),
           source == 0x6864706E { return true } // 'hdpn'
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioStreamID>.stride else { return false }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.stride)
        let status = streams.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return kAudioHardwareBadPropertySizeError }
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, base)
        }
        return status == noErr && streams.allSatisfy { stream in
            var terminal: UInt32 = 0
            return read(stream, kAudioStreamPropertyTerminalType, into: &terminal)
                && terminal == kAudioStreamTerminalTypeHeadphones
        }
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, into value: inout UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}
