import Testing
import Foundation
@testable import GuessWhoSync

/// The contact list cache's files: where they go, that they stay out of
/// backups, that anything damaged is deleted, and the seed thumbnails' bound.
@Suite("Contact list cache files")
struct ContactListCacheTests {
    /// A fresh directory per test, removed afterwards.
    final class TemporaryDirectory {
        let url: URL
        init() {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("ContactListCacheTests-\(UUID().uuidString)", isDirectory: true)
        }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    static func snapshot(_ names: [String] = ["Ann", "Bob"]) -> ContactListSnapshot {
        ContactListSnapshot(
            createdAt: Date(timeIntervalSince1970: 1_795_000_000),
            historyToken: Data([9, 9, 9]),
            accountsFingerprint: Data(repeating: 1, count: 32),
            iCloudFingerprint: Data(repeating: 0, count: 32),
            rows: names.enumerated().map { index, name in
                ContactListSnapshot.Row(contact: Contact(localID: "L\(index)", givenName: name))
            }
        )
    }

    static func isExcludedFromBackup(_ url: URL) throws -> Bool {
        try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    @Test("A saved snapshot loads back, excluded from backup with its directory")
    func saveAndLoad() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        #expect(cache.loadSnapshot() == .missing)
        try cache.saveSnapshot(Self.snapshot())
        #expect(cache.loadSnapshot() == .loaded(Self.snapshot()))
        #expect(try Self.isExcludedFromBackup(cache.snapshotURL))
        #expect(try Self.isExcludedFromBackup(temp.url))

        // An atomic save replaces the file; the exclusion must survive it.
        try cache.saveSnapshot(Self.snapshot(["Cy"]))
        #expect(cache.loadSnapshot() == .loaded(Self.snapshot(["Cy"])))
        #expect(try Self.isExcludedFromBackup(cache.snapshotURL))
    }

    @Test("A damaged snapshot is rejected and deleted")
    func corruptSnapshotIsWiped() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        try cache.saveSnapshot(Self.snapshot())
        var data = try Data(contentsOf: cache.snapshotURL)
        data[data.count - 1] ^= 0xFF
        try data.write(to: cache.snapshotURL)

        #expect(cache.loadSnapshot() == .rejected("hash"))
        #expect(!FileManager.default.fileExists(atPath: cache.snapshotURL.path))
        #expect(cache.loadSnapshot() == .missing)
    }

    @Test("A snapshot from another schema version is rejected and deleted")
    func otherVersionIsWiped() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        try cache.saveSnapshot(Self.snapshot())
        var data = try Data(contentsOf: cache.snapshotURL)
        data[8] = 2
        try data.write(to: cache.snapshotURL)
        #expect(cache.loadSnapshot() == .rejected("schemaVersion"))
        #expect(!FileManager.default.fileExists(atPath: cache.snapshotURL.path))
    }

    @Test("Wipe removes the snapshot and every seed thumbnail")
    func wipeRemovesEverything() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        try cache.saveSnapshot(Self.snapshot())
        try cache.storeThumbnailSeed(Data([1, 2, 3]), forKey: "a")
        try cache.storeThumbnailSeed(Data([4, 5, 6]), forKey: "b")
        cache.wipe(reason: "test")
        #expect(cache.loadSnapshot() == .missing)
        #expect(cache.thumbnailSeed(forKey: "a") == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.thumbnailsDirectory.path))
    }

    @Test("A seed thumbnail round-trips under a hashed name, excluded from backup")
    func thumbnailRoundTrip() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        #expect(cache.thumbnailSeed(forKey: "0f8e2d4c-1a3b-4c5d-8e9f-0123456789ab") == nil)
        try cache.storeThumbnailSeed(Data([7, 8, 9]), forKey: "0f8e2d4c-1a3b-4c5d-8e9f-0123456789ab")
        #expect(cache.thumbnailSeed(forKey: "0f8e2d4c-1a3b-4c5d-8e9f-0123456789ab") == Data([7, 8, 9]))

        let url = cache.thumbnailURL(forKey: "0f8e2d4c-1a3b-4c5d-8e9f-0123456789ab")
        #expect(!url.lastPathComponent.contains("0f8e2d4c"))
        #expect(try Self.isExcludedFromBackup(url))
        #expect(try Self.isExcludedFromBackup(cache.thumbnailsDirectory))

        cache.removeThumbnailSeed(forKey: "0f8e2d4c-1a3b-4c5d-8e9f-0123456789ab")
        #expect(cache.thumbnailSeed(forKey: "0f8e2d4c-1a3b-4c5d-8e9f-0123456789ab") == nil)
    }

    @Test("A damaged seed thumbnail is deleted on read")
    func corruptThumbnailIsDeleted() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        try cache.storeThumbnailSeed(Data([7, 8, 9]), forKey: "k")
        let url = cache.thumbnailURL(forKey: "k")
        var data = try Data(contentsOf: url)
        data[data.count - 1] ^= 0xFF
        try data.write(to: url)
        #expect(cache.thumbnailSeed(forKey: "k") == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Storing identical bytes only refreshes the entry's date")
    func identicalSeedIsTouchedNotRewritten() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        try cache.storeThumbnailSeed(Data([1, 2, 3]), forKey: "k")
        let url = cache.thumbnailURL(forKey: "k")
        let old = Date(timeIntervalSinceNow: -3_600)
        var values = URLResourceValues()
        values.contentModificationDate = old
        var target = url
        try target.setResourceValues(values)
        let inode = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int

        try cache.storeThumbnailSeed(Data([1, 2, 3]), forKey: "k")
        let after = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect((after ?? old) > old.addingTimeInterval(60))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int == inode)

        try cache.storeThumbnailSeed(Data([4, 5]), forKey: "k")
        #expect(cache.thumbnailSeed(forKey: "k") == Data([4, 5]))
    }

    @Test("Trimming keeps the most recently verified seeds within both limits")
    func trimKeepsNewest() throws {
        let temp = TemporaryDirectory()
        let cache = ContactListCache(directory: temp.url, iCloudFingerprint: Data(count: 32))
        for index in 0..<6 {
            try cache.storeThumbnailSeed(Data(repeating: UInt8(index), count: 100), forKey: "k\(index)")
            var values = URLResourceValues()
            values.contentModificationDate = Date(timeIntervalSince1970: 1_000 + Double(index))
            var url = cache.thumbnailURL(forKey: "k\(index)")
            try url.setResourceValues(values)
        }
        cache.trimThumbnails(maxCount: 4, maxBytes: .max)
        #expect((0..<6).map { cache.thumbnailSeed(forKey: "k\($0)") != nil } == [false, false, true, true, true, true])

        // Each entry is 140 bytes (40-byte header + 100): room for two.
        cache.trimThumbnails(maxCount: .max, maxBytes: 300)
        #expect((0..<6).map { cache.thumbnailSeed(forKey: "k\($0)") != nil } == [false, false, false, false, true, true])
    }

    @Test("The accounts fingerprint ignores order and changes with the set")
    func accountsFingerprint() {
        let a = ContactSource(id: "A", name: "iCloud")
        let b = ContactSource(id: "B", name: "Gmail")
        #expect(ContactListCache.accountsFingerprint([a, b]) == ContactListCache.accountsFingerprint([b, a]))
        #expect(ContactListCache.accountsFingerprint([a]) != ContactListCache.accountsFingerprint([a, b]))
        #expect(ContactListCache.accountsFingerprint([]).count == 32)
    }
}
