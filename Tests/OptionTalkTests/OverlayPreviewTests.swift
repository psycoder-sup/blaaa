import AppKit
import OptionTalkCore
@testable import OptionTalk
import XCTest

final class OverlayPreviewTests: XCTestCase {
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
