import Foundation
@testable import OptionTalk
import XCTest

final class NanoAvailabilityTests: XCTestCase {
    @MainActor func testDisabledStartupAndRapidToggleIgnoreLateLoadFailure() async throws {
        var loads: [CheckedContinuation<NanoSpeechRuntime?, Error>] = []
        var saved: [Bool] = []
        let app = AppModel(useNano: false, saveNanoPreference: { saved.append($0) }, loadNano: {
            try await withCheckedThrowingContinuation { loads.append($0) }
        })
        defer {
            app.shutdown()
            loads.forEach { $0.resume(returning: nil) }
        }
        app.updateNanoAvailability()
        let off = app.nanoStatus
        await Task.yield()
        XCTAssertTrue(loads.isEmpty)
        XCTAssertNil(app.nano)
        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)

        app.useNano = true
        try await wait { loads.count == 1 }
        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
        app.useNano = false
        XCTAssertNil(app.nano)
        XCTAssertEqual(app.nanoStatus, off)
        app.useNano = true
        let loading = app.nanoStatus
        await Task.yield()
        XCTAssertEqual(loads.count, 1)
        loads.removeFirst().resume(throwing: TalkError("Old load failed after a toggle"))
        try await wait { loads.count == 1 }
        XCTAssertEqual(app.nanoStatus, loading)

        app.useNano = false
        loads.removeFirst().resume(throwing: TalkError("Load failed after disable"))
        await Task.yield()
        XCTAssertEqual(app.nanoStatus, off)
        XCTAssertNil(app.nano)
        XCTAssertEqual(saved, [true, false, true, false])
    }

    @MainActor func testInstalledRuntimeLoadsOnEnableAndReleasesOnDisable() async throws {
        guard ProcessInfo.processInfo.environment["BLAAA_TEST_NANO_RUNTIME"] == "1" else {
            throw XCTSkip("Requires local Nano weights")
        }
        var firstLoad: CheckedContinuation<Void, Never>?
        var pauseFirstLoad = true
        weak var abandonedRuntime: NanoSpeechRuntime?
        let app = AppModel(useNano: false, saveNanoPreference: { _ in }, loadNano: {
            let runtime = try await NanoSpeechRuntime.loadInstalled()
            if pauseFirstLoad {
                await withCheckedContinuation { continuation in
                    abandonedRuntime = runtime
                    firstLoad = continuation
                }
            }
            return runtime
        })
        defer {
            app.shutdown()
            firstLoad?.resume()
        }
        app.updateNanoAvailability()
        XCTAssertNil(app.nano)
        app.useNano = true
        try await wait(seconds: 90) { firstLoad != nil }
        XCTAssertNotNil(abandonedRuntime)
        app.useNano = false
        pauseFirstLoad = false
        firstLoad?.resume()
        firstLoad = nil
        try await wait { abandonedRuntime == nil }
        XCTAssertNil(app.nano)

        app.useNano = true
        try await wait(seconds: 90) { app.nano != nil }
        XCTAssertTrue(app.makeDictationSpeech() is NanoSpeechSession)
        weak let runtime = app.nano
        app.useNano = false
        XCTAssertNil(app.nano)
        try await wait { runtime == nil }

        XCTAssertTrue(app.makeDictationSpeech() is SpeechSession)
    }

    func testModelReaderPinsGenerationAcrossPublicationAndSupportsLegacyDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let old = root.appending(path: ".revisions/old", directoryHint: .isDirectory)
        let new = root.appending(path: ".revisions/new", directoryHint: .isDirectory)
        let current = root.appending(path: "current")
        try "legacy".write(to: root.appending(path: "vocab.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(NanoSpeechRuntime.resolveModelDirectory(root: root).path, root.path)
        for revision in [old, new] {
            try fm.createDirectory(at: revision, withIntermediateDirectories: true)
            try revision.lastPathComponent.write(to: revision.appending(path: "vocab.json"), atomically: true, encoding: .utf8)
        }
        try fm.createSymbolicLink(atPath: current.path, withDestinationPath: ".revisions/old")
        let pinned = NanoSpeechRuntime.resolveModelDirectory(root: root)
        let next = root.appending(path: "next")
        try fm.createSymbolicLink(atPath: next.path, withDestinationPath: ".revisions/new")
        XCTAssertEqual(rename(next.path, current.path), 0)
        XCTAssertEqual(try String(contentsOf: pinned.appending(path: "vocab.json"), encoding: .utf8), "old")
        let updated = NanoSpeechRuntime.resolveModelDirectory(root: root)
        XCTAssertEqual(try String(contentsOf: updated.appending(path: "vocab.json"), encoding: .utf8), "new")
    }

    @MainActor private func wait(seconds: Int = 3, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TalkError("Timed out waiting for Nano availability") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
