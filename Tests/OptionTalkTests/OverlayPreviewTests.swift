import AppKit
import OptionTalkCore
@testable import OptionTalk
import XCTest

final class OverlayPreviewTests: XCTestCase {
    @MainActor func testNativePreviewGrowsUpwardWithoutMovingTheBottomChip() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let visible = screen.visibleFrame
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let paragraph = String(repeating: "가나다라마바사아자차카타파하", count: 9)

        for reduceMotion in [false, true] {
            let panel = OverlayPanel(model: model, companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                     positionDefaults: nil, foregroundScreen: { screen },
                                     shouldReduceMotion: { reduceMotion })
            model.holdButton(true)
            panel.fitOnScreen()
            try await waitFor { model.recording && panel.isVisible }
            let chip = try actualChip(in: panel)
            let emptyFrame = panel.frame
            XCTAssertEqual(chip.midX, visible.midX, accuracy: 0.01)
            XCTAssertEqual(chip.minY, visible.minY + 18, accuracy: 0.01)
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
                let expected = chip.height + 4 + 14 + 14 + 18 * CGFloat(phase.1)
                try await waitFor { panel.frame.height == expected && (index != 1 || panel.frame.width > widths[0]) }
                widths.append(panel.frame.width)
                XCTAssertEqual(try actualChip(in: panel), chip)
                XCTAssertTrue(visible.contains(panel.frame))
                XCTAssertEqual(panel.frame.minY, emptyFrame.minY, accuracy: 0.01)
            }
            XCTAssertLessThan(widths[0], widths[1])
            XCTAssertLessThan(widths[1], widths[2])
            XCTAssertEqual(Array(widths.suffix(4)), Array(repeating: widths[2], count: 4))
            model.cancel()
            model.holdButton(false)
            try await waitFor { !panel.isVisible }

            model.holdButton(true)
            try await waitFor { model.recording && panel.isVisible }
            XCTAssertEqual(panel.frame, emptyFrame)
            speech.update?(phases[0].0)
            try await waitFor { panel.frame.width == widths[0] }
            XCTAssertEqual(panel.frame.height, 78)
            model.cancel()
            model.holdButton(false)
            try await waitFor { !panel.isVisible }
        }
    }

    @MainActor func testNativeGlyphInkFadesAcrossMultipleFramesAndPreservesUnchangedLetters() async throws {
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
                XCTAssertEqual(panel.frame.height, 78, "The full one-line layout is available before the ink forms")
                var bitmaps: [NSBitmapImageRep] = []
                for _ in 0..<32 {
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
                XCTAssertTrue(zip(first[0], settled).allSatisfy { Double($0) < 0.55 * Double($1) })
                let intermediate = Set(first.map { $0[0] }.filter { $0 > settled[0] / 8 && $0 < settled[0] * 7 / 8 })
                XCTAssertGreaterThanOrEqual(intermediate.count, 2, "Glyph ink must cross multiple intermediate levels")
                let during = try XCTUnwrap(first.first { $0[0] > settled[0] * 2 / 3 && $0[4] < settled[4] / 2 },
                                           "The leading letter must gain ink ahead of the last")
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

    @MainActor func testNativeSignalContinuesWhileTextIsUnchangedAndStopsAtRelease() async throws {
        _ = NSApplication.shared
        let directory = ProcessInfo.processInfo.environment["BLAAA_SIGNAL_EVIDENCE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        model.armSessionFixture()
        let side = model.keys.side
        func key(_ down: Bool) {
            model.keys.receive(type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
        }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        var reduceMotion = false
        let panel = OverlayPanel(model: model, companionControls: .init(receiver: receiver, toggle: {}, showCode: {}),
                                 positionDefaults: nil, foregroundScreen: { screen }, shouldReduceMotion: { reduceMotion })
        panel.appearance = NSAppearance(named: .aqua)
        panel.fitOnScreen()
        XCTAssertFalse(panel.isVisible)
        let host = try XCTUnwrap(panel.contentView)
        func bitmap() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return image
        }
        func captureState(_ name: String) throws {
            guard let directory else { return }
            let image = try bitmap()
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent(name + ".png"))
        }
        func signalInk(_ image: NSBitmapImageRep, chip: CGRect) -> (upper: Double, lower: Double) {
            let scale = CGFloat(image.pixelsWide) / image.size.width
            let center = chip.midX - panel.frame.minX
            let top = panel.frame.maxY - chip.maxY
            var upper = 0.0
            var lower = 0.0
            let left = max(0, Int((center - 32) * scale))
            let right = min(image.pixelsWide, Int((center + 32) * scale))
            for x in left..<right {
                for y in max(0, Int((top - 24) * scale))..<min(image.pixelsHigh, Int((top + 9) * scale)) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          color.blueComponent > color.redComponent + 0.14,
                          color.greenComponent > color.redComponent + 0.08 else { continue }
                    let ink = (color.blueComponent - color.redComponent) * color.alphaComponent
                    if CGFloat(y) / scale < top - 5 { upper += ink }
                    if CGFloat(y) / scale > top + 2 { lower += ink }
                }
            }
            return (upper, lower)
        }

        key(true)
        try await waitFor { model.recording && panel.isVisible }
        let anchor = try actualChip(in: panel)
        XCTAssertEqual(anchor.minY, screen.visibleFrame.minY + 18, accuracy: 0.01)
        let start = Date()
        var evidence: [String] = []
        var energy: [(time: Double, upper: Double, lower: Double)] = []
        let paragraph = "안녕하세요 여러분. 오늘 회의에서는 새 안건을 검토하고, 남은 일과 다음 주 일정을 함께 정하겠습니다."
        let first = "안녕하세요"
        var lastText = ""
        for index in 0..<220 {
            let delay = Double(index) / 30 + start.timeIntervalSinceNow
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            let time = Date().timeIntervalSince(start)
            let level: Int
            switch time {
            case 1.85..<1.98: level = 13
            case 1.98..<2.23: level = 24
            case 2.23..<2.33: level = 12
            case 3.95..<4.25, 5.15..<5.60: level = 17
            default: level = 2
            }
            speech.inputLevel = level
            model.refreshInputLevel()
            let text: String
            switch time {
            case ..<0.70: text = ""
            case ..<4.10: text = first
            case ..<4.95: text = "안녕하세요 여러분"
            case ..<5.60: text = "안녕하세요 여러분."
            case ..<6.30: text = paragraph
            default: text = paragraph.replacingOccurrences(of: "주 일정을", with: "달 일정을")
            }
            if text != lastText { speech.update?(text); panel.fitOnScreen(); lastText = text }
            XCTAssertEqual(try actualChip(in: panel), anchor)
            XCTAssertTrue(screen.visibleFrame.contains(panel.frame))
            let image = try bitmap()
            let ink = signalInk(image, chip: anchor)
            energy.append((time, ink.upper, ink.lower))
            if let directory {
                let file = String(format: "signal-%03d.png", index)
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(file))
                evidence.append("\(file) \(time) \(panel.frame.minX) \(panel.frame.minY) \(panel.frame.width) \(panel.frame.height) \(level) \(ink.upper) \(ink.lower)")
            }
        }
        if let directory {
            try evidence.joined(separator: "\n").write(to: directory.appendingPathComponent("signal-frames.txt"), atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(energy.filter { (0.35..<4.10).contains($0.time) }.allSatisfy { $0.upper + $0.lower > 1 },
                      "The signal should appear before text and span every unchanged-text frame")
        let quiet = energy.filter { (2.95..<3.85).contains($0.time) }
        XCTAssertGreaterThan(Set(quiet.map { Int(($0.upper + $0.lower) * 10) }).count, 4,
                             "The native panel must keep drawing different positions at a constant level")
        let pulse = energy.filter { (1.85..<2.80).contains($0.time) }
        let strongestLow = try XCTUnwrap(pulse.max { $0.lower < $1.lower })
        let strongestHigh = try XCTUnwrap(pulse.max { $0.upper < $1.upper })
        XCTAssertGreaterThan(strongestHigh.time - strongestLow.time, 0.07, "The brighter packet should crest higher later")
        print("Native quiet-loud-quiet peaks: lower=\(strongestLow), upper=\(strongestHigh)")

        key(false)
        XCTAssertFalse(model.recording)
        panel.fitOnScreen()
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor).upper, 0)
        try captureState("released")
        try await waitFor { !panel.isVisible }
        key(true)
        try await waitFor { model.recording && panel.isVisible }
        model.cancel()
        key(false)
        panel.fitOnScreen()
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor).lower, 0)
        try captureState("canceled")
        try await waitFor { !panel.isVisible }
        key(true)
        try await waitFor { model.recording && panel.isVisible }
        speech.fail?("Fixture audio failure")
        key(false)
        panel.fitOnScreen()
        XCTAssertTrue(model.error)
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor).lower, 0)
        try await waitFor { !panel.isVisible }

        reduceMotion = true
        key(true)
        try await waitFor { model.recording && panel.isVisible }
        speech.update?(first)
        panel.fitOnScreen()
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor).upper, 0)
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor).lower, 0)
        try captureState("reduce-motion")
        model.cancel()
        key(false)
        try await waitFor { !panel.isVisible }
    }

    @MainActor func testSettingsDragAndManualVisibilityDoNotAffectListeningAnchor() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let controls = CompanionControls(receiver: receiver, toggle: {}, showCode: {})
        let prefs = OverlayPositionDefaults()
        let settings = OverlayPanel(model: model, companionControls: controls, positionDefaults: prefs,
                                    isSettings: true, shouldReduceMotion: { true })
        var screenLookups = 0
        let panel = OverlayPanel(model: model, companionControls: controls, positionDefaults: nil, foregroundScreen: {
            screenLookups += 1
            return screen
        }, shouldReduceMotion: { true })
        model.expanded = true
        settings.fitOnScreen()
        XCTAssertTrue(settings.isVisible)
        let original = settings.frame
        settings.drag(from: original.center, to: original.center.offsetBy(dx: 120, dy: 80))
        XCTAssertTrue(settings.finishDrag(at: original.center.offsetBy(dx: 120, dy: 80)))
        let saved = settings.frame
        XCTAssertNotEqual(saved, original)
        let restored = OverlayPanel(model: model, companionControls: controls, positionDefaults: prefs, isSettings: true)
        restored.fitOnScreen()
        XCTAssertEqual(restored.frame, saved)
        restored.orderOut(nil)

        model.holdButton(true)
        try await waitFor { model.recording && panel.isVisible }
        let anchor = try actualChip(in: panel)
        XCTAssertEqual(anchor.midX, screen.visibleFrame.midX, accuracy: 0.01)
        speech.update?("안녕하세요")
        panel.fitOnScreen()
        panel.drag(from: anchor.center, to: anchor.center.offsetBy(dx: 100, dy: 80))
        XCTAssertFalse(panel.finishDrag(at: anchor.center.offsetBy(dx: 100, dy: 80)))
        XCTAssertEqual(try actualChip(in: panel), anchor)
        XCTAssertEqual(settings.frame, saved)
        XCTAssertEqual(screenLookups, 1)
        model.cancel()
        model.holdButton(false)
        try await waitFor { !panel.isVisible }
        XCTAssertTrue(settings.isVisible)
        model.expanded = false
        settings.fitOnScreen()
        XCTAssertFalse(settings.isVisible)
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

}

private extension CGPoint {
    func offsetBy(dx: CGFloat, dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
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
    var inputLevel = 10
    private(set) var cancelled = false
    var update: ((String) -> Void)?
    var fail: ((String) -> Void)?

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void, update: @escaping (String) -> Void) async throws {
        self.update = update
        fail = onFailure
        cancelled = false
    }
    func endInput() {}
    func finish() async throws -> String { "안녕하세요" }
    func cancel() { cancelled = true }
}
