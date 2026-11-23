import Foundation
import Logging

public extension Notification.Name {
    /// Posted when `ContactsRepository` publishes its provisional list rows:
    /// the rows saved on an earlier launch, proved current (or corrected)
    /// against the Contacts change history, shown before the launch's full
    /// fetch lands. See docs/contact-list-cache.md.
    ///
    /// Deliberately NOT `.contactsRepositoryDidReload`: `contacts`, its
    /// lookups and `hasCompletedInitialLoad` are untouched, so nothing that
    /// waits for the real data (state restoration, the Mail bridge, an open
    /// card) can mistake this for it. Only the lists that paint those rows
    /// observe it — People, Organizations, Favorites and the Mac sidebar,
    /// through `peopleSectionIDs`, `organizationRowSectionIDs`,
    /// `phantomOrganizations`, `favoriteListItems(…,
    /// includingProvisionalContacts: true)` and `listContact(id:)`. The full
    /// fetch's `.contactsRepositoryDidReload` follows and replaces these rows.
    /// `object` is the posting repository.
    static let contactsRepositoryProvisionalListDidChange =
        Notification.Name("ContactsRepositoryProvisionalListDidChange")
}

/// The cached rows a launch paints before its first full fetch lands, with the
/// same identity lookups as the repository's real cache. Each `Contact` holds
/// only a list row's values (`ContactListSnapshot.Row.contact`).
struct ProvisionalContactList {
    let contacts: [Contact]
    private let byLocalID: [String: Contact]
    private let guessWhoIDToLocalID: [String: String]

    init(_ contacts: [Contact]) {
        self.contacts = contacts
        var byLocalID: [String: Contact] = [:]
        var byGuessWhoID: [String: String] = [:]
        byLocalID.reserveCapacity(contacts.count)
        for contact in contacts {
            byLocalID[contact.localID] = contact
            if let guessWhoID = ContactID(contact: contact).guessWhoID {
                byGuessWhoID[guessWhoID] = contact.localID
            }
        }
        self.byLocalID = byLocalID
        self.guessWhoIDToLocalID = byGuessWhoID
    }

    /// Same resolution as `ContactsRepository.contact(id:)`: GuessWho ID first,
    /// then the Contacts identifier.
    func contact(id: ContactID) -> Contact? {
        if let guessWhoID = id.guessWhoID, let localID = guessWhoIDToLocalID[guessWhoID] {
            return byLocalID[localID]
        }
        return byLocalID[id.localID]
    }

    /// Same as `ContactsRepository.contact(guessWhoID:)`.
    func contact(guessWhoID: String) -> Contact? {
        guessWhoIDToLocalID[guessWhoID.lowercased()].flatMap { byLocalID[$0] }
    }
}

/// The repository's bookkeeping for the cache, kept in one stored property.
/// Touched only on the main actor, from `ContactsRepository`.
final class ContactListCacheState {
    /// The launch pipeline started by `prefetchForLaunch()`, until the first
    /// reload takes it.
    var launchProvisional: Task<ContactListLaunch.Proof, Never>?
    /// Whether seed thumbnails may be written: set by the launch proof and by
    /// every snapshot save from the access they found, so nothing is written
    /// before full access was seen, and nothing after it was lost.
    var seedWritesAllowed = false
    /// The sidecar walk `prefetchForLaunch()` started, until the first reload
    /// adopts it (`ContactsRepository.EarlyProjectionWalk`).
    var launchWalk: ContactsRepository.EarlyProjectionWalk?
    /// The rows on screen before the first full fetch lands; nil after.
    var provisional: ProvisionalContactList?
    /// The launch reload's cached paint, running beside its fetch; the
    /// fetch's return cancels it. Kept for `waitForLaunchPaintForTesting()`.
    var launchPaint: Task<Void, Never>?
    /// The launch prefetch's fetch finished: the reload normally takes its
    /// result at once (unless a store change since makes it fetch again), so
    /// the cached rows are no longer worth painting either way.
    var launchFetchLanded = false
    /// The last snapshot write (first, the launch proof), so writes land in
    /// order.
    var saveTail: Task<Void, Never>?
}

/// The launch half of the cache: load the snapshot and prove it current
/// against the Contacts change history before anything is shown.
enum ContactListLaunch {
    /// A delta with more updated records than one batched read
    /// (`CNContactStoreAdapter.maximumBatchSize`) is cheaper to settle with
    /// the full fetch that follows anyway.
    static let maximumReplayedUpdates = 250

    private static let log = Logger(label: "sync.contact-list-cache")

    /// What a launch's proof found.
    struct Proof: Sendable {
        /// The rows to paint, or nil to take the uncached path.
        var rows: [Contact]?
        /// Contacts access was full; seed thumbnails may be written.
        var accessIsFull: Bool
    }

    /// The rows to paint, or none to take the uncached path. Runs off the
    /// main actor. In order: Contacts access must be full; the snapshot must
    /// load and pass its checks; the iCloud and Contacts-account fingerprints
    /// must match; the change history since its token must be readable and
    /// must not have been reset; and any records it updated are re-read in one
    /// batch. Then the delta is replayed onto the rows. Every failure that
    /// says the cache is wrong (not merely unreadable right now) wipes it.
    ///
    /// Seed thumbnails survive only a replayed delta: it alone names the
    /// contacts whose photos changed since they were saved. Every other
    /// outcome deletes them, and the lists earn them back as rows load.
    static func prepare(store: ContactStoreProtocol, cache: ContactListCache) async -> Proof {
        var clock = ReloadPhaseClock()
        var metadata: Logger.Metadata = [:]
        var accessIsFull = false
        func finish(_ outcome: String, wipe: Bool = false, keepsSeeds: Bool = false) -> Proof {
            if wipe {
                cache.wipe(reason: outcome)
            } else if !keepsSeeds {
                cache.wipeThumbnails(reason: outcome)
            }
            metadata["outcome"] = .string(outcome)
            metadata["totalMs"] = .string(String(format: "%.1f", clock.totalMilliseconds))
            for phase in clock.phases { metadata[phase.key] = .string(String(format: "%.1f", phase.milliseconds)) }
            log.info("contact list cache launch", metadata: metadata)
            return Proof(rows: nil, accessIsFull: accessIsFull)
        }
        #if canImport(os)
        let signpost = SyncSignpost.signposter.beginInterval("contacts_list_cache_launch")
        defer { SyncSignpost.signposter.endInterval("contacts_list_cache_launch", signpost) }
        #endif

        let access = await store.contactsAccessLevel()
        accessIsFull = access == .full
        guard access == .full else {
            // Limited access, a denial or a revoked grant: nothing cached may
            // be read, and nothing written under full access may linger.
            return finish("access-\(access)", wipe: true)
        }

        let load = cache.loadSnapshot()
        clock.lap("readMs")
        let snapshot: ContactListSnapshot
        switch load {
        case .missing: return finish("missing")
        case .unreadable: return finish("unreadable")
        case .rejected(let reason): return finish("rejected-\(reason)")
        case .loaded(let loaded): snapshot = loaded
        }
        metadata["rows"] = .stringConvertible(snapshot.rows.count)

        guard snapshot.iCloudFingerprint == cache.iCloudFingerprint else {
            return finish("icloud-account-changed", wipe: true)
        }
        do {
            let sources = try await store.listSnapshotSources()
            guard snapshot.accountsFingerprint == ContactListCache.accountsFingerprint(sources) else {
                return finish("contacts-accounts-changed", wipe: true)
            }
        } catch {
            metadata.merge(error.logMetadata()) { _, new in new }
            return finish("accounts-read-failed")
        }
        clock.lap("accountsMs")

        let delta: ContactChangeSet
        do {
            delta = try await store.listSnapshotChanges(since: snapshot.historyToken)
        } catch {
            metadata.merge(error.logMetadata()) { _, new in new }
            return finish("history-read-failed")
        }
        clock.lap("historyMs")
        guard !delta.requiresFullReload else {
            // Expired token, truncated history, or a reset database: the rows
            // can't be proved current, and may not be this book at all.
            return finish("history-reset", wipe: true)
        }

        // Re-read only records whose LAST change is an update: one updated
        // and then deleted while the app was closed ends removed either way,
        // and reading it would only miss the batch and cost a single read.
        var order: [String] = []
        var lastIsUpdate: [String: Bool] = [:]
        for change in delta.changes {
            let (localID, isUpdate): (String, Bool)
            switch change {
            case .updated(let id): (localID, isUpdate) = (id, true)
            case .deleted(let id): (localID, isUpdate) = (id, false)
            }
            if lastIsUpdate.updateValue(isUpdate, forKey: localID) == nil { order.append(localID) }
        }
        let changedIDs = Set(order)
        let updatedIDs = order.filter { lastIsUpdate[$0] == true }
        metadata["changes"] = .stringConvertible(delta.changes.count)
        metadata["updated"] = .stringConvertible(updatedIDs.count)
        guard updatedIDs.count <= maximumReplayedUpdates else {
            return finish("too-many-changes")
        }

        var fetched: [String: Contact] = [:]
        if !updatedIDs.isEmpty {
            do {
                fetched = try await store.listSnapshotContacts(localIDs: updatedIDs)
            } catch {
                metadata.merge(error.logMetadata()) { _, new in new }
                return finish("refetch-failed")
            }
        }
        clock.lap("refetchMs")

        let before = snapshot.rows.map(\.contact)
        let contacts = ContactListSnapshot.replay(delta.changes, fetched: fetched, ontoContacts: before)
        // A changed contact's seed photo may be stale; drop it before anything
        // can paint it. Both its old and new identity, since a merge or a
        // first GuessWho write moves it.
        var staleKeys: Set<String> = []
        for contact in before where changedIDs.contains(contact.localID) {
            staleKeys.insert(ContactID(contact: contact).effectiveID)
        }
        for (localID, contact) in fetched where changedIDs.contains(localID) {
            staleKeys.insert(ContactID(contact: contact).effectiveID)
        }
        for key in staleKeys { cache.removeThumbnailSeed(forKey: key) }
        clock.lap("replayMs")
        metadata["shownRows"] = .stringConvertible(contacts.count)
        _ = finish("used", keepsSeeds: true)
        return Proof(rows: contacts, accessIsFull: true)
    }
}
