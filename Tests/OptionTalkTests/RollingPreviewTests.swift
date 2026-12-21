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

    func testKoreanRolloverKeepsVisibleRowsThroughEarlyPunctuationRevision() {
        var preview = RollingPreview()
        _ = preview.update("첫 번째 문장입니다. 오늘 회의에서 제안합니다. 같은 말을 합니다.", width: 270)
        _ = preview.update("첫 번째 문장입니다. 오늘 회의에서 제안합니다. 같은 말을 합니다. 다시 말합니다.", width: 270)
        let retained = Array(preview.rows.suffix(2))
        let revised = "… 회의에서, 제안합니다. 같은 말을 합니다. 다시 말합니다. 계속합니다."

        XCTAssertTrue(preview.update(revised, width: 270))
        XCTAssertEqual(Array(preview.rows.prefix(2)), retained)
        XCTAssertEqual(preview.rows.map(\.text), ["같은 말을 합니다.", "다시 말합니다.", "계속합니다."])
        let rows = preview.rows
        XCTAssertFalse(preview.update(revised, width: 270))
        XCTAssertEqual(preview.rows, rows)

        XCTAssertTrue(preview.update("… 같은 말을 합니다. 다시 말합니다. 계속합니다. 같은 말을 합니다.", width: 270))
        XCTAssertEqual(Array(preview.rows.prefix(2)), Array(rows.suffix(2)))
        XCTAssertEqual(preview.rows.last?.text, rows.first?.text)
        XCTAssertNotEqual(preview.rows.last?.id, rows.first?.id)
    }

    func testKoreanRolloverShowsCorrectedPunctuationInPlace() {
        var preview = RollingPreview()
        let original = "그때 “다음 회의에서 설명합니다. 모두 동의합니다."
        _ = preview.update(original, width: 270)
        _ = preview.update(original + " 다시 확인합니다.", width: 270)
        let previous = preview.rows

        let corrected = "… “다음 회의에서, 설명합니다. 모두 동의합니다. 다시 확인합니다."
        XCTAssertFalse(preview.update(corrected, width: 270))
        XCTAssertEqual(preview.rows.map(\.id), previous.map(\.id))
        XCTAssertEqual(preview.rows.first?.text, "그때 “다음 회의에서, 설명합니다.")
        XCTAssertEqual(Array(preview.rows.suffix(2)), Array(previous.suffix(2)))
    }

    func testUnpunctuatedKoreanRolloverKeepsVisualWrapBounded() {
        let original = "공백없이이어지는한국어받아쓰기미리보기를확인하면서새로운문장이아래줄에자연스럽게이어집니다"
        let clipped = String(original.dropFirst(11))
        var preview = RollingPreview()
        _ = preview.update(original, width: 142)

        let update = "… " + clipped + "한줄을더말하고있습니다"
        XCTAssertTrue(preview.update(update, width: 142))
        XCTAssertEqual(preview.rows.count, 3)
        XCTAssertTrue((original + "한줄을더말하고있습니다").hasSuffix(preview.rows.map(\.text).joined()))
        let rows = preview.rows
        XCTAssertFalse(preview.update(update, width: 142))
        XCTAssertEqual(preview.rows, rows)
    }

    func testRolloverMarkerAloneDoesNotAdvanceUnchangedText() {
        var preview = RollingPreview()
        let text = "첫 줄입니다. 다음 줄입니다."
        _ = preview.update(text, width: 270)
        let rows = preview.rows
        XCTAssertFalse(preview.update("… " + text, width: 270))
        XCTAssertEqual(preview.rows, rows)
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
