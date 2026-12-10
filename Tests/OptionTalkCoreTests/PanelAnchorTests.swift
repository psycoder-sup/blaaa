import Foundation
import CoreGraphics
import XCTest
import OptionTalkCore

final class PanelAnchorTests: XCTestCase {
    func testExpansionKeepsBottomCenterAboveDock() {
        let visible = CGRect(x: 0, y: 40, width: 1000, height: 700)
        let anchor = PanelAnchor(display: "primary", bottomCenter: CGPoint(x: 500, y: 56), visibleFrame: visible)

        XCTAssertEqual(anchor.frame(size: CGSize(width: 154, height: 42), in: visible), CGRect(x: 423, y: 56, width: 154, height: 42))
        XCTAssertEqual(anchor.frame(size: CGSize(width: 306, height: 500), in: visible), CGRect(x: 347, y: 56, width: 306, height: 500))
    }

    func testExpansionAtTopAndRightClampsWithoutMovingChipAnchor() {
        let visible = CGRect(x: 0, y: 40, width: 1000, height: 700)
        let anchor = PanelAnchor(display: "primary", bottomCenter: CGPoint(x: 900, y: 650), visibleFrame: visible)

        XCTAssertEqual(anchor.frame(size: CGSize(width: 306, height: 500), in: visible), CGRect(x: 694, y: 240, width: 306, height: 500))
        XCTAssertEqual(anchor.frame(size: CGSize(width: 154, height: 42), in: visible), CGRect(x: 823, y: 650, width: 154, height: 42))
    }

    func testSavedPositionFollowsDisplayOriginAndClampsAfterResolutionChange() throws {
        let original = CGRect(x: -1200, y: 80, width: 1200, height: 840)
        let anchor = PanelAnchor(display: "external", bottomCenter: CGPoint(x: -250, y: 176), visibleFrame: original)
        let restored = try JSONDecoder().decode(PanelAnchor.self, from: JSONEncoder().encode(anchor))
        let compact = CGSize(width: 154, height: 42)

        XCTAssertEqual(restored.display, "external")
        let rearranged = CGRect(x: 1000, y: -400, width: 1200, height: 840)
        XCTAssertEqual(restored.frame(size: compact, in: rearranged), CGRect(x: 1873, y: -304, width: 154, height: 42))
        let smaller = CGRect(x: 1000, y: -400, width: 680, height: 300)
        XCTAssertEqual(restored.frame(size: compact, in: smaller), CGRect(x: 1526, y: -304, width: 154, height: 42))
    }

    func testOversizedWindowFitsEntirelyWithinUsableScreen() {
        let visible = CGRect(x: -400, y: -100, width: 240, height: 210)
        let anchor = PanelAnchor(display: "small", bottomCenter: CGPoint(x: 100, y: -190), visibleFrame: visible)

        XCTAssertEqual(anchor.frame(size: CGSize(width: 264, height: 460), in: visible), visible)
    }
}
