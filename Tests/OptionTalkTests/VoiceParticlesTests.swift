import CoreGraphics
@testable import OptionTalk
import XCTest

final class VoiceParticlesTests: XCTestCase {
    func testMoteTravelsFromDotAndConvergesOnItsGlyph() throws {
        let dot = CGPoint(x: 40, y: 65)
        let glyph = CGPoint(x: 150, y: 22)
        for target in [glyph, CGPoint(x: 22, y: 120)] {
            let start = try XCTUnwrap(VoiceParticleFlight.sample(elapsed: 0, index: 0, origin: dot, target: target))
            let middle = try XCTUnwrap(VoiceParticleFlight.sample(elapsed: 0.060, index: 0, origin: dot, target: target))
            let end = try XCTUnwrap(VoiceParticleFlight.sample(elapsed: 0.120, index: 0, origin: dot, target: target))
            XCTAssertEqual(start.point, dot)
            XCTAssertNotEqual(middle.point, start.point)
            XCTAssertEqual(end.point.x, target.x, accuracy: 4)
            XCTAssertEqual(end.point.y, target.y, accuracy: 3)
            XCTAssertLessThan(end.diameter, start.diameter)
            XCTAssertGreaterThan(end.glintOpacity, 0)
        }
    }

    func testStaggeredGlyphsFinishWithinOneBurst() {
        let dot = CGPoint(x: 40, y: 65)
        let glyph = CGPoint(x: 150, y: 22)
        let last = VoiceParticleFlight.capacity - 1
        XCTAssertNotNil(VoiceParticleFlight.sample(elapsed: 0.060, index: 0, origin: dot, target: glyph))
        XCTAssertNil(VoiceParticleFlight.sample(elapsed: 0.060, index: last, origin: dot, target: glyph))
        XCTAssertEqual(GlyphFormation.ink(elapsed: 0.120, index: 0), 0.81, accuracy: 0.02)
        XCTAssertEqual(GlyphFormation.ink(elapsed: 0.120, index: last), 0.15, accuracy: 0.01)
        for index in 0...last {
            XCTAssertNil(VoiceParticleFlight.sample(elapsed: 0.270, index: index, origin: dot, target: glyph))
            XCTAssertEqual(GlyphFormation.ink(elapsed: 0.270, index: index), 1)
        }
    }
}
