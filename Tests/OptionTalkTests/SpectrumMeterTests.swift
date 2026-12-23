import XCTest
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
}
