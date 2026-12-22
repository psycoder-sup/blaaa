import AppKit
import OptionTalkCore
@testable import OptionTalk
import XCTest

final class OverlayPreviewTests: XCTestCase {
    @MainActor func testNativePreviewGrowsWrapsRollsAndResetsAtTheCaret() async throws {
        _ = NSApplication.shared
        let visible = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let paragraph = String(repeating: "가나다라마바사아자차카타파하", count: 9)

        for reduceMotion in [false, true] {
            let caret = CGRect(x: reduceMotion ? visible.minX + 5 : visible.maxX - 5,
                               y: reduceMotion ? visible.minY + 24 : visible.maxY - 50, width: 0, height: 18)
            let panel = OverlayPanel(model: model, companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                     positionDefaults: nil, lookupCaret: { $0(.init(caret: caret, field: nil)) },
                                     shouldReduceMotion: { reduceMotion })
            model.holdButton(true)
            panel.fitOnScreen()
            try await waitFor { model.recording && panel.isVisible }
            let chip = try actualChip(in: panel)
            let chipFrame = panel.frame
            let phases = [
                ("안녕하세요", 1),
                (String(paragraph.prefix(14)), 1),
                (String(paragraph.prefix(38)), 2),
                (String(paragraph.prefix(60)), 3),
                (paragraph, 3),
                (String(paragraph.prefix(37)) + "결", 2)
            ]
            var widths: [CGFloat] = []
            for (index, phase) in phases.enumerated() {
                speech.update?(phase.0)
                if index == 4 { try await Task.sleep(for: .milliseconds(30)) }
                let expected = chipFrame.height + 4 + 14 + 18 * CGFloat(phase.1)
                try await waitFor { panel.frame.height == expected && (index != 1 || panel.frame.width > widths[0]) }
                widths.append(panel.frame.width)
                XCTAssertEqual(try actualChip(in: panel), chip)
                XCTAssertTrue(visible.contains(panel.frame))
                if reduceMotion {
                    XCTAssertGreaterThan(panel.frame.minY, caret.maxY)
                } else {
                    XCTAssertLessThan(panel.frame.maxY, caret.minY)
                }
            }
            XCTAssertLessThan(widths[0], widths[1])
            XCTAssertLessThan(widths[1], widths[2])
            XCTAssertEqual(Array(widths.suffix(4)), Array(repeating: widths[2], count: 4))
            model.cancel()
            model.holdButton(false)
            try await waitFor { !panel.isVisible }

            model.holdButton(true)
            try await waitFor { model.recording && panel.isVisible }
            XCTAssertEqual(panel.frame, chipFrame)
            speech.update?(phases[0].0)
            try await waitFor { panel.frame.width == widths[0] }
            XCTAssertEqual(panel.frame.height, chipFrame.height + 36)
            model.cancel()
            model.holdButton(false)
            try await waitFor { !panel.isVisible }
        }
    }

    @MainActor func testNativeGlyphInkFormsOnArrivalWithoutRepaintingUnchangedLetters() async throws {
        _ = NSApplication.shared
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let controls = CompanionControls(receiver: receiver, toggle: {}, showCode: {})
        let directory = ProcessInfo.processInfo.environment["BLAAA_OVERLAY_EVIDENCE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let motionModes = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [true] : [false, true]
        for reduceMotion in motionModes {
            let panel = OverlayPanel(model: model, companionControls: controls, positionDefaults: nil,
                                     shouldReduceMotion: { reduceMotion })
            panel.appearance = NSAppearance(named: .aqua)
            model.holdButton(true)
            try await waitFor { model.recording && panel.isVisible }
            let host = try XCTUnwrap(panel.contentView)

            func capture(_ text: String, named name: String) async throws -> [[Int]] {
                speech.update?(text)
                panel.fitOnScreen()
                XCTAssertEqual(panel.frame.height, 68, "The full one-line layout is available before the ink forms")
                var bitmaps: [NSBitmapImageRep] = []
                for _ in 0..<24 {
                    try await Task.sleep(for: .milliseconds(12))
                    host.layoutSubtreeIfNeeded()
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    bitmaps.append(bitmap)
                }
                if let directory {
                    for (index, frame) in bitmaps.enumerated() {
                        let png = try XCTUnwrap(frame.representation(using: .png, properties: [:]))
                        let file = "ink-\(name)-\(String(format: "%02d", index)).png"
                        try png.write(to: directory.appendingPathComponent(file))
                    }
                }
                return bitmaps.map { image in
                    let scale = CGFloat(image.pixelsWide) / image.size.width
                    let advance = ("안" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).width
                    return (0..<5).map { index in
                        var ink = 0
                        for x in Int((14 + CGFloat(index) * advance) * scale)..<Int((14 + CGFloat(index + 1) * advance) * scale) {
                            for y in Int(8 * scale)..<Int(27 * scale) {
                                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                                      color.alphaComponent > 0.7,
                                      max(color.redComponent, color.greenComponent, color.blueComponent) < 0.63,
                                      abs(color.redComponent - color.blueComponent) < 0.05 else { continue }
                                ink += 1
                            }
                        }
                        return ink
                    }
                }
            }

            let first = try await capture("안녕하세요", named: reduceMotion ? "05-reduced" : "01-first")
            let settled = try XCTUnwrap(first.last)
            XCTAssertTrue(settled.allSatisfy { $0 > 25 }, "Real strokes must be present after arrival: \(settled)")
            if reduceMotion {
                XCTAssertEqual(first.first, settled, "Reduce Motion paints the full first frame")
            } else {
                XCTAssertTrue(zip(first[0], settled).allSatisfy { Double($0) < 0.30 * Double($1) })
                let during = try XCTUnwrap(first.first { Double($0[0]) > 0.65 * Double(settled[0]) && Double($0[4]) < 0.30 * Double(settled[4]) },
                                           "The leading letter must form while the last is still faint")
                print("Initial glyph stroke counts before, during and after: \(first[0]), \(during), \(settled)")
                let correction = try await capture("안녕하세유", named: "02-correction")
                let corrected = try XCTUnwrap(correction.last)
                print("Correction glyph stroke counts before and after: \(correction[0]), \(corrected)")
                XCTAssertTrue(zip(correction[0].prefix(4), corrected.prefix(4)).allSatisfy { abs($0 - $1) <= 3 })
                XCTAssertLessThan(Double(correction[0][4]), 0.30 * Double(corrected[4]))
                XCTAssertGreaterThan(corrected[4], 25)
                let repeated = try await capture("안녕하세유", named: "03-unchanged")
                XCTAssertTrue(repeated.allSatisfy { $0 == corrected }, "An unchanged partial must not replay the formation")

                model.cancel()
                model.holdButton(false)
                try await waitFor { !panel.isVisible }
                model.holdButton(true)
                try await waitFor { model.recording && panel.isVisible }
                let reset = try await capture("안녕하세유", named: "04-reset")
                XCTAssertTrue(zip(reset[0], corrected).allSatisfy { Double($0) < 0.30 * Double($1) })
                XCTAssertEqual(reset.last, corrected, "The next session forms the whole phrase again")
            }
            model.cancel()
            model.holdButton(false)
            try await waitFor { !panel.isVisible }
        }
    }

    @MainActor func testCaptureNativePreviewSequence() async throws {
        guard let path = ProcessInfo.processInfo.environment["BLAAA_OVERLAY_EVIDENCE_DIR"] else {
            throw XCTSkip("Set BLAAA_OVERLAY_EVIDENCE_DIR to capture synthetic frames")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let panel = OverlayPanel(model: model, companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                 positionDefaults: nil)
        panel.appearance = NSAppearance(named: .aqua)
        model.holdButton(true)
        try await waitFor { model.recording && panel.isVisible }
        let chip = try actualChip(in: panel)
        let host = try XCTUnwrap(panel.contentView)
        let prefix = "회의를 시작합니다."
        let segment = " 오늘은 새 안건과 남은 일을 함께 검토한 다음 의견을 나누고 결정하겠습니다"
        let continuation = " 그리고 다음 회의 일정은 수요일로 정하고 각자 맡은 작업을 공유하겠습니다"
        let phases = [
            ("01-first", "안녕하세요"),
            ("02-width", prefix),
            ("03-two", prefix + " 오늘은 새 안건을 논의합니다"),
            ("04-three", prefix + segment),
            ("05-overflow", prefix + segment + continuation),
            ("06-revision", prefix + segment + continuation.replacingOccurrences(of: "수요일", with: "금요일"))
        ]
        var geometry: [String] = []
        for (name, text) in phases {
            speech.update?(text)
            for index in 0..<12 {
                try await Task.sleep(for: .milliseconds(30))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let file = "\(name)-\(String(format: "%02d", index)).png"
                try png.write(to: directory.appendingPathComponent(file))
                XCTAssertEqual(try actualChip(in: panel), chip)
                geometry.append("\(file) \(panel.frame.integral)")
            }
        }
        try geometry.joined(separator: "\n").write(to: directory.appendingPathComponent("frames.txt"),
                                                    atomically: true, encoding: .utf8)
        model.cancel()
        model.holdButton(false)
        try await waitFor { !panel.isVisible }
    }

    @MainActor func testChipClickSurvivesDictationRelease() async throws {
        _ = NSApplication.shared
        for withPreview in [false, true] {
            let speech = OverlayFixtureSpeech()
            let model = AppModel(
                sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                useNano: false, saveNanoPreference: { _ in }
            )
            defer { model.shutdown() }
            model.armSessionFixture()
            let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
            let controls = CompanionControls(receiver: receiver, toggle: {}, showCode: {})
            let prefs = OverlayPositionDefaults()
            let panel = OverlayPanel(model: model, companionControls: controls, positionDefaults: prefs)
            panel.fitOnScreen()
            XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(panel.ignoresMouseEvents)
            let anchor = try actualChip(in: panel)
            let point = anchor.center
            var expansions = 0
            let observation = model.$expanded.sink { if $0 { expansions += 1 } }
            defer { observation.cancel() }

            func key(_ down: Bool) {
                let side = model.keys.side
                model.keys.receive(type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
            }
            for dragging in [false, true] {
                key(true)
                let deadline = ContinuousClock.now + .seconds(3)
                while !model.recording && model.busy && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(model.recording)
                if withPreview { speech.update?("안녕하세요") }
                panel.fitOnScreen()
                let pressed = try chipHitTarget(in: panel)
                XCTAssertEqual(pressed.accessibilityRole(), .button)
                XCTAssertEqual(pressed.accessibilityValue() as? String, "듣는 중")
                pressed.mouseDown(with: try mouse(.leftMouseDown, at: point, in: panel))
                XCTAssertEqual(expansions, dragging ? 1 : 0)
                XCTAssertTrue(model.text.isEmpty)

                key(false)
                XCTAssertFalse(model.recording)
                XCTAssertTrue(model.busy)
                XCTAssertTrue(model.preview.isEmpty)
                panel.fitOnScreen()
                XCTAssertEqual(try actualChip(in: panel), anchor)
                _ = try chipHitTarget(in: panel)

                // Deliver subsequent events to the mouse-down target as AppKit does for a drag.
                let end = CGPoint(x: point.x + (dragging ? 24 : 2), y: point.y)
                pressed.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: panel))
                pressed.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
                XCTAssertEqual(expansions, 1, "preview=\(withPreview), drag=\(dragging)")
                XCTAssertEqual(model.expanded, !dragging)
                if dragging {
                    let moved = anchor.offsetBy(dx: 24, dy: 0)
                    XCTAssertEqual(try actualChip(in: panel), moved)
                    let restored = OverlayPanel(model: model, companionControls: controls, positionDefaults: prefs)
                    restored.fitOnScreen()
                    XCTAssertEqual(try actualChip(in: restored), moved)
                } else {
                    // An extra up has no corresponding press.
                    pressed.mouseUp(with: try mouse(.leftMouseUp, at: end, in: panel))
                    XCTAssertEqual(expansions, 1)
                    model.expanded = false
                    panel.fitOnScreen()
                }
                let finishDeadline = ContinuousClock.now + .seconds(3)
                while model.busy && ContinuousClock.now < finishDeadline {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertFalse(model.busy)
                XCTAssertEqual(model.text, "안녕하세요")
            }
            try await waitFor { !panel.isVisible }
        }
    }

    @MainActor func testChipStaysAtDraggedAnchorThroughPreviewChanges() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let visible = screen.visibleFrame
        let prefs = OverlayPositionDefaults()
        let speech = OverlayFixtureSpeech()
        let model = AppModel(
            sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
            useNano: false,
            saveNanoPreference: { _ in },
            loadNano: { nil }
        )
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let controls = CompanionControls(receiver: receiver, toggle: {}, showCode: {})

        for point in [CGPoint(x: visible.minX + 42, y: visible.maxY - 18),
                      CGPoint(x: visible.maxX - 42, y: visible.maxY - 18),
                      CGPoint(x: visible.minX + 42, y: visible.minY + 30),
                      CGPoint(x: visible.maxX - 42, y: visible.minY + 30)] {
            let panel = OverlayPanel(model: model, companionControls: controls, positionDefaults: prefs)
            panel.fitOnScreen()
            let start = try actualChip(in: panel).center
            panel.drag(from: start, to: point)
            XCTAssertTrue(panel.finishDrag(at: point))
            let anchored = try actualChip(in: panel)
            XCTAssertEqual(anchored.midX, point.x, accuracy: 0.01)

            model.holdButton(true)
            let deadline = ContinuousClock.now + .seconds(3)
            while !model.recording && model.busy && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(model.recording)
            model.useNano = true
            model.useNano = false
            XCTAssertTrue(model.recording)
            XCTAssertFalse(speech.cancelled)

            for text in ["안녕하세요", String(repeating: "오늘 회의를 시작합니다. ", count: 20)] {
                speech.update?(text)
                XCTAssertEqual(model.preview, text)
                panel.fitOnScreen()
                let preview = try actualChip(in: panel)
                XCTAssertEqual(preview, anchored)
                XCTAssertTrue(visible.contains(panel.frame))
                XCTAssertGreaterThan(panel.frame.width, anchored.width)
            }

            let dx: CGFloat = point.x < visible.midX ? 24 : -24
            let drop = CGPoint(x: anchored.midX + dx, y: anchored.midY)
            panel.drag(from: anchored.center, to: drop)
            XCTAssertTrue(panel.finishDrag(at: drop))
            let dragged = try actualChip(in: panel)
            XCTAssertEqual(dragged, anchored.offsetBy(dx: dx, dy: 0))
            XCTAssertTrue(visible.contains(panel.frame))

            model.cancel()
            model.holdButton(false)
            panel.fitOnScreen()
            XCTAssertEqual(try actualChip(in: panel), dragged)
            let restored = OverlayPanel(model: model, companionControls: controls, positionDefaults: prefs)
            restored.fitOnScreen()
            XCTAssertEqual(try actualChip(in: restored), dragged)
        }
    }

    @MainActor func testCaretPlacementIsStableAndLateLookupCannotMoveNextSession() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let visible = screen.visibleFrame
        let field = CGRect(x: visible.minX + 96, y: visible.midY, width: 160, height: 20)
        let caret = CGRect(x: field.minX + 24, y: field.minY, width: 0, height: 18)
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        var completions: [@MainActor (CaretGeometry.Bounds?) -> Void] = []
        let panel = OverlayPanel(model: model, companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                 positionDefaults: nil, lookupCaret: { completions.append($0) })
        panel.fitOnScreen()
        let saved = try actualChip(in: panel)

        model.holdButton(true)
        panel.fitOnScreen()
        XCTAssertFalse(panel.isVisible)
        completions[0](.init(caret: caret, field: field))
        try await waitFor { model.recording && panel.isVisible }
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.isKeyWindow)
        let current = try actualChip(in: panel)
        XCTAssertEqual(current.midX, caret.minX, accuracy: 0.01)
        XCTAssertLessThan(current.maxY, caret.minY)
        speech.update?("Blaaa 테스트 문장입니다. 이어서 표시됩니다.")
        panel.fitOnScreen()
        XCTAssertEqual(try actualChip(in: panel), current)
        XCTAssertLessThan(panel.frame.maxY, caret.minY)
        completions[0](.init(caret: nil, field: field.offsetBy(dx: 300, dy: 0)))
        XCTAssertEqual(try actualChip(in: panel), current)
        model.cancel()
        model.holdButton(false)
        try await waitFor { !panel.isVisible }

        model.holdButton(true)
        panel.fitOnScreen()
        try await waitFor { panel.isVisible }
        XCTAssertEqual(try actualChip(in: panel), saved)
        completions[1](.init(caret: caret, field: field))
        XCTAssertEqual(try actualChip(in: panel), saved)
        model.cancel()
        model.holdButton(false)
        try await waitFor { !panel.isVisible }

        model.holdButton(true)
        panel.fitOnScreen()
        completions[1](.init(caret: caret, field: field))
        XCTAssertFalse(panel.isVisible)
        completions[2](.init(caret: nil, field: field))
        XCTAssertEqual(try actualChip(in: panel).midX, field.minX, accuracy: 0.01)
        model.cancel()
        model.holdButton(false)
        try await waitFor { !panel.isVisible }
        model.expanded = true
        panel.fitOnScreen()
        XCTAssertTrue(panel.isVisible, "The manual panel remains available while idle")
    }

    @MainActor func testReduceMotionOrdersOutWithoutFade() {
        _ = NSApplication.shared
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { OverlayFixtureSpeech() }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let panel = OverlayPanel(model: model, companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                 positionDefaults: nil, shouldReduceMotion: { true })
        model.holdButton(true)
        panel.fitOnScreen()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        model.cancel()
        panel.fitOnScreen()
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    @MainActor private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate())
    }

    @MainActor private func actualChip(in panel: OverlayPanel) throws -> CGRect {
        func surface(_ view: NSView) -> PanelDragRegion.Surface? {
            (view as? PanelDragRegion.Surface) ?? view.subviews.lazy.compactMap(surface).first
        }
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        let dragRegion = try XCTUnwrap(surface(host))
        return panel.convertToScreen(dragRegion.convert(dragRegion.bounds, to: nil))
    }

    @MainActor private func chipHitTarget(in panel: OverlayPanel) throws -> PanelDragRegion.Surface {
        let center = panel.convertPoint(fromScreen: try actualChip(in: panel).center)
        let host = try XCTUnwrap(panel.contentView)
        let hit = host.hitTest(host.superview?.convert(center, from: nil) ?? center)
        return try XCTUnwrap(hit as? PanelDragRegion.Surface)
    }

    @MainActor private func mouse(_ type: NSEvent.EventType, at point: CGPoint, in panel: OverlayPanel) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: point), modifierFlags: [],
                                       timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 0))
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private final class OverlayPositionDefaults: UserDefaults, @unchecked Sendable {
    private var position: Data?
    override func data(forKey defaultName: String) -> Data? { position }
    override func set(_ value: Any?, forKey defaultName: String) { position = value as? Data }
}

@MainActor private final class OverlayFixtureSpeech: DictationSpeech {
    let inputLevel = 10
    private(set) var cancelled = false
    var update: ((String) -> Void)?

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        self.update = update
        cancelled = false
    }
    func endInput() {}
    func finish() async throws -> String { "안녕하세요" }
    func cancel() { cancelled = true }
}
