import Foundation
import Logging

public final class FileSystemSidecarStore: SidecarStoreProtocol {
    private let root: URL

    // Whether root access is serialized through NSFileCoordinator. This is a
    // policy the CALLER supplies from the root's known provenance, NOT a value
    // probed off the filesystem: an iCloud-backed root must serialize against
    // cloudd, a local/App-Support fallback root has no second writer and skips
    // coordination, and any caller that doesn't know defaults to coordinating
    // (the safe choice — over-coordinating only costs a lock, under-
    // coordinating races cloudd). The internal initializer below can still
    // force this flag (or fall back to a filesystem probe) for tests that need
    // to drive coordination without a real ubiquity container.
    private let coordinatesUbiquitousAccess: Bool
    private let fileCoordinator: SidecarFileCoordinating

    // Read-only test observation of the stored coordination policy. Internal
    // (never public), so it lets a `@testable` test assert the PUBLIC
    // initializer stored the caller-supplied provenance rather than a filesystem
    // probe result, without widening the package's public API.
    var coordinatesUbiquitousAccessForTesting: Bool { coordinatesUbiquitousAccess }

    // Test-only seam invoked on the corpus worker thread immediately after each
    // unit of progress is reported inside a consolidated corpus claim (claim
    // granted, listing captured, each file read). Lets deterministic tests gate
    // per-unit timing and count emissions. nil in production; the corpus read
    // pays only a nil-check per unit.
    var corpusProgressHookForTesting: (() -> Void)?

    // Per-key locks for write/delete/reconcile: distinct keys run
    // independently, same-key operations serialize. This gives direct users of
    // the store (not going through GuessWhoSync) correctness on writes/deletes.
    // GuessWhoSync layers its own per-key lock on top for read-modify-write
    // atomicity; both layers locking per-key is redundant but correct.
    private let fileLocks = PerKeyLockTable<SidecarKey>()

    // Closure consulted when a sidecar operation exceeds `perAttemptTimeout`.
    // Default: 3 retries, exponential backoff from 250ms, then fail. See
    // `SidecarBusyHandler` for the contract.
    public let busyHandler: SidecarBusyHandler

    // Per-attempt budget for a single sidecar read/write/delete. If the
    // operation hasn't returned by this point, `busyHandler` is consulted.
    // Defaults to 1 second.
    public let perAttemptTimeout: TimeInterval

    // Seam over the iCloud-facing OS APIs (NSFileVersion + ubiquity download).
    // Production callers get ProductionUbiquityProvider by default; tests
    // pass an in-memory fake to exercise conflict + download logic that
    // cannot be triggered against a local filesystem.
    private let ubiquity: SidecarUbiquityProvider

    // Decrypts `.dat` files that older builds encrypted; new ones aren't encrypted
    // (see `plainBlobMarker`). Production uses a key from the
    // iCloud-synchronizable keychain (KeychainBlobCrypto); tests inject a
    // deterministic in-memory key (InMemoryBlobCrypto) WITHOUT touching the real
    // keychain.
    private let blobCrypto: SidecarBlobCrypto

    // Starts every `.dat` written without encryption. Older builds wrote only an
    // AES-GCM sealed box, which begins with a random nonce, so a file without
    // this marker is an encrypted one. The marker lives in the file so the synced
    // JSON and the blob pointer don't change.
    private static let plainBlobMarker = Data("GuessWhoPlainBlob1\n".utf8)

    // Background queues the coordinator runs on so the calling thread can
    // wait with a timeout. One serial queue PER KEY (same granularity as
    // `fileLocks`), so a single stuck operation — e.g. cloudd holding a
    // coordination claim on one syncing file, with no way to cancel it — only
    // stalls that key's operations; every other key proceeds. Same-key
    // operations still run FIFO, and per-attempt wait time accumulates from
    // when the operation is queued, so a same-key sibling behind a stuck
    // operation can see `.timedOut` — the intended blast radius: one record,
    // never the store. Thread growth is bounded by concurrently BLOCKED
    // callers (scans issue one operation at a time) PLUS abandoned stuck
    // operations (a caller that timed out and moved on leaves its op's body
    // holding that key's queue thread until the claim releases) — still
    // bounded by callers-so-far on distinct stuck keys, never by key count.
    private let coordinatorQueues = PerKeyQueueTable<SidecarKey>(
        label: { key in
            "GuessWhoSync.FileSystemSidecarStore.coordinator.\(key.kind.rawValue).\(key.id)"
        }
    )

    // A corpus claim covers the root directory, not one key, so it has its own
    // serial queue. NSFileCoordinator serializes this directory read against
    // item writes; this queue supplies the same bounded-wait behavior as the
    // per-key wrappers without wedging any key's queue if the root claim stalls.
    private let corpusCoordinatorQueue = DispatchQueue(
        label: "GuessWhoSync.FileSystemSidecarStore.coordinator.corpus"
    )

    // `coordinatesUbiquitousAccess` is the root's provenance, supplied by the
    // caller (production passes `true` for an iCloud root, `false` for a local
    // fallback). It defaults to `true` so a caller that omits it coordinates —
    // uncertainty defaults to the safe choice, never a filesystem probe.
    public init(
        root: URL,
        coordinatesUbiquitousAccess: Bool = true,
        busyHandler: @escaping SidecarBusyHandler = defaultSidecarBusyHandler,
        perAttemptTimeout: TimeInterval = 1.0
    ) {
        self.root = root
        self.busyHandler = busyHandler
        self.perAttemptTimeout = perAttemptTimeout
        self.ubiquity = ProductionUbiquityProvider()
        self.blobCrypto = Self.defaultProductionBlobCrypto()
        self.coordinatesUbiquitousAccess = coordinatesUbiquitousAccess
        self.fileCoordinator = ProductionSidecarFileCoordinator()
    }

    // SPI-gated constructor that lets tests inject a fake ubiquity provider.
    // Shares the SPI with the conflict-reconcile plumbing, so the public surface
    // for plain `import GuessWhoSync` consumers is unchanged.
    @_spi(ConflictReconcile)
    public init(
        root: URL,
        ubiquity: SidecarUbiquityProvider,
        blobCrypto: SidecarBlobCrypto? = nil,
        coordinatesUbiquitousAccess: Bool = true,
        busyHandler: @escaping SidecarBusyHandler = defaultSidecarBusyHandler,
        perAttemptTimeout: TimeInterval = 1.0
    ) {
        self.root = root
        self.busyHandler = busyHandler
        self.perAttemptTimeout = perAttemptTimeout
        self.ubiquity = ubiquity
        self.blobCrypto = blobCrypto ?? Self.defaultProductionBlobCrypto()
        self.coordinatesUbiquitousAccess = coordinatesUbiquitousAccess
        self.fileCoordinator = ProductionSidecarFileCoordinator()
    }

    // Internal test seam for the forced coordination flag and the file
    // coordinator. Passing an explicit `true`/`false` forces the policy;
    // passing `nil` falls back to the filesystem probe — this probe survives
    // ONLY here, as a test convenience, and is never the production policy
    // (the public initializers above take the flag from the caller's known
    // provenance). Production construction always uses the two initializers
    // above, so neither seam leaks into the package's public API.
    init(
        root: URL,
        ubiquity: SidecarUbiquityProvider,
        blobCrypto: SidecarBlobCrypto? = nil,
        coordinatesUbiquitousAccess: Bool?,
        fileCoordinator: SidecarFileCoordinating,
        busyHandler: @escaping SidecarBusyHandler = defaultSidecarBusyHandler,
        perAttemptTimeout: TimeInterval = 1.0
    ) {
        self.root = root
        self.busyHandler = busyHandler
        self.perAttemptTimeout = perAttemptTimeout
        self.ubiquity = ubiquity
        self.blobCrypto = blobCrypto ?? Self.defaultProductionBlobCrypto()
        self.coordinatesUbiquitousAccess = coordinatesUbiquitousAccess ?? Self.isUbiquitousRoot(root)
        self.fileCoordinator = fileCoordinator
    }

    // The production blob-crypto seam: a keychain-backed AES-GCM key where
    // Security is available, else a throwing placeholder (no Apple platform we
    // ship on lacks Security, but keep the type total for SwiftPM linux CI).
    private static func defaultProductionBlobCrypto() -> SidecarBlobCrypto {
        #if canImport(Security)
        return KeychainBlobCrypto()
        #else
        return UnavailableBlobCrypto()
        #endif
    }

    // Filesystem probe of the root's ubiquity flag. Used ONLY by the internal
    // test-seam initializer's `nil` fallback — never as production coordination
    // policy, which comes from caller-supplied provenance (see the field above).
    private static func isUbiquitousRoot(_ root: URL) -> Bool {
        (try? root.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    public func read(_ key: SidecarKey) throws -> SidecarEnvelope? {
        let url = fileURL(for: key)
        var outcome: ReadBytesOutcome = .missing
        try coordinatedRead(key: key, at: url) { safeURL in
            outcome = self.readBytes(at: safeURL)
        }
        return try decode(outcome, for: key, decoder: JSONDecoder())
    }

    public func write(_ envelope: SidecarEnvelope, at key: SidecarKey) throws {
        try fileLocks.withLock(forKey: key) {
            let url = fileURL(for: key)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try SidecarEnvelopeCodec.encode(envelope)

            var writeError: Error?
            try coordinatedWrite(key: key, at: url) { safeURL in
                do {
                    try data.write(to: safeURL, options: [.atomic])
                } catch {
                    writeError = error
                }
            }
            if let writeError { throw writeError }
        }
    }

    public func delete(_ key: SidecarKey) throws {
        try fileLocks.withLock(forKey: key) {
            // Cascade-delete this key's `.dat` payloads FIRST so deleting the
            // record self-cleans its blobs. (The global orphan sweep is the
            // backstop for the cross-device LWW race where the envelope still
            // exists; here envelope-delete cleans its own blobs.) Best-effort: a
            // failure to remove a stray `.dat` must not block the envelope
            // delete — the sweep reclaims it later.
            if let blobIds = try? blobIds(for: key) {
                for blobId in blobIds {
                    let blobURL = blobURL(for: key, blobId: blobId)
                    guard FileManager.default.fileExists(atPath: blobURL.path) else { continue }
                    try? coordinatedDelete(key: key, at: blobURL) { safeURL in
                        try? FileManager.default.removeItem(at: safeURL)
                    }
                }
            }

            let url = fileURL(for: key)
            guard FileManager.default.fileExists(atPath: url.path) else { return }

            var deleteError: Error?
            try coordinatedDelete(key: key, at: url) { safeURL in
                do {
                    try FileManager.default.removeItem(at: safeURL)
                } catch {
                    deleteError = error
                }
            }
            if let deleteError { throw deleteError }
        }
    }

    // Every KNOWN kind's directory, in `SidecarKind.allCases` order, and nothing
    // else: a directory this build has no kind for (another app version's) is
    // never listed, so it is never read, merged, or rewritten from here.
    public func allKeys() throws -> [SidecarKey] {
        var result: [SidecarKey] = []
        for kind in SidecarKind.allCases {
            result.append(contentsOf: try listKeys(
                in: root.appendingPathComponent(directoryName(for: kind)), kind: kind))
        }
        return result
    }

    // One root-directory claim captures all selected bytes as a consistent
    // snapshot. Decoding happens after the claim: the byte reads, not JSON CPU,
    // are what must be serialized against writers. A single decoder is created
    // here and used only by this synchronous serial loop, so it is never shared
    // concurrently (JSONDecoder is not thread-safe).
    func walkCorpus(
        kinds: Set<SidecarKind>,
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        try walkCorpus(reading: kinds, listing: kinds, visit)
    }

    // listedKinds may be wider than readKinds when a projection needs only the
    // identity of one kind. Listed-only entries receive success(nil), avoiding
    // unnecessary I/O and decode while keeping one enumeration/coordination.
    func walkCorpus(
        reading readKinds: Set<SidecarKind>,
        listing listedKinds: Set<SidecarKind>,
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        try walkCorpus(reading: readKinds, listing: listedKinds, shouldStop: { false }, visit)
    }

    func walkCorpus(
        reading readKinds: Set<SidecarKind>,
        listing listedKinds: Set<SidecarKind>,
        shouldStop: @escaping @Sendable () -> Bool,
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        var keys: [SidecarKey] = []
        var listingError: Error?
        var outcomes: [SidecarKey: ReadBytesOutcome] = [:]

        try coordinatedCorpusRead { safeRoot, reportProgress in
            do {
                if shouldStop() { throw CorpusWalkStopped() }
                keys = try self.listKeys(ofKinds: listedKinds, under: safeRoot, requestDownloads: false)
                // Authoritative listing captured — one unit of progress.
                reportProgress()
                outcomes.reserveCapacity(keys.count)
                for key in keys where readKinds.contains(key.kind) {
                    if shouldStop() { throw CorpusWalkStopped() }
                    outcomes[key] = self.readBytes(at: self.fileURL(for: key, root: safeRoot))
                    // Each file capture is its own unit; refresh the budget.
                    reportProgress()
                }
            } catch {
                listingError = error
            }
        }
        if let listingError { throw listingError }

        try visitCapturedCorpus(keys: keys, outcomes: outcomes, shouldStop: shouldStop, visit)
    }

    // Explicit-key form used by correctness tests (including a key that is
    // absent on disk). Production corpus projections use the kind-scoped form
    // above so enumeration and byte capture live under the same directory
    // claim.
    func walkCorpus(
        keys: [SidecarKey],
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        var outcomes: [SidecarKey: ReadBytesOutcome] = [:]
        try coordinatedCorpusRead { safeRoot, reportProgress in
            outcomes.reserveCapacity(keys.count)
            for key in keys {
                outcomes[key] = self.readBytes(at: self.fileURL(for: key, root: safeRoot))
                // Each file capture is its own unit; refresh the budget.
                reportProgress()
            }
        }
        try visitCapturedCorpus(keys: keys, outcomes: outcomes, visit)
    }

    private func visitCapturedCorpus(
        keys: [SidecarKey],
        outcomes: [SidecarKey: ReadBytesOutcome],
        shouldStop: () -> Bool = { false },
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        let decoder = JSONDecoder()
        for key in keys {
            if shouldStop() { throw CorpusWalkStopped() }
            let outcome = outcomes[key] ?? .missing
            let result = Result { try decode(outcome, for: key, decoder: decoder) }
            try visit(key, result)
        }
    }

    @_spi(ConflictReconcile)
    public func keysWithUnresolvedConflicts() throws -> [SidecarKey] {
        var result: [SidecarKey] = []
        for key in try allKeys() {
            let url = fileURL(for: key)
            if let conflicts = ubiquity.unresolvedConflictVersions(at: url),
               !conflicts.isEmpty {
                result.append(key)
            }
        }
        return result
    }

    public func downloadStatus(_ key: SidecarKey) -> SidecarDownloadStatus {
        let url = fileURL(for: key)
        let fm = FileManager.default

        // If the materialized file exists, ask the ubiquity provider whether
        // it is "current" (fully downloaded) or still downloading. For non-
        // ubiquity files the provider returns nil; treat that as downloaded.
        if fm.fileExists(atPath: url.path) {
            if let status = ubiquity.downloadingStatus(for: url) {
                switch status {
                case .current, .downloaded:
                    return .downloaded
                case .notDownloaded:
                    return .notStarted
                default:
                    return .downloading
                }
            }
            return .downloaded
        }

        // No materialized file. A `.icloud` placeholder sibling signals "exists
        // remotely, not yet downloaded." Inspect that placeholder for any
        // downloading-in-progress signal.
        let placeholder = placeholderURL(for: url)
        if fm.fileExists(atPath: placeholder.path) {
            if let status = ubiquity.downloadingStatus(for: placeholder),
               status != .notDownloaded {
                return .downloading
            }
            return .notStarted
        }

        return .notFound
    }

    public func requestDownload(_ key: SidecarKey) throws {
        let url = fileURL(for: key)
        try ubiquity.startDownloading(at: url)
    }

    /// Best-effort eager prefetch: ask iCloud to download every sidecar file
    /// that is present only as a not-yet-downloaded placeholder, across every
    /// known kind directory — envelopes (`.<id>.json.icloud`) and blob payloads
    /// (`.<id>.<blobId>.dat.icloud`). Lets a launch-time caller pull the whole
    /// corpus local in one pass instead of waiting for each record to be opened
    /// (a cold container otherwise materializes files one-by-one as the file
    /// watcher touches them, so guides/places can read empty until each lands).
    /// Only placeholders are requested; a materialized `.json`/`.dat` is already
    /// local. Never throws: an unreadable directory or a failed request is
    /// skipped, and the on-demand download paths in `read()`/`listKeys` remain
    /// the backstop. Uncoordinated by design — `startDownloadingUbiquitousItem`
    /// is a hint to cloudd, not a byte read, and the enumeration mirrors the
    /// uncoordinated directory walk in `listKeys(in:kind:)`.
    public func prefetchAllDownloads() {
        let fm = FileManager.default
        for kind in SidecarKind.allCases {
            let directory = root.appendingPathComponent(directoryName(for: kind))
            guard fm.fileExists(atPath: directory.path) else { continue }
            guard let entries = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { continue }
            for entry in entries {
                let fullName = entry.lastPathComponent
                // Recover the real filename from either placeholder shape; a
                // non-placeholder entry (a real `.json`/`.dat`) needs no fetch.
                let realName = realNameFromPlaceholder(fullName)
                    ?? realBlobNameFromPlaceholder(fullName)
                guard let realName else { continue }
                try? ubiquity.startDownloading(
                    at: directory.appendingPathComponent(realName)
                )
            }
        }
    }

    // MARK: - Blob payload I/O

    // Write `plainBlobMarker` + `data` to `<key.id>.<blobId>.dat` in the same
    // per-kind directory as the envelope, under the SAME iCloud root so it
    // syncs. Reuses the coordinated-write + busy-handler machinery (those
    // compose for any URL).
    public func writeBlob(_ data: Data, blobId: String, for key: SidecarKey) throws {
        let contents = Self.plainBlobMarker + data
        try fileLocks.withLock(forKey: key) {
            let url = blobURL(for: key, blobId: blobId)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var writeError: Error?
            try coordinatedWrite(key: key, at: url) { safeURL in
                do {
                    try contents.write(to: safeURL, options: [.atomic])
                } catch {
                    writeError = error
                }
            }
            if let writeError { throw writeError }
        }
    }

    // Read the blob for (key, blobId), decrypting an older encrypted file; one
    // this device can't open throws `SidecarBlobCryptoError.cannotDecrypt`. Returns
    // nil when the `.dat` is
    // not materialized on this device yet — either truly absent, or present only
    // as an iCloud `.<name>.dat.icloud` placeholder. In the placeholder case we
    // kick off a download (best-effort) and still return nil, so a
    // referenced-but-not-yet-downloaded blob reads as "pending," NOT an error.
    // (Mirrors `read()`'s `.json` placeholder handling but returns nil rather
    // than throwing, because a caller can do without one photo file.)
    public func readBlob(blobId: String, for key: SidecarKey) throws -> Data? {
        let url = blobURL(for: key, blobId: blobId)
        let fm = FileManager.default

        enum Outcome {
            case bytes(Data)
            case placeholderPresent
            case missing
            case failed(Error)
        }
        var outcome: Outcome = .missing
        try coordinatedRead(key: key, at: url) { safeURL in
            if fm.fileExists(atPath: safeURL.path) {
                do {
                    outcome = .bytes(try Data(contentsOf: safeURL))
                } catch {
                    outcome = .failed(error)
                }
            } else if fm.fileExists(atPath: self.placeholderURL(for: safeURL).path) {
                outcome = .placeholderPresent
            } else {
                outcome = .missing
            }
        }

        switch outcome {
        case .bytes(let contents):
            if contents.starts(with: Self.plainBlobMarker) {
                // A fresh `Data`, so callers can index the bytes from zero.
                return Data(contents.dropFirst(Self.plainBlobMarker.count))
            }
            do {
                return try blobCrypto.decrypt(contents)
            } catch {
                // An older `.dat`: its key is out of reach on this device, or it
                // was sealed under another device's key.
                Logger(label: "sync.blob-crypto").error("blob decrypt failed", metadata: error.logMetadata([
                    "kind": .string(String(describing: key.kind)),
                    "id": .string(key.id),
                    "blobId": .string(blobId),
                    "bytes": .stringConvertible(contents.count),
                ]))
                throw SidecarBlobCryptoError.cannotDecrypt
            }
        case .placeholderPresent:
            // Materialized bytes aren't here yet; ask iCloud to fetch them and
            // report "pending" (nil), not "gone" — the caller retries later.
            try? ubiquity.startDownloading(at: url)
            return nil
        case .missing:
            return nil
        case .failed(let error):
            throw error
        }
    }

    public func deleteBlob(blobId: String, for key: SidecarKey) throws {
        try fileLocks.withLock(forKey: key) {
            let url = blobURL(for: key, blobId: blobId)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            var deleteError: Error?
            try coordinatedDelete(key: key, at: url) { safeURL in
                do {
                    try FileManager.default.removeItem(at: safeURL)
                } catch {
                    deleteError = error
                }
            }
            if let deleteError { throw deleteError }
        }
    }

    // List the per-kind directory and return the blobId of every `.dat` (or
    // its `.icloud` placeholder) belonging to `key`. A `.dat` is named
    // `<key.id>.<blobId>.dat`; a not-yet-downloaded one is `.<that>.icloud`.
    // This is `.dat`-specific on purpose: `allKeys()`/`listKeys` stay
    // `.json`-only so envelope enumeration is unaffected.
    public func blobIds(for key: SidecarKey) throws -> [String] {
        let fm = FileManager.default
        let directory = root.appendingPathComponent(directoryName(for: key.kind))
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)

        let prefix = "\(key.id.lowercased())."
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries {
            let fullName = entry.lastPathComponent
            // Recover the real `<id>.<blobId>.dat` name from a placeholder, or
            // take the name as-is for a materialized `.dat`.
            let realName: String
            var isPlaceholder = false
            if fullName.hasSuffix(".dat") {
                realName = fullName
            } else if let recovered = realBlobNameFromPlaceholder(fullName) {
                realName = recovered
                isPlaceholder = true
            } else {
                continue
            }
            // Match this key's blobs only: `<id>.<blobId>.dat`.
            guard realName.hasPrefix(prefix), realName.hasSuffix(".dat") else { continue }
            let middle = realName.dropFirst(prefix.count).dropLast(".dat".count)
            let blobId = String(middle)
            guard !blobId.isEmpty else { continue }
            // Surface the blob now so the orphan sweep counts it; kick off
            // a download so a later read can succeed.
            if isPlaceholder { try? ubiquity.startDownloading(at: directory.appendingPathComponent(realName)) }
            guard seen.insert(blobId).inserted else { continue }
            result.append(blobId)
        }
        return result
    }

    // `blobIds(for:)` lists placeholders too and starts their downloads, so a
    // listed blob with no file at its real name is one still on its way.
    public func pendingBlobIds(for key: SidecarKey) throws -> [String] {
        try blobIds(for: key).filter {
            !FileManager.default.fileExists(atPath: blobURL(for: key, blobId: $0).path)
        }
    }

    public func blobPresence(blobId: String, for key: SidecarKey) throws -> SidecarBlobPresence {
        let fm = FileManager.default
        let url = blobURL(for: key, blobId: blobId)
        if fm.fileExists(atPath: url.path) { return .local }
        return fm.fileExists(atPath: placeholderURL(for: url).path) ? .placeholder : .missing
    }

    // A rename, so an older encrypted file keeps its bytes. An iCloud placeholder
    // is never renamed: its format is private to the system.
    public func moveBlob(blobId: String, from source: SidecarKey, to destination: SidecarKey) throws {
        guard source != destination else { return }
        // In a fixed order, so two opposite moves can't deadlock.
        let (first, second) = source.id < destination.id ? (source, destination) : (destination, source)
        try fileLocks.withLock(forKey: first) {
            try fileLocks.withLock(forKey: second) {
                let fm = FileManager.default
                let sourceURL = blobURL(for: source, blobId: blobId)
                let destinationURL = blobURL(for: destination, blobId: blobId)
                guard fm.fileExists(atPath: sourceURL.path) else {
                    guard fm.fileExists(atPath: placeholderURL(for: sourceURL).path) else { return }
                    try? ubiquity.startDownloading(at: sourceURL)
                    throw SidecarStoreError.notYetDownloaded(source)
                }
                var moveError: Error?
                try coordinatedMove(key: source, from: sourceURL, to: destinationURL) { safeSource, safeDestination in
                    do {
                        // A blobId never names two different files, so a copy
                        // already at the destination is this same photo.
                        if fm.fileExists(atPath: safeDestination.path) {
                            try fm.removeItem(at: safeSource)
                        } else {
                            try fm.moveItem(at: safeSource, to: safeDestination)
                        }
                    } catch {
                        moveError = error
                    }
                }
                if let moveError { throw moveError }
            }
        }
    }

    @_spi(ConflictReconcile)
    public func reconcileConflict(
        at key: SidecarKey,
        resolve: (_ current: Data?, _ conflicts: [Data]) throws -> SidecarEnvelope
    ) throws -> SidecarReconcileReport.FileOutcome? {
        try fileLocks.withLock(forKey: key) { () throws -> SidecarReconcileReport.FileOutcome? in
            let url = fileURL(for: key)
            guard let conflicts = ubiquity.unresolvedConflictVersions(at: url),
                  !conflicts.isEmpty else {
                return nil
            }

            var skipped: [String] = []

            // Read current's bytes:
            //   - no current version on disk          → pass nil to resolver.
            //   - current version exists, read OK     → pass the bytes.
            //   - current version exists, read FAILS  → abort this pass.
            //     We can't tell what was on disk and we MUST NOT clobber it
            //     with a fold of conflict-only inputs. Surface the error in
            //     skippedReasons; next reconcile retries.
            let currentBytes: Data?
            do {
                currentBytes = try ubiquity.currentVersionBytes(at: url)
            } catch {
                return SidecarReconcileReport.FileOutcome(
                    key: key,
                    versionsConsidered: 0,
                    skippedReasons: ["current: read failed: \(error)"]
                )
            }

            // Conflict-version reads: a read failure (I/O, file not yet
            // downloaded, sandbox, etc.) is NOT the same as "unparseable
            // bytes." We don't know what's in those bytes; we MUST NOT
            // converge without considering them. Abort the pass; next
            // reconcile retries.
            var conflictBytes: [Data] = []
            for version in conflicts {
                do {
                    conflictBytes.append(try version.bytes())
                } catch {
                    return SidecarReconcileReport.FileOutcome(
                        key: key,
                        versionsConsidered: 0,
                        skippedReasons: ["conflict: read failed: \(error)"]
                    )
                }
            }

            // The orchestrator's resolver does not throw. A third-party
            // resolver that does throw produces no merged envelope to write
            // — so we leave the conflict surface intact (no write, no
            // remove) and surface the failure. The next pass retries with
            // the same inputs. This is the same shape as the read-failure
            // abort above: when in doubt, don't clobber.
            let merged: SidecarEnvelope
            do {
                merged = try resolve(currentBytes, conflictBytes)
            } catch {
                skipped.append("resolver threw: \(error)")
                return SidecarReconcileReport.FileOutcome(
                    key: key,
                    versionsConsidered: 0,
                    skippedReasons: skipped
                )
            }

            // Defense-in-depth against a buggy resolver: refuse to write an
            // envelope whose entityID doesn't match this key. The
            // orchestrator's resolver enforces this in the fold, but a
            // third-party resolver could violate the contract and produce
            // wrong-routed data. Abort the pass and surface the violation.
            guard merged.entityID == key.id else {
                skipped.append("resolver returned mismatched entityID: \(merged.entityID) ≠ key \(key.id)")
                return SidecarReconcileReport.FileOutcome(
                    key: key,
                    versionsConsidered: 0,
                    skippedReasons: skipped
                )
            }

            let mergedData = try SidecarEnvelopeCodec.encode(merged)
            var mergedWriteError: Error?
            try coordinatedWrite(key: key, at: url) { safeURL in
                do {
                    try mergedData.write(to: safeURL, options: [.atomic])
                } catch {
                    mergedWriteError = error
                }
            }
            if let mergedWriteError { throw mergedWriteError }

            // Mark every conflict version resolved — the merged write is the
            // new ground truth. If a remove() fails, leave isResolved=false
            // and surface the failure so the next pass retries this key
            // (rather than silently claiming we converged).
            for version in conflicts {
                do {
                    try version.remove()
                    version.isResolved = true
                } catch {
                    skipped.append("version.remove failed: \(error)")
                }
            }

            return SidecarReconcileReport.FileOutcome(
                key: key,
                versionsConsidered: (currentBytes != nil ? 1 : 0) + conflictBytes.count,
                skippedReasons: skipped
            )
        }
    }

    // MARK: - Helpers

    private func fileURL(for key: SidecarKey) -> URL {
        fileURL(for: key, root: root)
    }

    private func fileURL(for key: SidecarKey, root: URL) -> URL {
        root.appendingPathComponent(directoryName(for: key.kind))
            .appendingPathComponent(safeFilename(for: key))
    }

    // The `.dat` payload URL for (key, blobId): `<id>.<blobId>.dat` in the
    // same per-kind directory as the envelope `.json`, so it syncs the same
    // way. Mirrors `fileURL(for:)`/`safeFilename(for:)`; the id is lowercased
    // to match the canonical filename casing used everywhere else.
    private func blobURL(for key: SidecarKey, blobId: String) -> URL {
        root.appendingPathComponent(directoryName(for: key.kind))
            .appendingPathComponent("\(key.id.lowercased()).\(blobId).dat")
    }

    // `.dat` sibling of `realNameFromPlaceholder` (which is `.json`-only).
    // Recovers a `<id>.<blobId>.dat` filename from its `.<that>.icloud` stub;
    // returns nil when the entry is not a `.dat` placeholder.
    private func realBlobNameFromPlaceholder(_ fullName: String) -> String? {
        guard fullName.hasPrefix("."), fullName.hasSuffix(".icloud") else { return nil }
        let withoutDot = fullName.dropFirst()
        let withoutSuffix = withoutDot.dropLast(".icloud".count)
        guard withoutSuffix.hasSuffix(".dat") else { return nil }
        return String(withoutSuffix)
    }

    private func directoryName(for kind: SidecarKind) -> String {
        kind.directoryName
    }

    private func safeFilename(for key: SidecarKey) -> String {
        switch key.kind {
        case .contact, .link, .event, .guide, .place, .group, .groupFolder:
            // All sidecar kinds are UUID-keyed and canonicalized to lowercase at
            // every boundary so case-folding filesystems (iCloud Drive on APFS)
            // can't desync the on-disk name from the in-memory key. (A UUID
            // percent-encodes to itself, so legacy event files named with
            // percent-encoded externalIDs — which may briefly coexist here until
            // migration deletes them — stay writable. New writes take this
            // branch.)
            return "\(key.id.lowercased()).json"
        }
    }

    private func listKeys(
        in directory: URL,
        kind: SidecarKind,
        requestDownloads: Bool = true
    ) throws -> [SidecarKey] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var result: [SidecarKey] = []
        var seen = Set<String>()
        for entry in entries {
            let fullName = entry.lastPathComponent
            let realName: String
            if entry.pathExtension == "json" {
                realName = fullName
            } else if let placeholderName = realNameFromPlaceholder(fullName) {
                // iCloud has not yet downloaded this sidecar. Kick off a
                // download so subsequent reads can succeed; surface the key
                // now so the orchestrator knows the sidecar exists.
                let realURL = directory.appendingPathComponent(placeholderName)
                if requestDownloads {
                    try? ubiquity.startDownloading(at: realURL)
                }
                realName = placeholderName
            } else {
                continue
            }
            // If both a real .json and its placeholder are present (rare
            // transitional state), de-dup so we only emit one key.
            guard !seen.contains(realName) else { continue }
            seen.insert(realName)

            let basename = (realName as NSString).deletingPathExtension
            switch kind {
            case .contact, .link, .guide, .place, .group, .groupFolder:
                result.append(SidecarKey(kind: kind, id: basename.lowercased()))
            case .event:
                let decoded = basename.removingPercentEncoding ?? basename
                result.append(SidecarKey(kind: .event, id: decoded))
            }
        }
        return result
    }

    // Preserve allKeys()'s stable kind ordering while avoiding the irrelevant
    // directory probes in a one-kind projection. contentsOfDirectory
    // already asks for no resource keys, so there is no per-entry attribute
    // work to remove beyond limiting which directories a walk enumerates.
    private func listKeys(
        ofKinds kinds: Set<SidecarKind>,
        under root: URL,
        requestDownloads: Bool
    ) throws -> [SidecarKey] {
        var result: [SidecarKey] = []
        for kind in SidecarKind.allCases where kinds.contains(kind) {
            let directory = root.appendingPathComponent(directoryName(for: kind))
            result.append(contentsOf: try listKeys(
                in: directory,
                kind: kind,
                requestDownloads: requestDownloads
            ))
        }
        return result
    }

    private enum ReadBytesOutcome {
        case bytes(Data)
        case placeholderPresent
        case missing
        case failed(Error)
    }

    private func readBytes(at url: URL) -> ReadBytesOutcome {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            do {
                return .bytes(try Data(contentsOf: url))
            } catch {
                return .failed(error)
            }
        }
        if fm.fileExists(atPath: placeholderURL(for: url).path) {
            return .placeholderPresent
        }
        return .missing
    }

    private func decode(
        _ outcome: ReadBytesOutcome,
        for key: SidecarKey,
        decoder: JSONDecoder
    ) throws -> SidecarEnvelope? {
        switch outcome {
        case .bytes(let data):
            return try decoder.decode(SidecarEnvelope.self, from: data)
        case .placeholderPresent:
            // Preserve read(_:)'s request-download-and-retry contract. The
            // request is deliberately made after the directory claim releases.
            try? ubiquity.startDownloading(at: fileURL(for: key))
            throw SidecarStoreError.notYetDownloaded(key)
        case .missing:
            return nil
        case .failed(let error):
            throw error
        }
    }

    // iCloud Drive represents a not-yet-downloaded item at `name.ext` as a
    // sibling stub at `.name.ext.icloud` (leading dot, trailing `.icloud`).
    // Recover the real filename from such a stub; return nil if the entry
    // is not a placeholder.
    private func realNameFromPlaceholder(_ fullName: String) -> String? {
        guard fullName.hasPrefix("."), fullName.hasSuffix(".icloud") else { return nil }
        let withoutDot = fullName.dropFirst()
        let withoutSuffix = withoutDot.dropLast(".icloud".count)
        guard withoutSuffix.hasSuffix(".json") else { return nil }
        return String(withoutSuffix)
    }

    // The placeholder sibling URL for a sidecar file URL. Used to detect
    // not-yet-downloaded files at read time.
    private func placeholderURL(for url: URL) -> URL {
        let directory = url.deletingLastPathComponent()
        let placeholderName = ".\(url.lastPathComponent).icloud"
        return directory.appendingPathComponent(placeholderName)
    }

    // MARK: - NSFileCoordinator wrappers

    // On Apple platforms cloudd reads and writes ubiquity-container files in a
    // separate process; without coordination it can observe partial state
    // mid-write or race deletes. NSFileCoordinator serializes our access against
    // cloudd; the closure receives the URL it should actually use (the
    // coordinator may substitute, e.g., a temporary).
    //
    // The coordinator call runs on the key's own serial queue
    // (`coordinatorQueues`) so the caller can wait with a per-attempt timeout;
    // on expiry the busy handler decides retry, sleep+retry, or fail with
    // `.timedOut(key)`. A coordinator call that finishes after we've moved on
    // runs to completion in the background — see `runWithBusyHandling` for the
    // leak discussion.
    private func coordinatedRead(key: SidecarKey, at url: URL, _ body: @escaping (URL) -> Void) throws {
        guard coordinatesUbiquitousAccess else {
            body(url)
            return
        }
        // A single-file read is one unit; it never reports progress, so it gets
        // exactly one `perAttemptTimeout` window and the ordinary busy budget.
        try runWithBusyHandling(key: key) { _ in
            try self.fileCoordinator.coordinateReading(at: url, body)
        }
    }

    // One consolidated root claim reads the whole selected corpus. The budget is
    // NOT scaled by item count; instead the claim is progress-aware. `body`
    // receives a `reportProgress` closure it MUST call after each unit of work —
    // after the authoritative listing and after each file capture — so every
    // unit inside the single claim earns its own `perAttemptTimeout` window (see
    // `runWithBusyHandling`). The accessor beginning is itself the first unit:
    // reporting progress the moment cloudd grants the claim means a slow GRANT
    // (the accessor never begins) fails on the ordinary fixed budget, while a
    // slow-but-progressing read never spuriously times out — graceful
    // degradation bounded by per-unit work, not by corpus size.
    private func coordinatedCorpusRead(
        _ body: @escaping (_ safeRoot: URL, _ reportProgress: () -> Void) -> Void
    ) throws {
        guard coordinatesUbiquitousAccess else {
            // No cross-process writer to serialize against: run inline, no busy
            // handling, progress is a no-op.
            body(root, {})
            return
        }

        // There is no concrete record key for a root-directory claim. The
        // sentinel is internal and exists only to preserve the busy-handler /
        // timedOut error contract if cloudd wedges the corpus claim.
        let operationKey = SidecarKey(kind: .contact, id: "__corpus__")
        try runWithBusyHandling(key: operationKey, queue: corpusCoordinatorQueue) { reportProgress in
            // Wrap the waiter's progress with the test-only hook so tests can
            // gate/observe each unit; nil in production.
            let progress: () -> Void = {
                reportProgress()
                self.corpusProgressHookForTesting?()
            }
            try self.fileCoordinator.coordinateReading(at: self.root) { safeRoot in
                // Claim granted / accessor began — first unit of progress.
                progress()
                body(safeRoot, progress)
            }
        }
    }

    private func coordinatedWrite(key: SidecarKey, at url: URL, _ body: @escaping (URL) -> Void) throws {
        guard coordinatesUbiquitousAccess else {
            body(url)
            return
        }
        try runWithBusyHandling(key: key) { _ in
            try self.fileCoordinator.coordinateWriting(at: url, options: [.forReplacing], body)
        }
    }

    private func coordinatedDelete(key: SidecarKey, at url: URL, _ body: @escaping (URL) -> Void) throws {
        guard coordinatesUbiquitousAccess else {
            body(url)
            return
        }
        try runWithBusyHandling(key: key) { _ in
            try self.fileCoordinator.coordinateWriting(at: url, options: [.forDeleting], body)
        }
    }

    private func coordinatedMove(key: SidecarKey, from source: URL, to destination: URL,
                                 _ body: @escaping (URL, URL) -> Void) throws {
        guard coordinatesUbiquitousAccess else {
            body(source, destination)
            return
        }
        try runWithBusyHandling(key: key) { _ in
            try self.fileCoordinator.coordinateMoving(from: source, to: destination, body)
        }
    }

    // Run `operation` on `key`'s coordinator queue with a per-attempt wait of
    // `perAttemptTimeout`. The operation is dispatched ONCE; we never re-issue.
    //
    // The operation is handed a `reportProgress` closure. Calling it means "one
    // unit of work inside this single dispatch finished" (a claim was granted, a
    // listing was captured, a file was read). Each progress report is treated as
    // success-of-one-unit: it resets the busy-handler attempt count and starts a
    // fresh `perAttemptTimeout` window WITHOUT completing the whole operation.
    // So a consolidated claim that reads many files gives EACH unit its own
    // budget as long as it keeps making progress, while a grant that never
    // begins — or a single unit that wedges — still fails on the ordinary fixed
    // budget (one `perAttemptTimeout` window run through the busy handler),
    // independent of how much work the operation would have done. A single-unit
    // operation that never reports progress behaves exactly as before.
    //
    // On a wait that times out with no progress we consult the busy handler:
    //   .retry          → keep waiting (next per-attempt slice).
    //   .retryAfter(t)  → sleep, then keep waiting.
    //   .fail           → throw `.timedOut(key)` and abandon the operation.
    //
    // Re-issuing was rejected as a design: NSFileCoordinator has no
    // cancellation, so a stuck coordinator call sits there forever, and parallel
    // attempts just multiply stuck calls without freeing the resource. Both
    // extremes still work: "block forever" (a handler returning `.retry`
    // forever) and "best effort, eventually fail" (the default handler).
    //
    // An operation that completes (or reports progress) after we threw
    // `.timedOut` still runs on the background queue — completion state lives in
    // `BusyOperationState` (heap, lock-guarded) so a late write never touches a
    // dead stack frame and the waiter's timeout-path read is race-free. ARC then
    // releases the state; the key's coordinator queue is reused for its next
    // call. An op abandoned STUCK (a coordination claim that never releases)
    // wedges only that key's queue; other keys' queues are unaffected.
    // Internal so @testable tests can drive busy handling directly,
    // bypassing the coordinator wrappers.
    func runWithBusyHandling(
        key: SidecarKey,
        queue: DispatchQueue? = nil,
        operation: @escaping (_ reportProgress: @escaping () -> Void) throws -> Void
    ) throws {
        // `started` fixes the operation's origin for the whole call: the busy
        // handler's `elapsed` is TOTAL time since the operation started (its
        // documented contract), NOT time since the last progress. Progress only
        // resets the attempt count and re-arms the wait window; it never rebases
        // elapsed.
        let started = SidecarMonotonicClock.now()
        // One semaphore carries both progress and completion wakeups; the state
        // box distinguishes them (a progress wake sees `isComplete == false`).
        let semaphore = DispatchSemaphore(value: 0)
        let state = BusyOperationState()
        let operationQueue = queue ?? coordinatorQueues.queue(forKey: key)
        let reportProgress: () -> Void = {
            // A unit finished. Wake the waiter so it resets its budget. No state
            // to publish — the wake before completion IS the signal.
            semaphore.signal()
        }
        operationQueue.async {
            do {
                try operation(reportProgress)
                state.markComplete(error: nil)
            } catch {
                state.markComplete(error: error)
            }
            // Set completion BEFORE signaling so the woken waiter sees it.
            semaphore.signal()
        }

        var attempt = 0
        while true {
            let outcome = semaphore.wait(timeout: .now() + perAttemptTimeout)
            switch outcome {
            case .success:
                // Completion wins over a coincident progress signal; a progress
                // wake (not yet complete) resets the attempt count and, by
                // looping, re-arms a fresh perAttemptTimeout window. It does NOT
                // touch `started` — elapsed stays total.
                if let completion = state.completionIfDone() {
                    if let error = completion { throw error }
                    return
                }
                attempt = 0
                continue
            case .timedOut:
                // Guard the race where the op completed just as we timed out but
                // its signal has not been consumed yet: don't fail a done op.
                if let completion = state.completionIfDone() {
                    if let error = completion { throw error }
                    return
                }
                let elapsed = SidecarMonotonicClock.now() - started
                switch busyHandler(key, attempt, elapsed) {
                case .retry:
                    attempt += 1
                    continue
                case .retryAfter(let delay):
                    if delay > 0 {
                        Thread.sleep(forTimeInterval: delay)
                    }
                    attempt += 1
                    continue
                case .fail:
                    throw SidecarStoreError.timedOut(key)
                }
            }
        }
    }
}

// Small seam around NSFileCoordinator so tests can count claims and exercise
// directory-read/item-write exclusion without a live iCloud container.
protocol SidecarFileCoordinating: AnyObject {
    func coordinateReading(at url: URL, _ body: @escaping (URL) -> Void) throws
    func coordinateWriting(
        at url: URL,
        options: NSFileCoordinator.WritingOptions,
        _ body: @escaping (URL) -> Void
    ) throws
    func coordinateMoving(from source: URL, to destination: URL, _ body: @escaping (URL, URL) -> Void) throws
}

extension SidecarFileCoordinating {
    // For test coordinators, which only count the single-file claims above.
    func coordinateMoving(from source: URL, to destination: URL, _ body: @escaping (URL, URL) -> Void) throws {
        body(source, destination)
    }
}

private final class ProductionSidecarFileCoordinator: SidecarFileCoordinating {
    func coordinateMoving(from source: URL, to destination: URL, _ body: @escaping (URL, URL) -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        coordinator.coordinate(
            writingItemAt: source,
            options: [.forMoving],
            writingItemAt: destination,
            options: [.forReplacing],
            error: &coordinationError
        ) { safeSource, safeDestination in
            body(safeSource, safeDestination)
            if FileManager.default.fileExists(atPath: safeDestination.path) {
                coordinator.item(at: safeSource, didMoveTo: safeDestination)
            }
        }
        if let coordinationError { throw coordinationError }
    }

    func coordinateReading(at url: URL, _ body: @escaping (URL) -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        coordinator.coordinate(
            readingItemAt: url,
            options: [.withoutChanges],
            error: &coordinationError,
            byAccessor: body
        )
        if let coordinationError { throw coordinationError }
    }

    func coordinateWriting(
        at url: URL,
        options: NSFileCoordinator.WritingOptions,
        _ body: @escaping (URL) -> Void
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        coordinator.coordinate(
            writingItemAt: url,
            options: options,
            error: &coordinationError,
            byAccessor: body
        )
        if let coordinationError { throw coordinationError }
    }
}

// Thread-safe completion state for `runWithBusyHandling`. The bg worker records
// the terminal outcome; the waiter reads it both after a wake AND on a timeout
// (to resolve the completed-just-as-we-timed-out race), so access is
// lock-guarded. Heap-allocated so a late completion after the waiter threw
// `.timedOut` writes to live memory, never a dead stack frame. Progress wakeups
// carry no state — a wake with the operation not yet complete IS the progress
// signal — so only completion needs publishing here.
private final class BusyOperationState {
    private let lock = NSLock()
    private var didComplete = false
    private var completionError: Error?

    func markComplete(error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        completionError = error
        didComplete = true
    }

    // nil while the operation is still running; once complete, `.some(error)`
    // where `error` is the failure (or nil on success). The double optional lets
    // the waiter distinguish "not done yet" (outer nil) from "done, no error"
    // (`.some(nil)`).
    func completionIfDone() -> Error?? {
        lock.lock()
        defer { lock.unlock() }
        return didComplete ? .some(completionError) : nil
    }
}

// Monotonic clock for elapsed-time measurement. Avoids wall-clock skew if
// the system time jumps mid-operation.
private enum SidecarMonotonicClock {
    static func now() -> TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }
}

// Conflict-reconciliation is wired up via this internal protocol so the public
// surface never exposes the conflict-resolver plumbing. The orchestrator's
// reconcileSidecars() casts its store to this protocol and drives the loop; the
// conformance witnesses are the keysWithUnresolvedConflicts and
// reconcileConflict methods on the class above.
@_spi(ConflictReconcile)
extension FileSystemSidecarStore: SidecarConflictReconciling {}

extension FileSystemSidecarStore: SidecarCorpusReading {}
