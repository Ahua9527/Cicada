import CryptoKit
import Foundation

public enum RelayIdentityError: Error, CustomStringConvertible {
    case invalidBase64(String)
    case invalidStoredIdentity

    public var description: String {
        switch self {
        case let .invalidBase64(field):
            return "invalid base64: \(field)"
        case .invalidStoredIdentity:
            return "invalid stored relay identity"
        }
    }
}

public struct RelayIdentity {
    public let identityId: String
    private let signingPrivateKey: Curve25519.Signing.PrivateKey
    public let signingPublicKeyBase64: String
    /// SHA-256 hex fingerprint of the raw Ed25519 public key (64 lowercase hex chars).
    public let publicKeyFingerprint: String
    /// Human-readable short fingerprint preview (e.g. `82c1…19de`).
    public let shortPublicKeyFingerprint: String

    public static func generate(identityId: String) -> RelayIdentity {
        RelayIdentity(
            identityId: identityId,
            signingPrivateKey: Curve25519.Signing.PrivateKey()
        )
    }

    public static func verifySignature(
        publicKeyBase64: String,
        message: Data,
        signatureBase64: String
    ) -> Bool {
        guard let keyData = Data(base64Encoded: publicKeyBase64),
              let signature = Data(base64Encoded: signatureBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return false
        }
        return publicKey.isValidSignature(signature, for: message)
    }

    public func signBase64(_ message: Data) throws -> String {
        try signingPrivateKey.signature(for: message).base64EncodedString()
    }

    fileprivate var stored: StoredRelayIdentity {
        StoredRelayIdentity(
            version: 1,
            identityId: identityId,
            signingPrivateKey: signingPrivateKey.rawRepresentation.base64EncodedString()
        )
    }

    fileprivate init(stored: StoredRelayIdentity) throws {
        guard let signingData = Data(base64Encoded: stored.signingPrivateKey) else {
            throw RelayIdentityError.invalidStoredIdentity
        }
        self.init(
            identityId: stored.identityId,
            signingPrivateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: signingData)
        )
    }

    private init(
        identityId: String,
        signingPrivateKey: Curve25519.Signing.PrivateKey
    ) {
        self.identityId = identityId
        self.signingPrivateKey = signingPrivateKey
        let rawPublicKey = signingPrivateKey.publicKey.rawRepresentation
        self.signingPublicKeyBase64 = rawPublicKey.base64EncodedString()
        let digest = SHA256.hash(data: rawPublicKey)
        let fullFingerprint = CicadaHex.encode(digest)
        self.publicKeyFingerprint = fullFingerprint
        self.shortPublicKeyFingerprint = "\(fullFingerprint.prefix(4))…\(fullFingerprint.suffix(4))"
    }
}

private struct StoredRelayIdentity: Codable {
    let version: Int
    let identityId: String
    let signingPrivateKey: String
}

public final class RelayIdentityStore {
    private let path: String
    private let fm: FileManager
    private let lock = NSLock()
    private let decoder = JSONDecoder()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    public init(path: String, fileManager: FileManager = .default) {
        self.path = path
        self.fm = fileManager
    }

    public convenience init(agentPath: String = RuntimePaths.agentIdentityPath) {
        self.init(path: agentPath)
    }

    public func loadOrCreate(identityId: String) throws -> RelayIdentity {
        if fm.fileExists(atPath: path) {
            return try load()
        }
        let identity = RelayIdentity.generate(identityId: identityId)
        try save(identity)
        return identity
    }

    public func load() throws -> RelayIdentity {
        try lock.withLock {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let stored = try decoder.decode(StoredRelayIdentity.self, from: data)
            return try RelayIdentity(stored: stored)
        }
    }

    public func save(_ identity: RelayIdentity) throws {
        try lock.withLock {
            let data = try encoder.encode(identity.stored)
            try AtomicFileWriter.writePrivate(data, to: path, fileManager: fm)
        }
    }
}
