import CoreGraphics
import Foundation
import XCTest
import OptionTalkCore

final class CompactPanelLayoutTests: XCTestCase {
    func testPreviewFitsEveryEdgeWithoutMovingChip() throws {
        let visible = CGRect(x: -1440, y: 40, width: 1440, height: 870)
        let points = [
            CGPoint(x: visible.minX + 42, y: visible.minY + 16),
            CGPoint(x: visible.maxX - 42, y: visible.minY + 16),
            CGPoint(x: visible.minX + 42, y: visible.maxY - 35),
            CGPoint(x: visible.maxX - 42, y: visible.maxY - 35),
            CGPoint(x: visible.midX, y: visible.maxY - 32),
            CGPoint(x: visible.minX, y: visible.midY),
            CGPoint(x: visible.maxX, y: visible.midY)
        ]
        for point in points {
            let anchor = PanelAnchor(display: "external", bottomCenter: point, visibleFrame: visible)
            let idle = CompactPanelLayout(anchor: anchor, visible: visible, showsPreview: false)
            let live = CompactPanelLayout(anchor: anchor, visible: visible, showsPreview: true)
            let preview = try XCTUnwrap(live.preview)
            XCTAssertEqual(live.chip, idle.chip, "Chip moved from \(point)")
            XCTAssertFalse(live.chip.intersects(preview))
            XCTAssertTrue(visible.contains(live.frame))
            XCTAssertEqual(preview.size, CGSize(width: 336, height: CompactPanelLayout.previewHeight))
            if point.y > visible.midY {
                XCTAssertLessThan(preview.maxY, live.chip.minY)
            } else {
                XCTAssertGreaterThan(preview.minY, live.chip.maxY)
            }

            let dropped = PanelAnchor(display: "external", bottomCenter: CGPoint(x: live.chip.midX, y: live.chip.minY), visibleFrame: visible)
            let restored = try JSONDecoder().decode(PanelAnchor.self, from: JSONEncoder().encode(dropped))
            XCTAssertEqual(CompactPanelLayout(anchor: restored, visible: visible, showsPreview: false).chip, idle.chip)
        }
    }

    func testNarrowDisplayFitsPreviewHorizontally() throws {
        let visible = CGRect(x: 0, y: -300, width: 200, height: 300)
        let anchor = PanelAnchor(display: "narrow", bottomCenter: CGPoint(x: 40, y: -280), visibleFrame: visible)
        let layout = CompactPanelLayout(anchor: anchor, visible: visible, showsPreview: true)
        XCTAssertTrue(visible.contains(layout.frame))
        XCTAssertEqual(try XCTUnwrap(layout.preview).width, 196)
    }

    func testCaretLayoutKeepsTheWholePreviewOnTheSameSideOfTarget() throws {
        let visible = CGRect(x: -1440, y: 900, width: 1440, height: 870)
        for (target, below) in [
            (CGRect(x: -4, y: 1600, width: 0, height: 16), true),
            (CGRect(x: -1436, y: 906, width: 200, height: 21), false)
        ] {
            let live = try XCTUnwrap(CompactPanelLayout(target: target, display: "upper", visible: visible, showsPreview: true))
            let preparing = try XCTUnwrap(CompactPanelLayout(target: target, display: "upper", visible: visible, showsPreview: false))
            XCTAssertEqual(live.chip, preparing.chip)
            XCTAssertTrue(visible.contains(live.frame))
            if below {
                XCTAssertLessThan(live.frame.maxY, target.minY)
                XCTAssertLessThan(try XCTUnwrap(live.preview).maxY, live.chip.minY)
            } else {
                XCTAssertGreaterThan(live.frame.minY, target.maxY)
                XCTAssertGreaterThan(try XCTUnwrap(live.preview).minY, live.chip.maxY)
            }
        }
        let tallField = visible.insetBy(dx: 100, dy: 30)
        XCTAssertNil(CompactPanelLayout(target: tallField, display: "upper", visible: visible, showsPreview: false))
    }
}
