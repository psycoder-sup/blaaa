import AppKit
@testable import BlaaaCompanionLink
import Network
@testable import OptionTalk
import XCTest

@MainActor final class RememberedCompanionTests: XCTestCase {
    private final class MemoryStore: RememberedDeviceStore {
        var device: RememberedDevice?
        var refuseSave = false
        var refuseRemoval = false
        var removalPending = false

        func load() throws -> RememberedDevice? {
            if removalPending { try remove() }
            return device
        }

        func save(_ device: RememberedDevice) throws {
            if refuseSave { throw CocoaError(.fileWriteNoPermission) }
            self.device = device
        }

        func remove() throws {
            removalPending = true
            if refuseRemoval { throw CocoaError(.fileWriteNoPermission) }
            device = nil
            removalPending = false
        }
    }

    @MainActor private final class Discovery {
        private(set) var names: [String] = []
        private(set) var callbacks: [@MainActor (NWEndpoint?) -> Void] = []
        private(set) var cancelled = 0

        func browse(_ name: String, _ callback: @escaping @MainActor (NWEndpoint?) -> Void) -> () -> Void {
            names.append(name)
            callbacks.append(callback)
            return { self.cancelled += 1 }
        }

        func find(port: NWEndpoint.Port) {
            callbacks.last?(.hostPort(host: "127.0.0.1", port: port))
        }
    }

    @MainActor private struct Fixture {
        let mac = MemoryStore()
        let phone = MemoryStore()
        let discovery = Discovery()
        let receiver: CompanionReceiver
        let link: PhoneLink
        let code: PairingCode

        init(clipboard: NSPasteboard? = nil,
             canCopy: @escaping @MainActor () -> Bool = { false },
             isSecure: @escaping @MainActor () -> Bool = { false }) throws {
            receiver = CompanionReceiver(permitsClipboardFallback: canCopy,
                                         clipboard: { clipboard ?? .general }, secureInputEnabled: isSecure,
                                         store: mac) { clipboard != nil }
            link = PhoneLink(store: phone, attemptLimit: .seconds(2), browse: discovery.browse)
            code = try PairingCode.generate()
        }
    }

    func testOptInIsRequiredAndCopyRecoveryStillUsesExistingProtocol() async throws {
        let f = try Fixture()
        defer { f.link.disconnect(); f.receiver.stop() }
        try await pair(f, remember: false)
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.phone.device)
        XCTAssertNil(f.receiver.rememberedPort)
        let release = expectation(description: "unsafe test caret offers copy recovery")
        f.link.onMessage = { if $0 == .released(1, false) { release.fulfill() } }
        XCTAssertEqual(f.link.markRelease(), 1)
        await fulfillment(of: [release], timeout: 2)

        f.link.setForeground(false, enteringBackground: true)
        f.link.setForeground(true, enteringBackground: false)
        XCTAssertEqual(f.link.status, .off)
        XCTAssertEqual(f.discovery.names.count, 1)
    }

    func testForegroundRestoreAndManualDisconnectAcrossVisibleSession() async throws {
        let f = try Fixture()
        defer { f.link.disconnect(); f.receiver.stop() }
        try await pair(f)
        let enrolled = try XCTUnwrap(f.phone.device)
        XCTAssertTrue(f.mac.device == enrolled)
        XCTAssertNotEqual(f.code.serviceName, enrolled.serviceName)
        try await waitUntil { f.receiver.rememberedPort != nil }
        var port = try XCTUnwrap(f.receiver.rememberedPort)

        f.link.setForeground(false, enteringBackground: false)
        XCTAssertNil(f.link.markRelease())
        XCTAssertFalse(f.link.send(.final(1, "synthetic")))
        f.link.setForeground(false, enteringBackground: true)
        try await waitUntil { f.receiver.status == L10n.text("companion.ready") }
        f.link.setForeground(true, enteringBackground: false)
        XCTAssertEqual(f.discovery.names.last, enrolled.serviceName)
        f.link.reconnect()
        XCTAssertEqual(f.discovery.names.count, 2)
        f.discovery.find(port: port)
        try await waitUntil { f.link.status == .connected }

        f.link.disconnect()
        f.link.setForeground(false, enteringBackground: false)
        f.link.setForeground(true, enteringBackground: false)
        XCTAssertEqual(f.link.status, .off)
        XCTAssertEqual(f.discovery.names.count, 2)
        f.link.setForeground(false, enteringBackground: true)
        f.link.setForeground(true, enteringBackground: false)
        XCTAssertEqual(f.discovery.names.count, 3)
        f.link.setForeground(false, enteringBackground: true)
        f.receiver.stop()

        let restartedMac = CompanionReceiver(store: f.mac) { false }
        let restartedPhone = PhoneLink(store: f.phone, browse: f.discovery.browse)
        defer { restartedPhone.disconnect(); restartedMac.stop() }
        XCTAssertFalse(restartedMac.enabled)
        XCTAssertNil(restartedMac.rememberedPort)
        try restartedMac.start(code: .generate(), advertise: false)
        try await waitUntil { restartedMac.rememberedPort != nil }
        port = try XCTUnwrap(restartedMac.rememberedPort)
        restartedPhone.setForeground(true, enteringBackground: false)
        f.discovery.find(port: port)
        try await waitUntil { restartedPhone.status == .connected }
        XCTAssertEqual(f.discovery.names.last, enrolled.serviceName)
    }

    func testAuthenticatedClipboardOnlyFallbackRespectsReleaseAndNewerCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("original", forType: .string)
        var ordinaryField = true
        var secureInput = false
        let f = try Fixture(clipboard: board, canCopy: { ordinaryField }, isSecure: { secureInput })
        defer { f.link.disconnect(); f.receiver.stop() }
        try await pair(f, remember: false)
        var messages: [CompanionMessage] = []
        f.link.onMessage = { messages.append($0) }

        let first = try XCTUnwrap(f.link.markRelease())
        XCTAssertFalse(f.link.send(.final(first, "test")))
        try await waitUntil { messages.last == .released(first, true) }
        XCTAssertTrue(f.link.send(.final(first, "test")))
        XCTAssertFalse(f.link.send(.final(first, "duplicate")))
        try await waitUntil { messages.last == .receipt(first, .copiedToMacClipboard) }
        XCTAssertEqual(board.string(forType: .string), "test")

        let second = try XCTUnwrap(f.link.markRelease())
        try await waitUntil { messages.last == .released(second, true) }
        board.clearContents()
        board.setString("independent copy", forType: .string)
        XCTAssertTrue(f.link.send(.final(second, "must not overwrite")))
        try await waitUntil { messages.last == .receipt(second, .unsafe) }
        XCTAssertEqual(board.string(forType: .string), "independent copy")

        let third = try XCTUnwrap(f.link.markRelease())
        try await waitUntil { messages.last == .released(third, true) }
        ordinaryField = false
        XCTAssertTrue(f.link.send(.final(third, "sensitive field")))
        try await waitUntil { messages.last == .receipt(third, .unsafe) }
        XCTAssertEqual(board.string(forType: .string), "independent copy")
        let fourth = try XCTUnwrap(f.link.markRelease())
        try await waitUntil { messages.last == .released(fourth, false) }
        XCTAssertFalse(f.link.send(.final(fourth, "sensitive release")))

        ordinaryField = true
        secureInput = true
        let secureRelease = try XCTUnwrap(f.link.markRelease())
        try await waitUntil { messages.last == .released(secureRelease, false) }
        XCTAssertFalse(f.link.send(.final(secureRelease, "secure input")))
        secureInput = false
        let fifth = try XCTUnwrap(f.link.markRelease())
        try await waitUntil { messages.last == .released(fifth, true) }
        f.link.setForeground(false, enteringBackground: true)
        XCTAssertFalse(f.link.send(.final(fifth, "stale")))
        try await waitUntil { f.receiver.status == L10n.text("companion.ready") }
        try await pair(f, remember: false)
        XCTAssertFalse(f.link.send(.final(fifth, "stale")))
        XCTAssertEqual(board.string(forType: .string), "independent copy")

        let sixth = try XCTUnwrap(f.link.markRelease())
        try await waitUntil { messages.last == .released(sixth, true) }
        XCTAssertTrue(f.link.send(.cancel(sixth)))
        XCTAssertFalse(f.link.send(.final(sixth, "cancelled")))
        XCTAssertEqual(board.string(forType: .string), "independent copy")
    }

    func testUnavailableAndSpoofedRememberedEndpointFailWithinBound() async throws {
        let mac = MemoryStore()
        let phone = MemoryStore()
        let wrong = try RememberedDevice.generate(macName: "Different Mac")
        let expected = try RememberedDevice.generate(macName: "Remembered Mac")
        mac.device = wrong
        phone.device = expected
        let discovery = Discovery()
        let receiver = CompanionReceiver(store: mac) { false }
        let link = PhoneLink(store: phone, attemptLimit: .milliseconds(250), browse: discovery.browse)
        defer { link.disconnect(); receiver.stop() }

        link.setForeground(true, enteringBackground: false)
        try await waitUntil { link.status == .unavailable }
        XCTAssertEqual(discovery.names, [expected.serviceName])
        XCTAssertEqual(discovery.cancelled, 1)

        try receiver.start(code: .generate(), advertise: false)
        try await waitUntil { receiver.rememberedPort != nil }
        link.reconnect()
        // Pretend a different Mac advertised the same public label.
        discovery.find(port: try XCTUnwrap(receiver.rememberedPort))
        try await waitUntil { link.status == .unavailable }
        XCTAssertEqual(receiver.status, L10n.text("companion.ready"))
        XCTAssertTrue(phone.device == expected)
    }

    func testConnectedForgetFromEitherDevice() async throws {
        let f = try Fixture()
        defer { f.link.disconnect(); f.receiver.stop() }
        try await pair(f)
        f.link.forget()
        try await waitUntil { f.link.status == .off && f.receiver.status == L10n.text("companion.ready") }
        XCTAssertNil(f.phone.device)
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.receiver.rememberedPort)

        try await pair(f)
        f.receiver.forgetDevice()
        try await waitUntil { f.link.status == .off && f.receiver.status == L10n.text("companion.ready") }
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.phone.device)
        XCTAssertNil(f.receiver.rememberedPort)
    }

    func testOfflinePhoneForgetCancelsQueuedDiscoveryAndReEnrollmentRotatesAuthorization() async throws {
        let f = try Fixture()
        defer { f.link.disconnect(); f.receiver.stop() }
        try await pair(f)
        let oldID = try XCTUnwrap(f.phone.device?.id)
        f.link.setForeground(false, enteringBackground: true)
        try await waitUntil { f.receiver.status == L10n.text("companion.ready") && f.receiver.rememberedPort != nil }
        let oldPort = try XCTUnwrap(f.receiver.rememberedPort)

        f.link.setForeground(true, enteringBackground: false)
        let queued = try XCTUnwrap(f.discovery.callbacks.last)
        f.link.forget()
        queued(.hostPort(host: "127.0.0.1", port: oldPort))
        XCTAssertEqual(f.link.status, .off)
        XCTAssertNil(f.phone.device)
        XCTAssertEqual(f.mac.device?.id, oldID)

        try await pair(f)
        XCTAssertNotEqual(f.mac.device?.id, oldID)
        XCTAssertEqual(f.phone.device?.id, f.mac.device?.id)

        f.link.setForeground(false, enteringBackground: true)
        try await waitUntil { f.receiver.status == L10n.text("companion.ready") }
        f.receiver.stop()
        f.receiver.forgetDevice()
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.receiver.rememberedPort)
        XCTAssertNotNil(f.phone.device)
    }

    func testStorageFailuresNeverEnableRememberedAuthorization() async throws {
        let f = try Fixture()
        defer { f.link.disconnect(); f.receiver.stop() }
        f.mac.refuseSave = true
        try await pair(f)
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.phone.device)

        f.link.disconnect()
        try await waitUntil { f.receiver.status == L10n.text("companion.ready") }
        f.mac.refuseSave = false
        f.phone.refuseSave = true
        f.link.connect(using: f.code, remember: true)
        f.discovery.find(port: try XCTUnwrap(f.receiver.port))
        try await waitUntil { f.link.status == .off && f.receiver.status == L10n.text("companion.ready") }
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.phone.device)

        f.phone.refuseSave = false
        try await pair(f)
        f.phone.refuseRemoval = true
        f.link.forget()
        try await waitUntil { f.link.status == .off && f.receiver.status == L10n.text("companion.ready") }
        XCTAssertNil(f.mac.device)
        XCTAssertNil(f.link.remembered)
        XCTAssertTrue(f.link.storageUnavailable)
        f.link.setForeground(false, enteringBackground: true)
        f.link.setForeground(true, enteringBackground: false)
        XCTAssertEqual(f.link.status, .off)
        XCTAssertTrue(f.link.storageUnavailable)
        f.phone.refuseRemoval = false
        f.link.forget()
        XCTAssertNil(f.phone.device)
        XCTAssertFalse(f.link.storageUnavailable)
    }

    func testLocalKeychainRoundTripReplacementAndDeletion() throws {
        let service = "local.optiontalk.tests." + UUID().uuidString
        let first = KeychainRememberedDeviceStore(service: service)
        defer { try? first.remove() }
        XCTAssertNil(try first.load())
        let device = try RememberedDevice.generate(macName: "Fixture Mac")
        try first.save(device)

        let reopened = KeychainRememberedDeviceStore(service: service)
        let reopenedDevice = try reopened.load()
        XCTAssertTrue(reopenedDevice == device)
        let replacement = try RememberedDevice.generate(macName: "New Fixture Mac")
        try reopened.save(replacement)
        let replacedDevice = try first.load()
        XCTAssertTrue(replacedDevice == replacement)
        try reopened.remove()
        XCTAssertNil(try first.load())
        try first.remove()
    }

    private func pair(_ f: Fixture, remember: Bool = true) async throws {
        if !f.receiver.enabled { try f.receiver.start(code: f.code, advertise: false) }
        try await waitUntil { f.receiver.port != nil && f.receiver.status == L10n.text("companion.ready") }
        f.link.setForeground(true, enteringBackground: false)
        f.link.connect(using: f.code, remember: remember)
        XCTAssertEqual(f.discovery.names.last, f.code.serviceName)
        f.discovery.find(port: try XCTUnwrap(f.receiver.port))
        try await waitUntil { f.link.status == .connected }
    }

    private enum WaitFailure: Error { case timedOut }

    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the expected companion state", file: file, line: line)
                throw WaitFailure.timedOut
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
