import CryptoKit
import Foundation
import Network
import Security

public struct PairingCode {
    private let key: Data
    private static let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
    private static let identity = DispatchData("Blaaa-Companion-v1".utf8)

    public static func generate() throws -> Self {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CocoaError(.featureUnsupported)
        }
        return Self(key: Data(bytes))
    }

    private init(key: Data) { self.key = key }

    public init?(_ typedCode: String) {
        let hex = typedCode.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard hex.utf8.count == 32, hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            return nil
        }
        var bytes = Data()
        var index = hex.startIndex
        for _ in 0..<16 {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(key: bytes)
    }

    public var display: String {
        key.map { String(format: "%02X", $0) }.enumerated().map { index, byte in
            index > 0 && index.isMultiple(of: 2) ? "-" + byte : byte
        }.joined()
    }

    // The public discovery name selects a candidate. It is never proof of identity.
    public var serviceName: String {
        let digest = SHA256.hash(data: Data("Blaaa Bonjour v1".utf8) + key)
        return "Blaaa-" + digest.prefix(8).map { String(format: "%02X", $0) }.joined()
    }

    public func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_append_tls_ciphersuite(options, Self.cipher)
        sec_protocol_options_add_pre_shared_key(options, key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
                                                Self.identity as __DispatchData)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    static func isAuthenticated(_ connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return false
        }
        let security = metadata.securityProtocolMetadata
        return sec_protocol_metadata_get_negotiated_tls_protocol_version(security) == .TLSv12 &&
               sec_protocol_metadata_get_negotiated_tls_ciphersuite(security) == cipher
    }
}

private extension DispatchData {
    init(_ bytes: String.UTF8View) {
        self = Array(bytes).withUnsafeBytes { DispatchData(bytes: $0) }
    }
}
