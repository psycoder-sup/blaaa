import Foundation
import Network
import Security

/// One enrollment generation. The Bonjour label and the TLS secret are independent.
public struct RememberedDevice: Codable, Equatable {
    public let id: UUID
    public let macName: String
    private let secret: Data

    public static func generate(macName: String) throws -> Self {
        let name = String(macName.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }.prefix(80))
        return Self(id: UUID(), macName: name.isEmpty ? "Mac" : name,
                    secret: try randomCredential(byteCount: 32))
    }

    var isValid: Bool {
        secret.count == 32 && !macName.isEmpty && macName.unicodeScalars.count <= 80 &&
        !macName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    public var serviceName: String { "Blaaa-R-" + id.uuidString }

    public func parameters() -> NWParameters {
        let identity = Array("Blaaa-Remembered-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        return PairingCode.parameters(key: secret, identity: identity)
    }
}

@MainActor public protocol RememberedDeviceStore {
    func load() throws -> RememberedDevice?
    func save(_ device: RememberedDevice) throws
    func remove() throws
}

@MainActor public struct KeychainRememberedDeviceStore: RememberedDeviceStore {
    private struct KeychainFailure: Error { let status: OSStatus }
    private let service: String
    private let preferences: UserDefaults
    private var erasePendingKey: String { service + ".erasePending" }

    public init(service: String = "local.optiontalk.remembered-companion.v1", preferences: UserDefaults = .standard) {
        self.service = service
        self.preferences = preferences
    }

    private func query(adding: Bool = false) throws -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "enrolled-peer"
        ]
        #if os(macOS)
        // The existing Developer ID bundle uses the user's local, file-based Keychain.
        // SecItemAdd applies the caller's signing identity to the item's default ACL.
        var keychain: SecKeychain?
        let status = SecKeychainCopyDomainDefault(.user, &keychain)
        guard status == errSecSuccess, let keychain else { throw KeychainFailure(status: status) }
        if adding {
            query[kSecUseKeychain as String] = keychain
        } else {
            query[kSecMatchSearchList as String] = [keychain]
        }
        #else
        query[kSecAttrSynchronizable as String] = false
        if adding { query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
        #endif
        return query
    }

    public func load() throws -> RememberedDevice? {
        if preferences.bool(forKey: erasePendingKey) {
            try remove()
            return nil
        }
        var query = try query()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
        guard let data = result as? Data else { throw CocoaError(.fileReadCorruptFile) }
        let device = try JSONDecoder().decode(RememberedDevice.self, from: data)
        guard device.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return device
    }

    public func save(_ device: RememberedDevice) throws {
        guard device.isValid else { throw CocoaError(.fileWriteUnknown) }
        if preferences.bool(forKey: erasePendingKey) { try remove() }
        let data = try JSONEncoder().encode(device)
        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(try query() as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = try query(adding: true)
            add[kSecValueData as String] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
    }

    public func remove() throws {
        // A failed removal stays disabled across launches and is retried before loading.
        preferences.set(true, forKey: erasePendingKey)
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainFailure(status: status)
        }
        preferences.removeObject(forKey: erasePendingKey)
    }
}
