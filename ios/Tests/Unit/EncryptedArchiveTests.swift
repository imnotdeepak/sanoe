import AppleArchive
import Foundation
import Testing

@testable import Sanoe

/// P0.4 spike evidence for the Apple Encrypted Archive envelope (ADR 0005).
struct EncryptedArchiveTests {
    private let password = "correct horse battery staple"

    @Test func roundTripReturnsTheSamePayload() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = syntheticPayload(byteCount: 1 << 20)

        try EncryptedArchive.write(payload, to: url, password: password)
        let restored = try EncryptedArchive.read(from: url, password: password)

        #expect(restored == payload)
        let onDisk = try Data(contentsOf: url)
        #expect(onDisk.range(of: payload.prefix(64)) == nil, "Plaintext must not appear in the archive")
    }

    @Test func wrongPasswordIsRejected() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try EncryptedArchive.write(syntheticPayload(byteCount: 4096), to: url, password: password)

        #expect(throws: EncryptedArchive.Failure.cannotDecrypt) {
            try EncryptedArchive.read(from: url, password: "wrong horse battery staple")
        }
    }

    @Test func aFlippedByteIsDetected() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try EncryptedArchive.write(syntheticPayload(byteCount: 256 * 1024), to: url, password: password)

        var bytes = try Data(contentsOf: url)
        bytes[bytes.count / 2] ^= 0x01
        try bytes.write(to: url)

        #expect(throws: EncryptedArchive.Failure.cannotDecrypt) {
            try EncryptedArchive.read(from: url, password: password)
        }
    }

    @Test func aTruncatedArchiveIsDetected() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try EncryptedArchive.write(syntheticPayload(byteCount: 256 * 1024), to: url, password: password)

        let bytes = try Data(contentsOf: url)
        try bytes.prefix(bytes.count - 100).write(to: url)

        #expect(throws: EncryptedArchive.Failure.cannotDecrypt) {
            try EncryptedArchive.read(from: url, password: password)
        }
    }

    @Test func aFileThatIsNotAnArchiveIsRejected() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try syntheticPayload(byteCount: 4096).write(to: url)

        #expect(throws: EncryptedArchive.Failure.notAnArchive) {
            try EncryptedArchive.read(from: url, password: password)
        }
    }

    /// AEA enforces an undocumented password size range. Record it so the passphrase rules stay inside it.
    @Test func passwordLengthLimitsAreRecorded() throws {
        let accepted = (1...1024).filter { length in
            let context = ArchiveEncryptionContext(profile: EncryptedArchive.profile, compressionAlgorithm: .lzfse)
            return (try? context.setPassword(String(repeating: "a", count: length))) != nil
        }
        let minimum = try #require(accepted.first)
        let maximum = try #require(accepted.last)
        Attachment.record(
            Data("accepted password bytes: \(minimum)...\(maximum)".utf8), named: "aea-password-range.txt")

        #expect(accepted == Array(minimum...maximum), "The accepted lengths should form one range")
        #expect(minimum <= 28, "The 28-byte test passphrase must stay usable")
        #expect(maximum >= 128, "Long passphrases must be usable")
    }

    @Test func timingIsRecorded() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = syntheticPayload(byteCount: 8 << 20)
        let clock = ContinuousClock()

        let writeTime = try clock.measure { try EncryptedArchive.write(payload, to: url, password: password) }
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        let readTime = try clock.measure { _ = try EncryptedArchive.read(from: url, password: password) }
        let report = "8 MiB payload: write \(writeTime), read \(readTime), archive \(size) bytes"
        Attachment.record(Data(report.utf8), named: "aea-timing.txt")
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "sanoe-archive-\(UUID().uuidString).aea")
    }

    /// Deterministic, poorly compressible bytes (no real user data).
    private func syntheticPayload(byteCount: Int) -> Data {
        var state: UInt64 = 0x5A4E_4F45
        return Data(
            (0..<byteCount).map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return UInt8(truncatingIfNeeded: state >> 56)
            })
    }
}
