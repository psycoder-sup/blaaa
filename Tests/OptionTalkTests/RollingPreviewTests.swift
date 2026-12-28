import AppKit
import SwiftUI
@testable import OptionTalk
import XCTest

final class RollingPreviewTests: XCTestCase {
    func testInsertionPointFollowsTheVisibleNativeLineThroughWrapAndScroll() throws {
        var preview = OverlayPreview()
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let start = Date()
        _ = preview.update("", maximumWidth: 336)
        XCTAssertNil(preview.size)
        XCTAssertNil(preview.insertionPoint)
        let line = "AV fi 한글 👩🏽‍💻"
        _ = preview.update(line, maximumWidth: 336)
        let width = (line as NSString).size(withAttributes: [.font: font]).width
        let first = try XCTUnwrap(preview.insertionPoint)
        XCTAssertEqual(first.x, 12 + width, accuracy: 1)

        let long = String(repeating: "가나다라마바사아자차카타파하", count: 8)
        _ = preview.update(String(long.prefix(60)), maximumWidth: 336)
        let rowsBefore = preview.transcript.rows
        XCTAssertEqual(rowsBefore.count, 3)
        var scrolled = ""
        for count in 61...long.count {
            scrolled = String(long.prefix(count))
            _ = preview.update(scrolled, maximumWidth: 336)
            if preview.transcript.rows.first?.id != rowsBefore[0].id { break }
        }
        let last = try XCTUnwrap(preview.transcript.rows.last)
        XCTAssertEqual(preview.transcript.rows.first?.id, rowsBefore[1].id)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(preview.transcript.scroll).end, start)
        XCTAssertTrue(scrolled.hasSuffix(last.text))
        let lastWidth = (last.text as NSString).size(withAttributes: [.font: font]).width
        let scrolledPoint = try XCTUnwrap(preview.insertionPoint)
        XCTAssertEqual(scrolledPoint.x, 12 + lastWidth, accuracy: 1)
        XCTAssertEqual(scrolledPoint.y, first.y + 36, accuracy: 2)
        XCTAssertFalse(preview.update(scrolled, maximumWidth: 336))
    }

    func testPreviewStabilityUsesRepeatedSentencesAndAllowsCorrection() {
        var preview = RollingPreview()
        XCTAssertFalse(preview.update("먼저 확인합니다. 다음 문장", width: 312))
        XCTAssertTrue(preview.stableRows.isEmpty)
        _ = preview.update("먼저 확인합니다. 다음 문장입니다", width: 312)
        XCTAssertEqual(preview.rows.filter { preview.stableRows.contains($0.id) }.map(\.text), ["먼저 확인합니다."])
        _ = preview.update("먼저 확인할까요? 다음 문장입니다", width: 312)
        XCTAssertTrue(preview.stableRows.isEmpty)
    }

    func testOngoingFadesKeepTheirStartAcrossReflowAndKoreanCorrection() throws {
        let initial = Date(timeIntervalSince1970: 100)
        let correction = initial.addingTimeInterval(0.06)
        var preview = RollingPreview()
        _ = preview.update("한글 👩🏽‍💻", width: 80, now: initial)
        let original = Dictionary(uniqueKeysWithValues: preview.glyphs.map { ($0.character, $0.start) })
        XCTAssertEqual(Set(original.keys), ["한", "글", "👩🏽‍💻"])
        let priorFade = try XCTUnwrap(original["👩🏽‍💻"])
        let visibleInk = RollingPreview.appearance(at: correction, since: priorFade).opacity
        XCTAssertGreaterThan(visibleInk, 0.4)
        XCTAssertLessThan(visibleInk, 1)

        _ = preview.update("한결 👩🏽‍💻 다음", width: 100, now: correction)
        let revised = Dictionary(uniqueKeysWithValues: preview.glyphs.map { ($0.character, $0.start) })
        XCTAssertEqual(revised["한"], original["한"])
        XCTAssertEqual(revised["👩🏽‍💻"], priorFade)
        XCTAssertNil(revised["글"])
        XCTAssertEqual(revised["결"], correction)
        XCTAssertLessThan(try XCTUnwrap(revised["다"]), try XCTUnwrap(revised["음"]))

        _ = preview.update("한결 👩🏽‍💻 다음", width: 95, now: correction.addingTimeInterval(0.02))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: preview.glyphs.map { ($0.character, $0.start) }), revised)
        _ = preview.update("한결 👩🏽‍💻", width: 95, now: correction.addingTimeInterval(1))
        XCTAssertTrue(preview.glyphs.isEmpty, "Deletion cannot restart settled glyphs")
    }

    @MainActor func testAppendedGlyphBlursOnlyItsOwnStrokeAndSettlesToTheSharpRendering() throws {
        var preview = OverlayPreview()
        let initial = Date(timeIntervalSince1970: 100)
        _ = preview.update("초안", maximumWidth: 240, now: initial)
        let update = initial.addingTimeInterval(1)
        _ = preview.update("초안 완료", maximumWidth: 240, now: update)
        let glyphs = preview.transcript.glyphs
        let appended = try XCTUnwrap(glyphs.first { $0.character == "완" })
        let scale = 3.0

        func pixels(at date: Date?) throws -> NSBitmapImageRep {
            let image = ImageRenderer(content: RollingPreviewInk(preview: preview, date: date).environment(\.colorScheme, .dark))
            image.scale = scale
            return NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage))
        }

        let first = try pixels(at: appended.start)
        let middle = try pixels(at: appended.start.addingTimeInterval(0.16))
        let sharp = try pixels(at: nil)
        let finished = try pixels(at: update.addingTimeInterval(1))
        let boundary = Int(appended.bounds.lowerBound * scale)
        var haloAtStart = 0
        var haloInMiddle = 0
        for y in 0..<sharp.pixelsHigh {
            for x in 0..<sharp.pixelsWide {
                let clear = sharp.colorAt(x: x, y: y)?.alphaComponent ?? 0
                let start = first.colorAt(x: x, y: y)?.alphaComponent ?? 0
                let half = middle.colorAt(x: x, y: y)?.alphaComponent ?? 0
                let end = finished.colorAt(x: x, y: y)?.alphaComponent ?? 0
                if x < boundary - 2 {
                    XCTAssertEqual(start, clear, accuracy: 0.02)
                    XCTAssertEqual(half, clear, accuracy: 0.02)
                } else if clear < 0.01 {
                    if start >= 0.08 { haloAtStart += 1 }
                    if half >= 0.08 { haloInMiddle += 1 }
                }
                XCTAssertEqual(end, clear, accuracy: 0.001)
            }
        }
        XCTAssertGreaterThan(haloAtStart, haloInMiddle)
        XCTAssertGreaterThan(haloInMiddle, 5)
    }

    func testRapidInputFadesEveryVisibleGraphemeWithBoundedStagger() throws {
        var preview = RollingPreview()
        let start = Date(timeIntervalSince1970: 100)
        let draft = String(repeating: "가나다라마바사아자차카타파하", count: 20)
        _ = preview.update(draft, width: 120, now: start)
        XCTAssertEqual(preview.glyphs.map(\.character), preview.rows.flatMap { Array($0.text) })
        let starts = preview.glyphs.map(\.start)
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertLessThanOrEqual(try XCTUnwrap(starts.last).timeIntervalSince(start), 0.161)
        let revision = preview.revision
        XCTAssertFalse(preview.update(draft, width: 120))
        XCTAssertEqual(preview.revision, revision)
    }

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
        let revised = "… 회의에서, 제안합니다. 같은 말을 합니다. 다시 말합니다. 계속합니다."
        assertReplay([
            ("첫 번째 문장입니다. 오늘 회의에서 제안합니다. 같은 말을 합니다.", false,
             ["0:첫 번째 문장입니다. 오늘 회의에서 제안합니다.", "1:같은 말을 합니다."]),
            ("첫 번째 문장입니다. 오늘 회의에서 제안합니다. 같은 말을 합니다. 다시 말합니다.", true,
             ["1:오늘 회의에서 제안합니다.", "2:같은 말을 합니다.", "3:다시 말합니다."]),
            (revised, true, ["2:같은 말을 합니다.", "3:다시 말합니다.", "4:계속합니다."]),
            (revised, false, ["2:같은 말을 합니다.", "3:다시 말합니다.", "4:계속합니다."]),
            ("… 같은 말을 합니다. 다시 말합니다. 계속합니다. 같은 말을 합니다.", true,
             ["3:다시 말합니다.", "4:계속합니다.", "5:같은 말을 합니다."])
        ])
    }

    func testRepeatedPhraseRolloverKeepsTheInterveningSentence() {
        assertReplay([
            ("첫 문장입니다. 먼저 확인합니다. 다음 안건입니다.", false,
             ["0:첫 문장입니다. 먼저 확인합니다. 다음 안건입니", "1:다."]),
            ("첫 문장입니다. 먼저 확인합니다. 다음 안건입니다. 먼저 확인합니다!", true,
             ["1:먼저 확인합니다.", "2:다음 안건입니다.", "3:먼저 확인합니다!"]),
            ("… 먼저 확인합니다! 새 안건입니다.", true,
             ["2:다음 안건입니다.", "3:먼저 확인합니다!", "4:새 안건입니다."]),
            ("… 먼저 확인합니다! 새 안건입니다. 다시 설명합니다.", true,
             ["3:먼저 확인합니다!", "4:새 안건입니다.", "5:다시 설명합니다."])
        ])
    }

    func testRolloverPrefersTheSuffixWithIdenticalOrRevisedPunctuation() {
        for (first, last) in [(".", "."), ("?", "!")] {
            let beginning = "첫 문장입니다. 먼저 확인합니다\(first) 다음 안건입니다."
            assertReplay([
                (beginning, false, ["0:첫 문장입니다. 먼저 확인합니다\(first) 다음 안건입니", "1:다."]),
                (beginning + " 먼저 확인합니다\(last)", true,
                 ["1:먼저 확인합니다\(first)", "2:다음 안건입니다.", "3:먼저 확인합니다\(last)"]),
                ("… 먼저 확인합니다\(first) 새 안건입니다.", true,
                 ["2:다음 안건입니다.", "3:먼저 확인합니다\(first)", "4:새 안건입니다."]),
                ("… 새 안건입니다. 다음으로 넘어갑니다.", true,
                 ["3:먼저 확인합니다\(first)", "4:새 안건입니다.", "5:다음으로 넘어갑니다."])
            ])
        }
    }

    func testLongerContextAlignsTheEarlierOccurrenceWhenItWasRevised() {
        assertReplay([
            ("첫 문장입니다. 먼저 확인합니다. 다음 안건입니다.", false,
             ["0:첫 문장입니다. 먼저 확인합니다. 다음 안건입니", "1:다."]),
            ("첫 문장입니다. 먼저 확인합니다. 다음 안건입니다. 먼저 확인합니다!", true,
             ["1:먼저 확인합니다.", "2:다음 안건입니다.", "3:먼저 확인합니다!"]),
            ("… 먼저 확인합니다? 다음 안건입니다. 먼저 확인합니다!", false,
             ["1:먼저 확인합니다?", "2:다음 안건입니다.", "3:먼저 확인합니다!"]),
            ("… 다음 안건입니다. 먼저 확인합니다! 새 안건입니다.", true,
             ["2:다음 안건입니다.", "3:먼저 확인합니다!", "4:새 안건입니다."])
        ])
    }

    func testSharedWordFragmentDoesNotMoveTheOverlapBack() {
        let beginning = "첫 문장입니다. 먼저 확인합니다. 새로 정리합니다."
        assertReplay([
            (beginning, false, ["0:첫 문장입니다. 먼저 확인합니다. 새로 정리합니", "1:다."]),
            (beginning + " 먼저 확인합니다!", true, ["1:먼저 확인합니다.", "2:새로 정리합니다.", "3:먼저 확인합니다!"]),
            ("… 먼저 확인합니다! 새 안건입니다.", true, ["2:새로 정리합니다.", "3:먼저 확인합니다!", "4:새 안건입니다."]),
            ("… 새 안건입니다. 다시 검토합니다.", true, ["3:먼저 확인합니다!", "4:새 안건입니다.", "5:다시 검토합니다."])
        ])
    }

    func testUnpunctuatedRepeatAcrossSuccessiveRollovers() {
        let repeated = "반복되는한글문장입니다"
        let beginning = "공백없는한국어받아쓰기를확인합니다" + repeated + "사이에분명한내용이있습니다"
        let fresh = "새로운내용을덧붙여확인합니다"
        assertReplay([
            (beginning, false, ["1:를확인합니다반복되는한", "2:글문장입니다사이에분명", "3:한내용이있습니다"]),
            (beginning + repeated, true, ["2:글문장입니다사이에분명", "3:한내용이있습니다반복되", "4:는한글문장입니다"]),
            ("… " + repeated + fresh, true, ["3:한내용이있습니다반복되", "4:는한글문장입니다새로운", "5:내용을덧붙여확인합니다"]),
            ("… " + fresh + "다음내용을이어서검토합니다", true, ["5:내용을덧붙여확인합니다", "6:다음내용을이어서검토합", "7:니다"])
        ], width: 142)
    }

    func testRolloverUsesTheCurrentWindowWhenInteriorRepeatsAreIndistinguishable() {
        let beginning = "첫 문장입니다. 먼저 확인합니다. 다음 안건입니다. 먼저 확인합니다. 후속 안건입니다."
        assertReplay([
            (beginning, false, ["0:첫 문장입니다. 먼저 확인합니다. 다음 안건입니", "1:다. 먼저 확인합니다. 후속 안건입니다."]),
            (beginning + " 마지막입니다.", true, ["3:먼저 확인합니다.", "4:후속 안건입니다.", "5:마지막입니다."]),
            ("… 먼저 확인합니다. 변경된 안건입니다.", false, ["6:먼저 확인합니다. 변경된 안건입니다."]),
            ("… 변경된 안건입니다. 계속 설명합니다.", true, ["6:먼저 확인합니다.", "7:변경된 안건입니다.", "8:계속 설명합니다."])
        ])
    }

    func testExactPunctuationDistinguishesInteriorRepeats() {
        let beginning = "첫 문장입니다. 먼저 확인합니다? 다음 안건입니다. 먼저 확인합니다! 후속 안건입니다."
        assertReplay([
            (beginning, false, ["0:첫 문장입니다. 먼저 확인합니다? 다음 안건입니", "1:다. 먼저 확인합니다! 후속 안건입니다."]),
            (beginning + " 마지막입니다.", true, ["3:먼저 확인합니다!", "4:후속 안건입니다.", "5:마지막입니다."]),
            ("… 먼저 확인합니다! 변경된 안건입니다.", false, ["2:다음 안건입니다.", "3:먼저 확인합니다!", "4:변경된 안건입니다."]),
            ("… 변경된 안건입니다. 계속 설명합니다.", false, ["3:먼저 확인합니다!", "4:변경된 안건입니다.", "5:계속 설명합니다."])
        ])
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

    private func assertReplay(_ updates: [(text: String, advances: Bool, rows: [String])], width: CGFloat = 270,
                              file: StaticString = #filePath, line: UInt = #line) {
        var preview = RollingPreview()
        for (step, update) in updates.enumerated() {
            XCTAssertEqual(preview.update(update.text, width: width), update.advances, "Update \(step)", file: file, line: line)
            XCTAssertEqual(preview.rows.map { "\($0.id):\($0.text)" }, update.rows, "Update \(step)", file: file, line: line)
        }
    }
}
