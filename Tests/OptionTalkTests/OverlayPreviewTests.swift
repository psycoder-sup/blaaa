import AppKit
import OptionTalkCore
@testable import OptionTalk
import XCTest

final class OverlayPreviewTests: XCTestCase {
    @MainActor func testOffscreenChipStaysAtDraggedAnchorThroughPreviewChanges() async throws {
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

    @MainActor private func actualChip(in panel: OverlayPanel) throws -> CGRect {
        func surface(_ view: NSView) -> PanelDragRegion.Surface? {
            (view as? PanelDragRegion.Surface) ?? view.subviews.lazy.compactMap(surface).first
        }
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        let dragRegion = try XCTUnwrap(surface(host))
        return panel.convertToScreen(dragRegion.convert(dragRegion.bounds, to: nil))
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
