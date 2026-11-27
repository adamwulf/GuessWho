import Foundation
import Logging

/// One decoded view of the complete link corpus. Keeping the endpoint index
/// beside the corpus-order array lets point reads stay O(1) without changing
/// the ordering or filtering semantics of the former per-read walk.
struct LinkCorpusSnapshot: Sendable, Equatable {
    var allLinks: [Link]
    var linksByEndpoint: [SidecarKey: [Link]]
}

/// Process-local, single-flight cache for the expensive link-sidecar corpus
/// walk. A generation change while a walk is in flight discards that result and
/// retries against the new generation, so neither the cache nor the initiating
/// caller can observe a snapshot older than a completed invalidating write or
/// watcher delivery.
final class LinkCorpusCache: @unchecked Sendable {
    /// Upper bound on how many times a single `value(walkingCorpus:)` caller
    /// re-walks after losing a generation race. Small and finite: under
    /// sustained invalidation (the watcher re-firing back-to-back, as in the
    /// launch CPU baseline) the generation can tick on *every* walk, so an
    /// unbounded retry loop would spin the caller forever. See the budget
    /// handling in `value(walkingCorpus:)`.
    static let maxGenerationRaceRetries = 4

    private let condition = NSCondition()
    private var generation: UInt64 = 0
    private var cached: (generation: UInt64, snapshot: LinkCorpusSnapshot)?
    private var inFlightGeneration: UInt64?

    func invalidate() {
        condition.lock()
        generation &+= 1
        cached = nil
        condition.broadcast()
        condition.unlock()
    }

    func value(walkingCorpus walk: () throws -> LinkCorpusSnapshot) throws -> LinkCorpusSnapshot {
        // Count only the walks THIS caller performs (a `condition.wait()` on
        // another caller's in-flight walk does not consume the budget). Once
        // the budget is spent we stop re-walking and hand this caller its own
        // freshest snapshot — see the bounded-exhaustion return below.
        var walksPerformed = 0

        while true {
            condition.lock()
            let requestedGeneration = generation

            if let cached, cached.generation == requestedGeneration {
                condition.unlock()
                return cached.snapshot
            }

            if inFlightGeneration != nil {
                condition.wait()
                condition.unlock()
                continue
            }

            inFlightGeneration = requestedGeneration
            condition.unlock()

            walksPerformed += 1
            let result: LinkCorpusSnapshot
            do {
                result = try walk()
            } catch {
                condition.lock()
                inFlightGeneration = nil
                condition.broadcast()
                condition.unlock()
                throw error
            }

            condition.lock()
            let isCurrent = generation == requestedGeneration
            // Cache ONLY a walk that observed the still-live generation. The
            // cached-hit fast path above must never hand back a snapshot that
            // predates an invalidation, so a raced walk (generation moved
            // while we walked) is never published — this keeps that invariant
            // strict regardless of the budget logic below.
            if isCurrent {
                cached = (requestedGeneration, result)
            }
            inFlightGeneration = nil
            condition.broadcast()
            condition.unlock()

            if isCurrent {
                return result
            }

            // Lost the race. If the budget still has room, drop this raced
            // snapshot and re-walk against the newer generation. If the budget
            // is exhausted the corpus is being invalidated faster than we can
            // walk it; rather than spin forever, return THIS just-completed
            // walk to the current caller WITHOUT caching it. It is a genuine,
            // freshly walked corpus (only newer than `requestedGeneration`, so
            // never stale) — safe to return to whoever asked, but not safe to
            // publish for later callers because it is not tagged to the live
            // generation. This is the same deliberate bounded-retry tradeoff
            // as PlaceCorpusCache: it prevents invalidation churn from
            // livelocking the caller while returning a fresh recent walk, not
            // old cached data. We never cache the mismatched-generation result,
            // so the next read rebuilds against the then-current generation and
            // self-heals once the churn subsides.
            if walksPerformed >= Self.maxGenerationRaceRetries {
                return result
            }
        }
    }
}

// Thread-safety is provided by `sidecarLocks` (per-sidecar serialization
// for read-modify-write), the corpus caches' condition locks, and by the fact
// that `contacts` is now an actor.
// Conformers passed in for `events` / `sidecars` are expected to handle
// their own internal locking (the bundled FileSystemSidecarStore and
// InMemorySidecarStore both do). Marked @unchecked so the type can be
// shared across actors without requiring those protocols to be Sendable.
public final class GuessWhoSync: @unchecked Sendable {
    /// The two contact-list projections derived from the live link corpus.
    /// Internal because callers outside the package should consume repository
    /// projections rather than sidecar-shaped keys.
    struct LinkEndpointProjection: Sendable, Equatable {
        var endpoints: Set<SidecarKey>
        var counts: [SidecarKey: Int]
    }

    /// Every contact's current photo cell, as the corpus walk read it, so a coarse
    /// watcher delivery can tell which loaded photos went stale without reading any
    /// contact again. Unlike timestamps, a failed read counts against that contact
    /// alone: one unreadable or not-yet-downloaded file must neither mark every loaded
    /// photo stale nor hide every change.
    struct ContactPhotoCellProjection: Sendable {
        /// Contacts whose current photo cell names a photo, picked by
        /// `ContactPhotoCells.current(in:)`.
        var current: [SidecarKey: CurrentContactPhotoCell] = [:]
        /// Contacts whose envelope couldn't be read, with the error.
        var unreadable: [SidecarKey: any Error] = [:]

        /// What `currentContactPhotoCell(at:)` would have returned for `key` during
        /// the walk: nil for a contact with no envelope or no live photo cell, and
        /// the read's error for one that couldn't be read.
        func cell(at key: SidecarKey) throws -> CurrentContactPhotoCell? {
            if let error = unreadable[key] { throw error }
            return current[key]
        }
    }

    /// Every sidecar-derived value a wholesale contacts reload needs. Keeping
    /// these together lets the engine enumerate the corpus once and decode each
    /// relevant envelope once, while the repository still publishes its normal
    /// contact-shaped caches.
    struct ContactReloadProjection: Sendable {
        /// Nil means the contact-envelope portion failed and the repository
        /// should apply its existing empty-cache fallback for timestamps only.
        let timestamps: [String: ContactTimestamps]?
        /// Nil means the link-envelope portion failed and the repository should
        /// empty only the two link-derived caches. Keeping failure independent
        /// preserves the former three-walk degradation semantics.
        let links: LinkEndpointProjection?
        /// Reuses the reload's one corpus enumeration for the pre-existing
        /// group-identity refresh without reading group envelopes prematurely.
        let groupKeys: [SidecarKey]
        /// Read from the same contact envelopes as `timestamps`, with failures
        /// tracked per contact.
        let photoCells: ContactPhotoCellProjection
    }

    /// Same label as the adapter/repository save breadcrumbs: every CNContact
    /// write REQUEST logs its initiating operation so a failed save in the log
    /// is attributable (the reconcile writes here were previously silent).
    private static let saveLog = Logger(label: "sync.contact-save")

    private let contacts: ContactStoreProtocol
    internal let events: EventStoreProtocol
    internal let sidecars: SidecarStoreProtocol
    internal let deviceID: String
    internal let sidecarLocks = PerKeyLockTable<SidecarKey>()
    internal let placeCorpusCache = PlaceCorpusCache()
    internal let linkCorpusCache = LinkCorpusCache()

    /// Advances after every sidecar envelope write or delete this engine
    /// makes. A corpus walk started early (the contacts reload starts its walk
    /// alongside the Contacts fetch) compares it before and after to learn
    /// whether this device changed anything the walk may have missed; changes
    /// from other devices arrive as `.guessWhoSidecarsDidChange` instead.
    internal let localWriteGeneration = LocalWriteGeneration()

    /// One launch-stable contact-detail Recent Events window: every
    /// `recentEvents` call without an `asOf` searches exactly this interval.
    /// The attendee index is keyed by exact interval, so recomputing `Date()`
    /// per contact would miss by seconds and repeat the 11-year EventKit walk.
    /// Public so a caller can say which dates it searched (the contact card's
    /// "Searched Nov 2016 – Nov 2027") without repeating the window's length.
    public let recentEventsInterval: DateInterval

    private let notificationCenter: NotificationCenter
    private var sidecarChangeObserver: NSObjectProtocol?

    /// Device-local persistence for the external-contact-change cursor. Present
    /// only when a host wants this instance to own the change watcher; `nil`
    /// disables `startContactChangeWatcher()` (it becomes a no-op). Tests and
    /// non-UI contexts pass `nil` so nothing observes by default.
    private let contactCursorStore: ContactSyncCursorStore?

    /// The package-owned external-contact-change watcher. Created lazily by
    /// `startContactChangeWatcher()` and held for the instance's lifetime so the
    /// `.CNContactStoreDidChange` registration stays alive. Touched ONLY from the
    /// `@MainActor` start/stop methods, which is what makes the unchecked
    /// isolation safe.
    private nonisolated(unsafe) var contactChangeWatcher: ContactChangeWatcher?

    public init(
        contacts: ContactStoreProtocol,
        events: EventStoreProtocol,
        sidecars: SidecarStoreProtocol,
        deviceID: String,
        contactCursorStore: ContactSyncCursorStore? = nil,
        notificationCenter: NotificationCenter = .default,
        recentEventsAsOf: Date = Date()
    ) {
        self.contacts = contacts
        self.events = events
        self.sidecars = sidecars
        self.deviceID = deviceID
        self.recentEventsInterval = Self.recentEventsWindow(asOf: recentEventsAsOf)
        self.contactCursorStore = contactCursorStore
        self.notificationCenter = notificationCenter
        self.sidecarChangeObserver = nil
        self.sidecarChangeObserver = notificationCenter.addObserver(
            forName: .guessWhoSidecarsDidChange,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let changeSet = note.guessWhoSidecarChangeSet
            if changeSet.requiresFullRefresh {
                self?.invalidatePlaceCorpus()
                self?.invalidateLinkCorpus()
                return
            }
            if changeSet.changedKinds?.contains(.place) == true
                || changeSet.changedKinds?.contains(.guide) == true {
                self?.invalidatePlaceCorpus()
            }
            if changeSet.changedKinds?.contains(.link) == true {
                self?.invalidateLinkCorpus()
            }
        }
    }

    deinit {
        if let sidecarChangeObserver {
            notificationCenter.removeObserver(sidecarChangeObserver)
        }
    }

    // Filesystem-backed corpus projections take one root-directory claim and
    // reuse one decoder through this internal capability. Other conformers keep
    // their existing behavior: enumerate once, then call read(_:) serially for
    // each selected key. The visit closure receives identical per-key Results
    // on both paths, including nil, malformed-data errors, and
    // notYetDownloaded.
    internal func walkSidecarCorpus(
        kinds: Set<SidecarKind>,
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        try walkSidecarCorpus(reading: kinds, listing: kinds, visit)
    }

    /// `shouldStop` lets a caller abandon a walk whose result it no longer
    /// needs: it is checked before each file is read, and once it returns true
    /// the walk throws `CorpusWalkStopped`.
    internal func walkSidecarCorpus(
        reading readKinds: Set<SidecarKind>,
        listing listedKinds: Set<SidecarKind>,
        shouldStop: @escaping @Sendable () -> Bool = { false },
        _ visit: (SidecarKey, Result<SidecarEnvelope?, Error>) throws -> Void
    ) throws {
        if let corpusReader = sidecars as? SidecarCorpusReading {
            try corpusReader.walkCorpus(reading: readKinds, listing: listedKinds, shouldStop: shouldStop, visit)
            return
        }

        if shouldStop() { throw CorpusWalkStopped() }
        for key in try sidecars.allKeys() where listedKinds.contains(key.kind) {
            if shouldStop() { throw CorpusWalkStopped() }
            let result = readKinds.contains(key.kind)
                ? Result { try sidecars.read(key) }
                : .success(nil)
            try visit(key, result)
        }
    }

    // MARK: - Per-key atomicity

    /// The handle through which a key's sidecar envelope and its `.blob` `.dat`
    /// neighbors are touched for a COMPOUND op. An instance exists only inside a
    /// `withKeyLocked(_:)` body — i.e. only while this `GuessWhoSync` holds the
    /// key's `sidecarLocks` lock — so every read-modify-write (read envelope →
    /// write envelope; read envelope → read `.dat`; repoint pointer → delete
    /// superseded `.dat`) is atomic against any other op on the same key. Since a
    /// compound op cannot reach `read`/`write`/`*Blob` for a key without first
    /// being inside its lock, the two blob races we hit are unrepresentable.
    ///
    /// Deliberate carve-outs (NOT bugs):
    ///   - Single-call PURE READS (`field`/`fields`/`link`/`links`, the sweep's
    ///     global harvest) call `sidecars.read` directly without locking: one
    ///     `read(key)` is atomic on its own, so a lock would only add contention.
    ///   - MULTI-KEY ops (identity-reconcile's winner/loser fold via
    ///     `acquireLocks`, and the SPI `reconcileConflict`) lock several keys /
    ///     use a different store API and so can't use this single-key context.
    ///
    /// Non-`Sendable` and non-escaping: the context must not outlive the locked
    /// block (it would reference the store outside the lock). The lock is
    /// per-key, so unrelated contacts/events still run fully in parallel.
    struct KeyLockedContext {
        let key: SidecarKey
        fileprivate let sidecars: SidecarStoreProtocol
        fileprivate let didWrite: (SidecarKey) -> Void

        func read() throws -> SidecarEnvelope? { try sidecars.read(key) }
        func write(_ envelope: SidecarEnvelope) throws {
            try sidecars.write(envelope, at: key)
            didWrite(key)
        }
        func writeBlob(_ data: Data, blobId: String) throws { try sidecars.writeBlob(data, blobId: blobId, for: key) }
        func readBlob(blobId: String) throws -> Data? { try sidecars.readBlob(blobId: blobId, for: key) }
        func deleteBlob(blobId: String) throws { try sidecars.deleteBlob(blobId: blobId, for: key) }
        func blobIds() throws -> [String] { try sidecars.blobIds(for: key) }
        func pendingBlobIds() throws -> [String] { try sidecars.pendingBlobIds(for: key) }
        func blobPresence(blobId: String) throws -> SidecarBlobPresence { try sidecars.blobPresence(blobId: blobId, for: key) }
    }

    /// Run `body` holding `key`'s per-key lock, handing it the one
    /// `KeyLockedContext` through which the key's envelope + blobs are reachable.
    /// Every op that touches a key's sidecar data MUST go through here so the
    /// compound op is atomic against concurrent ops on the same key. Do NOT nest
    /// `withKeyLocked` for the SAME key inside a body — the underlying lock is
    /// non-reentrant (`PerKeyLockTable` uses a plain `NSLock`); a body needing a
    /// second key locks that other key, never the one it already holds.
    @discardableResult
    func withKeyLocked<T>(_ key: SidecarKey, _ body: (KeyLockedContext) throws -> T) rethrows -> T {
        try sidecarLocks.withLock(forKey: key) {
            try body(KeyLockedContext(
                key: key,
                sidecars: sidecars,
                didWrite: { [weak self] key in self?.invalidateCorpusCaches(ifAffectedBy: key) }
            ))
        }
    }

    /// Advance the relevant corpus generation after every successful local
    /// envelope write. This central choke point covers ordinary link writes,
    /// undeletes, soft deletes, and Case-D endpoint rewrites without asking
    /// callers to remember cache maintenance. Conflict reconciliation uses the
    /// store's multi-version API and invalidates explicitly after its write.
    private func invalidateCorpusCaches(ifAffectedBy key: SidecarKey) {
        localWriteGeneration.advance()
        invalidatePlaceCorpus(ifAffectedBy: key)
        if key.kind == .link {
            invalidateLinkCorpus()
        }
    }

    /// Advance the place-corpus generation after every successful local write
    /// that can change a place projection or guide-derived grouping. Keeping
    /// this at the central envelope-write choke point covers the public generic
    /// field APIs as well as the guide-specific helpers.
    private func invalidatePlaceCorpus(ifAffectedBy key: SidecarKey) {
        guard key.kind == .place || key.kind == .guide else { return }
        invalidatePlaceCorpus()
    }

    private func invalidatePlaceCorpus() {
        placeCorpusCache.invalidate()
    }

    private func invalidateLinkCorpus() {
        linkCorpusCache.invalidate()
    }

    // MARK: - External contact-change watcher

    /// Start observing external contact-store changes and posting
    /// `.guessWhoContactsDidChange`. Opt-in: a no-op unless this instance was
    /// constructed with a `contactCursorStore`. Idempotent. Call once at launch,
    /// after the app's initial reload, so the watcher picks up subsequent edits
    /// made in Contacts.app / on another device.
    @MainActor
    public func startContactChangeWatcher() {
        guard let contactCursorStore else { return }
        if contactChangeWatcher == nil {
            contactChangeWatcher = ContactChangeWatcher(
                contacts: contacts,
                cursorStore: contactCursorStore
            )
        }
        contactChangeWatcher?.start()
    }

    /// Eagerly prefetch every not-yet-downloaded sidecar file onto local
    /// storage, off the caller's actor. Best-effort launch warm-up: with a cold
    /// iCloud container the file watcher otherwise only pulls each record down
    /// when it is first read, so guides/places/etc. can appear empty until every
    /// file lands. This kicks all of them at once. The directory walk is
    /// filesystem I/O over a possibly-syncing iCloud root, so it hops to a
    /// background queue rather than running on the caller. Never throws.
    public func prefetchAllSidecarDownloads() async {
        await withCheckedContinuation { [self] continuation in
            DispatchQueue.global(qos: .utility).async {
                self.sidecars.prefetchAllDownloads()
                continuation.resume()
            }
        }
    }

    public func sidecar(at key: SidecarKey) throws -> SidecarEnvelope? {
        try sidecars.read(key)
    }

    // MARK: - Field-instance API (§7.3)
    //
    // Every cell is keyed by a per-instance UUID and carries an inner
    // value object { field, type, value, createdAt } per §5.2. A contact
    // or event may carry zero-to-many instances of any type.
    //
    // Each mutation below is a raw read-modify-write of the whole
    // `[String: SidecarCell]` map — change the ONE cell being written and
    // write the map back — so cells this build cannot decode ride along
    // untouched. Never rebuild the envelope from the decoded field list; see
    // the contract [^1].
    // [^1]: [Sidecar forward-compatibility contract](../../docs/sidecar-compatibility.md)

    /// Adds a new field instance. Mints a UUID, writes a cell whose inner
    /// value object is { field, type, value, createdAt }. Returns the
    /// minted UUID. `createdAt` defaults to now; callers may back- or
    /// forward-date it (notes surface it as the user-editable note date).
    /// The cell's `modifiedAt` stamp is always the actual write time.
    @discardableResult
    public func addField(
        at key: SidecarKey,
        field: String,
        type: SidecarFieldType,
        value: JSONValue,
        createdAt: Date = Date()
    ) throws -> UUID {
        try SidecarField.validate(value: value, against: type)
        let storedValue = SidecarField.storableValue(value, for: type)
        return try withKeyLocked(key) { ctx in
            let existing = try ctx.read()
            let id = UUID()
            let now = Date()
            let inner = SidecarField.makeInnerValue(
                field: field,
                type: type,
                value: storedValue,
                createdAt: createdAt
            )
            let cell = SidecarCell(value: inner, modifiedAt: now, modifiedBy: deviceID)
            var fields = existing?.fields ?? [:]
            fields[id.uuidString] = cell
            let envelope = SidecarEnvelope(
                schemaVersion: 1,
                entityID: existing?.entityID ?? key.id,
                fields: fields
            )
            try ctx.write(envelope)
            return id
        }
    }

    /// Mutates an existing field instance's caller-supplied name and/or
    /// value. Reads the existing cell to recover the immutable `type`;
    /// throws `typeValueMismatch` if the new value doesn't match. Bumps
    /// `modifiedAt`/`modifiedBy` and clears `deletedAt` (undelete: writing
    /// to a soft-deleted cell brings it back as live). A non-nil `createdAt`
    /// re-stamps the inner `createdAt` (the user-editable date on notes);
    /// nil preserves the existing stamp. Silent no-op if the cell is
    /// missing.
    public func setField(
        at key: SidecarKey,
        id: UUID,
        field: String,
        value: JSONValue,
        createdAt: Date? = nil
    ) throws {
        try withKeyLocked(key) { ctx in
            guard let existing = try ctx.read(),
                  let existingCell = existing.fields[id.uuidString]
            else { return }
            guard let type = SidecarField.type(of: existingCell) else { return }
            try SidecarField.validate(value: value, against: type)
            let storedValue = SidecarField.storableValue(value, for: type)

            guard let inner = SidecarField.makeInnerValueForEdit(
                existingCell: existingCell,
                newField: field,
                newValue: storedValue,
                newCreatedAt: createdAt
            ) else { return }

            let cell = SidecarCell(
                value: inner,
                modifiedAt: Date(),
                modifiedBy: deviceID,
                deletedAt: nil
            )
            var fields = existing.fields
            fields[id.uuidString] = cell
            let envelope = SidecarEnvelope(
                schemaVersion: 1,
                entityID: existing.entityID,
                fields: fields
            )
            try ctx.write(envelope)
        }
    }

    /// Soft-deletes a field instance by setting cell `deletedAt = now`,
    /// bumping `modifiedAt`/`modifiedBy`. The inner value object is
    /// preserved as a record of what was deleted. Silent no-op if the
    /// cell is missing or already soft-deleted.
    public func deleteField(at key: SidecarKey, id: UUID) throws {
        try withKeyLocked(key) { ctx in
            guard let existing = try ctx.read(),
                  let existingCell = existing.fields[id.uuidString]
            else { return }
            if existingCell.deletedAt != nil { return }

            let now = Date()
            let cell = SidecarCell(
                value: existingCell.value,
                modifiedAt: now,
                modifiedBy: deviceID,
                deletedAt: now
            )
            var fields = existing.fields
            fields[id.uuidString] = cell
            let envelope = SidecarEnvelope(
                schemaVersion: 1,
                entityID: existing.entityID,
                fields: fields
            )
            try ctx.write(envelope)
        }
    }

    /// Returns one decoded field by id, or nil if the cell is missing or
    /// has an unknown/malformed `type`. Soft-deleted fields are returned
    /// (callers filter on `deletedAt`).
    public func field(at key: SidecarKey, id: UUID) throws -> SidecarField? {
        guard let envelope = try sidecars.read(key),
              let cell = envelope.fields[id.uuidString]
        else { return nil }
        return SidecarField.decode(id: id, from: cell)
    }

    /// Returns every decoded field in the entity's sidecar, in unspecified
    /// order. Soft-deleted fields are returned. Cells whose `type` is unknown
    /// to this build are omitted FROM THIS LIST only; the raw cell stays in the
    /// envelope. Callers that persist MUST NOT rebuild the envelope from this
    /// list — see the contract [^2].
    /// [^2]: [Sidecar forward-compatibility contract](../../docs/sidecar-compatibility.md)
    public func fields(at key: SidecarKey) throws -> [SidecarField] {
        guard let envelope = try sidecars.read(key) else { return [] }
        var result: [SidecarField] = []
        result.reserveCapacity(envelope.fields.count)
        for (rawID, cell) in envelope.fields {
            // Mail activity and highlighted-email cells have their own decode
            // paths (`mailActivities(at:)`, `highlightedEmails(at:)`); one
            // never surfaces as a field.
            guard !MailActivity.isCellKey(rawID),
                  !HighlightedEmail.isCellKey(rawID),
                  let id = UUID(uuidString: rawID)
            else { continue }
            if let decoded = SidecarField.decode(id: id, from: cell) {
                result.append(decoded)
            }
        }
        return result
    }

    // MARK: - Blob field API (`.blob`)
    //
    // A `.blob` field is a SINGLE-SLOT pointer (by field name) to a binary
    // `.dat` payload living beside the envelope. `setBlobField` writes the
    // bytes, upserts the pointer cell, and deletes any superseded `.dat`
    // (the orphan sweep is the cross-device backstop; delete-on-overwrite is
    // the same-device fast path). A FRESH blobId is minted per write so a new
    // snapshot never collides with an in-flight older `.dat` mid-sync.
    //
    // Contact photo fields keep every file instead: see GuessWhoSync+ContactPhotos.

    /// Async overload of `setBlobField(at:field:data:contentType:)` that hops
    /// the write to a background queue: it writes the full payload (photos run
    /// to megabytes) to the `.dat` under coordination, and read-modify-writes
    /// the envelope — none of which belongs on the
    /// caller's actor / main thread. Same continuation pattern as the async
    /// read overloads.
    @discardableResult
    public func setBlobField(
        at key: SidecarKey,
        field: String,
        data: Data,
        contentType: String,
        photoCrop: ContactPhotoCrop? = nil,
        systemPhotoDigest: String? = nil,
        expectation: BlobFieldExpectation? = nil
    ) async throws -> String {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result: String = try self.setBlobField(
                        at: key, field: field, data: data, contentType: contentType, photoCrop: photoCrop,
                        systemPhotoDigest: systemPhotoDigest, expectation: expectation
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Upsert a single-slot `.blob` field named `field` on `key`, storing
    /// `data` as a fresh `.dat` and pointing the field at it. If a live `.blob`
    /// field with the same name already exists, its pointer is repointed to the
    /// new blobId and the OLD `.dat` is deleted (fast-path reclaim). Returns the
    /// new blobId. Throws `typeValueMismatch` if a same-named field of a
    /// different type already exists (a `.blob` slot can't overwrite a `.note`).
    ///
    /// A contact photo field never deletes: the superseded photo keeps a
    /// `contactPhoto` cell, and a new `profilePhoto` gets one in the same write.
    @discardableResult
    public func setBlobField(
        at key: SidecarKey,
        field: String,
        data: Data,
        contentType: String,
        photoCrop: ContactPhotoCrop? = nil,
        systemPhotoDigest: String? = nil,
        expectation: BlobFieldExpectation? = nil
    ) throws -> String {
        let newBlobId = UUID().uuidString.lowercased()
        let pointer = BlobPointer(
            blobId: newBlobId,
            contentType: contentType,
            byteCount: data.count,
            photoCrop: photoCrop,
            systemPhotoDigest: systemPhotoDigest
        ).jsonValue

        // Capture the superseded blobId (if any) to delete after the envelope
        // write commits the repoint.
        var supersededBlobId: String?
        let keepsSuperseded = ContactPhotoCells.fieldNames.contains(field)
        try withKeyLocked(key) { ctx in
            try checkExpectation(expectation, field: field, in: try ctx.read()?.fields ?? [:])
            // Write the bytes FIRST, but INSIDE the per-key lock (the only way to
            // reach `ctx.writeBlob`): the orphan sweep re-reads this key's
            // envelope under the same lock, so committing the `.dat` and the
            // pointer atomically w.r.t. the lock closes the window where a
            // concurrent sweep would see the fresh `.dat` on disk, find it
            // unreferenced (the repoint hasn't landed), and delete it as a false
            // orphan. Writing the `.dat` before the envelope means a mid-failure
            // leaves an orphan (swept later), never a dangling pointer.
            try ctx.writeBlob(data, blobId: newBlobId)

            let existing = try ctx.read()
            var fields = existing?.fields ?? [:]
            let now = Date()

            // Find a live same-named `.blob` cell to repoint (single slot). Each
            // `contactPhoto` cell belongs to one photo, so it is never a slot.
            let slot = fields.first { (_, cell) in
                field != ContactsRepository.contactPhotoFieldName
                    && cell.deletedAt == nil
                    && SidecarField.type(of: cell) == .blob
                    && {
                        if case .object(let inner) = cell.value,
                           case .string(let name) = inner[SidecarField.innerFieldKey] ?? .null {
                            return name == field
                        }
                        return false
                    }()
            }

            if let (slotID, slotCell) = slot {
                // Repoint the existing slot, preserving its type/createdAt.
                if case .object(let inner) = slotCell.value,
                   case .object(let oldPointer) = inner[SidecarField.innerValueKey] ?? .null,
                   case .string(let oldBlobId) = oldPointer[BlobPointer.blobIdKey] ?? .null,
                   oldBlobId != newBlobId {
                    if keepsSuperseded {
                        ContactPhotoCells.addLibraryCell(blobID: oldBlobId, value: .object(oldPointer),
                                                         createdAt: slotCell.modifiedAt, stamp: slotCell.modifiedAt,
                                                         deviceID: deviceID, to: &fields)
                    } else {
                        supersededBlobId = oldBlobId
                    }
                }
                guard let newInner = SidecarField.makeInnerValueForEdit(
                    existingCell: slotCell,
                    newField: field,
                    newValue: pointer
                ) else { return }
                fields[slotID] = SidecarCell(
                    value: newInner,
                    modifiedAt: now,
                    modifiedBy: deviceID,
                    deletedAt: nil
                )
            } else {
                // No existing slot — but a same-named field of ANOTHER type is
                // a caller error (a `.blob` slot can't silently replace it).
                let conflicting = fields.contains { (_, cell) in
                    cell.deletedAt == nil
                        && SidecarField.type(of: cell) != .blob
                        && {
                            if case .object(let inner) = cell.value,
                               case .string(let name) = inner[SidecarField.innerFieldKey] ?? .null {
                                return name == field
                            }
                            return false
                        }()
                }
                if conflicting {
                    throw SidecarStoreError.typeValueMismatch(expected: .blob, got: pointer)
                }
                // A stable cell makes simultaneous first photo edits converge.
                let id: String
                switch field {
                case ContactsRepository.profilePhotoFieldName: id = ContactPhotoCells.profileCellID
                case ContactsRepository.contactPhotoFieldName: id = newBlobId.uppercased()
                default: id = UUID().uuidString
                }
                let inner = SidecarField.makeInnerValue(
                    field: field,
                    type: .blob,
                    value: pointer,
                    createdAt: now
                )
                fields[id] = SidecarCell(value: inner, modifiedAt: now, modifiedBy: deviceID)
            }
            if field == ContactsRepository.profilePhotoFieldName {
                ContactPhotoCells.addLibraryCell(blobID: newBlobId, value: pointer, createdAt: now, stamp: now,
                                                 deviceID: deviceID, to: &fields)
            }

            let envelope = SidecarEnvelope(
                schemaVersion: 1,
                entityID: existing?.entityID ?? key.id,
                fields: fields
            )
            try ctx.write(envelope)

            // Delete-on-overwrite fast path, INSIDE the lock: drop the superseded
            // `.dat` atomically with the repoint so a concurrent reader holding
            // this same per-key lock never captures a pointer to a blobId about
            // to be deleted out from under its `readBlob` (the read↔overwrite
            // race). A failure is non-fatal and not propagated — the orphan sweep
            // reclaims it later.
            if let supersededBlobId {
                try? ctx.deleteBlob(blobId: supersededBlobId)
            }
        }

        return newBlobId
    }

    /// A photo commit must still target the original its editor read.
    func checkExpectation(_ expectation: BlobFieldExpectation?, field: String,
                          in fields: [String: SidecarCell]) throws {
        guard let expectation else { return }
        let current = fields.values.first { cell in
            guard cell.deletedAt == nil,
                  case .object(let inner) = cell.value,
                  inner[SidecarField.innerFieldKey] == .string(field) else { return false }
            // A photo deleted elsewhere is no longer current, whatever the slot says.
            if let value = inner[SidecarField.innerValueKey],
               let blobID = BlobPointer.referencedBlobId(from: value),
               ContactPhotoCells.isDeleted(blobID: blobID, in: fields) {
                return false
            }
            return true
        }
        switch expectation {
        case .absent:
            guard current == nil else { throw ContactPhotoEditError.photoChanged }
        case .matching(let blobID):
            guard let current, case .object(let inner) = current.value,
                  let value = inner[SidecarField.innerValueKey],
                  BlobPointer.referencedBlobId(from: value) == blobID else {
                throw ContactPhotoEditError.photoChanged
            }
        }
    }

    /// Read the bytes a single-slot `.blob` field named `field` on `key`
    /// points at, or nil when there is no such live field OR its `.dat` is not
    /// materialized on this device yet (a missing/pending payload is benign).
    ///
    /// The envelope-pointer read and the blob-bytes read run under the per-key
    /// lock TOGETHER: a concurrent `setBlobField` overwrite deletes the
    /// superseded `.dat` under that same lock, so holding it here makes
    /// capture+read atomic against the overwrite. Without it, a reader could
    /// capture the old pointer and then have `readBlob` miss the `.dat` the
    /// overwrite deleted in between (the read↔overwrite race).
    public func blobFieldData(at key: SidecarKey, field: String) throws -> Data? {
        try withKeyLocked(key) { ctx in
            guard let envelope = try ctx.read() else { return nil }
            for (rawID, cell) in envelope.fields {
                guard cell.deletedAt == nil,
                      let id = UUID(uuidString: rawID),
                      let decoded = SidecarField.decode(id: id, from: cell),
                      decoded.type == .blob,
                      decoded.field == field,
                      let pointer = BlobPointer(from: decoded.value)
                else { continue }
                return try ctx.readBlob(blobId: pointer.blobId)
            }
            return nil
        }
    }

    /// Reads the original bytes and crop under one lock, so they always belong together.
    /// A file with a placeholder here throws `.notYetDownloaded`, and one with no
    /// placeholder either throws `MissingProfilePhotoFileError`.
    func profilePhoto(at key: SidecarKey) throws -> (photo: ContactPhoto, pointer: BlobPointer, modifiedAt: Date)? {
        try withKeyLocked(key) { ctx in
            guard let envelope = try ctx.read() else { return nil }
            for (rawID, cell) in envelope.fields {
                guard let id = UUID(uuidString: rawID), cell.deletedAt == nil,
                      let field = SidecarField.decode(id: id, from: cell),
                      field.field == ContactsRepository.profilePhotoFieldName, field.type == .blob,
                      let pointer = BlobPointer(from: field.value),
                      !ContactPhotoCells.isDeleted(blobID: pointer.blobId, in: envelope.fields) else { continue }
                let stored: Data?
                do {
                    stored = try readPhotoFile(blobID: pointer.blobId, ctx: ctx)
                } catch SidecarBlobCryptoError.cannotDecrypt {
                    throw UnreadableProfilePhotoError(pointer: pointer, modifiedAt: field.modifiedAt)
                }
                guard let data = stored else {
                    if try ctx.blobPresence(blobId: pointer.blobId) == .missing {
                        throw MissingProfilePhotoFileError(pointer: pointer, modifiedAt: field.modifiedAt)
                    }
                    throw SidecarStoreError.notYetDownloaded(key)
                }
                var photo = ContactPhoto(data: data, kind: .fullSize, crop: pointer.photoCrop)
                photo.systemPhotoDigest = pointer.systemPhotoDigest
                photo.blobID = pointer.blobId
                photo.pointerRevision = "\(pointer.blobId)@\(SidecarISO8601.string(from: field.modifiedAt))"
                return (photo, pointer, field.modifiedAt)
            }
            return nil
        }
    }

    func removeProfilePhoto(at key: SidecarKey, replacingBlobID: String? = nil) throws {
        try withKeyLocked(key) { ctx in
            guard let envelope = try ctx.read() else { return }
            var fields = envelope.fields
            for (id, cell) in envelope.fields {
                guard cell.deletedAt == nil,
                      case .object(let inner) = cell.value,
                      inner[SidecarField.innerFieldKey] == .string(ContactsRepository.profilePhotoFieldName),
                      let value = inner[SidecarField.innerValueKey] else { continue }
                if let replacingBlobID, BlobPointer.referencedBlobId(from: value) != replacingBlobID {
                    throw ContactPhotoEditError.photoChanged
                }
                let now = Date()
                // No longer current, but still on the contact.
                if let blobID = BlobPointer.referencedBlobId(from: value) {
                    ContactPhotoCells.addLibraryCell(blobID: blobID, value: value, createdAt: cell.modifiedAt,
                                                     stamp: cell.modifiedAt, deviceID: deviceID, to: &fields)
                }
                fields[id] = SidecarCell(value: cell.value, modifiedAt: now,
                                        modifiedBy: deviceID, deletedAt: now)
            }
            try ctx.write(SidecarEnvelope(schemaVersion: envelope.schemaVersion, entityID: envelope.entityID, fields: fields))
        }
    }

    // MARK: - Orphan blob sweep
    //
    // The envelope merge is whole-cell LWW, so a cross-device race — two
    // devices each write a DIFFERENT file into the same single-slot `.blob`
    // field — keeps one cell and silently drops the loser's pointer, leaving the
    // loser's `.dat` on disk unreferenced. Delete-on-overwrite (in setBlobField)
    // is the same-device fast path; this reference-counting sweep is the
    // cross-device backstop.

    /// Delete every `.dat` whose blobId is referenced by NO live (non-soft-
    /// deleted) `.blob` field across ALL keys.
    ///
    /// Conservative by construction: the referenced-blob set is built from
    /// every readable envelope. If ANY envelope read fails this pass (e.g. a
    /// not-yet-downloaded `.json`), a referenced blob might hide in that
    /// unreadable envelope, so NO deletions happen — `deletionSkipped` is true
    /// and the next pass retries once envelopes are readable. A blob whose
    /// envelope IS readable but whose `.dat` simply hasn't downloaded is
    /// "pending," not orphan, and is never deleted (it isn't on disk to list,
    /// and its pointer keeps it referenced).
    @discardableResult
    public func sweepOrphanBlobs() throws -> BlobSweepReport {
        let keys = try sidecars.allKeys()

        // 1. Build the GLOBAL set of referenced blobIds from every readable
        //    envelope. Track read failures — any failure makes the set
        //    potentially incomplete.
        var referenced = Set<String>()
        var skippedReasons: [String] = []
        var anyEnvelopeUnreadable = false
        for key in keys {
            do {
                guard let envelope = try sidecars.read(key) else { continue }
                for (_, cell) in envelope.fields {
                    guard cell.deletedAt == nil,
                          SidecarField.type(of: cell) == .blob,
                          case .object(let inner) = cell.value,
                          // Lenient: protect a `.dat` whenever ANY live cell
                          // names its blobId, even if the rest of the pointer
                          // is malformed — never sweep a still-referenced blob.
                          let blobId = BlobPointer.referencedBlobId(from: inner[SidecarField.innerValueKey] ?? .null)
                    else { continue }
                    referenced.insert(blobId)
                }
            } catch {
                anyEnvelopeUnreadable = true
                skippedReasons.append("envelope read failed for \(key.kind)/\(key.id): \(error)")
            }
        }

        // 2. If the reference set is incomplete, do NOT delete anything — a
        //    live pointer could be in an envelope we couldn't read.
        guard !anyEnvelopeUnreadable else {
            return BlobSweepReport(deleted: [], deletionSkipped: true, skippedReasons: skippedReasons)
        }

        // 3. Reference set is authoritative. For each key, list its `.dat`s and
        //    delete any whose blobId is unreferenced. A blob-listing failure
        //    for one key skips that key only (the others still sweep).
        //
        //    The list + per-blob decision + delete run under the key's sidecar
        //    lock, and the key's envelope is RE-READ inside the lock, so a
        //    concurrent setBlobField that landed since the snapshot isn't
        //    clobbered as a false orphan: a blob is deleted only when
        //    unreferenced by BOTH the global snapshot set AND the key's fresh
        //    envelope. (A `.dat` is only ever written under the key whose
        //    envelope references it — blobIds are minted fresh per write — so
        //    the fresh same-key envelope is the authority for newly-arrived
        //    pointers.)
        var deleted: [BlobSweepReport.Deleted] = []
        for key in keys {
            do {
                let perKeyDeleted = try withKeyLocked(key) { ctx -> [BlobSweepReport.Deleted] in
                    let onDisk = try ctx.blobIds()
                    // Fresh live blobIds referenced by THIS key's current envelope.
                    var liveHere = Set<String>()
                    if let envelope = try ctx.read() {
                        for (_, cell) in envelope.fields {
                            guard cell.deletedAt == nil,
                                  SidecarField.type(of: cell) == .blob,
                                  case .object(let inner) = cell.value,
                                  // Lenient blobId (see the global harvest above).
                                  let blobId = BlobPointer.referencedBlobId(from: inner[SidecarField.innerValueKey] ?? .null)
                            else { continue }
                            liveHere.insert(blobId)
                        }
                    }
                    var localDeleted: [BlobSweepReport.Deleted] = []
                    for blobId in onDisk where !referenced.contains(blobId) && !liveHere.contains(blobId) {
                        try ctx.deleteBlob(blobId: blobId)
                        localDeleted.append(BlobSweepReport.Deleted(key: ctx.key, blobId: blobId))
                    }
                    return localDeleted
                }
                deleted.append(contentsOf: perKeyDeleted)
            } catch {
                skippedReasons.append("blob sweep failed for \(key.kind)/\(key.id): \(error)")
                continue
            }
        }

        return BlobSweepReport(deleted: deleted, deletionSkipped: false, skippedReasons: skippedReasons)
    }

    // MARK: - Link API (§13)

    /// Creates a link between two entities. Writes one envelope and
    /// returns the minted Link. Never dedups — multiple links between
    /// the same endpoints are allowed.
    /// Note: a same-key (self) link would be counted twice by `linkCounts(ofKind:)` — once per endpoint.
    @discardableResult
    public func addLink(from a: SidecarKey, to b: SidecarKey, note: String) throws -> Link {
        try addLink(endpoints: [a, b], note: note)
    }

    /// Creates a link across two-or-more entities, writing ONE envelope and
    /// returning the minted Link. `endpoints[0]`/`[1]` become `endpointA`/
    /// `endpointB`; anything past the second fills `additionalEndpoints`. The
    /// caller is responsible for any dedup / source-exclusion it wants — this
    /// primitive stores exactly the endpoints it is handed (so a self-link and
    /// duplicate-participant links are both possible), mirroring the
    /// "never dedups" contract of the binary form. A binary call writes NO
    /// `additionalEndpoints` cell, so its envelope is byte-identical to the
    /// pre-feature format.
    @discardableResult
    public func addLink(endpoints: [SidecarKey], note: String) throws -> Link {
        guard endpoints.count >= 2 else { throw EmptyLinkSelectionError() }
        let a = endpoints[0]
        let b = endpoints[1]
        let additionalEndpoints = Array(endpoints.dropFirst(2))

        let id = UUID()
        let key = SidecarKey(kind: .link, id: id.uuidString)
        let now = Date()
        // createdAt is stored as a millisecond-precision ISO8601 string.
        // Round-trip `now` through that string so the returned Link's createdAt
        // matches what link(id:) reads back.
        let createdAtStored = SidecarISO8601.date(from: SidecarISO8601.string(from: now)) ?? now
        var fields: [String: SidecarCell] = [
            Link.endpointAKey: SidecarCell(value: Link.encodeEndpoint(a), modifiedAt: now, modifiedBy: deviceID),
            Link.endpointBKey: SidecarCell(value: Link.encodeEndpoint(b), modifiedAt: now, modifiedBy: deviceID),
            Link.noteKey: SidecarCell(value: .string(note), modifiedAt: now, modifiedBy: deviceID),
            Link.createdAtKey: SidecarCell(
                value: .string(SidecarISO8601.string(from: createdAtStored)),
                modifiedAt: now,
                modifiedBy: deviceID
            ),
        ]
        // Only write the additionalEndpoints cell for a genuinely multi-endpoint
        // link, so binary links stay byte-identical to the old format.
        if !additionalEndpoints.isEmpty {
            fields[Link.additionalEndpointsKey] = SidecarCell(
                value: Link.encodeAdditionalEndpoints(additionalEndpoints),
                modifiedAt: now,
                modifiedBy: deviceID
            )
        }
        let envelope = SidecarEnvelope(schemaVersion: 1, entityID: key.id, fields: fields)
        try withKeyLocked(key) { ctx in
            try ctx.write(envelope)
        }
        return Link(
            id: id,
            endpointA: a,
            endpointB: b,
            note: note,
            createdAt: createdAtStored,
            modifiedAt: now,
            modifiedBy: deviceID,
            additionalEndpoints: additionalEndpoints
        )
    }

    /// Mutates the note on an existing link. If the link is soft-deleted,
    /// also clears the deletedAt cell (undelete: writes deletedAt cell
    /// with value: null alongside the note write). Silent no-op if the
    /// envelope is missing.
    public func setLinkNote(id: UUID, note: String) throws {
        let key = SidecarKey(kind: .link, id: id.uuidString)
        try withKeyLocked(key) { ctx in
            guard let existing = try ctx.read() else { return }
            let now = Date()
            var fields = existing.fields
            fields[Link.noteKey] = SidecarCell(
                value: .string(note),
                modifiedAt: now,
                modifiedBy: deviceID
            )
            // Undelete: write deletedAt cell with value: null so LWW recognises
            // this as a fresh live-state write.
            if fields[Link.deletedAtKey] != nil {
                fields[Link.deletedAtKey] = SidecarCell(
                    value: .null,
                    modifiedAt: now,
                    modifiedBy: deviceID
                )
            }
            try ctx.write(
                SidecarEnvelope(schemaVersion: 1, entityID: existing.entityID, fields: fields)
            )
        }
    }

    /// Soft-deletes the link by writing the deletedAt cell with an ISO8601
    /// timestamp value. All other cells are preserved so a future
    /// setLinkNote can undelete without losing the note. Silent no-op if
    /// the link is missing or already soft-deleted.
    public func removeLink(id: UUID) throws {
        let key = SidecarKey(kind: .link, id: id.uuidString)
        try withKeyLocked(key) { ctx in
            guard let existing = try ctx.read() else { return }
            // Already soft-deleted: silent no-op (no stamp churn).
            if let cell = existing.fields[Link.deletedAtKey], case .string = cell.value {
                return
            }
            let now = Date()
            var fields = existing.fields
            fields[Link.deletedAtKey] = SidecarCell(
                value: .string(SidecarISO8601.string(from: now)),
                modifiedAt: now,
                modifiedBy: deviceID
            )
            try ctx.write(
                SidecarEnvelope(schemaVersion: 1, entityID: existing.entityID, fields: fields)
            )
        }
    }

    /// Returns a single link by id, or nil if the envelope is missing or
    /// malformed. Soft-deleted links are returned; callers filter.
    public func link(id: UUID) throws -> Link? {
        let key = SidecarKey(kind: .link, id: id.uuidString)
        guard let envelope = try sidecars.read(key) else { return nil }
        return Link(from: envelope)
    }

    /// Returns every link whose endpointA or endpointB equals `key`.
    /// Soft-deleted links are returned. The first read in a generation builds
    /// the O(N links) endpoint index; later endpoint reads are O(1).
    public func links(at endpoint: SidecarKey) throws -> [Link] {
        try linkCorpusSnapshot().linksByEndpoint[endpoint] ?? []
    }

    /// Async overload of `links(at:)` that hops a cache miss to a background
    /// queue: the miss walks EVERY link sidecar (a coordinated read + decode
    /// per file), so it must not block the caller's actor / main thread. Cache
    /// hits keep the same hop for a stable async API. Same continuation pattern
    /// as `recentEvents(matchingEmails:)` in the Events extension.
    public func links(at endpoint: SidecarKey) async throws -> [Link] {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result: [Link] = try self.links(at: endpoint)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Every distinct endpoint of `kind` that participates in at least one
    /// live (non-soft-deleted) link. This is the bulk form of `links(at:)` for
    /// list filters: one O(N links) pass can identify all linked contacts,
    /// events, or places without performing an O(N endpoints × N links) scan.
    public func linkedEndpoints(ofKind kind: SidecarKind) throws -> Set<SidecarKey> {
        try linkEndpointProjection(ofKind: kind).endpoints
    }

    /// Async overload of `linkedEndpoints(ofKind:)`; the complete link scan
    /// runs on a background queue so a list reload never blocks its actor.
    public func linkedEndpoints(ofKind kind: SidecarKind) async throws -> Set<SidecarKey> {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.linkedEndpoints(ofKind: kind)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// For every distinct endpoint of `kind`, the number of live
    /// (non-soft-deleted) links that endpoint participates in. Bulk form for
    /// list badges: one O(N links) pass tallies all counts, mirroring
    /// `linkedEndpoints(ofKind:)` but counting rather than collecting presence.
    /// Counts ALL links touching the endpoint regardless of the far endpoint's
    /// kind, consistent with the Linked filter.
    public func linkCounts(ofKind kind: SidecarKind) throws -> [SidecarKey: Int] {
        try linkEndpointProjection(ofKind: kind).counts
    }

    /// Async overload of `linkCounts(ofKind:)`; the complete link scan
    /// runs on a background queue so a list reload never blocks its actor.
    public func linkCounts(ofKind kind: SidecarKind) async throws -> [SidecarKey: Int] {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.linkCounts(ofKind: kind)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Computes linked-endpoint membership and per-endpoint counts together.
    /// Each link envelope is read and decoded exactly once. The accumulation is
    /// deliberately identical to the former separate methods: malformed and
    /// soft-deleted links are ignored, both endpoints are considered, and a
    /// same-key link increments that endpoint twice while membership remains a
    /// set.
    func linkEndpointProjection(ofKind kind: SidecarKind) throws -> LinkEndpointProjection {
        var projection = LinkEndpointProjection(endpoints: [], counts: [:])
        for link in try linkCorpusSnapshot().allLinks where link.deletedAt == nil {
            Self.accumulate(link, ofKind: kind, into: &projection)
        }
        return projection
    }

    /// Decode the link corpus once and index each valid link under each of its
    /// DISTINCT endpoints. Soft-deleted links stay in the snapshot because
    /// `links(at:)` has always returned tombstones; its repository callers apply
    /// their own live/far-kind filters. `link.endpoints` is deduplicated, so a
    /// self-link (or any duplicate participant) is indexed once per endpoint —
    /// so every participant sees the shared link exactly once, matching the
    /// former `endpointA == endpoint || endpointB == endpoint` append behavior
    /// and generalizing it to additional endpoints.
    private func linkCorpusSnapshot() throws -> LinkCorpusSnapshot {
        try linkCorpusCache.value { [self] in
            var snapshot = LinkCorpusSnapshot(allLinks: [], linksByEndpoint: [:])
            try walkSidecarCorpus(kinds: [.link]) { _, readResult in
                guard let envelope = try readResult.get(),
                      let link = Link(from: envelope) else { return }
                snapshot.allLinks.append(link)
                for endpoint in link.endpoints {
                    snapshot.linksByEndpoint[endpoint, default: []].append(link)
                }
            }
            return snapshot
        }
    }

    /// Async overload used by scoped repository refreshes after a link change.
    func linkEndpointProjection(ofKind kind: SidecarKind) async throws -> LinkEndpointProjection {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.linkEndpointProjection(ofKind: kind)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Fused wholesale projection for `ContactsRepository.reload()` and its
    /// full sidecar refresh fallback. `allKeys()` runs once; contact envelopes
    /// feed timestamps and each contact's current photo cell, and link envelopes
    /// feed BOTH link-derived values. `shouldStop` abandons the walk (see
    /// `walkSidecarCorpus`).
    func contactReloadProjection(
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) throws -> ContactReloadProjection {
        var timestamps: [String: ContactTimestamps] = [:]
        var photoCells = ContactPhotoCellProjection()
        var links = LinkEndpointProjection(endpoints: [], counts: [:])
        var groupKeys: [SidecarKey] = []
        var timestampsFailed = false
        var linksFailed = false

        try walkSidecarCorpus(
            reading: [.contact, .link],
            listing: [.contact, .link, .group],
            shouldStop: shouldStop
        ) { key, readResult in
            switch key.kind {
            case .contact:
                // The walk has already read and decoded this envelope, so photo
                // cells cost no extra I/O, and keep coming after a timestamp failure.
                do {
                    guard let envelope = try readResult.get() else { return }
                    if !timestampsFailed {
                        timestamps[key.id] = ContactTimestamps(from: envelope)
                    }
                    if let cell = ContactPhotoCells.current(in: envelope.fields) {
                        photoCells.current[key] = cell
                    }
                } catch {
                    // The old standalone timestamp walk threw and the repository
                    // replaced ONLY that cache with empty. Record the same
                    // per-projection failure while continuing the fused link walk.
                    timestampsFailed = true
                    timestamps = [:]
                    // A photo staleness check fails per contact, as reading each
                    // contact on its own would.
                    photoCells.unreadable[key] = error
                }
            case .link:
                guard !linksFailed else { return }
                do {
                    guard let envelope = try readResult.get(),
                          let link = Link(from: envelope),
                          link.deletedAt == nil else { return }
                    Self.accumulate(link, ofKind: .contact, into: &links)
                } catch {
                    // Both old link walks failed independently on this stable
                    // read error; discard both derived values but keep scanning
                    // contacts so a link failure cannot erase valid timestamps.
                    linksFailed = true
                    links = LinkEndpointProjection(endpoints: [], counts: [:])
                }
            case .group:
                groupKeys.append(key)
            default:
                return
            }
        }

        return ContactReloadProjection(
            timestamps: timestampsFailed ? nil : timestamps,
            links: linksFailed ? nil : links,
            groupKeys: groupKeys,
            photoCells: photoCells
        )
    }

    /// Async overload that keeps the single fused corpus walk off the caller's
    /// actor and the main thread.
    func contactReloadProjection(
        shouldStop: @escaping @Sendable () -> Bool = { false }
    ) async throws -> ContactReloadProjection {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.contactReloadProjection(shouldStop: shouldStop)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func accumulate(
        _ link: Link,
        ofKind kind: SidecarKind,
        into projection: inout LinkEndpointProjection
    ) {
        // Tally per RAW endpoint SLOT (not the deduplicated participant set) so
        // the documented legacy quirk holds: a same-key (self) link still counts
        // twice for that endpoint. A multi-participant link's endpoints are
        // distinct by construction, so each participant is still counted once.
        for endpoint in link.endpointSlots where endpoint.kind == kind {
            projection.endpoints.insert(endpoint)
            projection.counts[endpoint, default: 0] += 1
        }
    }

    // MARK: - Contact timestamp cells

    /// Upserts ONE named timestamp cell on the envelope at `key`, writing
    /// `now` as an ISO8601 string: read the existing envelope, replace just the
    /// targeted cell (other cells preserved), write back under the same
    /// `entityID`. If no envelope exists yet, mint one with `entityID = key.id`
    /// (the envelope-on-demand behavior `addField` uses for a first write).
    /// ADDITIVE and schema-stable: only the one timestamp cell changes.
    public func stampContactTimestamp(_ which: ContactTimestampKind, at key: SidecarKey, now: Date) throws {
        try stampContactTimestamps([which], at: key, now: now)
    }

    /// Atomically upserts the requested timestamp cells with the same value.
    /// Used when creating a contact so `createdAt`, `lastModified`, and
    /// `lastViewed` describe the same operation and require only one sidecar
    /// read/write.
    public func stampContactTimestamps(
        _ kinds: [ContactTimestampKind],
        at key: SidecarKey,
        now: Date
    ) throws {
        guard !kinds.isEmpty else { return }
        try withKeyLocked(key) { ctx in
            let existing = try ctx.read()
            var fields = existing?.fields ?? [:]
            for kind in kinds {
                fields[kind.cellKey] = SidecarCell(
                    value: .string(SidecarISO8601.string(from: now)),
                    modifiedAt: now,
                    modifiedBy: deviceID
                )
            }
            try ctx.write(
                SidecarEnvelope(
                    schemaVersion: 1,
                    entityID: existing?.entityID ?? key.id,
                    fields: fields
                )
            )
        }
    }

    /// Reads the timestamp cells off the envelope at `key`. Returns an
    /// all-nil `ContactTimestamps` when the envelope is missing or
    /// carries none of the cells — a pure read, never mints.
    public func contactTimestamps(at key: SidecarKey) throws -> ContactTimestamps {
        guard let envelope = try sidecars.read(key) else { return ContactTimestamps() }
        return ContactTimestamps(from: envelope)
    }

    /// Delta form used by `ContactsRepository` after a scoped file-watcher
    /// delivery. It reads only the named contact envelopes and hops the
    /// coordinated I/O off the caller's actor. Missing/deleted envelopes are
    /// represented by all-nil timestamps so the caller can clear stale cache
    /// values for that key.
    func contactTimestamps(at keys: Set<SidecarKey>) async throws -> [String: ContactTimestamps] {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    var result: [String: ContactTimestamps] = [:]
                    for key in keys where key.kind == .contact {
                        result[key.id] = try self.contactTimestamps(at: key)
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Bulk-reads the timestamps for EVERY contact sidecar, keyed by `key.id`
    /// (the lowercased GuessWho UUID). Reads only the `.contact` keys; an
    /// envelope that fails to read is skipped (no entry). O(N contacts).
    public func allContactTimestamps() throws -> [String: ContactTimestamps] {
        var result: [String: ContactTimestamps] = [:]
        try walkSidecarCorpus(kinds: [.contact]) { key, readResult in
            guard let envelope = try readResult.get() else { return }
            result[key.id] = ContactTimestamps(from: envelope)
        }
        return result
    }

    /// Async overload of `allContactTimestamps()` that hops the scan to a
    /// background queue: the read walks EVERY contact sidecar (one corpus claim
    /// for filesystem storage, then a serial decode), so it scales with total
    /// contact count and must not block the caller's actor / cooperative pool.
    /// Same continuation-hop pattern (and `self` capture rationale) as
    /// `links(at:)`.
    public func allContactTimestamps() async throws -> [String: ContactTimestamps] {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result: [String: ContactTimestamps] = try self.allContactTimestamps()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func reconcileSidecars() throws -> SidecarReconcileReport {
        try reconcileSidecars(candidateKeys: nil)
    }

    /// Reconcile unresolved versions only for `keys`. This is the watcher
    /// delta/metadata-flag path: each named key is still checked by the
    /// store's normal per-file conflict probe, while every key outside the
    /// proven scope avoids an `NSFileVersion` lookup entirely.
    public func reconcileSidecars(keys: Set<SidecarKey>) throws -> SidecarReconcileReport {
        try reconcileSidecars(candidateKeys: keys)
    }

    private func reconcileSidecars(
        candidateKeys: Set<SidecarKey>?
    ) throws -> SidecarReconcileReport {
        // A third-party SidecarStoreProtocol conformer with no concept of
        // multi-version conflicts has nothing to reconcile.
        guard let conflictStore = sidecars as? SidecarConflictReconciling else {
            return SidecarReconcileReport(fileOutcomes: [])
        }

        var stamped: [SidecarReconcileReport.FileOutcome] = []

        // Hold the per-key sidecarLock for the WHOLE resolver + write window
        // (resolver invocation through the store's merged-write). Otherwise a
        // concurrent setField on the same key would slip a write between the
        // store's read-versions and its merged-write and be silently clobbered.
        let keys: [SidecarKey]
        if let candidateKeys {
            // Stable ordering keeps report output deterministic even though
            // metadata-query and coalesced watcher scopes are sets.
            keys = candidateKeys.sorted {
                ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id)
            }
        } else {
            // Unknown scope deliberately retains the existing corpus-wide
            // probe and all of its fallback behavior.
            keys = try conflictStore.keysWithUnresolvedConflicts()
        }

        for key in keys {
            var reasons: [String] = []
            let outcome = try sidecarLocks.withLock(forKey: key) { () throws -> SidecarReconcileReport.FileOutcome? in
                try conflictStore.reconcileConflict(at: key) { currentBytes, conflictBytes in
                    var parseable: [SidecarEnvelope] = []
                    // §5.3 silent cell drops — sum across every parseable
                    // envelope going into the fold. Surface in skippedReasons
                    // so a peer shipping broken cells is observable.
                    var totalCellsDropped = 0
                    // EntityID guard: a parseable envelope whose entityID
                    // doesn't match the key's id is corrupt routing — it
                    // belongs to some other entity. Drop it from the fold
                    // and report; never let it propagate as the new ground
                    // truth at this key.
                    func ingest(_ env: SidecarEnvelope, label: String) {
                        guard env.entityID == key.id else {
                            reasons.append("\(label): entityID \(env.entityID) ≠ key \(key.id); dropped")
                            return
                        }
                        parseable.append(env)
                        totalCellsDropped += env.cellsDroppedOnDecode
                    }
                    if let currentBytes {
                        switch parseEnvelope(currentBytes) {
                        case .ok(let env):
                            ingest(env, label: "current")
                        case .skip(let reason):
                            reasons.append("current: \(reason)")
                        }
                    }
                    for bytes in conflictBytes {
                        switch parseEnvelope(bytes) {
                        case .ok(let env):
                            ingest(env, label: "conflict")
                        case .skip(let reason):
                            reasons.append(reason)
                        }
                    }
                    if totalCellsDropped > 0 {
                        reasons.append("dropped \(totalCellsDropped) malformed cell(s)")
                        // For every other kind a dropped cell is treated as
                        // absent and the fold proceeds. In the group hierarchy
                        // it could be a folder's deletion marker or a
                        // placement, and folding without it then marking the
                        // versions resolved would destroy the only copies. So
                        // refuse: a throwing resolver makes the store write
                        // nothing and keep every version, for repair.
                        switch key.kind {
                        case .group, .groupFolder:
                            throw GroupHierarchyError.lossyEnvelope(key)
                        case .contact, .event, .link, .guide, .place:
                            break
                        }
                    }

                    // Fold every parseable envelope into one merged result.
                    // If nothing parsed, write an empty envelope at this key
                    // so every device still converges to the same byte state.
                    guard var folded = parseable.first else {
                        return SidecarEnvelope(entityID: key.id, fields: [:])
                    }
                    for next in parseable.dropFirst() {
                        switch merge(folded, next) {
                        case .success(let combined):
                            folded = combined
                        case .failure(let err):
                            reasons.append("merge failed: \(err)")
                        }
                    }
                    return folded
                }
            }
            if let outcome {
                // `SidecarConflictReconciling` performs its merged write inside
                // the store, outside `KeyLockedContext.write`. It is the sole
                // envelope-write carve-out, so advance corpus generations here
                // before the reconciled result can be observed by a next read.
                invalidateCorpusCaches(ifAffectedBy: key)
                stamped.append(
                    SidecarReconcileReport.FileOutcome(
                        key: outcome.key,
                        versionsConsidered: outcome.versionsConsidered,
                        skippedReasons: outcome.skippedReasons + reasons
                    )
                )
            }
        }

        return SidecarReconcileReport(fileOutcomes: stamped)
    }

    /// Async overload of `reconcileSidecars()` that runs the coordinated
    /// iCloud file-version scan off the caller's actor. Production invokes
    /// this from `SidecarFileWatcher` on the main actor, so doing the blocking
    /// `NSFileCoordinator` work there would freeze UI while cloudd is busy.
    ///
    /// Keep this as a thin hop into the synchronous implementation: tests that
    /// script conflicts in `InMemorySidecarStore` and production's
    /// `NSFileVersion` path therefore exercise exactly the same merge code.
    @discardableResult
    public func reconcileSidecars() async throws -> SidecarReconcileReport {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result: SidecarReconcileReport = try self.reconcileSidecars()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Async scoped overload used by `SidecarFileWatcher`. It keeps the same
    /// background hop as the full reconcile while preserving the exact merge
    /// and reporting path of the synchronous implementation.
    @discardableResult
    public func reconcileSidecars(
        keys: Set<SidecarKey>
    ) async throws -> SidecarReconcileReport {
        try await withCheckedThrowingContinuation { [self] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result: SidecarReconcileReport = try self.reconcileSidecars(keys: keys)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func reconcileContactIdentities() async throws -> IdentityReconcileReport {
        var results: [ContactReconcileResult] = []
        var carriedUUIDs: Set<String> = []
        // Aggregate loser→winner mapping across every Case D in this pass so
        // we can rewrite each affected link envelope exactly once (§13.4).
        var loserToWinner: [String: String] = [:]
        // Per-contact list of losers, so we can attribute rewrittenLinkIDs
        // back to the contact whose Case D touched each link.
        var losersByLocalID: [String: [String]] = [:]

        for contact in try await contacts.fetchAll() {
            let result = try await reconcile(contact: contact)
            results.append(result)
            carriedUUIDs.formUnion(result.carriedUUIDs)
            for loser in result.losers {
                loserToWinner[loser] = result.winnerUUID
            }
            if !result.losers.isEmpty {
                losersByLocalID[result.report.localID, default: []].append(contentsOf: result.losers)
            }
        }

        // Run the link-endpoint rewrite once over the union of all losers from
        // every Case D in this pass — §13.4: "one envelope write per link,
        // even when both endpoints change."
        let rewrittenLinksByLoser = try rewriteLinkEndpoints(mapping: loserToWinner)

        // Attribute rewritten link IDs back to each contact's outcome. A link
        // touched by losers belonging to two different contacts appears in
        // both outcomes (§13.4).
        var outcomes: [IdentityReconcileReport.ContactOutcome] = []
        outcomes.reserveCapacity(results.count)
        for result in results {
            var rewritten: [UUID] = []
            var seen: Set<UUID> = []
            for loser in result.losers {
                guard let ids = rewrittenLinksByLoser[loser] else { continue }
                for id in ids where seen.insert(id).inserted {
                    rewritten.append(id)
                }
            }
            outcomes.append(result.report.with(rewrittenLinkIDs: rewritten))
        }

        let orphans = try sidecars.allKeys()
            .filter { $0.kind == .contact && !carriedUUIDs.contains($0.id) }
            .sorted { $0.id < $1.id }

        return IdentityReconcileReport(contactOutcomes: outcomes, orphanSidecars: orphans)
    }

    // Single-contact entry point for host apps wanting explicit per-contact
    // control. Orphan-sidecar detection is intentionally NOT performed here: it
    // needs the complete set of carried UUIDs across every contact to be
    // meaningful — use reconcileContactIdentities() when that's needed.
    //
    // Kept `internal`: reconcile is an invisible side effect of a sidecar
    // WRITE, not a public API. The package routes its resolve-or-mint primitive
    // (`ContactsRepository.resolveOrMint…`) through it on the first
    // note/link/favorite write; there is no read/open-path reconcile.
    // `@testable import GuessWhoSync` keeps the direct-call tests compiling.
    func reconcileContactIdentity(localID: String) async throws -> IdentityReconcileReport.ContactOutcome {
        guard let contact = try await contacts.fetch(localID: localID) else {
            throw ContactStoreError.contactNotFound(localID: localID)
        }
        let result = try await reconcile(contact: contact)
        // One Case-D worth of losers; run the rewrite pass scoped to those.
        var mapping: [String: String] = [:]
        for loser in result.losers { mapping[loser] = result.winnerUUID }
        let rewrittenByLoser = try rewriteLinkEndpoints(mapping: mapping)
        var rewritten: [UUID] = []
        var seen: Set<UUID> = []
        for loser in result.losers {
            guard let ids = rewrittenByLoser[loser] else { continue }
            for id in ids where seen.insert(id).inserted {
                rewritten.append(id)
            }
        }
        return result.report.with(rewrittenLinkIDs: rewritten)
    }

    private struct ContactReconcileResult {
        let report: IdentityReconcileReport.ContactOutcome
        let carriedUUIDs: [String]
        // §13.4 inputs: contact's Case-D winner (if any) and its losers.
        // Empty when the contact didn't hit Case D this pass.
        let winnerUUID: String
        let losers: [String]
    }

    private func reconcile(contact original: Contact) async throws -> ContactReconcileResult {
        var contact = original
        var uniqueValidUUIDs: [String] = []
        var seenUUIDs: Set<String> = []
        var hadDuplicateUUID = false
        var malformedURLs: [String] = []

        for url in contact.urlAddresses {
            guard url.value.hasPrefix(SidecarKey.guessWhoContactURLPrefix) else { continue }
            if let uuid = SidecarKey.parseGuessWhoContactURL(url.value) {
                if seenUUIDs.insert(uuid).inserted {
                    uniqueValidUUIDs.append(uuid)
                } else {
                    hadDuplicateUUID = true
                }
            } else {
                malformedURLs.append(url.value)
            }
        }

        // Collapse repeat occurrences of the SAME canonical UUID down to one URL entry,
        // so only DIFFERENT canonical UUIDs reach Case D's keep-smaller-delete-larger logic.
        if hadDuplicateUUID {
            var keptUUIDs: Set<String> = []
            contact.urlAddresses.removeAll { url in
                guard url.value.hasPrefix(SidecarKey.guessWhoContactURLPrefix),
                      let uuid = SidecarKey.parseGuessWhoContactURL(url.value)
                else { return false }
                return !keptUUIDs.insert(uuid).inserted
            }
        }

        switch uniqueValidUUIDs.count {
        case 0:
            return try await handleCaseA(contact: &contact, malformedURLs: malformedURLs)
        case 1 where malformedURLs.isEmpty && !hadDuplicateUUID:
            return ContactReconcileResult(
                report: IdentityReconcileReport.ContactOutcome(
                    localID: contact.localID,
                    assignedUUID: nil,
                    mergedLoserUUIDs: [],
                    removedMalformedURLs: [],
                    errors: []
                ),
                carriedUUIDs: uniqueValidUUIDs,
                winnerUUID: uniqueValidUUIDs[0],
                losers: []
            )
        case 1 where malformedURLs.isEmpty:
            // Duplicate URL entries collapsed; persist the trimmed contact, no other changes.
            Self.saveLog.notice("contact save requested", metadata: [
                "op": "reconcile-dedupe", "localID": .string(contact.localID),
            ])
            try await contacts.save(contact)
            return ContactReconcileResult(
                report: IdentityReconcileReport.ContactOutcome(
                    localID: contact.localID,
                    assignedUUID: nil,
                    mergedLoserUUIDs: [],
                    removedMalformedURLs: [],
                    errors: []
                ),
                carriedUUIDs: uniqueValidUUIDs,
                winnerUUID: uniqueValidUUIDs[0],
                losers: []
            )
        case 1:
            return try await handleCaseC(contact: &contact, validUUID: uniqueValidUUIDs[0], malformedURLs: malformedURLs)
        default:
            return try await handleCaseD(contact: &contact, validUUIDs: uniqueValidUUIDs, malformedURLs: malformedURLs)
        }
    }

    private func handleCaseA(
        contact: inout Contact,
        malformedURLs: [String]
    ) async throws -> ContactReconcileResult {
        contact.urlAddresses.removeAll { url in
            url.value.hasPrefix(SidecarKey.guessWhoContactURLPrefix)
                && SidecarKey.parseGuessWhoContactURL(url.value) == nil
        }
        // Deterministic mint (plans/cli-mcp.md Revision 2): derived from the
        // contact's localID + personFirstName, so the CLI/MCP wire can hand out
        // the same value BEFORE the mint and it stays the contact's id after.
        // Cross-device divergence is unchanged from random minting (localIDs
        // differ per device) and still converges via Case D.
        let newUUID = contact.deterministicGuessWhoID
        contact.urlAddresses.append(
            LabeledValue(label: "GuessWho", value: SidecarKey.guessWhoContactURLPrefix + newUUID)
        )
        Self.saveLog.notice("contact save requested", metadata: [
            "op": "reconcile-caseA-mint", "localID": .string(contact.localID),
        ])
        try await contacts.save(contact)

        return ContactReconcileResult(
            report: IdentityReconcileReport.ContactOutcome(
                localID: contact.localID,
                assignedUUID: newUUID,
                mergedLoserUUIDs: [],
                removedMalformedURLs: malformedURLs,
                errors: []
            ),
            carriedUUIDs: [newUUID],
            winnerUUID: newUUID,
            losers: []
        )
    }

    private func handleCaseC(
        contact: inout Contact,
        validUUID: String,
        malformedURLs: [String]
    ) async throws -> ContactReconcileResult {
        contact.urlAddresses.removeAll { url in
            url.value.hasPrefix(SidecarKey.guessWhoContactURLPrefix)
                && SidecarKey.parseGuessWhoContactURL(url.value) == nil
        }
        Self.saveLog.notice("contact save requested", metadata: [
            "op": "reconcile-caseC", "localID": .string(contact.localID),
        ])
        try await contacts.save(contact)

        return ContactReconcileResult(
            report: IdentityReconcileReport.ContactOutcome(
                localID: contact.localID,
                assignedUUID: nil,
                mergedLoserUUIDs: [],
                removedMalformedURLs: malformedURLs,
                errors: []
            ),
            carriedUUIDs: [validUUID],
            winnerUUID: validUUID,
            losers: []
        )
    }

    private func handleCaseD(
        contact: inout Contact,
        validUUIDs: [String],
        malformedURLs: [String]
    ) async throws -> ContactReconcileResult {
        let sortedUUIDs = validUUIDs.sorted()
        let winner = sortedUUIDs[0]
        let losers = Array(sortedUUIDs.dropFirst())

        let winnerKey = SidecarKey(kind: .contact, id: winner)

        // Acquire per-key sidecar locks for the winner and every loser in
        // deterministic sorted UUID order — otherwise a concurrent setField
        // could land on a loser between our read and delete and be silently
        // lost. Sorted-order acquisition is the deadlock-avoidance contract
        // shared with setField/deleteField (which only ever take one lock) and
        // with other reconcile passes.
        var mergedLoserUUIDs: [String] = []
        var errors: [String] = []
        let merged = try withCaseDLocks(uuidsInSortedOrder: sortedUUIDs) { () throws -> SidecarEnvelope in
            var folded = ContactPhotoCells.keepingCurrentPhotos(
                of: try sidecars.read(winnerKey) ?? SidecarEnvelope(entityID: winner, fields: [:]),
                deviceID: deviceID)

            for loser in losers {
                let loserKey = SidecarKey(kind: .contact, id: loser)
                // Like an envelope that hasn't downloaded, a loser's file that
                // hasn't stops the merge before any write. Nothing is destroyed. This
                // only runs again while the cached contact has no GuessWho ID.
                let pending = try sidecars.pendingBlobIds(for: loserKey)
                guard pending.isEmpty else {
                    Self.saveLog.notice("contact identity merge waiting on undownloaded files", metadata: [
                        "winner": .string(winner), "loser": .string(loser),
                        "pendingFiles": .stringConvertible(pending.count),
                    ])
                    throw SidecarStoreError.notYetDownloaded(loserKey)
                }
                guard let loserEnvelope = try sidecars.read(loserKey) else { continue }
                let rebased = ContactPhotoCells.keepingCurrentPhotos(of: SidecarEnvelope(
                    schemaVersion: loserEnvelope.schemaVersion,
                    entityID: winner,
                    fields: loserEnvelope.fields
                ), deviceID: deviceID)
                switch merge(folded, rebased) {
                case .success(let next):
                    folded = next
                    mergedLoserUUIDs.append(loser)
                case .failure(let err):
                    errors.append("merge failed for loser \(loser): \(err)")
                }
            }

            // A file's name includes its key, and deleting the loser deletes the
            // loser's files. Move them first, so the winner's cells can find them. On
            // failure they go back, where the loser's cells still name them.
            var moved: [(blobId: String, loser: SidecarKey)] = []
            do {
                for loser in losers {
                    let loserKey = SidecarKey(kind: .contact, id: loser)
                    for blobId in try sidecars.blobIds(for: loserKey) {
                        try sidecars.moveBlob(blobId: blobId, from: loserKey, to: winnerKey)
                        moved.append((blobId, loserKey))
                    }
                }
            } catch {
                moveBack(moved, from: winnerKey, after: error)
                throw error
            }
            do {
                try sidecars.write(folded, at: winnerKey)
            } catch {
                // After a timeout the winner's envelope can still land, and then it
                // needs the files where they are.
                if !error.isSidecarTimeout { moveBack(moved, from: winnerKey, after: error) }
                throw error
            }
            // Advanced after the winner's write too: these multi-key writes
            // bypass `KeyLockedContext`, whose `didWrite` advances it for every
            // other envelope write.
            localWriteGeneration.advance()
            for loser in losers {
                try sidecars.delete(SidecarKey(kind: .contact, id: loser))
                localWriteGeneration.advance()
            }
            return folded
        }
        _ = merged

        // Remove loser URLs by comparing their parsed CANONICAL UUID — string
        // comparison alone misses mixed-case copies of the same UUID. Malformed
        // GuessWho URLs are also dropped per spec.
        let loserUUIDs = Set(losers)
        contact.urlAddresses.removeAll { url in
            guard url.value.hasPrefix(SidecarKey.guessWhoContactURLPrefix) else { return false }
            guard let parsed = SidecarKey.parseGuessWhoContactURL(url.value) else { return true }
            return loserUUIDs.contains(parsed)
        }
        Self.saveLog.notice("contact save requested", metadata: [
            "op": "reconcile-caseD-merge", "localID": .string(contact.localID),
        ])
        try await contacts.save(contact)

        return ContactReconcileResult(
            report: IdentityReconcileReport.ContactOutcome(
                localID: contact.localID,
                assignedUUID: nil,
                mergedLoserUUIDs: mergedLoserUUIDs,
                removedMalformedURLs: malformedURLs,
                errors: errors
            ),
            carriedUUIDs: [winner],
            winnerUUID: winner,
            losers: losers
        )
    }

    /// Best-effort: a file that won't move back stays under the winner, where nothing
    /// names it until a later merge. It isn't destroyed.
    private func moveBack(_ moved: [(blobId: String, loser: SidecarKey)], from winnerKey: SidecarKey, after failure: Error) {
        Self.saveLog.error("contact identity merge failed, moving files back", metadata: failure.logMetadata([
            "winner": .string(winnerKey.id), "movedFiles": .stringConvertible(moved.count),
        ]))
        for file in moved {
            do {
                try sidecars.moveBlob(blobId: file.blobId, from: winnerKey, to: file.loser)
            } catch {
                Self.saveLog.error("contact identity merge couldn't move a file back", metadata: error.logMetadata([
                    "winner": .string(winnerKey.id), "loser": .string(file.loser.id), "blobId": .string(file.blobId),
                ]))
            }
        }
    }

    // §13.4 endpoint rewrite. Runs ONCE per reconcile pass, over the union of
    // every Case-D's loser→winner mapping in the pass — so a link straddling
    // L1 (from contact-1's collapse) and L2 (from contact-2's collapse) is
    // rewritten in a single envelope write, not one per collapse.
    //
    // For each affected link envelope: acquire the per-link sidecar lock, re-
    // read inside it (covers a concurrent setLinkNote / removeLink that landed
    // since the all-keys scan started), apply all matching endpoint rewrites,
    // write once. Returns a map from loser UUID to the link UUIDs whose
    // endpoints pointed at that loser; the caller fans this out to per-contact
    // `rewrittenLinkIDs`.
    private func rewriteLinkEndpoints(mapping: [String: String]) throws -> [String: [UUID]] {
        guard !mapping.isEmpty else { return [:] }

        var rewrittenByLoser: [String: [UUID]] = [:]
        for key in try sidecars.allKeys() where key.kind == .link {
            // Cheap pre-screen against the loser set so we only lock links we
            // intend to rewrite. The authoritative read happens inside the
            // lock below; this read may be a moment stale. Any endpoint slot —
            // endpointA, endpointB, OR an additional endpoint — that points at a
            // loser makes the link a rewrite candidate.
            guard let pre = try sidecars.read(key) else { continue }
            guard Self.linkTouchesLoser(pre, mapping: mapping) else { continue }

            try withKeyLocked(key) { ctx in
                // Re-read inside the lock: a concurrent setLinkNote or
                // removeLink may have written between the pre-screen and now.
                guard let envelope = try ctx.read() else { return }
                guard let aCell = envelope.fields[Link.endpointAKey],
                      let bCell = envelope.fields[Link.endpointBKey],
                      let aEnd = Link.decodeEndpoint(aCell.value),
                      let bEnd = Link.decodeEndpoint(bCell.value) else { return }
                // Additional endpoints (optional cell). A present-but-malformed
                // cell aborts this link's rewrite, matching the base-cell rule.
                let additionalCell = envelope.fields[Link.additionalEndpointsKey]
                var additionalEnds: [SidecarKey] = []
                if let additionalCell {
                    guard case .array(let items) = additionalCell.value else { return }
                    for item in items {
                        guard let end = Link.decodeEndpoint(item) else { return }
                        additionalEnds.append(end)
                    }
                }

                let aWinner = aEnd.kind == .contact ? mapping[aEnd.id] : nil
                let bWinner = bEnd.kind == .contact ? mapping[bEnd.id] : nil
                var newAdditional = additionalEnds
                var additionalChanged = false
                for index in newAdditional.indices {
                    let end = newAdditional[index]
                    if end.kind == .contact, let winner = mapping[end.id] {
                        newAdditional[index] = SidecarKey(kind: .contact, id: winner)
                        additionalChanged = true
                    }
                }
                guard aWinner != nil || bWinner != nil || additionalChanged else { return }

                let now = Date()
                var fields = envelope.fields
                if let w = aWinner {
                    fields[Link.endpointAKey] = SidecarCell(
                        value: Link.encodeEndpoint(SidecarKey(kind: .contact, id: w)),
                        modifiedAt: now,
                        modifiedBy: deviceID
                    )
                }
                if let w = bWinner {
                    fields[Link.endpointBKey] = SidecarCell(
                        value: Link.encodeEndpoint(SidecarKey(kind: .contact, id: w)),
                        modifiedAt: now,
                        modifiedBy: deviceID
                    )
                }
                if additionalChanged {
                    fields[Link.additionalEndpointsKey] = SidecarCell(
                        value: Link.encodeAdditionalEndpoints(newAdditional),
                        modifiedAt: now,
                        modifiedBy: deviceID
                    )
                }
                try ctx.write(
                    SidecarEnvelope(schemaVersion: 1, entityID: envelope.entityID, fields: fields)
                )

                guard let linkID = UUID(uuidString: key.id) else { return }
                // Record the link under EVERY DISTINCT loser whose collapse
                // touched one of its endpoint slots (base or additional), so it
                // surfaces in the ContactOutcome of every contact whose Case D
                // affected it. The caller dedups per-contact (a link appears at
                // most once in a given outcome's rewrittenLinkIDs).
                var losersTouched: Set<String> = []
                if aWinner != nil { losersTouched.insert(aEnd.id) }
                if bWinner != nil { losersTouched.insert(bEnd.id) }
                for end in additionalEnds where end.kind == .contact && mapping[end.id] != nil {
                    losersTouched.insert(end.id)
                }
                for loser in losersTouched {
                    rewrittenByLoser[loser, default: []].append(linkID)
                }
            }
        }
        return rewrittenByLoser
    }

    /// True iff any endpoint slot of `envelope` (endpointA, endpointB, or an
    /// additional endpoint) is a `.contact` whose id is a loser in `mapping`.
    private static func linkTouchesLoser(
        _ envelope: SidecarEnvelope,
        mapping: [String: String]
    ) -> Bool {
        for cellKey in [Link.endpointAKey, Link.endpointBKey] {
            if let cell = envelope.fields[cellKey],
               let end = Link.decodeEndpoint(cell.value),
               end.kind == .contact, mapping[end.id] != nil {
                return true
            }
        }
        if let cell = envelope.fields[Link.additionalEndpointsKey],
           case .array(let items) = cell.value {
            for item in items {
                if let end = Link.decodeEndpoint(item), end.kind == .contact, mapping[end.id] != nil {
                    return true
                }
            }
        }
        return false
    }

    // Recursively acquire per-key locks in sorted UUID order, then execute
    // body() inside the innermost lock. Sorted-order acquisition is what
    // prevents deadlock between concurrent reconcile passes (or against
    // setField, which only takes one lock).
    private func withCaseDLocks<T>(
        uuidsInSortedOrder uuids: [String],
        _ body: () throws -> T
    ) throws -> T {
        try acquireLocks(uuidsInSortedOrder: uuids, index: 0, body: body)
    }

    private func acquireLocks<T>(
        uuidsInSortedOrder uuids: [String],
        index: Int,
        body: () throws -> T
    ) throws -> T {
        if index == uuids.count {
            return try body()
        }
        let key = SidecarKey(kind: .contact, id: uuids[index])
        return try sidecarLocks.withLock(forKey: key) {
            try acquireLocks(uuidsInSortedOrder: uuids, index: index + 1, body: body)
        }
    }
}

private enum ParseOutcome {
    case ok(SidecarEnvelope)
    case skip(String)
}

private func parseEnvelope(_ data: Data) -> ParseOutcome {
    let envelope: SidecarEnvelope
    do {
        envelope = try JSONDecoder().decode(SidecarEnvelope.self, from: data)
    } catch {
        return .skip("bad JSON: \(error)")
    }
    guard envelope.schemaVersion == 1 else {
        return .skip("schemaVersion=\(envelope.schemaVersion)")
    }
    return .ok(envelope)
}
