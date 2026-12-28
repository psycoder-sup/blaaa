import XCTest
import AVFoundation
import Speech
@testable import OptionTalk

final class SpectrumMeterTests: XCTestCase {
    func testEqualAmplitudeTonesSelectIndependentBandsAtActiveRates() {
        for rate in [16000.0, 44100, 48000] {
            for (lane, frequency) in [160.0, 375, 750, 1500, 2600, 4000, 6400].enumerated() {
                let samples = (0..<2048).map { 0.15 * sin(2 * Double.pi * frequency * Double($0) / rate) }
                let bands = SpectrumMeter.measure(samples, sampleRate: rate)
                XCTAssertEqual(bands.firstIndex(of: bands.max()!), lane, "rate \(rate), frequency \(frequency)")
            }
        }
    }
    func testSilenceAndInvalidRateAreZero() {
        XCTAssertEqual(SpectrumMeter.measure(Array(repeating: 0, count: 2048), sampleRate: 48000), Array(repeating: 0, count: 7))
        XCTAssertEqual(SpectrumMeter.measure([1], sampleRate: 0), Array(repeating: 0, count: 7))
    }
    func testPCMFeedsBothProductionInputMeters() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
        buffer.frameLength = 2048
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<2048 { samples[index] = Float(0.15 * sin(2 * Double.pi * 1500 * Double(index) / 48000)) }
        let stream = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        let analyzerFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false))
        let apple = AudioBridge(format: analyzerFormat, continuation: stream.continuation)
        let nano = try NanoAudioInput(format: format)
        apple.feed(buffer)
        nano.feed(buffer)
        for _ in 0..<100 {
            if apple.inputBands.mid > 0 && nano.inputBands.mid > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        for bands in [apple.inputBands, nano.inputBands] {
            XCTAssertGreaterThan(bands.mid, 0)
            XCTAssertEqual(bands.levels.firstIndex(of: bands.levels.max()!), 3)
        }
        nano.end()
        stream.continuation.finish()
    }

    func testStereoLanesAreIndependentOfChannelOrderAndPhase() async throws {
        for interleaved in [false, true] {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                     channels: 2, interleaved: interleaved))
            for (first, second, expected) in [(0.0, 5640.0, 6), (5640.0, 0.0, 6), (5640.0, -5640.0, 6)] {
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
                buffer.frameLength = 2048
                let channels = try XCTUnwrap(buffer.floatChannelData)
                for frame in 0..<Int(buffer.frameLength) {
                    channels[0][frame * buffer.stride] = Float(0.12 * sin(2 * .pi * first * Double(frame) / 48_000))
                    channels[1][frame * buffer.stride] = Float(0.12 * sin(2 * .pi * second * Double(frame) / 48_000))
                }
                let meter = SpectrumMeter()
                meter.feed(buffer)
                for _ in 0..<100 where meter.snapshot == .zero {
                    try await Task.sleep(for: .milliseconds(2))
                }
                let bands = meter.snapshot.levels
                XCTAssertEqual(bands.firstIndex(of: try XCTUnwrap(bands.max())), expected)
                XCTAssertGreaterThan(bands[expected], 0.3)
            }
        }
    }

    func testFileSpeechThroughBothProductionMeters() async throws {
        guard let path = ProcessInfo.processInfo.environment["BLAAA_TEST_SPEECH_FILE"] else {
            throw XCTSkip("Set BLAAA_TEST_SPEECH_FILE to an isolated synthesized fixture")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false))
        let stream = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        let apple = AudioBridge(format: format, continuation: stream.continuation)
        let nano = try NanoAudioInput(format: file.processingFormat)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048))
        var appleSamples: [BandSnapshot] = [], nanoSamples: [BandSnapshot] = []
        while file.framePosition < file.length {
            try file.read(into: buffer)
            apple.feed(buffer); nano.feed(buffer)
            try await Task.sleep(for: .milliseconds(5))
            appleSamples.append(apple.inputBands); nanoSamples.append(nano.inputBands)
        }
        for samples in [appleSamples, nanoSamples] {
            XCTAssertTrue(samples.contains { ($0.levels.max() ?? 0) > 0.1 })
            XCTAssertTrue(samples.contains { Set($0.levels).count > 3 })
            XCTAssertGreaterThan(samples.filter { $0 != samples.first }.count, 2)
        }
        nano.end(); stream.continuation.finish()
    }

}
