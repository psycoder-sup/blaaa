import CryptoKit
import Foundation
import Network
import Security

public struct PairingCode {
    private let key: Data
    private let shortDisplay: String?
    private static let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
    private static let identity = DispatchData("Blaaa-Companion-v1".utf8)

    public static func generate() throws -> Self {
        try Self(key: randomCredential(byteCount: 16))
    }

    fileprivate init(key: Data, shortDisplay: String? = nil) {
        self.key = key
        self.shortDisplay = shortDisplay
    }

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
        if let shortDisplay { return shortDisplay }
        return key.map { String(format: "%02X", $0) }.enumerated().map { index, byte in
            index > 0 && index.isMultiple(of: 2) ? "-" + byte : byte
        }.joined()
    }

    // The public discovery name selects a candidate. It is never proof of identity.
    public var serviceName: String {
        let digest = SHA256.hash(data: Data("Blaaa Bonjour v1".utf8) + key)
        return "Blaaa-" + digest.prefix(8).map { String(format: "%02X", $0) }.joined()
    }

    public func parameters() -> NWParameters {
        Self.parameters(key: key, identity: Self.identity)
    }

    static func parameters(key: Data, identity: DispatchData) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_append_tls_ciphersuite(options, Self.cipher)
        sec_protocol_options_add_pre_shared_key(options, key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
                                                identity as __DispatchData)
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

/// The compile-time flag and a signed, locally injected seed are both required for PIN entry.
public struct PairingEnrollment {
    #if DEBUG || BLAAA_LOCAL_ACCEPTANCE_PAIRING
    private let seed: SymmetricKey?

    init(acceptanceSeed: Data?) {
        seed = acceptanceSeed.flatMap { $0.count == 32 ? SymmetricKey(data: $0) : nil }
        usesLocalPIN = true
    }
    #endif

    private init() {
        #if DEBUG || BLAAA_LOCAL_ACCEPTANCE_PAIRING
        seed = nil
        #endif
        usesLocalPIN = false
    }

    public static let current: Self = {
        #if BLAAA_LOCAL_ACCEPTANCE_PAIRING
        let url = Bundle.main.url(forResource: "BlaaaLocalPairing", withExtension: "seed")
        return Self(acceptanceSeed: url.flatMap { try? Data(contentsOf: $0) })
        #else
        return Self()
        #endif
    }()

    public let usesLocalPIN: Bool

    public var available: Bool {
        #if DEBUG || BLAAA_LOCAL_ACCEPTANCE_PAIRING
        return !usesLocalPIN || seed != nil
        #else
        return true
        #endif
    }

    public func generate() throws -> PairingCode {
        #if DEBUG || BLAAA_LOCAL_ACCEPTANCE_PAIRING
        if usesLocalPIN {
            let digits = String(format: "%04d", Int.random(in: 0..<10_000))
            guard let pairing = parse(digits) else { throw CocoaError(.fileReadCorruptFile) }
            return pairing
        }
        #endif
        return try PairingCode.generate()
    }

    public func parse(_ input: String) -> PairingCode? {
        #if DEBUG || BLAAA_LOCAL_ACCEPTANCE_PAIRING
        if usesLocalPIN {
            guard let seed, input.utf8.count == 4, input.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            let message = Data("Blaaa local acceptance TLS PSK v1\u{0}".utf8) + Data(input.utf8)
            let key = Data(HMAC<SHA256>.authenticationCode(for: message, using: seed))
            return PairingCode(key: key, shortDisplay: input)
        }
        #endif
        return PairingCode(input)
    }
}

private extension DispatchData {
    init(_ bytes: String.UTF8View) {
        self = Array(bytes).withUnsafeBytes { DispatchData(bytes: $0) }
    }
}

func randomCredential(byteCount: Int) throws -> Data {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
        throw CocoaError(.featureUnsupported)
    }
    return Data(bytes)
}
