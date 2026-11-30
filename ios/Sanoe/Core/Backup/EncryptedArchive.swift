import AppleArchive
import Foundation
import System

/// P0.4 spike: password-encrypted backup archive using Apple Encrypted Archive (AEA) with its scrypt
/// password profile, so Sanoe relies on reviewed platform crypto instead of a custom scheme (§14).
/// See `docs/adr/0005-backup-and-restore.md`. The archive's inner layout (manifest and records) is not
/// built yet; this file only proves the encryption envelope.
nonisolated enum EncryptedArchive {
    enum Failure: Error, Equatable {
        /// The password was rejected before any encryption (outside AEA's internal size range).
        case passwordRejected
        case cannotOpenFile
        /// The file has no readable AEA prologue.
        case notAnArchive
        /// Wrong password, tampering, corruption or truncation. AEA does not tell these apart.
        case cannotDecrypt
        case cannotWrite
    }

    // Computed: `Profile` is not `Sendable`, so a stored static would not be concurrency-safe.
    static var profile: ArchiveEncryptionContext.Profile { .hkdf_sha256_aesctr_hmac__scrypt__none }

    /// Encrypts `payload` into a new file at `url`. On failure, no partial file is left behind.
    static func write(_ payload: Data, to url: URL, password: String) throws(Failure) {
        let context = ArchiveEncryptionContext(profile: profile, compressionAlgorithm: .lzfse)
        do { try context.setPassword(password) } catch { throw .passwordRejected }

        guard
            let file = ArchiveByteStream.fileStream(
                path: FilePath(url.path),
                mode: .writeOnly,
                options: [.create, .truncate],
                permissions: [.ownerReadWrite]
            )
        else { throw .cannotOpenFile }

        var succeeded = false
        defer {
            try? file.close()
            if !succeeded { try? FileManager.default.removeItem(at: url) }
        }

        guard let stream = ArchiveByteStream.encryptionStream(writingTo: file, encryptionContext: context) else {
            throw .cannotWrite
        }
        do {
            try payload.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = try stream.write(from: UnsafeRawBufferPointer(rebasing: buffer[offset...]))
                    guard written > 0 else { throw Failure.cannotWrite }
                    offset += written
                }
            }
        } catch {
            try? stream.close()
            throw .cannotWrite
        }
        // Closing the encryption stream writes the final segment and authentication data.
        do { try stream.close() } catch { throw .cannotWrite }
        succeeded = true
    }

    /// Decrypts the archive at `url` and returns its payload.
    static func read(from url: URL, password: String) throws(Failure) -> Data {
        guard
            let file = ArchiveByteStream.fileStream(
                path: FilePath(url.path),
                mode: .readOnly,
                options: [],
                permissions: [.ownerRead]
            )
        else { throw .cannotOpenFile }
        defer { try? file.close() }

        guard let context = ArchiveEncryptionContext(from: file) else { throw .notAnArchive }
        do { try context.setPassword(password) } catch { throw .passwordRejected }
        guard let stream = ArchiveByteStream.decryptionStream(readingFrom: file, encryptionContext: context) else {
            throw .cannotDecrypt
        }

        var payload = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        do {
            while true {
                let count = try chunk.withUnsafeMutableBytes { try stream.read(into: $0) }
                guard count > 0 else { break }
                payload.append(contentsOf: chunk[0..<count])
            }
            try stream.close()
        } catch {
            try? stream.close()
            throw .cannotDecrypt
        }
        return payload
    }
}
