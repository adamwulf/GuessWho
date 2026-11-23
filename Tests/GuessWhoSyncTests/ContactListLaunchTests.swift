import Testing
import Foundation
@testable import GuessWhoSync
import GuessWhoSyncTesting

/// The contact list startup cache end to end through `ContactsRepository`:
/// a launch saves the People list's rows, the next launch proves them current
/// against the change history and paints them before its full fetch lands,
/// and every reason not to trust them falls back to the uncached path (and
/// wipes the cache when the reason says it is wrong).
/// See docs/research/contacts-startup-cache.md.
@Suite("Contact list launch cache")
@MainActor
struct ContactListLaunchTests {
    static let iCloud = Data(repeating: 7, count: 32)
    static let sources = [ContactSource(id: "icloud-container", name: "iCloud")]

    static func person(_ localID: String, _ given: String, _ family: String, uuid: String? = nil,
                       email: String? = nil) -> Contact {
        Contact(
            localID: localID,
            givenName: given,
            familyName: family,
            organizationName: "Acme",
            emailAddresses: email.map { [LabeledValue(label: "work", value: $0)] } ?? [],
            urlAddresses: uuid.map { [LabeledValue(label: "", value: "\(SidecarKey.guessWhoContactURLPrefix)\($0)")] } ?? []
        )
    }

    static let people = [
        person("A", "Ann", "Adams", uuid: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", email: "ann@example.com"),
        person("B", "Bob", "Brown"),
        person("C", "Cy", "Carter", uuid: "cccccccc-cccc-cccc-cccc-cccccccccccc"),
        Contact(localID: "O", contactType: .organization, organizationName: "Globex"),
    ]

    /// One launch's world: a store, the cache directory, and the center the
    /// repository posts on.
    final class World {
        let store: InMemoryContactStore
        let directory: URL
        var iCloud = ContactListLaunchTests.iCloud

        init(contacts: [Contact] = ContactListLaunchTests.people) async {
            store = InMemoryContactStore(contacts: contacts)
            await store.setSources(ContactListLaunchTests.sources)
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("ContactListLaunchTests-\(UUID().uuidString)", isDirectory: true)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        var cache: ContactListCache { ContactListCache(directory: directory, iCloudFingerprint: iCloud) }
    }

    /// What one launch showed: the provisional sections (nil when nothing was
    /// painted from the cache) and the final ones.
    struct Launch {
        let repository: ContactsRepository
        let center: NotificationCenter
        let provisional: [(String, [ContactID])]?
        let provisionalNames: [String]
        let final: [(String, [ContactID])]
    }

    /// Launch the way the app does: prefetch at didFinishLaunching, then the
    /// launch reload; wait for the snapshot write.
    func launch(_ world: World, sync: GuessWhoSync? = nil, configure: (ContactsRepository) -> Void = { _ in }) async -> Launch {
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, sync: sync, notificationCenter: center,
                                            listCache: world.cache)
        configure(repository)
        var provisional: [(String, [ContactID])]?
        var provisionalNames: [String] = []
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in
            MainActor.assumeIsolated {
                #expect(repository.isShowingProvisionalContacts)
                #expect(!repository.hasCompletedInitialLoad)
                #expect(repository.contacts.isEmpty)
                let sections = repository.peopleSectionIDs
                provisional = sections
                provisionalNames = sections.flatMap(\.1).compactMap { repository.listContact(id: $0)?.displayName }
            }
        }
        defer { center.removeObserver(observer) }
        await launchPaintingFirst(repository, world.store)
        #expect(!repository.isShowingProvisionalContacts)
        await repository.waitForListCacheWritesForTesting()
        return Launch(repository: repository, center: center, provisional: provisional,
                      provisionalNames: provisionalNames, final: repository.peopleSectionIDs)
    }

    /// `prefetchForLaunch()` and the launch reload, with the full fetch held
    /// until the cached paint has painted or given up: the order a slow fetch
    /// gives on a device. (The proof and the fetch run side by side, so without
    /// the hold the in-memory fetch would usually win.) `between` runs after
    /// the prefetch, before the reload.
    func launchPaintingFirst(_ repository: ContactsRepository, _ store: InMemoryContactStore) async {
        await launchPaintingFirst(repository, store, between: {})
    }

    func launchPaintingFirst(_ repository: ContactsRepository, _ store: InMemoryContactStore,
                             between: () throws -> Void) async rethrows {
        await store.holdFullFetches()
        repository.prefetchForLaunch()
        try between()
        let reload = Task { await repository.reload() }
        await repository.waitForLaunchPaintForTesting()
        await store.releaseFullFetches()
        await reload.value
    }

    /// Deliver a change set the way the watcher does and wait for the
    /// repository to apply it.
    func deliver(_ changeSet: ContactChangeSet, to launch: Launch) async {
        final class Box: @unchecked Sendable { var token: NSObjectProtocol? }
        let box = Box()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            box.token = launch.center.addObserver(forName: .contactsRepositoryDidReload, object: launch.repository,
                                                  queue: nil) { _ in
                if let token = box.token { launch.center.removeObserver(token) }
                continuation.resume()
            }
            launch.center.post(name: .guessWhoContactsDidChange, object: nil,
                               userInfo: [GuessWhoContactsDidChangeKey.changeSet: changeSet])
        }
    }

    static func flatten(_ sections: [(String, [ContactID])]) -> [String] {
        sections.flatMap { title, ids in ids.map { "\(title):\($0.logValue)" } }
    }

    func savedSnapshot(_ world: World) -> ContactListSnapshot? {
        if case .loaded(let snapshot) = world.cache.loadSnapshot() { return snapshot }
        return nil
    }

    // MARK: - Save and relaunch

    @Test("A first launch paints nothing cached and saves the list with the pre-fetch token")
    func firstLaunchSaves() async throws {
        let world = await World()
        let first = await launch(world)
        #expect(first.provisional == nil)
        let snapshot = try #require(savedSnapshot(world))
        #expect(Set(snapshot.rows.map(\.localID)) == ["A", "B", "C", "O"])
        let head = try await world.store.fetchAllWithHistoryToken().historyToken
        #expect(snapshot.historyToken == head, "saved \(Array(snapshot.historyToken)) head \(Array(head ?? Data()))")
        #expect(snapshot.iCloudFingerprint == Self.iCloud)
        #expect(snapshot.accountsFingerprint == ContactListCache.accountsFingerprint(Self.sources))
        // Only row fields were written.
        let bytes = try Data(contentsOf: world.cache.snapshotURL)
        #expect(bytes.range(of: Data("ann@example.com".utf8)) == nil)
    }

    @Test("A relaunch paints the saved list before the fetch, identical to what the fetch shows")
    func relaunchPaintsSavedList() async throws {
        let world = await World()
        _ = await launch(world)
        let second = await launch(world)
        let provisional = try #require(second.provisional)
        #expect(Self.flatten(provisional) == Self.flatten(second.final))
        #expect(second.provisionalNames == ["Ann Adams", "Bob Brown", "Cy Carter"])
    }

    @Test("Cached rows resolve only through listContact(id:), never contact(id:)")
    func provisionalRowsStayOutOfTheCache() async throws {
        let world = await World()
        _ = await launch(world)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, notificationCenter: center, listCache: world.cache)
        var checked = false
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in
            MainActor.assumeIsolated {
                let id = repository.peopleSectionIDs.flatMap(\.1)[0]
                #expect(repository.contact(id: id) == nil)
                let row = repository.listContact(id: id)
                #expect(row?.displayName == "Ann Adams")
                #expect(row?.emailAddresses.isEmpty == true)
                checked = true
            }
        }
        defer { center.removeObserver(observer) }
        await launchPaintingFirst(repository, world.store)
        #expect(checked)
        let id = repository.peopleSectionIDs.flatMap(\.1)[0]
        #expect(repository.listContact(id: id)?.emailAddresses.map(\.value) == ["ann@example.com"])
    }

    @Test("Changes made in Contacts while closed are applied before the paint")
    func externalChangesReplay() async throws {
        let world = await World()
        _ = await launch(world)
        var renamed = Self.people[1]
        renamed.givenName = "Robert"
        try await world.store.save(renamed, author: "com.apple.Contacts")
        try await world.store.delete(localID: "C", author: "com.apple.Contacts")
        try await world.store.save(Self.person("D", "Dee", "Diaz"), author: "com.apple.Contacts")

        let second = await launch(world)
        #expect(second.provisionalNames == ["Ann Adams", "Robert Brown", "Dee Diaz"])
        #expect(Self.flatten(try #require(second.provisional)) == Self.flatten(second.final))
    }

    @Test("GuessWho's own writes since the snapshot are applied too")
    func ownWritesReplay() async throws {
        let world = await World()
        _ = await launch(world)
        var renamed = Self.people[0]
        renamed.familyName = "Zed"
        try await world.store.save(renamed, author: InMemoryContactStore.selfTransactionAuthor)
        let second = await launch(world)
        #expect(second.provisionalNames == ["Bob Brown", "Cy Carter", "Ann Zed"])
    }

    @Test("A time order paints in its final order, from the early sidecar walk")
    func timeOrderPaintsFinalOrder() async throws {
        let world = await World()
        let sync = GuessWhoSync(contacts: world.store, events: InMemoryEventStore(),
                                sidecars: InMemorySidecarStore(), deviceID: "device-test")
        try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: "cccccccc-cccc-cccc-cccc-cccccccccccc"),
                                       now: Date(timeIntervalSince1970: 2_000_000))
        try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"),
                                       now: Date(timeIntervalSince1970: 1_000_000))
        _ = await launch(world, sync: sync) { $0.sortOrder = .lastViewed }
        let second = await launch(world, sync: sync) { $0.sortOrder = .lastViewed }
        #expect(second.provisionalNames == ["Cy Carter", "Ann Adams", "Bob Brown"])
        #expect(Self.flatten(try #require(second.provisional)) == Self.flatten(second.final))
        // The walk started at prefetch time served both the paint and the
        // reload's projection: one walk, used once.
        #expect(second.repository.earlyWalkUseCount == 1)
    }

    @Test("Under a time sort, a walk spoiled by a local write skips the cached paint rather than misorder it")
    func timeOrderWithoutAUsableWalkSkipsThePaint() async throws {
        let world = await World()
        let sync = GuessWhoSync(contacts: world.store, events: InMemoryEventStore(),
                                sidecars: InMemorySidecarStore(), deviceID: "device-test")
        try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: "cccccccc-cccc-cccc-cccc-cccccccccccc"),
                                       now: Date(timeIntervalSince1970: 2_000_000))
        _ = await launch(world, sync: sync) { $0.sortOrder = .lastViewed }
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, sync: sync, notificationCenter: center,
                                            listCache: world.cache)
        repository.sortOrder = .lastViewed
        var painted = false
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in painted = true }
        defer { center.removeObserver(observer) }
        try await launchPaintingFirst(repository, world.store) {
            // A local sidecar write after the launch walk began spoils its result.
            try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"),
                                           now: Date(timeIntervalSince1970: 3_000_000))
        }
        #expect(!painted)
        #expect(repository.people.map(\.localID) == ["A", "C", "B"])
    }

    @Test("A contact edited and then deleted while closed is simply gone from the paint")
    func editThenDeleteWhileClosed() async throws {
        let world = await World()
        _ = await launch(world)
        var renamed = Self.people[1]
        renamed.givenName = "Robert"
        try await world.store.save(renamed, author: "com.apple.Contacts")
        try await world.store.delete(localID: "B", author: "com.apple.Contacts")
        let second = await launch(world)
        #expect(second.provisionalNames == ["Ann Adams", "Cy Carter"])
        #expect(Self.flatten(try #require(second.provisional)) == Self.flatten(second.final))
    }

    @Test("The fetch never waits for the proof, and a proof that finishes after it paints nothing",
          .timeLimit(.minutes(1)))
    func proofThatFinishesLatePaintsNothing() async throws {
        let world = await World()
        _ = await launch(world)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, sync: nil, notificationCenter: center,
                                            listCache: world.cache)
        var painted = false
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in painted = true }
        defer { center.removeObserver(observer) }
        await world.store.holdListSnapshotChanges()
        repository.prefetchForLaunch()
        // Returns while the proof is still held at its history read.
        await repository.reload()
        #expect(repository.hasCompletedInitialLoad)
        #expect(repository.contacts.count == Self.people.count)
        await world.store.releaseListSnapshotChanges()
        await repository.waitForLaunchPaintForTesting()
        await repository.waitForListCacheWritesForTesting()
        #expect(!painted)
        #expect(!repository.isShowingProvisionalContacts)
        let third = await launch(world)
        #expect(third.provisional != nil)
    }

    @Test("A proof ready only after the launch prefetch's fetch landed paints nothing",
          .timeLimit(.minutes(1)))
    func proofAfterTheLaunchFetchLandedPaintsNothing() async throws {
        let world = await World()
        _ = await launch(world)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, sync: nil, notificationCenter: center,
                                            listCache: world.cache)
        var painted = false
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in painted = true }
        defer { center.removeObserver(observer) }
        await world.store.holdListSnapshotChanges()
        // The prefetch's fetch finishes (before scene setup starts the reload,
        // as on a cold launch) while the proof is still held.
        await repository.prefetchForLaunch().value
        // The reload's own fetch is held, as a device's main actor is busy
        // when it would hand back the prefetch's result: only the landed
        // fetch can stop the paint here.
        await world.store.holdFullFetches()
        await world.store.releaseListSnapshotChanges()
        let reload = Task { await repository.reload() }
        await repository.waitForLaunchPaintForTesting()
        await world.store.releaseFullFetches()
        await reload.value
        #expect(!painted)
        #expect(repository.contacts.count == Self.people.count)
    }

    @Test("Once the fetch returns, the lists read the real rows, not the cached ones",
          .timeLimit(.minutes(1)))
    func realRowsReplaceCachedRowsWhenTheFetchReturns() async throws {
        let world = await World()
        let sync = GuessWhoSync(contacts: world.store, events: InMemoryEventStore(),
                                sidecars: InMemorySidecarStore(), deviceID: "device-test")
        _ = await launch(world, sync: sync)
        let repository = ContactsRepository(contacts: world.store, sync: sync, notificationCenter: NotificationCenter(),
                                            listCache: world.cache)
        await world.store.holdFullFetches()
        repository.prefetchForLaunch()
        let reload = Task { await repository.reload() }
        await repository.waitForLaunchPaintForTesting()
        #expect(repository.isShowingProvisionalContacts)
        // A contact added after the proof: only the real rows have it.
        try await world.store.save(Self.person("D", "Dee", "Diaz"), author: "com.apple.Contacts")
        // What a list re-rendering on the new `contacts` reads, while the
        // reload is still finishing (its sidecar projection, its publish).
        @MainActor final class Seen { var loaded = true; var names: [String] = [] }
        let seen = Seen()
        withObservationTracking { _ = repository.contacts } onChange: {
            Task { @MainActor in
                seen.loaded = repository.hasCompletedInitialLoad
                seen.names = repository.peopleSectionIDs.flatMap(\.1)
                    .compactMap { repository.listContact(id: $0)?.displayName }
            }
        }
        await world.store.releaseFullFetches()
        await reload.value
        #expect(!seen.loaded)
        #expect(seen.names == ["Ann Adams", "Bob Brown", "Cy Carter", "Dee Diaz"])
    }

    @Test("A late proof's wipe lands before this launch's snapshot save, not after it",
          .timeLimit(.minutes(1)))
    func lateProofWipeComesBeforeTheSave() async throws {
        let world = await World()
        _ = await launch(world)
        try await world.store.save(Self.person("D", "Dee", "Diaz"), author: "com.apple.Contacts")
        await world.store.simulateDropEverything()
        let repository = ContactsRepository(contacts: world.store, sync: nil, notificationCenter: NotificationCenter(),
                                            listCache: world.cache)
        await world.store.holdListSnapshotChanges()
        repository.prefetchForLaunch()
        await repository.reload()
        // The fetch landed and asked for a save; the proof, released now,
        // finds the history dropped and wipes. The save must come after.
        await world.store.releaseListSnapshotChanges()
        await repository.waitForListCacheWritesForTesting()
        let head = try await world.store.fetchAllWithHistoryToken().historyToken
        #expect(savedSnapshot(world)?.historyToken == head)
        let next = await launch(world)
        #expect(next.provisional != nil)
    }

    @Test("A sidecar change before the launch reload stops the launch walk; the reload walks again")
    func sidecarChangeStopsTheLaunchWalk() async throws {
        let world = await World()
        let sync = GuessWhoSync(contacts: world.store, events: InMemoryEventStore(),
                                sidecars: InMemorySidecarStore(), deviceID: "device-test")
        try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: "cccccccc-cccc-cccc-cccc-cccccccccccc"),
                                       now: Date(timeIntervalSince1970: 2_000_000))
        _ = await launch(world, sync: sync)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, sync: sync, notificationCenter: center,
                                            listCache: world.cache)
        repository.sortOrder = .lastViewed
        repository.prefetchForLaunch()
        #expect(repository.pendingEarlyWalk != nil)
        center.post(name: .guessWhoSidecarsDidChange, object: nil)
        // The repository hops to the main actor to schedule the refresh, which
        // advances the refresh generation and so retires the launch walk.
        for _ in 0..<100 where repository.pendingEarlyWalk != nil { await Task.yield() }
        #expect(repository.pendingEarlyWalk == nil)
        await repository.reload()
        // The reload walked for itself and its projection is in place.
        #expect(repository.earlyWalkUseCount == 1)
        #expect(repository.people.first?.localID == "C")
    }

    @Test("A search during the paint matches the row's names, not its emails")
    func searchDuringProvisional() async throws {
        let world = await World()
        _ = await launch(world)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, notificationCenter: center, listCache: world.cache)
        var byName = 0
        var byEmail = -1
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in
            MainActor.assumeIsolated {
                repository.peopleSearch = "bob"
                byName = repository.peopleSectionIDs.flatMap(\.1).count
                repository.peopleSearch = "ann@example"
                byEmail = repository.peopleSectionIDs.flatMap(\.1).count
            }
        }
        defer { center.removeObserver(observer) }
        await launchPaintingFirst(repository, world.store)
        #expect(byName == 1)
        #expect(byEmail == 0)
        #expect(repository.peopleSectionIDs.flatMap(\.1).count == 1) // the email matches once loaded
    }

    // MARK: - Organizations and Favorites

    static let acmeUUID = "dddddddd-dddd-dddd-dddd-dddddddddddd"
    static let annUUID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"

    static var organizationBook: [Contact] {
        var ann = person("A", "Ann", "Adams", uuid: annUUID)
        ann.departmentName = "Sales"
        var bob = person("B", "Bob", "Brown")
        bob.departmentName = "Ops"
        var cy = person("C", "Cy", "Carter")
        cy.organizationName = "Initech"
        return [
            ann, bob, cy,
            Contact(localID: "ORG", contactType: .organization, organizationName: "Acme",
                    urlAddresses: [LabeledValue(label: "", value: "\(SidecarKey.guessWhoContactURLPrefix)\(acmeUUID)")]),
            Contact(localID: "G", contactType: .organization, organizationName: "Globex"),
        ]
    }

    static let favorites = [
        Favorite(kind: .contact, id: annUUID, addedAt: Date(timeIntervalSince1970: 1)),
        Favorite(kind: .department,
                 id: DepartmentFavoriteKey(organizationGuessWhoID: acmeUUID, department: "sales").favoriteID,
                 addedAt: Date(timeIntervalSince1970: 2)),
        Favorite(kind: .contact, id: acmeUUID, addedAt: Date(timeIntervalSince1970: 3)),
    ]

    static func describe(_ items: [FavoriteListItem]) -> [String] {
        items.map { item in
            switch item.kind {
            case .contact: return item.contact?.displayName ?? "unavailable"
            case .department:
                return item.department.map { "\($0.department) @ \($0.organization.displayName)" } ?? "unavailable"
            default: return "other"
            }
        }
    }

    @Test("Organizations (records and phantoms) paint from the cache exactly as fetched")
    func organizationsPaintFromCache() async throws {
        let world = await World(contacts: Self.organizationBook)
        _ = await launch(world)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, notificationCenter: center, listCache: world.cache)
        var provisional: [String] = []
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in
            MainActor.assumeIsolated {
                provisional = repository.organizationRowSectionIDs.flatMap { title, rows in rows.map { "\(title):\($0)" } }
                #expect(repository.phantomOrganizations.map(\.displayName) == ["Initech"])
            }
        }
        defer { center.removeObserver(observer) }
        await launchPaintingFirst(repository, world.store)
        let final = repository.organizationRowSectionIDs.flatMap { title, rows in rows.map { "\(title):\($0)" } }
        #expect(!provisional.isEmpty)
        #expect(provisional == final)
    }

    @Test("Contact and department favorites resolve from the cache only for a list that asks")
    func favoritesResolveFromCache() async throws {
        let world = await World(contacts: Self.organizationBook)
        _ = await launch(world)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, notificationCenter: center, listCache: world.cache)
        var painted: [String] = []
        var unasked: [String] = []
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in
            MainActor.assumeIsolated {
                painted = Self.describe(repository.favoriteListItems(
                    from: Self.favorites, event: { _ in nil }, includingProvisionalContacts: true))
                unasked = Self.describe(repository.favoriteListItems(from: Self.favorites, event: { _ in nil }))
            }
        }
        defer { center.removeObserver(observer) }
        await launchPaintingFirst(repository, world.store)
        #expect(painted == ["Ann Adams", "Sales @ Acme", "Acme"])
        #expect(unasked == ["unavailable", "unavailable", "unavailable"])
        let final = Self.describe(repository.favoriteListItems(
            from: Self.favorites, event: { _ in nil }, includingProvisionalContacts: true))
        #expect(final == painted)
    }

    // MARK: - Fallbacks

    @Test("A reset history paints nothing, wipes the cache, and saves afresh")
    func historyResetWipes() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        // History moves past the snapshot's token, then is dropped.
        try await world.store.save(Self.person("D", "Dee", "Diaz"), author: "com.apple.Contacts")
        await world.store.simulateDropEverything()
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == nil)
        let head = try await world.store.fetchAllWithHistoryToken().historyToken
        #expect(savedSnapshot(world)?.historyToken == head)
    }

    @Test("Limited access neither reads nor keeps the cache")
    func limitedAccessWipes() async throws {
        let world = await World()
        let first = await launch(world)
        let id = try #require(first.final.flatMap(\.1).first)
        first.repository.storeListThumbnailSeed(Data([1]), for: id)
        await first.repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: id.effectiveID) == Data([1]))

        await world.store.setLimitedAccess(true)
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(world.cache.loadSnapshot() == .missing)
        #expect(world.cache.thumbnailSeed(forKey: id.effectiveID) == nil)
        // A photo loaded under limited access is not kept either.
        second.repository.storeListThumbnailSeed(Data([2]), for: id)
        await second.repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: id.effectiveID) == nil)
    }

    @Test("Access lost between the launch proof and the save wipes the cache and stops seed writes")
    func accessLostBeforeSaveWipes() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "k")
        let repository = ContactsRepository(contacts: world.store, notificationCenter: NotificationCenter(),
                                            listCache: world.cache)
        await repository.prefetchForLaunch().value
        // The proof finished with full access (the fetch no longer waits for
        // it); only then is access lost.
        await repository.waitForListCacheWritesForTesting()
        await world.store.setLimitedAccess(true)
        await repository.reload()
        await repository.waitForListCacheWritesForTesting()
        #expect(world.cache.loadSnapshot() == .missing)
        #expect(world.cache.thumbnailSeed(forKey: "k") == nil)
        let id = try #require(repository.peopleSectionIDs.flatMap(\.1).first)
        repository.storeListThumbnailSeed(Data([2]), for: id)
        await repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: id.effectiveID) == nil)
    }

    @Test("A failed fetch with access gone wipes the cache; with access kept it doesn't")
    func failedFetchWipesOnlyWithoutAccess() async throws {
        let world = await World()
        _ = await launch(world)
        await world.store.setFetchAllError(CocoaError(.fileReadUnknown))

        // Access still full: a transient failure keeps the cache.
        let kept = ContactsRepository(contacts: world.store, notificationCenter: NotificationCenter(),
                                      listCache: world.cache)
        await kept.prefetchForLaunch().value
        #expect(await kept.reload() != .published(itemCount: 4))
        await kept.waitForListCacheWritesForTesting()
        #expect(savedSnapshot(world) != nil)

        // Access gone by the time the fetch fails: nothing stays.
        let gone = ContactsRepository(contacts: world.store, notificationCenter: NotificationCenter(),
                                      listCache: world.cache)
        await gone.prefetchForLaunch().value
        await gone.waitForListCacheWritesForTesting()
        await world.store.setAuthorizationStatus(.denied)
        _ = await gone.reload()
        await gone.waitForListCacheWritesForTesting()
        #expect(world.cache.loadSnapshot() == .missing)
    }

    @Test("Denied access neither reads nor keeps the cache")
    func deniedAccessWipes() async throws {
        let world = await World()
        _ = await launch(world)
        await world.store.setAuthorizationStatus(.denied)
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(world.cache.loadSnapshot() == .missing)
    }

    @Test("A Contacts account added or removed wipes the cache")
    func accountsChangeWipes() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "k")
        await world.store.setSources(Self.sources + [ContactSource(id: "gmail", name: "Gmail")])
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(world.cache.thumbnailSeed(forKey: "k") == nil)
        #expect(savedSnapshot(world) != nil) // rebuilt by this launch
    }

    @Test("Another iCloud account wipes the cache")
    func iCloudChangeWipes() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "k")
        world.iCloud = Data(repeating: 9, count: 32)
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(world.cache.thumbnailSeed(forKey: "k") == nil)
        #expect(savedSnapshot(world)?.iCloudFingerprint == Data(repeating: 9, count: 32))
    }

    @Test("A damaged snapshot paints nothing and is replaced")
    func corruptSnapshotFallsBack() async throws {
        let world = await World()
        _ = await launch(world)
        try Data("not a snapshot".utf8).write(to: world.cache.snapshotURL)
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(savedSnapshot(world)?.rows.count == 4)
    }

    @Test("An unreadable history paints nothing and drops the seeds it can't vouch for")
    func historyReadFailureFallsBack() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        await world.store.setListSnapshotChangesError(CocoaError(.fileReadUnknown))
        let second = await launch(world)
        #expect(second.provisional == nil)
        // The delta wasn't replayed, so nothing says which photos changed.
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == nil)
        // This launch's fetch replaced the snapshot.
        #expect(savedSnapshot(world)?.historyToken == (try await world.store.fetchAllWithHistoryToken()).historyToken)
    }

    @Test("More updates than one batched read skips the paint and drops the seeds")
    func tooManyChangesFallsBack() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        for index in 0...ContactListLaunch.maximumReplayedUpdates {
            try await world.store.save(Self.person("N\(index)", "New", "Person\(index)"), author: "com.apple.Contacts")
        }
        let second = await launch(world)
        #expect(second.provisional == nil)
        #expect(second.final.flatMap(\.1).count == 3 + ContactListLaunch.maximumReplayedUpdates + 1)
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == nil)
    }

    @Test("A history reset while running drops every seed")
    func historyResetWhileRunningDropsSeeds() async throws {
        let world = await World()
        let first = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        final class Box: @unchecked Sendable { var token: NSObjectProtocol? }
        let box = Box()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            box.token = first.center.addObserver(forName: .contactsRepositoryDidReload, object: first.repository,
                                                 queue: nil) { _ in
                if let token = box.token { first.center.removeObserver(token) }
                continuation.resume()
            }
            first.center.post(name: .guessWhoContactsDidChange, object: nil,
                              userInfo: [GuessWhoContactsDidChangeKey.requiresFullReload: true])
        }
        await first.repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == nil)
    }

    @Test("Saving a snapshot drops the seeds of contacts that are gone")
    func saveDropsSeedsOfDeletedContacts() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        try world.cache.storeThumbnailSeed(Data([2]), forKey: "no-such-contact")
        _ = await launch(world)
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == Data([1]))
        #expect(world.cache.thumbnailSeed(forKey: "no-such-contact") == nil)
    }

    @Test("Without a cache the launch is unchanged")
    func noCacheConfigured() async {
        let store = InMemoryContactStore(contacts: Self.people)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, notificationCenter: center)
        var posted = false
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: nil,
                                          queue: nil) { _ in posted = true }
        defer { center.removeObserver(observer) }
        repository.prefetchForLaunch()
        await repository.reload()
        #expect(!posted)
        #expect(repository.peopleSectionIDs.flatMap(\.1).count == 3)
    }

    // MARK: - Seed thumbnails

    @Test("A seed saved by contact identity is served to the next launch's cached paint only")
    func seedRoundTrip() async throws {
        let world = await World()
        let first = await launch(world)
        let id = try #require(first.final.flatMap(\.1).first)
        first.repository.storeListThumbnailSeed(Data([1, 2, 3]), for: id)
        await first.repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: id.effectiveID) == Data([1, 2, 3]))
        // Not served outside a cached paint: the live photo is the answer then.
        #expect(first.repository.listThumbnailSeedNow(for: id) == nil)

        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: world.store, notificationCenter: center, listCache: world.cache)
        var served: Data?
        let observer = center.addObserver(forName: .contactsRepositoryProvisionalListDidChange, object: repository,
                                          queue: nil) { _ in
            MainActor.assumeIsolated { served = repository.listThumbnailSeedNow(for: id) }
        }
        defer { center.removeObserver(observer) }
        await launchPaintingFirst(repository, world.store)
        #expect(served == Data([1, 2, 3]))

        repository.removeListThumbnailSeed(for: id)
        await repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: id.effectiveID) == nil)
    }

    @Test("A launch drops the seeds of contacts that changed while closed")
    func launchDropsChangedSeeds() async throws {
        let world = await World()
        _ = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        try world.cache.storeThumbnailSeed(Data([2]), forKey: "cccccccc-cccc-cccc-cccc-cccccccccccc")
        var changed = Self.people[0]
        changed.imageDataAvailable = true
        try await world.store.save(changed, author: "com.apple.Contacts")
        let second = await launch(world)
        #expect(second.provisional != nil)
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == nil)
        #expect(world.cache.thumbnailSeed(forKey: "cccccccc-cccc-cccc-cccc-cccccccccccc") == Data([2]))
    }

    @Test("A change delta while running drops that contact's seed")
    func watcherDeltaDropsSeed() async throws {
        let world = await World()
        let first = await launch(world)
        try world.cache.storeThumbnailSeed(Data([1]), forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        try world.cache.storeThumbnailSeed(Data([2]), forKey: "B")
        let token = try #require(savedSnapshot(world)?.historyToken)
        var changed = Self.people[0]
        changed.givenName = "Anne"
        try await world.store.save(changed, author: "com.apple.Contacts")
        let delta = try await world.store.changes(since: token)
        #expect(!delta.changes.isEmpty)
        await deliver(delta, to: first)
        await first.repository.waitForListCacheWritesForTesting()
        #expect(world.cache.thumbnailSeed(forKey: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa") == nil)
        #expect(world.cache.thumbnailSeed(forKey: "B") == Data([2]))
    }

    // MARK: - Ordering

    @Test("Identically named contacts order by identifier, whatever order they arrive in")
    func identicalNamesOrderStably() async {
        let twins = [Self.person("Z2", "Sam", "Lee"), Self.person("Z1", "Sam", "Lee"), Self.person("Z3", "Sam", "Lee")]
        for arrangement in [twins, twins.reversed()] {
            let repository = ContactsRepository(contacts: InMemoryContactStore(contacts: arrangement),
                                                notificationCenter: NotificationCenter())
            await repository.reload()
            #expect(repository.people.map(\.localID) == ["Z1", "Z2", "Z3"])
        }
    }
}
