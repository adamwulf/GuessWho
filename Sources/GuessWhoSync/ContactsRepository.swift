import Foundation
import Logging
import Observation

public extension Notification.Name {
    /// Posted after a `ContactsRepository` cache mutation completes.
    /// Consumers that do not use Observation (for example UIKit diffable data
    /// sources) can observe this notification and apply one new snapshot.
    static let contactsRepositoryDidReload = Notification.Name("ContactsRepositoryDidReload")

    /// Posted after a `ContactsRepository` group-membership write LANDED in
    /// Contacts — `addContacts(_:toGroup:)`, `removeContacts(_:fromGroup:)`, or
    /// their single-contact conveniences.
    ///
    /// This is deliberately NOT `.contactsRepositoryDidReload`: membership moves
    /// neither the cached `contacts` records nor the cached `groups` array, so
    /// the reload signal would be false (and would needlessly invalidate the
    /// app's decoded-photo cache). Membership lives only in Contacts and is read
    /// on demand, so it needs its own announcement — this one.
    ///
    /// **Who should observe it.** Anything that displays a membership it read
    /// earlier and would otherwise go stale: a group's member list (re-read
    /// `members(ofGroup:)`), a contact's "groups" section (re-read
    /// `groups(containing:)`).
    ///
    /// **userInfo** — see `ContactsRepositoryGroupMembershipDidChangeKey`:
    /// - `.groupLocalID` (`String`) — the affected group's `ContactGroup.localID`.
    ///   Compare against the group you are showing and ignore the rest.
    /// - `.contactIDs` (`[ContactID]`) — the contacts whose membership ACTUALLY
    ///   changed. A contact already in the requested state is a no-op and is NOT
    ///   listed. Compare against the `ContactID` you hold; never a raw localID.
    /// - `.change` (`GroupMembershipChange`) — `.addition` or `.removal`, so an
    ///   observer can patch a row in place instead of re-reading if it prefers.
    ///
    /// `object` is the posting `ContactsRepository`, so an observer can scope to
    /// one repository; the app has exactly one. Posted on the repository's
    /// injected notification center (`.default` in production), same as
    /// `.contactsRepositoryDidReload`.
    ///
    /// **Delivery guarantees.** Posted whenever at least one write landed —
    /// INCLUDING on the partial-failure path, where it is posted BEFORE the
    /// error is thrown, because the writes that succeeded are real and must be
    /// reflected. It is NOT posted when nothing was written: an empty request, a
    /// batch in which every contact was already in the requested state, or a
    /// failure before any write (the pre-flight membership read). So a post
    /// always means "membership really moved," and its absence — even alongside
    /// a thrown error — means it did not.
    static let contactsRepositoryGroupMembershipDidChange =
        Notification.Name("ContactsRepositoryGroupMembershipDidChange")

    /// Posted when a contact's stored mail activity may have changed, so an
    /// open contact detail can re-read `mailActivities(for:)` without waiting
    /// on a global reload. Two sources:
    ///
    /// - **Local write.** `ContactsRepository.recordMailActivity(_:for:)`
    ///   posts when the contact's activity list changed: a new message, a
    ///   changed stored value, or older activities removed by retention. A
    ///   duplicate delivery that changed nothing posts nothing.
    /// - **Remote change with exact keys.** When the sidecar watcher names
    ///   exact `.contact` keys, the repository posts for the ones the cache
    ///   resolves. The watcher cannot say WHICH cells changed, so this also
    ///   fires for other edits to the same contact (a note, a timestamp) and
    ///   for the echo of this device's own writes; re-reading is cheap.
    ///
    /// A COARSE remote change (the watcher names only a kind directory, or
    /// nothing) posts only `.contactsRepositoryDidReload`, because it names no
    /// contact. A detail that shows mail activity must therefore observe BOTH
    /// notifications.
    ///
    /// Like `.contactsRepositoryGroupMembershipDidChange`, this is NOT
    /// `.contactsRepositoryDidReload`: a new mail activity moves no cached
    /// contact record. A local write that also moved `lastInteracted` ALSO
    /// posts `.contactsRepositoryDidReload` with `contactDataChanged: false`,
    /// so time-sorted lists re-render; a write that minted the contact's
    /// identity posts it with `contactDataChanged: true` instead (the cached
    /// record gained its GuessWho URL).
    ///
    /// **userInfo** — see `ContactsRepositoryMailActivityDidChangeKey`:
    /// - `.contactIDs` (`[ContactID]`) — the contacts whose activity changed.
    ///   For a local write whose caller passed a token captured before the
    ///   contact's identity was minted, the list holds BOTH that token and the
    ///   re-keyed token from the cache, so an observer holding either one
    ///   matches. Compare against the `ContactID` you hold; never a raw
    ///   identifier.
    ///
    /// Metadata only: the post never carries message content. `object` is the
    /// posting `ContactsRepository`, on its injected notification center
    /// (`.default` in production).
    static let contactsRepositoryMailActivityDidChange =
        Notification.Name("ContactsRepositoryMailActivityDidChange")

    /// Posted when a contact's highlighted emails may have changed, so an open
    /// contact detail can re-read `highlightedEmails(for:)` without waiting on
    /// a global reload. Two sources:
    ///
    /// - **Local write.** `ContactsRepository.highlightEmail(_:for:)` and
    ///   `removeHighlightedEmail(id:for:)` post when they changed the stored
    ///   cell. A repeat drop or a remove that changed nothing posts nothing.
    /// - **Remote change with exact keys.** When the sidecar watcher names
    ///   exact `.contact` keys, the repository posts for the ones the cache
    ///   resolves — the same keys that post
    ///   `.contactsRepositoryMailActivityDidChange`. The watcher cannot say
    ///   WHICH cells changed, so this also fires for other edits to the same
    ///   contact and for the echo of this device's own writes.
    ///
    /// A COARSE remote change posts only `.contactsRepositoryDidReload`, so a
    /// detail that shows highlighted emails must observe BOTH notifications.
    ///
    /// This is NOT `.contactsRepositoryDidReload`: a highlighted email moves no
    /// cached contact record. A write that minted the contact's identity ALSO
    /// posts `.contactsRepositoryDidReload` (the cached record gained its
    /// GuessWho URL), like every other first write to a contact.
    ///
    /// **userInfo** — see `ContactsRepositoryHighlightedEmailsDidChangeKey`:
    /// - `.contactIDs` (`[ContactID]`) — the contacts whose highlighted emails
    ///   changed. For a local write whose caller passed a token captured
    ///   before the contact's identity was minted, the list holds BOTH that
    ///   token and the re-keyed token from the cache.
    ///
    /// The post never carries message content. `object` is the posting
    /// `ContactsRepository`, on its injected notification center (`.default`
    /// in production).
    static let contactsRepositoryHighlightedEmailsDidChange =
        Notification.Name("ContactsRepositoryHighlightedEmailsDidChange")

    /// Posted after `ContactsRepository.renameDepartment(from:to:in:)` renamed
    /// a department, i.e. rewrote at least one person's department field. A
    /// department has no identity but its name, so a view showing one by name
    /// (a list focused on it) must take the new name from this post; the
    /// `.contactsRepositoryDidReload` that follows only says the records
    /// changed. Every rename funnels through that method (the app's Edit
    /// button and the MCP rename tool), and this is posted before that
    /// reload, on the repository's injected notification center.
    ///
    /// **userInfo** — see `ContactsRepositoryDepartmentDidRenameKey`:
    /// - `.organizationID` (`ContactID`) — the organization, as the caller
    ///   passed it. Resolve both it and the id you hold through
    ///   `contact(id:)` before comparing: one may predate the organization's
    ///   GuessWho ID.
    /// - `.oldName` / `.newName` (`String`) — the old name as the caller gave
    ///   it, and the new name trimmed. Department names match trimmed and
    ///   case-insensitively.
    static let contactsRepositoryDepartmentDidRename =
        Notification.Name("ContactsRepositoryDepartmentDidRename")
}

/// userInfo keys for `.contactsRepositoryDepartmentDidRename`.
public enum ContactsRepositoryDepartmentDidRenameKey {
    /// `ContactID` — the organization whose department was renamed.
    public static let organizationID = "organizationID"
    /// `String` — the department's old name, as the caller gave it.
    public static let oldName = "oldName"
    /// `String` — the department's new name, trimmed.
    public static let newName = "newName"
}

/// userInfo keys for `.contactsRepositoryMailActivityDidChange`.
public enum ContactsRepositoryMailActivityDidChangeKey {
    /// `[ContactID]` — the contacts whose mail activity changed, as the app's
    /// opaque identity token (see the notification for why a local write can
    /// list two tokens for one contact).
    public static let contactIDs = "contactIDs"
}

/// userInfo keys for `.contactsRepositoryHighlightedEmailsDidChange`.
public enum ContactsRepositoryHighlightedEmailsDidChangeKey {
    /// `[ContactID]` — the contacts whose highlighted emails changed, as the
    /// app's opaque identity token (see the notification for why a local write
    /// can list two tokens for one contact).
    public static let contactIDs = "contactIDs"
}

/// userInfo keys for `.contactsRepositoryGroupMembershipDidChange`.
public enum ContactsRepositoryGroupMembershipDidChangeKey {
    /// `String` — the affected group's Contacts identifier
    /// (`ContactGroup.localID`). A group id is public API: it is what the Groups
    /// list keys its rows on and what `members(ofGroup:)` takes.
    public static let groupLocalID = "groupLocalID"

    /// `[ContactID]` — the contacts whose membership actually changed, as the
    /// app's opaque identity token. Deliberately `ContactID` and not a contact
    /// `localID`: that identifier is confined to the package
    /// (`docs/contact-identity.md`), and an observer holds `ContactID`s anyway.
    public static let contactIDs = "contactIDs"

    /// `GroupMembershipChange` — whether the listed contacts joined or left.
    public static let change = "change"
}

/// userInfo keys for `.contactsRepositoryDidReload`.
public enum ContactsRepositoryDidReloadKey {
    /// `Bool` — `true` when contact RECORDS (fields, photo bytes, membership
    /// of the cache) may have changed; `false` for presentation-only posts
    /// where every cached record is unchanged and only ordering/derived state
    /// moved (a sort-order flip, a timestamp stamp, a groups refresh).
    /// Consumers holding caches KEYED ON CONTACT DATA (e.g. decoded photos)
    /// may skip invalidation when this is `false`; snapshot-applying list
    /// consumers should re-render regardless. Absent means `true`.
    public static let contactDataChanged = "contactDataChanged"

    /// `Bool` — marks the transparent identity refresh performed by
    /// `recordMailActivity`. Consumers may retain projection state only after
    /// validating the accompanying before/after revision pair; this flag alone
    /// is not proof that no other contact refresh intervened. Absent means false.
    public static let mailActivityIdentityMinted = "mailActivityIdentityMinted"

    /// `Int` — the contact-data revision immediately before the transparent
    /// mail-activity identity mint. Present only with
    /// `mailActivityIdentityMinted`, so caches can carry forward state only
    /// when they know they represented that exact prior revision.
    public static let mailActivityIdentityMintedFromContactRevision =
        "mailActivityIdentityMintedFromContactRevision"

    /// `Int` — the contact-data revision immediately after the transparent
    /// mail-activity identity refresh. Consumers may carry projection state
    /// only when this is exactly one greater than the source revision and is
    /// still the repository's current revision.
    public static let mailActivityIdentityMintedToContactRevision =
        "mailActivityIdentityMintedToContactRevision"

    /// `Bool` — whether this reload can change the name, organization, title,
    /// email, photo, group resolution, or other input to the Apple Mail contact
    /// projection. Absent means true. Presentation-only filters and timestamp
    /// stamps set this false. A local mail-activity identity refresh also sets
    /// it false; consumers independently validate its before/after revisions
    /// against the revision their cached projection represents.
    public static let mailContactProjectionChanged = "mailContactProjectionChanged"
}

/// How many rows `ContactsRepository.addContactValues(from:for:)` added to
/// each field of the contact's Contacts record.
public struct AddedContactValues: Equatable, Sendable {
    public var emailAddresses = 0
    public var phoneNumbers = 0
    public var urlAddresses = 0

    public init(emailAddresses: Int = 0, phoneNumbers: Int = 0, urlAddresses: Int = 0) {
        self.emailAddresses = emailAddresses
        self.phoneNumbers = phoneNumbers
        self.urlAddresses = urlAddresses
    }

    /// The rows added to all three fields.
    public var total: Int { emailAddresses + phoneNumbers + urlAddresses }
}

/// Package-owned in-memory read repository for Contacts.
///
/// Deliberately a read-model cache, not a second source of truth: Contacts
/// remains authoritative. It owns the full reload and incremental-change
/// mechanics so all UI clients observe one coherent view of the address book,
/// and preserves the app's established list-query behavior as a transitional
/// compatibility API.
public enum ContactsRepositoryReloadOutcome: Equatable, Sendable {
    /// This invocation owns the authoritative cache publication. `itemCount`
    /// may legitimately be zero (an empty address book or denied access).
    case published(itemCount: Int)
    /// The Contacts fetch failed. The repository still publishes its settled
    /// empty fallback, but callers must not describe that fallback as ready.
    case failed(message: String)
    /// A newer direct reload superseded this invocation before publication.
    case superseded
}

@MainActor
@Observable
public final class ContactsRepository: NSObject {
    private let contactsStore: ContactStoreProtocol
    /// Folds the list rows' Contacts thumbnail reads into batched reads.
    @ObservationIgnored private let thumbnailBatcher: ContactThumbnailBatcher

    // The sidecar write engine and the standalone favorites store. BOTH are
    // Optional and nil in the `.unavailable` storage state (no writable sidecar
    // root). Both are reference-type classes; holding them on this
    // `@MainActor`-isolated repository keeps access race-free (`GuessWhoSync` is
    // `@unchecked Sendable`, so the stored reference crosses no isolation
    // boundary). Methods that depend on either MUST degrade when nil: reads
    // return empty/false, writes throw `SidecarUnavailableError`.
    private let sync: GuessWhoSync?
    private let favorites: FavoritesStore?
    @ObservationIgnored private let creationTimestampRepairs:
        ContactCreationTimestampRepairStoring

    /// The center this repository observes `.guessWhoContactsDidChange` on AND
    /// the one a write-side refresh would notify. Defaults to `.default` so
    /// production wiring is unchanged: the live `ContactChangeWatcher` posts on
    /// `.default`, so a real external contact change still refreshes this repo.
    ///
    /// It is INJECTABLE solely for test isolation. The watcher posts with
    /// `object: self`, but the repository holds no reference to its watcher, so
    /// it must observe with `object: nil` to hear the process-wide "contacts
    /// changed" signal. In production that is harmless — there is exactly one
    /// repository. In tests, many repositories share `.default`, so one test's
    /// post would fire EVERY live repo's `contactsDidChange` — a parallel test's
    /// repo would apply a change set for localIDs it never owned and corrupt its
    /// assertions. A fresh `NotificationCenter()` per test repository confines
    /// its observer to that center: production refresh stays on `.default`, and
    /// parallel `swift test` becomes deterministic (without it, parallel runs
    /// flake while `--no-parallel` passes).
    private let notificationCenter: NotificationCenter

    /// The device-local list cache (docs/contact-list-cache.md), or nil when
    /// the host doesn't keep one (tests, sample data). Nil changes nothing
    /// about how the repository loads.
    @ObservationIgnored private let listCache: ContactListCache?
    @ObservationIgnored private let listCacheState = ContactListCacheState()

    public private(set) var contacts: [Contact] = []
    public private(set) var isLoading = false
    /// The latest failure recorded instead of thrown. A failure reaches this
    /// only through `recordFailure`, which also logs it.
    public private(set) var lastError: String?
    /// Outcome of the most recent winning direct reload. Unlike `lastError`,
    /// this cannot be polluted by an unrelated group/sidecar operation and is
    /// therefore safe for cold-cache consumers deciding whether a miss means
    /// "absent" or "the authoritative fetch failed."
    public private(set) var lastReloadOutcome: ContactsRepositoryReloadOutcome?
    /// False only before the first winning direct reload settles. A completed
    /// failed reload still flips this true: a cache miss is then authoritative
    /// for this attempt (and `lastError` explains why data was unavailable).
    public private(set) var hasCompletedInitialLoad = false
    @ObservationIgnored private var initialLoadWaiters: [CheckedContinuation<Void, Never>] = []
    public var peopleSearch = ""
    public var organizationsSearch = ""

    /// People and Organizations keep independent relationship filters while
    /// sharing the same contact cache and global sort order. Changing either
    /// filter is presentation-only and immediately republishes the derived
    /// sections; search and sort remain in effect.
    public var peopleFilter: LinkFilter = .all {
        didSet {
            guard peopleFilter != oldValue else { return }
            postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
        }
    }
    public var organizationsFilter: LinkFilter = .all {
        didSet {
            guard organizationsFilter != oldValue else { return }
            postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
        }
    }

    /// Contacts.app groups (`CNGroup`), cached for the Groups list. Filled by
    /// `loadGroups()` and updated in place after create/rename/delete; a failed
    /// fetch preserves the last good array and records `groupsError` /
    /// `lastError`. Durable favorite identity is projected separately through
    /// the group-identity sidecars below; Contacts remains the live group data.
    public private(set) var groups: [ContactGroup] = []

    /// Live resolution cache: durable `GroupIdentity.id` UUID -> this device's
    /// current Contacts group. Rebuilt during `loadGroups()` and updated on
    /// adoption/favorite writes. The app never receives the raw UUID.
    @ObservationIgnored private var resolvedGroupsByIdentityID: [String: ContactGroup] = [:]

    /// Reverse pointer for synchronous row-star checks: lowercased local group
    /// id -> durable group UUID. This is transient repository state only; the
    /// raw local id is never persisted as the favorite key.
    @ObservationIgnored private var groupIdentityIDByLocalID: [String: String] = [:]

    private static let groupIdentityLog = Logger(label: "sync.group-identity")

    /// The Groups list as a tree: folders, the groups inside them, and the
    /// groups at top level. An immutable snapshot — a list applies it and calls
    /// the folder commands below; it never reads hierarchy files itself. Built
    /// from `groups`, the resolved group identities, and the stored parent
    /// assignments; replaced (never mutated) when any of those change.
    public private(set) var groupFolderTree: GroupFolderTree = .empty

    /// Advances every time `groupFolderTree` is replaced by a DIFFERENT tree. A
    /// surface showing a folder's members captures it to tell whether the set
    /// of groups under that folder may have moved.
    public private(set) var groupHierarchyRevision = 0

    /// The hierarchy records the current tree was built from. Kept so a group
    /// rename or a newly resolved identity can rebuild the tree without
    /// re-reading storage, and so a record that cannot be read right now keeps
    /// its last good value instead of vanishing from the tree.
    @ObservationIgnored private var hierarchyRecords = GroupHierarchyRecords()

    /// Newest-request-wins for hierarchy reads, like `groupLoadRequestGeneration`.
    @ObservationIgnored private var hierarchyLoadGeneration = 0

    /// Advances whenever group MEMBERSHIP may have changed: a membership write
    /// that landed here, or any change Contacts reports from outside (which
    /// cannot be told apart from a membership change). See `GroupMemberSnapshot`.
    @ObservationIgnored public private(set) var groupMembershipRevision = 0

    /// Advances every time the `contacts` array is replaced — an edit, a reload,
    /// a reconciliation, an external change — whether or not any membership
    /// moved. A member list built from contacts fetched before such a change may
    /// be showing stale rows or stale identities.
    @ObservationIgnored public private(set) var contactDataRevision = 0

    /// Group fetches a folder's member read keeps in flight at once. Enough to
    /// overlap the Contacts round trips; small enough that a folder of a hundred
    /// groups does not open a hundred at once.
    private static let memberFetchConcurrency = 4

    private static let groupHierarchyLog = Logger(label: "sync.group-hierarchy")

    /// Group-specific load failure for the Groups screen. Kept separate from
    /// the repository-wide `lastError` so an unrelated contact refresh cannot
    /// erase or replace the actionable Groups empty state.
    public private(set) var groupsError: String?

    /// True while the newest direct Contacts group fetch is in flight.
    public private(set) var isLoadingGroups = false

    /// Whether the cached groups and their durable identity resolutions came
    /// from a complete winning fetch and no newer fetch is in flight.
    public var hasAuthoritativeGroupCache: Bool {
        hasAuthoritativeGroups
            && hasAuthoritativeGroupIdentities
            && !isLoadingGroups
            && groupsError == nil
    }

    /// Advances after each successful group mutation. `loadGroups()` captures
    /// this before its store fetch and discards a result that returns after a
    /// mutation, preventing an older snapshot from overwriting the cache.
    @ObservationIgnored private var groupMutationGeneration = 0

    /// Advances when each group load starts. In addition to mutation
    /// generation, this ensures two overlapping reads obey newest-request-wins:
    /// an older Contacts snapshot cannot land after a newer load and replace it.
    @ObservationIgnored private var groupLoadRequestGeneration = 0

    /// True only after a complete group fetch has been published. Mutations can
    /// update a known-good cache incrementally, but after an initial/most-recent
    /// fetch failure they must first recover the full authoritative list.
    @ObservationIgnored private var hasAuthoritativeGroups = false

    /// True only after a complete durable-identity enumeration and resolution
    /// succeeds against the current Contacts group cache. A sidecar read can
    /// fail even when the Contacts fetch itself succeeded.
    @ObservationIgnored private var hasAuthoritativeGroupIdentities = false

    /// Repository-level mutation queue. `@MainActor` methods are reentrant at
    /// each store `await`, so without this tail a rename and delete can finish
    /// their cache updates in the opposite order from their Contacts writes.
    @ObservationIgnored private var groupMutationTail: Task<Void, Never>?

    // MARK: - Point-lookup indexes (private; rebuilt from `contacts`)
    //
    // These make `contact(id:)`, `contact(guessWhoID:)`, `contact(localID:)`,
    // and `contactIDs(matchingEmail:)` O(1) synchronous main-actor reads. They
    // are NEVER mutated directly — every `contacts` assignment routes through
    // `setContacts(_:)`, which reassigns the array AND rebuilds all three
    // indexes wholesale, so they cannot drift. The wholesale rebuild also makes
    // the reconciliation transition — a contact gaining a `guessWhoID` — re-key
    // automatically: the new array yields a fresh `guessWhoIDToLocalID` pointer
    // (dropping any stale one) while the `localID` slot is unchanged.

    /// Keyed on `localID` (Apple's `CNContact.identifier`), one entry per
    /// contact. Backs the `contact(localID:)` Contacts-boundary accessor AND is
    /// the SOLE `Contact` cache — every other identity lookup chases a pointer
    /// into this map, so there is exactly one `Contact` value per contact and
    /// copies cannot drift.
    private var contactsByLocalID: [String: Contact] = [:]

    /// Pointer index: canonical (lowercase) `guessWhoID` → that contact's
    /// `localID`. Holds ONLY RECONCILED contacts (those whose
    /// `ContactID(contact:).guessWhoID != nil`); it stores no `Contact` value,
    /// just the `localID` to chase back into `contactsByLocalID`. Backs the
    /// guessWhoID branch of `contact(id:)` and all of `contact(guessWhoID:)`.
    /// Keys are canonical-lowercase off `ContactID`.
    private var guessWhoIDToLocalID: [String: String] = [:]

    /// Keyed on each lowercased+trimmed email address a contact carries; a
    /// contact appears under EVERY email it has, and one email can map to
    /// MULTIPLE contacts (duplicates are preserved). Backs
    /// `contactIDs(matchingEmail:)`.
    private var contactsByEmail: [String: [Contact]] = [:]

    /// Bulk cache of every contact's sidecar timestamps, keyed on the lowercased
    /// GuessWho UUID (matching `GuessWhoSync.allContactTimestamps()` and
    /// `ContactID.guessWhoID`). Refreshed wholesale in `reload()` and after each
    /// stamp write; a failed read leaves it empty. Backs the three time-ordered
    /// sorts and their relative-time bucketing; an unreconciled contact (no
    /// GuessWho UUID) has no entry and sorts/buckets as "no timestamp" (oldest /
    /// "Earlier"). Purely derived read-model state, so NOT `@Observable`-tracked
    /// — list re-renders come from the `contacts`/`sortOrder` changes and
    /// `postDidReload()`.
    @ObservationIgnored private var contactTimestampsByID: [String: ContactTimestamps] = [:]

    /// Canonical GuessWho UUIDs for contact endpoints participating in at
    /// least one live link. Refreshed in the same sidecar-derived passes as
    /// timestamps so Linked filters react to both local and iCloud changes.
    @ObservationIgnored private var linkedContactIDs: Set<String> = []

    /// Per-contact link COUNT keyed by canonical GuessWho UUID string. Powers
    /// the "N links" list badge; refreshed in the same sidecar-derived passes
    /// as `linkedContactIDs`. A contact with no entry has zero links and shows
    /// no badge. Purely derived read-model state, so `@ObservationIgnored` like
    /// its sibling overlays.
    @ObservationIgnored private var linkCountsByID: [String: Int] = [:]

    /// The CURRENT global list sort order. The repository holds it; the APP owns
    /// persistence (e.g. `UserDefaults`, via the stable `rawValue`s) and sets it
    /// here. Setting it re-renders every list: it is `@Observable`-tracked AND
    /// posts `.contactsRepositoryDidReload` (via `didSet`) so both Observation
    /// and notification-based consumers (the UIKit diffable lists) refresh.
    public var sortOrder: ContactSortOrder = .lastFirst {
        didSet {
            guard sortOrder != oldValue else { return }
            // Ordering changed; every cached record is untouched.
            postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
        }
    }

    /// - Parameter notificationCenter: the center to observe
    ///   `.guessWhoContactsDidChange` on. Defaults to `.default` (production
    ///   wiring); tests pass a fresh `NotificationCenter()` per instance so a
    ///   post from one repository's test cannot fire another's observer. See the
    ///   `notificationCenter` property doc for the full root cause.
    public convenience init(
        contacts: ContactStoreProtocol,
        sync: GuessWhoSync? = nil,
        favorites: FavoritesStore? = nil,
        notificationCenter: NotificationCenter = .default,
        photoSourceDefaults: UserDefaults = .standard,
        listCache: ContactListCache? = nil
    ) {
        self.init(
            contacts: contacts,
            sync: sync,
            favorites: favorites,
            notificationCenter: notificationCenter,
            creationTimestampRepairs: UserDefaultsContactCreationTimestampRepairStore(),
            photoSourceDefaults: photoSourceDefaults,
            listCache: listCache
        )
    }

    /// Testability seam for isolating the durable creation-timestamp repair
    /// journal. Kept behind SPI so the production convenience initializer and
    /// its public API remain exactly unchanged.
    @_spi(MCPTesting)
    public convenience init(
        contacts: ContactStoreProtocol,
        sync: GuessWhoSync? = nil,
        favorites: FavoritesStore? = nil,
        notificationCenter: NotificationCenter = .default,
        creationTimestampRepairDefaults: UserDefaults
    ) {
        self.init(
            contacts: contacts,
            sync: sync,
            favorites: favorites,
            notificationCenter: notificationCenter,
            creationTimestampRepairs: UserDefaultsContactCreationTimestampRepairStore(
                defaults: creationTimestampRepairDefaults)
        )
    }

    init(
        contacts: ContactStoreProtocol,
        sync: GuessWhoSync? = nil,
        favorites: FavoritesStore? = nil,
        notificationCenter: NotificationCenter = .default,
        creationTimestampRepairs: ContactCreationTimestampRepairStoring,
        photoSourceDefaults: UserDefaults = .standard,
        listCache: ContactListCache? = nil
    ) {
        self.contactsStore = contacts
        self.thumbnailBatcher = ContactThumbnailBatcher { localIDs in
            try await contacts.loadThumbnailImageData(localIDs: localIDs)
        }
        self.sync = sync
        self.favorites = favorites
        self.notificationCenter = notificationCenter
        self.listCache = listCache
        self.creationTimestampRepairs = creationTimestampRepairs
        self.photoSources = ContactPhotoSourceTracker(defaults: photoSourceDefaults)
        super.init()
        notificationCenter.addObserver(
            self,
            selector: #selector(contactsDidChange(_:)),
            name: .guessWhoContactsDidChange,
            object: nil
        )
        // Sidecar files changed on disk (an iCloud arrival from another
        // device, a `notYetDownloaded` file materializing, or a same-device
        // write echo). Contacts.app records are untouched by definition, so
        // the handler refreshes only the sidecar-derived projection — see
        // `refreshFromSidecarChange()`.
        notificationCenter.addObserver(
            self,
            selector: #selector(sidecarsDidChange(_:)),
            name: .guessWhoSidecarsDidChange,
            object: nil
        )
    }

    /// Rebuild the cache from Contacts. A failed fetch leaves an empty cache
    /// and records the error; this preserves the existing app behavior for a
    /// denied permission or a transient Contacts failure.
    @discardableResult
    public func reload() async -> ContactsRepositoryReloadOutcome {
        // The sidecar walk `prefetchForLaunch()` started, unless a sidecar
        // change has stopped it since: this reload adopts it as its early
        // walk. Taken out of `pendingEarlyWalk` first so the generation bump
        // below doesn't stop it.
        var adoptedLaunchWalk: EarlyProjectionWalk?
        if let launchWalk = listCacheState.launchWalk {
            listCacheState.launchWalk = nil
            if let pending = pendingEarlyWalk, pending.stop === launchWalk.stop {
                adoptedLaunchWalk = launchWalk
                pendingEarlyWalk = nil
            }
        }
        // A full reload participates in the shared sidecar-refresh generation
        // scheme (see `refreshGeneration`): it advances the token up front —
        // superseding any older in-flight reload AND any queued sidecar delta —
        // and re-checks it before publishing its sidecar-derived projection, so
        // an older reload and a newer refresh can never overwrite each other's
        // state or post a stale reload. A projection refresh never touches the
        // authoritative `contacts` array, so only a newer direct reload can
        // supersede that portion of the work.
        refreshGeneration &+= 1
        let generation = refreshGeneration
        // Contacts.app data and the sidecar-derived projection have different
        // supersession domains. A sidecar notification may invalidate this
        // reload's projection reads, but it cannot replace the Contacts fetch
        // or its `contactDataChanged: true` notification (cold-launch state
        // restoration waits for that signal). Only a newer direct reload can.
        contactReloadGeneration &+= 1
        let contactGeneration = contactReloadGeneration
        // This reload re-reads every sidecar wholesale, so it SUBSUMES any
        // pending debounced sidecar delta: cancel and clear it. That both
        // avoids a redundant projection pass 300 ms from now and closes the gap
        // — without it, a delta queued just before this reload would fire after
        // it and (correctly, being newer-tokened) redo the work, but the reload
        // would have discarded its own fresh projection in the meantime. No
        // change is lost: the reload reads the same on-disk state the delta
        // would have. A newer notification arriving DURING this reload starts a
        // fresh pending delta and supersedes us in the normal way.
        pendingSidecarRefresh?.cancel()
        pendingSidecarRefresh = nil
        pendingSidecarChangeSet = nil
        // This wholesale projection supersedes scoped keys already in flight.
        // Until it publishes, a scoped successor must inherit full-refresh
        // ownership. Otherwise a change arriving during the first Contacts fetch
        // could invalidate this read and patch one key into an empty cache.
        inFlightSidecarChangeSet = (generation, .fullRefresh)
        isLoading = true
        var fetchedContacts = false
        var fetchFailure: String?
        var clock = ReloadPhaseClock()
        #if canImport(os)
        // Its own id: a superseded reload's interval can overlap the next one.
        let signpostState = SyncSignpost.signposter.beginInterval(
            "contacts_reload", id: SyncSignpost.signposter.makeSignpostID())
        defer { SyncSignpost.signposter.endInterval("contacts_reload", signpostState) }
        #endif
        // The sidecar corpus walk reads no Contacts data, so it runs while
        // Contacts answers instead of after; see `EarlyProjectionWalk`.
        let walkReport = ReloadWalkReport(earlyWalk: sync == nil ? "none" : "superseded")
        let earlyWalk: EarlyProjectionWalk?
        if let adoptedLaunchWalk {
            let walk = EarlyProjectionWalk(
                task: adoptedLaunchWalk.task,
                startedAtWriteGeneration: adoptedLaunchWalk.startedAtWriteGeneration,
                stop: adoptedLaunchWalk.stop,
                report: walkReport
            )
            pendingEarlyWalk = walk
            earlyWalk = walk
        } else {
            earlyWalk = startEarlyProjectionWalk(report: walkReport)
        }
        // A launch with cached list rows paints them as soon as they are
        // proved, beside the full fetch (already started by
        // `prefetchForLaunch()`), never instead of waiting for it. The fetch's
        // return cancels a paint that hasn't happened yet: the cached rows show
        // only until the real ones exist.
        var launchPaint: Task<Void, Never>?
        if !hasCompletedInitialLoad, let launchProvisional = listCacheState.launchProvisional {
            listCacheState.launchProvisional = nil
            launchPaint = Task { [weak self] in
                await self?.publishLaunchProvisional(
                    launchProvisional,
                    earlyWalk: earlyWalk,
                    generation: generation,
                    contactGeneration: contactGeneration
                )
            }
            listCacheState.launchPaint = launchPaint
        }
        var historyToken: Data?
        do {
            // The launch reload may take a launch prefetch that finished
            // before it got here (see `fetchAllForLaunch()`); later reloads
            // always fetch.
            let fetched: ContactFetchResult
            do {
                fetched = hasCompletedInitialLoad
                    ? try await contactsStore.fetchAllWithHistoryToken()
                    : try await contactsStore.fetchAllForLaunch()
            } catch {
                launchPaint?.cancel()
                throw error
            }
            launchPaint?.cancel()
            guard contactGeneration == contactReloadGeneration else { return .superseded }
            clock.lap("fetchMs")
            // The real rows from here on, not only once this reload publishes
            // (after the sidecar walk): a list re-rendering on the new
            // `contacts` must not read the cached rows instead.
            listCacheState.provisional = nil
            setContacts(fetched.contacts)
            historyToken = fetched.historyToken
            clock.lap("indexMs")
            lastError = nil
            fetchedContacts = true
        } catch {
            guard contactGeneration == contactReloadGeneration else { return .superseded }
            clock.lap("fetchMs")
            listCacheState.provisional = nil
            setContacts([])
            recordFailure("Contacts fetch failed", error)
            fetchFailure = "Contacts fetch failed: \(error.localizedDescription)"
        }
        if fetchedContacts {
            await repairPendingCreationTimestamps()
            clock.lap("repairTimestampsMs")
        }
        // The engine fuses the three wholesale derived values into one corpus
        // walk: one `allKeys()` enumeration, one read per contact envelope, and
        // one read per link envelope. A sidecar delta scheduled during the
        // Contacts fetch (or during that walk) bumps `refreshGeneration`; the
        // guard inside the refresh helper drops the entire stale projection.
        // This does NOT abandon the reload — the Contacts result and its
        // `contactDataChanged: true` post are owned by
        // `contactReloadGeneration` (a separate domain) and still publish below.
        if generation == refreshGeneration {
            await refreshFullSidecarProjectionCaches(
                generation: generation,
                groupIdentities: fetchedContacts ? .resolveAndRefreshAll : .none,
                earlyWalk: earlyWalk,
                report: walkReport
            )
        } else if fetchedContacts {
            // Preserve the independent group-identity refresh even when a
            // newer sidecar projection superseded this reload before its fused
            // scan could start. This exceptional path must enumerate for itself;
            // the winning steady-state reload still enumerates exactly once.
            await refreshAllGroupIdentities()
        }
        clock.lap("sidecarProjectionMs")
        // A newer direct reload owns the Contacts result and its notification.
        // A sidecar-only refresh does not: even when it superseded the projection
        // reads above, the Contacts array was still freshly published and must
        // announce `contactDataChanged: true` for state restoration and caches.
        guard contactGeneration == contactReloadGeneration else { return .superseded }
        // NotificationCenter can deliver synchronously. Consumers must observe
        // the settled loading state when they apply their post-reload snapshot.
        // Check ownership first: a stale reload must mutate nothing, including
        // loading state. The winning delta settles it on its own completion.
        isLoading = false
        let outcome: ContactsRepositoryReloadOutcome
        if let fetchFailure {
            outcome = .failed(message: fetchFailure)
        } else {
            outcome = .published(itemCount: contacts.count)
        }
        lastReloadOutcome = outcome
        hasCompletedInitialLoad = true
        // The cached rows give way to the real ones in this same turn, so a
        // list applying the post below never sees both.
        listCacheState.provisional = nil
        let waiters = initialLoadWaiters
        initialLoadWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        postDidReload()
        // The post delivers synchronously, so this phase is the time the
        // observers (the lists' snapshots, the photo cache) spent on it.
        clock.lap("publishMs")
        if inFlightSidecarChangeSet?.generation == generation {
            inFlightSidecarChangeSet = nil
        }
        logReloadPhases(clock, outcome: outcome, walk: walkReport)
        if fetchedContacts {
            saveListSnapshot(historyToken: historyToken)
        } else {
            wipeListCacheUnlessFullAccess()
        }
        return outcome
    }

    /// What one reload's projection walk did, for its breadcrumb. Owned by
    /// that reload, so a concurrent refresh can't overwrite it.
    final class ReloadWalkReport {
        /// `used`; `rewalked` (a local write or a failed walk meant walking
        /// again); `stopped` (a newer refresh made the projection moot during
        /// the fetch while the early walk was still running, so it was cut
        /// short; whatever it had read, possibly every file, was wasted);
        /// `superseded` (the same, but the early walk had already finished, so
        /// its whole read was wasted); `dropped` (the walk was used, but a
        /// refresh that landed after the fetch dropped its projection; the old
        /// code dropped its own walk then too, so this costs nothing extra);
        /// or `none` (no sidecar storage). After `stopped`, `superseded`, or
        /// `dropped` the newer refresh provides the projection.
        var earlyWalk: String
        /// Milliseconds from the end of the fetch until the projection was
        /// ready; nil when this reload didn't walk.
        var walkMilliseconds: Double?

        init(earlyWalk: String) { self.earlyWalk = earlyWalk }
    }

    private static let reloadLog = Logger(label: "sync.contact-reload")

    /// A corpus walk started at the top of `reload()` so it overlaps the
    /// Contacts fetch instead of following it. Its result is used only when
    /// this device wrote no sidecar while it ran (the engine's
    /// `localWriteGeneration` is unchanged); otherwise the reload walks again,
    /// exactly as it did before the overlap, so a stamp or link written during
    /// the fetch is never hidden. Changes from other devices need no check
    /// here: they arrive as `.guessWhoSidecarsDidChange`, which supersedes the
    /// reload's projection through `refreshGeneration`.
    ///
    /// Once `refreshGeneration` moves past the reload that started it, nothing
    /// will use the walk's result, so `stop` ends it before it reads more
    /// files, if it is still running. A walk that already finished has read
    /// the corpus for nothing: on iCloud storage, when the file watcher's
    /// launch-time full refresh lands after the early walk but before the
    /// fetch ends, that launch reads the corpus once more than it did before
    /// the overlap (off the main thread). The reload's breadcrumb says which
    /// happened (`stopped` vs. `superseded`).
    struct EarlyProjectionWalk {
        let task: Task<GuessWhoSync.ContactReloadProjection?, Never>
        let startedAtWriteGeneration: UInt64
        let stop: CorpusWalkStop
        let report: ReloadWalkReport

        /// The walk's projection, or nil when it failed, was stopped, or a
        /// local write happened since it started.
        func projectionIfCurrent(sync: GuessWhoSync) async -> GuessWhoSync.ContactReloadProjection? {
            let projection = await task.value
            guard sync.localWriteGeneration.current == startedAtWriteGeneration else { return nil }
            return projection
        }
    }

    private func startEarlyProjectionWalk(report: ReloadWalkReport) -> EarlyProjectionWalk? {
        guard let sync else { return nil }
        // Read before the walk starts, so a write racing its first reads
        // still counts as "since it started".
        let writeGeneration = sync.localWriteGeneration.current
        let stop = CorpusWalkStop()
        let log = Self.reloadLog
        let walk = EarlyProjectionWalk(
            task: Task {
                // The walk runs on a global queue, off the main actor, and
                // marks itself finished on that thread the moment it ends, so
                // a stop requested after that reports the read as wasted even
                // while the main actor is still busy.
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let projection: GuessWhoSync.ContactReloadProjection?
                        do {
                            projection = try sync.contactReloadProjection(shouldStop: { stop.isStopped })
                        } catch is CorpusWalkStopped {
                            projection = nil
                        } catch {
                            // The reload walks again; this only records why.
                            log.notice("early contacts projection walk failed", metadata: error.logMetadata())
                            projection = nil
                        }
                        stop.markFinished()
                        continuation.resume(returning: projection)
                    }
                }
            },
            startedAtWriteGeneration: writeGeneration,
            stop: stop,
            report: report
        )
        pendingEarlyWalk = walk
        return walk
    }

    /// The early walk of the reload that currently owns `refreshGeneration`,
    /// until that reload consumes it. Advancing `refreshGeneration` stops it.
    @ObservationIgnored private(set) var pendingEarlyWalk: EarlyProjectionWalk?

    /// Times a reload used its early walk instead of walking again, for tests.
    @ObservationIgnored private(set) var earlyWalkUseCount = 0

    /// One `contacts reload phases` line per winning reload: how long each
    /// phase took, so a launch log shows where the time went without a trace.
    private func logReloadPhases(
        _ clock: ReloadPhaseClock,
        outcome: ContactsRepositoryReloadOutcome,
        walk: ReloadWalkReport
    ) {
        var metadata: Logger.Metadata = [
            "contacts": .stringConvertible(contacts.count),
            "totalMs": .string(String(format: "%.1f", clock.totalMilliseconds)),
            "earlyWalk": .string(walk.earlyWalk),
        ]
        for phase in clock.phases {
            metadata[phase.key] = .string(String(format: "%.1f", phase.milliseconds))
        }
        if let walkMilliseconds = walk.walkMilliseconds {
            metadata["projectionWalkMs"] = .string(String(format: "%.1f", walkMilliseconds))
        }
        if case .failed = outcome {
            metadata["outcome"] = "failed"
        }
        Self.reloadLog.info("contacts reload phases", metadata: metadata)
    }

    /// Start the launch's full Contacts fetch now, before the app builds its
    /// scene, when access is already granted. The fetch runs off the main
    /// actor; the launch `reload()` a moment later calls the store's
    /// `fetchAll()` again, and `CNContactStoreAdapter` joins it to this fetch
    /// instead of starting another (its single-flight). The scene setup in
    /// between used to delay the fetch's start by ~70 ms warm and up to
    /// ~470 ms cold on the benchmark simulator. Nothing is fetched before
    /// access is granted, so a first launch's permission prompt still comes
    /// first. The result is discarded here — the reload owns publication — and
    /// a contact change in between makes the reload fetch afresh (the
    /// adapter's store-change generation). A store without a single-flight
    /// simply fetches twice. Returns the task so a test can await it.
    ///
    /// With a list cache, it also starts proving the saved list rows current
    /// (`ContactListLaunch.prepare`) for the launch reload to paint. The proof
    /// and the fetch run side by side (the proof's Contacts reads have their
    /// own path; see `listSnapshotChanges`): the fetch never waits for the
    /// proof, and a proof that finishes after the fetch paints nothing.
    @discardableResult
    public func prefetchForLaunch() -> Task<Void, Never> {
        let store = contactsStore
        let log = Self.reloadLog
        if let listCache, !hasCompletedInitialLoad, listCacheState.launchProvisional == nil {
            let launch = Task.detached(priority: .userInitiated) {
                await ContactListLaunch.prepare(store: store, cache: listCache)
            }
            listCacheState.launchProvisional = launch
            // Every cache write after this launch's fetch waits for the proof,
            // which may itself wipe the cache: a save must land after it.
            listCacheState.saveTail = Task { _ = await launch.value }
            // Under a time sort or a Linked filter the cached paint waits for
            // the sidecar walk (timestamps and link counts), so start it now
            // rather than when the launch reload starts after scene setup;
            // that reload adopts it. A sidecar change before then stops it,
            // and the reload walks as before.
            if sync != nil, pendingEarlyWalk == nil {
                listCacheState.launchWalk = startEarlyProjectionWalk(
                    report: ReloadWalkReport(earlyWalk: "superseded"))
            }
        }
        return Task.detached(priority: .userInitiated) { [weak self] in
            guard await store.contactsAuthorizationStatus() == .authorized else { return }
            do {
                _ = try await store.fetchAllWithHistoryToken()
                // The launch reload normally takes this result as soon as it
                // asks (`fetchAllForLaunch()`), so a cached paint after this
                // point would only delay it. After a store change it fetches
                // again instead, with no cached paint, as an uncached launch.
                await self?.noteLaunchFetchLanded()
            } catch {
                // The reload's own fetch reports and records the failure.
                log.notice("launch contacts prefetch failed", metadata: error.logMetadata())
            }
        }
    }

    // MARK: - Contact list startup cache
    //
    // docs/contact-list-cache.md. The cached rows live apart from `contacts`
    // (`listCacheState.provisional`), and only the painted lists read them:
    // `peopleSectionIDs`, `organizationRowSectionIDs`, the
    // `phantomOrganizations` property, `favoriteListItems(…,
    // includingProvisionalContacts: true)` and `listContact(id:)`.

    /// True from the provisional paint until the first full fetch lands.
    public var isShowingProvisionalContacts: Bool {
        !hasCompletedInitialLoad && listCacheState.provisional != nil
    }

    /// `contact(id:)`, or while the provisional list is showing, its row. The
    /// row carries only what a list row shows; anything that edits, matches
    /// or opens a contact must use `contact(id:)`.
    public func listContact(id: ContactID) -> Contact? {
        if let contact = contact(id: id) { return contact }
        guard isShowingProvisionalContacts else { return nil }
        return listCacheState.provisional?.contact(id: id)
    }

    /// Paint the launch's proved-current rows — after the early sidecar walk
    /// when the paint depends on it (see below). Skipped when a newer reload
    /// took over or the full fetch returned first (which cancels this task).
    private func publishLaunchProvisional(
        _ launch: Task<ContactListLaunch.Proof, Never>,
        earlyWalk: EarlyProjectionWalk?,
        generation: Int,
        contactGeneration: Int
    ) async {
        let proof = await launch.value
        // Too late: the fetch returned first, or the launch prefetch's fetch
        // already landed (see `noteLaunchFetchLanded()`). Its snapshot save
        // sets the seed permission instead.
        guard !Task.isCancelled, !listCacheState.launchFetchLanded else { return }
        listCacheState.seedWritesAllowed = proof.accessIsFull
        guard let rows = proof.rows else { return }
        // Only a time order (timestamps) or a Linked filter (links) changes
        // which rows show or where; otherwise the walk adds only the People and
        // Organizations rows' "N links" captions, which then arrive with the
        // full fetch. Favorites reads neither. Waiting costs the walk's whole
        // run (~90 ms warm on the benchmark simulator, beside the fetch), so
        // wait only when the paint would otherwise be wrong.
        let paintNeedsWalk = sortOrder.isTimeOrder || peopleFilter == .linked || organizationsFilter == .linked
        // Without sidecar storage there is nothing to walk: the final list
        // has no timestamps or links either.
        if paintNeedsWalk, let sync {
            guard let earlyWalk,
                  let projection = await earlyWalk.projectionIfCurrent(sync: sync),
                  generation == refreshGeneration else {
                // No usable walk (a sidecar write or change since it began):
                // the cached rows would paint in the wrong order or with the
                // wrong rows, so the full fetch paints instead.
                return
            }
            // The same values the reload installs after its fetch; installing
            // them now changes nothing but when they arrive.
            contactTimestampsByID = projection.timestamps ?? [:]
            let links = projection.links
            linkedContactIDs = Set((links?.endpoints ?? []).map(\.id))
            linkCountsByID = Dictionary(
                uniqueKeysWithValues: (links?.counts ?? [:]).map { ($0.key.id, $0.value) }
            )
        }
        guard !Task.isCancelled, !listCacheState.launchFetchLanded,
              contactGeneration == contactReloadGeneration, !hasCompletedInitialLoad else { return }
        listCacheState.provisional = ProvisionalContactList(rows)
        notificationCenter.post(name: .contactsRepositoryProvisionalListDidChange, object: self)
    }

    /// Write the cache's rows (every contact, as `ContactListSnapshot.Row`)
    /// with the token read before the fetch that produced them, off the main
    /// actor and in order. Only with full access; a store with no change
    /// history (no token) never writes one.
    private func saveListSnapshot(historyToken: Data?) {
        guard let listCache, let historyToken else { return }
        let contacts = contacts
        let store = contactsStore
        let previous = listCacheState.saveTail
        listCacheState.saveTail = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            let log = ContactListCache.log
            let startedAt = DispatchTime.now().uptimeNanoseconds
            let accessIsFull = await store.contactsAccessLevel() == .full
            await self?.allowSeedWrites(accessIsFull)
            guard accessIsFull else {
                // On the seed queue, behind any seed write queued before
                // writes were stopped just above.
                ContactsRepository.listCacheQueue.sync { listCache.wipe(reason: "access-not-full-at-save") }
                return
            }
            let sources: [ContactSource]
            do {
                sources = try await store.fetchSources()
            } catch {
                log.notice("contact list snapshot not saved", metadata: error.logMetadata())
                return
            }
            let snapshot = ContactListSnapshot(
                createdAt: Date(),
                historyToken: historyToken,
                accountsFingerprint: ContactListCache.accountsFingerprint(sources),
                iCloudFingerprint: listCache.iCloudFingerprint,
                rows: contacts.map(ContactListSnapshot.Row.init(contact:))
            )
            do {
                try listCache.saveSnapshot(snapshot)
                log.info("contact list snapshot saved", metadata: [
                    "rows": .stringConvertible(snapshot.rows.count),
                    "durationMs": .string(String(format: "%.1f", ReloadPhaseClock.milliseconds(
                        from: startedAt, to: DispatchTime.now().uptimeNanoseconds))),
                ])
            } catch {
                // A locked device (complete protection) or a full disk. The
                // previous snapshot and its token stay valid.
                log.notice("contact list snapshot not saved", metadata: ContactListCache.codes(error))
            }
            // Seeds of contacts that are gone (or whose identity moved) go
            // with them, then the size bound applies.
            listCache.pruneThumbnails(keepingKeys: Set(contacts.map { ContactID(contact: $0).effectiveID }))
            listCache.trimThumbnails()
        }
    }

    private func noteLaunchFetchLanded() {
        listCacheState.launchFetchLanded = true
    }

    private func allowSeedWrites(_ allowed: Bool) {
        listCacheState.seedWritesAllowed = allowed
    }

    /// After a failed fetch: if access is no longer full, nothing cached may
    /// stay. A transient failure with full access keeps the cache.
    private func wipeListCacheUnlessFullAccess() {
        guard let listCache else { return }
        let store = contactsStore
        let previous = listCacheState.saveTail
        listCacheState.saveTail = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            if await store.contactsAccessLevel() != .full {
                await self?.allowSeedWrites(false)
                ContactsRepository.listCacheQueue.sync {
                    listCache.wipe(reason: "access-not-full-after-failed-fetch")
                }
            }
        }
    }

    /// The seed thumbnail an earlier launch saved for this row, or nil, read
    /// on the caller's thread. Only while the cached rows show
    /// (`isShowingProvisionalContacts`): then it is a ~5 KB file read for a
    /// row being configured, so the row's photo paints in the same frame as
    /// the row. Nothing writes the cache in that window, so the read never
    /// waits on its lock behind a write. The live photo replaces the seed.
    public func listThumbnailSeedNow(for id: ContactID) -> Data? {
        guard let listCache, isShowingProvisionalContacts else { return nil }
        return listCache.thumbnailSeed(forKey: id.effectiveID)
    }

    /// Whether `storeListThumbnailSeed` writes right now: this launch has seen
    /// full Contacts access and not since lost it.
    public var acceptsListThumbnailSeeds: Bool {
        listCache != nil && listCacheState.seedWritesAllowed
    }

    /// Remember `imageData` as this row's seed thumbnail for the next launch.
    /// Written in the background; identical bytes only refresh the entry.
    /// Only once this launch has seen full Contacts access (and not since
    /// lost it): limited access never writes the cache.
    public func storeListThumbnailSeed(_ imageData: Data, for id: ContactID) {
        guard let listCache, listCacheState.seedWritesAllowed else { return }
        let key = id.effectiveID
        Self.listCacheQueue.async {
            do {
                try listCache.storeThumbnailSeed(imageData, forKey: key)
            } catch {
                ContactListCache.log.notice("seed thumbnail not saved", metadata: ContactListCache.codes(error))
            }
        }
    }

    /// Forget this row's seed thumbnail (its live photo is gone).
    public func removeListThumbnailSeed(for id: ContactID) {
        guard let listCache else { return }
        let key = id.effectiveID
        Self.listCacheQueue.async { listCache.removeThumbnailSeed(forKey: key) }
    }

    /// Drop every seed thumbnail: the running session's change history was
    /// reset, so nothing names the contacts whose photos changed.
    private func wipeListThumbnails(reason: String) {
        guard let listCache else { return }
        Self.listCacheQueue.async { listCache.wipeThumbnails(reason: reason) }
    }

    /// Drop the seed thumbnails of contacts a change delta names, under their
    /// identity before and after it.
    private func removeListThumbnailSeeds(_ ids: Set<ContactID>) {
        guard let listCache, !ids.isEmpty else { return }
        let keys = ids.map(\.effectiveID)
        Self.listCacheQueue.async {
            for key in keys { listCache.removeThumbnailSeed(forKey: key) }
        }
    }

    /// Serial background queue for seed writes and removals, so a removal
    /// queued after a write lands after it.
    nonisolated private static let listCacheQueue = DispatchQueue(label: "guesswho.contact-list-cache", qos: .utility)

    /// Test seam: the launch reload's cached paint has painted or given up.
    /// Call after `prefetchForLaunch()` with the reload started; this first
    /// lets the reload take the proof (it does so before its first suspension).
    func waitForLaunchPaintForTesting() async {
        while listCacheState.launchPaint == nil, listCacheState.launchProvisional != nil {
            await Task.yield()
        }
        await listCacheState.launchPaint?.value
    }

    /// Test seam: wait for every queued snapshot write and seed write or
    /// removal to land.
    func waitForListCacheWritesForTesting() async {
        await listCacheState.saveTail?.value
        await withCheckedContinuation { continuation in
            Self.listCacheQueue.async { continuation.resume() }
        }
    }

    /// Suspend a cold-cache consumer until the first winning direct reload has
    /// either published or failed. Registering the continuation on this
    /// MainActor-isolated repository closes the check/register race: the reload
    /// cannot flip `hasCompletedInitialLoad` between those two operations.
    public func waitUntilInitialLoadCompletes() async {
        guard !hasCompletedInitialLoad else { return }
        await withCheckedContinuation { continuation in
            initialLoadWaiters.append(continuation)
        }
    }

    /// Reload the bulk timestamp cache from the engine, wholesale. ROBUST: a
    /// nil engine or a failed read leaves the cache EMPTY (every contact then
    /// sorts/buckets as "no timestamp") rather than throwing. Called only from
    /// a full `reload()`; the stamp path upserts its one entry in place
    /// (`updateTimestampCache`) instead.
    ///
    /// The scan reads every contact sidecar (a coordinated read + decode per
    /// file), so it hops off the caller's actor via the engine's async
    /// `allContactTimestamps()` overload (a `DispatchQueue.global` continuation
    /// hop, not the cooperative pool). A stamp that lands DURING the scan can be
    /// briefly shadowed by the wholesale replace below (its cell is on disk, so
    /// the next reload sees it) — a stale-by-one-frame sort, never data loss.
    private func refreshTimestampCache(generation: Int) async {
        guard let sync else {
            contactTimestampsByID = [:]
            return
        }
        let refreshed = (try? await sync.allContactTimestamps()) ?? [:]
        // A newer refresh (a sidecar delta or another reload) bumped the token
        // across the await above; its projection is fresher, so drop this
        // wholesale replace rather than clobber it.
        guard generation == refreshGeneration else { return }
        contactTimestampsByID = refreshed
    }

    /// Refresh both link-derived caches from one link-corpus walk. The engine
    /// decodes each live/malformed/deleted link exactly once and derives the
    /// endpoint set and counts together, so these projections cannot diverge.
    private func refreshLinkProjection(generation: Int) async {
        guard let sync else {
            linkedContactIDs = []
            linkCountsByID = [:]
            return
        }
        let projection = try? await sync.linkEndpointProjection(ofKind: .contact)
        guard generation == refreshGeneration else { return }
        linkedContactIDs = Set((projection?.endpoints ?? []).map(\.id))
        linkCountsByID = Dictionary(
            uniqueKeysWithValues: (projection?.counts ?? [:]).map { ($0.key.id, $0.value) }
        )
    }

    /// Refresh every wholesale sidecar-derived contact projection from the
    /// engine's single fused corpus pass. A contact or link read failure
    /// preserves the existing degrade-gracefully contract independently: only
    /// that source's derived cache(s) become empty.
    ///
    /// Returns the walk's projection whether or not this pass still owns
    /// `refreshGeneration`, so the caller checks ownership itself. Nil means the
    /// walk as a whole failed or there is no engine.
    @discardableResult
    private func refreshFullSidecarProjectionCaches(
        generation: Int,
        groupIdentities pass: GroupIdentityPass = .none,
        earlyWalk: EarlyProjectionWalk? = nil,
        report: ReloadWalkReport? = nil
    ) async -> GuessWhoSync.ContactReloadProjection? {
        guard let sync else {
            contactTimestampsByID = [:]
            linkedContactIDs = []
            linkCountsByID = [:]
            return nil
        }
        let walkStartedAt = DispatchTime.now().uptimeNanoseconds
        let projection: GuessWhoSync.ContactReloadProjection?
        if let earlyWalk {
            if pendingEarlyWalk?.stop === earlyWalk.stop { pendingEarlyWalk = nil }
            if let early = await earlyWalk.projectionIfCurrent(sync: sync) {
                projection = early
                earlyWalkUseCount += 1
                report?.earlyWalk = "used"
            } else {
                projection = try? await sync.contactReloadProjection()
                report?.earlyWalk = "rewalked"
            }
        } else {
            projection = try? await sync.contactReloadProjection()
        }
        report?.walkMilliseconds = ReloadPhaseClock.milliseconds(
            from: walkStartedAt, to: DispatchTime.now().uptimeNanoseconds)
        guard generation == refreshGeneration else {
            // A refresh landed after the fetch, while this pass waited for the
            // early walk; its projection is dropped below. The old code walked
            // after the fetch and dropped that walk too, so no extra cost.
            if report?.earlyWalk == "used" { report?.earlyWalk = "dropped" }
            // Before B2-5, group identities refreshed before the projection
            // scans and therefore still ran when a notification arrived during
            // a scan. Preserve that concurrency behavior for the contact
            // reload; only the superseded path needs a replacement enumeration.
            // A superseded WATCHER pass gets no replacement here. A newer
            // sidecar refresh inherits this one's change set through
            // `inFlightSidecarChangeSet`, so it resolves the same keys. A
            // `reload()` runs the full pass itself when its Contacts fetch
            // succeeds; when that fetch fails, resolution waits for the next
            // `.group` delivery or `loadGroups()`.
            if pass == .resolveAndRefreshAll { await refreshAllGroupIdentities() }
            return projection
        }
        switch pass {
        case .none:
            break
        case .hierarchyOnly:
            await reloadGroupHierarchy()
            guard generation == refreshGeneration else { return projection }
        case .resolveAndRefreshAll:
            // `loadGroups()` and the contact reload race independently at app
            // start. If groups landed first, refresh their identity
            // fingerprints now that the contact -> GuessWho-ID cache is full;
            // if contacts landed first, `loadGroups()` performs the same pass.
            // Consume the fused reload's group-key snapshot so this pre-existing
            // work does not re-enumerate the corpus. If enumeration itself
            // failed, retain the old best-effort independent attempt.
            if let projection {
                await refreshAllGroupIdentities(groupKeys: projection.groupKeys)
            } else {
                await refreshAllGroupIdentities()
            }
            guard generation == refreshGeneration else {
                // Same as the guard above: dropped after the fetch, no extra cost.
                if report?.earlyWalk == "used" { report?.earlyWalk = "dropped" }
                return projection
            }
        case .resolveAll:
            await refreshAllGroupIdentities(
                groupKeys: projection?.groupKeys, refreshFingerprints: false)
            guard generation == refreshGeneration else { return projection }
            // A delivery that may name a `.group` sidecar may carry a placement
            // too (it shares the identity's envelope), and an unknown-scope one
            // may carry a folder. Re-read the hierarchy AFTER resolution, so a
            // newly arrived placement and its group appear together.
            await reloadGroupHierarchy()
            guard generation == refreshGeneration else { return projection }
        case .resolve(let keys):
            await refreshAllGroupIdentities(groupKeys: keys, refreshFingerprints: false)
            guard generation == refreshGeneration else { return projection }
            await reloadGroupHierarchy()
            guard generation == refreshGeneration else { return projection }
        }
        contactTimestampsByID = projection?.timestamps ?? [:]
        let linkProjection = projection?.links
        linkedContactIDs = Set((linkProjection?.endpoints ?? []).map(\.id))
        linkCountsByID = Dictionary(
            uniqueKeysWithValues: (linkProjection?.counts ?? [:]).map { ($0.key.id, $0.value) }
        )
        return projection
    }

    // MARK: - Groups
    //
    // Groups are Contacts.app groups (`CNGroup`), read directly from the store —
    // the sidecar does not mirror them. Mutations update this cache immediately
    // after the Contacts write succeeds and post the shared reload notification.

    /// The current Contacts permission state, exposed in the package's
    /// framework-neutral vocabulary so group mutation UI can distinguish an
    /// authorization failure from an ordinary transient store error.
    public func contactsAuthorizationStatus() async -> StoreAuthorizationStatus {
        await contactsStore.contactsAuthorizationStatus()
    }

    /// Rebuild the `groups` cache from Contacts, sorted by name. A failed fetch
    /// preserves the last good cache and records the group-specific error.
    /// Posts `.contactsRepositoryDidReload` so the Groups list controller
    /// refreshes through the same notification path the contact lists use.
    public func loadGroups() async {
        groupLoadRequestGeneration &+= 1
        let loadGeneration = groupLoadRequestGeneration
        let mutationGeneration = groupMutationGeneration
        isLoadingGroups = true
        defer {
            if loadGeneration == groupLoadRequestGeneration {
                isLoadingGroups = false
            }
        }
        do {
            let fetched = try await contactsStore.fetchAllGroups()
            guard loadGeneration == groupLoadRequestGeneration,
                  mutationGeneration == groupMutationGeneration else { return }
            groups = sortedGroups(fetched)
            groupsError = nil
            hasAuthoritativeGroups = true
            await refreshAllGroupIdentities(resetCache: true)
            // The tree needs the groups AND their resolved identities, so it is
            // read once both are current.
            await reloadGroupHierarchy()
        } catch {
            guard loadGeneration == groupLoadRequestGeneration,
                  mutationGeneration == groupMutationGeneration else { return }
            groupsError = error.localizedDescription
            recordFailure("Groups fetch failed", error)
        }
        // Groups moved; the CONTACT records in the cache are untouched.
        guard loadGeneration == groupLoadRequestGeneration,
              mutationGeneration == groupMutationGeneration else { return }
        isLoadingGroups = false
        postDidReload(
            contactDataChanged: false,
            mailContactProjectionChanged: hasAuthoritativeGroupCache
        )
    }

    /// Creates a Contacts group and inserts it into the alphabetized cache.
    /// Contacts chooses the backing container and issues the group's local id.
    @discardableResult
    public func createGroup(name: String) async throws -> ContactGroup {
        try await performSerializedGroupMutation {
            let group = try await self.contactsStore.createGroup(name: name)
            self.groupMutationGeneration &+= 1
            if !(await self.recoverAuthoritativeGroupsAfterMutationIfNeeded()) {
                self.groups.removeAll { $0.localID == group.localID }
                self.groups.append(group)
                self.sortGroups()
                self.rebuildGroupFolderTree()
                self.postDidReload(contactDataChanged: false)
            }
            return group
        }
    }

    /// Renames a Contacts group while preserving its Contacts-issued identity.
    public func renameGroup(_ group: ContactGroup, to name: String) async throws {
        try await performSerializedGroupMutation {
            try await self.contactsStore.renameGroup(localID: group.localID, to: name)
            self.groupMutationGeneration &+= 1
            if !(await self.recoverAuthoritativeGroupsAfterMutationIfNeeded()) {
                // A cache miss can mean the group was concurrently removed outside
                // Guess Who. Never resurrect it based only on the earlier argument.
                if let index = self.groups.firstIndex(where: { $0.localID == group.localID }) {
                    self.groups[index] = ContactGroup(localID: group.localID, name: name)
                }
                self.sortGroups()
                self.rebuildGroupFolderTree()
                self.postDidReload(contactDataChanged: false)
            }
            if let renamed = self.group(localID: group.localID) {
                await self.refreshGroupIdentity(for: renamed)
            }
        }
    }

    /// Deletes a Contacts group. Deleting a group does not delete its contacts.
    ///
    /// A throw means the group was NOT deleted. Once Contacts has deleted it,
    /// the group's folder placement is cleared too, so a later group with the
    /// same name cannot adopt the old identity and appear in the old folder.
    /// That clear is a separate write and can fail on its own: the deletion has
    /// still succeeded, so instead of throwing this returns the cleanup that is
    /// still owed, for `retryGroupPlacementCleanup(_:)`. nil means nothing is
    /// owed. The group's durable identity record is deliberately left in place,
    /// as it is for a favorite.
    @discardableResult
    public func deleteGroup(_ group: ContactGroup) async throws -> PendingGroupPlacementCleanup? {
        try await performSerializedGroupMutation {
            // Captured BEFORE the delete: afterwards no identity resolves to the
            // group, and the ones to clear could not be found.
            let cleanup = self.placementCleanup(for: group)
            try await self.contactsStore.deleteGroup(localID: group.localID)
            self.groupMutationGeneration &+= 1
            if !(await self.recoverAuthoritativeGroupsAfterMutationIfNeeded()) {
                self.groups.removeAll { $0.localID == group.localID }
                self.rebuildGroupFolderTree()
                self.postDidReload(contactDataChanged: false)
            }
            do {
                try await self.clearPlacements(cleanup)
                return nil
            } catch {
                Self.groupHierarchyLog.warning(
                    "placement cleanup after group deletion failed",
                    metadata: error.logMetadata())
                return cleanup
            }
        }
    }

    // MARK: - Group membership
    //
    // Membership is a RELATION owned by Contacts — the sidecar does not mirror
    // it and this repository caches nothing about it, so these writes update no
    // cached array and announce themselves on their OWN notification rather than
    // the reload signal (see the closing note in `applyGroupMembership`). They
    // live on the same serialization queue as create/rename/delete because they
    // address the same group.

    /// Adds every contact in `contacts` to `group`. Repeated values for the same
    /// Contacts record collapse to one request; contacts already in the group
    /// are left alone. A contact that was never saved to Contacts cannot hold a
    /// membership, so it is reported as a `ContactNotSavedError` failure rather
    /// than dropped.
    ///
    /// **Serialization.** The WHOLE batch runs as one unit on the same
    /// `performSerializedGroupMutation` queue as `createGroup` / `renameGroup` /
    /// `deleteGroup`, so it settles entirely before or after one of those —
    /// never interleaved with one across the store's actor-reentrant awaits.
    /// Serialized as a batch, not per contact: a concurrent `deleteGroup` on
    /// the same group cannot land halfway through the membership writes.
    ///
    /// **Partial failure — the batch RUNS TO COMPLETION.** One contact the
    /// store refuses does not cancel the rest; every remaining contact is still
    /// attempted and the failures are reported together at the end. So:
    /// returning normally means EVERY requested contact is in the group, and
    /// throwing `GroupMembershipPartialFailureError` means the batch finished
    /// with `applied` in and `failures` out (`applied` may be empty). Any other
    /// error comes from the pre-flight membership read, before any write: it
    /// means nothing was attempted. See that error type for the full contract.
    ///
    /// **Notification.** Every write that lands is announced on
    /// `.contactsRepositoryGroupMembershipDidChange`, carrying the group, the
    /// contacts that actually moved, and the direction — including on the
    /// partial-failure path, where it is posted before the error is thrown. A
    /// surface displaying membership should observe it rather than re-reading
    /// speculatively. Nothing is posted when nothing moved. This is NOT
    /// `.contactsRepositoryDidReload`: no cached contact or group changed.
    ///
    /// **Identity.** Membership is keyed by Contacts localIDs
    /// (`CNContact.identifier` / `CNGroup.identifier`), which are confined to
    /// this package — see `docs/contact-identity.md`. The caller hands over
    /// `Contact` / `ContactGroup` VALUES and this method reads the ids off them
    /// here, inside the boundary; no localID appears in the app-facing
    /// signature. Nothing reconciles or mints, either: groups are not
    /// GuessWho-ID'd and membership is not sidecar data, so an unreconciled
    /// contact joins a group without gaining a GuessWho ID.
    public func addContacts(_ contacts: [Contact], toGroup group: ContactGroup) async throws {
        try await performSerializedGroupMutation {
            try await self.applyGroupMembership(.addition, contacts: contacts, group: group)
        }
    }

    /// Removes every contact in `contacts` from `group`. Contacts that are not
    /// members are left alone. Removing a contact from a group never deletes
    /// the contact.
    ///
    /// Same serialization, partial-failure, and identity contract as
    /// `addContacts(_:toGroup:)` — it is the same code path in the other
    /// direction.
    public func removeContacts(_ contacts: [Contact], fromGroup group: ContactGroup) async throws {
        try await performSerializedGroupMutation {
            try await self.applyGroupMembership(.removal, contacts: contacts, group: group)
        }
    }

    /// Adds one contact to `group`, with the serialization and identity
    /// contract of `addContacts(_:toGroup:)`.
    ///
    /// A one-contact batch has no partial state — it either landed or it did
    /// not — so this throws the underlying store error (e.g.
    /// `ContactStoreError.contactNotFound`) UNCHANGED rather than wrapping it
    /// in a `GroupMembershipPartialFailureError`.
    public func addContact(_ contact: Contact, toGroup group: ContactGroup) async throws {
        try await Self.unwrappingLoneFailure {
            try await self.addContacts([contact], toGroup: group)
        }
    }

    /// Removes one contact from `group`, with the same contract as
    /// `addContact(_:toGroup:)`.
    public func removeContact(_ contact: Contact, fromGroup group: ContactGroup) async throws {
        try await Self.unwrappingLoneFailure {
            try await self.removeContacts([contact], fromGroup: group)
        }
    }

    /// Runs a one-contact membership batch and unwraps its report: with a
    /// single contact there is nothing "partial" to describe, so the caller
    /// gets the store's own typed error instead of a wrapper it would have to
    /// unpack. The `?? error` fallback is unreachable — a partial-failure error
    /// is only thrown with a non-empty `failures` — and exists so a future
    /// change to that invariant degrades to the wrapper rather than trapping.
    private static func unwrappingLoneFailure(
        _ body: () async throws -> Void
    ) async throws {
        do {
            try await body()
        } catch let error as GroupMembershipPartialFailureError {
            throw error.failures.first?.error ?? error
        }
    }

    /// The ONE membership write path, shared by both directions and by the
    /// single-contact conveniences. Must be called INSIDE
    /// `performSerializedGroupMutation` — it is not self-serializing.
    private func applyGroupMembership(
        _ change: GroupMembershipChange,
        contacts: [Contact],
        group: ContactGroup
    ) async throws {
        // Collapse repeats of the SAME Contacts record, preserving the caller's
        // order: one selection can carry the same record twice (reached from two
        // sections), and a second write for it is pure waste.
        //
        // Only NON-EMPTY ids are collapsed. `Contact()` mints an empty
        // `localID`, so keying dedup on the raw value would fuse every
        // never-saved contact in a batch into one entry and silently drop the
        // rest — the caller would get a report that failed to mention contacts
        // it asked about. Each of those is kept as its own request and fails
        // below with `ContactNotSavedError`.
        var seen = Set<String>()
        let requested = contacts.filter { $0.localID.isEmpty || seen.insert($0.localID).inserted }
        // An empty request is a no-op SUCCESS — it must not fail on a group
        // that happens to be gone, since it asked for nothing.
        guard !requested.isEmpty else { return }

        // Pre-flight the group's CURRENT membership, once for the whole batch.
        // `ContactStoreProtocol` documents add-already-member and
        // remove-non-member as UNSPECIFIED for `CNSaveRequest` and tells a
        // caller who needs a strict contract to query membership first — this
        // is that query, hoisted out of the loop. It buys two things: the
        // already-in-the-requested-state contacts (the common case for a
        // multi-select "Add to Group") are SKIPPED rather than written, and a
        // group that no longer exists fails the call here, before any write, so
        // the caller gets the store's typed `groupNotFound` and knows nothing
        // was attempted instead of a partial-failure report.
        //
        // Identifier-only by design: this asks a set-membership question, and
        // `fetchMembers` would answer it by materializing every member's full
        // record — 10,000 contacts built to decide whether two of them need
        // writing. `fetchMemberLocalIDs` returns ids from the same unified fetch,
        // so they compare directly against the `localID`s below.
        let currentMemberIDs = Set(
            try await contactsStore.fetchMemberLocalIDs(ofGroup: group.localID)
        )

        var applied: [Contact] = []
        var failures: [GroupMembershipPartialFailureError.Failure] = []
        // The contacts a write actually MOVED — the notification's payload.
        // Narrower than `applied`, which also counts the already-in-state
        // no-ops: nothing changed for those, so no observer needs to hear it.
        var written: [Contact] = []
        for contact in requested {
            // A contact with no Contacts identifier was never saved, so it has
            // no membership to change. Report it instead of letting it reach
            // the store as an empty id and come back as a confusing
            // `contactNotFound` for "".
            guard !contact.localID.isEmpty else {
                failures.append(.init(contact: contact, error: ContactNotSavedError()))
                continue
            }
            let isMember = currentMemberIDs.contains(contact.localID)
            let needsWrite = change == .addition ? !isMember : isMember
            guard needsWrite else {
                // Already in the requested state. Counts as APPLIED: the
                // caller asked for an end state and this contact is in it.
                applied.append(contact)
                continue
            }
            do {
                switch change {
                case .addition:
                    try await contactsStore.addMember(
                        contactLocalID: contact.localID,
                        toGroup: group.localID
                    )
                case .removal:
                    try await contactsStore.removeMember(
                        contactLocalID: contact.localID,
                        fromGroup: group.localID
                    )
                }
                applied.append(contact)
                written.append(contact)
            } catch {
                // Continue through the rest of the batch so one unwritable
                // contact does not cancel the writes the user asked for on the
                // others (the same choice `ContactDetailView`'s multi-select
                // favorite toggle makes). Every failure is reported together
                // below, after the batch has run to the end.
                Self.failureLog.error("group membership write failed", metadata: error.logMetadata([
                    "localID": .string(contact.localID),
                ]))
                failures.append(.init(contact: contact, error: error))
            }
        }

        // Announce whatever LANDED, before anything else — including on the way
        // out through a partial failure, since those writes are real and every
        // surface showing the old membership is now wrong. Skipped when nothing
        // moved: an empty batch, an all-already-in-state batch, or a pre-flight
        // failure (which returned above). A post therefore always means
        // membership really changed.
        if !written.isEmpty {
            // A group identity already exists only for a group that has been
            // favorited at least once. Refresh its advisory membership
            // fingerprint before announcing the landed membership change;
            // never mint an identity (or a contact GuessWho ID) from this path.
            await refreshGroupIdentity(for: group)

            // Vend each token off the CACHED record where there is one, not off
            // the value the caller handed in. Observers hold tokens that came
            // from this cache, and a `ContactID` compares on `guessWhoID ??
            // localID` — so a caller's stale value captured before the contact
            // reconciled would key on `localID` and compare UNEQUAL to the
            // observer's UUID-keyed token, and the surface that most needed the
            // refresh would ignore the post. `localID` is the one identifier
            // that survives the reconcile re-key, so it is the right lookup here.
            let changedIDs = written.map {
                contact(localID: $0.localID)?.contactID ?? $0.contactID
            }
            // Before the post, so an observer that reloads in response reads
            // against the revision that already includes this write.
            groupMembershipRevision &+= 1
            notificationCenter.post(
                name: .contactsRepositoryGroupMembershipDidChange,
                object: self,
                userInfo: [
                    ContactsRepositoryGroupMembershipDidChangeKey.groupLocalID: group.localID,
                    ContactsRepositoryGroupMembershipDidChangeKey.contactIDs: changedIDs,
                    ContactsRepositoryGroupMembershipDidChangeKey.change: change,
                ]
            )
        }

        // That post is the ONLY signal this method emits. It updates no cache
        // and does NOT call `postDidReload()`, deliberately.
        //
        // `postDidReload` announces that this repository's own published state
        // moved — `contacts` (the cached records) or `groups` (the cached group
        // array). A membership write moves NEITHER: Contacts owns the relation,
        // the sidecar does not mirror it, and nothing above touches a stored
        // property. `contactDataChanged: true` would be a straight lie that
        // needlessly invalidates the app's decoded-photo cache, and `false`
        // would tell every contact list to re-snapshot over a change none of
        // them render. Membership gets its own narrower notification instead,
        // carrying the group and contacts that actually moved.
        //
        // `groupMutationGeneration` is likewise NOT bumped: it exists so a
        // `loadGroups()` snapshot taken before a create/rename/delete cannot
        // land afterwards and overwrite the updated `groups` array. Membership
        // leaves that array valid, so discarding an in-flight load would only
        // strand the cache as non-authoritative for no gain.

        guard failures.isEmpty else {
            throw GroupMembershipPartialFailureError(
                change: change,
                group: group,
                applied: applied,
                failures: failures
            )
        }
    }

    /// When the cache was never fully loaded, or the last load failed, rebuild
    /// from Contacts after a successful mutation instead of applying a delta to
    /// an incomplete/stale array. Returns true when recovery was attempted;
    /// callers then avoid applying their incremental mutation. A failed recovery
    /// preserves both the last good cache and the error so Retry remains valid.
    private func recoverAuthoritativeGroupsAfterMutationIfNeeded() async -> Bool {
        guard !hasAuthoritativeGroups || groupsError != nil else { return false }

        groupLoadRequestGeneration &+= 1
        let loadGeneration = groupLoadRequestGeneration
        let mutationGeneration = groupMutationGeneration
        isLoadingGroups = true
        defer {
            if loadGeneration == groupLoadRequestGeneration {
                isLoadingGroups = false
            }
        }
        do {
            let fetched = try await contactsStore.fetchAllGroups()
            guard loadGeneration == groupLoadRequestGeneration,
                  mutationGeneration == groupMutationGeneration else { return true }
            groups = sortedGroups(fetched)
            groupsError = nil
            hasAuthoritativeGroups = true
            await refreshAllGroupIdentities(resetCache: true)
            await reloadGroupHierarchy()
            guard loadGeneration == groupLoadRequestGeneration,
                  mutationGeneration == groupMutationGeneration else { return true }
            isLoadingGroups = false
            postDidReload(
                contactDataChanged: false,
                mailContactProjectionChanged: hasAuthoritativeGroupCache
            )
        } catch {
            guard loadGeneration == groupLoadRequestGeneration,
                  mutationGeneration == groupMutationGeneration else { return true }
            groupsError = error.localizedDescription
            recordFailure("Groups fetch failed", error)
            isLoadingGroups = false
            postDidReload(
                contactDataChanged: false,
                mailContactProjectionChanged: false
            )
        }
        return true
    }

    private func sortedGroups(_ groups: [ContactGroup]) -> [ContactGroup] {
        groups.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func sortGroups() {
        groups.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Runs one group mutation after every earlier mutation has settled,
    /// preserving call order across actor-reentrant Contacts store awaits.
    ///
    /// INVARIANT — a `ContactStoreProtocol` implementation must never call back
    /// into `ContactsRepository`. This queue is a strict chain: each mutation
    /// awaits the previous one's completion. A store method that re-enters a
    /// repository group mutation (create/rename/delete or a membership batch)
    /// deadlocks permanently — the outer mutation is blocked awaiting the store,
    /// the nested one is blocked awaiting the tail, and the tail is the outer
    /// mutation. Nothing times out; the queue is wedged for the process's life.
    ///
    /// Holds for EVERY mutation routed through here, not just any one of them.
    /// The rule is easy to keep because the dependency runs one way by design:
    /// the repository drives the store, never the reverse. A store that needs to
    /// tell the repository something posts a notification (that is what
    /// `ContactChangeWatcher` does) rather than calling in.
    private func performSerializedGroupMutation<T: Sendable>(
        _ operation: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let previous = groupMutationTail
        let current = Task { @MainActor in
            await previous?.value
            return try await operation()
        }
        groupMutationTail = Task { @MainActor in
            _ = try? await current.value
        }
        return try await current.value
    }

    /// The members of the group identified by `groupLocalID`, as `Contact`s.
    /// Returns the contacts straight from the store so the caller can section
    /// them A–Z with the same `Contact`-level helpers the People/Organizations
    /// lists use. A failed fetch returns an empty array and records `lastError`,
    /// matching the degrade-gracefully behavior of `reload()` / `loadGroups()`.
    /// `groupLocalID` is the Contacts `CNGroup.identifier` (`ContactGroup.localID`),
    /// the correct key for membership — groups are not GuessWho-ID'd.
    public func members(ofGroup groupLocalID: String) async -> [Contact] {
        do {
            // A pure read must NOT clear `lastError` on success — `lastError` is
            // a shared slot that a concurrent contacts reload may have set, and
            // clearing it here could mask a genuine reload failure. Only the
            // failure path below writes it.
            return try await contactsStore.fetchMembers(ofGroup: groupLocalID)
        } catch {
            recordFailure("Group members fetch failed", error)
            return []
        }
    }

    /// The Contacts.app groups that `contact` belongs to, sorted by name.
    /// Membership is keyed by Contacts `localID` (`CNContact.identifier`) — the
    /// correct key, since groups are not GuessWho-ID'd — which this method reads
    /// off the value so the app never has to touch the confined `localID`. A
    /// failed fetch returns an empty array and records `lastError`, matching the
    /// degrade-gracefully behavior of `members(ofGroup:)`. Like that pure read,
    /// success does NOT clear `lastError` — a concurrent reload may have set it.
    public func groups(containing contact: Contact) async -> [ContactGroup] {
        do {
            let memberships = try await contactsStore.fetchGroupMemberships(
                contactLocalID: contact.localID
            )
            return memberships.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        } catch {
            recordFailure("Group memberships fetch failed", error)
            return []
        }
    }

    /// All Contacts accounts available to the store. Source information is
    /// optional presentation data, so a failed read quietly hides it.
    public func contactSources() async -> [ContactSource] {
        (try? await contactsStore.fetchSources()) ?? []
    }

    /// The Contacts accounts containing cards that contribute to `contact`.
    /// The adapter-local identifier stays confined to this package boundary.
    /// Source information is optional presentation data, so a missing local
    /// identifier or failed read quietly hides it.
    public func sources(for contact: Contact) async -> [ContactSource] {
        guard !contact.localID.isEmpty else { return [] }
        return (try? await contactsStore.sources(forContactLocalID: contact.localID)) ?? []
    }

    /// Returns a currently-cached contact for an adapter-local refresh token.
    /// `localID` is intentionally confined to this Contacts-boundary API; it
    /// must not be persisted or used as application identity.
    package func contact(localID: String) -> Contact? {
        contactsByLocalID[localID]
    }

    // MARK: - ContactID-addressed reads
    //
    // All accessors below are synchronous main-actor reads over the in-memory
    // `contacts` cache. NONE of them enumerate `CNContactStore` — the cache is
    // the read model and Contacts is refreshed only via `reload()` /
    // `refreshContact(localID:)`. The UI keys exclusively on `ContactID`; the
    // `localID` carrier inside the value is consumed only by `contact(id:)`.

    /// Resolves a `ContactID` back to its cached `Contact`, GuessWho UUID FIRST
    /// (canonical identity wins; a stale `localID` can never override a real UUID
    /// match), else by `localID`. Returns `nil` when no cached contact matches
    /// (deleted, or a retired/unknown id) — the "unavailable" contract the UI
    /// renders, never a wrong-contact fallback.
    ///
    /// The `localID` branch is LOAD-BEARING: it is the captured-pre-reconcile-
    /// token case — a view holds an immutable `ContactID` minted at navigation
    /// whose `guessWhoID` is still nil, and the contact then reconciled.
    /// `localID` is the one identifier that does NOT move across the reconcile
    /// re-key, so resolution MUST go by `id.localID` there. Do NOT "simplify"
    /// this branch away.
    ///
    /// It is safe even for a retired/Case-D-loser UUID: Apple never reuses a
    /// deleted `CNContact.identifier`, so a token whose `guessWhoID` left the
    /// book falls through to a `localID` slot that is now empty → nil, never a
    /// wrong contact. (A reconciled token whose UUID is still present hits the
    /// pointer index and never reaches this branch.)
    public func contact(id: ContactID) -> Contact? {
        if let gw = id.guessWhoID, let lid = guessWhoIDToLocalID[gw] {
            return contactsByLocalID[lid]
        }
        return contactsByLocalID[id.localID]
    }

    /// Resolve a persisted `ContactRestorationToken` (from UI state restoration)
    /// back to the current `Contact`, or nil if it can no longer be safely found.
    ///
    /// Resolves the opaque `ContactID` the token snapshotted through
    /// `contact(id:)` (`guessWhoID`-first, `localID` fallback), so a reconciled
    /// contact reopens by its canonical identity and a viewed-but-never-written
    /// contact reopens by its device-local `localID`.
    ///
    /// It adds ONE guard that raw `contact(id:)` does not, specific to
    /// restoration: if the token carried a `guessWhoID` but resolution had to
    /// fall through to the `localID` slot (the `guessWhoID` is retired/unknown —
    /// a Case-D loser or a deleted record), the found contact is only accepted if
    /// it STILL carries that same `guessWhoID`. Otherwise Contacts unification may
    /// have re-pointed that `localID` at a DIFFERENT person, and reopening a
    /// stranger's card is worse than reopening nothing — so we return nil and the
    /// caller restores the section only. A token with no `guessWhoID` (an
    /// unwritten contact) has nothing to verify and uses the plain `localID`
    /// resolution.
    public func contact(restorationToken: ContactRestorationToken) -> Contact? {
        guard let resolved = contact(id: restorationToken.contactID) else { return nil }
        // Only the retired-guessWhoID + localID-fallback case needs the extra
        // check. If the token had no guessWhoID, or the resolved contact matches
        // it, `contact(id:)`'s result stands.
        guard let tokenGuessWhoID = restorationToken.guessWhoID else { return resolved }
        let resolvedGuessWhoID = SidecarKey.forContact(resolved)?.id
        return resolvedGuessWhoID == tokenGuessWhoID ? resolved : nil
    }

    /// Developer breadcrumbs for the photo read path (which branch produced a
    /// nil, flag/bytes disagreements, thrown store errors). File-log only —
    /// never user-facing.
    private static let photoLog = Logger(label: "sync.contact-photo")

    /// Same label as the adapter's save-failure breadcrumbs so one grep shows
    /// every CNContact write REQUEST alongside any failure — a 2026-07-03
    /// mystery save failure was unattributable because nothing recorded which
    /// operation initiated it.
    private static let saveLog = Logger(label: "sync.contact-save")

    private static let failureLog = Logger(label: "sync.contacts-repository")

    /// Notes a failure. No app code reads `lastError`, so this also logs it.
    private func recordFailure(_ operation: String, _ error: Error) {
        lastError = "\(operation): \(error.localizedDescription)"
        Self.failureLog.error("repository operation failed", metadata: error.logMetadata(["op": .string(operation)]))
    }

    /// What a photo consumer last loaded for a contact, to tell when that went stale.
    /// `modifiedAt` matters because choosing a photo again can leave the pointer identical.
    private struct LoadedPhotoPointer: Equatable {
        var pointer: JSONValue = .null
        var modifiedAt: Date?
        /// The file wasn't here, so the Contacts photo was shown. Its arrival counts too.
        var fileMissing = false
    }

    private var loadedPhotoPointers: [SidecarKey: LoadedPhotoPointer] = [:]
    private var photoWrites: Set<String> = []
    private var systemPhotoWrites: Set<String> = []
    private let photoSources: ContactPhotoSourceTracker
    /// Files a read found to be older encrypted ones this device can't open. Reading
    /// is the only way to learn that, so `contactPhotos` reports it from here.
    private var unreadablePhotoBlobIDs: Set<String> = []

    /// Lazily loads original contact photo bytes and optional normalized framing.
    ///
    /// Bulk contact reloads only fetch `imageDataAvailable`; the expensive image
    /// bytes stay behind this visible-row/detail-driven path. The app passes an
    /// opaque `ContactID`; the repository resolves the package-scoped Contacts
    /// lookup token internally and chooses thumbnail vs. full-size store access.
    ///
    /// `imageDataAvailable` is a HINT, never a veto: macOS/Catalyst can leave a
    /// card thumbnail-only with the flag stuck `false` (observed 2026-07-03
    /// after a LinkedIn photo import — Contacts.app rendered the thumbnail
    /// while the flag read `false` and full-size `imageData` was nil), so this
    /// always asks the store. A `.fullSize` request on such a card falls back
    /// to the thumbnail bytes — the returned `ContactPhoto.kind` reports what
    /// the bytes actually are. The app-side loader caches empty results, so
    /// photo-less books don't re-query the store on every scroll.
    public func contactPhotoData(for id: ContactID, kind: ContactPhotoKind) async throws -> ContactPhoto? {
        try await readPhoto(for: id, kind: kind, marksPointerLoaded: true)
    }

    /// `marksPointerLoaded` is for a read whose result a consumer will show. The list
    /// and a read before a write pass false: marking the pointer loaded there would
    /// hide its change from `ContactPhotoLoader`, which still holds the old image.
    private func readPhoto(for id: ContactID, kind: ContactPhotoKind, marksPointerLoaded: Bool) async throws -> ContactPhoto? {
        guard let contact = contact(id: id) else { return nil }

        do {
            var storedFileUnreadable = false
            var missingFileBlobID: String?
            if let sync, let key = SidecarKey.forContact(contact) {
                func markLoaded(_ loaded: LoadedPhotoPointer) {
                    if marksPointerLoaded { loadedPhotoPointers[key] = loaded }
                }
                // Track pending reads so blob arrival refreshes visible placeholders.
                if loadedPhotoPointers[key] == nil { markLoaded(LoadedPhotoPointer()) }
                do {
                    let record = try await Task.detached(priority: .userInitiated) {
                        try sync.profilePhoto(at: key)
                    }.value
                    markLoaded(LoadedPhotoPointer(pointer: record?.pointer.jsonValue ?? .null,
                                                  modifiedAt: record?.modifiedAt))
                    if let record {
                        unreadablePhotoBlobIDs.remove(record.pointer.blobId)
                        return try await photoAfterCheckingSystemSource(record.photo, key: key, contact: contact)
                    }
                } catch let unreadable as UnreadableProfilePhotoError {
                    // An older encrypted file this device can't open. Contacts
                    // has the photo, so show that instead of failing.
                    markLoaded(LoadedPhotoPointer(pointer: unreadable.pointer.jsonValue,
                                                  modifiedAt: unreadable.modifiedAt))
                    unreadablePhotoBlobIDs.insert(unreadable.pointer.blobId)
                    storedFileUnreadable = true
                } catch let missing as MissingProfilePhotoFileError {
                    // Nothing says this file is coming, so don't blank a photo Contacts
                    // has. Marked loaded, or every delivery would drop the loader's cache.
                    markLoaded(LoadedPhotoPointer(pointer: missing.pointer.jsonValue,
                                                  modifiedAt: missing.modifiedAt, fileMissing: true))
                    Self.photoLog.notice("stored photo file missing, showing the Contacts photo", metadata: [
                        "localID": .string(contact.localID), "blobId": .string(missing.pointer.blobId),
                    ])
                    missingFileBlobID = missing.pointer.blobId
                }
            }
            var photo = try await systemPhoto(for: contact, kind: kind)
            photo?.storedFileUnreadable = storedFileUnreadable
            if let missingFileBlobID {
                photo?.blobID = missingFileBlobID
                photo?.storedFileMissing = true
            }
            return photo
        } catch ContactStoreError.contactNotFound(_) {
            return nil
        } catch {
            Self.photoLog.error("contact photo load failed", metadata: error.logMetadata([
                "localID": .string(contact.localID),
                "kind": .string(kind == .thumbnail ? "thumbnail" : "fullSize"),
            ]))
            throw error
        }
    }

    /// The photo Contacts holds for this contact.
    private func systemPhoto(for contact: Contact, kind: ContactPhotoKind) async throws -> ContactPhoto? {
        switch kind {
        case .thumbnail:
            // Batched with the other rows asking at the same time; same three
            // outcomes as the single read (bytes, nil, contactNotFound).
            guard let data = try await thumbnailBatcher.thumbnail(localID: contact.localID) else {
                if contact.imageDataAvailable {
                    Self.photoLog.notice("thumbnail missing despite imageDataAvailable=true", metadata: [
                        "localID": .string(contact.localID),
                    ])
                }
                return nil
            }
            Self.logFlagMismatchIfNeeded(contact: contact, loaded: "thumbnail", bytes: data.count)
            return ContactPhoto(data: data, kind: .thumbnail)
        case .fullSize:
            if let data = try await contactsStore.loadImageData(localID: contact.localID) {
                Self.logFlagMismatchIfNeeded(contact: contact, loaded: "fullSize", bytes: data.count)
                return ContactPhoto(data: data, kind: .fullSize)
            }
            // Thumbnail-only card: full-size bytes unavailable at the API
            // even though a photo exists. Contacts.app shows the thumbnail
            // in that state, so we do too.
            guard let thumbnail = try await contactsStore.loadThumbnailImageData(localID: contact.localID) else {
                if contact.imageDataAvailable {
                    Self.photoLog.notice("no photo bytes despite imageDataAvailable=true", metadata: [
                        "localID": .string(contact.localID),
                    ])
                }
                return nil
            }
            Self.photoLog.notice("full-size photo unavailable; serving thumbnail", metadata: [
                "localID": .string(contact.localID),
                "imageDataAvailable": .stringConvertible(contact.imageDataAvailable),
                "thumbnailBytes": .stringConvertible(thumbnail.count),
            ])
            return ContactPhoto(data: thumbnail, kind: .thumbnail)
        }
    }

    private func systemPhotoBytes(localID: String) async throws -> Data? {
        if let data = try await contactsStore.loadImageData(localID: localID) { return data }
        return try await contactsStore.loadThumbnailImageData(localID: localID)
    }

    private func photoAfterCheckingSystemSource(_ photo: ContactPhoto, key: SidecarKey, contact: Contact) async throws -> ContactPhoto? {
        guard let blobID = photo.blobID, let revision = photo.pointerRevision,
              !systemPhotoWrites.contains(contact.localID) else { return photo }
        let systemData = try await systemPhotoBytes(localID: contact.localID)
        let (original, observed) = await Task.detached(priority: .userInitiated) {
            (ContactPhotoSourceTracker.digest(photo.data), ContactPhotoSourceTracker.digest(systemData))
        }.value
        guard !systemPhotoWrites.contains(contact.localID) else { return photo }
        if photoSources.usesSystemPhoto(key: key, original: original, revision: revision,
                                       expected: photo.systemPhotoDigest, observed: observed) {
            // A read must not author a competing synced value: Contacts can arrive
            // before the matching preserved original/crop on another device.
            guard let systemData else { return nil }
            var adopted = ContactPhoto(data: systemData, kind: .fullSize)
            adopted.systemPhotoDigest = observed
            adopted.blobID = blobID
            adopted.usesSystemPhoto = true
            return adopted
        }
        return photo
    }

    /// One breadcrumb when bytes load fine but the record's availability flag
    /// said there were none — the flag-stuck-false state that used to blank
    /// every photo surface.
    private static func logFlagMismatchIfNeeded(contact: Contact, loaded: String, bytes: Int) {
        guard !contact.imageDataAvailable else { return }
        photoLog.notice("photo loaded despite imageDataAvailable=false", metadata: [
            "localID": .string(contact.localID),
            "loaded": .string(loaded),
            "bytes": .stringConvertible(bytes),
        ])
    }

    /// Fetches the current Contacts record for editing, addressed by the
    /// app-facing `ContactID`. The package resolves the adapter-local Contacts
    /// identifier at the boundary and then uses the fresh `fetch(localID:)`
    /// path, which is more reliable than the bulk cache immediately after
    /// Contacts writes on Catalyst.
    public func editableContact(id: ContactID) async throws -> Contact? {
        guard let localID = contact(id: id)?.localID else { return nil }
        return try await contactsStore.fetch(localID: localID)
    }

    /// Saves an edited Contacts record and refreshes that exact record in the
    /// repository cache. The edited value carries the local Contacts identifier
    /// from `editableContact(id:)`; keeping that read inside the package avoids
    /// re-resolving a possibly stale navigation token after a reconcile.
    public func saveContact(_ edited: Contact, for _: ContactID) async throws {
        Self.saveLog.notice("contact save requested", metadata: [
            "op": "saveContact", "localID": .string(edited.localID),
        ])
        try await contactsStore.save(edited)
        await refreshContact(localID: edited.localID)
    }

    /// Creates a brand-new Contacts record from `seed` (its `localID` is
    /// ignored — the store issues one) and pulls it into the repository cache.
    /// Returns the cached contact, whose `contactID` addresses the new record
    /// for follow-up work: opening the detail view, applying LinkedIn extras.
    /// The single package entry point behind every create: the app's "+"
    /// (blank seed), the LinkedIn and Mail new-contact editors
    /// (pre-filled seed), and the CLI/MCP `contacts_create`. After the
    /// Contacts write succeeds, it records `createdAt`, `lastModified`, and
    /// `lastViewed` in the sidecar, so a new contact reads as just added,
    /// edited, and seen whichever surface created it. That timestamp write
    /// also mints the GuessWho identity.
    public func createContact(_ seed: Contact) async throws -> Contact {
        Self.saveLog.notice("contact save requested", metadata: ["op": "createContact"])
        let created = try await contactsStore.create(seed)
        await refreshContact(localID: created.localID)
        let cached = contact(localID: created.localID) ?? created
        await stampCreationTimestamps(cached.contactID, at: Date())
        return contact(localID: created.localID) ?? cached
    }

    /// Whether the record `id` holds nothing a person put there: its Contacts
    /// fields are blank (its identity URL aside), it has no photo, it is in no
    /// group, nothing favorites or links it, and its GuessWho data is only
    /// what the app writes by itself — the identity on the record, and the
    /// created, modified and viewed timestamps that `createContact` and
    /// `stampViewed` write. Notes, custom fields, a photo or its crop,
    /// highlighted emails, mail activity, and any other cell, even a removed
    /// one, count as something a person put there.
    ///
    /// For the app's "+" add flow, which deletes the blank record it created
    /// when the user leaves it without a word. So every read is fresh — the
    /// Contacts record, its photo bytes, its groups, its GuessWho data — and
    /// any read that fails throws, as does storage that is unavailable for a
    /// record with an identity: the caller must then keep the record. A
    /// record that no longer resolves returns false: there is nothing to
    /// delete.
    ///
    /// The link read (`GuessWhoSync.links(at:)`) walks the whole link corpus,
    /// so one unreadable link file anywhere makes this throw, and every "+"
    /// record is kept for as long as that lasts. By design: unsure is not
    /// blank.
    public func isBlankAndUntouched(_ id: ContactID) async throws -> Bool {
        guard let localID = contact(id: id)?.localID,
              let fresh = try await contactsStore.fetch(localID: localID) else { return false }
        var visible = fresh
        visible.urlAddresses = fresh.userVisibleURLAddresses
        guard visible == Contact(localID: fresh.localID, contactType: fresh.contactType),
              try await contactsStore.loadThumbnailImageData(localID: localID) == nil,
              try await contactsStore.loadImageData(localID: localID) == nil,
              try await contactsStore.fetchGroupMemberships(contactLocalID: localID).isEmpty
        else { return false }
        // No identity yet: nothing in GuessWho can be keyed on the record.
        guard let key = SidecarKey.forContact(fresh) else { return true }
        guard let sync, let favorites else { throw SidecarUnavailableError() }
        if let envelope = try sync.sidecar(at: key) {
            guard envelope.cellsDroppedOnDecode == 0,
                  envelope.fields.keys.allSatisfy(Self.automaticNewContactCellKeys.contains)
            else { return false }
        }
        guard try await sync.links(at: key).isEmpty else { return false }
        // A contact favorite, or a department favorite of this organization.
        return try !favorites.loadAll().contains { $0.id == key.id || $0.id.hasPrefix(key.id + "/") }
    }

    /// The contact cells the app writes without anyone asking: the creation
    /// stamps (`createContact`) and the viewed stamp (`stampViewed`).
    private static let automaticNewContactCellKeys: Set<String> = [
        ContactTimestamps.createdAtKey,
        ContactTimestamps.lastModifiedKey,
        ContactTimestamps.lastViewedKey,
    ]

    /// Sets (or clears, with `nil`) the contact's current photo, addressed by the
    /// app-facing `ContactID`. Image bytes go through the store's dedicated
    /// photo-write path (not `save`), then the one record is re-read so its
    /// `imageDataAvailable` flag reflects the write. The app is responsible for
    /// invalidating any cached decoded image afterwards. Returns `false` when the id
    /// no longer resolves to a contact.
    ///
    /// Changing the photo always keeps the previous one on the contact, a general
    /// rule on this write path, so every caller gets it for free. Clearing keeps it
    /// too: only `deleteContactPhoto` removes a photo. See docs/profile-photos.md.
    @discardableResult
    public func setContactPhoto(for id: ContactID, imageData: Data?) async throws -> Bool {
        try await setContactPhoto(for: id, imageData: imageData, crop: nil)
    }

    /// With a `nil` crop, bytes already on the contact keep their own crop.
    @discardableResult
    public func setContactPhoto(for id: ContactID, imageData: Data?, crop: ContactPhotoCrop?) async throws -> Bool {
        if crop != nil, sync == nil { throw SidecarUnavailableError() }
        guard let localID = contact(id: id)?.localID else { return false }
        guard photoWrites.insert(localID).inserted else { throw ContactPhotoEditError.saveInProgress }
        defer { photoWrites.remove(localID) }
        let previousSystemData = try await systemPhotoBytes(localID: localID)
        let key: SidecarKey?
        if sync != nil {
            key = SidecarKey(kind: .contact, id: try await resolveOrMintGuessWhoID(for: id))
        } else {
            key = nil
        }
        let shown = await shownPhotoIfKnown(for: id)
        // Only a stored photo can already be current, and then nothing is kept below,
        // so returning here writes nothing at all. Contacts must still hold what the
        // pointer says it does: choosing the photo again heals Contacts that drifted.
        if let imageData, let sync, let key, case .stored = shown {
            let match = try await Task.detached(priority: .userInitiated) {
                try sync.contactPhotoMatching(imageData, at: key)
            }.value
            if let match, match.isCurrent, crop == nil || crop == match.pointer.photoCrop,
               await photoDigest(previousSystemData) == match.pointer.systemPhotoDigest {
                return true
            }
        }
        let kept = await keepShownContactsPhoto(shown, key: key)
        Self.saveLog.notice("contact save requested", metadata: [
            "op": "setContactPhoto", "localID": .string(localID),
            "bytes": .stringConvertible(imageData?.count ?? 0),
        ])
        try await changeSystemPhoto(localID: localID, to: imageData, restoring: previousSystemData,
                                    kept: kept, key: key) {
            guard let sync, let key else { return }
            guard let imageData else {
                try await Task.detached(priority: .userInitiated) { try sync.removeProfilePhoto(at: key) }.value
                self.photoSources.remove(key: key)
                return
            }
            let observed = try await self.systemPhotoDigest(localID: localID)
            let choice: ContactPhotoCropChoice = crop.map { .exactly($0) } ?? .existingOrNone
            try await Task.detached(priority: .userInitiated) {
                try sync.storeContactPhoto(at: key, data: imageData, crop: choice, makeCurrent: true,
                                           systemPhotoDigest: observed)
            }.value
            self.photoSources.record(key: key, original: await self.photoDigest(imageData), observed: observed)
        }
        return true
    }

    /// Reframes the photo that's showing without writing cropped bytes to Contacts.
    /// A stored photo's file isn't touched. Bytes are written only for a first crop
    /// of a photo only Contacts holds, or to adopt an external Contacts change, whose
    /// stored original stays on the contact.
    public func setContactPhotoCrop(for id: ContactID, crop: ContactPhotoCrop?, originalData: Data) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        guard let localID = contact(id: id)?.localID else { throw ContactPhotoEditError.photoChanged }
        guard photoWrites.insert(localID).inserted else { throw ContactPhotoEditError.saveInProgress }
        defer { photoWrites.remove(localID) }
        guard let photo = try await readPhoto(for: id, kind: .fullSize, marksPointerLoaded: false),
              photo.data == originalData else { throw ContactPhotoEditError.photoChanged }
        // These bytes are Contacts' copy of a file this device can't open, so
        // the original isn't here to frame.
        guard !photo.storedFileUnreadable else { throw ContactPhotoEditError.storedPhotoUnreadable }
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let key = SidecarKey(kind: .contact, id: guessWhoID)
        let observed = try await systemPhotoDigest(localID: localID)
        let expected = photo.systemPhotoDigest ?? observed
        if let blobID = photo.blobID, !photo.usesSystemPhoto, !photo.storedFileMissing {
            try await Task.detached(priority: .userInitiated) {
                try sync.setCurrentContactPhotoCrop(at: key, blobID: blobID, crop: crop, systemPhotoDigest: expected)
            }.value
        } else {
            let expectation: BlobFieldExpectation = photo.blobID.map { .matching($0) } ?? .absent
            try await Task.detached(priority: .userInitiated) {
                try sync.storeContactPhoto(at: key, data: photo.data, crop: .exactly(crop), makeCurrent: true,
                                           systemPhotoDigest: expected, expectation: expectation)
            }.value
        }
        photoSources.record(key: key, original: await photoDigest(photo.data), observed: observed)
        await refreshContact(localID: localID)
    }

    /// Every photo on the contact, newest first, with the one showing marked.
    /// Includes the photo only Contacts holds, when no stored photo stands for it.
    /// Spotting an external Contacts change takes the current photo's bytes and
    /// Contacts' own. No other photo's bytes are read. A failure reading those doesn't
    /// hide the rest of the list, which only needs pointers: that photo's own read
    /// reports it.
    public func contactPhotos(for id: ContactID) async throws -> [ContactPhotoItem] {
        guard let contact = contact(id: id) else { return [] }
        let shown: ShownPhoto
        var shownFailure: Error?
        do {
            shown = try await shownPhoto(for: id)
        } catch {
            Self.photoLog.error("current photo read failed while listing", metadata: error.logMetadata([
                "localID": .string(contact.localID),
            ]))
            shown = .stored
            shownFailure = error
        }
        var items: [ContactPhotoItem] = []
        if case .contacts = shown {
            items.append(ContactPhotoItem(id: ContactPhotoItem.contactsPhotoID, isCurrent: true, crop: nil,
                                          addedAt: nil, isAvailable: true))
        }
        guard let sync, let key = SidecarKey.forContact(contact) else {
            if let shownFailure { throw shownFailure }
            return items
        }
        let stored = try await Task.detached(priority: .userInitiated) {
            try sync.storedContactPhotos(at: key)
        }.value
        // With nothing stored to list, an empty list would wrongly say there are no photos.
        if let shownFailure, stored.photos.isEmpty { throw shownFailure }
        let currentID = shown.isStoredPhoto ? stored.current?.blobId : nil
        let sorted = stored.photos.sorted { first, second in
            if first.addedAt != second.addedAt { return first.addedAt > second.addedAt }
            let firstIsCurrent = first.pointer.blobId == currentID
            if firstIsCurrent != (second.pointer.blobId == currentID) { return firstIsCurrent }
            return first.pointer.blobId < second.pointer.blobId
        }
        return items + sorted.map { photo in
            ContactPhotoItem(id: photo.pointer.blobId, isCurrent: photo.pointer.blobId == currentID,
                             crop: photo.pointer.photoCrop, addedAt: photo.addedAt,
                             isAvailable: !unreadablePhotoBlobIDs.contains(photo.pointer.blobId))
        }
    }

    /// One photo's full bytes and crop. Returns nil while its file is downloading,
    /// which this starts, and throws `.storedPhotoUnreadable` for an older encrypted
    /// file this device can't open, which also marks the item unavailable. A store
    /// timeout stays `.timedOut`, and any other failed read throws `.photoReadFailed`.
    public func contactPhotoData(for id: ContactID, photoID: String) async throws -> ContactPhoto? {
        guard let contact = contact(id: id) else { return nil }
        do {
            if photoID == ContactPhotoItem.contactsPhotoID {
                return try await systemPhoto(for: contact, kind: .fullSize)
            }
            guard let sync, let key = SidecarKey.forContact(contact) else { return nil }
            let photo = try await Task.detached(priority: .userInitiated) {
                try sync.storedContactPhoto(at: key, blobID: photoID)
            }.value
            if photo != nil { unreadablePhotoBlobIDs.remove(photoID) }
            return photo
        } catch ContactStoreError.contactNotFound(_) {
            return nil
        } catch SidecarBlobCryptoError.cannotDecrypt {
            unreadablePhotoBlobIDs.insert(photoID)
            throw ContactPhotoEditError.storedPhotoUnreadable
        }
    }

    /// Adds a photo to the contact without changing the current one, unless the
    /// contact shows no photo. Bytes already on the contact are reused.
    public func addContactPhoto(for id: ContactID, imageData: Data, crop: ContactPhotoCrop?) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        guard let localID = contact(id: id)?.localID else { throw ContactPhotoEditError.photoListChanged }
        if case .none = try await shownPhoto(for: id) {
            try await setContactPhoto(for: id, imageData: imageData, crop: crop)
            return
        }
        guard photoWrites.insert(localID).inserted else { throw ContactPhotoEditError.saveInProgress }
        defer { photoWrites.remove(localID) }
        let key = SidecarKey(kind: .contact, id: try await resolveOrMintGuessWhoID(for: id))
        let choice: ContactPhotoCropChoice = crop.map { .exactly($0) } ?? .existingOrNone
        try await Task.detached(priority: .userInitiated) {
            try sync.storeContactPhoto(at: key, data: imageData, crop: choice, makeCurrent: false,
                                       systemPhotoDigest: nil)
        }.value
        await refreshContact(localID: localID)
    }

    /// Makes a photo already on the contact the current one, with its own crop,
    /// and writes it to Contacts. Keeps the photo it replaces.
    public func setCurrentContactPhoto(for id: ContactID, photoID: String) async throws {
        // The photo only Contacts holds is only ever listed as current.
        guard photoID != ContactPhotoItem.contactsPhotoID else { return }
        guard let sync else { throw SidecarUnavailableError() }
        guard let localID = contact(id: id)?.localID else { throw ContactPhotoEditError.photoListChanged }
        guard photoWrites.insert(localID).inserted else { throw ContactPhotoEditError.saveInProgress }
        defer { photoWrites.remove(localID) }
        let key = SidecarKey(kind: .contact, id: try await resolveOrMintGuessWhoID(for: id))
        let stored = try await Task.detached(priority: .userInitiated) {
            try sync.storedContactPhotos(at: key)
        }.value
        guard stored.photos.contains(where: { $0.pointer.blobId == photoID }) else {
            throw ContactPhotoEditError.photoListChanged
        }
        guard let chosen = try await contactPhotoData(for: id, photoID: photoID) else {
            throw ContactPhotoEditError.photoPending
        }
        let shown = await shownPhotoIfKnown(for: id)
        let previousSystemData = try await systemPhotoBytes(localID: localID)
        if case .stored = shown, stored.current?.blobId == photoID,
           await photoDigest(previousSystemData) == stored.current?.systemPhotoDigest {
            return
        }
        let kept = await keepShownContactsPhoto(shown, key: key)
        Self.saveLog.notice("contact save requested", metadata: [
            "op": "setCurrentContactPhoto", "localID": .string(localID),
            "bytes": .stringConvertible(chosen.data.count),
        ])
        try await changeSystemPhoto(localID: localID, to: chosen.data, restoring: previousSystemData,
                                    kept: kept, key: key) {
            let observed = try await self.systemPhotoDigest(localID: localID)
            try await Task.detached(priority: .userInitiated) {
                try sync.setCurrentContactPhoto(at: key, blobID: photoID, systemPhotoDigest: observed)
            }.value
            self.photoSources.record(key: key, original: await self.photoDigest(chosen.data), observed: observed)
        }
    }

    /// Removes a photo for good, on every device. Deleting the photo that's showing
    /// clears it from Contacts too, and no other photo becomes current on its own.
    /// Throws `.photoPending` and changes nothing while its file is still downloading,
    /// which this starts. A file that's truly missing doesn't stop the delete, so a
    /// photo stuck waiting for one can always be cleared.
    public func deleteContactPhoto(for id: ContactID, photoID: String) async throws {
        guard let contact = contact(id: id) else { throw ContactPhotoEditError.photoListChanged }
        let localID = contact.localID
        guard photoWrites.insert(localID).inserted else { throw ContactPhotoEditError.saveInProgress }
        defer { photoWrites.remove(localID) }
        let shown = try await shownPhoto(for: id)
        if photoID == ContactPhotoItem.contactsPhotoID {
            guard case .contacts = shown else { throw ContactPhotoEditError.photoListChanged }
            let previousSystemData = try await systemPhotoBytes(localID: localID)
            Self.saveLog.notice("contact save requested", metadata: [
                "op": "deleteContactPhoto", "localID": .string(localID), "bytes": "0",
            ])
            try await changeSystemPhoto(localID: localID, to: nil, restoring: previousSystemData,
                                        kept: nil, key: nil) {}
            return
        }
        guard let sync else { throw SidecarUnavailableError() }
        guard let key = SidecarKey.forContact(contact) else { throw ContactPhotoEditError.photoListChanged }
        // Another device may still read an older encrypted file, so it stays. A read
        // that fails can't rule that out, so it refuses too.
        _ = try await contactPhotoData(for: id, photoID: photoID)
        // Before clearing Contacts, so a refusal leaves everything as it was.
        let isPending = try await Task.detached(priority: .userInitiated) {
            try sync.isContactPhotoFilePending(at: key, blobID: photoID)
        }.value
        guard !isPending else { throw ContactPhotoEditError.photoPending }
        let stored = try await Task.detached(priority: .userInitiated) {
            try sync.storedContactPhotos(at: key)
        }.value
        let delete = { @Sendable in try sync.deleteContactPhoto(at: key, blobID: photoID) }
        if shown.isStoredPhoto, stored.current?.blobId == photoID {
            let previousSystemData = try await systemPhotoBytes(localID: localID)
            Self.saveLog.notice("contact save requested", metadata: [
                "op": "deleteContactPhoto", "localID": .string(localID), "bytes": "0",
            ])
            try await changeSystemPhoto(localID: localID, to: nil, restoring: previousSystemData,
                                        kept: nil, key: key) {
                try await Task.detached(priority: .userInitiated, operation: delete).value
                self.photoSources.remove(key: key)
            }
        } else {
            try await Task.detached(priority: .userInitiated, operation: delete).value
            await refreshContact(localID: localID)
        }
    }

    /// What the contact shows right now.
    private enum ShownPhoto {
        case none
        /// Contacts' own bytes, which no stored photo stands for.
        case contacts(Data)
        /// The `profilePhoto` cell's photo, even while its file is downloading or
        /// can't be read here.
        case stored
        /// The `profilePhoto` cell's photo, with Contacts' bytes showing because its
        /// file isn't here. It may be gone for good, so those bytes are worth keeping.
        case storedFileMissing(contactsCopy: Data)
        case unknown

        var isStoredPhoto: Bool {
            switch self {
            case .stored, .storedFileMissing: return true
            case .none, .contacts, .unknown: return false
            }
        }
    }

    private func shownPhoto(for id: ContactID) async throws -> ShownPhoto {
        do {
            guard let photo = try await readPhoto(for: id, kind: .fullSize, marksPointerLoaded: false) else {
                return .none
            }
            if photo.storedFileMissing { return .storedFileMissing(contactsCopy: photo.data) }
            if photo.usesSystemPhoto { return .contacts(photo.data) }
            return photo.blobID != nil || photo.storedFileUnreadable ? .stored : .contacts(photo.data)
        } catch SidecarStoreError.notYetDownloaded {
            return .stored
        }
    }

    /// For a change that goes ahead anyway when this can't be determined.
    private func shownPhotoIfKnown(for id: ContactID) async -> ShownPhoto {
        do {
            return try await shownPhoto(for: id)
        } catch {
            recordFailure("reading the contact's photo before a change failed", error)
            return .unknown
        }
    }

    /// A photo only Contacts holds would be lost when Contacts is overwritten, so it
    /// becomes a stored photo first. Best-effort: this never blocks the change. Returns
    /// its blob ID when this stored a new photo, so a failed change can undo it.
    private func keepShownContactsPhoto(_ shown: ShownPhoto, key: SidecarKey?) async -> String? {
        let data: Data
        switch shown {
        case .contacts(let bytes), .storedFileMissing(let bytes): data = bytes
        case .none, .stored, .unknown: return nil
        }
        guard let sync, let key, !data.isEmpty else { return nil }
        do {
            let write = try await Task.detached(priority: .userInitiated) {
                try sync.storeContactPhoto(at: key, data: data, crop: .existingOrNone, makeCurrent: false,
                                           systemPhotoDigest: nil)
            }.value
            return write.isNew ? write.pointer.blobId : nil
        } catch {
            recordFailure("keeping the Contacts photo failed", error)
            return nil
        }
    }

    /// Writes Contacts, then commits. The two can't share a transaction, so a failed
    /// commit restores the photo Contacts had. Either failure also removes `kept`,
    /// because Contacts still holds those bytes. If the restore fails it doesn't,
    /// because then this is the only copy left.
    private func changeSystemPhoto(
        localID: String,
        to imageData: Data?,
        restoring previousSystemData: Data?,
        kept: String?,
        key: SidecarKey?,
        commit: () async throws -> Void
    ) async throws {
        systemPhotoWrites.insert(localID)
        defer { systemPhotoWrites.remove(localID) }
        do {
            try await contactsStore.setImageData(localID: localID, imageData: imageData)
        } catch {
            await discardKeptPhoto(kept, key: key)
            throw error
        }
        do {
            try await commit()
        } catch {
            Self.saveLog.error("contact photo commit failed, restoring previous photo",
                               metadata: error.logMetadata(["localID": .string(localID)]))
            do {
                try await contactsStore.setImageData(localID: localID, imageData: previousSystemData)
            } catch let restoreError {
                Self.saveLog.error("contact photo restore failed",
                                   metadata: restoreError.logMetadata(["localID": .string(localID)]))
                await refreshContact(localID: localID)
                throw ContactPhotoEditError.restoreFailed(save: error.localizedDescription,
                                                         restore: restoreError.localizedDescription)
            }
            await discardKeptPhoto(kept, key: key)
            await refreshContact(localID: localID)
            throw error
        }
        await refreshContact(localID: localID)
    }

    private func discardKeptPhoto(_ blobID: String?, key: SidecarKey?) async {
        guard let sync, let key, let blobID else { return }
        do {
            try await Task.detached(priority: .userInitiated) {
                try sync.deleteContactPhoto(at: key, blobID: blobID)
            }.value
        } catch {
            Self.saveLog.error("kept contact photo could not be undone",
                               metadata: error.logMetadata(["id": .string(key.id), "blobId": .string(blobID)]))
        }
    }

    private func systemPhotoDigest(localID: String) async throws -> String {
        await photoDigest(try await systemPhotoBytes(localID: localID))
    }

    private func photoDigest(_ data: Data?) async -> String {
        await Task.detached(priority: .userInitiated) { ContactPhotoSourceTracker.digest(data) }.value
    }

    // INTERNAL identifiers, NOT display strings: `fields(for:)` excludes `.blob`
    // fields from the user-visible custom-fields list, so these tokens never reach
    // the UI.

    /// The fixed cell naming the current photo. Holds a copy of its pointer.
    nonisolated static let profilePhotoFieldName = "profilePhoto"

    /// Every stored photo has one of these cells, keyed by its blobId.
    nonisolated static let contactPhotoFieldName = "contactPhoto"

    /// The single previous photo older builds kept. A live one is just another photo
    /// on the contact. This build reads it and never writes it, apart from deleting it.
    nonisolated static let previousPhotoFieldName = "previousPhoto"

    /// Field NAMES that external writers (the CLI/MCP write tools, imports)
    /// must never create or replace via the upsert-by-name path. The upsert
    /// REPLACES an existing same-name field of a different type, so a caller
    /// writing a field named "previousPhoto" would clobber a stored photo's
    /// pointer, and one named "note" would overwrite a user note in place
    /// (`notes(at:)` selects on `field == "note"`). Centralized here, next to
    /// `previousPhotoFieldName`, so a new internal name gets added in one
    /// place (plans/cli-mcp.md Phase 2 custom-field guardrails).
    public nonisolated static let reservedFieldNames: Set<String> = [
        ContactsRepository.previousPhotoFieldName,
        ContactsRepository.profilePhotoFieldName,
        ContactsRepository.contactPhotoFieldName,
        GuessWhoSync.contactNoteFieldName,
        GuessWhoSync.eventTagFieldName,
    ]

    /// Whether `name` collides with a reserved internal field name. The
    /// comparison is case-insensitive on the trimmed name: only the exact
    /// name collides mechanically, but a near-miss ("PreviousPhoto") would
    /// only ever confuse — reject it too.
    public nonisolated static func isReservedFieldName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return reservedFieldNames.contains {
            $0.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    /// Best-effort MIME sniff for a photo pointer's `contentType`. CN
    /// usually hands back JPEG, sometimes PNG; anything else is recorded as a
    /// generic octet-stream (the bytes are stored faithfully regardless).
    nonisolated static func imageContentType(of data: Data) -> String {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if data.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        return "application/octet-stream"
    }

    /// Apply selected fields from a parsed LinkedIn profile to an existing
    /// contact and return the refreshed contact. The single package-side entry
    /// point that owns the merge + save rules (the app only chooses which
    /// `fields` to apply and presents the result).
    ///
    /// Rules:
    /// - CNContact fields (name/jobTitle/organization/emails/websites/LinkedIn
    ///   URL) are MERGED, never replaced. New emails/websites are appended to the
    ///   existing set (case-insensitive for emails; scheme-insensitive for URLs);
    ///   existing values — including the internal `guesswho://` identity URL —
    ///   are preserved. Name/title/org overwrite only when that field is chosen.
    /// - Sidecar fields (headline/about/location) are stored as notes prefixed
    ///   with "LinkedIn …: " so the source is obvious to the user.
    /// - `photo` routes through `setContactPhoto`, so replacing an existing
    ///   photo keeps it on the contact. Skipped entirely when the incoming bytes
    ///   equal the contact's current photo (re-import) or the payload's data URL
    ///   doesn't decode.
    ///
    /// Throws if the contact can't be fetched/saved. Returns the refreshed
    /// `Contact` (CNContact fields; sidecar notes are read separately).
    ///
    /// NOTE: adding the headline/about/location notes can MINT a GuessWho ID
    /// for a previously-unreconciled contact. After this call, use the RETURNED
    /// contact's `contactID` for follow-up sidecar reads — an older `ContactID`
    /// held by the caller may be pre-mint (stale).
    @discardableResult
    public func applyLinkedIn(
        profile: LinkedInProfile,
        to id: ContactID,
        fields: Set<LinkedInField>
    ) async throws -> Contact {
        guard var edited = try await editableContact(id: id) else {
            throw ContactStoreError.contactNotFound(localID: id.localID)
        }

        if fields.contains(.name), let full = profile.fullName?.trimmed, !full.isEmpty {
            let parts = full.split(separator: " ", maxSplits: 1).map(String.init)
            edited.givenName = parts.first ?? full
            edited.familyName = parts.count > 1 ? parts[1] : ""
        }
        if fields.contains(.nickname), let nickname = profile.nickname?.trimmed, !nickname.isEmpty {
            edited.nickname = nickname
        }
        if fields.contains(.jobTitle), let v = profile.title?.trimmed, !v.isEmpty {
            edited.jobTitle = v
        }
        if fields.contains(.organization), let v = profile.org?.trimmed, !v.isEmpty {
            edited.organizationName = v
        }
        // Rice directory pages carry the person's unit(s) but never name the
        // school as employer, so we treat the primary unit as the contact's
        // Department — the real CNContact field. That lets the unit join the
        // organization → department hierarchy and become a favorite, mirroring
        // the auto-set "Rice University" organization. A page can list several
        // units (one per line); the Contacts Department field holds one, so we
        // take the first. TLS keeps its own custom "<dschool department>" field
        // below (that source has no organization/department hierarchy).
        if fields.contains(.department), profile.isRiceProfile,
           let primary = profile.primaryDepartment {
            edited.departmentName = primary
        }
        if fields.contains(.emails) {
            let additions = Self.newValues(
                profile.contactInfo?.emails ?? [],
                notIn: edited.emailAddresses.map(\.value),
                key: Self.emailDedupKey
            )
            // CNContact field — default label (empty -> the adapter passes nil,
            // so Contacts assigns its own default). NOT "LinkedIn".
            edited.emailAddresses += additions.map { LabeledValue(label: "", value: $0) }
        }
        if fields.contains(.phones) {
            let additions = Self.newValues(
                profile.contactInfo?.phones ?? [],
                notIn: edited.phoneNumbers.map(\.value),
                key: Self.phoneDedupKey
            )
            edited.phoneNumbers += additions.map { LabeledValue(label: "", value: $0) }
        }
        if fields.contains(.websites) {
            let additions = Self.newValues(
                profile.contactInfo?.websites ?? [],
                notIn: edited.urlAddresses.map(\.value),
                key: Self.urlDedupKey
            )
            // CNContact field — default label (empty -> adapter passes nil).
            edited.urlAddresses += additions.map { LabeledValue(label: "", value: $0) }
            if profile.isRiceProfile,
               let riceURL = profile.sourceUrl?.trimmed, !riceURL.isEmpty,
               !edited.urlAddresses.contains(where: { Self.urlDedupKey($0.value) == Self.urlDedupKey(riceURL) }) {
                edited.urlAddresses.append(LabeledValue(label: "Rice", value: riceURL))
            }
        }
        if fields.contains(.linkedInURL),
           let url = (profile.contactInfo?.profileUrl ?? profile.sourceUrl)?.trimmed, !url.isEmpty {
            let slug = LinkedInURL.slug(from: url) ?? ""
            // A LinkedIn social profile is identified by its service ("LinkedIn");
            // existing ones may store only a username (no urlString), so match on
            // service or a same-slug urlString/username, not urlString alone.
            let existingIndex = edited.socialProfiles.firstIndex { lp in
                let p = lp.value
                if p.service.caseInsensitiveCompare("LinkedIn") == .orderedSame { return true }
                if !p.urlString.isEmpty, LinkedInURL.sameProfile(p.urlString, url) { return true }
                if !p.username.isEmpty, !slug.isEmpty, p.username.caseInsensitiveCompare(slug) == .orderedSame { return true }
                return false
            }
            // Contacts' LinkedIn social-profile field expects the USERNAME, not a
            // URL — it derives the URL from the username, and a stored URL shows
            // blank in the normal card view. So store just the slug.
            if let i = existingIndex {
                // Already has a LinkedIn profile — don't duplicate. Fill in the
                // username if it's missing.
                if edited.socialProfiles[i].value.username.isEmpty, !slug.isEmpty {
                    edited.socialProfiles[i].value.username = slug
                }
            } else if !slug.isEmpty {
                edited.socialProfiles.append(LabeledSocialProfile(
                    label: "LinkedIn",
                    value: SocialProfile(urlString: "", username: slug, service: "LinkedIn")
                ))
            }
        }

        try await saveContact(edited, for: id)

        do {
        // Sidecar key/value fields (headline/about/location aren't CNContact
        // fields). UPSERT by name (not append-only notes) so re-importing the
        // same profile updates the value instead of duplicating it. Names are
        // prefixed "LinkedIn " so the source is obvious.
        if fields.contains(.headline), let head = profile.headline?.trimmed, !head.isEmpty {
            // The raw headline is a single free-text line (e.g. "Principal AI
            // Consultant | Driving Sustainable Value…"). When the parser had no
            // Experience-derived current position AND the headline didn't parse
            // as "<Title> at <Org>", this field is the only place the title/bio
            // survives.
            _ = try await upsertField(for: id, field: "LinkedIn Headline", value: head, type: .note)
        }
        if fields.contains(.about), let about = profile.about?.trimmed, !about.isEmpty {
            // About is multi-line prose.
            let fieldName = profile.isRiceProfile ? "Rice Bio" : "LinkedIn About"
            _ = try await upsertField(for: id, field: fieldName, value: about, type: .multilineNote)
        }
        if fields.contains(.location), let loc = profile.location?.trimmed, !loc.isEmpty {
            // Location is a single line.
            let fieldName = profile.isTLSProfile
                ? LinkedInProfile.dschoolLocationFieldName
                : "LinkedIn Location"
            _ = try await upsertField(for: id, field: fieldName, value: loc, type: .note)
        }
        // Office/building is a single line. Only the profiles.rice.edu directory
        // parser produces one, so it always reads as "Rice Office". UPSERT by
        // name so a re-import updates the value in place.
        if fields.contains(.office), let office = profile.office?.trimmed, !office.isEmpty {
            _ = try await upsertField(for: id, field: "Rice Office", value: office, type: .note)
        }
        // TLS only. Rice routes its department into the real Contacts Department
        // field above (before the save), so it feeds the organization →
        // department hierarchy. The TLS source has no such hierarchy, so its
        // unit(s) stay in a custom field — kept multiline because a person can
        // belong to several units, one per line.
        if fields.contains(.department), profile.isTLSProfile,
           let department = profile.department?.trimmed, !department.isEmpty {
            _ = try await upsertField(
                for: id,
                field: LinkedInProfile.dschoolDepartmentFieldName,
                value: department,
                type: .multilineNote
            )
        }
        // Migrate away from the pre-hierarchy "Rice Department" custom note: the
        // unit now lives in the real Department field (set above, before the
        // save), so drop any stale note an earlier import left, to avoid showing
        // the value in two places. No-op when none exists (a brand-new contact,
        // or one imported after this change). Best-effort (soft-delete, so it is
        // recoverable): the card write already succeeded, so a cleanup hiccup
        // must not fail the whole import.
        if fields.contains(.department), profile.isRiceProfile, profile.primaryDepartment != nil {
            for stale in self.fields(for: id) where stale.field == "Rice Department" {
                try? await deleteField(for: id, id: stale.id)
            }
        }
        if fields.contains(.role), let role = profile.role?.trimmed, !role.isEmpty {
            _ = try await upsertField(
                for: id,
                field: LinkedInProfile.dschoolRoleFieldName,
                value: role,
                type: .note
            )
        }
        if fields.contains(.ama) {
            let values = (profile.ama ?? []).map(\.trimmed).filter { !$0.isEmpty }
            if !values.isEmpty {
                _ = try await upsertField(
                    for: id,
                    field: LinkedInProfile.dschoolAMAFieldName,
                    value: values.joined(separator: "\n"),
                    type: .multilineNote
                )
            }
        }

        // Photo: route through the contact-image write path, which keeps the
        // replaced photo. A re-import of the same profile must be a no-op: this
        // catches bytes Contacts returns as given, and the write path catches
        // the rest by matching the stored original.
        if fields.contains(.photo),
           let incoming = profile.photo?.decodedData(), !incoming.isEmpty {
            let current = try await contactsStore.loadImageData(localID: edited.localID)
            if current != incoming {
                try await setContactPhoto(for: id, imageData: incoming)
            }
        }
        } catch {
            // The Contacts record was already saved. Even when a later custom
            // field or photo fails, this was a real (partial) import and must
            // participate in Last Modified ordering before the original error
            // is rethrown to the caller.
            await stampModifiedBestEffort(id, operation: "partial profile import")
            throw error
        }

        // Imports are edits even when every selected value already happened to
        // match. Stamp the completion time so batch imports and single-profile
        // imports appear correctly in the Last Modified order. Timestamp
        // persistence is best-effort: the Contacts write may already have
        // succeeded, so a sidecar failure must not report the whole import as
        // failed and invite a duplicate retry.
        await stampModifiedBestEffort(id, operation: "profile import")

        return contact(id: id) ?? edited
    }

    /// Adds the values that `urls` carry to the contact's Contacts record —
    /// the card's email, phone, and website rows — and returns how many rows
    /// it added to each field. The package entry point behind dropping a
    /// `mailto:`, `tel:`, or web URL onto a contact.
    ///
    /// Each URL goes by its scheme, in any case:
    /// - `http` / `https`: its `absoluteString` is a website (`urlAddresses`).
    /// - `mailto`: each address is an email (`emailAddresses`). The part
    ///   before any `?` is percent-decoded, then split at `,` and `;`; the
    ///   query (`subject=`, `cc=`, …) is ignored. An entry in display-name
    ///   form (`Jane Doe <jane@x.com>`) gives the address inside its last
    ///   `<…>`. An entry is kept only when it is then a bare address (see
    ///   `bareEmailAddress(in:)`).
    /// - `tel`: the number before any `;` parameter (`;ext=`, …),
    ///   percent-decoded, is a phone number (`phoneNumbers`), kept as written
    ///   so Contacts formats it. `tel:5550100` and `tel://5550100` are the
    ///   same number. A number with no digits is skipped.
    /// - Any other scheme (`message:`, `file:`, `ftp:`, …) is ignored, not an
    ///   error. An input with no value returns zero without reading the
    ///   contact.
    ///
    /// The merge is the LinkedIn import's, field by field:
    /// - A value the contact already has, or one repeated in `urls`, is
    ///   skipped. Emails compare by `emailDedupKey` (trimmed, lowercased),
    ///   phone numbers by `phoneDedupKey` (the E.164 digits, without the `+`,
    ///   of the first of several parses that succeeds, else the digits; see
    ///   `PhoneNumberDisplayFormatter.comparisonKey(for:region:)`), and
    ///   websites by the scheme-insensitive
    ///   `urlDedupKey` (scheme, a leading `www.`, a trailing slash, and case
    ///   do not count). The first spelling wins, and input order is kept.
    /// - New rows get the default label (empty -> adapter passes nil).
    /// - Nothing new: no save and no Last Modified stamp. Something new: ONE
    ///   save for all three fields, then stamp Last Modified best-effort so
    ///   the contact sorts as edited. The stamp can MINT a GuessWho ID for a
    ///   previously-unreconciled contact.
    ///
    /// **Caller precondition:** await each call before starting the next write
    /// to the same contact — this method, `highlightEmail(_:for:)`, or any
    /// other card or sidecar write. Pass all the URLs of one drop in ONE call,
    /// and chain drops the way the card chains `highlightDropTask` (each drop
    /// awaits the one before it). This method reads the card and then saves
    /// the WHOLE card back (the adapter's `apply(_:to:)` sets every
    /// `emailAddresses`, `phoneNumbers`, and `urlAddresses` row from the saved
    /// value), so two calls that overlap can both read the same rows and the
    /// later save wins: a row the first call added is LOST, although both
    /// calls report it as added. An overlap with a write that mints the
    /// contact's identity also has the reconcile risk the
    /// `highlightEmail(_:for:)` precondition names
    /// (docs/highlighted-emails.md).
    ///
    /// Throws `ContactStoreError.contactNotFound` when the contact is gone, like
    /// `applyLinkedIn`, and rethrows a failed save.
    @discardableResult
    public func addContactValues(from urls: [URL], for id: ContactID) async throws -> AddedContactValues {
        let offered = Self.contactValues(in: urls)
        guard !offered.isEmpty else { return AddedContactValues() }
        guard var edited = try await editableContact(id: id) else {
            throw ContactStoreError.contactNotFound(localID: id.localID)
        }
        let emails = Self.newValues(
            offered.emailAddresses,
            notIn: edited.emailAddresses.map(\.value),
            key: Self.emailDedupKey
        )
        let phones = Self.newValues(
            offered.phoneNumbers,
            notIn: edited.phoneNumbers.map(\.value),
            key: Self.phoneDedupKey
        )
        let websites = Self.newValues(
            offered.urlAddresses,
            notIn: edited.urlAddresses.map(\.value),
            key: Self.urlDedupKey
        )
        let added = AddedContactValues(
            emailAddresses: emails.count,
            phoneNumbers: phones.count,
            urlAddresses: websites.count
        )
        // Counts only: an address, a number, or a URL is user data and never
        // goes in the log.
        Self.saveLog.notice("contact values add requested", metadata: [
            "op": "addContactValues", "localID": .string(edited.localID),
            "offered": .stringConvertible(urls.count),
            "emails": .stringConvertible(offered.emailAddresses.count),
            "phones": .stringConvertible(offered.phoneNumbers.count),
            "web": .stringConvertible(offered.urlAddresses.count),
            "newEmails": .stringConvertible(added.emailAddresses),
            "newPhones": .stringConvertible(added.phoneNumbers),
            "newWeb": .stringConvertible(added.urlAddresses),
        ])
        guard added.total > 0 else { return added }

        // CNContact fields — default label (empty -> adapter passes nil).
        edited.emailAddresses += emails.map { LabeledValue(label: "", value: $0) }
        edited.phoneNumbers += phones.map { LabeledValue(label: "", value: $0) }
        edited.urlAddresses += websites.map { LabeledValue(label: "", value: $0) }
        try await saveContact(edited, for: id)
        await stampModifiedBestEffort(id, operation: "add contact values")
        return added
    }

    /// The values a list of URLs carries for each field, in input order and
    /// not yet deduplicated.
    private struct OfferedContactValues {
        var emailAddresses: [String] = []
        var phoneNumbers: [String] = []
        var urlAddresses: [String] = []

        var isEmpty: Bool {
            emailAddresses.isEmpty && phoneNumbers.isEmpty && urlAddresses.isEmpty
        }
    }

    /// Routes each URL by its scheme; see `addContactValues(from:for:)` for
    /// the rules.
    private static func contactValues(in urls: [URL]) -> OfferedContactValues {
        var values = OfferedContactValues()
        for url in urls {
            switch url.scheme?.lowercased() {
            case "http", "https":
                values.urlAddresses.append(url.absoluteString)
            case "mailto":
                values.emailAddresses += mailtoAddresses(url)
            case "tel":
                if let number = telNumber(url) { values.phoneNumbers.append(number) }
            default:
                continue
            }
        }
        return values
    }

    /// The part of `url` after `<scheme>:` and before any `?` or `#`, still
    /// percent-encoded, with a leading `//` dropped, so `tel://5550100` gives
    /// the same part as `tel:5550100` (in the `//` form the value is the
    /// URL's host, and its path is empty).
    private static func schemeSpecificPart(of url: URL) -> Substring {
        let string = url.absoluteString
        guard let colon = string.firstIndex(of: ":") else { return "" }
        var part = string[string.index(after: colon)...]
        if part.hasPrefix("//") { part = part.dropFirst(2) }
        if let end = part.firstIndex(where: { $0 == "?" || $0 == "#" }) { part = part[..<end] }
        return part
    }

    /// The addresses of a `mailto:` URL, in order. The part before any `?` is
    /// percent-decoded FIRST and then split at `,` and `;`, so a list encoded
    /// whole (`a%40x.com%2Cb%40y.com`, as `encodeURIComponent` writes it) and
    /// an Outlook-style `;` list each give one address per entry. Each entry
    /// goes through `bareEmailAddress(in:)`; one that gives no address is
    /// left out, and so is the whole list when it does not percent-decode.
    private static func mailtoAddresses(_ url: URL) -> [String] {
        guard let decoded = schemeSpecificPart(of: url).removingPercentEncoding else { return [] }
        return decoded
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .compactMap(bareEmailAddress(in:))
    }

    /// The address one entry of a `mailto:` list names: the part inside the
    /// entry's last `<…>` when it has one (`Jane Doe <jane@x.com>`), else
    /// the whole entry, trimmed. Nil unless that is a bare address: exactly
    /// one `@` with text on both sides, and no whitespace, `<`, `>`, `,`,
    /// `;`, or `"`. A quoted name with a comma (`"Doe, Jane" <jane@x.com>`)
    /// is split in two by the list split; the half with the brackets still
    /// gives the address, and the other half gives none.
    private static func bareEmailAddress(in entry: Substring) -> String? {
        var candidate = entry
        if let open = entry.lastIndex(of: "<") {
            let inside = entry[entry.index(after: open)...]
            guard let close = inside.firstIndex(of: ">") else { return nil }
            candidate = inside[..<close]
        }
        let address = String(candidate).trimmed
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !address.contains(where: { $0.isWhitespace || "<>,;\"".contains($0) })
        else { return nil }
        return address
    }

    /// The number of a `tel:` URL: the part before any `;` parameter,
    /// percent-decoded and trimmed (of a trailing `/` too, which the `//`
    /// form can carry), as written. Nil when it does not percent-decode or
    /// has no digit.
    private static func telNumber(_ url: URL) -> String? {
        let beforeParameters = schemeSpecificPart(of: url)
            .split(separator: ";", omittingEmptySubsequences: false).first ?? ""
        guard let number = String(beforeParameters).removingPercentEncoding?
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/"))),
              number.contains(where: \.isNumber)
        else { return nil }
        return number
    }

    /// New members of `incoming` not already present in `existing`, compared by
    /// `key`, preserving incoming order, de-duped, trimmed, and dropping empties.
    private static func newValues(
        _ incoming: [String],
        notIn existing: [String],
        key: (String) -> String
    ) -> [String] {
        let have = Set(existing.map(key))
        var seen = Set<String>()
        var out: [String] = []
        for raw in incoming {
            let value = raw.trimmed
            let k = key(value)
            guard !k.isEmpty, !have.contains(k), !seen.contains(k) else { continue }
            seen.insert(k)
            out.append(value)
        }
        return out
    }

    /// Scheme-insensitive URL dedup key: strips scheme, a leading `www.`, and a
    /// trailing slash; lowercased. So "adamwulf.me" == "https://www.adamwulf.me/".
    private static func urlDedupKey(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = t.range(of: "://") { t = String(t[r.upperBound...]) }
        if t.hasPrefix("www.") { t = String(t.dropFirst(4)) }
        while t.hasSuffix("/") { t = String(t.dropLast()) }
        return t
    }

    /// Phone dedup key: `PhoneNumberDisplayFormatter.comparisonKey(for:)` in
    /// the device's region — the E.164 digits without the `+` (plus any
    /// extension's digits) when the number parses, else its digits. It tries
    /// a type-checked parse in the region; then, outside the NANP only, a
    /// type-checked parse with a `+` added; then a parse with no type check;
    /// then the digits. So a dropped `+1 555 010 0123` matches a stored
    /// `(555) 010-0123` on a US device, and outside the NANP a full number
    /// written with its country code but no `+` matches the same number
    /// written with one. Limits (see `comparisonKey`): such a number whose
    /// digits are also a valid national number of the region (on an AT
    /// device) reads as national; outside the NANP a no-`+` national number
    /// in a range the metadata does not list can read as another country's
    /// number; and in the NANP a foreign full number with no `+` whose
    /// digits look like a NANP number reads as NANP, so it does not match
    /// its `+` spelling.
    private static func phoneDedupKey(_ s: String) -> String {
        PhoneNumberDisplayFormatter.shared.comparisonKey(for: s)
    }

    /// Case-insensitive email dedup key: trimmed and lowercased.
    private static func emailDedupKey(_ s: String) -> String {
        s.trimmed.lowercased()
    }

    /// Deletes the cached contact addressed by `ContactID`. Returns `false`
    /// when the id no longer resolves, matching the former app-side guard.
    @discardableResult
    public func deleteContact(id: ContactID) async throws -> Bool {
        guard let localID = contact(id: id)?.localID else { return false }
        try await contactsStore.delete(localID: localID)
        removeContact(localID: localID)
        return true
    }

    /// Re-read one Contacts record addressed by `ContactID` into the cache.
    public func refreshContact(id: ContactID) async {
        guard let localID = contact(id: id)?.localID else { return }
        await refreshContact(localID: localID)
    }

    /// Remove a just-deleted record addressed by `ContactID` from the cache.
    public func removeContact(id: ContactID) {
        guard let localID = contact(id: id)?.localID else { return }
        removeContact(localID: localID)
    }

    /// The reconciled GuessWho UUID carried by `contact` (`ContactID(contact:)
    /// .guessWhoID`), or `nil` when the contact has no valid `guesswho://` URL
    /// yet — NOT the `localID` fallback: an unreconciled contact has no sidecar
    /// data to key on, so callers binding favorites/notes/links/tags must get
    /// `nil` and stand down rather than a transient `localID`.
    ///
    /// A PURE function of the passed contact — no cache read, so no cache-miss
    /// window; it reads the UUID off the live record the caller already holds
    /// via `SidecarKey`, exactly as `Contact.contactID` and `contact(id:)` do.
    /// The sanctioned way for the app to read an OPENED contact's own GuessWho
    /// UUID without reaching into `ContactID.guessWhoID` (which is `package`):
    /// the detail view holds the loaded `Contact` and binds its sidecar stores
    /// on this.
    package func guessWhoID(in contact: Contact) -> String? {
        ContactID(contact: contact).guessWhoID
    }

    /// Debug-only identity diagnostics for an app detail surface. The app may
    /// render these values, but parsing and classification of GuessWho identity
    /// URLs stays in the package.
    public func identityDebugInfo(for contact: Contact) -> ContactIdentityDebugInfo {
        ContactIdentityDebugInfo(
            contactsIdentifier: contact.localID,
            guessWhoID: guessWhoID(in: contact),
            guessWhoURLs: contact.urlAddresses.filter { SidecarKey.parseGuessWhoContactURL($0.value) != nil }
        )
    }

    /// Resolves a BARE GuessWho UUID (a `SidecarKey` endpoint id, a
    /// `Favorite.id`, etc.) to its cached `Contact` via a clean pointer hop:
    /// `guessWhoIDToLocalID[uuid]` → `contactsByLocalID[localID]`. No confirm-
    /// guard is needed — `guessWhoIDToLocalID` is keyed ONLY on real
    /// `guessWhoID`s (unreconciled contacts are excluded), so it can never return
    /// a `localID`-coincidence. Input is lowercased to match the canonical keys
    /// (`SidecarKey` / `Favorite` already lowercase — defensive). Returns `nil`
    /// for an unknown/retired UUID or a string that is only some contact's
    /// `localID` — the "unavailable" contract, never a wrong-contact fallback.
    ///
    /// STAYS PUBLIC: favorites and links sync between devices and so persist the
    /// stable GuessWho UUID (not a `ContactID`, which carries the transient
    /// `localID` and is not `Codable` for that reason). The app reads bare
    /// guessWhoID strings off disk and resolves them here — the bridge that lets
    /// it resolve a link endpoint / favorite without an app-side `uuid → Contact`
    /// map.
    public func contact(guessWhoID: String) -> Contact? {
        guard let lid = guessWhoIDToLocalID[guessWhoID.lowercased()] else { return nil }
        return contactsByLocalID[lid]
    }

    // MARK: - Reconcile-on-write (resolve-or-mint)
    //
    // The INTERNAL plumbing every WRITE entry point (notes/links/favorite)
    // routes through to obtain the GuessWho UUID it writes the sidecar at.
    // Reconcile is a package-INTERNAL side effect of a write: the app never
    // triggers, sees, or names it.

    /// Resolves the GuessWho UUID a sidecar WRITE for `id` must key on, MINTING
    /// one via reconcile IFF the contact has none yet.
    ///
    /// - If `id.guessWhoID` is already present, returns it directly — NO
    ///   reconcile, no re-stamp. An already-reconciled contact's identity is
    ///   stable; a write must not perturb it.
    /// - Otherwise reconcile fires on `id.localID`. With no valid GuessWho URL
    ///   on the contact, reconcile hits Case A and mints a fresh UUID
    ///   (`assignedUUID`). The defensive fall-through re-reads the now-canonical
    ///   record's URL for the pathological Case B/C/D path where reconcile
    ///   stamped a URL without populating `assignedUUID`.
    ///
    /// DEGRADES when the engine is nil (the `.unavailable` storage state): a
    /// write to an unreconciled contact has nowhere to mint, so it THROWS
    /// `SidecarUnavailableError` rather than silently no-op.
    ///
    /// CONCURRENCY — accepts a rare double-mint by design; does NOT serialize.
    /// Two truly-concurrent writes to the SAME never-reconciled `ContactID`
    /// could each mint before the other's write lands: resolve-or-mint must
    /// `await` the reconcile (which `await`s `contacts.fetch`), and the engine's
    /// per-key locks (`PerKeyLockTable`) are SYNCHRONOUS `NSLock`s that CANNOT be
    /// held across that `await`. Accepted as a practical non-event — it needs a
    /// never-reconciled contact AND two simultaneous writes from different
    /// surfaces (effectively only Catalyst multi-window). See the "CONCURRENCY
    /// (decision: ACCEPT double-mint...)" paragraph in
    /// `plans/package-vended-contact-identity.md` for the full rationale,
    /// including why single-device last-write-wins orphans a sidecar (harmless).
    ///
    /// A merge of two IDs (Case D) only runs from the mint path below. Once the cached
    /// contact has a GuessWho ID, the fast path skips it, so a contact carrying two
    /// IDs keeps using one, and nothing retries a merge that stopped. Nothing is
    /// destroyed, but the other ID's photos and notes stay out of view.
    internal func resolveOrMintGuessWhoID(for id: ContactID) async throws -> String {
        // Fast path: already reconciled — return the stable UUID, mint nothing.
        if let existing = id.guessWhoID {
            return existing
        }
        // Mint path: a write needs the engine. Nil ⇒ no writable sidecar root,
        // so a write cannot proceed (no place to mint or persist) → throw.
        guard let sync else {
            throw SidecarUnavailableError()
        }
        let outcome = try await sync.reconcileContactIdentity(localID: id.localID)
        if let assigned = outcome.assignedUUID {
            return assigned
        }
        // Reconcile finished without an `assignedUUID` — Cases B/C/D may stamp
        // the on-disk URL without populating that field (e.g. a stale in-memory
        // snapshot of a contact that already carried a valid URL). Re-fetch the
        // record so we read the freshly written UUID, via the same `SidecarKey`
        // parser `ContactID` uses.
        if let fresh = try? await contactsStore.fetch(localID: id.localID),
           let stamped = ContactID(contact: fresh).guessWhoID {
            return stamped
        }
        throw ReconcileAssignmentFailedError()
    }

    // MARK: - ContactID-keyed contact API (notes / links / favorites)
    //
    // The PUBLIC contact-sidecar surface the app speaks, keyed exclusively on
    // `ContactID`. Plain verbs, no "sidecar" in any name: the app never
    // constructs a `SidecarKey` — the repository translates a `ContactID` to
    // `SidecarKey(kind: .contact, id: guessWhoID)` internally and calls the
    // engine.
    //
    // READS never reconcile: `id.guessWhoID` is already on the value. An
    // UNRECONCILED contact (`id.guessWhoID == nil`) has no sidecar yet, so
    // reads return empty/false and MINT NOTHING. Single-envelope reads
    // (notes/fields) are synchronous; the LINK reads are `async` because they
    // walk every link sidecar on disk and must not block the main actor.
    //
    // WRITES are `async`: they resolve-or-mint the GuessWho UUID first (via
    // `resolveOrMintGuessWhoID`, which `await`s reconcile), call the engine,
    // then — if the resolve MINTED — refresh the affected contact so the app
    // needs no post-write reload. When the engine (or, for favorites, the
    // favorites store) is nil — the `.unavailable` storage state — writes THROW
    // `SidecarUnavailableError` rather than silently no-op.

    /// Live (non-deleted) notes on the contact identified by `id`, oldest first.
    /// Returns `[]` when the contact is unreconciled (no sidecar yet) or the
    /// engine is unavailable; a read NEVER reconciles. Mirrors
    /// `SyncService.notes(forContactUUID:)`.
    public func notes(for id: ContactID) -> [ContactNote] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        do {
            return try sync.notes(at: SidecarKey(kind: .contact, id: guessWhoID))
        } catch {
            recordFailure("notes read failed", error)
            return []
        }
    }

    /// ALL notes on the contact identified by `id` — INCLUDING soft-deleted
    /// tombstones (`deletedAt` set). For inspection/recovery surfaces (the
    /// Recently Deleted screen, the agent audit trail) where the tombstones
    /// are the point; ordinary UI reads want `notes(for:)`. Returns `[]` when
    /// the contact is unreconciled or the engine is unavailable; a read NEVER
    /// reconciles. Mirrors `GuessWhoSync.allNotes(at:)`.
    public func allNotes(for id: ContactID) -> [ContactNote] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        do {
            return try sync.allNotes(at: SidecarKey(kind: .contact, id: guessWhoID))
        } catch {
            recordFailure("all-notes read failed", error)
            return []
        }
    }

    /// ALL sidecar fields on the contact identified by `id` — INCLUDING
    /// soft-deleted tombstones and `.blob` infrastructure fields. For
    /// inspection/recovery surfaces only (the Recently Deleted screen needs a
    /// deleted field's preserved value and its `modifiedAt` for the restore
    /// guard); the user-visible custom-fields read is `fields(for:)`. Returns
    /// `[]` when the contact is unreconciled or the engine is unavailable.
    public func allFields(for id: ContactID) -> [SidecarField] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        do {
            return try sync.fields(at: SidecarKey(kind: .contact, id: guessWhoID))
        } catch {
            recordFailure("all-fields read failed", error)
            return []
        }
    }

    /// A single link by its own UUID, INCLUDING a soft-deleted one (callers
    /// inspect `deletedAt`). For recovery surfaces (a deleted link's preserved
    /// note is the restore payload); the per-contact list reads above filter
    /// tombstones. Returns nil when the link doesn't exist or the engine is
    /// unavailable. Mirrors `GuessWhoSync.link(id:)`.
    public func link(id linkID: UUID) -> Link? {
        guard let sync else { return nil }
        do {
            return try sync.link(id: linkID)
        } catch {
            recordFailure("link read failed", error)
            return nil
        }
    }

    /// All live link collections needed by one contact-detail open, derived
    /// from one engine endpoint lookup. The engine lookup is backed by the
    /// generation-gated link-corpus index, so the first call for a generation
    /// performs one corpus walk and subsequent contact opens are O(1).
    ///
    /// Classification mirrors `links(for:)` / `eventLinks(for:)` /
    /// `placeLinks(for:)`: tombstones are excluded, endpoint direction is
    /// irrelevant, and each link gets SINGLE-ROW OWNERSHIP by far-endpoint
    /// priority `event > place > contact` — a grouped event/place link (several
    /// people sharing one note) is an event/place link for every participant, so
    /// it appears in exactly one collection and never duplicates as a contact
    /// row. An unreconciled contact has no durable link endpoint and therefore
    /// returns empty collections without minting identity.
    public func contactDetailLinks(
        for id: ContactID
    ) async -> (contactLinks: [Link], eventLinks: [Link], placeLinks: [Link]) {
        guard let sync, let guessWhoID = id.guessWhoID else { return ([], [], []) }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        do {
            let allLinks = try await sync.links(at: endpoint)
            var contactLinks: [Link] = []
            var eventLinks: [Link] = []
            var placeLinks: [Link] = []
            for link in allLinks where link.deletedAt == nil {
                switch Self.linkClass(of: link, from: endpoint) {
                case .contact:
                    contactLinks.append(link)
                case .event:
                    eventLinks.append(link)
                case .place:
                    placeLinks.append(link)
                case .other:
                    break
                }
            }
            return (contactLinks, eventLinks, placeLinks)
        } catch {
            recordFailure("contact-detail links read failed", error)
            return ([], [], [])
        }
    }

    /// Live contact↔contact links on the contact identified by `id`. Excludes
    /// soft-deleted links and links that are owned by an event or place (those
    /// are event/place links — see `eventLinks(for:)` / `placeLinks(for:)`).
    /// A contact link may still have SEVERAL contact participants (a shared
    /// note among people); it stays a single contact-link row here. Returns
    /// `[]` when the contact is unreconciled or the engine is unavailable.
    /// Mirrors `SyncService.contactLinks(forContactUUID:)`.
    ///
    /// `async` — unlike the single-envelope reads above, the link read walks
    /// EVERY link sidecar on disk, so it rides the engine's background-hop
    /// overload rather than blocking the main actor. Same for
    /// `eventLinks(for:)` / `placeLinks(for:)` / `linkedEventUUIDs(for:)` below.
    public func links(for id: ContactID) async -> [Link] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        do {
            return try await sync.links(at: endpoint).filter { link in
                link.deletedAt == nil && Self.linkClass(of: link, from: endpoint) == .contact
            }
        } catch {
            recordFailure("links read failed", error)
            return []
        }
    }

    /// Live event links on the contact identified by `id`: links whose far
    /// endpoints include an event (single-row ownership `event > place >
    /// contact`, so a shared event note among several people is one event row on
    /// each participant's card, never also a contact row). Returns `[]` when the
    /// contact is unreconciled or the engine is unavailable. Mirrors
    /// `SyncService.eventLinks(forContactUUID:)`. (The CONTACT endpoint is keyed
    /// on `ContactID`; the EVENT endpoint stays a bare UUID until the deferred
    /// event-identity migration.)
    public func eventLinks(for id: ContactID) async -> [Link] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        do {
            return try await sync.links(at: endpoint).filter { link in
                link.deletedAt == nil && Self.linkClass(of: link, from: endpoint) == .event
            }
        } catch {
            recordFailure("event links read failed", error)
            return []
        }
    }

    /// Live place links on the contact identified by `id`: links whose far
    /// endpoints include a place but NO event (single-row ownership `event >
    /// place > contact`, so a shared place note among several people is one place
    /// row on each participant's card, never also a contact row). Returns `[]`
    /// when the contact is unreconciled or the engine is unavailable. Analogous
    /// to `eventLinks(for:)`; the PLACE endpoint is a bare sidecar UUID.
    public func placeLinks(for id: ContactID) async -> [Link] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        do {
            return try await sync.links(at: endpoint).filter { link in
                link.deletedAt == nil && Self.linkClass(of: link, from: endpoint) == .place
            }
        } catch {
            recordFailure("place links read failed", error)
            return []
        }
    }

    /// The bare EVENT-endpoint UUIDs of every live contact↔event link on the
    /// contact identified by `id`. The package resolves the far (event) endpoint
    /// internally so the app never constructs a `.contact` `SidecarKey` to walk a
    /// link — it hands its `ContactID` and gets back the event UUIDs to feed the
    /// event surface's refresh (still on `SyncService`). Returns `[]` when the
    /// contact is unreconciled or the engine is unavailable. (The EVENT endpoint
    /// stays a bare UUID until the deferred event-identity migration.)
    public func linkedEventUUIDs(for id: ContactID) async -> [String] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        do {
            return try await sync.links(at: endpoint).compactMap { link in
                guard link.deletedAt == nil else { return nil }
                return link.otherEndpoints(from: endpoint).first { $0.kind == .event }?.id
            }
        } catch {
            recordFailure("linked event UUIDs read failed", error)
            return []
        }
    }

    /// The bare EVENT-endpoint UUID of a single `link` that has an event, relative
    /// to the contact identified by `id`. The package classifies the link's
    /// endpoints internally (resolving `id` to the contact endpoint) so a row
    /// rendering one linked event never constructs a `.contact` `SidecarKey`.
    /// Returns `nil` when the contact is unreconciled (it can hold no link) or
    /// when the link has no event endpoint. The EVENT endpoint stays a bare UUID
    /// until the deferred event-identity migration.
    public func eventEndpointUUID(of link: Link, for id: ContactID) -> String? {
        guard let guessWhoID = id.guessWhoID else { return nil }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        return link.otherEndpoints(from: endpoint).first { $0.kind == .event }?.id
    }

    /// The bare PLACE-endpoint UUID of a single `link` that has a place, relative
    /// to the contact identified by `id`. The app resolves the place through the
    /// Maps repository from this UUID; the CONTACT endpoint stays inside the
    /// package. Returns `nil` when the contact is unreconciled or the link has no
    /// place endpoint. Analogous to `eventEndpointUUID(of:for:)`.
    public func linkedPlaceUUID(of link: Link, for id: ContactID) -> String? {
        guard let guessWhoID = id.guessWhoID else { return nil }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        return link.otherEndpoints(from: endpoint).first { $0.kind == .place }?.id
    }

    /// The far CONTACT endpoint of a `link`, relative to the contact identified
    /// by `id`. For a binary contact↔contact link this is the other person; for
    /// a grouped link it is the FIRST other contact participant. The app gets the
    /// resolved `Contact` without reading the far endpoint's bare GuessWho UUID.
    /// Prefer `linkedContacts(of:for:)` when a grouped link may have several
    /// participants. Returns `nil` when `id` is not a participant of `link`.
    public func linkedContact(of link: Link, for id: ContactID) -> Contact? {
        guard let guessWhoID = id.guessWhoID else { return nil }
        let endpoint = SidecarKey(kind: .contact, id: guessWhoID)
        guard link.endpoints.contains(endpoint) else { return nil }
        return Self.projectedContactEndpoints(of: link, from: endpoint)
            .first
            .flatMap { contact(guessWhoID: $0.id) }
    }

    /// The CONTACT endpoint of a `link`, relative to the event sidecar UUID. The
    /// event UUID remains the deferred EventID migration's boundary; the contact
    /// endpoint UUID stays inside the package. For a grouped event link this is
    /// the FIRST contact participant — prefer `linkedContacts(of:forEventUUID:)`.
    public func linkedContact(of link: Link, forEventUUID eventUUID: String) -> Contact? {
        let endpoint = SidecarKey(kind: .event, id: eventUUID)
        return linkedContact(of: link, at: endpoint)
    }

    /// The far CONTACT endpoint of `link`, relative to any non-contact
    /// sidecar endpoint (currently an event or place). This keeps the bare
    /// GuessWho contact UUID inside the package while allowing generic entity
    /// detail pages to resolve their linked contact. For a grouped link this is
    /// the FIRST contact participant — prefer `linkedContacts(of:at:)`.
    public func linkedContact(of link: Link, at endpoint: SidecarKey) -> Contact? {
        guard link.endpoints.contains(endpoint) else { return nil }
        return Self.projectedContactEndpoints(of: link, from: endpoint)
            .first
            .flatMap { contact(guessWhoID: $0.id) }
    }

    /// Every OTHER contact participant of `link`, relative to the contact
    /// identified by `id` — the co-participants of a shared note. Anchor-
    /// agnostic: returns the other contacts whether the link is a plain
    /// person↔person(s) link or is event/place-anchored (the event/place
    /// endpoint is simply not a contact and so is excluded). Each slot is
    /// resolved to a `Contact?`, PRESERVING an unresolved participant as `nil`
    /// so the caller can render a placeholder without the list collapsing.
    /// Returns `[]` when `id` is unreconciled or not a participant of `link`.
    public func linkedContacts(of link: Link, for id: ContactID) -> [Contact?] {
        guard let guessWhoID = id.guessWhoID else { return [] }
        return linkedContacts(of: link, at: SidecarKey(kind: .contact, id: guessWhoID))
    }

    /// Every CONTACT participant of `link`, relative to the event sidecar UUID —
    /// all the people sharing this event note. Preserves unresolved participants
    /// as `nil`. Returns `[]` when the event is not an endpoint of `link`.
    public func linkedContacts(of link: Link, forEventUUID eventUUID: String) -> [Contact?] {
        linkedContacts(of: link, at: SidecarKey(kind: .event, id: eventUUID))
    }

    /// Every OTHER contact participant of `link`, relative to any endpoint
    /// (contact, event, or place). Contact-only, current entity excluded,
    /// unresolved participants preserved as `nil`, in `link.endpoints` order.
    /// Returns `[]` when `endpoint` is not a participant of `link`.
    public func linkedContacts(of link: Link, at endpoint: SidecarKey) -> [Contact?] {
        guard link.endpoints.contains(endpoint) else { return [] }
        return Self.projectedContactEndpoints(of: link, from: endpoint)
            .map { contact(guessWhoID: $0.id) }
    }

    /// Whether the contact identified by `id` is favorited. Returns `false` when
    /// the contact is unreconciled (no GuessWho UUID to key the favorite on) or
    /// the favorites store is unavailable. Mirrors
    /// `SyncService.isFavorite(kind: .contact, id:)`.
    public func isFavorite(_ id: ContactID) -> Bool {
        guard let favorites, let guessWhoID = id.guessWhoID else { return false }
        do {
            return try favorites.isFavorite(kind: .contact, id: guessWhoID)
        } catch {
            recordFailure("favorites lookup failed", error)
            return false
        }
    }

    /// Whether `group` is in the shared favorites list. Favorites are keyed by
    /// the durable group UUID; the local Contacts id is used only to chase this
    /// repository's resolved reverse pointer (or the current device's sidecar
    /// slot when the cache is cold).
    public func isGroupFavorite(_ group: ContactGroup) -> Bool {
        guard let favorites, let identityID = groupIdentityID(for: group) else { return false }
        do {
            return try favorites.isFavorite(kind: .group, id: identityID)
        } catch {
            recordFailure("group favorites lookup failed", error)
            return false
        }
    }

    /// Idempotently sets a group's favorite state and returns the resulting
    /// state. Favoriting reuses an existing resolved identity when possible,
    /// otherwise lazily mints one with a fresh membership fingerprint. The
    /// persisted favorite always references `GroupIdentity.id`, never
    /// `ContactGroup.localID`.
    @discardableResult
    public func setGroupFavorite(_ favorite: Bool, for group: ContactGroup) async throws -> Bool {
        // Serialize through the group-mutation chain. Without it, two concurrent
        // first-favorites of the same group (double-tap, or MCP + UI) can each
        // pass the "no identity yet" check before either mints — `groupFingerprint`
        // suspends first, so both proceed — and each mints a duplicate
        // `GroupIdentity` + a duplicate `.group` favorite, of which an unfavorite
        // then clears only one. Serializing makes the second call run only after
        // the first has minted and cached, so it reuses that identity. (Contacts
        // tolerate a rare double-mint because Case-D reconciliation converges
        // them; groups have no such convergence, so a duplicate never collapses.)
        try await performSerializedGroupMutation {
            guard let favorites = self.favorites, let sync = self.sync else {
                throw SidecarUnavailableError()
            }

            let identity: GroupIdentity
            if let existing = try await self.existingGroupIdentity(for: group) {
                identity = existing
            } else if favorite {
                let fingerprint = try await self.groupFingerprint(for: group)
                identity = try sync.mintGroupIdentity(
                    name: group.name,
                    account: nil,
                    memberCount: fingerprint.memberCount,
                    memberHash: fingerprint.memberHash,
                    hashedMemberCount: fingerprint.hashedMemberCount,
                    localID: group.localID
                )
                self.cache(group: group, forIdentityID: identity.id)
                self.rebuildGroupFolderTree()
            } else {
                // No durable identity exists, so this live group cannot own a
                // UUID-keyed favorite. Deliberately do not touch a legacy raw-id
                // row: those remain unavailable and are cleared from that row
                // itself (the app removes them directly; the MCP surface falls
                // back to `clearStoredFavorite`).
                return false
            }

            let current = try favorites.isFavorite(kind: .group, id: identity.id)
            guard current != favorite else { return current }
            let resulting = try favorites.toggle(kind: .group, id: identity.id, now: Date())
            guard resulting == favorite else { throw SidecarUnavailableError() }
            return resulting
        }
    }

    /// Whether `department` of `organization` is favorited. Read-only: an
    /// organization with no GuessWho UUID (never written to) can own no
    /// department favorite, so this is `false` without minting anything. Mirrors
    /// `isFavorite(_:)`/`isGroupFavorite(_:)`.
    public func isDepartmentFavorite(_ department: String, in organization: Contact) -> Bool {
        guard let favorites, let guessWhoID = organization.contactID.guessWhoID else { return false }
        let trimmed = department.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let key = DepartmentFavoriteKey(organizationGuessWhoID: guessWhoID, department: trimmed)
        do {
            return try favorites.isFavorite(kind: .department, id: key.favoriteID)
        } catch {
            recordFailure("department favorites lookup failed", error)
            return false
        }
    }

    /// Idempotently sets whether `department` of `organization` is favorited and
    /// returns the resulting state. Resolves-or-mints the organization's GuessWho
    /// UUID first (like `toggleFavorite(_:)`), so favoriting a department is the
    /// FIRST write that gives an untouched organization its durable identity;
    /// then keys the favorite on `<uuid>/<department>` and calls the store's
    /// idempotent `set`. A blank department is a no-op: it returns `false` and
    /// mints/writes NOTHING (a department is identified by its name, so an empty
    /// one can never be a favorite). The favorite is always a normal department
    /// favorite on a real org UUID — there is nothing to reconcile beyond the
    /// org identity itself.
    @discardableResult
    public func setDepartmentFavorite(
        _ favorite: Bool, department: String, in organization: Contact
    ) async throws -> Bool {
        let trimmed = department.trimmingCharacters(in: .whitespacesAndNewlines)
        // A blank department has no favorite to set: no dependency needed, no
        // write, no throw. This is checked FIRST, before the availability guard.
        guard !trimmed.isEmpty else { return false }
        // A valid write needs BOTH the favorites store AND the engine: the engine
        // mints the org identity on the first favorite. `resolveOrMintGuessWhoID`
        // only reaches the engine when it has to mint — its already-reconciled
        // fast path returns without touching `sync` — so guard the engine
        // explicitly here, or a favorite of a reconciled org with no engine would
        // silently proceed.
        guard let favorites, sync != nil else { throw SidecarUnavailableError() }
        let id = organization.contactID
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let key = DepartmentFavoriteKey(organizationGuessWhoID: guessWhoID, department: trimmed)
        _ = try favorites.set(kind: .department, id: key.favoriteID, favorite: favorite, now: Date())
        await refreshCacheIfMinted(minted, localID: id.localID)
        return favorite
    }

    /// Look up a cached `ContactGroup` by its transient Contacts `localID`,
    /// matched case-insensitively because framework identifiers can be mixed
    /// case. This is a Contacts-boundary lookup only; favorites never persist
    /// this value.
    public func group(localID: String) -> ContactGroup? {
        let needle = localID.lowercased()
        return groups.first { $0.localID.lowercased() == needle }
    }

    /// Resolve a persisted group-favorite UUID to this device's live group.
    /// `loadGroups()` performs the full adoption algorithm; this synchronous
    /// accessor uses that cache, with only the rename-proof current-device slot
    /// as a cold-cache fallback. A legacy raw-id favorite has no identity
    /// sidecar and therefore returns nil (the existing unavailable row).
    public func group(forFavoriteID identityID: String) -> ContactGroup? {
        let canonical = identityID.lowercased()
        if let resolved = resolvedGroupsByIdentityID[canonical] {
            return resolved
        }
        guard let sync,
              let identity = try? sync.groupIdentity(id: canonical),
              let localID = identity.deviceLocalIDs[sync.deviceID],
              let live = group(localID: localID)
        else { return nil }
        cache(group: live, forIdentityID: identity.id)
        return live
    }

    /// Resolve a group favorite strictly from the cache populated by
    /// `loadGroups()`. Unlike `group(forFavoriteID:)`, this never performs a
    /// synchronous sidecar read and is therefore suitable for a main-actor
    /// projection after the caller has awaited a complete group load.
    public func cachedGroup(forFavoriteID identityID: String) -> ContactGroup? {
        resolvedGroupsByIdentityID[identityID.lowercased()]
    }

    /// The durable `GroupIdentity` UUIDs this device knows about (favorited or
    /// orphaned). The MCP layer uses these to map a favorites-list group wire id
    /// — a one-way digest of the durable UUID, which is NOT the digest of the
    /// live group's `localID` — back to a live group via `group(forFavoriteID:)`.
    /// Best-effort: a sidecar read failure yields an empty list rather than
    /// throwing into the caller.
    public func groupFavoriteIdentityIDs() -> [String] {
        guard let sync else { return [] }
        return ((try? sync.allGroupIdentities()) ?? []).map(\.id)
    }

    private struct LiveGroupFingerprint {
        let memberCount: Int
        let memberHash: String
        let hashedMemberCount: Int
    }

    /// Compute a live group's advisory fingerprint without reconciling or
    /// minting any contact. Every Contacts member contributes to memberCount;
    /// only members already carrying a GuessWho ID in this repository's cache
    /// contribute to the SHA-256 fold.
    private func groupFingerprint(for group: ContactGroup) async throws -> LiveGroupFingerprint {
        let memberLocalIDs = try await contactsStore.fetchMemberLocalIDs(ofGroup: group.localID)
        let guessWhoIDs = memberLocalIDs.compactMap {
            contactsByLocalID[$0]?.contactID.guessWhoID
        }
        let fingerprint = GroupIdentity.fingerprint(forGuessWhoIDs: guessWhoIDs)
        return LiveGroupFingerprint(
            memberCount: memberLocalIDs.count,
            memberHash: fingerprint.memberHash,
            hashedMemberCount: fingerprint.hashedMemberCount
        )
    }

    private func cache(group: ContactGroup, forIdentityID rawIdentityID: String) {
        let identityID = rawIdentityID.lowercased()
        // An identity can move to a newly minted local group handle after a
        // dead-slot adoption. Remove its old reverse pointer before pinning the
        // new one; unrelated identities remain untouched.
        groupIdentityIDByLocalID = groupIdentityIDByLocalID.filter { $0.value != identityID }
        resolvedGroupsByIdentityID[identityID] = group
        // A group normally has ONE identity. Two devices that each first-touch
        // the same never-identified group before they sync can leave two, and
        // both then resolve to this group. Every device must pick the same one
        // after sync, so the reverse pointer keeps the SMALLEST identity UUID no
        // matter which order the identities resolved in — the same choice
        // `existingGroupIdentity`'s ascending scan makes. Nothing is deleted or
        // merged; the other identity still resolves forward to this group.
        let localKey = group.localID.lowercased()
        if let current = groupIdentityIDByLocalID[localKey], current < identityID {
            return
        }
        groupIdentityIDByLocalID[localKey] = identityID
    }

    private func clearCachedResolution(forIdentityID rawIdentityID: String) {
        let identityID = rawIdentityID.lowercased()
        resolvedGroupsByIdentityID.removeValue(forKey: identityID)
        groupIdentityIDByLocalID = groupIdentityIDByLocalID.filter { $0.value != identityID }
    }

    /// Synchronous reverse lookup for row-star rendering: durable group UUID for
    /// a live group, or nil. This is a HOT path — `isGroupFavorite` calls it for
    /// every visible group row (list cells, swipe actions, the detail header) —
    /// so it is a pure in-memory read of the reverse pointer only. It must never
    /// touch disk: an earlier version fell back to enumerating every group
    /// sidecar off the main actor on each cache miss, which stalls the UI on a
    /// large group list.
    ///
    /// The reverse pointer is warmed by `loadGroups()` adoption
    /// (`refreshAllGroupIdentities`) before the list renders, so a resolved
    /// group hits here. A hit says only that the group HAS a durable identity,
    /// never that it is favorited — callers ask the favorites store about the
    /// returned UUID. A miss means "no adopted identity on this device" — the
    /// correct answer for a never-identified row (the common case) and a brief
    /// pre-adoption unfilled star otherwise, which the post-`loadGroups()`
    /// reload corrects. The async write path (`existingGroupIdentity`) keeps
    /// the disk fallback for correctness.
    private func groupIdentityID(for group: ContactGroup) -> String? {
        groupIdentityIDByLocalID[group.localID.lowercased()]
    }

    /// Find an already-minted identity for `group`, resolving/adopting records
    /// as needed. Used before mint so an unfavorite/re-favorite cycle reuses the
    /// original UUID and a newly-synced remote record is adopted instead of
    /// duplicated.
    private func existingGroupIdentity(for group: ContactGroup) async throws -> GroupIdentity? {
        guard let sync else { return nil }
        if let identityID = groupIdentityID(for: group),
           let identity = try sync.groupIdentity(id: identityID) {
            return identity
        }

        let identities = try sync.allGroupIdentities().sorted { $0.id < $1.id }
        for identity in identities {
            if let resolved = try await resolveGroupIdentity(id: identity.id),
               resolved.localID.lowercased() == group.localID.lowercased() {
                return try sync.groupIdentity(id: identity.id)
            }
        }
        return nil
    }

    /// Resolve a durable group UUID through the locked adoption algorithm:
    /// current-device slot -> prune dead slot -> normalized name match ->
    /// count/hash disambiguation -> deterministic tie break -> pin + refresh.
    /// Missing identity records and zero name matches return nil so callers
    /// render the existing unavailable row.
    func resolveGroupIdentity(id rawIdentityID: String) async throws -> ContactGroup? {
        guard let sync,
              var identity = try sync.groupIdentity(id: rawIdentityID)
        else { return nil }

        clearCachedResolution(forIdentityID: identity.id)

        if let mine = identity.deviceLocalIDs[sync.deviceID] {
            if let live = group(localID: mine) {
                cache(group: live, forIdentityID: identity.id)
                return live
            }

            // Only this device's dangling slot is pruned. The engine's write
            // helper unions peer slots from disk and ignores peer mutations in
            // the incoming value.
            identity.deviceLocalIDs.removeValue(forKey: sync.deviceID)
            persistGroupIdentityBestEffort(identity, operation: "prune dead slot")
        }

        let wantedName = GroupIdentity.normalizedName(identity.name)
        // ContactGroup currently exposes no account/container field, so the
        // optional account hint cannot narrow candidates on this adapter. It
        // remains stored for future adapters and is never treated as a hard key.
        let candidates = groups.filter {
            GroupIdentity.normalizedName($0.name) == wantedName
        }
        guard !candidates.isEmpty else { return nil }

        let chosen: ContactGroup
        var chosenFingerprint: LiveGroupFingerprint?
        if candidates.count == 1 {
            chosen = candidates[0]
            chosenFingerprint = try? await groupFingerprint(for: chosen)
        } else {
            var scored: [(group: ContactGroup, score: Int, fingerprint: LiveGroupFingerprint?)] = []
            scored.reserveCapacity(candidates.count)
            for candidate in candidates {
                let fingerprint = try? await groupFingerprint(for: candidate)
                let score: Int
                if fingerprint?.memberHash == identity.memberHash {
                    score = 2
                } else if fingerprint?.memberCount == identity.memberCount {
                    score = 1
                } else {
                    score = 0
                }
                scored.append((candidate, score, fingerprint))
            }
            scored.sort {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.group.localID < $1.group.localID
            }
            let winner = scored[0]
            chosen = winner.group
            chosenFingerprint = winner.fingerprint
            if scored.count > 1, scored[1].score == winner.score {
                Self.groupIdentityLog.warning(
                    "group identity candidate tie; chose lowest local identifier",
                    metadata: [
                        "identityID": "\(identity.id)",
                        "candidateCount": "\(scored.count)",
                        "chosenLocalID": "\(chosen.localID)",
                    ])
            }
        }

        identity.deviceLocalIDs[sync.deviceID] = chosen.localID
        identity.name = GroupIdentity.normalizedName(chosen.name)
        if let chosenFingerprint {
            identity.memberCount = chosenFingerprint.memberCount
            identity.memberHash = chosenFingerprint.memberHash
            identity.hashedMemberCount = chosenFingerprint.hashedMemberCount
        }
        persistGroupIdentityBestEffort(identity, operation: "pin adopted group")
        cache(group: chosen, forIdentityID: identity.id)
        return chosen
    }

    /// Re-resolve stored identities against the current group cache, then
    /// (unless `refreshFingerprints` is false) refresh each live scalar
    /// fingerprint. Best-effort by design: Contacts or iCloud failures never
    /// prevent the group list itself from loading.
    ///
    /// EVERY stored identity resolves, whatever refers to it. Group identity is
    /// its own layer: a favorite is one consumer and other durable references
    /// to a group are equally valid, so resolution must not ask which consumer
    /// minted the record. A peer device's identity therefore resolves (and pins
    /// this device's slot) here even when this device holds no favorite for it.
    ///
    /// `groupKeys` scopes the pass to those `.group` keys (nil = every stored
    /// identity). `refreshFingerprints: false` is the watcher-delivery form: it
    /// only resolves, which for an already-pinned live identity is a sidecar
    /// read with no Contacts fetch and no write — see `GroupIdentityPass`.
    private func refreshAllGroupIdentities(
        resetCache: Bool = false,
        groupKeys: [SidecarKey]? = nil,
        refreshFingerprints: Bool = true
    ) async {
        let isCompletePass = groupKeys == nil
        guard let sync else {
            if resetCache {
                resolvedGroupsByIdentityID = [:]
                groupIdentityIDByLocalID = [:]
            }
            if isCompletePass { hasAuthoritativeGroupIdentities = true }
            return
        }
        if resetCache {
            resolvedGroupsByIdentityID = [:]
            groupIdentityIDByLocalID = [:]
            hasAuthoritativeGroupIdentities = false
        }
        // Resolution compares each identity with the `groups` cache, and treats
        // a pinned local id that is absent from it as a DEAD slot to prune. That
        // verdict is only sound once a complete group fetch has been published:
        // before it, `groups` is empty, every pin looks dead, and a pass would
        // prune (and write) good pins that `loadGroups()` then has to re-adopt.
        // The contact reload and watcher deliveries can both get here first at
        // launch; `loadGroups()` performs the pass once the cache is real.
        guard hasAuthoritativeGroups else {
            if isCompletePass { hasAuthoritativeGroupIdentities = false }
            return
        }
        do {
            let identities: [GroupIdentity]
            if let groupKeys {
                identities = try sync.groupIdentities(at: groupKeys)
            } else {
                identities = try sync.allGroupIdentities()
            }
            for identity in identities.sorted(by: { $0.id < $1.id }) {
                guard let live = try await resolveGroupIdentity(id: identity.id) else {
                    continue
                }
                if refreshFingerprints {
                    await refreshGroupIdentity(identityID: identity.id, group: live)
                }
            }
            if isCompletePass { hasAuthoritativeGroupIdentities = true }
        } catch {
            hasAuthoritativeGroupIdentities = false
            Self.groupIdentityLog.warning(
                "group identity startup refresh failed",
                metadata: error.logMetadata())
        }
        // A group's placement is read through its identity, so a pass that may
        // have resolved one can move a group into (or out of) a folder. No I/O,
        // and a no-op when nothing moved.
        rebuildGroupFolderTree()
    }

    /// Refresh a group only when it already has an identity record. This is the
    /// membership-change / rename path; it never mints a group identity or a
    /// contact GuessWho ID.
    private func refreshGroupIdentity(for group: ContactGroup) async {
        guard let identityID = groupIdentityID(for: group) else { return }
        await refreshGroupIdentity(identityID: identityID, group: group)
    }

    private func refreshGroupIdentity(identityID: String, group: ContactGroup) async {
        guard let sync else { return }
        do {
            guard var identity = try sync.groupIdentity(id: identityID) else { return }
            let fingerprint = try await groupFingerprint(for: group)
            identity.deviceLocalIDs[sync.deviceID] = group.localID
            identity.name = GroupIdentity.normalizedName(group.name)
            identity.memberCount = fingerprint.memberCount
            identity.memberHash = fingerprint.memberHash
            identity.hashedMemberCount = fingerprint.hashedMemberCount
            try sync.writeGroupIdentity(identity)
            cache(group: group, forIdentityID: identity.id)
        } catch {
            Self.groupIdentityLog.warning(
                "group identity fingerprint refresh failed",
                metadata: error.logMetadata(["identityID": "\(identityID)"]))
        }
    }

    private func persistGroupIdentityBestEffort(_ identity: GroupIdentity, operation: String) {
        guard let sync else { return }
        do {
            try sync.writeGroupIdentity(identity)
        } catch {
            Self.groupIdentityLog.warning(
                "group identity write failed",
                metadata: error.logMetadata([
                    "operation": "\(operation)",
                    "identityID": "\(identity.id)",
                ]))
        }
    }

    // MARK: - Group folders
    //
    // Folders organize groups (`plans/group-folders.md`). Storage holds only each
    // child's parent assignment; `GroupFolderTree` derives everything a list
    // shows. This section owns the snapshot and the commands. Every command
    // runs on the group-mutation chain, so it settles entirely before or after
    // a group create/rename/delete or another folder command, and validates
    // against a hierarchy it has just re-read.

    /// Re-read the stored hierarchy and rebuild `groupFolderTree`.
    ///
    /// A record that cannot be READ right now (not downloaded, timed out) keeps
    /// its last good value: unknown is not gone, and a folder must not drop out
    /// of the tree because iCloud is slow. When the corpus cannot be enumerated
    /// at all, the previous records stand and only the groups are refreshed.
    /// Read-only over sidecars, so it is safe on the watcher path.
    @discardableResult
    private func reloadGroupHierarchy() async -> Bool {
        guard let sync else {
            rebuildGroupFolderTree()
            return false
        }
        hierarchyLoadGeneration &+= 1
        let generation = hierarchyLoadGeneration
        do {
            var records: GroupHierarchyRecords = try await sync.groupHierarchyRecords()
            guard generation == hierarchyLoadGeneration else { return false }
            for key in records.unreadableKeys {
                switch key.kind {
                case .groupFolder:
                    if let last = hierarchyRecords.folders.first(where: { $0.id == key.id }) {
                        records.folders.append(last)
                    }
                case .group:
                    if let last = hierarchyRecords.groupPlacements[key.id] {
                        records.groupPlacements[key.id] = last
                    }
                case .contact, .event, .link, .guide, .place:
                    break
                }
            }
            hierarchyRecords = records
        } catch {
            guard generation == hierarchyLoadGeneration else { return false }
            hierarchyRecords.enumerationFailed = true
            Self.groupHierarchyLog.warning(
                "group hierarchy read failed; keeping the last good records",
                metadata: error.logMetadata())
            rebuildGroupFolderTree()
            return false
        }
        rebuildGroupFolderTree()
        return true
    }

    /// Watchers may keep provisional records for display, but a mutation must
    /// never validate against them after a failed or superseded corpus read.
    private func requireFreshGroupHierarchy() async throws {
        guard await reloadGroupHierarchy() else {
            throw GroupHierarchyError.hierarchyUnavailable
        }
    }

    /// Rebuild the tree from the records already in hand. No I/O: this is what
    /// a group create/rename/delete or a newly resolved identity calls, because
    /// those change the tree's GROUP inputs but not the stored hierarchy.
    private func rebuildGroupFolderTree() {
        let tree = GroupFolderTree(records: hierarchyRecords, groups: groupTreeInputs())
        guard tree != groupFolderTree else { return }
        groupFolderTree = tree
        groupHierarchyRevision &+= 1
    }

    private func groupTreeInputs() -> [GroupFolderTree.GroupInput] {
        groups.map {
            GroupFolderTree.GroupInput(
                localID: $0.localID,
                name: $0.name,
                identityID: groupIdentityIDByLocalID[$0.localID.lowercased()])
        }
    }

    /// Create a folder inside `parentFolderID` (nil = top level) and return its
    /// id. Folder names need not be unique.
    ///
    /// `id` makes the create idempotent for a caller that may retry (automation
    /// derives it from its idempotency token): a second call with the same id
    /// writes nothing and returns the folder that is already there.
    @discardableResult
    public func createGroupFolder(
        name: String, inFolder parentFolderID: String?, id: UUID = UUID()
    ) async throws -> String {
        try await performSerializedGroupMutation {
            guard let sync = self.sync else { throw SidecarUnavailableError() }
            try await self.requireFreshGroupHierarchy()
            let parent = try self.validatedDestination(parentFolderID)
            let folder = try sync.createGroupFolder(name: name, parentFolderID: parent, id: id)
            await self.reloadGroupHierarchy()
            self.postDidReload(contactDataChanged: false)
            return folder.id
        }
    }

    /// Rename a folder. Never moves it.
    public func renameGroupFolder(id: String, to name: String) async throws {
        try await performSerializedGroupMutation {
            guard let sync = self.sync else { throw SidecarUnavailableError() }
            try await self.requireFreshGroupHierarchy()
            let folderID = try self.validatedLiveFolder(id)
            guard try sync.renameGroupFolder(id: folderID, to: name) else { return }
            await self.reloadGroupHierarchy()
            self.postDidReload(contactDataChanged: false)
        }
    }

    /// Move a folder — and with it everything inside — into `parentFolderID`
    /// (nil = top level). A folder cannot move into itself or anything beneath
    /// it. Moving to top level is also how a user clears an assignment the tree
    /// could not honor (a suppressed cycle edge, a parent that never arrived).
    public func moveGroupFolder(id: String, toFolder parentFolderID: String?) async throws {
        try await performSerializedGroupMutation {
            guard let sync = self.sync else { throw SidecarUnavailableError() }
            try await self.requireFreshGroupHierarchy()
            let folderID = try self.validatedLiveFolder(id)
            let parent = try self.validatedDestination(parentFolderID)
            if let parent {
                guard !self.groupFolderTree.isFolder(parent, inSubtreeOf: folderID) else {
                    throw GroupHierarchyError.wouldCreateCycle
                }
                try self.requireMoveTakesEffect(folderID: folderID, into: parent)
            }
            guard try sync.setGroupFolderParent(id: folderID, parentFolderID: parent) else { return }
            await self.reloadGroupHierarchy()
            self.postDidReload(contactDataChanged: false)
        }
    }

    /// Delete a folder. Only the container goes: its folders and groups move up
    /// one level — to where the folder itself is SHOWN, captured now — and no
    /// group or contact is touched.
    public func deleteGroupFolder(id: String) async throws {
        try await performSerializedGroupMutation {
            guard let sync = self.sync else { throw SidecarUnavailableError() }
            try await self.requireFreshGroupHierarchy()
            let folderID = try self.validatedLiveFolder(id)
            let promotedTo = self.groupFolderTree.folders[folderID]?.parentFolderID
            guard try sync.markGroupFolderDeleted(id: folderID, promotedToFolderID: promotedTo) else {
                return
            }
            await self.reloadGroupHierarchy()
            self.postDidReload(contactDataChanged: false)
        }
    }

    /// Move `group` into `parentFolderID` (nil = top level).
    ///
    /// The placement lives on the group's durable identity — the SAME identity a
    /// favorite uses. It is looked up exactly as favoriting looks it up and
    /// minted only when the group has none, so a group never gets a second
    /// identity and a favorited group stays favorited. Only the placement cell
    /// is written. A group with no identity is already at top level, so moving
    /// it there mints nothing.
    public func moveGroup(_ group: ContactGroup, toFolder parentFolderID: String?) async throws {
        try await performSerializedGroupMutation {
            guard let sync = self.sync else { throw SidecarUnavailableError() }
            try await self.requireFreshGroupHierarchy()
            let parent = try self.validatedDestination(parentFolderID)

            let identity: GroupIdentity
            if let existing = try await self.existingGroupIdentity(for: group) {
                identity = existing
            } else if parent != nil {
                let fingerprint = try await self.groupFingerprint(for: group)
                identity = try sync.mintGroupIdentity(
                    name: group.name,
                    account: nil,
                    memberCount: fingerprint.memberCount,
                    memberHash: fingerprint.memberHash,
                    hashedMemberCount: fingerprint.hashedMemberCount,
                    localID: group.localID)
                self.cache(group: group, forIdentityID: identity.id)
            } else {
                return
            }

            // Identity adoption/fingerprinting awaits Contacts. A peer may
            // delete or invalidate the destination while that read is in flight.
            // Re-read, then validate and write without another suspension.
            try await self.requireFreshGroupHierarchy()
            _ = try self.validatedDestination(parent)
            let key = SidecarKey(kind: .group, id: identity.id)
            guard !self.hierarchyRecords.unavailableKeys.contains(key),
                  !self.hierarchyRecords.unreadableKeys.contains(key) else {
                throw GroupHierarchyError.recordUnavailable(key)
            }
            _ = try sync.setGroupPlacement(
                identityID: identity.id,
                parentFolderID: parent,
                observed: self.observedPlacementStamps(for: group))
            await self.reloadGroupHierarchy()
            self.postDidReload(contactDataChanged: false)
        }
    }

    /// Create a Contacts group and place it in `parentFolderID`.
    ///
    /// The group is created FIRST. If placing it then fails, the group exists
    /// and is reachable at top level, and the error carries it so the caller can
    /// retry `moveGroup(_:toFolder:)` with that same group — never create again,
    /// which would leave a duplicate group behind.
    @discardableResult
    public func createGroup(name: String, inFolder parentFolderID: String?) async throws -> ContactGroup {
        let group = try await createGroup(name: name)
        guard let parentFolderID else { return group }
        do {
            try await moveGroup(group, toFolder: parentFolderID)
        } catch {
            throw GroupPlacementFailedError(group: group, underlying: error)
        }
        return group
    }

    /// Finish clearing the folder placements of a group whose Contacts record
    /// is already gone. Never deletes anything in Contacts.
    public func retryGroupPlacementCleanup(_ pending: PendingGroupPlacementCleanup) async throws {
        try await performSerializedGroupMutation {
            try await self.clearPlacements(pending)
        }
    }

    /// The durable identities that resolve to `group`, captured BEFORE the group
    /// is deleted: afterwards nothing resolves to it and they could not be found.
    private func placementCleanup(for group: ContactGroup) -> PendingGroupPlacementCleanup {
        let localID = group.localID.lowercased()
        let identityIDs = resolvedGroupsByIdentityID
            .filter { $0.value.localID.lowercased() == localID }
            .map(\.key)
            .sorted()
        let stamps = identityIDs.compactMap { hierarchyRecords.groupPlacements[$0]?.modifiedAt }
        return PendingGroupPlacementCleanup(identityIDs: identityIDs, observedStamps: stamps)
    }

    /// Clear each captured identity's placement with a stamp later than every
    /// placement seen for the group, so an older assignment that syncs in
    /// afterwards cannot put a same-named successor back in the folder. An
    /// identity that was never placed is left alone (clearing "no placement"
    /// writes nothing).
    private func clearPlacements(_ pending: PendingGroupPlacementCleanup) async throws {
        guard let sync, !pending.identityIDs.isEmpty else { return }
        var wrote = false
        for identityID in pending.identityIDs {
            if try sync.setGroupPlacement(
                identityID: identityID, parentFolderID: nil, observed: pending.observedStamps) {
                wrote = true
            }
        }
        guard wrote else { return }
        await reloadGroupHierarchy()
        postDidReload(contactDataChanged: false)
    }

    /// Stamps of every placement stored for `group`, across the identities that
    /// resolve to it (more than one only after a cross-device first-touch race).
    private func observedPlacementStamps(for group: ContactGroup) -> [Date] {
        placementCleanup(for: group).observedStamps
    }

    /// `rawFolderID` as a live, trustworthy folder of the current tree.
    private func validatedLiveFolder(_ rawFolderID: String) throws -> String {
        guard let folderID = GroupHierarchyCells.canonicalFolderID(rawFolderID) else {
            throw GroupHierarchyError.invalidFolderID(rawFolderID)
        }
        let key = SidecarKey(kind: .groupFolder, id: folderID)
        guard !hierarchyRecords.unavailableKeys.contains(key),
              !hierarchyRecords.unreadableKeys.contains(key) else {
            throw GroupHierarchyError.recordUnavailable(key)
        }
        guard groupFolderTree.folders[folderID] != nil else {
            if hierarchyRecords.folders.contains(where: { $0.id == folderID && $0.isDeleted }) {
                throw GroupHierarchyError.folderDeleted(folderID)
            }
            throw GroupHierarchyError.folderNotFound(folderID)
        }
        return folderID
    }

    /// A move or create destination: nil for top level, otherwise a live folder.
    private func validatedDestination(_ rawFolderID: String?) throws -> String? {
        try rawFolderID.map(validatedLiveFolder)
    }

    /// Refuse a folder move the tree would not honor. The subtree check above
    /// catches every cycle the CURRENT tree can show. This catches the rest — a
    /// cycle that closes through an edge the tree is already suppressing — by
    /// building the tree the move would produce, with the stamp the move would
    /// carry: the folder must land in `parent`, and no other folder may be
    /// knocked out of place to make room for it.
    private func requireMoveTakesEffect(folderID: String, into parent: String) throws {
        guard let index = hierarchyRecords.folders.firstIndex(where: { $0.id == folderID }) else {
            throw GroupHierarchyError.folderNotFound(folderID)
        }
        let current = hierarchyRecords.folders[index]
        let stamp = try GroupHierarchyCells.stamp(
            laterThan: current.placement.map { [$0.modifiedAt] } ?? [], now: Date())
        var proposed = hierarchyRecords
        proposed.folders[index] = GroupFolderRecord(
            id: current.id,
            name: current.name,
            placement: FolderPlacement(
                parentFolderID: parent, modifiedAt: stamp, modifiedBy: sync?.deviceID ?? ""),
            deletion: current.deletion)
        let result = GroupFolderTree(records: proposed, groups: [])
        let suppressed: (GroupFolderTree) -> Set<String> = { tree in
            Set(tree.folders.values.filter { $0.status == .cycleSuppressed }.map(\.id))
        }
        guard result.folders[folderID]?.parentFolderID == parent,
              suppressed(result).isSubset(of: suppressed(groupFolderTree)) else {
            throw GroupHierarchyError.wouldCreateCycle
        }
    }

    // MARK: - Group and folder members

    /// Missing or untrustworthy data is not evidence that a folder was deleted.
    /// Only a readable deletion marker lets an open member list leave its scope.
    public func memberScopeAvailability(for scope: GroupMemberScope) -> GroupMemberScopeAvailability {
        guard case .folder(let rawID) = scope else { return .available }
        guard !hierarchyRecords.enumerationFailed else { return .unavailable }
        let id = rawID.lowercased()
        let key = SidecarKey(kind: .groupFolder, id: id)
        guard !hierarchyRecords.unavailableKeys.contains(key),
              !hierarchyRecords.unreadableKeys.contains(key) else { return .unavailable }
        if hierarchyRecords.folders.contains(where: { $0.id == id && $0.isDeleted }) {
            return .deleted
        }
        return groupFolderTree.folders[id] == nil ? .unavailable : .available
    }

    /// The repository state a member read is valid against, as of now.
    public var memberRevisions: GroupMemberSnapshot.Revisions {
        GroupMemberSnapshot.Revisions(
            hierarchy: groupHierarchyRevision,
            membership: groupMembershipRevision,
            contactData: contactDataRevision)
    }

    /// Whether nothing `snapshot` depends on moved while it was being read. A
    /// caller checks this after the await and before publishing; a snapshot that
    /// spans a change is discarded and read again, never shown.
    public func isCurrent(_ snapshot: GroupMemberSnapshot) -> Bool {
        snapshot.revisions == memberRevisions
    }

    /// The members of a group, or of every group beneath a folder.
    ///
    /// Error-aware, unlike `members(ofGroup:)`: a group whose fetch fails is
    /// reported in `failedGroups`, never folded in as "no members", so a partial
    /// union can be labeled as partial. Never throws and never mints: it is a
    /// pure read.
    ///
    /// A folder covers every descendant group, whatever a list shows expanded.
    /// Each group is fetched ONCE, a bounded number at a time. The results are
    /// then combined in TREE order, not completion order, so the same inputs
    /// always give the same snapshot. One person reached through several groups
    /// is first normalized by the Contacts handle the fetches share — for this
    /// request only; it is never a key the caller sees — to the repository's
    /// CURRENT record for that handle, so every row carries the identity the
    /// rest of the app uses. When two fetches disagree about a contact this
    /// repository does not cache, the record is re-read rather than letting
    /// whichever fetch finished last decide. The union is then taken by
    /// `ContactID`. Contacts are never merged by name or email.
    public func memberSnapshot(for scope: GroupMemberScope) async -> GroupMemberSnapshot {
        let revisions = memberRevisions
        let hierarchyIsComplete: Bool
        let scopeGroups: [ContactGroup]
        switch scope {
        case .group(let group):
            hierarchyIsComplete = true
            scopeGroups = [group]
        case .folder(let id):
            hierarchyIsComplete = hierarchyRecords.isComplete
            scopeGroups = groupFolderTree
                .descendantGroupLocalIDs(ofFolder: id.lowercased())
                .compactMap { group(localID: $0) }
        }

        let fetched = await fetchMembers(of: scopeGroups)

        var order: [String] = []
        var versions: [String: [Contact]] = [:]
        var contributing: [String: [ContactGroup]] = [:]
        var failedGroups: Set<ContactGroup> = []
        for (group, result) in zip(scopeGroups, fetched) {
            guard case .success(let members) = result else {
                failedGroups.insert(group)
                continue
            }
            for member in members {
                if versions[member.localID] == nil { order.append(member.localID) }
                versions[member.localID, default: []].append(member)
                if contributing[member.localID]?.last != group {
                    contributing[member.localID, default: []].append(group)
                }
            }
        }

        var contacts: [Contact] = []
        var contributingGroups: [ContactID: [ContactGroup]] = [:]
        for localID in order {
            guard let fetchedVersions = versions[localID], let first = fetchedVersions.first else {
                continue
            }
            let current: Contact
            if let cached = contactsByLocalID[localID] {
                current = cached
            } else if fetchedVersions.allSatisfy({ $0.contactID == first.contactID }) {
                current = first
            } else {
                // Two fetches saw this contact on either side of an identity
                // change. Ask again instead of picking one of them.
                guard let resolved = try? await contactsStore.fetch(localID: localID) else {
                    // Neither conflicting version is authoritative. Keep the
                    // other members, but report every affected group as partial.
                    failedGroups.formUnion(contributing[localID] ?? [])
                    continue
                }
                current = resolved
            }
            let id = current.contactID
            let groupsForContact = contributing[localID] ?? []
            if contributingGroups[id] == nil {
                contacts.append(current)
                contributingGroups[id] = groupsForContact
            } else {
                for group in groupsForContact where contributingGroups[id]?.contains(group) == false {
                    contributingGroups[id]?.append(group)
                }
            }
        }

        return GroupMemberSnapshot(
            scope: scope,
            groups: scopeGroups,
            contacts: contacts,
            contributingGroups: contributingGroups,
            failedGroups: scopeGroups.filter { failedGroups.contains($0) },
            revisions: revisions,
            hierarchyIsComplete: hierarchyIsComplete)
    }

    /// Fetch each group's members, at most `memberFetchConcurrency` at a time,
    /// returning the results in the order of `groups`.
    private func fetchMembers(of groups: [ContactGroup]) async -> [Result<[Contact], Error>] {
        let store = contactsStore
        var results = [Result<[Contact], Error>?](repeating: nil, count: groups.count)
        await withTaskGroup(of: (Int, Result<[Contact], Error>).self) { taskGroup in
            var next = 0
            func addNext() {
                guard next < groups.count else { return }
                let index = next
                let localID = groups[index].localID
                next += 1
                taskGroup.addTask {
                    do {
                        return (index, .success(try await store.fetchMembers(ofGroup: localID)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for _ in 0..<min(Self.memberFetchConcurrency, groups.count) { addNext() }
            for await (index, result) in taskGroup {
                results[index] = result
                addNext()
            }
        }
        // Every added task reports, so no slot stays nil. Should one ever, it is
        // a FAILED fetch — an empty success would pass a missing group off as a
        // group with no members.
        return results.map { $0 ?? .failure(CancellationError()) }
    }

    /// Project persisted favorites into app-facing rows without exposing contact
    /// favorite UUIDs. Contact favorites resolve through this repository's
    /// GuessWhoID index; event favorites use the supplied resolver until the
    /// deferred EventID migration moves event identity behind the package too;
    /// group favorites resolve from their durable UUID through the adoption
    /// cache built by `loadGroups()`; guide and place favorites use their
    /// supplied resolvers too, since this repository caches contacts and groups
    /// only.
    ///
    /// Each resolver receives the favorite's canonical lowercased id — a minted
    /// sidecar UUID string for guides and places — so a caller matching against
    /// a `MapsGuide.id`/`MapsPlace.id` must lowercase its own side of the
    /// comparison (`uuidString` is uppercase).
    ///
    /// The `guide`/`place` resolvers default to "unresolvable" so a caller that
    /// surfaces neither kind is unaffected; a caller that DOES show them must
    /// pass real resolvers or its guide/place rows read as unavailable.
    ///
    /// Every favorite yields exactly one row, in order, whether or not its
    /// referent resolved — an unresolvable favorite projects nil payloads (the
    /// list's "unavailable" state) instead of vanishing, so the row stays
    /// selectable and un-favoritable.
    ///
    /// `includingProvisionalContacts`: a list that paints the launch's cached
    /// rows (the Favorites list, the Mac sidebar) passes true, and while that
    /// list is showing (`isShowingProvisionalContacts`) contact and department
    /// favorites resolve against it. Its contacts carry only a row's values,
    /// so anything else must leave this false.
    public func favoriteListItems(
        from favorites: [Favorite],
        event: (String) -> Event?,
        guide: (String) -> MapsGuide? = { _ in nil },
        place: (String) -> MapsPlace? = { _ in nil },
        includingProvisionalContacts: Bool = false
    ) -> [FavoriteListItem] {
        let provisional = includingProvisionalContacts && isShowingProvisionalContacts
            ? listCacheState.provisional : nil
        return favorites.map { favorite in
            switch favorite.kind {
            case .contact:
                FavoriteListItem(
                    id: FavoriteListItem.ID(favorite.stableID),
                    kind: favorite.kind,
                    contact: contact(guessWhoID: favorite.id) ?? provisional?.contact(guessWhoID: favorite.id)
                )
            case .event:
                FavoriteListItem(
                    id: FavoriteListItem.ID(favorite.stableID),
                    kind: favorite.kind,
                    event: event(favorite.id)
                )
            case .group:
                FavoriteListItem(
                    id: FavoriteListItem.ID(favorite.stableID),
                    kind: favorite.kind,
                    group: group(forFavoriteID: favorite.id)
                )
            case .guide:
                FavoriteListItem(
                    id: FavoriteListItem.ID(favorite.stableID),
                    kind: favorite.kind,
                    guide: guide(favorite.id)
                )
            case .place:
                FavoriteListItem(
                    id: FavoriteListItem.ID(favorite.stableID),
                    kind: favorite.kind,
                    place: place(favorite.id)
                )
            case .department:
                FavoriteListItem(
                    id: FavoriteListItem.ID(favorite.stableID),
                    kind: favorite.kind,
                    department: resolveDepartmentFavorite(favorite.id, provisional: provisional)
                )
            }
        }
    }

    /// Resolve a `.department` favorite id to its live payload, or nil (which the
    /// UI renders as "Unavailable"). Three ways to be unavailable:
    ///
    /// 1. the key doesn't parse (`<org uuid>/<department>`);
    /// 2. no cached organization carries that GuessWho UUID; or
    /// 3. the organization has no live department whose trimmed, case-insensitive
    ///    name equals the key's — a department exists only through people, so it
    ///    disappears the moment no associated person still carries it.
    ///
    /// Matching against the LIVE department also restores the user's
    /// capitalization, which the lowercased stored key had flattened.
    ///
    /// With `provisional`, the organization and its people come from the
    /// launch's cached rows instead.
    private func resolveDepartmentFavorite(
        _ favoriteID: String,
        provisional: ProvisionalContactList? = nil
    ) -> DepartmentFavorite? {
        guard let key = DepartmentFavoriteKey(favoriteID: favoriteID) else { return nil }
        let organization: Contact
        let departmentNames: [String]
        if let provisional {
            guard let cached = provisional.contact(guessWhoID: key.organizationGuessWhoID) else { return nil }
            organization = cached
            departmentNames = departments(inOrganizationNamed: cached.displayName, among: provisional.contacts)
        } else {
            guard let live = contact(guessWhoID: key.organizationGuessWhoID) else { return nil }
            organization = live
            departmentNames = departments(in: live)
        }
        guard let liveName = departmentNames.first(where: { key.matches(department: $0) }) else { return nil }
        return DepartmentFavorite(organization: organization, department: liveName)
    }

    /// Append a note to the contact identified by `id`, returning the new note's
    /// UUID. Resolves-or-mints the GuessWho UUID first (the FIRST write to an
    /// unreconciled contact reconciles + mints, transparent to the caller), then
    /// writes the note, then refreshes the cache if the write minted (decision
    /// B). Throws `SidecarUnavailableError` when the engine is unavailable.
    /// Mirrors `SyncService.addNote(body:forContactUUID:)`.
    @discardableResult
    public func addNote(for id: ContactID, body: String, createdAt: Date = Date()) async throws -> UUID {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let noteID = try sync.addNote(
            at: SidecarKey(kind: .contact, id: guessWhoID),
            body: body,
            createdAt: createdAt
        )
        await refreshCacheIfMinted(minted, localID: id.localID)
        return noteID
    }

    // MARK: - Contact timestamp stamps (reconcile-on-write)
    //
    // Each stamp upserts ONE named timestamp cell on the contact sidecar and,
    // like every other write here, resolves-or-mints the GuessWho UUID first —
    // so the FIRST stamp to an unreconciled contact reconciles + mints, then
    // refreshes the cache. The three stamps differ only in which cell they
    // target.

    /// Stamp `lastModified = now` on the contact identified by `id`. Mirrors
    /// `addNote`: resolve-or-mint, write the cell, refresh on mint.
    public func stampModified(_ id: ContactID) async throws {
        try await stampTimestamp(.modified, for: id)
    }

    /// Stamp `lastInteracted = now` on the contact identified by `id`. Mirrors
    /// `addNote`: resolve-or-mint, write the cell, refresh on mint.
    public func stampInteracted(_ id: ContactID) async throws {
        try await stampTimestamp(.interacted, for: id)
    }

    /// Stamp `lastViewed = now` on the contact identified by `id`. The
    /// "always reconcile when stamping viewed" reconcile happens INSIDE
    /// `resolveOrMintGuessWhoID(for:)` — an unreconciled contact mints its
    /// GuessWho UUID as part of this write. Mirrors `addNote`: resolve-or-mint,
    /// write the cell, refresh on mint.
    public func stampViewed(_ id: ContactID) async throws {
        try await stampTimestamp(.viewed, for: id)
    }

    /// Stamp BOTH `lastViewed` and `lastInteracted = now` on the contact
    /// identified by `id`, in ONE sidecar write at a single instant. The
    /// browser-plugin import uses this: pulling in a profile the user just
    /// looked at is both a view of and a real-world interaction with the
    /// person, and one write keeps the two cells at the same time and posts a
    /// single reload. Like the single-cell verbs it resolves-or-mints first,
    /// writes the cells, and refreshes the cache on mint.
    public func stampViewedAndInteracted(_ id: ContactID) async throws {
        try await stampTimestamps([.viewed, .interacted], for: id)
    }

    /// Persists the timestamps intrinsic to creating a record (`createdAt`,
    /// `lastModified`, `lastViewed`) in one sidecar write at one instant.
    /// Contacts has no creation-date API, so `createdAt` is only
    /// known for contacts Guess Who creates. Best-effort by design: once the
    /// Contacts record exists, a timestamp failure must not make the caller
    /// retry creation and produce a duplicate card. The captured instant is
    /// journaled first so a later repository reload can repair a transient
    /// reconciliation/sidecar failure without replacing it with a later date.
    private func stampCreationTimestamps(_ id: ContactID, at now: Date) async {
        creationTimestampRepairs.record(localID: id.localID, createdAt: now)
        await writeCreationTimestamps(id, at: now)
    }

    private func writeCreationTimestamps(_ id: ContactID, at createdAt: Date) async {
        guard let sync else { return }
        let minted = id.guessWhoID == nil
        do {
            let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
            let key = SidecarKey(kind: .contact, id: guessWhoID)
            let kinds: [ContactTimestampKind] = [.created, .modified, .viewed]
            try sync.stampContactTimestamps(kinds, at: key, now: createdAt)
            for kind in kinds { updateTimestampCache(kind, at: key, to: createdAt) }
            await refreshCacheIfMinted(minted, localID: id.localID)
            if !minted {
                postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
            }
            creationTimestampRepairs.remove(localID: id.localID)
        } catch {
            Self.saveLog.error("contact timestamp write failed",
                               metadata: error.logMetadata(["op": "createContact"]))
        }
    }

    /// Replays the durable creation journal after a successful Contacts reload.
    /// A missing contact means the record was deleted, so its repair entry can
    /// be pruned. Failures remain journaled and retry on the next reload.
    private func repairPendingCreationTimestamps() async {
        for repair in creationTimestampRepairs.pendingRepairs() {
            guard let contact = contact(localID: repair.localID) else {
                creationTimestampRepairs.remove(localID: repair.localID)
                continue
            }
            await writeCreationTimestamps(contact.contactID, at: repair.createdAt)
        }
    }

    /// Best-effort wrapper for edits whose primary Contacts writes have already
    /// succeeded. Throwing after that point would misrepresent the operation as
    /// wholly failed and can cause duplicate retries.
    private func stampModifiedBestEffort(_ id: ContactID, operation: String) async {
        do {
            try await stampModified(id)
        } catch {
            Self.saveLog.error("contact timestamp write failed",
                               metadata: error.logMetadata(["op": .string(operation)]))
        }
    }

    /// Single-cell convenience over `stampTimestamps` — the body every
    /// single-kind stamp verb (`stampModified`/`stampInteracted`/`stampViewed`)
    /// funnels through.
    private func stampTimestamp(_ which: ContactTimestampKind, for id: ContactID) async throws {
        try await stampTimestamps([which], for: id)
    }

    /// Shared body of the stamp verbs, generalized to write one OR MORE
    /// timestamp cells in a single sidecar write at the same `now` (`stampViewed`
    /// passes one kind; `stampViewedAndInteracted` passes two). Throws
    /// `SidecarUnavailableError` when the engine is unavailable; otherwise
    /// resolves-or-mints the GuessWho UUID (reconciling an unreconciled
    /// contact), writes the named timestamp cells at `now`, and refreshes the
    /// cache if the resolve minted.
    private func stampTimestamps(_ kinds: [ContactTimestampKind], for id: ContactID) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        guard !kinds.isEmpty else { return }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let key = SidecarKey(kind: .contact, id: guessWhoID)
        let now = Date()
        try sync.stampContactTimestamps(kinds, at: key, now: now)
        // The write touched exactly the named cells and `now` IS their new
        // value, so update those cache entries in place. A wholesale
        // `refreshTimestampCache(generation:)` here would re-read every contact sidecar
        // off disk on the main actor — on every contact open (stampViewed) —
        // which is the I/O stall this in-place update exists to avoid.
        // External edits still land via the change-notification reload path.
        for which in kinds { updateTimestampCache(which, at: key, to: now) }
        await refreshCacheIfMinted(minted, localID: id.localID)
        // On mint, `refreshCacheIfMinted` posts its own reload; on the common
        // non-mint path, post so a time-ordered list re-renders. A stamp only
        // moves a timestamp — the contact records themselves are untouched.
        if !minted {
            postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
        }
    }

    /// Upsert the single `which` timestamp on the cache entry for `key`,
    /// leaving the other timestamps untouched — the in-memory mirror of a cell
    /// `stampContactTimestamps` just wrote to disk (called once per written
    /// kind). Keyed on `key.id`, the same canonical-lowercase UUID
    /// `allContactTimestamps()` keys on.
    private func updateTimestampCache(_ which: ContactTimestampKind, at key: SidecarKey, to now: Date) {
        var stamps = contactTimestampsByID[key.id] ?? ContactTimestamps()
        switch which {
        case .created: stamps.createdAt = now
        case .modified: stamps.lastModified = now
        case .interacted: stamps.lastInteracted = now
        case .viewed: stamps.lastViewed = now
        }
        contactTimestampsByID[key.id] = stamps
    }

    // MARK: - Mail activity

    /// Live mail activities recorded on the contact identified by `id`, newest
    /// first. The sidecar read runs off the main actor. Returns `[]` when the
    /// contact is unreconciled (no sidecar yet) or the engine is unavailable;
    /// a read NEVER reconciles or mints.
    ///
    /// A token captured before the contact's first GuessWho write (no
    /// GuessWho ID yet) resolves through the cache like `contact(id:)`, so an
    /// open detail holding it still reads the activity a later write minted
    /// the identity for.
    public func mailActivities(for id: ContactID) async -> [MailActivity] {
        guard let sync,
              let guessWhoID = id.guessWhoID ?? contact(id: id)?.contactID.guessWhoID
        else { return [] }
        do {
            return try await sync.mailActivities(at: SidecarKey(kind: .contact, id: guessWhoID))
        } catch {
            recordFailure("mail activity read failed", error)
            return []
        }
    }

    /// Records `activity` on the contact identified by `id` and advances its
    /// `lastInteracted` to the message's received time (never backward), in
    /// one sidecar write that runs off the main actor. Recording mail is an
    /// intentional write, so like every write here it resolves-or-mints
    /// first: the first write to an unreconciled contact mints its GuessWho
    /// ID. Throws `SidecarUnavailableError` when the engine is unavailable.
    ///
    /// A token captured before the contact's identity was minted resolves
    /// through the cache first. That makes a batch queued against the token
    /// mint (and refresh the cache) once ONLY when the calls for that contact
    /// are awaited one after another: a call that starts before an earlier
    /// one has minted still sees no identity and mints too (the double-mint
    /// `resolveOrMintGuessWhoID(for:)` accepts). **Caller precondition:** a
    /// queue drain awaits each call for a contact before it starts the next
    /// call for the same contact.
    ///
    /// **Notifications.** A changed activity list posts
    /// `.contactsRepositoryMailActivityDidChange` for this contact. A moved
    /// `lastInteracted` posts `.contactsRepositoryDidReload`
    /// (`contactDataChanged: false`) so time-sorted lists re-render; a minting
    /// write instead posts it once through `refreshCacheIfMinted`, with
    /// `contactDataChanged: true`. A repeat delivery that changed nothing
    /// posts nothing.
    public func recordMailActivity(_ activity: MailActivity, for id: ContactID) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let current = contact(id: id)?.contactID ?? id
        let minted = current.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: current)
        let key = SidecarKey(kind: .contact, id: guessWhoID)
        let outcome = try await sync.recordMailActivity(activity, at: key)
        // Mirror the cell just written into the cache in place, like the stamp
        // verbs, so a Last Interacted sort sees it without a disk rescan.
        if outcome.lastInteractedChanged, let lastInteracted = outcome.lastInteracted {
            updateTimestampCache(.interacted, at: key, to: lastInteracted)
        }
        if minted {
            let mintRefresh = await applyRefresh(localID: current.localID)
            let revisionBeforeMint = mintRefresh.before
            let revisionAfterMint = mintRefresh.after
            postDidReload(
                contactDataChanged: true,
                mailActivityIdentityMinted: true,
                mailActivityIdentityMintedFromContactRevision: revisionBeforeMint,
                mailActivityIdentityMintedToContactRevision: revisionAfterMint,
                mailContactProjectionChanged: false
            )
        } else if outcome.lastInteractedChanged {
            postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
        }
        guard outcome.activitiesChanged else { return }
        // After the mint refresh, so the cache token carries the new identity.
        postMailActivityDidChange(changedContactIDs(for: id, resolvedAs: current))
    }

    /// Announces the scoped mail-activity change for `ids`.
    private func postMailActivityDidChange(_ ids: [ContactID]) {
        guard !ids.isEmpty else { return }
        notificationCenter.post(
            name: .contactsRepositoryMailActivityDidChange,
            object: self,
            userInfo: [ContactsRepositoryMailActivityDidChangeKey.contactIDs: ids]
        )
    }

    /// Announces the exact `.contact` keys a watcher delivery named, for the
    /// ones the cache resolves, as both a mail-activity and a highlighted-email
    /// change. The watcher cannot say which cells changed, so any edit to the
    /// contact envelope posts both; an observer just re-reads.
    private func postContactCellsDidChange(forContactKeys keys: Set<SidecarKey>) {
        let ids = keys.sorted { $0.id < $1.id }.compactMap { contact(guessWhoID: $0.id)?.contactID }
        postMailActivityDidChange(ids)
        postHighlightedEmailsDidChange(ids)
    }

    // MARK: - Highlighted email

    /// Live highlighted emails on the contact identified by `id`, newest
    /// `sortDate` first. The sidecar read runs off the main actor. Returns
    /// `[]` when the contact is unreconciled (no sidecar yet) or the engine is
    /// unavailable; a read NEVER reconciles or mints.
    ///
    /// A token captured before the contact's first GuessWho write (no
    /// GuessWho ID yet) resolves through the cache like `contact(id:)`, so an
    /// open detail holding it still reads the emails a later write minted the
    /// identity for.
    public func highlightedEmails(for id: ContactID) async -> [HighlightedEmail] {
        guard let sync,
              let guessWhoID = id.guessWhoID ?? contact(id: id)?.contactID.guessWhoID
        else { return [] }
        do {
            return try await sync.highlightedEmails(at: SidecarKey(kind: .contact, id: guessWhoID))
        } catch {
            recordFailure("highlighted email read failed", error)
            return []
        }
    }

    /// Keeps `email` on the contact identified by `id`, in one sidecar write
    /// that runs off the main actor. A repeat drop of the same message lands
    /// on the same stored email; a removed one comes back. Never moves
    /// `lastInteracted`. Throws `SidecarUnavailableError` when the engine is
    /// unavailable.
    ///
    /// Highlighting is an intentional write, so like every write here it
    /// resolves-or-mints first: the first write to an unreconciled contact
    /// mints its GuessWho ID, then refreshes the cache (which posts
    /// `.contactsRepositoryDidReload`), like `addNote`. A token captured
    /// before the mint resolves through the cache first, so a later drop
    /// through the same token does not reconcile again.
    ///
    /// **Caller precondition:** await each call for a contact before starting
    /// the next call for the same contact. A drop of several messages loops
    /// with `await`, never a task group or one `Task` per message. Then only
    /// the first call reconciles. Calls that start before the first one has
    /// minted each reconcile on their own. The Case-A mint derives the ID from
    /// the contact's `localID` and `personFirstName`
    /// (`Contact.deterministicGuessWhoID`), so they normally resolve to the
    /// same ID and every email lands on one envelope, at the cost of extra
    /// Contacts reads and saves, cache refreshes, and reload posts. But if
    /// that name changes between two reconciles that both read the
    /// contact before either saved, they derive different IDs. A save writes
    /// the contact's whole URL list, so the later save wins, and the email
    /// written under the other ID lands on a sidecar that no contact carries.
    ///
    /// Posts `.contactsRepositoryHighlightedEmailsDidChange` when the stored
    /// email changed; a repeat drop that changed nothing posts nothing.
    public func highlightEmail(_ email: HighlightedEmail, for id: ContactID) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let current = contact(id: id)?.contactID ?? id
        let minted = current.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: current)
        let changed = try await sync.highlightEmail(email, at: SidecarKey(kind: .contact, id: guessWhoID))
        await refreshCacheIfMinted(minted, localID: current.localID)
        guard changed else { return }
        postHighlightedEmailsDidChange(changedContactIDs(for: id, resolvedAs: current))
    }

    /// Removes the highlighted email `emailID` from the contact identified by
    /// `id`. The stored email is kept as a tombstone (docs/highlighted-emails.md),
    /// so a later drop of the same message brings it back. Throws
    /// `SidecarUnavailableError` when the engine is unavailable.
    ///
    /// Never mints: a contact with no GuessWho ID has no stored emails, so
    /// there is nothing to remove. Posts
    /// `.contactsRepositoryHighlightedEmailsDidChange` when it removed a live
    /// email; a missing or already-removed one posts nothing.
    public func removeHighlightedEmail(id emailID: UUID, for id: ContactID) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let current = contact(id: id)?.contactID ?? id
        guard let guessWhoID = current.guessWhoID else { return }
        let changed = try await sync.removeHighlightedEmail(
            id: emailID,
            at: SidecarKey(kind: .contact, id: guessWhoID)
        )
        guard changed else { return }
        postHighlightedEmailsDidChange(changedContactIDs(for: id, resolvedAs: current))
    }

    /// The tokens a scoped post lists for a local write through the caller's
    /// `id`: the cache's current token (read after any mint refresh, so it
    /// carries the new identity), plus `id` itself when it differs (it was
    /// captured before the mint), so an observer holding either matches.
    private func changedContactIDs(for id: ContactID, resolvedAs current: ContactID) -> [ContactID] {
        var ids = [contact(id: id)?.contactID ?? current]
        if !ids.contains(id) { ids.append(id) }
        return ids
    }

    /// Announces the scoped highlighted-email change for `ids`.
    private func postHighlightedEmailsDidChange(_ ids: [ContactID]) {
        guard !ids.isEmpty else { return }
        notificationCenter.post(
            name: .contactsRepositoryHighlightedEmailsDidChange,
            object: self,
            userInfo: [ContactsRepositoryHighlightedEmailsDidChangeKey.contactIDs: ids]
        )
    }

    /// All live (non-deleted) USER-VISIBLE sidecar fields on the contact, by
    /// `ContactID`. Returns empty for an unreconciled id (no mint on read).
    ///
    /// `.blob` fields are EXCLUDED: they are internal infrastructure (a contact's
    /// photo cells), not user-editable fields. Surfacing one would render a
    /// phantom row (literally "contactPhoto") in the custom-fields UI — a
    /// product-principle violation. The surface is text/date/checkbox/url only;
    /// blobs are read through their own typed accessors (`contactPhotos(for:)`).
    ///
    /// Fields whose NAME is reserved are likewise EXCLUDED. A user note is
    /// physically a cell named `contactNoteFieldName` ("note") and an event
    /// tag one named `eventTagFieldName` — they share this store but are their
    /// own concept, read through `notes(for:)` / the tag accessors. Surfacing
    /// them here would show a dated note a SECOND time as a "note" custom
    /// field (same UUID), the read-side mirror of the write-side reserved-name
    /// rejection in `set-custom-field`. Excluding by name keeps custom fields
    /// and notes one concept each — for the app UI and the CLI/MCP surface both.
    public func fields(for id: ContactID) -> [SidecarField] {
        guard let sync, let guessWhoID = id.guessWhoID else { return [] }
        let all = (try? sync.fields(at: SidecarKey(kind: .contact, id: guessWhoID))) ?? []
        return all.filter {
            $0.deletedAt == nil && $0.type != .blob
                && !Self.isReservedFieldName($0.field)
        }
    }

    /// Upsert a named free-text sidecar field on the contact, by `field` name:
    ///  - no existing field → create it with `type`;
    ///  - existing field, SAME type → update its value in place;
    ///  - existing field, DIFFERENT type → replace it (delete + recreate) so the
    ///    type can change. The per-cell type is write-once in the UI, but a
    ///    programmatic replace is allowed — e.g. an import upgrading a single-
    ///    line `.note` to a `.multilineNote`.
    ///
    /// Gives stable, re-importable key/value storage (unlike notes, which
    /// append). Resolves-or-mints first, then refreshes the cache if minted.
    /// Returns the field's id. Throws `SidecarUnavailableError` if no engine.
    @discardableResult
    public func upsertField(
        for id: ContactID,
        field: String,
        value: String,
        type: SidecarFieldType = .note
    ) async throws -> UUID {
        try await upsertField(for: id, field: field, value: JSONValue.string(value), type: type)
    }

    /// `JSONValue` overload of `upsertField(for:field:value:type:)` for the
    /// non-string payload types (`.checkbox` carries a JSON bool). The String
    /// overload above delegates here; the engine's `validate(value:against:)`
    /// still enforces the payload/type pairing.
    @discardableResult
    public func upsertField(
        for id: ContactID,
        field: String,
        value: JSONValue,
        type: SidecarFieldType
    ) async throws -> UUID {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let key = SidecarKey(kind: .contact, id: guessWhoID)

        let existing = ((try? sync.fields(at: key)) ?? [])
            .first { $0.deletedAt == nil && $0.field == field }

        let fieldID: UUID
        if let existing, existing.type == type {
            // Same type — update in place.
            try sync.setField(at: key, id: existing.id, field: field, value: value)
            fieldID = existing.id
        } else {
            // Different type (or new) — replace: soft-delete the old, create new.
            if let existing {
                try sync.deleteField(at: key, id: existing.id)
            }
            fieldID = try sync.addField(at: key, field: field, type: type, value: value)
        }
        await refreshCacheIfMinted(minted, localID: id.localID)
        return fieldID
    }

    /// Edit an existing sidecar field's value (by field id) on the contact.
    /// `id` is the CONTACT, `fieldID` the field. Silent no-op if the field is
    /// gone. Throws `SidecarUnavailableError` if no engine.
    public func editField(for id: ContactID, id fieldID: UUID, value: String) async throws {
        try await editField(for: id, id: fieldID, value: JSONValue.string(value))
    }

    /// `JSONValue` overload of `editField(for:id:value:)` for non-string
    /// payload types (a `.checkbox` field's value is a JSON bool). The
    /// Recently Deleted restore rides this with the tombstone's own
    /// preserved value, so any field type restores verbatim; the engine
    /// still validates the payload against the cell's immutable type. The
    /// String overload above delegates here.
    public func editField(for id: ContactID, id fieldID: UUID, value: JSONValue) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        // setField needs the field's current name (it's preserved); read it.
        let key = SidecarKey(kind: .contact, id: guessWhoID)
        let name = ((try? sync.fields(at: key)) ?? []).first { $0.id == fieldID }?.field
        if let name {
            try sync.setField(at: key, id: fieldID, field: name, value: value)
        }
        await refreshCacheIfMinted(minted, localID: id.localID)
    }

    /// Soft-delete a sidecar field (by field id) on the contact. `id` is the
    /// CONTACT, `fieldID` the field. Throws `SidecarUnavailableError` if no engine.
    public func deleteField(for id: ContactID, id fieldID: UUID) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        try sync.deleteField(at: SidecarKey(kind: .contact, id: guessWhoID), id: fieldID)
        await refreshCacheIfMinted(minted, localID: id.localID)
    }

    /// Edit an existing note's body on the contact identified by `id`. The two
    /// `id`s are disambiguated: `id` is the CONTACT, `noteID` is the note. (An
    /// edit can't mint — a note can only exist on an already-reconciled contact
    /// — but resolve-or-mint is still routed for consistency with the other
    /// writes, and the cache refreshed in that impossible case for safety.)
    /// Throws when the engine is unavailable. Mirrors
    /// `SyncService.editNote(id:newBody:forContactUUID:)`.
    public func editNote(for id: ContactID, id noteID: UUID, newBody: String, createdAt: Date? = nil) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        try sync.editNote(
            at: SidecarKey(kind: .contact, id: guessWhoID),
            id: noteID,
            newBody: newBody,
            createdAt: createdAt
        )
        await refreshCacheIfMinted(minted, localID: id.localID)
    }

    /// Soft-delete a note on the contact identified by `id`. `id` is the
    /// CONTACT, `noteID` the note. Throws when the engine is unavailable.
    /// Mirrors `SyncService.deleteNote(id:forContactUUID:)`.
    public func deleteNote(for id: ContactID, id noteID: UUID) async throws {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        try sync.deleteNote(at: SidecarKey(kind: .contact, id: guessWhoID), id: noteID)
        await refreshCacheIfMinted(minted, localID: id.localID)
    }

    /// Create a durable contact↔contact link between `a` and `b`, returning the
    /// minted `Link`. Resolves-or-mints BOTH endpoints first (so the link is
    /// keyed on their canonical GuessWho UUIDs even if either was unreconciled),
    /// then writes the link, then refreshes the cache for whichever endpoint(s)
    /// minted. Throws `SidecarUnavailableError` when the engine is unavailable.
    /// Mirrors `SyncService.addContactLink(fromUUID:toUUID:note:)`.
    @discardableResult
    public func addLink(from a: ContactID, to b: ContactID, note: String) async throws -> Link {
        guard let sync else { throw SidecarUnavailableError() }
        let aMinted = a.guessWhoID == nil
        let bMinted = b.guessWhoID == nil
        let aID = try await resolveOrMintGuessWhoID(for: a)
        let bID = try await resolveOrMintGuessWhoID(for: b)
        let link = try sync.addLink(
            from: SidecarKey(kind: .contact, id: aID),
            to: SidecarKey(kind: .contact, id: bID),
            note: note
        )
        await refreshCacheIfMinted(aMinted, localID: a.localID)
        await refreshCacheIfMinted(bMinted, localID: b.localID)
        return link
    }

    /// Create ONE durable link joining `a` with every contact in `others` under
    /// a single shared note. Rejects an empty selection with
    /// `EmptyLinkSelectionError` (including a selection that reduces to empty
    /// once the source `a` and duplicates are removed). Resolves-or-mints EVERY
    /// identity first, deduplicates, excludes the source, THEN performs one link
    /// envelope write, so every participant sees the same record exactly once.
    /// Refreshes the cache for whichever contacts minted. Throws
    /// `SidecarUnavailableError` when the engine is unavailable.
    @discardableResult
    public func addLink(from a: ContactID, to others: [ContactID], note: String) async throws -> Link {
        guard let sync else { throw SidecarUnavailableError() }
        // Drop the source token and duplicate tokens up front (ContactID
        // equality) so an empty or all-source selection is rejected BEFORE we
        // mint any identity — minting `a` only to then throw would leave a
        // stray GuessWho URL on a contact the user never linked. A second,
        // CANONICAL dedup still runs after resolve below, to catch two distinct
        // tokens that resolve to the same GuessWho UUID.
        let distinctOthers = Self.distinctContactIDs(others, excluding: [a])
        guard !distinctOthers.isEmpty else { throw EmptyLinkSelectionError() }

        var mintedLocalIDs: Set<String> = []
        let aMinted = a.guessWhoID == nil
        let aID = try await resolveOrMintGuessWhoID(for: a)
        if aMinted { mintedLocalIDs.insert(a.localID) }
        // Resolve/mint every additional participant BEFORE the one write, then
        // canonical-dedup on the resolved UUID and drop any equal to the source.
        let resolved = try await resolvedContactEndpoints(for: distinctOthers, excluding: [aID])
        guard !resolved.endpoints.isEmpty else { throw EmptyLinkSelectionError() }
        for lid in resolved.mintedLocalIDs { mintedLocalIDs.insert(lid) }
        let link = try sync.addLink(
            endpoints: [SidecarKey(kind: .contact, id: aID)] + resolved.endpoints,
            note: note
        )
        for lid in mintedLocalIDs { await refreshContact(localID: lid) }
        return link
    }

    /// Mutate the note on an existing link. The link is identified by its own
    /// UUID (`linkID`), so no contact resolve-or-mint is needed — but it is a
    /// WRITE, so it throws `SidecarUnavailableError` when the engine is
    /// unavailable, consistent with the other writes. Mirrors
    /// `SyncService.setContactLinkNote(id:note:)`.
    public func setLinkNote(id linkID: UUID, note: String) throws {
        guard let sync else { throw SidecarUnavailableError() }
        try sync.setLinkNote(id: linkID, note: note)
    }

    /// Soft-delete a link by its own UUID. No contact resolve-or-mint needed;
    /// throws `SidecarUnavailableError` when the engine is unavailable. Mirrors
    /// `SyncService.removeContactLink(id:)` (and the shared `removeLink(id:)`).
    public func removeLink(id linkID: UUID) throws {
        guard let sync else { throw SidecarUnavailableError() }
        try sync.removeLink(id: linkID)
    }

    /// Create a durable contact↔event link between the contact identified by
    /// `id` and the event identified by `eventUUID`, returning the minted
    /// `Link`. Resolves-or-mints the CONTACT endpoint; the EVENT endpoint is a
    /// bare UUID (`SidecarKey(kind: .event, id: eventUUID)`) until the deferred
    /// event-identity migration. Refreshes the cache if the contact minted.
    /// Throws `SidecarUnavailableError` when the engine is unavailable. Mirrors
    /// `SyncService.addContactEventLink(contactUUID:eventUUID:note:)`.
    @discardableResult
    public func addEventLink(for id: ContactID, eventUUID: String, note: String) async throws -> Link {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let link = try sync.addLink(
            from: SidecarKey(kind: .contact, id: guessWhoID),
            to: SidecarKey(kind: .event, id: eventUUID),
            note: note
        )
        await refreshCacheIfMinted(minted, localID: id.localID)
        return link
    }

    /// Create ONE durable event link joining every contact in `ids` with the
    /// event `eventUUID` under a single shared note. Rejects an empty selection
    /// with `EmptyLinkSelectionError`. Resolves-or-mints EVERY contact identity
    /// first, deduplicates, THEN performs one link envelope write; the event is
    /// `endpointB` and the contacts fill `endpointA` + additional endpoints, so
    /// the link is classified as an event link on every participant's card.
    /// Throws `SidecarUnavailableError` when the engine is unavailable.
    @discardableResult
    public func addEventLink(for ids: [ContactID], eventUUID: String, note: String) async throws -> Link {
        guard let sync else { throw SidecarUnavailableError() }
        guard !ids.isEmpty else { throw EmptyLinkSelectionError() }
        let resolved = try await resolvedContactEndpoints(for: ids)
        guard let first = resolved.endpoints.first else { throw EmptyLinkSelectionError() }
        var endpoints: [SidecarKey] = [first, SidecarKey(kind: .event, id: eventUUID)]
        endpoints.append(contentsOf: resolved.endpoints.dropFirst())
        let link = try sync.addLink(endpoints: endpoints, note: note)
        for lid in resolved.mintedLocalIDs { await refreshContact(localID: lid) }
        return link
    }

    /// Create a durable contact↔place link. As with `addEventLink`, the
    /// CONTACT endpoint resolves-or-mints internally while the already-stored
    /// PLACE endpoint is addressed by its sidecar UUID.
    @discardableResult
    public func addPlaceLink(for id: ContactID, placeUUID: String, note: String) async throws -> Link {
        guard let sync else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let link = try sync.addLink(
            from: SidecarKey(kind: .contact, id: guessWhoID),
            to: SidecarKey(kind: .place, id: placeUUID),
            note: note
        )
        await refreshCacheIfMinted(minted, localID: id.localID)
        return link
    }

    /// Create ONE durable place link joining every contact in `ids` with the
    /// place `placeUUID` under a single shared note. Rejects an empty selection
    /// with `EmptyLinkSelectionError`. Resolves-or-mints EVERY contact identity
    /// first, deduplicates, THEN performs one link envelope write; the place is
    /// `endpointB` and the contacts fill `endpointA` + additional endpoints, so
    /// the link is classified as a place link on every participant's card.
    /// Throws `SidecarUnavailableError` when the engine is unavailable.
    @discardableResult
    public func addPlaceLink(for ids: [ContactID], placeUUID: String, note: String) async throws -> Link {
        guard let sync else { throw SidecarUnavailableError() }
        guard !ids.isEmpty else { throw EmptyLinkSelectionError() }
        let resolved = try await resolvedContactEndpoints(for: ids)
        guard let first = resolved.endpoints.first else { throw EmptyLinkSelectionError() }
        var endpoints: [SidecarKey] = [first, SidecarKey(kind: .place, id: placeUUID)]
        endpoints.append(contentsOf: resolved.endpoints.dropFirst())
        let link = try sync.addLink(endpoints: endpoints, note: note)
        for lid in resolved.mintedLocalIDs { await refreshContact(localID: lid) }
        return link
    }

    /// `ids` with the `excluded` tokens removed and duplicate tokens collapsed,
    /// preserving first-appearance order. Keyed on `ContactID` equality (its
    /// effective identity), this is the CHEAP, pre-mint filter — it lets an
    /// empty/all-source selection be rejected before any identity is minted.
    /// A second canonical dedup on the resolved GuessWho UUID still follows,
    /// since two distinct tokens can resolve to the same contact.
    private static func distinctContactIDs(
        _ ids: [ContactID],
        excluding excluded: Set<ContactID>
    ) -> [ContactID] {
        var seen = excluded
        var result: [ContactID] = []
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// Resolve/mint every `ContactID` in `ids` to its canonical GuessWho contact
    /// endpoint, in order, DEDUPLICATED (first appearance wins) and with any id
    /// in `excluded` removed. Returns the ordered distinct endpoints plus the
    /// localIDs of contacts that minted a fresh identity (so the caller refreshes
    /// their cache entries after the write). Every identity is resolved BEFORE
    /// the caller performs its single link write.
    private func resolvedContactEndpoints(
        for ids: [ContactID],
        excluding excluded: Set<String> = []
    ) async throws -> (endpoints: [SidecarKey], mintedLocalIDs: [String]) {
        var seen = excluded
        var endpoints: [SidecarKey] = []
        var mintedLocalIDs: [String] = []
        var mintedSeen: Set<String> = []
        for id in ids {
            let minted = id.guessWhoID == nil
            let gw = try await resolveOrMintGuessWhoID(for: id)
            if minted, mintedSeen.insert(id.localID).inserted {
                mintedLocalIDs.append(id.localID)
            }
            guard seen.insert(gw).inserted else { continue }
            endpoints.append(SidecarKey(kind: .contact, id: gw))
        }
        return (endpoints, mintedLocalIDs)
    }

    /// Toggle the favorite state of the contact identified by `id`, returning
    /// the NEW state (`true` if just favorited, `false` if unfavorited).
    /// Resolves-or-mints the GuessWho UUID first (favoriting a never-touched
    /// contact reconciles + mints, transparent to the caller), then toggles the
    /// CONTACT favorite, then refreshes the cache if it minted. Throws
    /// `SidecarUnavailableError` when EITHER the engine (needed to mint) OR the
    /// favorites store is unavailable. Mirrors
    /// `SyncService.toggleFavorite(kind: .contact, id:)`.
    @discardableResult
    public func toggleFavorite(_ id: ContactID) async throws -> Bool {
        guard let favorites else { throw SidecarUnavailableError() }
        let minted = id.guessWhoID == nil
        let guessWhoID = try await resolveOrMintGuessWhoID(for: id)
        let newState = try favorites.toggle(kind: .contact, id: guessWhoID, now: Date())
        await refreshCacheIfMinted(minted, localID: id.localID)
        return newState
    }

    // MARK: - Decision B helper
    //
    // Notes/links/favorite writes do NOT alter the cached `Contact` — they live
    // in the sidecar / favorites file, not on the `CNContact`. The ONLY write
    // that changes the cached Contact is the FIRST write to an unreconciled
    // contact, where resolve-or-mint stamped a fresh `guesswho://` URL onto its
    // `urlAddresses` (changing its `guessWhoID`, hence its effective identity).
    // In that case only, re-read the one record so the cache reflects the new
    // identity and the app needs no post-write reload: `refreshContact(localID:)`
    // re-fetches it and rebuilds the indexes, re-keying it under the new
    // effective id. When nothing minted, the cached Contact is unchanged and we
    // skip the fetch.

    /// Re-read the one record into the cache iff the preceding resolve-or-mint
    /// minted a UUID (the contact's `guessWhoID` was nil going in). No-op
    /// otherwise — the cached `Contact` is untouched by a sidecar/favorite write.
    private func refreshCacheIfMinted(_ minted: Bool, localID: String) async {
        guard minted else { return }
        await refreshContact(localID: localID)
    }

    /// Single-row ownership class of `link` relative to the near `endpoint`. A
    /// link belongs to exactly ONE section on the near entity's card, chosen by
    /// its far endpoints with priority `event > place > contact` — so a grouped
    /// event/place link (several people sharing one note) is an event/place link
    /// for EVERY participant and never also duplicates as a contact row. `.other`
    /// covers a link whose only far endpoints are none of these kinds.
    ///
    /// This `event > place > contact` precedence is the canonical one; keep it
    /// in sync with `GuessWhoMCPCore.ToolDispatcher.representativeRank`, which
    /// applies the same ordering on the CLI/MCP link surface.
    enum LinkClass { case event, place, contact, other }

    static func linkClass(of link: Link, from endpoint: SidecarKey) -> LinkClass {
        let others = link.otherEndpoints(from: endpoint)
        // Self-link: the near endpoint is the ONLY participant (e.g. a binary
        // contact link whose two endpoints collapsed to one canonical id under
        // Case D). Keep it in the near entity's OWN section so the shared note
        // stays visible/editable instead of vanishing — we never auto-tombstone
        // it. A non-contact self-link has no card section, hence `.other`.
        if others.isEmpty { return endpoint.kind == .contact ? .contact : .other }
        if others.contains(where: { $0.kind == .event }) { return .event }
        if others.contains(where: { $0.kind == .place }) { return .place }
        if others.contains(where: { $0.kind == .contact }) { return .contact }
        return .other
    }

    /// The contact endpoints of `link` to PROJECT relative to `endpoint`,
    /// strictly excluding `endpoint` — EXCEPT a self-link (the near endpoint is
    /// the only participant), where the near endpoint itself IS the projected
    /// contact. That lone fallback preserves the pre-multi-endpoint behavior of
    /// a binary self-link (before, a self-link's "far" end was the endpoint
    /// itself), so a shared note on a Case-D-collapsed link stays visible and
    /// editable. It does NOT change `Link.otherEndpoints`, which stays strict
    /// (it never echoes the near endpoint) — the self-fallback lives only in
    /// these repository projections.
    static func projectedContactEndpoints(of link: Link, from endpoint: SidecarKey) -> [SidecarKey] {
        let others = link.otherEndpoints(from: endpoint)
        if others.isEmpty {
            return endpoint.kind == .contact ? [endpoint] : []
        }
        return others.filter { $0.kind == .contact }
    }

    /// People rows addressed by `ContactID`, sectioned A–Z. Mirrors
    /// `peopleSections`. EVERY cached person yields a row — a contact without a
    /// GuessWho URL is still vended, identified by its `localID` fallback, so
    /// nothing is silently dropped before reconciliation runs.
    ///
    /// While the provisional list is showing (`isShowingProvisionalContacts`)
    /// the rows come from it, through the same search, filter and sort; a
    /// search then matches only the fields a row carries (names,
    /// organization, job title, department) until the full fetch lands.
    public var peopleSectionIDs: [(String, [ContactID])] {
        sectionedIDs(filtered(listSource, matching: peopleSearch, where: {
            $0.contactType == .person && matchesLinkFilter(peopleFilter, contact: $0)
        }))
    }

    /// The contacts the painted lists (People, Organizations, Favorites) read:
    /// the launch's cached rows while they are showing, else `contacts`. Only
    /// those lists' projections may read it — its contacts can be partial.
    private var listSource: [Contact] {
        guard isShowingProvisionalContacts, let provisional = listCacheState.provisional else { return contacts }
        return provisional.contacts
    }

    /// Organization rows addressed by `ContactID`, sectioned A–Z. Mirrors
    /// `organizationsSections`.
    public var organizationsSectionIDs: [(String, [ContactID])] { sectionedIDs(organizations) }

    /// Normalizes a company/organization name to its match key: trimmed of
    /// surrounding whitespace and lowercased. The single normalization used by
    /// every phantom-organization and inferred-association comparison, so the
    /// list, the card row, and the associated-people lookup all agree.
    func normalizedOrgKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Every "phantom" organization — a distinct company name carried by the
    /// people cache that matches NO organization record — honoring the current
    /// `organizationsSearch` and `organizationsFilter`. Blank company fields are
    /// ignored, and equal names (case-insensitive) collapse to one phantom.
    /// Returned sorted by `key` for a deterministic order. Under the Linked
    /// filter nothing qualifies: a phantom has no record, so it can hold no link.
    /// See `PhantomOrganization`. It is the Organizations list's projection, so
    /// while the launch's cached rows are showing it is computed from them.
    public var phantomOrganizations: [PhantomOrganization] {
        // A phantom holds no link, so the Linked filter excludes every phantom.
        guard organizationsFilter != .linked else { return [] }
        return phantomOrganizations(matching: organizationsSearch, in: listSource)
    }

    /// Every phantom organization whose name matches `query` (blank = all),
    /// sorted by normalized `key`. Unlike the `phantomOrganizations` property
    /// this ignores the Organizations list's Linked filter and reads ONLY the
    /// passed query — callers with their own search box (the link picker) or a
    /// single-key lookup use it so the list's transient search/filter state can
    /// never leak into them.
    public func phantomOrganizations(matching query: String) -> [PhantomOrganization] {
        phantomOrganizations(matching: query, in: contacts)
    }

    private func phantomOrganizations(matching query: String, in source: [Contact]) -> [PhantomOrganization] {
        // Names that already have a real organization record are NOT phantoms.
        // Precompute the record-name set once (O(n)) so the per-person check is
        // O(1) rather than a nested `organizationContact(named:)` scan.
        let recordKeys = Set(
            source.lazy
                .filter { $0.contactType == .organization }
                .map { self.normalizedOrgKey($0.displayName) }
        )

        var counts: [String: Int] = [:]          // key → associated people
        var spellings: [String: Set<String>] = [:] // key → distinct display spellings
        for person in source where person.contactType == .person {
            let key = normalizedOrgKey(person.organizationName)
            guard !key.isEmpty, !recordKeys.contains(key) else { continue }
            let spelling = person.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
            counts[key, default: 0] += 1
            spellings[key, default: []].insert(spelling)
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Sort keys so the projection is DETERMINISTIC regardless of cache
        // iteration order (the list re-sorts by `sortOrder`, but a public API
        // must not depend on hash-order). When people spell one company several
        // ways, the display form is the spelling that sorts first, so a
        // capitalized "Acme" wins over an all-lowercase "acme".
        return counts.keys.sorted().compactMap { key -> PhantomOrganization? in
            let name = spellings[key]?.sorted().first ?? key
            // Honor the query by matching a name-only synthesized org against the
            // same search path the real records use.
            if !trimmedQuery.isEmpty {
                let probe = Contact(contactType: .organization, organizationName: name)
                guard probe.matches(searchQuery: query) else { return nil }
            }
            return PhantomOrganization(key: key, displayName: name, associatedCount: counts[key] ?? 0)
        }
    }

    /// The phantom organization identified by `key` (normalized on the way in,
    /// so a raw name works too), or nil when no such phantom exists. Looks up
    /// among ALL phantoms — independent of the list's search/filter — so a stale
    /// Organizations-list search can't hide the match. Recomputes the phantom set;
    /// fine for a one-shot detail open (the list caches its own map per reload).
    public func phantomOrganization(key: String) -> PhantomOrganization? {
        let needle = normalizedOrgKey(key)
        guard !needle.isEmpty else { return nil }
        return phantomOrganizations(matching: "").first { $0.key == needle }
    }

    /// The merged Organizations list — real records AND phantom organizations —
    /// sorted and sectioned by the current `sortOrder`, addressed by
    /// `OrganizationRow`. Each row is paired with the `Contact` that supplies its
    /// sort/section keys: the real record, or a name-only synthesized org for a
    /// phantom. Phantoms have no timestamps, so under a time order they land in
    /// "Earlier"; under a name order they interleave with records by name.
    /// While the launch's cached rows are showing, both come from them.
    public var organizationRowSectionIDs: [(String, [OrganizationRow])] {
        var items: [(row: OrganizationRow, keyContact: Contact)] = []
        let records = filtered(listSource, matching: organizationsSearch, where: {
            $0.contactType == .organization && matchesLinkFilter(organizationsFilter, contact: $0)
        })
        for org in records {
            items.append((.record(ContactID(contact: org)), org))
        }
        for phantom in phantomOrganizations {
            let synthetic = Contact(contactType: .organization, organizationName: phantom.displayName)
            items.append((.phantom(key: phantom.key), synthetic))
        }
        let ordered = sorted(items, keyContact: { $0.keyContact })
        return sectioned(ordered, keyContact: { $0.keyContact }).map { title, rows in
            (title, rows.map(\.row))
        }
    }

    /// Every cached contact whose display name matches `displayName`, addressed
    /// by `ContactID`. Returns ALL matches (no silent last-writer pick) — the
    /// UI owns disambiguation. The `ContactID` parallel to `contacts(named:)`.
    public func contactIDs(named displayName: String) -> [ContactID] {
        contacts(named: displayName).map { ContactID(contact: $0) }
    }

    /// Cached contacts that list `email` among their addresses, addressed by
    /// `ContactID`. Matching is case-insensitive on the trimmed address; an
    /// empty query returns nothing. Returns ALL matches. Named `contactIDs(...)`
    /// for consistency with `contactIDs(named:)`.
    public func contactIDs(matchingEmail email: String) -> [ContactID] {
        let needle = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        // O(1) index hit. `contactsByEmail` lists matches in cache-array order
        // (the funnel appends per contact as it walks the array), preserving the
        // previous `contacts.compactMap` ordering.
        return (contactsByEmail[needle] ?? []).map { ContactID(contact: $0) }
    }

    /// Cached contacts whose stored LinkedIn URL matches `linkedInURL`, by either
    /// canonical-URL or slug equality (see `LinkedInURL.sameProfile`). Scans each
    /// contact's `socialProfiles` (urlString/username) and `urlAddresses` for a
    /// LinkedIn link. A LinkedIn URL is a near-unique identifier, so this is the
    /// most precise match signal. Returns ALL matches; empty query returns none.
    /// O(n) scan — fine for a one-shot, user-initiated match.
    public func contactIDs(matchingLinkedInURL linkedInURL: String) -> [ContactID] {
        let needle = linkedInURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, LinkedInURL.slug(from: needle) != nil else { return [] }
        return contacts.filter { contact in
            // socialProfiles: a LinkedIn entry stores the URL and/or username.
            let socialHit = contact.socialProfiles.contains { lp in
                let p = lp.value
                if !p.urlString.isEmpty, LinkedInURL.sameProfile(p.urlString, needle) { return true }
                if !p.username.isEmpty, let s = LinkedInURL.slug(from: needle), p.username.lowercased() == s.lowercased() { return true }
                return false
            }
            if socialHit { return true }
            // urlAddresses: a stored LinkedIn website link.
            return contact.urlAddresses.contains { lv in
                LinkedInURL.isLinkedIn(lv.value) && LinkedInURL.sameProfile(lv.value, needle)
            }
        }.map { ContactID(contact: $0) }
    }

    /// Single package entry point for matching a parsed LinkedIn profile to an
    /// existing contact. Runs the tiers in precision order and returns the FIRST
    /// non-empty tier (the app owns disambiguation when a tier returns several):
    ///   1. LinkedIn URL (profileUrl / sourceUrl) — most precise
    ///   2. any parsed email
    ///   3. display name (fullName)
    /// Returns an empty array when nothing matches.
    public func matchLinkedIn(profile: LinkedInProfile) -> [ContactID] {
        // 1. LinkedIn URL — try the contact-info profile URL, then the page URL.
        for url in [profile.contactInfo?.profileUrl, profile.sourceUrl].compactMap({ $0 }) {
            let hits = contactIDs(matchingLinkedInURL: url)
            if !hits.isEmpty { return hits }
        }
        // 2. Email — any parsed email.
        for email in profile.contactInfo?.emails ?? [] {
            let hits = contactIDs(matchingEmail: email)
            if !hits.isEmpty { return hits }
        }
        // 3. Display name.
        if let name = profile.fullName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let hits = contactIDs(named: name)
            if !hits.isEmpty { return hits }
        }
        return []
    }

    /// Cached contacts that reference the contact identified by `id` through a
    /// name-only `CNContactRelation`, addressed by `ContactID`. Self is excluded
    /// by EFFECTIVE identity (`guessWhoID ?? localID`) — never by raw `localID` —
    /// so a contact that relates to its own name doesn't appear in its own
    /// reverse-relation list.
    public func contactsReferencing(id: ContactID) -> [(id: ContactID, label: String)] {
        // ContactID is identity-only, so resolve it to its cached Contact (O(1)
        // index hit) to read the names we match relations against.
        guard let target = contact(id: id) else { return [] }
        let needles = relationNames(for: target)
        guard !needles.isEmpty else { return [] }
        return contacts.flatMap { other -> [(id: ContactID, label: String)] in
            let otherID = ContactID(contact: other)
            guard otherID.effectiveID != id.effectiveID else { return [] }
            return other.contactRelations.compactMap { relation in
                let name = relation.value.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return needles.contains(name) ? (id: otherID, label: relation.label) : nil
            }
        }
    }

    public var people: [Contact] {
        filtered(matching: peopleSearch, where: {
            $0.contactType == .person && matchesLinkFilter(peopleFilter, contact: $0)
        })
    }

    public var organizations: [Contact] {
        filtered(matching: organizationsSearch, where: {
            $0.contactType == .organization && matchesLinkFilter(organizationsFilter, contact: $0)
        })
    }

    private func matchesLinkFilter(_ filter: LinkFilter, contact: Contact) -> Bool {
        switch filter {
        case .all:
            return true
        case .linked:
            guard let guessWhoID = ContactID(contact: contact).guessWhoID else { return false }
            return linkedContactIDs.contains(SidecarKey(kind: .contact, id: guessWhoID).id)
        }
    }

    /// Number of live links touching `contact` (any far-endpoint kind), for the
    /// "N links" list badge. Zero for an unreconciled contact (no GuessWho UUID)
    /// or one with no links; callers hide the badge on zero. Keyed the same way
    /// as `matchesLinkFilter`'s Linked case so the badge and the filter agree.
    public func linkCount(for contact: Contact) -> Int {
        guard let guessWhoID = ContactID(contact: contact).guessWhoID else { return 0 }
        return linkCountsByID[SidecarKey(kind: .contact, id: guessWhoID).id] ?? 0
    }

    public var peopleSections: [(String, [Contact])] { sectioned(people) }
    public var organizationsSections: [(String, [Contact])] { sectioned(organizations) }

    /// Test seam: the People sections computed against an INJECTED `now` so the
    /// relative-time bucketing of a time `sortOrder` is deterministic. The
    /// public `peopleSections` is this with `now = Date()`. Not for app use —
    /// the bucket boundaries should always be "now" in production.
    func peopleSections(now: Date) -> [(String, [Contact])] { sectioned(people, now: now) }

    /// Transitional compatibility lookup. Duplicate display names collapse to
    /// the last cached contact; new callers should use `contacts(named:)`. Also
    /// finds an organization by the person name on its card, unless a contact is
    /// actually called that, so a relation naming that person still resolves.
    public func lookupByDisplayName() -> [String: Contact] {
        var map: [String: Contact] = [:]
        for contact in contacts where contact.isNamedByOrganization {
            let key = contact.personName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            map[key] = contact
        }
        for contact in contacts {
            let key = contact.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            map[key] = contact
        }
        return map
    }

    /// Returns every cached contact whose display name matches `displayName`.
    /// Unlike the legacy `lookupByDisplayName()`, this preserves ambiguity.
    public func contacts(named displayName: String) -> [Contact] {
        let needle = displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return contacts.filter {
            $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle
        }
    }

    public func contactsReferencing(contact: Contact) -> [(contact: Contact, label: String)] {
        let needles = relationNames(for: contact)
        guard !needles.isEmpty else { return [] }
        return contacts.flatMap { other in
            guard other.localID != contact.localID else {
                return [(contact: Contact, label: String)]()
            }
            return other.contactRelations.compactMap { relation in
                let name = relation.value.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return needles.contains(name) ? (contact: other, label: relation.label) : nil
            }
        }
    }

    /// The normalized names a relation can use to point at `contact`: its display
    /// name, plus the person name on an organization's card unless a contact is
    /// actually called that (the same priority as `lookupByDisplayName()`).
    private func relationNames(for contact: Contact) -> Set<String> {
        var names: Set<String> = []
        let displayName = contact.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !displayName.isEmpty { names.insert(displayName) }
        let personName = contact.personName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if contact.isNamedByOrganization, !personName.isEmpty, contacts(named: personName).isEmpty {
            names.insert(personName)
        }
        return names
    }

    /// The cached organization record (`contactType == .organization`) whose
    /// display name matches `name` (trimmed, case-insensitive). This is the
    /// INFERRED person→organization association — a person's Contacts
    /// "company" string pointing at an organization record by name; no
    /// sidecar link is involved. Ambiguity (several organizations sharing
    /// the name) resolves to the first in cache order, mirroring the
    /// relation-row lookup. nil when `name` is blank or nothing matches.
    public func organizationContact(named name: String) -> Contact? {
        let needle = normalizedOrgKey(name)
        guard !needle.isEmpty else { return nil }
        return contacts.first { other in
            other.contactType == .organization &&
                normalizedOrgKey(other.displayName) == needle
        }
    }

    /// People whose Contacts "company" field matches `organization`'s display
    /// name (trimmed, case-insensitive) — the inverse of
    /// `organizationContact(named:)`. Inferred association only (no sidecar
    /// link), people only, sorted by display name.
    public func contactsAssociated(with organization: Contact) -> [Contact] {
        contactsAssociated(withOrganizationNamed: organization.displayName)
    }

    /// People whose Contacts "company" field matches `name` (trimmed,
    /// case-insensitive) — the name-based core of `contactsAssociated(with:)`.
    /// A phantom organization (no record) has only a name, so it associates its
    /// people through this overload; the `Contact` overload delegates here with
    /// the organization's display name. Inferred association only (no sidecar
    /// link), people only, sorted by display name.
    public func contactsAssociated(withOrganizationNamed name: String) -> [Contact] {
        contactsAssociated(withOrganizationNamed: name, among: contacts)
    }

    private func contactsAssociated(withOrganizationNamed name: String, among source: [Contact]) -> [Contact] {
        let needle = normalizedOrgKey(name)
        guard !needle.isEmpty else { return [] }
        return source
            .filter { person in
                person.contactType == .person &&
                    normalizedOrgKey(person.organizationName) == needle
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// The distinct department names carried by the people associated with
    /// `organization` (see `contactsAssociated(with:)`). Trimmed; blank
    /// departments excluded; de-duplicated case-insensitively (the first-seen
    /// display form wins); sorted A–Z. Empty when the organization has no
    /// associated people or none of them names a department.
    public func departments(in organization: Contact) -> [String] {
        departments(inOrganizationNamed: organization.displayName)
    }

    /// The distinct department names carried by the people associated with the
    /// organization NAMED `name` (see `contactsAssociated(withOrganizationNamed:)`).
    /// The name-based core of `departments(in:)`, so a phantom organization can
    /// list its departments too. Same de-dup + sort contract.
    public func departments(inOrganizationNamed name: String) -> [String] {
        departments(inOrganizationNamed: name, among: contacts)
    }

    private func departments(inOrganizationNamed name: String, among source: [Contact]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for person in contactsAssociated(withOrganizationNamed: name, among: source) {
            let name = person.departmentName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
            result.append(name)
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The people associated with `organization` (see
    /// `contactsAssociated(with:)`) whose Contacts "department" field matches
    /// `department` (trimmed, case-insensitive). A subset of
    /// `contactsAssociated(with:)`, sorted by display name.
    public func contactsAssociated(with organization: Contact, inDepartment department: String) -> [Contact] {
        let needle = department.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return contactsAssociated(with: organization).filter { person in
            person.departmentName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == needle
        }
    }

    /// Renames a department across the organization's people: every person
    /// associated with `organization` (see `contactsAssociated(with:)`) whose
    /// Contacts "department" field currently matches `oldName` (trimmed,
    /// case-insensitive) has that field rewritten to `newName` (trimmed). Each
    /// matching Contacts record is re-fetched fresh (see `editableContact(id:)`
    /// for why the fresh path beats the bulk cache right after a write), edited,
    /// and saved; the edited records are then refreshed into the cache in ONE
    /// commit and a single reload is posted. Returns the number of records
    /// updated.
    ///
    /// `newName` is trimmed and, when blank, the rename is a no-op returning 0 —
    /// callers should still disable their Save affordance on an empty field, but
    /// this keeps the invariant "a department never becomes nameless" at the
    /// package boundary too. A write that throws (e.g. Contacts authorization
    /// denied) propagates; records saved before the failure keep their new name.
    @discardableResult
    public func renameDepartment(from oldName: String, to newName: String, in organization: Contact) async throws -> Int {
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty else { return 0 }
        let matches = contactsAssociated(with: organization, inDepartment: oldName)
        guard !matches.isEmpty else { return 0 }

        var editedLocalIDs: [String] = []
        for match in matches {
            // Fetch fresh for a reliable record; skip a record that vanished
            // between the cache read and the write.
            guard var fresh = try await contactsStore.fetch(localID: match.localID) else { continue }
            fresh.departmentName = trimmedNew
            Self.saveLog.notice("contact save requested", metadata: [
                "op": "renameDepartment", "localID": .string(fresh.localID),
            ])
            try await contactsStore.save(fresh)
            editedLocalIDs.append(fresh.localID)
        }

        // The member saves succeeded, so re-key any department favorite on this
        // organization from `oldName` to `newName`. Without this the favorite
        // would go "Unavailable" the instant the department it names no longer
        // exists. Only a reconciled organization can own a department favorite,
        // so an org with no GuessWho UUID has nothing to re-key.
        //
        // Collision: when BOTH `oldName` and `newName` were favorited, the rewrite
        // would otherwise leave two favorites sharing the new key. They MERGE into
        // one — the earliest participating slot survives, keeping its `addedAt`;
        // every other participant is dropped, so `Favorites.json` never holds a
        // duplicate `(kind, id)`. The normal no-collision path is the single-
        // participant case: the renamed favorite keeps its slot and `addedAt`
        // exactly.
        if let favorites, let orgUUID = organization.contactID.guessWhoID {
            let canonicalOrg = orgUUID.lowercased()
            do {
                let stored = try favorites.loadAll()
                // Canonical (lowercased) id the survivor will carry, as the store
                // persists it.
                let targetID = Favorite(
                    kind: .department,
                    id: DepartmentFavoriteKey(
                        organizationGuessWhoID: canonicalOrg, department: trimmedNew).favoriteID,
                    addedAt: Date()).id

                func thisOrgDepartmentKey(_ favorite: Favorite) -> DepartmentFavoriteKey? {
                    guard favorite.kind == .department,
                          let key = DepartmentFavoriteKey(favoriteID: favorite.id),
                          key.organizationGuessWhoID == canonicalOrg
                    else { return nil }
                    return key
                }

                // Only re-key when the OLD department was actually favorited; a
                // rename onto an already-favorited sibling must not disturb that
                // sibling on its own.
                let renamesAnOldFavorite = stored.contains {
                    thisOrgDepartmentKey($0)?.matches(department: oldName) ?? false
                }
                if renamesAnOldFavorite {
                    // Every slot that would carry `targetID` after the rewrite: the
                    // old-name favorites being renamed, plus any favorite already
                    // at the target id.
                    let mergeIndices = stored.indices.filter { index in
                        guard let key = thisOrgDepartmentKey(stored[index]) else { return false }
                        return key.matches(department: oldName) || stored[index].id == targetID
                    }
                    let survivor = mergeIndices.first
                    let removals = Set(mergeIndices.dropFirst())
                    var rebuilt: [Favorite] = []
                    rebuilt.reserveCapacity(stored.count - removals.count)
                    for (index, favorite) in stored.enumerated() {
                        if index == survivor {
                            rebuilt.append(Favorite(
                                kind: .department, id: targetID, addedAt: favorite.addedAt))
                        } else if removals.contains(index) {
                            continue
                        } else {
                            rebuilt.append(favorite)
                        }
                    }
                    if rebuilt != stored { try favorites.setAll(rebuilt) }
                }
            } catch {
                recordFailure("department favorite re-key failed", error)
            }
        }

        // Refresh every edited record into one working copy so the indexes
        // rebuild exactly once, then post a single reload — after the rename
        // itself, so a view showing the department by name follows it first.
        var working = contacts
        for localID in editedLocalIDs {
            await refetch(localID: localID, into: &working)
        }
        setContacts(working)
        if !editedLocalIDs.isEmpty {
            notificationCenter.post(
                name: .contactsRepositoryDepartmentDidRename,
                object: self,
                userInfo: [
                    ContactsRepositoryDepartmentDidRenameKey.organizationID: organization.contactID,
                    ContactsRepositoryDepartmentDidRenameKey.oldName: oldName,
                    ContactsRepositoryDepartmentDidRenameKey.newName: trimmedNew,
                ]
            )
        }
        postDidReload()
        return editedLocalIDs.count
    }

    /// Re-read one Contacts record and reconcile it into the cache.
    package func refreshContact(localID: String) async {
        await applyRefresh(localID: localID)
        postDidReload()
    }

    /// Remove a just-deleted record from the in-memory cache.
    package func removeContact(localID: String) {
        var updated = contacts
        updated.removeAll { $0.localID == localID }
        setContacts(updated)
        postDidReload()
    }

    private func postDidReload(
        contactDataChanged: Bool = true,
        mailActivityIdentityMinted: Bool = false,
        mailActivityIdentityMintedFromContactRevision: Int? = nil,
        mailActivityIdentityMintedToContactRevision: Int? = nil,
        mailContactProjectionChanged: Bool = true
    ) {
        // Routed through the injected center (defaults to `.default`, so the
        // app's list controllers still observe it). Outbound reload and inbound
        // change observer share one center, so a test on a fresh center sees only
        // its own repository's reload. `object: self` already scopes this signal
        // per-repository; the injected center is what isolates the inbound
        // `object: nil` change observer (see init).
        //
        // `contactDataChanged: false` marks a presentation-only post (sort
        // flip, timestamp stamp, groups refresh) so data-keyed caches — the
        // app's decoded-photo cache in particular — can skip a wholesale
        // invalidation. Defaults to `true`: any site that isn't POSITIVE the
        // records are untouched must let consumers invalidate.
        var userInfo: [String: Any] = [
            ContactsRepositoryDidReloadKey.contactDataChanged: contactDataChanged,
            ContactsRepositoryDidReloadKey.mailContactProjectionChanged:
                mailContactProjectionChanged,
        ]
        if mailActivityIdentityMinted {
            userInfo[ContactsRepositoryDidReloadKey.mailActivityIdentityMinted] = true
        }
        if let mailActivityIdentityMintedFromContactRevision {
            userInfo[ContactsRepositoryDidReloadKey.mailActivityIdentityMintedFromContactRevision] =
                mailActivityIdentityMintedFromContactRevision
        }
        if let mailActivityIdentityMintedToContactRevision {
            userInfo[ContactsRepositoryDidReloadKey.mailActivityIdentityMintedToContactRevision] =
                mailActivityIdentityMintedToContactRevision
        }
        notificationCenter.post(
            name: .contactsRepositoryDidReload,
            object: self,
            userInfo: userInfo
        )
    }

    /// The SINGLE funnel for every `contacts` mutation. Reassigns the array
    /// (preserving `@Observable` tracking) and rebuilds all three point-lookup
    /// indexes from the new array so they can never drift from it. Incremental
    /// sites (refresh / remove / delta-apply) mutate a local copy and call this
    /// once; a wholesale rebuild at v1 address-book scale is cheap and rules out
    /// patch-drift bugs — including the reconciliation re-key, which is automatic
    /// here because the new array yields the new effective-id key and never
    /// reproduces the stale one.
    private func setContacts(_ newValue: [Contact]) {
        contacts = newValue
        contactDataRevision &+= 1

        var byLocalID: [String: Contact] = [:]
        var byGuessWhoID: [String: String] = [:]
        var byEmail: [String: [Contact]] = [:]
        byLocalID.reserveCapacity(newValue.count)
        // byGuessWhoID intentionally omits reserveCapacity: it holds only
        // RECONCILED contacts (a subset of newValue), so newValue.count over-
        // reserves. byEmail likewise omits it: its key count is the number of
        // DISTINCT email addresses across the book, not the contact count.
        for contact in newValue {
            byLocalID[contact.localID] = contact
            // Pointer entry for RECONCILED contacts only — guessWhoID → localID
            // (canonical lowercase off `ContactID`). Last-writer-wins on a
            // duplicate guessWhoID: if two cached contacts momentarily share one,
            // the later in the array overwrites the pointer. This happens ONLY
            // inside the transient, un-collapsed duplicate-guessWhoID window that
            // reconciliation owns and resolves onto one canonical id; consistent
            // resolution there is what the list VCs' `effectiveID` dedup guard
            // relies on to render one stable row. The rebuild-from-scratch also
            // drops stale pointers automatically (delete, Case-D retire, etc. —
            // no targeted eviction).
            if let gw = ContactID(contact: contact).guessWhoID {
                byGuessWhoID[gw] = contact.localID
            }
            // Index under each DISTINCT email key the contact carries. A contact
            // listing the same address under two labels must still appear only
            // once per key — matching the old `contacts.compactMap` semantics
            // where a per-contact `.contains` yielded one row, not one per label.
            var seenKeys: Set<String> = []
            for email in contact.emailAddresses {
                let key = email.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty, seenKeys.insert(key).inserted else { continue }
                byEmail[key, default: []].append(contact)
            }
        }
        contactsByLocalID = byLocalID
        guessWhoIDToLocalID = byGuessWhoID
        contactsByEmail = byEmail
    }

    @discardableResult
    private func applyRefresh(localID: String) async -> (before: Int, after: Int) {
        let fetched: Result<Contact?, Error>
        do {
            fetched = .success(try await contactsStore.fetch(localID: localID))
        } catch {
            fetched = .failure(error)
        }

        // Start from the latest cache only AFTER the suspending Contacts fetch.
        // A reload that landed while the fetch was in flight is therefore kept,
        // rather than overwritten by a working copy captured before the await.
        var updated = contacts
        switch fetched {
        case .success(let fresh):
            if let fresh {
                if let index = updated.firstIndex(where: { $0.localID == localID }) {
                    updated[index] = fresh
                } else {
                    updated.append(fresh)
                }
            } else {
                updated.removeAll { $0.localID == localID }
            }
            lastError = nil
        case .failure(let error):
            recordFailure("Failed to refresh contact", error)
        }

        // Capture provenance immediately around the synchronous cache commit.
        let before = contactDataRevision
        setContacts(updated)
        return (before, contactDataRevision)
    }

    /// Re-reads ONE Contacts record and applies the result to `working` WITHOUT
    /// committing (no `setContacts`). Splitting fetch from commit lets the batch
    /// `apply(_:)` path apply many changes to one local copy and rebuild the
    /// indexes exactly once. A successful fetch replaces/inserts the fresh record
    /// (or removes it when the store reports it gone); a thrown re-read leaves the
    /// prior cached projection in place — the error is isolated to this one
    /// `localID`, never aborting a batch or leaving indexes half-built.
    private func refetch(localID: String, into working: inout ContactWorkingSet) async {
        do {
            if let fresh = try await contactsStore.fetch(localID: localID) {
                working.upsert(fresh, at: localID)
            } else {
                working.remove(localID: localID)
            }
            lastError = nil
        } catch {
            // Same isolation as the array form below.
            recordFailure("Contact fetch failed", error)
        }
    }

    private func refetch(localID: String, into working: inout [Contact]) async {
        do {
            let fresh = try await contactsStore.fetch(localID: localID)
            if let fresh {
                if let index = working.firstIndex(where: { $0.localID == localID }) {
                    working[index] = fresh
                } else {
                    working.append(fresh)
                }
            } else {
                working.removeAll { $0.localID == localID }
            }
            lastError = nil
        } catch {
            // A failed individual re-read cannot establish whether the record
            // changed or disappeared, so retain the prior cached projection.
            recordFailure("Contact fetch failed", error)
        }
    }

    @objc
    private nonisolated func contactsDidChange(_ note: Notification) {
        let changeSet = note.userInfo?[GuessWhoContactsDidChangeKey.changeSet] as? ContactChangeSet
        let requiresFullReload = note.userInfo?[GuessWhoContactsDidChangeKey.requiresFullReload] as? Bool ?? false
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Contacts changed underneath. The change set delivered here names
            // contact records (`.updated` / `.deleted`) and carries nothing about
            // group membership, so whether membership moved cannot be known from
            // here; a member list has to assume it may have.
            self.groupMembershipRevision &+= 1
            if requiresFullReload {
                // No delta names what changed, so no seed photo is known good.
                self.wipeListThumbnails(reason: "history-reset-while-running")
                await self.reload()
            } else if let changeSet {
                await self.apply(changeSet)
            }
        }
    }

    /// `@objc` trampoline for `.guessWhoSidecarsDidChange` (posted by
    /// `SidecarFileWatcher`). `nonisolated` per the selector-delivery
    /// convention; hops to the main actor and debounces there.
    @objc
    private nonisolated func sidecarsDidChange(_ note: Notification) {
        let changeSet = note.guessWhoSidecarChangeSet
        Task { @MainActor [weak self] in
            self?.scheduleSidecarRefresh(changeSet)
        }
    }

    /// The pending debounced sidecar refresh, if any. Replaced (and the prior
    /// one cancelled) on every notification so only the trailing edge fires —
    /// the same shape as the app's `EventsRepository` reload debounce.
    private var pendingSidecarRefresh: Task<Void, Never>?
    private var pendingSidecarChangeSet: SidecarChangeSet?
    /// Scoped keys currently being read. A newer scoped refresh inherits this
    /// set because advancing the generation guarantees the old result is thrown
    /// away; without the handoff, disjoint changes can be lost between tasks.
    private var inFlightSidecarChangeSet: (generation: Int, value: SidecarChangeSet)?
    private static let sidecarRefreshDebounce: Duration = .milliseconds(300)

    /// The sidecar kinds whose scoped changes can move the contacts projection.
    /// A watcher delivery is global and routinely names kinds this repository
    /// does not project (an event/guide/place edit): a scoped change naming NONE
    /// of these is irrelevant and must not mint a generation or cancel a
    /// pending/in-flight refresh it cannot affect. `.contact` and `.link` drive
    /// the scoped projection reads; `.group` (a group-identity record) has no
    /// scoped projection: it resolves the named identities and escalates to the
    /// full sidecar-derived refresh in `refreshFromSidecarChange`. `.groupFolder`
    /// feeds only the group hierarchy, which is re-read without touching any
    /// contact-derived cache. A coarse kind-directory delivery has nil
    /// keys but known `changedKinds`; only globally unknown kinds are always
    /// relevant. Mirrors `EventsRepository.handledKinds`.
    private static let handledSidecarKinds: Set<SidecarKind> = [.contact, .link, .group, .groupFolder]

    /// Monotonic token advanced whenever a new refresh is SCHEDULED — every
    /// `scheduleSidecarRefresh(_:)` call AND every `reload()` — so scheduling a
    /// refresh immediately invalidates every older in-flight one. The scheduling
    /// operation captures the new value; a running projection refresh (including
    /// the projection half of `reload()`) re-checks it before consuming pending
    /// keys and before every post-async mutation or presentation-only post. If a
    /// newer refresh has since been scheduled, the stale projection applies
    /// nothing and posts nothing. The independent Contacts fetch/completion uses
    /// `contactReloadGeneration` below because a projection refresh cannot
    /// replace it. `reload()` also clears pending work it subsumes, so full and
    /// scoped projection reads cannot clobber each other in either order.
    @ObservationIgnored private var refreshGeneration = 0 {
        didSet {
            // The reload that started the pending early walk no longer owns
            // the projection, so nothing will use that walk; stop it.
            if let walk = pendingEarlyWalk {
                walk.report.earlyWalk = walk.stop.stop() ? "stopped" : "superseded"
            }
            pendingEarlyWalk = nil
        }
    }

    /// Direct Contacts reload ownership, deliberately separate from
    /// `refreshGeneration`: sidecar work can supersede projection reads but can
    /// never replace the Contacts fetch or its `contactDataChanged: true` post.
    /// This prevents an initial watcher gather from swallowing the cold-launch
    /// notification that restored-contact resolution waits for.
    @ObservationIgnored private var contactReloadGeneration = 0

    private func scheduleSidecarRefresh(_ changeSet: SidecarChangeSet) {
        // FIX D: drop a scoped change that names no kind this repository projects
        // BEFORE any merge, generation bump, or cancellation — an irrelevant
        // delivery (an event/guide/place-only edit, or an explicitly empty set)
        // must not supersede and strand a useful pending/in-flight reload it
        // cannot affect. Mirrors `EventsRepository.scheduleDebouncedReload`.
        // A known coarse kind remains safely droppable by repositories that do
        // not project it. Only nil kinds are globally unknown/full scope.
        if let kinds = changeSet.changedKinds,
           kinds.isDisjoint(with: Self.handledSidecarKinds) {
            return
        }
        if pendingSidecarRefresh == nil {
            pendingSidecarChangeSet = inFlightSidecarChangeSet?.value.merging(changeSet) ?? changeSet
        } else {
            pendingSidecarChangeSet = (pendingSidecarChangeSet ?? .fullRefresh)
                .merging(changeSet)
        }
        // Advance the token at SCHEDULE time: this newly queued change is now
        // the freshest intent, so any in-flight `reload()` and any earlier
        // debounced task that captured an older value is immediately superseded.
        refreshGeneration &+= 1
        let generation = refreshGeneration
        pendingSidecarRefresh?.cancel()
        pendingSidecarRefresh = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.sidecarRefreshDebounce)
            } catch {
                return   // superseded by a newer notification
            }
            guard let self else { return }
            // Only the latest-scheduled task drains the merged pending set. A
            // newer schedule (or a `reload()`) advanced the token; an earlier
            // task that raced past its cancelled sleep sees the mismatch here
            // and bows out without double-consuming or refreshing. The pending
            // set is left for whichever operation now owns the token.
            guard generation == self.refreshGeneration else { return }
            let coalescedChangeSet = self.pendingSidecarChangeSet ?? .fullRefresh
            self.pendingSidecarChangeSet = nil
            self.pendingSidecarRefresh = nil
            self.inFlightSidecarChangeSet = (generation, coalescedChangeSet)
            await self.refreshFromSidecarChange(coalescedChangeSet, generation: generation)
            if self.inFlightSidecarChangeSet?.generation == generation {
                self.inFlightSidecarChangeSet = nil
            }
        }
    }

    /// Sidecar files changed on disk; Contacts.app records are untouched by
    /// definition. So: NO `fetchAll` — refresh only the sidecar-derived
    /// projection (the bulk timestamp cache that drives time-ordered sorts
    /// and bucket sections) and post a presentation-only reload
    /// (`contactDataChanged: false`, so the app's decoded-photo cache
    /// survives). A delivery naming exact `.contact` keys also posts
    /// `.contactsRepositoryMailActivityDidChange` and
    /// `.contactsRepositoryHighlightedEmailsDidChange` for the contacts the
    /// cache resolves; a coarse delivery names no contact and posts only the
    /// reload.
    ///
    /// READ-ONLY over sidecars, with ONE bounded exception. A write from this
    /// path makes the watcher post again, so an unconditional write would loop.
    /// The exception is group-identity resolution for a delivery that may name
    /// a `.group` sidecar: a peer device's identity arrives with no pin for
    /// this device, and resolving it writes this device's pin. At most two
    /// writes per identity per pass: a prune of this device's dead pin, then
    /// the adopting pin when a same-name group is live. They settle instead of
    /// looping: the echo of an adopting pin re-resolves through the now-live
    /// pin, which `resolveGroupIdentity` returns before any write; the echo of
    /// a prune with no group to adopt finds no pin and no name match, and
    /// writes nothing; and `writeGroupIdentity` skips a record that equals
    /// what is on disk. The pass never refreshes fingerprints, so an
    /// already-pinned identity costs one sidecar read and no Contacts fetch.
    ///
    /// Photo consumers are told (`postDidReload()`, `contactDataChanged: true`)
    /// only when a photo they loaded went stale; see `stalePhotoPointers(in:projection:)`.
    /// A delivery naming exact keys reads those of them that are loaded, off the
    /// main actor, before anything else. A coarse delivery that may name a contact
    /// checks every loaded photo against the corpus walk the full refresh already
    /// does, so it reads no contact twice.
    private func refreshFromSidecarChange(_ changeSet: SidecarChangeSet, generation: Int) async {
        // Only a changed photo pointer invalidates photo consumers; notes and timestamps
        // keep their existing presentation-only refresh behavior.
        var changedPhotoKeys: Set<SidecarKey> = []
        defer {
            // Dropped only when the post fires: a superseded pass skips it, and the
            // pass that replaced it still needs to find these changes. A consumer
            // that reloads adds its entry back, so one off screen stops invalidating.
            if !changedPhotoKeys.isEmpty, generation == refreshGeneration {
                for key in changedPhotoKeys { loadedPhotoPointers[key] = nil }
                postDidReload()
            }
        }

        guard let changedKeys = changeSet.changedKeys else {
            // No exact keys. Known kinds that exclude `.group` cannot carry an
            // identity; a coarse `.group` directory item or a globally unknown
            // batch (nil kinds) can, and names no key to scope to. The same
            // reasoning covers `.groupFolder` and the hierarchy.
            let kinds = changeSet.changedKinds
            if kinds == [.groupFolder] {
                // Only folders changed: no contact projection to re-read, and no
                // photo can have moved.
                await refreshGroupHierarchyOnly(generation: generation)
                return
            }
            let pass: GroupIdentityPass
            if kinds?.contains(.group) ?? true {
                pass = .resolveAll
            } else if kinds?.contains(.groupFolder) ?? true {
                pass = .hierarchyOnly
            } else {
                pass = .none
            }
            let projection = await performFullSidecarProjectionRefresh(
                generation: generation, groupIdentities: pass)
            // A superseded pass posts nothing, so it skips the check too; the newer
            // pass finds the same changes. Kinds that exclude `.contact` check nothing.
            guard generation == refreshGeneration else { return }
            changedPhotoKeys = await stalePhotoPointers(in: changeSet, projection: projection?.photoCells)
            return
        }

        changedPhotoKeys = await stalePhotoPointers(in: changeSet, projection: nil)

        let contactKeys = Set(changedKeys.filter { $0.kind == .contact })
        let linksChanged = changedKeys.contains { $0.kind == .link }
        // FIX D: among the kinds with no scoped projection on this path, ONLY
        // `.group` (a group-identity record, which feeds group resolution)
        // affects the contacts projection, so it alone escalates to the full
        // sidecar-derived refresh — which subsumes any `.contact` / `.link`
        // keys present alongside it. Every OTHER unscopable kind (`.guide`,
        // `.place`, `.event`, a future kind) projects nothing here; a set
        // naming only such kinds is dropped below as a relevance no-op,
        // mirroring `EventsRepository`. This is unlike the earlier FIX 4, which
        // escalated ANY unscopable kind to a full refresh.
        let groupChanged = changedKeys.contains { $0.kind == .group }
        // `.groupFolder` feeds the group hierarchy only — never the contacts
        // projection — so it re-reads the hierarchy and nothing else.
        let folderChanged = changedKeys.contains { $0.kind == .groupFolder }

        // Relevance filter: a scoped set naming none of `.contact` / `.link` /
        // `.group` / `.groupFolder` (an event/guide/place-only delivery) moves
        // nothing this repository projects, so do zero scan work and post
        // nothing. Normally
        // unreachable — `scheduleSidecarRefresh` drops such a delivery before it
        // can mint a generation — but stay safe if one ever coalesces through:
        // settle any loading state an aborted older reload left set, rather than
        // strand it.
        guard !contactKeys.isEmpty || linksChanged || groupChanged || folderChanged else {
            if generation == refreshGeneration { isLoading = false }
            return
        }

        // A `.group` change (possibly mixed with `.contact` / `.link`) has no
        // scoped projection; the full sidecar-derived refresh subsumes any
        // scopable keys alongside it and posts on its own. The named identities
        // resolve first, so the reload it posts already sees a peer device's
        // newly arrived identity as this device's live group.
        // (`refreshAllGroupIdentities` orders the pass by identity UUID itself.)
        if groupChanged {
            let groupKeys = Array(changedKeys.filter { $0.kind == .group })
            await performFullSidecarProjectionRefresh(
                generation: generation,
                groupIdentities: .resolve(keys: groupKeys))
            // The exact contact keys still name the contacts whose mail
            // activity or highlighted emails may have moved; a superseded
            // pass leaves them to the newer refresh, which inherits them.
            guard generation == refreshGeneration else { return }
            postContactCellsDidChange(forContactKeys: contactKeys)
            return
        }

        // FIX C: re-check the generation after the scoped timestamp scan and
        // before issuing the link scan, so a newer refresh that superseded us
        // mid-walk stops the remaining work. The link scan itself now derives
        // endpoint membership and counts together from one read per link.
        if !contactKeys.isEmpty {
            await refreshTimestampCache(for: contactKeys, generation: generation)
            guard generation == refreshGeneration else { return }
        }
        if linksChanged {
            // Link deletions do not carry their former endpoints, so the
            // combined link-derived projection retains its full-link-scan
            // fallback.
            await refreshLinkProjection(generation: generation)
            guard generation == refreshGeneration else { return }
        }
        if folderChanged {
            await reloadGroupHierarchy()
            guard generation == refreshGeneration else { return }
        }
        isLoading = false
        postDidReload(contactDataChanged: false, mailContactProjectionChanged: folderChanged)
        // Exact remote contact keys: tell an open detail showing mail activity
        // or highlighted emails without making it wait on (or re-read for)
        // the global reload.
        postContactCellsDidChange(forContactKeys: contactKeys)
    }

    /// The loaded entries `changeSet` makes stale. The main actor only takes the
    /// snapshot; every read, and the comparison, runs detached.
    ///
    /// With `projection` (a coarse delivery's corpus walk), each contact's current
    /// photo cell comes from it, so no contact is read again; only an entry whose
    /// file was missing checks whether the file has arrived. Without it (exact keys,
    /// or a walk that failed as a whole) each entry's contact is read on its own.
    /// The caller clears the entries and posts, and only while it still owns the
    /// generation.
    private func stalePhotoPointers(
        in changeSet: SidecarChangeSet,
        projection: GuessWhoSync.ContactPhotoCellProjection?
    ) async -> Set<SidecarKey> {
        guard let sync else { return [] }
        let entries = loadedPhotoPointers(in: changeSet)
        guard !entries.isEmpty else { return [] }
        let log = Self.photoLog
        return await Task.detached(priority: .userInitiated) {
            Self.stalePhotoEntries(
                entries,
                log: log,
                current: { key in
                    if let projection { return try projection.cell(at: key) }
                    return try sync.currentContactPhotoCell(at: key)
                },
                hasFile: { key, blobID in try sync.hasContactPhotoFile(at: key, blobID: blobID) }
            )
        }.value
    }

    /// The loaded entries `changeSet` could have made stale: the ones it names, or
    /// every one when it names no key. None when its kinds exclude `.contact`.
    private func loadedPhotoPointers(in changeSet: SidecarChangeSet) -> [SidecarKey: LoadedPhotoPointer] {
        if let kinds = changeSet.changedKinds, !kinds.contains(.contact) { return [:] }
        guard let keys = changeSet.changedKeys else { return loadedPhotoPointers }
        return loadedPhotoPointers.filter { keys.contains($0.key) }
    }

    /// The entries that no longer match their contact's current photo cell: a new
    /// pointer, a new `modifiedAt`, a removed photo, or a missing file that has
    /// arrived. `current` throws when the contact couldn't be read, which counts as
    /// stale: a failed read must not certify a cached image as current. Both
    /// closures may do file I/O, so this never runs on the main actor.
    nonisolated private static func stalePhotoEntries(
        _ entries: [SidecarKey: LoadedPhotoPointer],
        log: Logger,
        current: (SidecarKey) throws -> CurrentContactPhotoCell?,
        hasFile: (SidecarKey, String) throws -> Bool
    ) -> Set<SidecarKey> {
        var stale: Set<SidecarKey> = []
        for (key, previous) in entries {
            do {
                let cell = try current(key)
                if cell?.pointer.jsonValue ?? .null != previous.pointer || cell?.modifiedAt != previous.modifiedAt {
                    stale.insert(key)
                } else if previous.fileMissing, let cell, try hasFile(key, cell.pointer.blobId) {
                    stale.insert(key)
                }
            } catch {
                log.error("photo cell read failed, treating the loaded photo as stale",
                          metadata: error.logMetadata(["id": .string(key.id)]))
                stale.insert(key)
            }
        }
        return stale
    }

    /// A delivery that can only have changed folders: re-read the hierarchy and
    /// post, leaving every contact-derived cache alone.
    private func refreshGroupHierarchyOnly(generation: Int) async {
        await reloadGroupHierarchy()
        guard generation == refreshGeneration else { return }
        isLoading = false
        postDidReload(contactDataChanged: false, mailContactProjectionChanged: false)
    }

    /// How much group-identity work one sidecar projection refresh performs.
    private enum GroupIdentityPass: Equatable {
        /// No `.group` sidecar can have changed (e.g. a coarse `.contact`
        /// delivery): touch no identity.
        case none
        /// No `.group` sidecar can have changed but a `.groupFolder` may have:
        /// touch no identity, and re-read the group hierarchy.
        case hierarchyOnly
        /// Watcher delivery naming exact `.group` keys: resolve just those.
        case resolve(keys: [SidecarKey])
        /// Watcher delivery whose scope may include `.group` but names no key
        /// (a coarse kind-directory item, or a globally unknown batch): resolve
        /// every stored identity.
        case resolveAll
        /// Contact reload: resolve every identity AND refresh its fingerprint,
        /// now that the contact -> GuessWho-ID cache is full.
        case resolveAndRefreshAll
    }

    /// The full sidecar-derived projection refresh: re-read the bulk timestamp
    /// cache, the linked-endpoint set, and the link counts in one fused engine
    /// pass, then post a presentation-only reload. Shared by globally unknown
    /// and coarse relevant-kind deliveries (`changedKeys == nil`) and the
    /// `.group`-change fallback (FIX D). The cache replace and post are gated on
    /// `generation`, so a newer refresh that began meanwhile is never
    /// overwritten by this one.
    ///
    /// Returns the walk's projection (nil when the walk failed or there is no
    /// engine), so a coarse delivery can check loaded photos against it without
    /// reading any contact again. The caller checks generation ownership itself.
    @discardableResult
    private func performFullSidecarProjectionRefresh(
        generation: Int,
        groupIdentities pass: GroupIdentityPass
    ) async -> GuessWhoSync.ContactReloadProjection? {
        let projection = await refreshFullSidecarProjectionCaches(generation: generation, groupIdentities: pass)
        guard generation == refreshGeneration else { return projection }
        isLoading = false
        let affectsMailProjection: Bool
        switch pass {
        case .resolve, .resolveAll, .resolveAndRefreshAll:
            affectsMailProjection = true
        case .none, .hierarchyOnly:
            affectsMailProjection = false
        }
        postDidReload(
            contactDataChanged: false,
            mailContactProjectionChanged: affectsMailProjection
        )
        return projection
    }

    /// Refresh just the contact timestamp entries named by a watcher delta.
    /// If a scoped read fails, fall back to the existing wholesale read so a
    /// transient error can never leave the cache knowingly stale.
    private func refreshTimestampCache(for keys: Set<SidecarKey>, generation: Int) async {
        guard let sync else {
            contactTimestampsByID = [:]
            return
        }
        do {
            let refreshed = try await sync.contactTimestamps(at: keys)
            if let sidecarReadBarrierForTesting { await sidecarReadBarrierForTesting() }
            // Guard before merging the scoped entries: a newer wholesale refresh
            // may already have replaced the cache, and a late scoped write would
            // reintroduce stale cells.
            guard generation == refreshGeneration else { return }
            for (id, timestamps) in refreshed {
                contactTimestampsByID[id] = timestamps
            }
        } catch {
            await refreshTimestampCache(generation: generation)
        }
    }

    /// Test seam used to park a scoped projection read after it has captured a
    /// snapshot but before its generation guard. Nil in production.
    var sidecarReadBarrierForTesting: (@MainActor () async -> Void)?

    private func apply(_ changeSet: ContactChangeSet) async {
        guard !changeSet.changes.isEmpty else { return }
        // Read every updated record in ONE batched store read up front (one
        // unified query costs about the same as one record), then apply the
        // changes in history order to a single local copy and commit once —
        // one index rebuild per BATCH, not per change. A delete then re-add of
        // the same localID still settles as present: the batch holds each
        // record's current state, exactly what the per-change re-read saw.
        let updatedIDs = changeSet.changes.compactMap { change -> String? in
            if case .updated(let localID) = change { return localID }
            return nil
        }
        // Nil means "read each updated record on its own" — the fallback when
        // the batch as a whole failed, which keeps each failure isolated to
        // its own record.
        var fetched: [String: Contact]?
        if !updatedIDs.isEmpty {
            do {
                fetched = try await contactsStore.fetch(localIDs: updatedIDs)
            } catch {
                recordFailure("Contacts batch fetch failed", error)
            }
        }
        var working = ContactWorkingSet(contacts)
        for change in changeSet.changes {
            switch change {
            case .updated(let localID):
                if let fetched {
                    if let fresh = fetched[localID] {
                        working.upsert(fresh, at: localID)
                    } else {
                        working.remove(localID: localID)
                    }
                } else {
                    await refetch(localID: localID, into: &working)
                }
            case .deleted(let localID):
                working.remove(localID: localID)
            }
        }
        if fetched != nil { lastError = nil }
        // A changed contact's seed photo for the next launch may be stale.
        var staleSeeds: Set<ContactID> = []
        for change in changeSet.changes {
            let localID: String
            switch change {
            case .updated(let id), .deleted(let id): localID = id
            }
            if let before = contactsByLocalID[localID] { staleSeeds.insert(before.contactID) }
            if let after = fetched?[localID] { staleSeeds.insert(after.contactID) }
        }
        removeListThumbnailSeeds(staleSeeds)
        setContacts(working.contacts)
        postDidReload()
    }

    // MARK: - Sort & section (parameterized by `sortOrder`)

    /// Filters by `predicate` + search query, then sorts by the CURRENT
    /// `sortOrder` (see `sorted(_:)` for the ordering rules).
    private func filtered(matching query: String, where predicate: (Contact) -> Bool) -> [Contact] {
        filtered(contacts, matching: query, where: predicate)
    }

    private func filtered(_ source: [Contact], matching query: String, where predicate: (Contact) -> Bool) -> [Contact] {
        let matched = source.filter(predicate).filter { $0.matches(searchQuery: query) }
        return sorted(matched)
    }

    /// Sorts an arbitrary contact set by the CURRENT `sortOrder`. Name orders
    /// sort alphabetically (stable `lastNameSortKey` → `displayName` tie-break);
    /// time orders sort by the relevant contact timestamp DESC (most recent
    /// first), a nil timestamp treated as `distantPast` so it lands at the END,
    /// with the same name tie-break among equal timestamps. Shared by
    /// `filtered(matching:where:)` (People / Organizations) and
    /// `sectionedIDs(forMembers:)` (group members) so every person list orders
    /// identically.
    private func sorted(_ matched: [Contact]) -> [Contact] {
        sorted(matched, keyContact: { $0 })
    }

    /// Generic form of `sorted(_:)`: orders an arbitrary element set by the
    /// CURRENT `sortOrder`, reading each element's sort keys from the `Contact`
    /// that `keyContact` yields. The `[Contact]` overload passes identity so the
    /// two orderings stay byte-for-byte identical; the merged Organizations list
    /// passes a synthesized name-only `Contact` for its phantom rows so records
    /// and phantoms interleave by the same rules (a phantom has no timestamp, so
    /// under a time order it sorts to the end, exactly like an unstamped record).
    private func sorted<T>(_ items: [T], keyContact: (T) -> Contact) -> [T] {
        // Every key is computed once per item, not twice per comparison: the
        // computed sort keys trim and join strings, and a time order's
        // timestamp lookup parses the contact's URLs. The comparisons are
        // the same ones on the same values, so the order is unchanged.
        let primaryKey: KeyPath<Contact, String> = sortOrder == .firstLast ? \.firstNameSortKey : \.lastNameSortKey
        let kind = sortOrder.timestampKind
        let keyed = items.map { item -> SortKeys<T> in
            let contact = keyContact(item)
            return SortKeys(
                item: item,
                primary: contact[keyPath: primaryKey],
                display: contact.displayName,
                identifier: contact.localID,
                timestamp: kind.map { timestamp($0, for: contact) ?? .distantPast }
            )
        }
        return keyed.sorted { lhs, rhs in
            if let lt = lhs.timestamp, let rt = rhs.timestamp, lt != rt {
                return lt > rt   // DESC: most recent first
            }
            // Name orders, and the tie-break for equal (incl. both-nil)
            // timestamps, which always uses the last-name key.
            return Self.nameOrdered(lhs, rhs)
        }.map(\.item)
    }

    /// One item's precomputed sort keys; see `sorted(_:keyContact:)`.
    private struct SortKeys<T> {
        let item: T
        let primary: String
        let display: String
        /// The Contacts identifier: the last tie-break.
        let identifier: String
        /// Nil for name orders.
        let timestamp: Date?
    }

    /// Shared alphabetical comparator: compare the primary key
    /// case-insensitively, breaking ties on `displayName`, then on the
    /// Contacts identifier. The last tie-break makes two identically named
    /// contacts order the same way whatever order they arrive in, so the
    /// cached list painted at launch and the fetched list that replaces it
    /// can't swap them. Returns true when `lhs` sorts before `rhs`.
    private static func nameOrdered<T>(_ lhs: SortKeys<T>, _ rhs: SortKeys<T>) -> Bool {
        let primary = lhs.primary.localizedCaseInsensitiveCompare(rhs.primary)
        if primary != .orderedSame { return primary == .orderedAscending }
        let display = lhs.display.localizedCaseInsensitiveCompare(rhs.display)
        if display != .orderedSame { return display == .orderedAscending }
        return lhs.identifier < rhs.identifier
    }

    /// The cached timestamp `kind` for `contact`, or nil when the contact is
    /// unreconciled (no GuessWho UUID → no cache entry) or has never been
    /// stamped for that kind.
    private func timestamp(_ kind: ContactTimestampKind, for contact: Contact) -> Date? {
        guard let gw = ContactID(contact: contact).guessWhoID,
              let ts = contactTimestampsByID[gw] else { return nil }
        switch kind {
        case .created:     return ts.createdAt
        case .modified:    return ts.lastModified
        case .interacted:  return ts.lastInteracted
        case .viewed:      return ts.lastViewed
        }
    }

    /// Sections an already-sorted contact list per the CURRENT `sortOrder`:
    /// name orders → A–Z letter sections (first-name leading letter for
    /// `.firstLast`, last-name for `.lastFirst`); time orders → relative-time
    /// buckets. `now` is injectable so time-bucket tests are deterministic; the
    /// public projections call it with `Date()`.
    private func sectioned(_ contacts: [Contact], now: Date = Date()) -> [(String, [Contact])] {
        sectioned(contacts, keyContact: { $0 }, now: now)
    }

    /// Generic form of `sectioned(_:)`: sections an arbitrary already-sorted
    /// element set, reading each element's section keys from the `Contact` that
    /// `keyContact` yields (see `sorted(_:keyContact:)`). Used by the merged
    /// Organizations list so record and phantom rows section identically.
    private func sectioned<T>(_ items: [T], keyContact: (T) -> Contact, now: Date = Date()) -> [(String, [T])] {
        switch sortOrder {
        case .firstLast:
            return lettered(items, by: { keyContact($0).firstNameSectionLetter })
        case .lastFirst:
            return lettered(items, by: { keyContact($0).sectionLetter })
        case .created, .lastModified, .lastInteracted, .lastViewed:
            return timeBucketed(items, by: sortOrder.timestampKind ?? .modified, keyContact: keyContact, now: now)
        }
    }

    /// Groups by an A–Z section-letter key, sorting "#" last. Preserves the
    /// within-section order of the input list (already sorted by `filtered`).
    private func lettered<T>(_ items: [T], by letter: (T) -> String) -> [(String, [T])] {
        Dictionary(grouping: items, by: letter).map { ($0.key, $0.value) }.sorted {
            switch ($0.0, $1.0) {
            case ("#", _): return false
            case (_, "#"): return true
            default: return $0.0 < $1.0
            }
        }
    }

    // The fixed relative-time bucket titles, in display order. User-facing
    // (these ARE shown), so plain language — no internal vocabulary.
    static let todayBucket = "Today"
    static let thisWeekBucket = "This Week"
    static let thisMonthBucket = "This Month"
    static let earlierBucket = "Earlier"
    static let timeBucketOrder = [todayBucket, thisWeekBucket, thisMonthBucket, earlierBucket]

    /// Buckets contacts by their `kind` timestamp relative to `now`, returning
    /// only the NON-EMPTY buckets in the fixed `timeBucketOrder`. A contact with
    /// no timestamp (unreconciled or never stamped for this kind) buckets as
    /// "Earlier". Within each bucket the input order (timestamp DESC from
    /// `filtered`) is preserved.
    private func timeBucketed<T>(_ items: [T], by kind: ContactTimestampKind, keyContact: (T) -> Contact, now: Date) -> [(String, [T])] {
        let calendar = Calendar.current
        var buckets: [String: [T]] = [:]
        for item in items {
            let title = Self.bucketTitle(for: timestamp(kind, for: keyContact(item)), now: now, calendar: calendar)
            buckets[title, default: []].append(item)
        }
        return Self.timeBucketOrder.compactMap { title in
            guard let rows = buckets[title], !rows.isEmpty else { return nil }
            return (title, rows)
        }
    }

    /// Classifies a single timestamp into one of the four relative-time buckets.
    /// nil → "Earlier"; same calendar day as `now` → "Today"; same week-of-year
    /// + year → "This Week"; same month + year → "This Month"; otherwise
    /// "Earlier". (A timestamp earlier this week but on a prior day lands in
    /// "This Week", and one earlier this month in "This Month".)
    static func bucketTitle(for date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return earlierBucket }
        if calendar.isDate(date, inSameDayAs: now) { return todayBucket }
        let dateParts = calendar.dateComponents([.weekOfYear, .month, .year, .yearForWeekOfYear], from: date)
        let nowParts = calendar.dateComponents([.weekOfYear, .month, .year, .yearForWeekOfYear], from: now)
        if dateParts.weekOfYear == nowParts.weekOfYear,
           dateParts.yearForWeekOfYear == nowParts.yearForWeekOfYear {
            return thisWeekBucket
        }
        if dateParts.month == nowParts.month, dateParts.year == nowParts.year {
            return thisMonthBucket
        }
        return earlierBucket
    }

    /// Sections the contacts exactly like `sectioned(_:)`, then maps each row to
    /// its `ContactID`. EVERY row is kept — `ContactID(contact:)` never fails, so
    /// a contact with no GuessWho URL still vends a `localID`-identified row and
    /// no section drops to empty. Section order and within-section sort are
    /// inherited from the passed `Contact` list (already sorted by
    /// `filtered(matching:where:)`). For time orders the section titles are the
    /// relative-time bucket names, not A–Z letters — the app hides the A–Z index
    /// when `sortOrder.isTimeOrder`.
    private func sectionedIDs(_ contacts: [Contact]) -> [(String, [ContactID])] {
        sectioned(contacts).map { letter, rows in
            (letter, rows.map { ContactID(contact: $0) })
        }
    }

    /// Sorts and sections an ARBITRARY contact set (e.g. one group's members) by
    /// the current `sortOrder`, returning the same `[(title, [ContactID])]` shape
    /// `peopleSectionIDs` does — A–Z letter sections for name orders, relative-
    /// time buckets for time orders. The single entry point any person list that
    /// ISN'T the People / Organizations projection should use, so the global sort
    /// applies everywhere identically. Same title contract: the app hides the A–Z
    /// index when `sortOrder.isTimeOrder`.
    public func sectionedIDs(forMembers members: [Contact]) -> [(String, [ContactID])] {
        sectionedIDs(sorted(members))
    }

}

extension ContactSortOrder {
    /// The timestamp cell a time order reads, or nil for the two name orders.
    var timestampKind: ContactTimestampKind? {
        switch self {
        case .firstLast, .lastFirst: return nil
        case .created:               return .created
        case .lastModified:          return .modified
        case .lastInteracted:        return .interacted
        case .lastViewed:            return .viewed
        }
    }
}

private extension String {
    /// Whitespace/newline-trimmed copy. File-private convenience for the
    /// LinkedIn-apply merge logic above.
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
