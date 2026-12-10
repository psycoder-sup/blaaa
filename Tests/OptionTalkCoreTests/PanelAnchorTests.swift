import Foundation
import CoreGraphics
import XCTest
import OptionTalkCore

final class PanelAnchorTests: XCTestCase {
    func testExpansionNearBottomEdgeDoesNotMoveCompactAnchor() {
        let visible = CGRect(x: 0, y: 40, width: 1000, height: 700)
        let anchor = PanelAnchor(display: "primary", topLeft: CGPoint(x: 700, y: 170), visibleFrame: visible)
        let compact = CGSize(width: 264, height: 114)

        XCTAssertEqual(anchor.frame(size: CGSize(width: 264, height: 460), in: visible).minY, visible.minY)
        XCTAssertEqual(anchor.frame(size: compact, in: visible), CGRect(x: 700, y: 56, width: 264, height: 114))
    }

    func testSavedPositionFollowsDisplayOriginAndClampsAfterResolutionChange() throws {
        let original = CGRect(x: -1200, y: 80, width: 1200, height: 840)
        let anchor = PanelAnchor(display: "external", topLeft: CGPoint(x: -360, y: 700), visibleFrame: original)
        let restored = try JSONDecoder().decode(PanelAnchor.self, from: JSONEncoder().encode(anchor))
        let compact = CGSize(width: 264, height: 114)

        XCTAssertEqual(restored.display, "external")
        let rearranged = CGRect(x: 1000, y: -400, width: 1200, height: 840)
        XCTAssertEqual(restored.frame(size: compact, in: rearranged), CGRect(x: 1840, y: 106, width: 264, height: 114))
        let smaller = CGRect(x: 1000, y: -400, width: 680, height: 300)
        XCTAssertEqual(restored.frame(size: compact, in: smaller), CGRect(x: 1416, y: -400, width: 264, height: 114))
    }

    func testOversizedWindowFitsEntirelyWithinUsableScreen() {
        let visible = CGRect(x: -400, y: -100, width: 240, height: 210)
        let anchor = PanelAnchor(display: "small", topLeft: CGPoint(x: 100, y: -190), visibleFrame: visible)

        XCTAssertEqual(anchor.frame(size: CGSize(width: 264, height: 460), in: visible), visible)
    }
}
