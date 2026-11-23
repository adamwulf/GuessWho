#if canImport(Contacts)
// CNContactStore is documented thread-safe ("Because CNContactStore
// fetch methods perform I/O, it's recommended that you avoid using
// the main thread to execute fetches") but not formally Sendable in
// the Contacts overlay. `@preconcurrency` suppresses the Sendable
// warnings on the cross-queue captures below; the runtime contract
// is still met because each store instance is used from one dedicated
// `.userInitiated` serial queue: `store` from `workQueue`, and
// `launchProofStore` from `launchProofQueue`.
@preconcurrency import Contacts
import Foundation
import Logging
// Bridges the Swift-unavailable enumeratorForChangeHistoryFetchRequest call.
import GuessWhoSyncObjC

public actor CNContactStoreAdapter: ContactStoreProtocol {
    private let store: CNContactStore

    /// The synchronous, blocking implementation of the one full unified-store
    /// enumeration. Production uses `enumerateAllContacts`; the injectable
    /// operation lets tests count and gate the real single-flight boundary
    /// without asking TCC for access to the developer's address book.
    typealias FetchAllWork = @Sendable (CNContactStore, [CNKeyDescriptor]) throws -> [Contact]
    private let fetchAllWork: FetchAllWork

    /// Reads the change-history token right before the full enumeration (see
    /// `fetchAllWithHistoryToken()`). Production reads the store's
    /// `currentHistoryToken`; the test seam reads nothing, so a test never
    /// touches the developer's own Contacts.
    typealias HistoryTokenRead = @Sendable (CNContactStore) -> Data?
    private let historyTokenRead: HistoryTokenRead

    /// One shared Task per active full unified fetch. Actor isolation is the
    /// lock for this state: `fetchAll()` records the Task before its first
    /// suspension, and every overlapping actor entry that JOINS awaits that same
    /// Task. The Task itself moves the blocking CN/XPC enumeration to
    /// `workQueue`, so neither the actor executor nor a MainActor caller is
    /// blocked. `startGeneration` is the store-change generation the flight
    /// began under; a later caller joins ONLY when it still matches the current
    /// generation, so a flight started before an external change is never
    /// re-served to a change-driven recovery reload (see `fetchAll()` and
    /// `invalidateInFlightFetchAll()`).
    private typealias InFlightFetchAll = (
        id: UInt64,
        task: Task<ContactFetchResult, Error>,
        callerCount: Int,
        startedAt: UInt64,
        startGeneration: UInt64
    )
    private var inFlightFetchAll: InFlightFetchAll?
    private var nextFetchAllID: UInt64 = 0

    /// Monotonic store-change generation. `invalidateInFlightFetchAll()` bumps
    /// it when `ContactChangeWatcher` observes an external
    /// `.CNContactStoreDidChange`. A `fetchAll()` caller joins the in-flight
    /// flight ONLY when that flight began under the current generation; a flight
    /// that started BEFORE a change is never joined, so the change-driven
    /// full-reload recovery starts a fresh underlying enumeration and observes
    /// post-change contacts instead of re-serving the pre-change snapshot. Actor
    /// isolation is the lock.
    private var storeChangeGeneration: UInt64 = 0

    /// The launch prefetch's result when it finished before the launch reload
    /// asked (`fetchAllForLaunch()`), with the store-change generation its
    /// flight began under. Kept only until the launch reload asks once
    /// (`launchFetchClaimed`), and dropped by a store change.
    private var unclaimedLaunchFetch: (result: ContactFetchResult, startGeneration: UInt64)?
    private var launchFetchClaimed = false

    /// Routes contact-save failure breadcrumbs through swift-log. With the app's
    /// logging backend bootstrapped these land in `<AppGroup>/Logs/app.log` (and
    /// echo to the OS console); under `swift test` (no bootstrap) they fall back
    /// to swift-log's default handler. Developer-facing — internal vocabulary is
    /// fine in the message body. Stable label so the lines are greppable.
    private static let saveLog = Logger(label: "sync.contact-save")

    /// One `full contact fetch started` line equals one underlying unified
    /// Contacts enumeration. Joined callers log against the same fetch id, so
    /// a launch log can distinguish logical reload requests from expensive
    /// store work without profiling.
    private static let fetchLog = Logger(label: "sync.contact-fetch")

    /// Dedicated serial queue that runs every blocking CNContactStore call
    /// except the launch proof's reads (see `launchProofQueue`), pinned to
    /// `.userInitiated`. The actor's executor can be provisioned at
    /// Background QoS by the Swift concurrency runtime, and
    /// `CNContactStore.enumerateContacts` synchronously XPCs to a daemon at
    /// whatever QoS the actor's thread inherits. Without this queue, calling
    /// `await contactsAdapter.fetchAll()` from a higher-QoS caller (e.g. the
    /// `@MainActor` SyncService) blocks it on a lower-QoS thread — the runtime's
    /// "Hang Risk: priority inversion" warning.
    private let workQueue = DispatchQueue(
        label: "guesswho.contacts-adapter",
        qos: .userInitiated
    )

    /// The launch proof's reads (`listSnapshotChanges`, `listSnapshotSources`,
    /// `listSnapshotContacts`) run on their own queue and store, BESIDE the
    /// launch's full fetch on `workQueue`. Behind the fetch they would finish
    /// too late to paint anything; ahead of it they would delay the real data.
    /// A second `CNContactStore` on the same database keeps the two paths from
    /// sharing one instance across queues.
    private let launchProofStore: CNContactStore
    private let launchProofQueue = DispatchQueue(
        label: "guesswho.contacts-adapter.launch-proof",
        qos: .userInitiated
    )

    public init(store: CNContactStore = CNContactStore()) {
        self.store = store
        self.launchProofStore = CNContactStore()
        self.fetchAllWork = { store, keys in
            try Self.enumerateAllContacts(store: store, keys: keys)
        }
        self.historyTokenRead = { store in store.currentHistoryToken as Data? }
    }

    /// Store-free test seam for the blocking full-fetch operation. Internal so
    /// production callers cannot replace Contacts behavior.
    init(
        store: CNContactStore = CNContactStore(),
        fetchAllWork: @escaping FetchAllWork,
        historyTokenRead: @escaping HistoryTokenRead = { _ in nil }
    ) {
        self.store = store
        self.launchProofStore = CNContactStore()
        self.fetchAllWork = fetchAllWork
        self.historyTokenRead = historyTokenRead
    }

    /// Stamped on every `CNSaveRequest` this adapter executes so our own writes
    /// can be excluded from the change-history delta read in `changes(since:)`.
    /// A fixed compile-time constant (the app's bundle id) — it is meaningful
    /// only at write time and is never persisted.
    static let transactionAuthor = "com.milestonemade.guesswho"

    /// Single chokepoint for constructing a write request: every save/delete/
    /// group/membership mutation goes through here so none can forget to tag
    /// the author. An untagged write would surface as a phantom self-edit in
    /// the delta. Internal (not private) so @testable tests can assert the
    /// author tag without executing a request against a real store.
    static func makeSaveRequest() -> CNSaveRequest {
        let request = CNSaveRequest()
        request.transactionAuthor = transactionAuthor
        return request
    }

    // Internal (not private) so @testable tests can assert the fetch-key
    // contract. Debug and Release use the same app id and entitlements, so both
    // fetch `CNContactNoteKey` and map it into `Contact.note`.
    static let keys: [CNKeyDescriptor] = [
        // `identifier` is intentionally absent: Contacts documents it as an
        // always-fetched property, and `toContact` still reads it for localID.
        // Asking for it explicitly is redundant. Every OPTIONAL property below
        // has a live app/package/CLI consumer; see the key-set audit in
        // docs/research/contacts-unified-fetch-key-audit.md.
        CNContactTypeKey as CNKeyDescriptor,

        // Names
        CNContactNamePrefixKey as CNKeyDescriptor,
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactMiddleNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactPreviousFamilyNameKey as CNKeyDescriptor,
        CNContactNameSuffixKey as CNKeyDescriptor,
        CNContactNicknameKey as CNKeyDescriptor,
        CNContactPhoneticGivenNameKey as CNKeyDescriptor,
        CNContactPhoneticMiddleNameKey as CNKeyDescriptor,
        CNContactPhoneticFamilyNameKey as CNKeyDescriptor,

        // Work
        CNContactJobTitleKey as CNKeyDescriptor,
        CNContactDepartmentNameKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor,
        CNContactPhoneticOrganizationNameKey as CNKeyDescriptor,

        // Notes
        CNContactNoteKey as CNKeyDescriptor,

        // Addresses & channels
        CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactEmailAddressesKey as CNKeyDescriptor,
        CNContactPostalAddressesKey as CNKeyDescriptor,
        CNContactUrlAddressesKey as CNKeyDescriptor,

        // Dates
        CNContactBirthdayKey as CNKeyDescriptor,
        CNContactNonGregorianBirthdayKey as CNKeyDescriptor,
        CNContactDatesKey as CNKeyDescriptor,

        // Social / IM / relations
        CNContactSocialProfilesKey as CNKeyDescriptor,
        CNContactInstantMessageAddressesKey as CNKeyDescriptor,
        CNContactRelationsKey as CNKeyDescriptor,

        // Image presence flag (bytes loaded on demand)
        CNContactImageDataAvailableKey as CNKeyDescriptor,
    ]

    private static let imageKeys: [CNKeyDescriptor] = [
        CNContactImageDataKey as CNKeyDescriptor,
    ]

    private static let thumbnailKeys: [CNKeyDescriptor] = [
        CNContactThumbnailImageDataKey as CNKeyDescriptor,
    ]

    // MARK: - Authorization

    /// Current contacts authorization. `CNContactStore.authorizationStatus`
    /// is a static system-state read (not per-instance), so this witness is
    /// `nonisolated` — it touches no actor state, so it does no async work and
    /// satisfies the `async` protocol requirement without a suspension point.
    /// `.limited` collapses to `.authorized`.
    public nonisolated func contactsAuthorizationStatus() -> StoreAuthorizationStatus {
        Self.mapAuthorization(CNContactStore.authorizationStatus(for: .contacts))
    }

    /// Like `contactsAuthorizationStatus()`, but `.limited` stays `.limited`:
    /// the contact list cache is used only with full access. `async` to match
    /// the protocol requirement exactly, so it — not the protocol extension's
    /// default, which can't see limited access — is what every caller reaches
    /// (see `invalidateInFlightFetchAll()`). It never suspends.
    public nonisolated func contactsAccessLevel() async -> ContactsAccessLevel {
        Self.mapAccessLevel(CNContactStore.authorizationStatus(for: .contacts))
    }

    static func mapAccessLevel(_ status: CNAuthorizationStatus) -> ContactsAccessLevel {
        switch status {
        case .authorized: return .full
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    /// Prompt for contacts access on this actor's store and return the
    /// resulting `StoreAccessResult`. `requestAccess(for:)` is a no-op once the
    /// user has already decided; a thrown error is surfaced as `.denied` with a
    /// non-nil `failureDescription` (the error's `localizedDescription`) so the
    /// caller can restore its error-state write.
    public func requestContactsAccess() async -> StoreAccessResult {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined:
            do {
                let granted = try await store.requestAccess(for: .contacts)
                return StoreAccessResult(status: granted ? .authorized : .denied)
            } catch {
                Self.fetchLog.error("contacts access request failed", metadata: error.logMetadata())
                return StoreAccessResult(status: .denied, failureDescription: error.localizedDescription)
            }
        case .authorized, .limited:
            return StoreAccessResult(status: .authorized)
        case .denied:
            return StoreAccessResult(status: .denied)
        case .restricted:
            return StoreAccessResult(status: .restricted)
        @unknown default:
            return StoreAccessResult(status: .denied)
        }
    }

    // Internal (not private) so @testable tests can cover the collapse table
    // (notably `.limited` → `.authorized`) without touching system state.
    static func mapAuthorization(_ status: CNAuthorizationStatus) -> StoreAuthorizationStatus {
        switch status {
        case .authorized, .limited: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    public func fetchAll() async throws -> [Contact] {
        try await fetchAllWithHistoryToken().contacts
    }

    /// The launch reload's fetch. The launch prefetch can finish before the
    /// launch reload asks — a cold launch's scene setup (~350 ms on the
    /// benchmark simulator) can outlast the whole fetch — and the reload then
    /// found no flight to join and fetched a second time. This hands it that
    /// finished result instead, but only when no store change was signalled
    /// since the prefetch's flight began: the same rule a caller joining a
    /// flight still in progress follows. One use; afterwards, and for every
    /// other caller, it is `fetchAllWithHistoryToken()`.
    public func fetchAllForLaunch() async throws -> ContactFetchResult {
        launchFetchClaimed = true
        if let unclaimed = unclaimedLaunchFetch {
            unclaimedLaunchFetch = nil
            if unclaimed.startGeneration == storeChangeGeneration {
                Self.fetchLog.info("full contact fetch reused", metadata: [
                    "contacts": .stringConvertible(unclaimed.result.contacts.count),
                ])
                return unclaimed.result
            }
        }
        return try await fetchAllWithHistoryToken()
    }

    /// The one full unified enumeration, with the change-history token read
    /// on the work queue immediately before it. The queue is serial, so the
    /// contacts reflect every change before the token. `fetchAll()` shares
    /// this flight.
    public func fetchAllWithHistoryToken() async throws -> ContactFetchResult {
        // Join an existing flight ONLY when it began under the current
        // store-change generation. A flight that started before an external
        // change (the generation bumped by `invalidateInFlightFetchAll()`) is
        // stale for a recovery reload, so a post-change caller falls through and
        // forks a fresh underlying enumeration instead of re-serving the old
        // snapshot. Callers already awaiting the stale flight keep their own
        // reference and finish it safely; forking here overwrites the slot so
        // the NEXT same-generation caller coalesces onto the fresh flight.
        if var flight = inFlightFetchAll, flight.startGeneration == storeChangeGeneration {
            flight.callerCount += 1
            inFlightFetchAll = flight
            Self.fetchLog.info(
                "full contact fetch joined",
                metadata: [
                    "fetchID": .stringConvertible(flight.id),
                    "callers": .stringConvertible(flight.callerCount),
                ]
            )
            return try await finishFetchAll(flight)
        }

        nextFetchAllID &+= 1
        let id = nextFetchAllID
        let startedAt = DispatchTime.now().uptimeNanoseconds
        let generation = storeChangeGeneration
        let fetchAllWork = self.fetchAllWork
        let historyTokenRead = self.historyTokenRead
        let task = Task { [self] in
            try await runOnWorkQueue { store in
                let token = historyTokenRead(store)
                return ContactFetchResult(contacts: try fetchAllWork(store, Self.keys), historyToken: token)
            }
        }
        let flight = (id: id, task: task, callerCount: 1, startedAt: startedAt, startGeneration: generation)
        inFlightFetchAll = flight
        Self.fetchLog.info(
            "full contact fetch started",
            metadata: [
                "fetchID": .stringConvertible(id),
                "generation": .stringConvertible(generation),
                "requestedOptionalKeys": .stringConvertible(Self.keys.count),
            ]
        )
        return try await finishFetchAll(flight)
    }

    /// Await one flight and let whichever caller resumes first retire it. The
    /// id check prevents a late waiter from clearing a newer flight. Failures
    /// are shared exactly like successes, then the slot is cleared so the next
    /// genuine reload retries instead of caching an error.
    private func finishFetchAll(
        _ flight: InFlightFetchAll
    ) async throws -> ContactFetchResult {
        do {
            let result = try await flight.task.value
            if let current = inFlightFetchAll, current.id == flight.id {
                inFlightFetchAll = nil
                // A flight nobody joined, before the launch reload has asked:
                // the launch prefetch finished first. Keep it for that reload.
                if !launchFetchClaimed, current.callerCount == 1 {
                    unclaimedLaunchFetch = (result, current.startGeneration)
                }
                let elapsedNanos = DispatchTime.now().uptimeNanoseconds - current.startedAt
                Self.fetchLog.info(
                    "full contact fetch finished",
                    metadata: [
                        "fetchID": .stringConvertible(current.id),
                        "callers": .stringConvertible(current.callerCount),
                        "contacts": .stringConvertible(result.contacts.count),
                        "durationMs": .stringConvertible(Double(elapsedNanos) / 1_000_000),
                    ]
                )
            }
            return result
        } catch {
            if let current = inFlightFetchAll, current.id == flight.id {
                inFlightFetchAll = nil
                let elapsedNanos = DispatchTime.now().uptimeNanoseconds - current.startedAt
                Self.fetchLog.error(
                    "full contact fetch failed",
                    metadata: error.logMetadata([
                        "fetchID": .stringConvertible(current.id),
                        "callers": .stringConvertible(current.callerCount),
                        "durationMs": .stringConvertible(Double(elapsedNanos) / 1_000_000),
                    ])
                )
            }
            throw error
        }
    }

    /// Signal that the underlying contact store changed — forwarded by
    /// `ContactChangeWatcher` the moment it observes an external
    /// `.CNContactStoreDidChange`, BEFORE it posts the full-reload notification
    /// that drives the recovery reload. Bumps the store-change generation so the
    /// NEXT `fetchAll()` caller starts a fresh underlying enumeration instead of
    /// joining a flight that began before the change; the recovery reload must
    /// observe post-change contacts, not the pre-change snapshot. Callers already
    /// awaiting the pre-change flight finish it safely — this only changes who
    /// may JOIN going forward. O(1); it never touches the store, so it cannot
    /// block on Contacts I/O or invert the watcher's QoS.
    ///
    /// `async` to EXACTLY match the `ContactStoreProtocol` requirement: the
    /// protocol supplies a default no-op for coalescing-free stores, and a
    /// synchronous witness would be treated as a separate overload — leaving the
    /// default as the witness, so the watcher's `contacts.invalidateInFlightFetchAll()`
    /// (dispatched through the protocol) would silently no-op. It never suspends.
    public func invalidateInFlightFetchAll() async {
        storeChangeGeneration &+= 1
        unclaimedLaunchFetch = nil
        if let flight = inFlightFetchAll {
            Self.fetchLog.info(
                "full contact fetch invalidated",
                metadata: [
                    "fetchID": .stringConvertible(flight.id),
                    "generation": .stringConvertible(storeChangeGeneration),
                ]
            )
        }
    }

    /// Test-only observation of the active flight. Reading this actor-isolated
    /// value also proves a second caller has entered and joined before a gated
    /// fake enumeration is released.
    var inFlightFetchAllCallerCountForTesting: Int {
        inFlightFetchAll?.callerCount ?? 0
    }

    /// Test-only count of DISTINCT underlying full fetches STARTED (fresh
    /// flights, not joins). A join leaves it unchanged; a fresh flight — the
    /// first fetch, or a post-invalidation recovery that refused to join —
    /// advances it. Lets a test prove a recovery forked a new enumeration rather
    /// than coalescing onto a stale one.
    var startedFetchAllCountForTesting: Int {
        Int(nextFetchAllID)
    }

    private static func enumerateAllContacts(
        store: CNContactStore,
        keys: [CNKeyDescriptor]
    ) throws -> [Contact] {
        let request = CNContactFetchRequest(keysToFetch: keys)
        var results: [Contact] = []
        // Split the wall time between Contacts' own enumeration (XPC + decode)
        // and our CN → `Contact` mapping, which runs inside the callback.
        let startedAt = DispatchTime.now().uptimeNanoseconds
        var mapNanos: UInt64 = 0
        #if canImport(os)
        let signpostState = SyncSignpost.signposter.beginInterval("contacts_enumerate")
        defer { SyncSignpost.signposter.endInterval("contacts_enumerate", signpostState) }
        #endif
        try store.enumerateContacts(with: request) { cnContact, _ in
            let mapStartedAt = DispatchTime.now().uptimeNanoseconds
            results.append(Self.toContact(cnContact))
            mapNanos &+= DispatchTime.now().uptimeNanoseconds &- mapStartedAt
        }
        let totalMs = ReloadPhaseClock.milliseconds(from: startedAt, to: DispatchTime.now().uptimeNanoseconds)
        let mapMs = Double(mapNanos) / 1_000_000
        fetchLog.info(
            "full contact enumeration",
            metadata: [
                "contacts": .stringConvertible(results.count),
                "totalMs": .string(String(format: "%.1f", totalMs)),
                "mapMs": .string(String(format: "%.1f", mapMs)),
                "storeMs": .string(String(format: "%.1f", totalMs - mapMs)),
            ]
        )
        return results
    }

    public func fetch(localID: String) async throws -> Contact? {
        try await runOnWorkQueue { store in
            do {
                let cnContact = try store.unifiedContact(withIdentifier: localID, keysToFetch: Self.keys)
                return Self.toContact(cnContact)
            } catch let error as CNError where error.code == .recordDoesNotExist {
                return nil
            }
        }
    }

    /// Largest identifier list one batched read sends. Keeps each query's
    /// predicate bounded; a bigger request becomes several queries.
    static let maximumBatchSize = 250

    /// One unified query per `maximumBatchSize` records instead of one per
    /// record (see "Batched reads" in `ContactStoreProtocol`).
    public func fetch(localIDs: [String]) async throws -> [String: Contact] {
        try await batchedFetch(localIDs: localIDs, onLaunchProofQueue: false)
    }

    public func listSnapshotContacts(localIDs: [String]) async throws -> [String: Contact] {
        try await batchedFetch(localIDs: localIDs, onLaunchProofQueue: true)
    }

    private func batchedFetch(localIDs: [String], onLaunchProofQueue: Bool) async throws -> [String: Contact] {
        var found: [String: Contact] = [:]
        for chunk in Self.batches(of: localIDs) {
            let contacts = try await run(onLaunchProofQueue: onLaunchProofQueue) { store in
                try Self.withSignpost("contacts_batch_fetch") {
                    let predicate = CNContact.predicateForContacts(withIdentifiers: chunk)
                    return try store.unifiedContacts(matching: predicate, keysToFetch: Self.keys)
                        .map(Self.toContact)
                }
            }
            let requested = Set(chunk)
            for contact in contacts where requested.contains(contact.localID) {
                found[contact.localID] = contact
            }
        }
        // Anything the batch didn't return is read on its own, which is exactly
        // what callers did before batching: a record that is really gone stays
        // absent, and one Contacts would return under another identifier is
        // still found under the identifier asked for.
        for localID in Self.batches(of: localIDs).joined() where found[localID] == nil {
            Self.fetchLog.notice("batched contact read missed a record; reading it alone",
                                 metadata: ["localID": .string(localID)])
            let contact = try await run(onLaunchProofQueue: onLaunchProofQueue) { store in
                do {
                    let cnContact = try store.unifiedContact(withIdentifier: localID, keysToFetch: Self.keys)
                    return Optional(Self.toContact(cnContact))
                } catch let error as CNError where error.code == .recordDoesNotExist {
                    return nil
                }
            }
            if let contact {
                found[localID] = contact
            }
        }
        return found
    }

    /// One unified query per `maximumBatchSize` thumbnails instead of one per
    /// row (see "Batched reads" in `ContactStoreProtocol`).
    public func loadThumbnailImageData(localIDs: [String]) async throws -> [String: Data?] {
        var found: [String: Data?] = [:]
        for chunk in Self.batches(of: localIDs) {
            let thumbnails = try await runOnWorkQueue { store in
                try Self.withSignpost("contacts_batch_thumbnails") {
                    let predicate = CNContact.predicateForContacts(withIdentifiers: chunk)
                    return try store.unifiedContacts(matching: predicate, keysToFetch: Self.thumbnailKeys)
                        .map { ($0.identifier, $0.thumbnailImageData) }
                }
            }
            let requested = Set(chunk)
            for (localID, data) in thumbnails where requested.contains(localID) {
                found[localID] = .some(data)
            }
        }
        // Same fallback as `fetch(localIDs:)`: a single read keeps the old
        // per-row outcome, including "no such contact" (absent).
        for localID in Self.batches(of: localIDs).joined() where found[localID] == nil {
            Self.fetchLog.notice("batched thumbnail read missed a record; reading it alone",
                                 metadata: ["localID": .string(localID)])
            do {
                found[localID] = .some(try await loadThumbnailImageData(localID: localID))
            } catch ContactStoreError.contactNotFound(_) {
                continue
            }
        }
        return found
    }

    /// `localIDs` without repeats, in order, split into query-sized batches.
    static func batches(of localIDs: [String]) -> [[String]] {
        var seen: Set<String> = []
        let unique = localIDs.filter { seen.insert($0).inserted }
        return stride(from: 0, to: unique.count, by: maximumBatchSize).map {
            Array(unique[$0..<min($0 + maximumBatchSize, unique.count)])
        }
    }

    private static func withSignpost<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        #if canImport(os)
        let state = SyncSignpost.signposter.beginInterval(name)
        defer { SyncSignpost.signposter.endInterval(name, state) }
        #endif
        return try body()
    }

    public func fetchSources() async throws -> [ContactSource] {
        try await runOnWorkQueue { store in
            try store.containers(matching: nil).map(Self.toContactSource)
        }
    }

    public func listSnapshotSources() async throws -> [ContactSource] {
        try await run(onLaunchProofQueue: true) { store in
            try store.containers(matching: nil).map(Self.toContactSource)
        }
    }

    public func sources(forContactLocalID localID: String) async throws -> [ContactSource] {
        try await runOnWorkQueue { store in
            let containers = try store.containers(matching: nil)
            let identifierKey = CNContactIdentifierKey as CNKeyDescriptor
            var sources: [ContactSource] = []

            // `localID` identifies Apple's unified contact, so asking Contacts
            // for one container directly is unreliable. Query each account's
            // cards through the unified API instead: the result includes this
            // identifier when any constituent card lives in that account.
            for container in containers {
                let predicate = CNContact.predicateForContactsInContainer(
                    withIdentifier: container.identifier
                )
                let contacts = try store.unifiedContacts(
                    matching: predicate,
                    keysToFetch: [identifierKey]
                )
                if contacts.contains(where: { $0.identifier == localID }) {
                    sources.append(Self.toContactSource(container))
                }
            }
            return sources
        }
    }

    private static func toContactSource(_ container: CNContainer) -> ContactSource {
        let name: String
        if !container.name.isEmpty {
            name = container.name
        } else {
            // CNContainer.name is frequently empty for iCloud and local
            // accounts, so this best-effort type fallback is load-bearing.
            switch container.type {
            case .local:
                #if targetEnvironment(macCatalyst)
                name = "On My Mac"
                #else
                name = "On My Device"
                #endif
            case .cardDAV:
                name = "iCloud"
            case .exchange:
                name = "Exchange"
            case .unassigned:
                name = "Other"
            @unknown default:
                name = "Other"
            }
        }
        return ContactSource(id: container.identifier, name: name)
    }

    public func save(_ contact: Contact) async throws {
        try await runOnWorkQueue { store in
            let saveRequest = Self.makeSaveRequest()
            let existing = try? store.unifiedContact(withIdentifier: contact.localID, keysToFetch: Self.keys)
            if let existing, let mutable = existing.mutableCopy() as? CNMutableContact {
                Self.apply(contact, to: mutable)
                saveRequest.update(mutable)
            } else {
                let mutable = CNMutableContact()
                Self.apply(contact, to: mutable)
                saveRequest.add(mutable, toContainerWithIdentifier: nil)
            }
            do {
                try store.execute(saveRequest)
            } catch {
                // DEBUG BREADCRUMB (developer surface, never user-facing): a
                // CNSaveRequest.execute() rejection arrives as a terse "Cocoa
                // error <code>" with the detail buried in userInfo /
                // NSUnderlyingError. Log the chain's codes and the rejected
                // property names (see `saveFailureMetadata`), then re-throw the
                // ORIGINAL error so categorization (and the user's alert) is
                // unchanged. Most common cause: a contact unified across
                // accounts where one backing card lives in a read-only source
                // (Exchange/Google directory, social card); the write fans out
                // to that card and is rejected.
                Self.logSaveFailure(error, contactLocalID: contact.localID)
                throw error
            }
        }
    }

    public func create(_ contact: Contact) async throws -> Contact {
        try await runOnWorkQueue { store in
            let saveRequest = Self.makeSaveRequest()
            let mutable = CNMutableContact()
            Self.apply(contact, to: mutable)
            saveRequest.add(mutable, toContainerWithIdentifier: nil)
            do {
                try store.execute(saveRequest)
            } catch {
                Self.logSaveFailure(error, contactLocalID: mutable.identifier)
                throw error
            }
            // A CNMutableContact's identifier is assigned at init and survives
            // the save, so it addresses the record just created. Re-read the
            // UNIFIED card (the package's fetch model) so the returned Contact
            // matches what every later fetch sees.
            do {
                let created = try store.unifiedContact(withIdentifier: mutable.identifier, keysToFetch: Self.keys)
                return Self.toContact(created)
            } catch {
                // `execute` already committed the new card. A transient unified
                // re-read failure must not turn that successful create into a
                // thrown error: callers would reasonably retry and duplicate
                // the contact. The mutable card has the assigned identifier and
                // every value we just saved, so it is a safe return value until
                // the repository's later refresh succeeds.
                Self.saveLog.warning(
                    "created contact re-read failed; returning the committed card",
                    metadata: error.logMetadata(["localID": .string(mutable.identifier)])
                )
                return Self.toContact(mutable)
            }
        }
    }

    /// Emits the error chain for a failed contact save through swift-log (so it
    /// lands in `<AppGroup>/Logs/app.log` via FellerBuncher). This is a
    /// developer-facing debug breadcrumb and is NOT shown to the user —
    /// `saveErrorCategory` owns the user-facing message.
    ///
    /// Walks `NSUnderlyingError` so a buried `CNError` is captured alongside the
    /// top-level "Cocoa error <code>". One log line per level (top, then
    /// `underlying[0]`, `[1]`, …) for independent grepping. Each line holds the
    /// domain, code, description, `userInfo` key names, and rejected property
    /// names, never `userInfo` values, which can hold the rejected contact; see
    /// `saveFailureMetadata`.
    nonisolated static func logSaveFailure(_ error: Error, contactLocalID: String) {
        // Native swift-log metadata form (matches ContactChangeWatcher): this
        // package depends on swift-log directly, NOT GuessWhoLogging, so the
        // positional `[String: CustomStringConvertible]` convenience overload
        // isn't in scope here.
        let ns = error as NSError
        var metadata = saveFailureMetadata(ns)
        metadata["localID"] = .string(contactLocalID)
        saveLog.error("contact save failed", metadata: metadata)
        var underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        var depth = 0
        while let u = underlying, depth < 5 {
            var metadata = saveFailureMetadata(u)
            metadata["depth"] = .stringConvertible(depth)
            saveLog.error("contact save underlying", metadata: metadata)
            underlying = u.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
    }

    /// What one level of a save error may put in the log. `userInfo` values stay
    /// out: `CNErrorUserInfoAffectedRecordsKey` holds the whole contact, with its
    /// name, phone numbers, and email addresses. The key names still show whether
    /// an undocumented key such as `NSUnderlyingException` reached us, and the key
    /// paths and validation codes name what Contacts rejected.
    nonisolated static func saveFailureMetadata(_ error: NSError) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "domain": .string(error.domain),
            "code": .stringConvertible(error.code),
            "localizedDescription": .string(error.localizedDescription),
            "userInfoKeys": .string(error.userInfo.keys.sorted().joined(separator: ",")),
        ]
        if let keyPaths = error.userInfo[CNErrorUserInfoKeyPathsKey] as? [String] {
            metadata["keyPaths"] = .string(keyPaths.joined(separator: ","))
        }
        if let validationErrors = error.userInfo[CNErrorUserInfoValidationErrorsKey] as? [NSError] {
            // A code 300 error keeps its key paths only on these nested errors.
            metadata["validationErrors"] = .string(validationErrors.map { validation in
                let keyPaths = validation.userInfo[CNErrorUserInfoKeyPathsKey] as? [String] ?? []
                return "\(validation.domain)#\(validation.code)[\(keyPaths.joined(separator: "+"))]"
            }.joined(separator: ","))
        }
        return metadata
    }

    public func delete(localID: String) async throws {
        try await runOnWorkQueue { store in
            let cn: CNContact
            do {
                cn = try store.unifiedContact(
                    withIdentifier: localID,
                    keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
                )
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw ContactStoreError.contactNotFound(localID: localID)
            }
            // mutableCopy() on a CNContact always returns CNMutableContact.
            let mutable = cn.mutableCopy() as! CNMutableContact
            let req = Self.makeSaveRequest()
            req.delete(mutable)
            try store.execute(req)
        }
    }

    public func changes(since token: Data?) async throws -> ContactChangeSet {
        try await runOnWorkQueue { store in
            // nil token ⇒ first run (or cursor loss). The delta from the dawn of
            // history isn't a meaningful "what changed for you" set, and the
            // caller baselines via a full reload regardless — so skip the history
            // fetch entirely (it would materialize the ENTIRE recorded history
            // just to discard it) and hand back the current token plus
            // requiresFullReload. `currentHistoryToken` is a cheap property read,
            // not an enumeration.
            if token == nil {
                let baseline = (store.currentHistoryToken as Data?) ?? Data()
                return ContactChangeSet(
                    changes: [],
                    newToken: baseline,
                    requiresFullReload: true
                )
            }

            // Our own writes are tagged with this author (every CNSaveRequest
            // routes through makeSaveRequest), so they never surface in the
            // delta.
            return try Self.historyChanges(store: store, since: token, excludingOwnWrites: true)
        }
    }

    /// The history since a contact list snapshot's token, own writes
    /// included: the repository applied them after that snapshot was taken,
    /// so the snapshot does not reflect them.
    public func listSnapshotChanges(since token: Data) async throws -> ContactChangeSet {
        try await run(onLaunchProofQueue: true) { store in
            try Self.historyChanges(store: store, since: token, excludingOwnWrites: false)
        }
    }

    private static func historyChanges(
        store: CNContactStore,
        since token: Data?,
        excludingOwnWrites: Bool
    ) throws -> ContactChangeSet {
        let request = CNChangeHistoryFetchRequest()
        // The token is opaque `Data`; pass it straight through. nil here
        // means "from the beginning" per Apple's contract.
        request.startingToken = token
        if excludingOwnWrites {
            request.excludedTransactionAuthors = [Self.transactionAuthor]
        }
        // Group / membership churn must never enter the contact delta.
        request.includeGroupChanges = false

        // Per TN3149 the enumeration is visitor-driven; token invalidation /
        // first-run / truncation arrives as a DropEverything event in the
        // stream, NOT a thrown error. Genuine I/O / auth failures still throw
        // and propagate. The fetch goes through the ObjC shim because the
        // underlying enumeratorForChangeHistoryFetchRequest call is
        // Swift-unavailable.
        let visitor = ChangeHistoryVisitor()
        var fetchedToken: NSData?
        let events = try Self.runChangeHistoryFetch(store: store, request: request, token: &fetchedToken)
        // Each event dispatches itself to the matching visitor method via
        // `acceptEventVisitor:`, preserving history order.
        for event in events {
            event.accept(visitor)
        }

        // currentHistoryToken can be nil on an empty store; persist Data()
        // in that case so the cursor is still a stable, advanceable value.
        let newToken = (fetchedToken as Data?) ?? Data()
        // A nil token never reaches here (`changes(since:)` returns early,
        // `listSnapshotChanges` takes a non-optional one), so a full reload is
        // required only when the history stream dropped everything (token
        // invalidation / truncation) — in which case the partial delta is
        // meaningless and the caller rebuilds from a full reload.
        let requiresFullReload = visitor.droppedEverything
        let changes = requiresFullReload ? [] : visitor.changes
        return ContactChangeSet(
            changes: changes,
            newToken: newToken,
            requiresFullReload: requiresFullReload
        )
    }

    public func loadImageData(localID: String) async throws -> Data? {
        try await runOnWorkQueue { store in
            do {
                let cn = try store.unifiedContact(withIdentifier: localID, keysToFetch: Self.imageKeys)
                return cn.imageData
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw ContactStoreError.contactNotFound(localID: localID)
            }
        }
    }

    public func loadThumbnailImageData(localID: String) async throws -> Data? {
        try await runOnWorkQueue { store in
            do {
                let cn = try store.unifiedContact(withIdentifier: localID, keysToFetch: Self.thumbnailKeys)
                return cn.thumbnailImageData
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw ContactStoreError.contactNotFound(localID: localID)
            }
        }
    }

    public func setImageData(localID: String, imageData: Data?) async throws {
        try await runOnWorkQueue { store in
            let cn: CNContact
            do {
                // Fetch with only the image key so the mutableCopy carries just
                // that key: the `update` writes ONLY the photo, leaving every
                // other field untouched (the OS regenerates the thumbnail from
                // the new full-size bytes).
                cn = try store.unifiedContact(withIdentifier: localID, keysToFetch: Self.imageKeys)
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw ContactStoreError.contactNotFound(localID: localID)
            }
            // mutableCopy() on a CNContact always returns CNMutableContact.
            let mutable = cn.mutableCopy() as! CNMutableContact
            mutable.imageData = imageData
            let request = Self.makeSaveRequest()
            request.update(mutable)
            do {
                try store.execute(request)
            } catch {
                // Same breadcrumb as `save(_:)` above: log the full
                // Cocoa/CNError chain, then re-throw the original error
                // unchanged so the caller's error categorization/alert is
                // unaffected.
                Self.logSaveFailure(error, contactLocalID: localID)
                throw error
            }
        }
    }

    // MARK: - Groups

    public func fetchAllGroups() async throws -> [ContactGroup] {
        try await runOnWorkQueue { store in
            let cnGroups = try store.groups(matching: nil)
            return cnGroups.map { ContactGroup(localID: $0.identifier, name: $0.name) }
        }
    }

    public func fetchGroup(localID: String) async throws -> ContactGroup? {
        try await runOnWorkQueue { store in
            let predicate = CNGroup.predicateForGroups(withIdentifiers: [localID])
            let cnGroups = try store.groups(matching: predicate)
            guard let g = cnGroups.first else { return nil }
            return ContactGroup(localID: g.identifier, name: g.name)
        }
    }

    public func createGroup(name: String) async throws -> ContactGroup {
        try await runOnWorkQueue { store in
            let mutable = CNMutableGroup()
            mutable.name = name
            let req = Self.makeSaveRequest()
            req.add(mutable, toContainerWithIdentifier: nil)
            try store.execute(req)
            // `identifier` is assigned by Contacts at execute() time and is
            // readable on the same CNMutableGroup instance afterwards.
            return ContactGroup(localID: mutable.identifier, name: mutable.name)
        }
    }

    public func renameGroup(localID: String, to name: String) async throws {
        try await runOnWorkQueue { store in
            let predicate = CNGroup.predicateForGroups(withIdentifiers: [localID])
            let cnGroups = try store.groups(matching: predicate)
            guard let cn = cnGroups.first else {
                throw ContactStoreError.groupNotFound(localID: localID)
            }
            // mutableCopy() on a CNGroup always returns CNMutableGroup.
            let mutable = cn.mutableCopy() as! CNMutableGroup
            mutable.name = name
            let req = Self.makeSaveRequest()
            req.update(mutable)
            try store.execute(req)
        }
    }

    public func deleteGroup(localID: String) async throws {
        try await runOnWorkQueue { store in
            let predicate = CNGroup.predicateForGroups(withIdentifiers: [localID])
            let cnGroups = try store.groups(matching: predicate)
            guard let cn = cnGroups.first else {
                throw ContactStoreError.groupNotFound(localID: localID)
            }
            let mutable = cn.mutableCopy() as! CNMutableGroup
            let req = Self.makeSaveRequest()
            req.delete(mutable)
            try store.execute(req)
        }
    }

    public func fetchMembers(ofGroup groupLocalID: String) async throws -> [Contact] {
        try await runOnWorkQueue { store in
            // Verify the group exists so callers get a typed error instead
            // of an empty array when they pass a bad id.
            let groupPredicate = CNGroup.predicateForGroups(withIdentifiers: [groupLocalID])
            let cnGroups = try store.groups(matching: groupPredicate)
            guard cnGroups.first != nil else {
                throw ContactStoreError.groupNotFound(localID: groupLocalID)
            }
            let membersPredicate = CNContact.predicateForContactsInGroup(withIdentifier: groupLocalID)
            let cnContacts = try store.unifiedContacts(matching: membersPredicate, keysToFetch: Self.keys)
            return cnContacts.map(Self.toContact)
        }
    }

    /// Identifier-only membership read. Deliberately the SAME call, predicate,
    /// and unification as `fetchMembers` — `unifiedContacts(matching:keysToFetch:)`
    /// with `predicateForContactsInGroup` — narrowed to `CNContactIdentifierKey`.
    /// `keysToFetch` selects which PROPERTIES are faulted in; it does not change
    /// which records match or how Contacts unifies them, so each returned
    /// `identifier` is bit-for-bit the `localID` `fetchMembers` would report for
    /// that member (`toContact` maps `c.identifier` → `Contact.localID`). That
    /// equivalence is the whole point: callers compare these ids against a
    /// `Contact` they already hold.
    public func fetchMemberLocalIDs(ofGroup groupLocalID: String) async throws -> [String] {
        try await runOnWorkQueue { store in
            // Same fail-fast as `fetchMembers`: a bad group id is a typed error,
            // never an empty list that reads as "an empty group."
            let groupPredicate = CNGroup.predicateForGroups(withIdentifiers: [groupLocalID])
            let cnGroups = try store.groups(matching: groupPredicate)
            guard cnGroups.first != nil else {
                throw ContactStoreError.groupNotFound(localID: groupLocalID)
            }
            let membersPredicate = CNContact.predicateForContactsInGroup(withIdentifier: groupLocalID)
            let cnContacts = try store.unifiedContacts(
                matching: membersPredicate,
                keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
            )
            return cnContacts.map(\.identifier)
        }
    }

    public func fetchGroupMemberships(contactLocalID: String) async throws -> [ContactGroup] {
        try await runOnWorkQueue { store in
            // Confirm the contact exists so a bad id throws instead of
            // returning an empty list. groupsContainingContact has no built-in
            // existence check.
            do {
                _ = try store.unifiedContact(
                    withIdentifier: contactLocalID,
                    keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
                )
            } catch let error as CNError where error.code == .recordDoesNotExist {
                throw ContactStoreError.contactNotFound(localID: contactLocalID)
            }
            // Walk all groups and filter by membership. CNGroup has no direct
            // "groups containing contact" API, so this is the supported path.
            let allGroups = try store.groups(matching: nil)
            var memberships: [ContactGroup] = []
            for g in allGroups {
                let membersPredicate = CNContact.predicateForContactsInGroup(withIdentifier: g.identifier)
                let members = try store.unifiedContacts(
                    matching: membersPredicate,
                    keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
                )
                if members.contains(where: { $0.identifier == contactLocalID }) {
                    memberships.append(ContactGroup(localID: g.identifier, name: g.name))
                }
            }
            return memberships
        }
    }

    public func addMember(contactLocalID: String, toGroup groupLocalID: String) async throws {
        try await runOnWorkQueue { store in
            let (contact, group) = try Self.resolveContactAndGroup(
                contactLocalID: contactLocalID,
                groupLocalID: groupLocalID,
                store: store
            )
            let req = Self.makeSaveRequest()
            req.addMember(contact, to: group)
            try store.execute(req)
        }
    }

    public func removeMember(contactLocalID: String, fromGroup groupLocalID: String) async throws {
        try await runOnWorkQueue { store in
            let (contact, group) = try Self.resolveContactAndGroup(
                contactLocalID: contactLocalID,
                groupLocalID: groupLocalID,
                store: store
            )
            let req = Self.makeSaveRequest()
            req.removeMember(contact, from: group)
            try store.execute(req)
        }
    }

    private static func resolveContactAndGroup(
        contactLocalID: String,
        groupLocalID: String,
        store: CNContactStore
    ) throws -> (CNContact, CNGroup) {
        let contact: CNContact
        do {
            contact = try store.unifiedContact(
                withIdentifier: contactLocalID,
                keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
            )
        } catch let error as CNError where error.code == .recordDoesNotExist {
            throw ContactStoreError.contactNotFound(localID: contactLocalID)
        }
        let groupPredicate = CNGroup.predicateForGroups(withIdentifiers: [groupLocalID])
        let cnGroups = try store.groups(matching: groupPredicate)
        guard let group = cnGroups.first else {
            throw ContactStoreError.groupNotFound(localID: groupLocalID)
        }
        return (contact, group)
    }

    /// Calls the Objective-C shim that performs the Swift-unavailable
    /// `enumeratorForChangeHistoryFetchRequest:error:` fetch, translating the
    /// C-style `NSError` out-parameter into a Swift throw. Returns the ordered
    /// change-history events; `token` is set to the resulting history token.
    private static func runChangeHistoryFetch(
        store: CNContactStore,
        request: CNChangeHistoryFetchRequest,
        token: inout NSData?
    ) throws -> [CNChangeHistoryEvent] {
        var error: NSError?
        let events = GWSyncFetchContactChangeHistory(store, request, &token, &error)
        if let error {
            throw error
        }
        return events ?? []
    }

    /// Bridge the blocking `CNContactStore` call onto `workQueue` and suspend
    /// the actor until it returns. Freeing the actor's thread for the
    /// synchronous CN/XPC work is what keeps a `@MainActor` caller's high-QoS
    /// Task off a lower-QoS actor executor (the priority-inversion warning).
    private func runOnWorkQueue<T>(
        _ work: @escaping @Sendable (CNContactStore) throws -> sending T
    ) async throws -> sending T {
        try await run(onLaunchProofQueue: false, work)
    }

    /// `runOnWorkQueue`, or for the launch proof's reads, the same on
    /// `launchProofQueue` with `launchProofStore`.
    private func run<T>(
        onLaunchProofQueue: Bool,
        _ work: @escaping @Sendable (CNContactStore) throws -> sending T
    ) async throws -> sending T {
        let store = onLaunchProofQueue ? self.launchProofStore : self.store
        let queue = onLaunchProofQueue ? launchProofQueue : workQueue
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                do {
                    let value = try work(store)
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // The CN→Contact and Contact→CN mapping pair. Internal (not private) so
    // @testable tests can drive both directions against in-memory
    // CNMutableContact fixtures — constructing CN objects needs no Contacts
    // permission; only store fetches/saves do.
    static func toContact(_ c: CNContact) -> Contact {
        Contact(
            localID: c.identifier,
            contactType: c.contactType == .organization ? .organization : .person,
            namePrefix: c.namePrefix,
            givenName: c.givenName,
            middleName: c.middleName,
            familyName: c.familyName,
            previousFamilyName: c.previousFamilyName,
            nameSuffix: c.nameSuffix,
            nickname: c.nickname,
            phoneticGivenName: c.phoneticGivenName,
            phoneticMiddleName: c.phoneticMiddleName,
            phoneticFamilyName: c.phoneticFamilyName,
            jobTitle: c.jobTitle,
            departmentName: c.departmentName,
            organizationName: c.organizationName,
            phoneticOrganizationName: c.phoneticOrganizationName,
            note: c.note ?? "",
            phoneNumbers: c.phoneNumbers.map { LabeledValue(label: $0.label ?? "", value: $0.value.stringValue) },
            emailAddresses: c.emailAddresses.map { LabeledValue(label: $0.label ?? "", value: $0.value as String) },
            postalAddresses: c.postalAddresses.map {
                LabeledPostalAddress(
                    label: $0.label ?? "",
                    value: PostalAddress(
                        street: $0.value.street,
                        subLocality: $0.value.subLocality,
                        city: $0.value.city,
                        subAdministrativeArea: $0.value.subAdministrativeArea,
                        state: $0.value.state,
                        postalCode: $0.value.postalCode,
                        country: $0.value.country,
                        isoCountryCode: $0.value.isoCountryCode
                    )
                )
            },
            urlAddresses: c.urlAddresses.map { LabeledValue(label: $0.label ?? "", value: $0.value as String) },
            birthday: c.birthday,
            nonGregorianBirthday: c.nonGregorianBirthday,
            dates: c.dates.map { LabeledDate(label: $0.label ?? "", value: $0.value as DateComponents) },
            socialProfiles: c.socialProfiles.map {
                LabeledSocialProfile(
                    label: $0.label ?? "",
                    value: SocialProfile(
                        urlString: $0.value.urlString,
                        username: $0.value.username,
                        userIdentifier: $0.value.userIdentifier,
                        service: $0.value.service
                    )
                )
            },
            instantMessageAddresses: c.instantMessageAddresses.map {
                LabeledInstantMessageAddress(
                    label: $0.label ?? "",
                    value: InstantMessageAddress(
                        username: $0.value.username,
                        service: $0.value.service
                    )
                )
            },
            contactRelations: c.contactRelations.map {
                LabeledContactRelation(
                    label: $0.label ?? "",
                    value: ContactRelation(name: $0.value.name)
                )
            },
            imageDataAvailable: c.imageDataAvailable
        )
    }

    // See `toContact` above for the internal-for-@testable rationale.
    static func apply(_ contact: Contact, to mutable: CNMutableContact) {
        mutable.contactType = contact.contactType == .organization ? .organization : .person

        mutable.namePrefix = contact.namePrefix
        mutable.givenName = contact.givenName
        mutable.middleName = contact.middleName
        mutable.familyName = contact.familyName
        mutable.previousFamilyName = contact.previousFamilyName
        mutable.nameSuffix = contact.nameSuffix
        mutable.nickname = contact.nickname
        mutable.phoneticGivenName = contact.phoneticGivenName
        mutable.phoneticMiddleName = contact.phoneticMiddleName
        mutable.phoneticFamilyName = contact.phoneticFamilyName

        mutable.jobTitle = contact.jobTitle
        mutable.departmentName = contact.departmentName
        mutable.organizationName = contact.organizationName
        mutable.phoneticOrganizationName = contact.phoneticOrganizationName
        mutable.note = contact.note

        mutable.phoneNumbers = contact.phoneNumbers.map {
            CNLabeledValue(label: $0.label.isEmpty ? nil : $0.label, value: CNPhoneNumber(stringValue: $0.value))
        }
        mutable.emailAddresses = contact.emailAddresses.map {
            CNLabeledValue(label: $0.label.isEmpty ? nil : $0.label, value: $0.value as NSString)
        }
        mutable.postalAddresses = contact.postalAddresses.map { lv -> CNLabeledValue<CNPostalAddress> in
            let addr = CNMutablePostalAddress()
            addr.street = lv.value.street
            addr.subLocality = lv.value.subLocality
            addr.city = lv.value.city
            addr.subAdministrativeArea = lv.value.subAdministrativeArea
            addr.state = lv.value.state
            addr.postalCode = lv.value.postalCode
            addr.country = lv.value.country
            addr.isoCountryCode = lv.value.isoCountryCode
            return CNLabeledValue(label: lv.label.isEmpty ? nil : lv.label, value: addr)
        }
        mutable.urlAddresses = contact.urlAddresses.map {
            CNLabeledValue(label: $0.label.isEmpty ? nil : $0.label, value: $0.value as NSString)
        }

        mutable.birthday = contact.birthday
        mutable.nonGregorianBirthday = contact.nonGregorianBirthday
        mutable.dates = contact.dates.map { lv -> CNLabeledValue<NSDateComponents> in
            CNLabeledValue(label: lv.label.isEmpty ? nil : lv.label, value: lv.value as NSDateComponents)
        }

        mutable.socialProfiles = contact.socialProfiles.map { lv -> CNLabeledValue<CNSocialProfile> in
            let sp = CNSocialProfile(
                urlString: lv.value.urlString,
                username: lv.value.username,
                userIdentifier: lv.value.userIdentifier,
                service: lv.value.service
            )
            return CNLabeledValue(label: lv.label.isEmpty ? nil : lv.label, value: sp)
        }
        mutable.instantMessageAddresses = contact.instantMessageAddresses.map { lv -> CNLabeledValue<CNInstantMessageAddress> in
            let im = CNInstantMessageAddress(username: lv.value.username, service: lv.value.service)
            return CNLabeledValue(label: lv.label.isEmpty ? nil : lv.label, value: im)
        }
        mutable.contactRelations = contact.contactRelations.map { lv -> CNLabeledValue<CNContactRelation> in
            CNLabeledValue(label: lv.label.isEmpty ? nil : lv.label, value: CNContactRelation(name: lv.value.name))
        }

        // imageData / thumbnailImageData are not written here — the caller owns
        // them via a separate path. Leaving them untouched means a round-trip
        // read/modify/write preserves whatever bytes already exist on the
        // contact.
    }
}

/// Accumulates a contact change delta from the change-history enumeration.
/// Each `CNChangeHistoryEvent.accept(_:)` dispatches to the matching `visit`
/// method below, recording events in history order. Add and update both
/// collapse to `.updated`; delete becomes `.deleted`; drop-everything sets the
/// `droppedEverything` flag (the caller then forces a full reload). Group and
/// membership callbacks are intentionally unimplemented — the fetch request
/// sets `includeGroupChanges = false`, so they never fire.
private final class ChangeHistoryVisitor: NSObject, CNChangeHistoryEventVisitor {
    private(set) var changes: [ContactChange] = []
    private(set) var droppedEverything = false

    func visit(_ event: CNChangeHistoryAddContactEvent) {
        changes.append(.updated(localID: event.contact.identifier))
    }

    func visit(_ event: CNChangeHistoryUpdateContactEvent) {
        changes.append(.updated(localID: event.contact.identifier))
    }

    func visit(_ event: CNChangeHistoryDeleteContactEvent) {
        changes.append(.deleted(localID: event.contactIdentifier))
    }

    func visit(_ event: CNChangeHistoryDropEverythingEvent) {
        // Token invalidation / first-run / history truncation. The partial
        // delta is meaningless from here; clear it and signal a full reload.
        droppedEverything = true
        changes.removeAll()
    }
}

#endif
