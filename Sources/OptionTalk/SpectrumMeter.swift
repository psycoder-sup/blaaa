import AVFoundation

/// At most one owned PCM window is pending. Recognition never waits for the FFT.
final class SpectrumMeter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "OptionTalk.spectrum", qos: .utility)
    private let lock = NSLock()
    private var pending = false
    private var value = BandSnapshot.zero
    private var previous = [Double](repeating: 0, count: 7)
    var snapshot: BandSnapshot { lock.withLock { value } }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format.channelCount > 0, buffer.format.sampleRate > 0, lock.try() else { return }
        guard !pending else { lock.unlock(); return }
        pending = true
        lock.unlock()
        let count = min(2048, Int(buffer.frameLength))
        let rate = buffer.format.sampleRate
        // Own the samples before returning the reusable tap buffer.
        let channels: [[Double]]
        if let input = buffer.floatChannelData {
            channels = Self.copyChannels(input, buffer, count: count) { Double($0) }
        } else if let input = buffer.int16ChannelData {
            channels = Self.copyChannels(input, buffer, count: count) { Double($0) / 32768 }
        } else if let input = buffer.int32ChannelData {
            channels = Self.copyChannels(input, buffer, count: count) { Double($0) / 2147483648 }
        } else {
            lock.withLock { pending = false }
            return
        }
        queue.async { [self] in
            var measured = Self.measure(channels[0], sampleRate: rate)
            for channel in channels.dropFirst() {
                let channelBands = Self.measure(channel, sampleRate: rate)
                for lane in measured.indices { measured[lane] = max(measured[lane], channelBands[lane]) }
            }
            for lane in 0..<7 {
                let coefficient = measured[lane] > previous[lane] ? 0.7 : 0.22
                previous[lane] += coefficient * (measured[lane] - previous[lane])
            }
            lock.withLock { value = BandSnapshot(previous); pending = false }
        }
    }

    private static func copyChannels<Sample>(_ input: UnsafePointer<UnsafeMutablePointer<Sample>>,
                                             _ buffer: AVAudioPCMBuffer, count: Int,
                                             convert: (Sample) -> Double) -> [[Double]] {
        let stride = buffer.stride
        return (0..<Int(buffer.format.channelCount)).map { channel in
            (0..<count).map { convert(input[channel][$0 * stride]) }
        }
    }

    static func measure(_ samples: [Double], sampleRate: Double) -> [Double] {
        guard sampleRate > 0, samples.count >= 64 else { return Array(repeating: 0, count: 7) }
        var count = 1
        while count * 2 <= samples.count { count *= 2 }
        var real = [Double](repeating: 0, count: count)
        var imaginary = real
        for index in 0..<count {
            let sample = samples[index].isFinite ? samples[index] : 0
            real[index] = sample * (0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(count - 1)))
        }
        var reversed = 0
        for index in 1..<count {
            var bit = count >> 1
            while reversed & bit != 0 { reversed ^= bit; bit >>= 1 }
            reversed ^= bit
            if index < reversed { real.swapAt(index, reversed) }
        }
        var length = 2
        while length <= count {
            let angle = -2 * Double.pi / Double(length)
            let stepReal = cos(angle), stepImaginary = sin(angle)
            for start in stride(from: 0, to: count, by: length) {
                var wr = 1.0, wi = 0.0
                for offset in 0..<(length / 2) {
                    let a = start + offset, b = a + length / 2
                    let tr = wr * real[b] - wi * imaginary[b]
                    let ti = wr * imaginary[b] + wi * real[b]
                    real[b] = real[a] - tr; imaginary[b] = imaginary[a] - ti
                    real[a] += tr; imaginary[a] += ti
                    let next = wr * stepReal - wi * stepImaginary
                    wi = wr * stepImaginary + wi * stepReal; wr = next
                }
            }
            length *= 2
        }
        let edges = [80.0, 250, 500, 1000, 2000, 3200, 4800, 8000]
        var power = [Double](repeating: 0, count: 7)
        for bin in 1..<(count / 2) {
            let frequency = Double(bin) * sampleRate / Double(count)
            for lane in 0..<7 where frequency >= edges[lane] && frequency < min(edges[lane + 1], sampleRate / 2) {
                power[lane] += (real[bin] * real[bin] + imaginary[bin] * imaginary[bin]) * 16 / (3 * Double(count * count))
            }
        }
        return power.map { min(1, max(0, (10 * log10(max($0, 1e-12)) + 60) / 52)) }
    }
}
