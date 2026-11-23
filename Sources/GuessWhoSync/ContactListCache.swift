import CryptoKit
import Foundation
import Logging

/// The device-local files behind the contact list startup cache: one snapshot
/// of the People list's rows (`ContactListSnapshot`) and small "seed"
/// thumbnails of the photos those rows showed. See
/// docs/research/contacts-startup-cache.md.
///
/// The app hands the repository one of these pointing at a directory in its
/// own container's Application Support — never the App Group (other processes
/// could read it) and never the sidecar root (it would sync). Every directory
/// and file is excluded from backup, and on iOS written with
/// `NSFileProtectionComplete`: the only reader is a foreground launch, which
/// happens unlocked, so a read or write while locked simply fails and the
/// launch takes the uncached path. Mac Catalyst does not enforce protection
/// classes; there the files rely on the app's sandbox container.
///
/// Every operation takes one lock, so a wipe can't interleave with a write
/// and leave a file it meant to remove. All of it is file I/O: call it off
/// the main thread.
public final class ContactListCache: @unchecked Sendable {
    let directory: URL
    /// Fingerprint of the iCloud account at the time this process started,
    /// compared with the one a snapshot was written under.
    let iCloudFingerprint: Data

    private let lock = NSLock()
    private var thumbnailWritesSinceTrim = 0

    static let log = Logger(label: "sync.contact-list-cache")

    /// Seed thumbnails kept at most; the least recently verified go first.
    static let maximumThumbnailCount = 2_000
    static let maximumThumbnailBytes = 16 * 1024 * 1024
    /// Writes between two trims of the thumbnail directory.
    static let thumbnailWritesPerTrim = 50

    /// - Parameters:
    ///   - directory: a directory in the app's own container, used for
    ///     nothing else. Created (protected, excluded from backup) on the
    ///     first write.
    ///   - iCloudFingerprint: defaults to the current iCloud identity; tests
    ///     pass their own.
    public init(directory: URL, iCloudFingerprint: Data = ContactListCache.currentICloudFingerprint()) {
        self.directory = directory
        self.iCloudFingerprint = iCloudFingerprint
    }

    var snapshotURL: URL { directory.appendingPathComponent("contact-list.snapshot") }
    var thumbnailsDirectory: URL { directory.appendingPathComponent("thumbnails", isDirectory: true) }

    /// SHA-256 of the archived `ubiquityIdentityToken`, or 32 zero bytes when
    /// no iCloud account is signed in. Changes when the user signs out or
    /// switches Apple ID. The token is opaque; only its hash is kept.
    public static func currentICloudFingerprint() -> Data {
        guard let token = FileManager.default.ubiquityIdentityToken,
              let archived = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
        else { return Data(repeating: 0, count: 32) }
        return Data(SHA256.hash(data: archived))
    }

    /// SHA-256 of the sorted Contacts container identifiers. Changes when a
    /// Contacts account is added or removed.
    static func accountsFingerprint(_ sources: [ContactSource]) -> Data {
        let joined = sources.map(\.id).sorted().joined(separator: "\n")
        return Data(SHA256.hash(data: Data(joined.utf8)))
    }

    // MARK: - Snapshot

    enum SnapshotLoad: Equatable {
        case missing
        case loaded(ContactListSnapshot)
        /// The file failed a check (the reason says which) and was deleted.
        case rejected(String)
        /// The file couldn't be read (a locked device, an I/O error). It is
        /// kept: nothing says it is damaged.
        case unreadable
    }

    func loadSnapshot() -> SnapshotLoad {
        lock.lock()
        defer { lock.unlock() }
        let data: Data
        do {
            data = try Data(contentsOf: snapshotURL)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            Self.log.notice("contact list snapshot unreadable", metadata: Self.codes(error))
            return .unreadable
        }
        do {
            return .loaded(try ContactListSnapshotCodec.decode(data))
        } catch {
            let reason = Self.reason(for: error)
            removeItem(snapshotURL)
            Self.log.notice("contact list snapshot rejected", metadata: [
                "reason": .string(reason), "bytes": .stringConvertible(data.count),
            ])
            return .rejected(reason)
        }
    }

    func saveSnapshot(_ snapshot: ContactListSnapshot) throws {
        lock.lock()
        defer { lock.unlock() }
        try writeProtected(ContactListSnapshotCodec.encode(snapshot), to: snapshotURL)
    }

    /// Delete the snapshot and every seed thumbnail.
    func wipe(reason: String) {
        lock.lock()
        defer { lock.unlock() }
        let hadSnapshot = FileManager.default.fileExists(atPath: snapshotURL.path)
        removeItem(snapshotURL)
        removeItem(thumbnailsDirectory)
        thumbnailWritesSinceTrim = 0
        Self.log.notice("contact list cache wiped", metadata: [
            "reason": .string(reason), "hadSnapshot": .stringConvertible(hadSnapshot),
        ])
    }

    // MARK: - Seed thumbnails

    /// Seed thumbnail entries: magic "GWTHUMB1", the payload's SHA-256, then
    /// the image bytes. The version lives in the magic; anything else is
    /// deleted on read.
    static let thumbnailMagic = Array("GWTHUMB1".utf8)
    static let thumbnailHeaderSize = 8 + 32

    /// The file a key's seed lives in: the key's SHA-256, so the directory
    /// listing holds no identifiers.
    func thumbnailURL(forKey key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return thumbnailsDirectory.appendingPathComponent(name)
    }

    /// The seed image bytes stored for `key`, or nil. A damaged entry is
    /// deleted.
    func thumbnailSeed(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        let url = thumbnailURL(forKey: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let payload = Self.thumbnailPayload(data) else {
            removeItem(url)
            Self.log.notice("seed thumbnail rejected", metadata: ["bytes": .stringConvertible(data.count)])
            return nil
        }
        return payload
    }

    /// Store `imageData` as `key`'s seed. When the stored bytes are already
    /// identical, only the date moves (it orders eviction); nothing is
    /// rewritten.
    func storeThumbnailSeed(_ imageData: Data, forKey key: String) throws {
        let trims: Bool
        do {
            lock.lock()
            defer { lock.unlock() }
            let url = thumbnailURL(forKey: key)
            let digest = Data(SHA256.hash(data: imageData))
            if let existing = try? Self.readHeader(of: url), existing == digest {
                var values = URLResourceValues()
                values.contentModificationDate = Date()
                var touched = url
                try touched.setResourceValues(values)
                return
            }
            var entry = Data(Self.thumbnailMagic)
            entry.append(digest)
            entry.append(imageData)
            try writeProtected(entry, to: url)
            thumbnailWritesSinceTrim += 1
            trims = thumbnailWritesSinceTrim >= Self.thumbnailWritesPerTrim
            if trims { thumbnailWritesSinceTrim = 0 }
        }
        if trims { trimThumbnails() }
    }

    func removeThumbnailSeed(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        removeItem(thumbnailURL(forKey: key))
    }

    /// Delete every seed thumbnail, keeping the snapshot. For a launch whose
    /// seeds can no longer be proved current: only a replayed change-history
    /// delta says which contacts' photos changed since they were saved.
    func wipeThumbnails(reason: String) {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: thumbnailsDirectory.path) else { return }
        removeItem(thumbnailsDirectory)
        thumbnailWritesSinceTrim = 0
        Self.log.notice("seed thumbnails wiped", metadata: ["reason": .string(reason)])
    }

    /// Delete the seeds of every key not in `keys` (contacts that are gone,
    /// or whose identity moved). The listing runs outside the lock, as in
    /// `trimThumbnails`.
    func pruneThumbnails(keepingKeys keys: Set<String>) {
        let kept = Set(keys.map { thumbnailURL(forKey: $0).lastPathComponent })
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: thumbnailsDirectory, includingPropertiesForKeys: nil) else { return }
        var removed = 0
        for file in files where !kept.contains(file.lastPathComponent) {
            lock.lock()
            removeItem(file)
            lock.unlock()
            removed += 1
        }
        if removed > 0 {
            Self.log.info("seed thumbnails pruned", metadata: ["removed": .stringConvertible(removed)])
        }
    }

    /// Keep at most `maxCount` seeds and `maxBytes` of them, newest first.
    /// The directory listing runs outside the lock — it is the slow part, and
    /// a seed read must not wait for it — and only the deletions take it. A
    /// seed rewritten between the two is at worst deleted and written again
    /// on its next live load.
    func trimThumbnails(maxCount: Int = maximumThumbnailCount, maxBytes: Int = maximumThumbnailBytes) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: thumbnailsDirectory, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { url -> (url: URL, date: Date, size: Int)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
        var count = 0
        var bytes = 0
        var removed = 0
        for entry in entries {
            count += 1
            bytes += entry.size
            if count > maxCount || bytes > maxBytes {
                lock.lock()
                removeItem(entry.url)
                lock.unlock()
                removed += 1
            }
        }
        if removed > 0 {
            Self.log.info("seed thumbnails trimmed", metadata: [
                "removed": .stringConvertible(removed), "kept": .stringConvertible(entries.count - removed),
            ])
        }
    }

    static func thumbnailPayload(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > thumbnailHeaderSize,
              Array(bytes[0..<thumbnailMagic.count]) == thumbnailMagic else { return nil }
        let payload = bytes[thumbnailHeaderSize...]
        guard Array(SHA256.hash(data: payload)) == Array(bytes[thumbnailMagic.count..<thumbnailHeaderSize])
        else { return nil }
        return Data(payload)
    }

    private static func readHeader(of url: URL) throws -> Data? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: thumbnailHeaderSize),
              header.count == thumbnailHeaderSize,
              Array(header.prefix(thumbnailMagic.count)) == thumbnailMagic else { return nil }
        return header.suffix(32)
    }

    // MARK: - Files

    /// Atomic write with the strongest protection, the file and its
    /// directories excluded from backup. An atomic write replaces the file,
    /// so the exclusion is set again on every write.
    private func writeProtected(_ data: Data, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try createProtectedDirectory(directory)
        if parent != directory { try createProtectedDirectory(parent) }
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS) && !targetEnvironment(macCatalyst)
        options.insert(.completeFileProtection)
        #endif
        try data.write(to: url, options: options)
        try Self.excludeFromBackup(url)
    }

    private func createProtectedDirectory(_ url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS) && !targetEnvironment(macCatalyst)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
        }
        try Self.excludeFromBackup(url)
    }

    private static func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    private func removeItem(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            Self.log.error("contact list cache file removal failed", metadata: Self.codes(error))
        }
    }

    /// An error's domain and code only: Foundation's file-error descriptions
    /// name the path, and nothing about this cache's files belongs in a log.
    static func codes(_ error: Error) -> Logger.Metadata {
        error.logCodes().mapValues { .string($0) }
    }

    private static func reason(for error: Error) -> String {
        switch error as? ContactListSnapshotError {
        case .badMagic: return "badMagic"
        case .unsupportedVersion: return "schemaVersion"
        case .lengthMismatch: return "length"
        case .hashMismatch: return "hash"
        case .malformed: return "malformed"
        case nil: return "decode"
        }
    }
}
