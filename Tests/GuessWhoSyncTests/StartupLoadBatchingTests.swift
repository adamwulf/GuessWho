import Testing
import Foundation
@testable import GuessWhoSync
import GuessWhoSyncTesting

/// The startup-load changes in docs/research/startup-contacts-load.md:
/// batched thumbnail reads, batched re-reads for a change delta, and the
/// sidecar corpus walk that overlaps the Contacts fetch. Each must give the
/// same answers as the per-record code it replaced.
@Suite("Startup load batching")
@MainActor
struct StartupLoadBatchingTests {

    // MARK: - ContactThumbnailBatcher

    /// Records each batch the batcher asks for and answers from a table.
    /// Can hold a batch open so a test can queue requests behind it.
    @MainActor
    final class ThumbnailTable {
        var thumbnails: [String: Data?]
        var batches: [[String]] = []
        var failNext = false
        private var gate: CheckedContinuation<Void, Never>?
        private var holdsNext = false
        private var enteredWaiter: CheckedContinuation<Void, Never>?
        private var entered = false

        init(_ thumbnails: [String: Data?]) { self.thumbnails = thumbnails }

        func holdNextBatch() { holdsNext = true; entered = false }

        func waitUntilBatchEntered() async {
            if entered { return }
            await withCheckedContinuation { enteredWaiter = $0 }
        }

        func releaseBatch() {
            gate?.resume()
            gate = nil
        }

        func load(_ ids: [String]) async throws -> [String: Data?] {
            batches.append(ids)
            if holdsNext {
                holdsNext = false
                entered = true
                enteredWaiter?.resume()
                enteredWaiter = nil
                await withCheckedContinuation { gate = $0 }
            }
            if failNext {
                failNext = false
                throw StoreFailure()
            }
            return thumbnails.filter { ids.contains($0.key) }
        }
    }

    struct StoreFailure: Error {}

    private func makeBatcher(_ table: ThumbnailTable) -> ContactThumbnailBatcher {
        ContactThumbnailBatcher(window: .milliseconds(5)) { ids in try await table.load(ids) }
    }

    /// Requests for one batcher started together; each result is the bytes,
    /// `nil` for "no photo", or the thrown error.
    private func requestAll(
        _ ids: [String],
        from batcher: ContactThumbnailBatcher
    ) async -> [Result<Data?, Error>] {
        let tasks = ids.map { id in
            Task { @MainActor in
                do { return Result<Data?, Error>.success(try await batcher.thumbnail(localID: id)) }
                catch { return .failure(error) }
            }
        }
        var results: [Result<Data?, Error>] = []
        for task in tasks { results.append(await task.value) }
        return results
    }

    private static func isNotFound(_ result: Result<Data?, Error>, _ id: String) -> Bool {
        if case .failure(ContactStoreError.contactNotFound(let localID)) = result { return localID == id }
        return false
    }

    @Test
    func requestsArrivingTogetherShareOneBatchAndKeepTheirOutcomes() async throws {
        let photo = Data([1, 2, 3])
        let noPhoto: Data? = nil
        let table = ThumbnailTable(["a": photo, "b": noPhoto])
        let batcher = makeBatcher(table)

        let results = await requestAll(["a", "b", "gone", "a"], from: batcher)

        // One read, each id once, in arrival order.
        #expect(table.batches == [["a", "b", "gone"]])
        #expect(try results[0].get() == photo)
        #expect(try results[1].get() == nil as Data?)
        #expect(Self.isNotFound(results[2], "gone"))
        // A repeat request for the same row gets the same answer.
        #expect(try results[3].get() == photo)
    }

    @Test
    func requestsArrivingDuringABatchShareTheNextOne() async throws {
        let table = ThumbnailTable(["a": Data([1]), "b": Data([2]), "c": Data([3])])
        let batcher = makeBatcher(table)
        table.holdNextBatch()

        let first = Task { @MainActor in try await batcher.thumbnail(localID: "a") }
        await table.waitUntilBatchEntered()
        let later = Task { @MainActor in await self.requestAll(["b", "c"], from: batcher) }
        // Let both later requests queue behind the held batch.
        try? await Task.sleep(for: .milliseconds(20))
        table.releaseBatch()

        #expect(try await first.value == Data([1]))
        let laterResults = await later.value
        #expect(try laterResults[0].get() == Data([2]))
        #expect(try laterResults[1].get() == Data([3]))
        #expect(table.batches == [["a"], ["b", "c"]])
    }

    @Test
    func aFailedBatchFailsItsRequestsAndTheNextRequestReadsAgain() async throws {
        let table = ThumbnailTable(["a": Data([1])])
        let batcher = makeBatcher(table)
        table.failNext = true

        let failed = await requestAll(["a", "b"], from: batcher)
        #expect(failed.allSatisfy { if case .failure(let error) = $0 { return error is StoreFailure } else { return false } })

        // Nothing was cached: the retry is a fresh read that succeeds.
        let retried = await requestAll(["a"], from: batcher)
        #expect(try retried[0].get() == Data([1]))
        #expect(table.batches == [["a", "b"], ["a"]])
    }

    // MARK: - Default batched reads (stores that don't override them)

    @Test
    func defaultBatchedReadsMatchTheSingleReads() async throws {
        let ada = Contact(localID: "ada", givenName: "Ada")
        let bob = Contact(localID: "bob", givenName: "Bob")
        let store = InMemoryContactStore(contacts: [ada, bob])
        await store.setImageData(Data([9]), thumbnail: Data([7]), for: "ada")

        let fetched = try await store.fetch(localIDs: ["ada", "gone", "bob", "ada"])
        #expect(Set(fetched.keys) == ["ada", "bob"])
        #expect(fetched["ada"]?.givenName == "Ada")

        let thumbnails = try await store.loadThumbnailImageData(localIDs: ["ada", "bob", "gone"])
        #expect(Set(thumbnails.keys) == ["ada", "bob"])
        #expect(thumbnails["ada"] == .some(Data([7])))
        #expect(thumbnails["bob"] == .some(nil))
    }

    @Test
    func adapterBatchesSplitAtTheQueryLimitWithoutRepeats() {
        let ids = (0..<(CNContactStoreAdapter.maximumBatchSize + 10)).map { "id\($0)" }
        let batches = CNContactStoreAdapter.batches(of: ids + ["id0", "id1"])
        #expect(batches.count == 2)
        #expect(batches[0].count == CNContactStoreAdapter.maximumBatchSize)
        #expect(batches.joined().map { $0 } == ids)
        #expect(CNContactStoreAdapter.batches(of: []).isEmpty)
    }

    // MARK: - ContactWorkingSet

    /// The array edits `ContactWorkingSet` replaced, kept here as the
    /// reference it must match.
    private static func referenceUpsert(_ contact: Contact, at localID: String, in array: inout [Contact]) {
        if let index = array.firstIndex(where: { $0.localID == localID }) {
            array[index] = contact
        } else {
            array.append(contact)
        }
    }

    @Test
    func workingSetMakesTheSameEditsAsTheArrayCode() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            // A small id space so replaces, removes, re-adds, duplicates, and
            // records that come back under another id all happen often.
            let ids = ["a", "b", "c", "d", "e"]
            var reference = (0..<Int.random(in: 0...6, using: &rng)).map { n in
                Contact(localID: ids.randomElement(using: &rng)!, givenName: "seed\(n)")
            }
            var working = ContactWorkingSet(reference)
            for step in 0..<12 {
                let id = ids.randomElement(using: &rng)!
                if Bool.random(using: &rng) {
                    let carriedID = Int.random(in: 0..<5, using: &rng) == 0 ? ids.randomElement(using: &rng)! : id
                    let fresh = Contact(localID: carriedID, givenName: "step\(step)")
                    Self.referenceUpsert(fresh, at: id, in: &reference)
                    working.upsert(fresh, at: id)
                } else {
                    reference.removeAll { $0.localID == id }
                    working.remove(localID: id)
                }
                #expect(working.contacts == reference)
            }
        }
    }

    // MARK: - Batched delta apply

    @Test
    func aChangeDeltaReadsItsUpdatedRecordsInOneBatch() async throws {
        let inner = InMemoryContactStore(contacts: [
            Contact(localID: "a", givenName: "Ada"),
            Contact(localID: "b", givenName: "Bob"),
            Contact(localID: "c", givenName: "Cy"),
        ])
        let store = BatchCountingContactStore(inner)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, notificationCenter: center)
        await repository.reload()

        try await inner.save(Contact(localID: "a", givenName: "Ada", jobTitle: "Updated"))
        try await inner.delete(localID: "b")
        _ = try await inner.create(Contact(givenName: "New"))
        let created = try #require(try await inner.fetchAll().first { $0.givenName == "New" })
        try await inner.delete(localID: "c")

        await post(ContactChangeSet(
            changes: [
                .updated(localID: "a"),
                // Updated, then deleted: settles absent.
                .updated(localID: "b"), .deleted(localID: "b"),
                // Deleted, then updated (a re-add): the record's current state wins,
                // which here is gone.
                .deleted(localID: "c"), .updated(localID: "c"),
                .updated(localID: created.localID),
            ],
            newToken: Data(),
            requiresFullReload: false
        ), to: repository, on: center)

        #expect(await store.batchFetchCalls == 1)
        #expect(await store.singleFetchCalls == 0)
        #expect(repository.contact(localID: "a")?.jobTitle == "Updated")
        #expect(repository.contact(localID: "b") == nil)
        #expect(repository.contact(localID: "c") == nil)
        #expect(repository.contact(localID: created.localID)?.givenName == "New")
        #expect(repository.contacts.count == 2)
        #expect(Set(repository.contacts.map(\.localID)) == ["a", created.localID])
    }

    @Test
    func aDeleteThenReAddSettlesPresent() async throws {
        let inner = InMemoryContactStore(contacts: [Contact(localID: "a", givenName: "Ada")])
        let store = BatchCountingContactStore(inner)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, notificationCenter: center)
        await repository.reload()

        try await inner.save(Contact(localID: "a", givenName: "Ada", jobTitle: "Back"))
        await post(ContactChangeSet(
            changes: [.deleted(localID: "a"), .updated(localID: "a")],
            newToken: Data(),
            requiresFullReload: false
        ), to: repository, on: center)

        #expect(repository.contact(localID: "a")?.jobTitle == "Back")
    }

    @Test
    func aFailedBatchFallsBackToOneReadPerRecord() async throws {
        let inner = InMemoryContactStore(contacts: [
            Contact(localID: "a", givenName: "Ada"),
            Contact(localID: "b", givenName: "Bob"),
        ])
        let store = BatchCountingContactStore(inner)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, notificationCenter: center)
        await repository.reload()

        try await inner.save(Contact(localID: "a", givenName: "Ada", jobTitle: "Updated"))
        try await inner.save(Contact(localID: "b", givenName: "Bob", jobTitle: "Updated"))
        await store.failBatchFetches()
        await store.failSingleFetch(of: "b")

        await post(ContactChangeSet(
            changes: [.updated(localID: "a"), .updated(localID: "b")],
            newToken: Data(),
            requiresFullReload: false
        ), to: repository, on: center)

        #expect(await store.batchFetchCalls == 1)
        #expect(await store.singleFetchCalls == 2)
        // "a" re-read on its own; "b"'s own read failed, so its cached record stays.
        #expect(repository.contact(localID: "a")?.jobTitle == "Updated")
        #expect(repository.contact(localID: "b")?.jobTitle == "")
    }

    // MARK: - Batched thumbnails through the repository

    @Test
    func listRowsAskingTogetherCostOneThumbnailRead() async throws {
        let inner = InMemoryContactStore(contacts: [
            Contact(localID: "a", givenName: "Ada"),
            Contact(localID: "b", givenName: "Bob"),
            Contact(localID: "c", givenName: "Cy"),
        ])
        await inner.setImageData(Data([1]), thumbnail: Data([10]), for: "a")
        await inner.setImageData(Data([2]), thumbnail: Data([20]), for: "c")
        let store = BatchCountingContactStore(inner)
        let repository = ContactsRepository(contacts: store, notificationCenter: NotificationCenter())
        await repository.reload()

        let ids = repository.contacts.map(\.contactID)
        let tasks = ids.map { id in
            Task { @MainActor in try await repository.contactPhotoData(for: id, kind: .thumbnail)?.data }
        }
        var photos: [Data?] = []
        for task in tasks { photos.append(try await task.value) }

        #expect(await store.batchThumbnailCalls == 1)
        #expect(await store.singleThumbnailCalls == 0)
        let byID = Dictionary(uniqueKeysWithValues: zip(repository.contacts.map(\.localID), photos))
        #expect(byID["a"] == .some(Data([10])))
        #expect(byID["b"] == .some(nil))
        #expect(byID["c"] == .some(Data([20])))
    }

    // MARK: - Early sidecar walk

    private func reconciled(localID: String, uuid: String, given: String) -> Contact {
        Contact(
            localID: localID,
            givenName: given,
            urlAddresses: [LabeledValue(label: "g", value: "\(SidecarKey.guessWhoContactURLPrefix)\(uuid)")]
        )
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    @Test
    func theCorpusWalkRunsDuringTheFetchAndIsNotRepeated() async {
        let inner = InMemoryContactStore(contacts: [
            reconciled(localID: "amy", uuid: "eeeeeeee-0000-0000-0000-000000000001", given: "Amy"),
        ])
        let store = GatedFetchAllContactStore(inner)
        let counting = ScanCountingSidecarStore(wrapping: InMemorySidecarStore())
        let sync = GuessWhoSync(contacts: inner, events: InMemoryEventStore(), sidecars: counting, deviceID: "device-test")
        let repository = ContactsRepository(contacts: store, sync: sync, notificationCenter: NotificationCenter())

        let walksBefore = counting.allKeysCount
        await store.arm()
        let reload = Task { @MainActor in await repository.reload() }
        await store.waitUntilEntered()
        // The walk starts while the fetch is still parked.
        await waitUntil { counting.allKeysCount > walksBefore }
        #expect(counting.allKeysCount == walksBefore + 1)
        await store.openGate()
        _ = await reload.value

        #expect(counting.allKeysCount == walksBefore + 1)
        #expect(repository.earlyWalkUseCount == 1)
    }

    @Test
    func aLocalWriteDuringTheFetchMakesTheReloadWalkAgain() async throws {
        let amyUUID = "eeeeeeee-0000-0000-0000-000000000001"
        let zoeUUID = "eeeeeeee-0000-0000-0000-000000000002"
        let inner = InMemoryContactStore(contacts: [
            reconciled(localID: "amy", uuid: amyUUID, given: "Amy"),
            reconciled(localID: "zoe", uuid: zoeUUID, given: "Zoe"),
        ])
        let store = GatedFetchAllContactStore(inner)
        let counting = ScanCountingSidecarStore(wrapping: InMemorySidecarStore())
        let sync = GuessWhoSync(contacts: inner, events: InMemoryEventStore(), sidecars: counting, deviceID: "device-test")
        let repository = ContactsRepository(contacts: store, sync: sync, notificationCenter: NotificationCenter())
        repository.sortOrder = .lastViewed

        let walksBefore = counting.allKeysCount
        await store.arm()
        let reload = Task { @MainActor in await repository.reload() }
        await store.waitUntilEntered()
        await waitUntil { counting.allKeysCount > walksBefore }
        // This device views Zoe while Contacts is still answering.
        try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: zoeUUID), now: Date())
        await store.openGate()
        _ = await reload.value

        #expect(repository.earlyWalkUseCount == 0)
        #expect(counting.allKeysCount == walksBefore + 2)
        // The second walk saw the stamp, so Zoe sorts first.
        #expect(repository.people.map(\.localID) == ["zoe", "amy"])
    }

    @Test
    func aStoppedCorpusWalkReadsNothing() throws {
        let counting = ScanCountingSidecarStore(wrapping: InMemorySidecarStore())
        let sync = GuessWhoSync(
            contacts: InMemoryContactStore(), events: InMemoryEventStore(), sidecars: counting, deviceID: "device-test")
        try sync.stampContactTimestamp(
            .viewed, at: SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001"), now: Date())
        let scansBefore = counting.scanCount

        #expect(throws: CorpusWalkStopped.self) { try sync.contactReloadProjection(shouldStop: { true }) }
        #expect(counting.scanCount == scansBefore)
        // Not stopped, the same walk reads the corpus.
        _ = try sync.contactReloadProjection()
        #expect(counting.scanCount > scansBefore)
    }

    @Test
    func aStoppedLocalFileSystemCorpusWalkThrows() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gw-walk-stop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileSystemSidecarStore(root: root, coordinatesUbiquitousAccess: false)
        let sync = GuessWhoSync(
            contacts: InMemoryContactStore(), events: InMemoryEventStore(), sidecars: store, deviceID: "device-test")
        try sync.stampContactTimestamp(
            .viewed, at: SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001"), now: Date())

        #expect(throws: CorpusWalkStopped.self) { try sync.contactReloadProjection(shouldStop: { true }) }
        let projection = try sync.contactReloadProjection()
        #expect(projection.timestamps?.count == 1)
    }

    @Test
    func aSidecarChangeDuringTheFetchStopsTheEarlyWalk() async throws {
        let inner = InMemoryContactStore(contacts: [
            reconciled(localID: "amy", uuid: "eeeeeeee-0000-0000-0000-000000000001", given: "Amy"),
        ])
        let store = GatedFetchAllContactStore(inner)
        let sidecars = BlockingListingSidecarStore()
        let sync = GuessWhoSync(contacts: inner, events: InMemoryEventStore(), sidecars: sidecars, deviceID: "device-test")
        try sync.stampContactTimestamp(
            .viewed, at: SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001"), now: Date())
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, sync: sync, notificationCenter: center)

        sidecars.blockNextListing()
        await store.arm()
        let reload = Task { @MainActor in await repository.reload() }
        await store.waitUntilEntered()
        let walk = try #require(repository.pendingEarlyWalk)
        #expect(sidecars.waitUntilListingBlocked())
        let readsBefore = sidecars.readCount

        // Another device's change arrives while Contacts is still answering.
        center.post(
            name: .guessWhoSidecarsDidChange,
            object: nil,
            userInfo: [GuessWhoSidecarsDidChangeKey.changeSet:
                SidecarChangeSet(changedKeys: [SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001")])]
        )
        await waitUntil { walk.stop.isStopped }
        #expect(walk.stop.isStopped)
        // Still reading when stopped: no read was wasted.
        #expect(walk.report.earlyWalk == "stopped")

        sidecars.releaseListing()
        // Stopped right after its listing: it reads no envelope.
        #expect(await walk.task.value == nil)
        #expect(sidecars.readCount == readsBefore)

        await store.openGate()
        #expect(await reload.value == .published(itemCount: 1))
        #expect(repository.earlyWalkUseCount == 0)
    }

    @Test
    func aStopReportsWhetherTheWalkWasStillRunning() {
        let running = CorpusWalkStop()
        #expect(running.stop())
        #expect(running.isStopped)

        let finished = CorpusWalkStop()
        finished.markFinished()
        #expect(!finished.stop())
        #expect(finished.isStopped)
    }

    @Test
    func aSidecarChangeAfterTheEarlyWalkFinishedReportsItsReadAsWasted() async throws {
        let inner = InMemoryContactStore(contacts: [
            reconciled(localID: "amy", uuid: "eeeeeeee-0000-0000-0000-000000000001", given: "Amy"),
        ])
        let store = GatedFetchAllContactStore(inner)
        let sync = GuessWhoSync(
            contacts: inner, events: InMemoryEventStore(), sidecars: InMemorySidecarStore(), deviceID: "device-test")
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, sync: sync, notificationCenter: center)

        await store.arm()
        let reload = Task { @MainActor in await repository.reload() }
        await store.waitUntilEntered()
        let walk = try #require(repository.pendingEarlyWalk)
        // The walk finishes while Contacts is still answering.
        #expect(await walk.task.value != nil)

        center.post(
            name: .guessWhoSidecarsDidChange,
            object: nil,
            userInfo: [GuessWhoSidecarsDidChangeKey.changeSet:
                SidecarChangeSet(changedKeys: [SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001")])]
        )
        await waitUntil { walk.stop.isStopped }
        #expect(walk.report.earlyWalk == "superseded")

        await store.openGate()
        #expect(await reload.value == .published(itemCount: 1))
        #expect(repository.earlyWalkUseCount == 0)
    }

    @Test
    func aSidecarChangeAfterTheFetchReportsTheUsedWalkAsDropped() async throws {
        let inner = InMemoryContactStore(contacts: [
            reconciled(localID: "amy", uuid: "eeeeeeee-0000-0000-0000-000000000001", given: "Amy"),
        ])
        let sidecars = BlockingListingSidecarStore()
        let sync = GuessWhoSync(contacts: inner, events: InMemoryEventStore(), sidecars: sidecars, deviceID: "device-test")
        try sync.stampContactTimestamp(
            .viewed, at: SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001"), now: Date())
        let store = GatedFetchAllContactStore(inner)
        let center = NotificationCenter()
        let repository = ContactsRepository(contacts: store, sync: sync, notificationCenter: center)

        // The early walk is held in its listing; then the fetch finishes, so
        // the reload consumes the walk and waits for it.
        sidecars.blockNextListing()
        await store.arm()
        let reload = Task { @MainActor in await repository.reload() }
        await store.waitUntilEntered()
        let walk = try #require(repository.pendingEarlyWalk)
        #expect(sidecars.waitUntilListingBlocked())
        await store.openGate()
        await waitUntil { repository.pendingEarlyWalk == nil }
        #expect(repository.pendingEarlyWalk == nil)

        // A change lands after the fetch, then the walk finishes.
        center.post(
            name: .guessWhoSidecarsDidChange,
            object: nil,
            userInfo: [GuessWhoSidecarsDidChangeKey.changeSet:
                SidecarChangeSet(changedKeys: [SidecarKey(kind: .contact, id: "eeeeeeee-0000-0000-0000-000000000001")])]
        )
        // The post's hop to the main actor is queued ahead of these yields.
        for _ in 0..<5 { await Task.yield() }
        #expect(!walk.stop.isStopped)
        sidecars.releaseListing()

        #expect(await reload.value == .published(itemCount: 1))
        #expect(repository.earlyWalkUseCount == 1)
        #expect(walk.report.earlyWalk == "dropped")
    }

    // MARK: - Launch prefetch

    @Test
    func theLaunchPrefetchFetchesOnlyWhenAccessIsAlreadyGranted() async {
        for (status, expectedFetches) in [
            (StoreAuthorizationStatus.authorized, 1),
            (.notDetermined, 0),
            (.denied, 0),
            (.restricted, 0),
        ] {
            let store = BatchCountingContactStore(InMemoryContactStore(contacts: [Contact(localID: "a")]))
            await store.setAuthorizationStatus(status)
            let repository = ContactsRepository(contacts: store, notificationCenter: NotificationCenter())

            await repository.prefetchForLaunch().value

            #expect(await store.fetchAllCalls == expectedFetches, "status \(status)")
            // The prefetch never publishes; only the reload does.
            #expect(repository.contacts.isEmpty)
            #expect(!repository.hasCompletedInitialLoad)
        }
    }

    // MARK: - List sort with precomputed keys

    @Test
    func precomputedSortKeysGiveTheSameOrderAsTheOldComparator() async throws {
        var rng = SystemRandomNumberGenerator()
        let given = ["Ada", "ada", "Émile", "Zoë", "", "Bob", "Chen"]
        let family = ["Smith", "smith", "Ångström", "", "O'Brien", "Zhang"]
        let orgs = ["", "Acme", "Zenith Labs"]
        var stamps: [String: Date] = [:]
        let contacts = (0..<80).map { n -> Contact in
            let uuid = String(format: "aaaaaaaa-0000-0000-0000-%012d", n)
            if Bool.random(using: &rng) {
                // A few share a timestamp, so the name tie-break runs too.
                stamps[uuid] = Date(timeIntervalSince1970: Double(Int.random(in: 0..<10, using: &rng)) * 3600)
            }
            return Contact(
                localID: "c\(n)",
                givenName: given.randomElement(using: &rng)!,
                familyName: family.randomElement(using: &rng)!,
                nickname: n % 7 == 0 ? "Nick" : "",
                organizationName: orgs.randomElement(using: &rng)!,
                urlAddresses: [LabeledValue(label: "g", value: "\(SidecarKey.guessWhoContactURLPrefix)\(uuid)")]
            )
        }
        let store = InMemoryContactStore(contacts: contacts)
        let sync = GuessWhoSync(
            contacts: store, events: InMemoryEventStore(), sidecars: InMemorySidecarStore(), deviceID: "device-test")
        for (uuid, date) in stamps {
            try sync.stampContactTimestamp(.viewed, at: SidecarKey(kind: .contact, id: uuid), now: date)
        }
        let repository = ContactsRepository(contacts: store, sync: sync, notificationCenter: NotificationCenter())
        await repository.reload()

        // The comparator on whole contacts, with the Contacts-identifier
        // tie-break the contact list cache added (so identically named
        // contacts order the same however they arrive).
        func oldNameOrdered(_ lhs: Contact, _ rhs: Contact, _ key: KeyPath<Contact, String>) -> Bool {
            let primary = lhs[keyPath: key].localizedCaseInsensitiveCompare(rhs[keyPath: key])
            if primary != .orderedSame { return primary == .orderedAscending }
            let display = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if display != .orderedSame { return display == .orderedAscending }
            return lhs.localID < rhs.localID
        }
        func viewed(_ contact: Contact) -> Date {
            SidecarKey.forContact(contact).flatMap { stamps[$0.id] } ?? .distantPast
        }
        let input = repository.contacts.filter { $0.contactType == .person }

        repository.sortOrder = .lastFirst
        #expect(repository.people.map(\.localID)
            == input.sorted { oldNameOrdered($0, $1, \.lastNameSortKey) }.map(\.localID))
        repository.sortOrder = .firstLast
        #expect(repository.people.map(\.localID)
            == input.sorted { oldNameOrdered($0, $1, \.firstNameSortKey) }.map(\.localID))
        repository.sortOrder = .lastViewed
        #expect(repository.people.map(\.localID) == input.sorted { lhs, rhs in
            let lt = viewed(lhs), rt = viewed(rhs)
            if lt != rt { return lt > rt }
            return oldNameOrdered(lhs, rhs, \.lastNameSortKey)
        }.map(\.localID))
    }

    // MARK: - Helpers

    /// Holds an observer token the observer's own block removes.
    private final class ObserverToken: @unchecked Sendable {
        var token: NSObjectProtocol?
    }

    private func post(_ changeSet: ContactChangeSet, to repository: ContactsRepository, on center: NotificationCenter) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let observer = ObserverToken()
            observer.token = center.addObserver(forName: .contactsRepositoryDidReload, object: repository, queue: nil) { _ in
                if let token = observer.token { center.removeObserver(token) }
                continuation.resume()
            }
            center.post(
                name: .guessWhoContactsDidChange,
                object: nil,
                userInfo: [GuessWhoContactsDidChangeKey.changeSet: changeSet]
            )
        }
    }
}

/// An in-memory sidecar store whose next `allKeys()` can be held open, so a
/// test can act while a corpus walk on another thread is mid-walk. Counts
/// envelope reads.
final class BlockingListingSidecarStore: SidecarStoreProtocol, @unchecked Sendable {
    private let inner = InMemorySidecarStore()
    private let lock = NSLock()
    private var blocksNext = false
    private var _readCount = 0
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)

    var readCount: Int { lock.lock(); defer { lock.unlock() }; return _readCount }

    func blockNextListing() { lock.lock(); blocksNext = true; lock.unlock() }
    func waitUntilListingBlocked() -> Bool { entered.wait(timeout: .now() + 2) == .success }
    func releaseListing() { release.signal() }

    func allKeys() throws -> [SidecarKey] {
        lock.lock()
        let blocks = blocksNext
        blocksNext = false
        lock.unlock()
        if blocks {
            entered.signal()
            release.wait()
        }
        return try inner.allKeys()
    }
    func read(_ key: SidecarKey) throws -> SidecarEnvelope? {
        lock.lock(); _readCount += 1; lock.unlock()
        return try inner.read(key)
    }
    func write(_ envelope: SidecarEnvelope, at key: SidecarKey) throws { try inner.write(envelope, at: key) }
    func delete(_ key: SidecarKey) throws { try inner.delete(key) }
    func downloadStatus(_ key: SidecarKey) -> SidecarDownloadStatus { inner.downloadStatus(key) }
    func requestDownload(_ key: SidecarKey) throws { try inner.requestDownload(key) }
    func writeBlob(_ data: Data, blobId: String, for key: SidecarKey) throws {
        try inner.writeBlob(data, blobId: blobId, for: key)
    }
    func readBlob(blobId: String, for key: SidecarKey) throws -> Data? { try inner.readBlob(blobId: blobId, for: key) }
    func deleteBlob(blobId: String, for key: SidecarKey) throws { try inner.deleteBlob(blobId: blobId, for: key) }
    func blobIds(for key: SidecarKey) throws -> [String] { try inner.blobIds(for: key) }
}

/// Forwards to an `InMemoryContactStore`, overriding the batched reads so a
/// test can count single vs. batched calls and make either fail.
actor BatchCountingContactStore: ContactStoreProtocol {
    struct InjectedFailure: Error {}

    private let inner: InMemoryContactStore
    private(set) var singleFetchCalls = 0
    private(set) var batchFetchCalls = 0
    private(set) var singleThumbnailCalls = 0
    private(set) var batchThumbnailCalls = 0
    private var failsBatchFetches = false
    private var failingSingleFetches: Set<String> = []

    init(_ inner: InMemoryContactStore) { self.inner = inner }

    func failBatchFetches() { failsBatchFetches = true }
    func failSingleFetch(of localID: String) { failingSingleFetches.insert(localID) }

    func fetch(localIDs: [String]) async throws -> [String: Contact] {
        batchFetchCalls += 1
        if failsBatchFetches { throw InjectedFailure() }
        return try await inner.fetch(localIDs: localIDs)
    }

    func fetch(localID: String) async throws -> Contact? {
        singleFetchCalls += 1
        if failingSingleFetches.contains(localID) { throw InjectedFailure() }
        return try await inner.fetch(localID: localID)
    }

    func loadThumbnailImageData(localIDs: [String]) async throws -> [String: Data?] {
        batchThumbnailCalls += 1
        return try await inner.loadThumbnailImageData(localIDs: localIDs)
    }

    func loadThumbnailImageData(localID: String) async throws -> Data? {
        singleThumbnailCalls += 1
        return try await inner.loadThumbnailImageData(localID: localID)
    }

    private(set) var fetchAllCalls = 0
    private var fetchAllTarget: (@Sendable () async throws -> [Contact])?
    func setAuthorizationStatus(_ status: StoreAuthorizationStatus) async {
        await inner.setAuthorizationStatus(status)
    }

    /// Send `fetchAll()` somewhere else, e.g. a real adapter's single-flight.
    func forwardFetchAll(to target: @escaping @Sendable () async throws -> [Contact]) {
        fetchAllTarget = target
    }

    func fetchAll() async throws -> [Contact] {
        fetchAllCalls += 1
        if let fetchAllTarget { return try await fetchAllTarget() }
        return try await inner.fetchAll()
    }
    func save(_ contact: Contact) async throws { try await inner.save(contact) }
    func delete(localID: String) async throws { try await inner.delete(localID: localID) }
    func create(_ contact: Contact) async throws -> Contact { try await inner.create(contact) }
    func contactsAuthorizationStatus() async -> StoreAuthorizationStatus { await inner.contactsAuthorizationStatus() }
    func requestContactsAccess() async -> StoreAccessResult { await inner.requestContactsAccess() }
    func changes(since token: Data?) async throws -> ContactChangeSet { try await inner.changes(since: token) }
    func loadImageData(localID: String) async throws -> Data? { try await inner.loadImageData(localID: localID) }
    func setImageData(localID: String, imageData: Data?) async throws {
        try await inner.setImageData(localID: localID, imageData: imageData)
    }
    func fetchAllGroups() async throws -> [ContactGroup] { try await inner.fetchAllGroups() }
    func fetchGroup(localID: String) async throws -> ContactGroup? { try await inner.fetchGroup(localID: localID) }
    func createGroup(name: String) async throws -> ContactGroup { try await inner.createGroup(name: name) }
    func renameGroup(localID: String, to name: String) async throws { try await inner.renameGroup(localID: localID, to: name) }
    func deleteGroup(localID: String) async throws { try await inner.deleteGroup(localID: localID) }
    func fetchMembers(ofGroup groupLocalID: String) async throws -> [Contact] {
        try await inner.fetchMembers(ofGroup: groupLocalID)
    }
    func fetchGroupMemberships(contactLocalID: String) async throws -> [ContactGroup] {
        try await inner.fetchGroupMemberships(contactLocalID: contactLocalID)
    }
    func addMember(contactLocalID: String, toGroup groupLocalID: String) async throws {
        try await inner.addMember(contactLocalID: contactLocalID, toGroup: groupLocalID)
    }
    func removeMember(contactLocalID: String, fromGroup groupLocalID: String) async throws {
        try await inner.removeMember(contactLocalID: contactLocalID, fromGroup: groupLocalID)
    }
    func fetchMemberLocalIDs(ofGroup groupLocalID: String) async throws -> [String] {
        try await inner.fetchMemberLocalIDs(ofGroup: groupLocalID)
    }
}
