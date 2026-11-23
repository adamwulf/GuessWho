#if targetEnvironment(simulator)
import Contacts
import Foundation
import GuessWhoLogging
import GuessWhoSync
import GuessWhoSyncObjC

/// Simulator-only Contacts change-history measurements for the contact
/// startup cache (`--startup-bench --bench-history-experiments`). Like the
/// rest of `StartupBenchmark`, the whole file is compiled only for the iOS
/// Simulator, so no device or Mac Catalyst build contains it.
///
/// It times what a launch from a saved contact list would pay to bring that
/// list up to date: reading `currentHistoryToken`, fetching the change history
/// since a token (an empty delta, a delta after K edits, and a delta from a
/// token taken at the start of the run), and re-reading the changed contacts in
/// one batched unified query. Each variant runs three times; results are
/// `bench history experiment` lines with the variant, median / min / first
/// time, and counts only (never names or contact data).
///
/// The K-edit variants WRITE to Contacts: each try appends a "." to, or
/// removes it from, the `jobTitle` of K synthetic seeded contacts (one save per
/// contact, without the app's transaction author, so the edits show up in the
/// history as another app's would), and the run strips every "." it added at
/// the end. Like the seeder, the edits refuse to run unless this simulator's
/// UDID equals `--bench-history-udid <udid>` and its device name starts with
/// `GuessWho-StartupBench`; the read-only variants run either way.
extension StartupBenchmark {
    static var isHistoryExperimentRun: Bool {
        ProcessInfo.processInfo.arguments.contains("--bench-history-experiments")
    }

    fileprivate static let historyLog = GuessWhoLog.logger("app.startup-bench")

    static func runHistoryExperiments() async {
        let editsAllowed = historyEditsAllowed()
        await Task.detached(priority: .userInitiated) {
            // Let the launch's own work finish first, as the fetch experiments do.
            try? await Task.sleep(for: .seconds(2))
            await HistoryExperiments(editsAllowed: editsAllowed).run()
        }.value
    }

    /// The same guard as `seedAndExit`: this simulator's UDID must equal the
    /// requested one and its name must carry the benchmark prefix.
    private static func historyEditsAllowed() -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        let environment = ProcessInfo.processInfo.environment
        let simulatorUDID = environment["SIMULATOR_UDID"] ?? ""
        let simulatorName = environment["SIMULATOR_DEVICE_NAME"] ?? ""
        var requestedUDID = ""
        if let index = arguments.firstIndex(of: "--bench-history-udid"), index + 1 < arguments.count {
            requestedUDID = arguments[index + 1]
        }
        guard !simulatorUDID.isEmpty, simulatorUDID == requestedUDID,
              simulatorName.hasPrefix(deviceNamePrefix) else {
            historyLog.error("bench history edits refused: not the benchmark simulator", [
                "requestedUDID": requestedUDID,
                "simulatorUDID": simulatorUDID,
                "simulatorName": simulatorName,
            ])
            return false
        }
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            historyLog.error("bench history edits refused: Contacts access not granted")
            return false
        }
        return true
    }
}

/// One run of the history experiments, on its own `CNContactStore`.
private final class HistoryExperiments {
    /// The app's transaction author (`CNContactStoreAdapter.transactionAuthor`,
    /// package-internal).
    private static let appAuthor = "com.milestonemade.guesswho"

    /// A copy of `CNContactStoreAdapter.keys` (package-internal), as in
    /// `runFetchExperiments`.
    private let fullKeys: [CNKeyDescriptor] = [
        CNContactTypeKey, CNContactNamePrefixKey, CNContactGivenNameKey, CNContactMiddleNameKey,
        CNContactFamilyNameKey, CNContactPreviousFamilyNameKey, CNContactNameSuffixKey,
        CNContactNicknameKey, CNContactPhoneticGivenNameKey, CNContactPhoneticMiddleNameKey,
        CNContactPhoneticFamilyNameKey, CNContactJobTitleKey, CNContactDepartmentNameKey,
        CNContactOrganizationNameKey, CNContactPhoneticOrganizationNameKey, CNContactNoteKey,
        CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactPostalAddressesKey,
        CNContactUrlAddressesKey, CNContactBirthdayKey, CNContactNonGregorianBirthdayKey,
        CNContactDatesKey, CNContactSocialProfilesKey, CNContactInstantMessageAddressesKey,
        CNContactRelationsKey, CNContactImageDataAvailableKey,
    ].map { $0 as CNKeyDescriptor }

    private static let tries = 3
    /// After the edits, how long to wait before timing: the app's own change
    /// watcher reacts to the same edits (a history read, a batched re-read, a
    /// list update), and that work should not overlap the timed reads.
    private static let settle: Duration = .seconds(3)

    private let store = CNContactStore()
    private let editsAllowed: Bool
    private let log = StartupBenchmark.historyLog

    init(editsAllowed: Bool) {
        self.editsAllowed = editsAllowed
    }

    func run() async {
        let started = DispatchTime.now().uptimeNanoseconds
        // Variant f's "old" token: taken before anything else in this run.
        let runStartToken = store.currentHistoryToken

        // a. The token read on its own.
        var tokenBytes = 0
        let tokenTimes = (0..<Self.tries).map { _ in
            Self.time { tokenBytes = self.store.currentHistoryToken?.count ?? 0 }
        }
        report("a.currentHistoryToken", tokenTimes, ["tokenBytes": tokenBytes])

        // b–d. An empty delta: the history since a token read just before.
        let emptyDeltaVariants: [(name: String, unify: Bool, excludeOwnWrites: Bool)] = [
            ("b.emptyDelta", true, true),
            ("c.emptyDeltaNoExcludedAuthors", true, false),
            ("d.emptyDeltaNotUnified", false, true),
        ]
        for variant in emptyDeltaVariants {
            var result = HistoryResult()
            let times = (0..<Self.tries).map { _ in
                let token = store.currentHistoryToken
                return Self.time {
                    result = self.fetch(since: token, unify: variant.unify, excludeOwnWrites: variant.excludeOwnWrites)
                }
            }
            report(variant.name, times, result.fields)
        }

        guard editsAllowed else {
            log.notice("bench history experiments finished", [
                "edits": "refused", "durationMs": LoadTiming.milliseconds(since: started),
            ])
            return
        }
        let synthetic = syntheticIdentifiers(limit: 50)
        guard synthetic.count == 50 else {
            log.error("bench history edits skipped: too few synthetic contacts", ["found": synthetic.count])
            return
        }

        // e. K edits, then the history since the token read before them.
        var touched = Set<String>()
        for k in [5, 50] {
            let targets = Array(synthetic.prefix(k))
            var writeTimes: [Double] = [], unifiedTimes: [Double] = []
            var notUnifiedTimes: [Double] = [], rereadTimes: [Double] = []
            var saved = 0, reread = 0
            var unified = HistoryResult(), notUnified = HistoryResult()
            for attempt in 0..<Self.tries {
                let beforeEdits = store.currentHistoryToken
                writeTimes.append(Self.time { saved = self.toggleTrailingPeriod(targets) })
                touched.formUnion(targets)
                try? await Task.sleep(for: Self.settle)
                // Alternate which read goes first so neither always gets the
                // other's warm-up.
                if attempt % 2 == 0 {
                    unifiedTimes.append(Self.time { unified = self.fetch(since: beforeEdits) })
                    notUnifiedTimes.append(Self.time { notUnified = self.fetch(since: beforeEdits, unify: false) })
                } else {
                    notUnifiedTimes.append(Self.time { notUnified = self.fetch(since: beforeEdits, unify: false) })
                    unifiedTimes.append(Self.time { unified = self.fetch(since: beforeEdits) })
                }
                rereadTimes.append(Self.time { reread = self.reread(unified.distinctIdentifiers) })
            }
            report("e.k\(k).write", writeTimes, ["saved": saved])
            report("e.k\(k).fetchUnified", unifiedTimes, unified.fields)
            report("e.k\(k).fetchNotUnified", notUnifiedTimes, notUnified.fields)
            report("e.k\(k).rereadBatched", rereadTimes, ["contacts": reread])
        }

        // f. The history since the token taken at the start of the run, which
        // spans every edit above.
        var oldUnified = HistoryResult(), oldNotUnified = HistoryResult()
        var oldUnifiedTimes: [Double] = [], oldNotUnifiedTimes: [Double] = [], oldRereadTimes: [Double] = []
        var oldReread = 0
        for attempt in 0..<Self.tries {
            if attempt % 2 == 0 {
                oldUnifiedTimes.append(Self.time { oldUnified = self.fetch(since: runStartToken) })
                oldNotUnifiedTimes.append(Self.time { oldNotUnified = self.fetch(since: runStartToken, unify: false) })
            } else {
                oldNotUnifiedTimes.append(Self.time { oldNotUnified = self.fetch(since: runStartToken, unify: false) })
                oldUnifiedTimes.append(Self.time { oldUnified = self.fetch(since: runStartToken) })
            }
            oldRereadTimes.append(Self.time { oldReread = self.reread(oldUnified.distinctIdentifiers) })
        }
        report("f.oldToken.fetchUnified", oldUnifiedTimes, oldUnified.fields)
        report("f.oldToken.fetchNotUnified", oldNotUnifiedTimes, oldNotUnified.fields)
        report("f.oldToken.rereadBatched", oldRereadTimes, ["contacts": oldReread])

        let restored = restoreJobTitles(Array(touched))
        log.notice("bench history experiments finished", [
            "edits": "done",
            "touchedContacts": touched.count,
            "restoredContacts": restored,
            "durationMs": LoadTiming.milliseconds(since: started),
        ])
    }

    // MARK: - Reads

    /// The history since `token`. The defaults are the adapter's own request
    /// (`CNContactStoreAdapter.changes(since:)`).
    private func fetch(since token: Data?, unify: Bool = true, excludeOwnWrites: Bool = true) -> HistoryResult {
        let request = CNChangeHistoryFetchRequest()
        request.startingToken = token
        if excludeOwnWrites {
            request.excludedTransactionAuthors = [Self.appAuthor]
        }
        request.includeGroupChanges = false
        if !unify {
            request.shouldUnifyResults = false
        }
        var newToken: NSData?
        var error: NSError?
        let events = GWSyncFetchContactChangeHistory(store, request, &newToken, &error)
        if let error {
            log.error("bench history fetch failed", error.logContext())
            return HistoryResult()
        }
        let counter = HistoryEventCounter()
        for event in events ?? [] {
            event.accept(counter)
        }
        return HistoryResult(events: events?.count ?? 0, counter: counter)
    }

    /// One batched unified read of `identifiers` with every key the app
    /// fetches, as the delta re-read does.
    private func reread(_ identifiers: [String]) -> Int {
        guard !identifiers.isEmpty else { return 0 }
        let predicate = CNContact.predicateForContacts(withIdentifiers: identifiers)
        do {
            return try store.unifiedContacts(matching: predicate, keysToFetch: fullKeys).count
        } catch {
            log.error("bench history re-read failed", error.logContext())
            return 0
        }
    }

    /// The first `limit` seeded contacts, recognized by the seeder's
    /// `.example.com` email domains (the simulator's own sample contacts
    /// don't use it).
    private func syntheticIdentifiers(limit: Int) -> [String] {
        var identifiers: [String] = []
        let request = CNContactFetchRequest(keysToFetch: [CNContactEmailAddressesKey as CNKeyDescriptor])
        do {
            try store.enumerateContacts(with: request) { contact, stop in
                if contact.emailAddresses.contains(where: { ($0.value as String).hasSuffix(".example.com") }) {
                    identifiers.append(contact.identifier)
                }
                if identifiers.count == limit { stop.pointee = true }
            }
        } catch {
            log.error("bench history synthetic contact scan failed", error.logContext())
        }
        return identifiers
    }

    // MARK: - Writes

    /// Appends a "." to each contact's job title, or removes the one an earlier
    /// try added. One save per contact, with no transaction author, so each
    /// edit is its own transaction in the history, as another app's would be.
    private func toggleTrailingPeriod(_ identifiers: [String]) -> Int {
        var saved = 0
        for contact in jobTitles(identifiers) {
            guard let mutable = contact.mutableCopy() as? CNMutableContact else { continue }
            mutable.jobTitle = contact.jobTitle.hasSuffix(".")
                ? String(contact.jobTitle.dropLast())
                : contact.jobTitle + "."
            let request = CNSaveRequest()
            request.update(mutable)
            do {
                try store.execute(request)
                saved += 1
            } catch {
                log.error("bench history edit failed", error.logContext())
            }
        }
        return saved
    }

    /// Strips the "." the toggles left behind. The seeder's job titles never
    /// end in ".", so this restores each contact's original title.
    private func restoreJobTitles(_ identifiers: [String]) -> Int {
        let request = CNSaveRequest()
        var restored = 0
        for contact in jobTitles(identifiers) where contact.jobTitle.hasSuffix(".") {
            guard let mutable = contact.mutableCopy() as? CNMutableContact else { continue }
            mutable.jobTitle = String(contact.jobTitle.dropLast())
            request.update(mutable)
            restored += 1
        }
        guard restored > 0 else { return 0 }
        do {
            try store.execute(request)
        } catch {
            log.error("bench history restore failed", error.logContext())
            return 0
        }
        return restored
    }

    private func jobTitles(_ identifiers: [String]) -> [CNContact] {
        guard !identifiers.isEmpty else { return [] }
        let predicate = CNContact.predicateForContacts(withIdentifiers: identifiers)
        do {
            return try store.unifiedContacts(matching: predicate,
                                             keysToFetch: [CNContactJobTitleKey as CNKeyDescriptor])
        } catch {
            log.error("bench history job title read failed", error.logContext())
            return []
        }
    }

    // MARK: - Reporting

    private func report(_ variant: String, _ times: [Double], _ counts: [String: CustomStringConvertible]) {
        var fields = counts
        fields["variant"] = variant
        fields["medianMs"] = String(format: "%.2f", Self.median(times))
        fields["minMs"] = String(format: "%.2f", times.min() ?? 0)
        fields["firstMs"] = String(format: "%.2f", times.first ?? 0)
        fields["tries"] = times.count
        log.info("bench history experiment", fields)
    }

    private static func time(_ body: () -> Void) -> Double {
        let started = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

/// What one history fetch returned, as counts (the identifiers are kept only
/// for the re-read and never logged).
private struct HistoryResult {
    var events = 0
    var adds = 0
    var updates = 0
    var deletes = 0
    var drops = 0
    var distinctIdentifiers: [String] = []

    init() {}

    init(events: Int, counter: HistoryEventCounter) {
        self.events = events
        adds = counter.adds
        updates = counter.updates
        deletes = counter.deletes
        drops = counter.drops
        var seen = Set<String>()
        distinctIdentifiers = counter.identifiers.filter { seen.insert($0).inserted }
    }

    var fields: [String: CustomStringConvertible] {
        [
            "events": events,
            "adds": adds,
            "updates": updates,
            "deletes": deletes,
            "drops": drops,
            "contacts": distinctIdentifiers.count,
        ]
    }
}

/// Counts each kind of change-history event, in history order.
private final class HistoryEventCounter: NSObject, CNChangeHistoryEventVisitor {
    var adds = 0
    var updates = 0
    var deletes = 0
    var drops = 0
    var identifiers: [String] = []

    func visit(_ event: CNChangeHistoryDropEverythingEvent) {
        drops += 1
    }

    func visit(_ event: CNChangeHistoryAddContactEvent) {
        adds += 1
        identifiers.append(event.contact.identifier)
    }

    func visit(_ event: CNChangeHistoryUpdateContactEvent) {
        updates += 1
        identifiers.append(event.contact.identifier)
    }

    func visit(_ event: CNChangeHistoryDeleteContactEvent) {
        deletes += 1
    }
}
#endif
