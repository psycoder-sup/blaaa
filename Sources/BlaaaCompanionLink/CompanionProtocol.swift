import Foundation

public enum CompanionProtocol {
    public static let serviceType = "_blaaa-link._tcp"
    public static let maxTextBytes = 8_192
    static let maxFrameBytes = 64 * 1024

    public static func canInsert(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.utf8.count <= maxTextBytes &&
        !text.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        })
    }
}

public enum Delivery: String, Codable, Equatable {
    case inserted, copiedToMacClipboard, unsafe, unconfirmed
}

public enum CompanionMessage: Codable, Equatable {
    case ready
    case rememberMac
    case remembered(RememberedDevice)
    case rememberUnavailable
    case revoke(UUID)
    case revoked(UUID)
    // Old peers ignore this optional key and continue their insertion-only handshake.
    case stop(UInt64, compatibilityPaste: Bool? = nil)
    case released(UInt64, Bool)
    case cancel(UInt64)
    case final(UInt64, String)
    case receipt(UInt64, Delivery)
}

/// Scoped to one authenticated connection. A release is consumed before any write.
public struct ReleaseGate {
    private var latest: UInt64 = 0
    private var pending: UInt64?
    private var expires: ContinuousClock.Instant?

    public init() {}

    public mutating func stop(_ id: UInt64, now: ContinuousClock.Instant = .now) -> Bool {
        guard id > latest else { return false }
        latest = id
        pending = id
        expires = now.advanced(by: .seconds(12))
        return true
    }

    public mutating func consume(_ id: UInt64, now: ContinuousClock.Instant = .now) -> Bool {
        guard pending == id else { return false }
        pending = nil
        guard let expires else { return false }
        return now < expires
    }
}
