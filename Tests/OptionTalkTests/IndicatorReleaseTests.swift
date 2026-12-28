import AVFoundation
import OptionTalkCore
import SwiftUI
@testable import OptionTalk
import XCTest

final class IndicatorReleaseTests: XCTestCase {
    @MainActor func testReleaseHidesRenderedIndicatorWhileFinalizationAndDeliveryArePending() async throws {
        for reduceMotion in [false, true] {
            let speech = ControlledSpeech()
            let target = ControlledTarget()
            let model = makeModel(speech: speech, target: target)
            defer { model.shutdown() }

            model.armSessionFixture()
            let side = model.shortcut
            func key(_ down: Bool) {
                model.keys.receive(type: .flagsChanged, code: side.keyCode, flags: down ? 0x80000 | side.deviceMask : 0)
            }

            key(true)
            try await wait { model.recording }
            let visible = CGRect(x: 0, y: 0, width: 800, height: 600)
            let anchor = PanelAnchor(display: "fixture", bottomCenter: CGPoint(x: 400, y: 18), visibleFrame: visible)
            let placement = CompactPanelLayout(anchor: anchor, visible: visible, showsPreview: true)
            var preview = OverlayPreview()
            XCTAssertTrue(preview.update(model.preview, maximumWidth: 200))
            let layout = OverlayPanel.Layout(placement: placement, previewSize: preview.size, showsSignal: true)
            let size = layout.frame.size
            let meter = VoiceMeter()
            let stream = VoiceParticleStream(seed: 4)
            meter.record(level: 18, bands: BandSnapshot([0.8, 0.7, 0.6, 0.6, 0.4, 0.3, 0.2]))
            let background = Color(red: 0.08, green: 0.11, blue: 0.15)
            func raster(_ content: some View) throws -> [UInt8] {
                let renderer = ImageRenderer(content: content.frame(width: size.width, height: size.height)
                    .background(background).environment(\.colorScheme, .dark))
                let image = try XCTUnwrap(renderer.cgImage)
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                try pixels.withUnsafeMutableBytes { bytes in
                    let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                        bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                return pixels
            }
            let backgroundPixels = try raster(Color.clear)
            func pixels() throws -> Int {
                let image = try raster(OverlayView(model: model, size: size, compactLayout: layout,
                    preview: preview, voiceMeter: meter, signal: stream, forceReduceMotion: reduceMotion))
                return zip(image, backgroundPixels).filter { $0 != $1 }.count
            }
            XCTAssertGreaterThan(try pixels(), 100)

            key(false)
            XCTAssertTrue(model.busy)
            XCTAssertFalse(model.machine.phase.showsDictationIndicator)
            XCTAssertEqual(try pixels(), 0)
            try await wait { speech.finishes == 1 }
            speech.partial?("늦게 도착한 문장")
            key(true)
            key(false)
            XCTAssertEqual(model.preview, "")
            XCTAssertEqual(try pixels(), 0)
            XCTAssertTrue(target.writes.isEmpty)

            speech.canFinish = true
            try await wait { target.writes.count == 1 }
            XCTAssertTrue(model.busy)
            XCTAssertEqual(try pixels(), 0)
            target.canConfirm = true
            try await wait { !model.busy }
            XCTAssertEqual(target.writes, ["최종 문장입니다"])
            XCTAssertEqual(try pixels(), 0)
        }
    }

    @MainActor func testNoPreviewCancelAndNewSessionHaveIndependentVisibility() async throws {
        let speech = ControlledSpeech()
        speech.initial = ""
        let target = ControlledTarget()
        let model = makeModel(speech: speech, target: target)
        defer { model.shutdown() }

        model.holdButton(true)
        try await wait { model.recording }
        XCTAssertTrue(model.machine.phase.showsDictationIndicator)
        XCTAssertFalse(model.showsLivePreview)
        model.holdButton(false)
        try await wait { speech.finishes == 1 }
        XCTAssertFalse(model.machine.phase.showsDictationIndicator)
        let latePartial = speech.partial
        model.cancel()
        XCTAssertFalse(model.machine.phase.showsDictationIndicator)
        model.holdButton(true)
        try await wait { model.recording }
        XCTAssertTrue(model.machine.phase.showsDictationIndicator)
        latePartial?("취소된 받아쓰기")
        XCTAssertEqual(model.preview, "")
        XCTAssertTrue(target.writes.isEmpty)
        model.cancel()
        XCTAssertFalse(model.machine.phase.showsDictationIndicator)
    }

    @MainActor private func makeModel(speech: ControlledSpeech, target: ControlledTarget) -> AppModel {
        AppModel(sessionFixture: .init(pid: -1, allowPaste: false, makeSpeech: { speech }, captureTarget: { target }),
                 dictionaryURL: URL(fileURLWithPath: NSTemporaryDirectory())
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension("json"),
                 preferences: UserDefaults(suiteName: UUID().uuidString)!, useNano: false)
    }

    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(predicate())
    }
}

@MainActor private final class ControlledSpeech: DictationSpeech {
    let inputLevel = 0
    var initial = "안녕하세요"
    var partial: ((String) -> Void)?
    var canFinish = false
    private(set) var finishes = 0

    func start(locale: String, preloaded: PreparedSpeech?, onFailure: @escaping (String) -> Void,
               update: @escaping (String) -> Void) async throws {
        partial = update
        update(initial)
    }

    func endInput() {}
    func cancel() {}

    func finish() async throws -> String {
        finishes += 1
        while !canFinish { try await Task.sleep(for: .milliseconds(2)) }
        return "최종 문장입니다"
    }
}

@MainActor private final class ControlledTarget: DictationInsertionTarget {
    var canConfirm = false
    private(set) var writes: [String] = []

    func invalidate() {}
    func validate(text: String) -> Bool { true }
    func stopObserving() {}

    func insert(_ text: String, allowPaste: Bool, recovery: ClipboardPaste.Recovery?,
                forceSelectedTextForFixture: Bool) async -> DictationDelivery {
        writes.append(text)
        while !canConfirm {
            do { try await Task.sleep(for: .milliseconds(2)) }
            catch { return .notDelivered("Cancelled") }
        }
        return .inserted("Verified")
    }
}
