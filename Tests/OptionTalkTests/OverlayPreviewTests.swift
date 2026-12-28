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
        let paragraph = String(repeating: "가나다라마바사아자차카타파하", count: 9)

        for reduceMotion in [false, true] {
            let panel = OverlayPanel(model: model, foregroundScreen: { screen },
                                     shouldReduceMotion: { reduceMotion })
            model.holdButton(true)
            panel.fitOnScreen()
            try await waitFor("overlay stage 1", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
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
                try await waitFor("overlay stage 2", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { panel.frame.height == expected && (index != 1 || panel.frame.width > widths[0]) }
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
            try await waitFor("overlay stage 3", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }

            model.holdButton(true)
            try await waitFor("overlay stage 4", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
            XCTAssertEqual(panel.frame, emptyFrame)
            speech.update?(phases[0].0)
            try await waitFor("overlay stage 5", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { panel.frame.width == widths[0] }
            XCTAssertEqual(panel.frame.height, 78)
            model.cancel()
            model.holdButton(false)
            try await waitFor("overlay stage 6", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
        }
    }

    @MainActor func testNativeGlyphInkFadesAcrossMultipleFramesAndPreservesUnchangedLetters() async throws {
        _ = NSApplication.shared
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in },
                             loadApple: { _, _, _, _ in .init(name: "synthetic ready", available: true, speech: nil) })
        defer { model.shutdown() }
        let directory = ProcessInfo.processInfo.environment["BLAAA_OVERLAY_EVIDENCE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let motionModes = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [true] : [false, true]
        for reduceMotion in motionModes {
            let panel = OverlayPanel(model: model, shouldReduceMotion: { reduceMotion })
            panel.appearance = NSAppearance(named: .aqua)
            model.holdButton(true)
            try await waitFor("overlay stage 7", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
            let host = try XCTUnwrap(panel.contentView)

            func capture(_ text: String, named name: String) async throws -> [[Int]] {
                let received = Date()
                speech.update?(text)
                panel.fitOnScreen()
                XCTAssertEqual(panel.frame.height, 78, "The full one-line layout is available before the ink forms")
                var bitmaps: [NSBitmapImageRep] = []
                for _ in 0..<32 {
                    try await Task.sleep(for: .milliseconds(12))
                    host.layoutSubtreeIfNeeded()
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    print("NATIVE_FRAME", name, bitmaps.count, Date().timeIntervalSince(received), "pixels", bitmap.pixelsWide, bitmap.pixelsHigh, "points", bitmap.size)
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
                    let background = image.colorAt(x: Int(14 * scale), y: Int(8 * scale))!.usingColorSpace(.deviceRGB)!
                    let darkSurface = max(background.redComponent, background.greenComponent, background.blueComponent) < 0.4
                    let advance = ("안" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).width
                    return (0..<5).map { index in
                        var ink = 0
                        for x in Int((14 + CGFloat(index) * advance) * scale)..<Int((14 + CGFloat(index + 1) * advance) * scale) {
                            for y in Int(8 * scale)..<Int(27 * scale) {
                                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                                      color.alphaComponent > 0.7,
                                      (darkSurface ? min(color.redComponent, color.greenComponent, color.blueComponent) > 0.63 : max(color.redComponent, color.greenComponent, color.blueComponent) < 0.63),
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
                try await waitFor("overlay stage 8", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
                model.holdButton(true)
                try await waitFor("overlay stage 9", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
                let reset = try await capture("안녕하세유", named: "04-reset")
                XCTAssertTrue(zip(reset[0], corrected).allSatisfy { Double($0) < 0.30 * Double($1) })
                XCTAssertEqual(reset.last, corrected, "The next session forms the whole phrase again")
            }
            model.cancel()
            model.holdButton(false)
            try await waitFor("overlay stage 10", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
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
                             useNano: false, saveNanoPreference: { _ in },
                             loadApple: { _, _, _, _ in .init(name: "synthetic ready", available: true, speech: nil) })
        defer { model.shutdown() }
        model.armSessionFixture()
        let side = model.keys.side
        func key(_ down: Bool) {
            print("KEY_BEFORE", down, "held", model.keys.held, "phase", model.machine.phase, "busy", model.busy, "preparing", model.preparingModel, "ready", model.modelReady, "pending", String(describing: Mirror(reflecting: model).children.first { $0.label == "pendingPress" }?.value))
            model.keys.receive(type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
            print("KEY_AFTER", down, "held", model.keys.held, "phase", model.machine.phase, "events", model.sessionEvents, "pending", String(describing: Mirror(reflecting: model).children.first { $0.label == "pendingPress" }?.value))
        }
        var reduceMotion = false
        let panel = OverlayPanel(model: model, foregroundScreen: { screen }, shouldReduceMotion: { reduceMotion })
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
        func signalInk(_ image: NSBitmapImageRep, chip: CGRect) -> Double {
            let scale = CGFloat(image.pixelsWide) / image.size.width
            let center = chip.midX - panel.frame.minX
            let top = panel.frame.maxY - chip.maxY
            let left = max(0, Int((center - 32) * scale))
            let right = min(image.pixelsWide, Int((center + 32) * scale))
            let firstRow = max(0, Int((top - 11) * scale))
            let lastRow = max(firstRow, min(image.pixelsHigh, Int((top - 2) * scale)))
            var ink = 0.0
            for x in left..<right {
                for y in firstRow..<lastRow {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          color.redComponent > 0.24 else { continue }
                    ink += color.redComponent * color.alphaComponent
                }
            }
            return ink
        }

        key(true)
        try await waitFor("overlay stage 11", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
        let anchor = try actualChip(in: panel)
        XCTAssertEqual(anchor.minY, screen.visibleFrame.minY + 18, accuracy: 0.01)
        speech.inputLevel = 0
        model.refreshInputLevel()
        let start = Date()
        var evidence: [String] = []
        var energy: [(time: Double, ink: Double)] = []
        let paragraph = "안녕하세요 여러분. 오늘 회의에서는 새 안건을 검토하고, 남은 일과 다음 주 일정을 함께 정하겠습니다."
        let first = "안녕하세요"
        var lastText = ""
        for index in 0..<220 {
            let delay = Double(index) / 30 + start.timeIntervalSinceNow
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            let time = Date().timeIntervalSince(start)
            let level: Int
            switch time {
            case ..<0.55: level = 16
            case ..<1.40: level = 0
            case ..<2.80: level = 8
            case ..<3.90: level = 15
            case ..<5.00: level = 23
            case ..<5.40: level = 0
            case ..<5.56: level = 23
            default: level = 0
            }
            speech.inputLevel = level
            let strength = Double(level) / 24
            speech.inputBands = BandSnapshot([0.9, 0.67, 0.82, 0.98, 0.71, 0.53, 0.39].map { $0 * strength })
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
            energy.append((time, ink))
            if let directory {
                let file = String(format: "signal-%03d.png", index)
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(file))
                evidence.append("\(file) \(time) \(panel.frame.minX) \(panel.frame.minY) \(panel.frame.width) \(panel.frame.height) \(level) \(ink)")
            }
        }
        if let directory {
            try evidence.joined(separator: "\n").write(to: directory.appendingPathComponent("signal-frames.txt"), atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(energy.filter { $0.time < 0.70 }.allSatisfy { $0.ink == 0 },
                      "The listening chip alone draws no particles")
        XCTAssertTrue(energy.filter { (0.9..<1.4).contains($0.time) }.allSatisfy { $0.ink == 0 })
        let quiet = energy.filter { (1.6..<2.8).contains($0.time) }.map(\.ink)
        let loud = energy.filter { (4.2..<5.0).contains($0.time) }.map(\.ink)
        let quietAverage = quiet.reduce(0, +) / Double(quiet.count)
        let loudAverage = loud.reduce(0, +) / Double(loud.count)
        XCTAssertGreaterThan(quietAverage, 0)
        XCTAssertGreaterThan(loudAverage, quietAverage * 2)
        XCTAssertGreaterThan(Set(loud.map { Int($0.rounded()) }).count, 4,
                             "The native panel draws moving particles while the text is unchanged")
        XCTAssertTrue(energy.filter { $0.time > 6.15 }.allSatisfy { $0.ink == 0 }, "Flights clear after cutoff")
        key(false)
        XCTAssertFalse(model.recording)
        panel.fitOnScreen()
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor), 0)
        try captureState("released")
        try await waitFor("overlay stage 12", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
        key(true)
        try await waitFor("overlay stage 13", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
        model.cancel()
        key(false)
        panel.fitOnScreen()
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor), 0)
        try captureState("canceled")
        try await waitFor("overlay stage 14", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
        key(true)
        try await waitFor("overlay stage 15", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
        speech.fail?("Fixture audio failure")
        key(false)
        panel.fitOnScreen()
        XCTAssertTrue(model.error)
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor), 0)
        try await waitFor("overlay stage 16", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }

        reduceMotion = true
        key(true)
        try await waitFor("overlay stage 17", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
        speech.update?(first)
        panel.fitOnScreen()
        XCTAssertEqual(signalInk(try bitmap(), chip: anchor), 0)
        try captureState("reduce-motion")
        model.cancel()
        key(false)
        try await waitFor("overlay stage 18", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
    }

    @MainActor func testSettingsAndDictationIndicatorAreIndependent() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let speech = OverlayFixtureSpeech()
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { speech }),
                             useNano: false, saveNanoPreference: { _ in })
        let receiver = CompanionReceiver(captureCaret: { nil }, allowsInsertion: { false })
        let controls = CompanionControls(receiver: receiver, toggle: {}, showCode: {})
        let settings = SettingsWindow(model: model, companion: controls, hold: model.holdButton)
        defer { model.shutdown(); settings.window.orderOut(nil) }
        var screenLookups = 0
        let panel = OverlayPanel(model: model, foregroundScreen: {
            screenLookups += 1
            return screen
        }, shouldReduceMotion: { true })
        panel.fitOnScreen()
        XCTAssertFalse(panel.isVisible)
        settings.window.orderFrontRegardless()
        XCTAssertTrue(settings.window.isVisible)
        XCTAssertFalse(panel.isVisible)

        model.holdButton(true)
        try await waitFor("overlay stage 19", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { model.recording && panel.isVisible }
        let anchor = try actualChip(in: panel)
        XCTAssertEqual(anchor.midX, screen.visibleFrame.midX, accuracy: 0.01)
        XCTAssertTrue(panel.ignoresMouseEvents)
        speech.update?("안녕하세요")
        panel.fitOnScreen()
        XCTAssertEqual(try actualChip(in: panel), anchor)
        XCTAssertEqual(screenLookups, 1)
        settings.window.close()
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(model.recording)
        model.cancel()
        model.holdButton(false)
        try await waitFor("overlay stage 20", state: { "recording=\(model.recording) preparingModel=\(model.preparingModel) busy=\(model.busy) status=\(model.status)" }) { !panel.isVisible }
        XCTAssertFalse(settings.window.isVisible)
    }

    @MainActor func testReduceMotionOrdersOutWithoutFade() {
        _ = NSApplication.shared
        let model = AppModel(sessionFixture: .init(pid: 0, allowPaste: false, makeSpeech: { OverlayFixtureSpeech() }),
                             useNano: false, saveNanoPreference: { _ in })
        defer { model.shutdown() }
        let panel = OverlayPanel(model: model, shouldReduceMotion: { true })
        model.holdButton(true)
        panel.fitOnScreen()
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
        model.cancel()
        panel.fitOnScreen()
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    @MainActor private func waitFor(_ label: String = #function, state: () -> String = { "" }, file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate(), "Timed out at \(label): \(state())", file: file, line: line)
    }

    @MainActor private func actualChip(in panel: OverlayPanel) throws -> CGRect {
        func surface(_ view: NSView) -> DictationIndicatorAccessibility? {
            (view as? DictationIndicatorAccessibility) ?? view.subviews.lazy.compactMap(surface).first
        }
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        let indicator = try XCTUnwrap(surface(host))
        return panel.convertToScreen(indicator.convert(indicator.bounds, to: nil))
    }

}

@MainActor private final class OverlayFixtureSpeech: DictationSpeech {
    var inputLevel = 10
    var inputBands = BandSnapshot.zero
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
