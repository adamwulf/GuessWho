import Foundation

public protocol ContactStoreProtocol: Actor {
    // Each method is `async throws` so adapter implementations can
    // bridge the underlying synchronous, XPC-blocking Contacts framework
    // calls onto a dedicated `.userInitiated` queue via a continuation
    // without holding the actor's executor thread. A plain `throws`
    // shape would block the actor through the duration of the CN call
    // and reintroduce the priority inversion the bridge is here to fix.
    func fetchAll() async throws -> [Contact]
    func fetch(localID: String) async throws -> Contact?
    func save(_ contact: Contact) async throws
    func delete(localID: String) async throws

    /// All Contacts accounts available to the store, in store order.
    func fetchSources() async throws -> [ContactSource]

    /// Every Contacts account containing a card that contributes to the
    /// unified contact identified by `localID`, in store order.
    func sources(forContactLocalID localID: String) async throws -> [ContactSource]

    /// Create a brand-new record from `contact` (whose `localID` is ignored)
    /// and return the created record re-read from the store, carrying the
    /// store-issued `localID`. `save(_:)` also inserts when the `localID`
    /// doesn't resolve, but it can't tell the caller the new identity — use
    /// this when follow-up work needs to address the created record.
    func create(_ contact: Contact) async throws -> Contact

    // MARK: - Authorization
    //
    // The store owns the one true backing object (`CNContactStore`), so the
    // permission request runs here rather than in a second store the app
    // constructs. Both surface a neutral `StoreAuthorizationStatus` so the app
    // target never imports `Contacts` just to read permission state.

    /// Current contacts authorization, with `.limited` collapsed to
    /// `.authorized`. A cheap system-state read; does not enumerate the store.
    func contactsAuthorizationStatus() async -> StoreAuthorizationStatus

    /// Prompt for contacts access (no-op at the OS level if already decided)
    /// and return the resulting `StoreAccessResult`. Runs the request on this
    /// store. A thrown request surfaces as `.denied` with a non-nil
    /// `failureDescription` so the caller can restore its error-state write.
    func requestContactsAccess() async -> StoreAccessResult

    // Reads the change history since `token` (an opaque cursor previously
    // returned in `ContactChangeSet.newToken`). A `nil` token means "from the
    // beginning" — the result baselines with `requiresFullReload == true`.
    // Our own writes are excluded from the delta (tagged with a transaction
    // author at write time); only external mutations surface. See
    // `ContactChangeSet` for the ordering and full-reload contract.
    func changes(since token: Data?) async throws -> ContactChangeSet

    /// Invalidate any in-flight `fetchAll()` coalescing so the NEXT caller starts
    /// a fresh underlying fetch instead of joining a flight that began before an
    /// external store change. `ContactChangeWatcher` calls this the moment it
    /// observes a `.CNContactStoreDidChange`, BEFORE it posts the full-reload
    /// notification, so the change-driven recovery reload observes post-change
    /// contacts rather than re-serving the pre-change snapshot. Callers already
    /// awaiting the pre-change flight finish it safely. Stores without fetch
    /// coalescing (e.g. the in-memory test store) inherit the no-op default.
    func invalidateInFlightFetchAll() async

    // Image bytes are loaded on demand so bulk fetches don't pay the cost.
    // - Contact does not exist          → throws ContactStoreError.contactNotFound
    // - Contact exists, no image bytes  → returns nil
    // - Contact exists, bytes available → returns the bytes
    func loadImageData(localID: String) async throws -> Data?
    func loadThumbnailImageData(localID: String) async throws -> Data?

    // Batched reads; see "Batched reads" below. Declared here (not only in
    // the extension) so a conformer's override is what a caller holding a
    // `ContactStoreProtocol` reaches; the extension supplies the defaults.
    func fetch(localIDs: [String]) async throws -> [String: Contact]
    func loadThumbnailImageData(localIDs: [String]) async throws -> [String: Data?]

    /// Write (or clear, with `nil`) the contact's photo bytes. Image bytes are
    /// owned on this dedicated path rather than through `save(_:)` — the latter
    /// deliberately preserves whatever bytes already exist so a field
    /// round-trip never disturbs the photo. Setting `imageData` writes the
    /// full-size photo; the OS derives the thumbnail. Throws
    /// `ContactStoreError.contactNotFound` when `localID` does not resolve.
    func setImageData(localID: String, imageData: Data?) async throws

    // Groups — mirror Contacts.app groups. The sidecar does not mirror group
    // metadata; these methods read/write Contacts directly. Group identity
    // is the `localID` issued by Contacts at create time.
    //
    // Lookup-by-id throws `ContactStoreError.groupNotFound` when the id does
    // not exist; `fetchGroup` returns `nil` (mirrors `fetch(localID:)`).
    // Membership mutation throws `contactNotFound` / `groupNotFound` as
    // appropriate. `InMemoryContactStore` treats add-already-member and
    // remove-non-member as no-ops; `CNContactStoreAdapter` forwards directly
    // to `CNSaveRequest.addMember` / `removeMember`, whose Apple-documented
    // behavior on those edges is unspecified — callers that need a strict
    // contract should query membership first.
    func fetchAllGroups() async throws -> [ContactGroup]
    func fetchGroup(localID: String) async throws -> ContactGroup?
    func createGroup(name: String) async throws -> ContactGroup
    func renameGroup(localID: String, to name: String) async throws
    func deleteGroup(localID: String) async throws
    func fetchMembers(ofGroup groupLocalID: String) async throws -> [Contact]
    func fetchGroupMemberships(contactLocalID: String) async throws -> [ContactGroup]
    func addMember(contactLocalID: String, toGroup groupLocalID: String) async throws
    func removeMember(contactLocalID: String, fromGroup groupLocalID: String) async throws

    /// Just the `localID`s of the group's members — the membership question
    /// without the records. Same group-existence contract as `fetchMembers`
    /// (`groupNotFound` for an unknown id), and the ids MUST be the same ones
    /// `fetchMembers` would report on the returned contacts' `localID`, so a
    /// caller can compare them against a `Contact` it already holds.
    ///
    /// Exists because `fetchMembers` is the wrong tool for a membership TEST:
    /// it materializes every member's full record (all name/work/address/date/
    /// social/relation keys), so checking whether two people are already in a
    /// 10,000-member group would build 10,000 contacts to answer a set-membership
    /// question. `ContactsRepository`'s membership batches use this instead.
    ///
    /// Deliberately has NO protocol-extension default. Deriving one from
    /// `fetchMembers` would be correct and would spare conformers a method, but
    /// it is exactly the cost this call exists to avoid — and a store that
    /// forgot to override it would inherit that cost silently, which is the
    /// failure mode we are trying to prevent. Every conformer states its answer.
    func fetchMemberLocalIDs(ofGroup groupLocalID: String) async throws -> [String]

    // MARK: - Contact list startup cache
    //
    // See docs/research/contacts-startup-cache.md. The defaults below opt a
    // store out of the cache: no token is captured, so no snapshot is ever
    // saved, and no snapshot history can be read, so the launch takes the
    // uncached path exactly as before.

    /// Contacts permission with limited access kept apart from full access
    /// (`contactsAuthorizationStatus()` collapses the two). The cache is read
    /// and written only with `.full`.
    func contactsAccessLevel() async -> ContactsAccessLevel

    /// `fetchAll()` plus the change-history token read immediately before
    /// the enumeration, on the same serial path, so every change before the
    /// token is in the returned contacts. Shares `fetchAll()`'s single-flight
    /// where the store has one.
    func fetchAllWithHistoryToken() async throws -> ContactFetchResult

    /// The launch reload's fetch: `fetchAllWithHistoryToken()`, except that a
    /// store with a single-flight may hand back the launch prefetch's result
    /// when that fetch finished before this call, alone, with no store change
    /// signalled since it began. Used once, by the first reload.
    func fetchAllForLaunch() async throws -> ContactFetchResult

    /// The change history since `token`, for proving a cached list current.
    /// Unlike `changes(since:)` it INCLUDES GuessWho's own writes: the cache
    /// predates them, so they must replay. `requiresFullReload` means the
    /// token can't be honored (expired, truncated, database reset).
    ///
    /// This and the two `listSnapshot…` reads below are the launch proof's
    /// Contacts reads. They run BESIDE the launch's full fetch, never queued
    /// behind it or ahead of it: the cached rows paint only if the proof
    /// finishes first, and the full fetch must not wait for them.
    func listSnapshotChanges(since token: Data) async throws -> ContactChangeSet

    /// `fetchSources()` for the launch proof (see `listSnapshotChanges`).
    func listSnapshotSources() async throws -> [ContactSource]

    /// `fetch(localIDs:)` for the launch proof (see `listSnapshotChanges`).
    func listSnapshotContacts(localIDs: [String]) async throws -> [String: Contact]
}

/// Contacts permission, with limited access distinct from full access.
public enum ContactsAccessLevel: Sendable, Equatable {
    case full
    case limited
    case denied
    case restricted
    case notDetermined
}

/// One full fetch and the change-history token read just before it.
public struct ContactFetchResult: Sendable {
    public var contacts: [Contact]
    /// Nil when the store has no change history to anchor to.
    public var historyToken: Data?

    public init(contacts: [Contact], historyToken: Data?) {
        self.contacts = contacts
        self.historyToken = historyToken
    }
}

/// Defaults for stores without a change history: no token, no snapshot delta.
/// Each keeps that store's behavior exactly as before the cache existed.
public extension ContactStoreProtocol {
    func contactsAccessLevel() async -> ContactsAccessLevel {
        switch await contactsAuthorizationStatus() {
        case .authorized: return .full
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        }
    }

    func fetchAllWithHistoryToken() async throws -> ContactFetchResult {
        ContactFetchResult(contacts: try await fetchAll(), historyToken: nil)
    }

    func fetchAllForLaunch() async throws -> ContactFetchResult {
        try await fetchAllWithHistoryToken()
    }

    func listSnapshotChanges(since token: Data) async throws -> ContactChangeSet {
        ContactChangeSet(changes: [], newToken: token, requiresFullReload: true)
    }

    /// A store with no separate launch path reads its accounts as usual.
    func listSnapshotSources() async throws -> [ContactSource] {
        try await fetchSources()
    }

    /// A store with no separate launch path reads the records as usual.
    func listSnapshotContacts(localIDs: [String]) async throws -> [String: Contact] {
        try await fetch(localIDs: localIDs)
    }
}

/// Test and feature-specific stores that do not model Contacts accounts behave
/// like a store with no configured sources. Production and reusable in-memory
/// adapters provide concrete implementations.
public extension ContactStoreProtocol {
    func fetchSources() async throws -> [ContactSource] { [] }
    func sources(forContactLocalID localID: String) async throws -> [ContactSource] { [] }

    /// A store with no `fetchAll()` coalescing has no flight to invalidate, so
    /// the store-change signal is a harmless no-op. Only `CNContactStoreAdapter`
    /// (the single-flight adapter) overrides this.
    func invalidateInFlightFetchAll() async {}
}

// MARK: - Batched reads
//
// Contacts unifies every query against the whole address book, so each unified
// read pays a fixed cost that does not depend on how many records it returns
// (about 180 ms per query at 3,000 contacts on the iOS Simulator, against
// about 0.2 ms per record; see docs/research/startup-contacts-load.md). Reading
// many records one at a time pays that cost once per record. These batched
// reads let a caller pay it once per batch.
//
// Unlike `fetchMemberLocalIDs`, these DO have defaults: each default is the
// per-record loop the callers used before, so a conformer that doesn't
// override one behaves exactly as it always did, only without the batching.
// `CNContactStoreAdapter` overrides both with one query per batch.
public extension ContactStoreProtocol {
    /// The records for `localIDs`, keyed by `localID`. A `localID` that does
    /// not resolve is absent from the result. Throws when the read as a whole
    /// fails.
    func fetch(localIDs: [String]) async throws -> [String: Contact] {
        var found: [String: Contact] = [:]
        for localID in localIDs where found[localID] == nil {
            if let contact = try await fetch(localID: localID) {
                found[localID] = contact
            }
        }
        return found
    }

    /// Thumbnail bytes for `localIDs`, keyed by `localID`, with the same three
    /// outcomes as `loadThumbnailImageData(localID:)`: a contact with a
    /// thumbnail maps to its bytes, a contact without one maps to `nil`, and a
    /// `localID` that does not resolve is absent. Throws when the read as a
    /// whole fails.
    func loadThumbnailImageData(localIDs: [String]) async throws -> [String: Data?] {
        var found: [String: Data?] = [:]
        for localID in localIDs where found[localID] == nil {
            do {
                found[localID] = .some(try await loadThumbnailImageData(localID: localID))
            } catch ContactStoreError.contactNotFound(_) {
                continue
            }
        }
        return found
    }
}
