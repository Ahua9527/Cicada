import Foundation
import XCTest
@testable import CicadaCore

final class IdentityStoreTests: XCTestCase {
    func testGeneratesPersistsAndSignsWithIdentity() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cicada-identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let path = tempDir.appendingPathComponent("identity.json").path
        let store = RelayIdentityStore(path: path)
        let first = try store.loadOrCreate(identityId: "agent-1")
        let second = try store.loadOrCreate(identityId: "agent-1")

        XCTAssertEqual(first.identityId, "agent-1")
        XCTAssertEqual(first.signingPublicKeyBase64, second.signingPublicKeyBase64)

        let transcript = Data("cicada-test-transcript".utf8)
        let signature = try first.signBase64(transcript)
        XCTAssertTrue(RelayIdentity.verifySignature(
            publicKeyBase64: first.signingPublicKeyBase64,
            message: transcript,
            signatureBase64: signature
        ))
        XCTAssertEqual(first.publicKeyFingerprint.count, 64)
        XCTAssertEqual(first.publicKeyFingerprint, second.publicKeyFingerprint)
        XCTAssertEqual(
            first.shortPublicKeyFingerprint,
            "\(first.publicKeyFingerprint.prefix(4))…\(first.publicKeyFingerprint.suffix(4))"
        )
    }

    func testCicadaHexMatchesReferenceFormat() {
        let sample = Data([0x00, 0x09, 0x0A, 0x1F, 0x80, 0xAB, 0xCD, 0xEF, 0xFF])
        let expected = sample.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(CicadaHex.encode(sample), expected)
        XCTAssertEqual(CicadaHex.encode(Data()), "")
    }
}
