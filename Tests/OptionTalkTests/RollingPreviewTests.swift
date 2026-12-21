import CoreGraphics
@testable import OptionTalk
import XCTest

final class RollingPreviewTests: XCTestCase {
    func testSentenceAdvancesOnceAndRevisionsKeepTheCurrentRow() {
        var preview = RollingPreview()
        XCTAssertFalse(preview.update("첫 문장입니다.", width: 280))
        XCTAssertEqual(preview.rows.map(\.text), ["첫 문장입니다."])
        XCTAssertTrue(preview.update("첫 문장입니다. 두 번째 줄", width: 280))
        let ids = preview.rows.map(\.id)
        XCTAssertFalse(preview.update("첫 문장입니다. 두 번째 문장입니다", width: 280))
        XCTAssertEqual(preview.rows.map(\.id), ids)
        XCTAssertEqual(preview.rows.map(\.text), ["첫 문장입니다.", "두 번째 문장입니다"])
    }

    func testRolloverKeepsOverlappingRowsAndIntentionalRepeats() {
        var preview = RollingPreview()
        _ = preview.update("첫 번째 문장입니다. 두 번째 문장입니다.", width: 280)
        _ = preview.update("첫 번째 문장입니다. 두 번째 문장입니다. 다시 말해 볼까요", width: 280)
        let ids = preview.rows.map(\.id)
        XCTAssertFalse(preview.update("… 두 번째 문장입니다. 다시 말해 볼까요?", width: 280))
        XCTAssertEqual(preview.rows.map(\.id), ids)
        XCTAssertTrue(preview.update("… 두 번째 문장입니다. 다시 말해 볼까요? 다시 말해 볼까요?", width: 280))
        XCTAssertEqual(preview.rows.map(\.text), ["두 번째 문장입니다.", "다시 말해 볼까요?", "다시 말해 볼까요?"])
        XCTAssertEqual(preview.rows.first?.id, ids[1])
        XCTAssertEqual(preview.rows.dropFirst().first?.id, ids[2])
    }

    func testLatePunctuationRevisionDoesNotCreateAnExtraRow() {
        var preview = RollingPreview()
        _ = preview.update("이번 문장을 고칩니다. 그리고 계속", width: 280)
        XCTAssertFalse(preview.update("이번 문장을 고칩니다 그리고 계속합니다", width: 280))
        XCTAssertEqual(preview.rows.map(\.text), ["이번 문장을 고칩니다 그리고 계속합니다"])
    }

    func testKoreanWrapsByRenderedWidthAndKeepsOnlyThreeRows() {
        let unit = "가나다라마바사아자차카타파하"
        let text = String(repeating: unit, count: 10)
        var preview = RollingPreview()
        _ = preview.update(unit, width: 120)
        XCTAssertTrue(preview.update(text, width: 120))
        XCTAssertEqual(preview.rows.count, 3)
        XCTAssertTrue(text.hasSuffix(preview.rows.map(\.text).joined()))
        XCTAssertFalse(preview.update(text, width: 120))

        var wider = RollingPreview()
        _ = wider.update(text, width: 280)
        XCTAssertGreaterThan(wider.rows[0].text.count, preview.rows[0].text.count)
        XCTAssertTrue(text.hasSuffix(wider.rows.map(\.text).joined()))
    }

    func testAXCoordinatesUseThePrimaryTopForEveryDisplay() {
        let ax = CGRect(x: -1280, y: -520, width: 0, height: 20)
        XCTAssertEqual(CaretGeometry.appKitBounds(ax, primaryTop: 900),
                       CGRect(x: -1280, y: 1400, width: 0, height: 20))
    }
}
