#if canImport(EventKit)
import EventKit
import Foundation
import Logging

// `@unchecked Sendable`: the adapter holds one immutable, thread-safe EventKit
// store. Its window-flight/cache state is isolated by one `NSCondition`; the
// observer token is installed during init and touched again only in deinit.
// That is the basis for the unchecked conformance; it lets
// `requestEventsAccess()` be `async` (it awaits EventKit's permission prompt)
// without the caller's `sending`-check flagging a data race when it hops off
// the caller's actor. Mirrors the rationale behind `GuessWhoSync`'s own
// `@unchecked Sendable`.
public final class EKEventStoreAdapter: EventStoreProtocol, @unchecked Sendable {
    private let store: EKEventStore

    /// Injectable only so tests can count and gate the exact expensive
    /// `events(matching:)` boundary without reading the developer's calendars.
    typealias FetchEventsWork = @Sendable (EKEventStore, DateInterval) throws -> [Event]
    /// Injectable only so tests can feed `fetch(eventKitID:)` several copies
    /// of one event without reading the developer's calendars. Returns every
    /// converted EventKit copy for the identifier, uncollapsed.
    typealias FetchEventCopiesWork = @Sendable (EKEventStore, String) -> [Event]
    /// Injectable write seams so tests can prove edits resolve through the
    /// same deterministic primary-copy rule as reads without touching the
    /// developer's calendars.
    typealias FetchEventsForUpdateWork = @Sendable (EKEventStore, String) throws -> [EKEvent]
    typealias SaveEventsWork = @Sendable (EKEventStore, [EKEvent]) throws -> Void
    /// Injectable only so tests can prove the calendar listing is gated on
    /// read access without reading the developer's calendars.
    typealias FetchCalendarsWork = @Sendable (EKEventStore) -> [EventCalendar]
    typealias AuthorizationStatusWork = @Sendable () -> StoreAuthorizationStatus
    private let fetchEventsWork: FetchEventsWork
    private let fetchEventCopiesWork: FetchEventCopiesWork
    private let fetchEventsForUpdateWork: FetchEventsForUpdateWork
    private let saveEventsWork: SaveEventsWork
    private let fetchCalendarsWork: FetchCalendarsWork
    private let authorizationStatusWork: AuthorizationStatusWork
    /// The ONE lock + generation both window caches share (FIX 2). Because a
    /// single lock guards both, `invalidateCaches` bumps the generation and
    /// clears the raw window cache AND the attendee index inside one critical
    /// section — atomically. A concurrent lookup can never slip between the two
    /// clears and observe one cache invalidated while the other still serves a
    /// pre-invalidation snapshot (split state).
    private let cacheClock: WindowCacheClock
    private let windowFetches: EventWindowFetchCoordinator
    /// DL-2 attendee/location index cache. Shares the exact same `cacheClock`
    /// lock + generation and single-flight discipline as `windowFetches`, but
    /// the cached value is the prebuilt attendee-email + location index for the
    /// window instead of the raw batch. Because both caches gate on that one
    /// shared generation, an app-initiated write, store change, or authorization
    /// transition invalidating through `invalidateCaches` clears BOTH atomically
    /// — one can never be left holding stale data while the other is refreshed.
    private let attendeeIndex: WindowSingleFlightCache<AttendeeWindowIndex>
    private let notificationCenter: NotificationCenter
    private var eventStoreChangedObserver: NSObjectProtocol?

    /// The single, adapter-level authorization baseline that drives cache
    /// invalidation on a TCC transition. Guarded by `authorizationLock` so
    /// concurrent differing-status observations resolve against one serialized
    /// value instead of two independently-tracked per-coordinator baselines.
    private let authorizationLock = NSLock()
    private var lastObservedAuthorization: StoreAuthorizationStatus?

    /// One start/finish pair per underlying EventKit enumeration. The UUID and
    /// exact interval let a launch log correlate this adapter work with the
    /// repository's trigger breadcrumbs without relying on a profiler stack.
    fileprivate static let fetchLog = Logger(label: "sync.eventkit-fetch")

    public convenience init(store: EKEventStore = EKEventStore()) {
        self.init(
            store: store,
            notificationCenter: .default,
            fetchEventsWork: { store, interval in
                try Self.fetchEventsDirectly(store: store, interval: interval)
            },
            fetchEventCopiesWork: { store, eventKitID in
                Self.fetchEventCopiesDirectly(store: store, eventKitID: eventKitID)
            },
            fetchCalendarsWork: { store in
                Self.fetchCalendarsDirectly(store: store)
            },
            authorizationStatusWork: {
                Self.mapAuthorization(EKEventStore.authorizationStatus(for: .event))
            }
        )
    }

    /// Store-free test seam for the blocking EventKit enumeration, the
    /// single-event lookup, the calendar listing, and access status.
    /// Production always uses the public convenience initializer.
    init(
        store: EKEventStore = EKEventStore(),
        notificationCenter: NotificationCenter,
        cacheLifetime: TimeInterval = 20,
        fetchEventsWork: @escaping FetchEventsWork,
        fetchEventCopiesWork: @escaping FetchEventCopiesWork = { store, eventKitID in
            EKEventStoreAdapter.fetchEventCopiesDirectly(store: store, eventKitID: eventKitID)
        },
        fetchEventsForUpdateWork: @escaping FetchEventsForUpdateWork = { store, eventKitID in
            try EKEventStoreAdapter.fetchEventsForUpdateDirectly(store: store, eventKitID: eventKitID)
        },
        saveEventsWork: @escaping SaveEventsWork = { store, events in
            for event in events {
                try store.save(event, span: .thisEvent, commit: true)
            }
        },
        fetchCalendarsWork: @escaping FetchCalendarsWork = { store in
            EKEventStoreAdapter.fetchCalendarsDirectly(store: store)
        },
        authorizationStatusWork: @escaping AuthorizationStatusWork
    ) {
        self.store = store
        self.fetchEventsWork = fetchEventsWork
        self.fetchEventCopiesWork = fetchEventCopiesWork
        self.fetchEventsForUpdateWork = fetchEventsForUpdateWork
        self.saveEventsWork = saveEventsWork
        self.fetchCalendarsWork = fetchCalendarsWork
        self.authorizationStatusWork = authorizationStatusWork
        // One shared clock (single lock + generation) drives both caches so
        // their invalidation is atomic. Built first because both coordinators
        // take it at construction and register their clear closures with it.
        let clock = WindowCacheClock()
        self.cacheClock = clock
        self.windowFetches = EventWindowFetchCoordinator(
            clock: clock,
            cacheLifetime: cacheLifetime,
            maximumCacheEntries: 4
        )
        // Non-expiring (invalidation-only): the attendee/location index must
        // survive the whole launch — one raw walk per window until an explicit
        // invalidation (store change, auth transition, or adapter write) — NOT
        // re-walk on the window cache's short TTL. The raw window coordinator
        // keeps its `cacheLifetime` TTL; this cache ignores it by design. Both,
        // however, share `clock`'s single lock + generation, so invalidation of
        // one is invalidation of both, atomically.
        self.attendeeIndex = WindowSingleFlightCache<AttendeeWindowIndex>(
            name: "EventKit attendee index",
            clock: clock,
            cacheLifetime: nil,
            maximumCacheEntries: 4
        )
        self.notificationCenter = notificationCenter
        self.eventStoreChangedObserver = nil
        self.eventStoreChangedObserver = notificationCenter.addObserver(
            forName: .EKEventStoreChanged,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.invalidateCaches(reason: "EKEventStoreChanged")
        }
    }

    deinit {
        if let eventStoreChangedObserver {
            notificationCenter.removeObserver(eventStoreChangedObserver)
        }
    }

    // MARK: - Cache invalidation

    /// The single hook every cache-clearing event routes through, so the raw
    /// window coordinator and the attendee/location index can never drift
    /// apart. Every caller that invalidates — the `.EKEventStoreChanged`
    /// observer, the access-request before-guard, and every adapter-initiated
    /// `createEvent` / `updateEvent` write — clears BOTH here. Adding a future
    /// cache means registering it with `cacheClock`, not hunting every write
    /// site.
    ///
    /// One call to `cacheClock.invalidate` bumps the shared generation and
    /// clears every registered cache under the shared lock, so the two caches
    /// flip together atomically — a concurrent lookup can never observe the
    /// window cache invalidated while the attendee index still serves a
    /// pre-invalidation snapshot.
    private func invalidateCaches(reason: String) {
        cacheClock.invalidate(reason: reason)
    }

    /// Centralized authorization-transition tracking. One `lastObservedAuthorization`
    /// value, guarded by one lock at the adapter level, decides whether an
    /// observation is an edge — and on any edge (grant → revoke or revoke →
    /// grant) it clears BOTH caches through the shared `invalidateCaches` path.
    ///
    /// This must live here, NOT per-coordinator: the attendee index is
    /// non-expiring, so a missed transition would be permanently stale. With two
    /// independent per-coordinator baselines, concurrent differing-status
    /// observations could be applied to the two coordinators in different orders
    /// and leave them disagreeing about the current status — one could then
    /// treat a real transition as a no-op. A single serialized baseline makes
    /// the edge decision atomic, and every edge invalidates both caches
    /// together. The first status seen only establishes the baseline.
    ///
    /// The baseline read/write is the only work under `authorizationLock`;
    /// `invalidateCaches` (which takes the shared `cacheClock` lock) runs after
    /// the unlock, so no lock nests inside another. Two callers racing the same
    /// edge just invalidate twice — harmless (idempotent generation bumps).
    private func resolveAuthorization(to status: StoreAuthorizationStatus) {
        authorizationLock.lock()
        let previous = lastObservedAuthorization
        lastObservedAuthorization = status
        authorizationLock.unlock()
        if let previous, previous != status {
            invalidateCaches(reason: "calendar-access-changed")
        }
    }

    // MARK: - Authorization

    /// Current events authorization, collapsed to the neutral status.
    /// `EKEventStore.authorizationStatus` is a static system-state read, so
    /// this does not touch the instance store; it lives here to keep the auth
    /// surface behind the adapter port.
    public func eventsAuthorizationStatus() -> StoreAuthorizationStatus {
        let status = authorizationStatusWork()
        resolveAuthorization(to: status)
        return status
    }

    /// Prompt for events access on this adapter's store and return the
    /// resulting `StoreAccessResult`. Only `.notDetermined` triggers a prompt;
    /// `requestFullAccessToEvents()` is used on iOS 17 / macOS 14+, the legacy
    /// `requestAccess(to:)` before that. A thrown error surfaces as `.denied`
    /// with a non-nil `failureDescription` (the error's `localizedDescription`)
    /// so the caller can restore its error-state write.
    public func requestEventsAccess() async -> StoreAccessResult {
        // The prompt can change read access without producing a store-change
        // notification. Invalidate both before and after it so no pre-prompt
        // result can mask the new permission state.
        invalidateCaches(reason: "calendar-access-request")
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .notDetermined:
            do {
                let granted: Bool
                if #available(iOS 17.0, macOS 14.0, *) {
                    granted = try await store.requestFullAccessToEvents()
                } else {
                    granted = try await store.requestAccess(to: .event)
                }
                let result = StoreAccessResult(status: granted ? .authorized : .denied)
                resolveAuthorization(to: result.status)
                return result
            } catch {
                Self.fetchLog.error("events access request failed", metadata: error.logMetadata())
                let result = StoreAccessResult(status: .denied, failureDescription: error.localizedDescription)
                resolveAuthorization(to: result.status)
                return result
            }
        default:
            let result = StoreAccessResult(status: Self.mapAuthorization(status))
            resolveAuthorization(to: result.status)
            return result
        }
    }

    /// Collapse EventKit's status to the neutral package status. `.fullAccess`
    /// and the pre-iOS-17 `.authorized` map to `.authorized`; `.writeOnly`
    /// maps to `.denied` because write-only access cannot read events, which
    /// the app treats as no access for its read-driven UI.
    private static func mapAuthorization(_ status: EKAuthorizationStatus) -> StoreAuthorizationStatus {
        switch status {
        case .fullAccess: return .authorized
        case .authorized: return .authorized
        case .writeOnly: return .denied
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    // MARK: - Reads

    public func fetchEvents(in interval: DateInterval) throws -> [Event] {
        let authorization = authorizationStatusWork()
        resolveAuthorization(to: authorization)

        // Preserve the no-access behavior exactly: without read permission we
        // always ask EventKit and return what it returns. In particular, an
        // empty denied/not-determined result never enters the cache and cannot
        // mask a later permission grant.
        guard authorization == .authorized else {
            return try runUnderlyingWindowFetch(in: interval)
        }

        return try windowFetches.fetch(interval: interval) { [self] in
            try runUnderlyingWindowFetch(in: interval)
        }
    }

    /// The one expensive raw EventKit enumeration. Coalescing surrounds this
    /// operation; `GuessWhoSync.eventsWindow` receives the batch after
    /// `collapsingCalendarCopies` (one `Event` per occurrence, every copy's
    /// calendar kept) and applies its sidecar overlay/membership rules
    /// unchanged.
    private func runUnderlyingWindowFetch(in interval: DateInterval) throws -> [Event] {
        let fetchID = UUID().uuidString
        let startedAt = DispatchTime.now().uptimeNanoseconds
        Self.fetchLog.info(
            "EventKit window fetch started",
            metadata: [
                "fetchID": .string(fetchID),
                "from": .stringConvertible(interval.start.timeIntervalSince1970),
                "to": .stringConvertible(interval.end.timeIntervalSince1970),
            ]
        )
        do {
            let result = Self.collapsingCalendarCopies(try fetchEventsWork(store, interval))
            let elapsedNanos = DispatchTime.now().uptimeNanoseconds - startedAt
            Self.fetchLog.info(
                "EventKit window fetch finished",
                metadata: [
                    "fetchID": .string(fetchID),
                    "from": .stringConvertible(interval.start.timeIntervalSince1970),
                    "to": .stringConvertible(interval.end.timeIntervalSince1970),
                    "events": .stringConvertible(result.count),
                    "durationMs": .stringConvertible(Double(elapsedNanos) / 1_000_000),
                ]
            )
            return result
        } catch {
            let elapsedNanos = DispatchTime.now().uptimeNanoseconds - startedAt
            Self.fetchLog.error(
                "EventKit window fetch failed",
                metadata: error.logMetadata([
                    "fetchID": .string(fetchID),
                    "from": .stringConvertible(interval.start.timeIntervalSince1970),
                    "to": .stringConvertible(interval.end.timeIntervalSince1970),
                    "durationMs": .stringConvertible(Double(elapsedNanos) / 1_000_000),
                ])
            )
            throw error
        }
    }

    private static func fetchEventsDirectly(
        store: EKEventStore,
        interval: DateInterval
    ) throws -> [Event] {
        // EventKit's `predicateForEvents(withStart:end:calendars:)` caps each
        // predicate at a 4-year span; longer windows silently drop everything
        // past the cap. Chunk like `eventsWithAttendee` does. The walk is
        // returned uncollapsed: the same occurrence re-seen across a chunk
        // boundary (a multi-day event straddling the seam) and the copies of
        // one occurrence in several calendars are both merged afterwards by
        // `collapsingCalendarCopies`, which every raw walk passes through.
        var result: [Event] = []
        for chunk in Self.chunked(interval: interval, maxYears: 4) {
            let predicate = store.predicateForEvents(withStart: chunk.start, end: chunk.end, calendars: nil)
            result.append(contentsOf: store.events(matching: predicate).compactMap(Self.toEvent))
        }
        return result
    }

    public func fetch(eventKitID: String) throws -> Event? {
        Self.singleEvent(fromCopies: fetchEventCopiesWork(store, eventKitID))
    }

    /// Every EventKit copy of the event `eventKitID` names, converted and
    /// uncollapsed — `fetch(eventKitID:)` merges them. Dual-namespace
    /// resolver: try the canonical `calendarItemExternalIdentifier` path
    /// first, then fall back to the legacy `eventIdentifier` path so
    /// dead-pointer migration rows still resolve when their EKEvent is later
    /// re-found by `eventIdentifier`. The cell value may be *either*
    /// identifier type — the resolver tries both and returns `[]` only if
    /// both lookups fail. A legacy hit also gathers the other copies under
    /// its canonical identifier, so the result matches the window batch.
    /// `internal` (not `private`) only because the test-seam initializer's
    /// default argument references it.
    static func fetchEventCopiesDirectly(store: EKEventStore, eventKitID: String) -> [Event] {
        let copies = Self.eventCopies(store: store, externalIdentifier: eventKitID)
        if !copies.isEmpty { return copies }
        guard let legacy = store.event(withIdentifier: eventKitID).flatMap(Self.toEvent),
              let canonicalID = legacy.eventKitID
        else { return [] }
        return [legacy] + Self.eventCopies(store: store, externalIdentifier: canonicalID)
    }

    private static func eventCopies(store: EKEventStore, externalIdentifier: String) -> [Event] {
        store.calendarItems(withExternalIdentifier: externalIdentifier)
            .compactMap { $0 as? EKEvent }
            .compactMap(Self.toEvent)
    }

    public func fetchEvents(on day: Date) throws -> [Event] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            return []
        }
        return try fetchEvents(in: DateInterval(start: start, end: end))
    }

    public func fetch(legacyEventIdentifier: String) throws -> Event? {
        // Migration-only: resolve a pre-pivot `eventIdentifier` to an Event
        // whose `eventKitID` is the canonical
        // `calendarItemExternalIdentifier`. `store.event(withIdentifier:)`
        // takes the legacy `eventIdentifier` string and returns the EKEvent;
        // `toEvent` then reads `calendarItemExternalIdentifier`. Returns nil
        // when the EKEvent no longer exists.
        guard let ekEvent = store.event(withIdentifier: legacyEventIdentifier) else { return nil }
        return Self.toEvent(ekEvent)
    }

    public func fetchEventCalendars() throws -> [EventCalendar] {
        // Same authorization gate as the event reads: the observation feeds
        // the transition detector, and without read access nothing is listed
        // (write-only access maps to `.denied`, so it lists nothing either).
        let authorization = authorizationStatusWork()
        resolveAuthorization(to: authorization)
        guard authorization == .authorized else { return [] }
        return fetchCalendarsWork(store)
    }

    // `internal` (not `private`) only because the test-seam initializer's
    // default argument references it.
    static func fetchCalendarsDirectly(store: EKEventStore) -> [EventCalendar] {
        store.calendars(for: .event).compactMap(Self.toEventCalendar)
    }

    public func searchEvents(matching text: String, in interval: DateInterval) throws -> [Event] {
        let events = try fetchEvents(in: interval)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return events }
        let needle = trimmed.lowercased()
        return events.filter { event in
            if event.title.lowercased().contains(needle) { return true }
            if let location = event.location, location.lowercased().contains(needle) { return true }
            return false
        }
    }

    public func eventsWithAttendee(
        matchingEmails emails: Set<String>,
        orLocations locations: Set<String> = [],
        in interval: DateInterval,
        limit: Int
    ) throws -> [Event] {
        let normalized: Set<String> = Set(
            emails
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        // Street lines used to match an event's free-text location. Kept in
        // their original case — `EventLocationMatcher` lowercases both sides.
        let locationNeedles: Set<String> = Set(
            locations
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        guard limit > 0, interval.start < interval.end,
              !(normalized.isEmpty && locationNeedles.isEmpty) else { return [] }

        // Authorization gates the index exactly like `fetchEvents(in:)`: an
        // observed transition invalidates it, and a non-authorized read
        // bypasses the cache entirely so an empty no-access batch is never
        // cached and can never mask a later grant.
        let authorization = authorizationStatusWork()
        resolveAuthorization(to: authorization)

        let fetchID = UUID().uuidString
        let startedAt = DispatchTime.now().uptimeNanoseconds
        Self.fetchLog.info(
            "EventKit attendee window fetch started",
            metadata: [
                "fetchID": .string(fetchID),
                "from": .stringConvertible(interval.start.timeIntervalSince1970),
                "to": .stringConvertible(interval.end.timeIntervalSince1970),
                "emails": .stringConvertible(normalized.count),
                "locations": .stringConvertible(locationNeedles.count),
                // `Int.max` is the engine's "every match" request
                // (`GuessWhoSync.recentEvents(limit: nil)`); log it as such.
                "limit": limit == Int.max ? .string("all") : .stringConvertible(limit),
            ]
        )

        // One raw window walk builds the index; every later query for the same
        // window (until an invalidation) is served from cache. The lookup —
        // per-occurrence match, then latest-matching-occurrence collapse per
        // eventKitID, descending start, limit — reproduces the pre-index
        // linear scan exactly.
        let index: AttendeeWindowIndex
        if authorization == .authorized {
            index = try attendeeIndex.value(interval: interval) { [self] in
                try buildAttendeeIndex(in: interval)
            }
        } else {
            // Non-authorized: walk once, filter, cache nothing.
            index = try buildAttendeeIndex(in: interval)
        }

        let result = index.lookup(
            matchingEmails: normalized,
            orLocations: locationNeedles,
            limit: limit
        )
        let elapsedNanos = DispatchTime.now().uptimeNanoseconds - startedAt
        Self.fetchLog.info(
            "EventKit attendee window fetch finished",
            metadata: [
                "fetchID": .string(fetchID),
                "from": .stringConvertible(interval.start.timeIntervalSince1970),
                "to": .stringConvertible(interval.end.timeIntervalSince1970),
                "events": .stringConvertible(result.count),
                "durationMs": .stringConvertible(Double(elapsedNanos) / 1_000_000),
            ]
        )
        return result
    }

    /// Build the attendee/location index for `interval` with exactly ONE raw
    /// EventKit walk. Routed through the same injected `fetchEventsWork`
    /// boundary and the same `collapsingCalendarCopies` merge as the window
    /// read so a test can count and gate it. Production `fetchEventsDirectly`
    /// applies the 4-year chunking and the merge keys on (eventKitID,
    /// startDate), so the batch handed here is the full converted occurrence
    /// walk: every distinct occurrence of a recurring event survives (only an
    /// exact occurrence re-seen across a chunk seam, or copied into another
    /// calendar, collapses), which is required for the lookup's
    /// latest-MATCHING-occurrence collapse to be correct.
    private func buildAttendeeIndex(in interval: DateInterval) throws -> AttendeeWindowIndex {
        let events = Self.collapsingCalendarCopies(try fetchEventsWork(store, interval))
        Self.fetchLog.info(
            "EventKit attendee index built",
            metadata: [
                "from": .stringConvertible(interval.start.timeIntervalSince1970),
                "to": .stringConvertible(interval.end.timeIntervalSince1970),
                "events": .stringConvertible(events.count),
            ]
        )
        return AttendeeWindowIndex(events: events)
    }

    /// Warm the attendee/location index for `interval` ahead of the first real
    /// lookup. Launch warm-up calls this with GuessWhoSync's single
    /// launch-stable window; the later `eventsWithAttendee` call for that
    /// identical window is then a cache hit instead of a fresh EventKit walk
    /// on the contact-detail open path. This kicks — or JOINS, through the
    /// same single-flight coordinator — the exact authorized, window-keyed
    /// build the lookup performs; there is no synthetic needle. A
    /// non-authorized store warms (and caches) nothing, matching the lookup's
    /// bypass, so warm-up can never seed an empty no-access batch.
    public func prepareEventsWithAttendeeIndex(in interval: DateInterval) throws {
        guard interval.start < interval.end else { return }
        let authorization = authorizationStatusWork()
        resolveAuthorization(to: authorization)
        guard authorization == .authorized else { return }
        _ = try attendeeIndex.value(interval: interval) { [self] in
            try buildAttendeeIndex(in: interval)
        }
    }

    /// Split `interval` into back-to-back slices each no longer than `maxYears`
    /// years. Used to walk EventKit's 4-year-per-predicate ceiling without
    /// silently losing events past the limit.
    private static func chunked(interval: DateInterval, maxYears: Int) -> [DateInterval] {
        var chunks: [DateInterval] = []
        let calendar = Calendar(identifier: .gregorian)
        var cursor = interval.start
        while cursor < interval.end {
            let next = calendar.date(byAdding: .year, value: maxYears, to: cursor) ?? interval.end
            let end = min(next, interval.end)
            chunks.append(DateInterval(start: cursor, end: end))
            cursor = end
        }
        return chunks
    }

    // MARK: - Writes

    public func createEvent(
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String?
    ) throws -> Event {
        guard let calendar = store.defaultCalendarForNewEvents else {
            throw EventStoreError.noWritableCalendar
        }
        let ekEvent = EKEvent(eventStore: store)
        ekEvent.title = title
        ekEvent.startDate = startDate
        ekEvent.endDate = endDate
        ekEvent.isAllDay = isAllDay
        ekEvent.location = location
        ekEvent.calendar = calendar
        try store.save(ekEvent, span: .thisEvent, commit: true)
        // Do not wait for EventKit's asynchronous notification: once our own
        // commit succeeds, no caller may reuse a window captured before it.
        // The shared hook clears the attendee index alongside the raw window
        // cache so a just-created event's attendees/location cannot be missed.
        invalidateCaches(reason: "event-created")
        guard let event = Self.toEvent(ekEvent) else {
            // The just-created EKEvent must have a calendarItemExternalIdentifier
            // — but if it somehow doesn't, surface eventNotFound for safety.
            throw EventStoreError.eventNotFound(eventKitID: ekEvent.eventIdentifier ?? "")
        }
        return event
    }

    public func updateEvent(
        eventKitID: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        location: String?
    ) throws {
        // Resolve via the same dual-namespace, primary-copy, and occurrence
        // rules as `fetch(eventKitID:)`. Edit every writable calendar copy of
        // that occurrence together; read-only mirrors remain members of the
        // one displayed row through its unioned `calendarIDs`.
        let ekEvents = try fetchEventsForUpdateWork(store, eventKitID)
        guard !ekEvents.isEmpty else {
            throw EventStoreError.eventNotFound(eventKitID: eventKitID)
        }
        for ekEvent in ekEvents {
            ekEvent.title = title
            ekEvent.startDate = startDate
            ekEvent.endDate = endDate
            ekEvent.isAllDay = isAllDay
            ekEvent.location = location
        }
        try saveEventsWork(store, ekEvents)
        invalidateCaches(reason: "event-updated")
    }

    // MARK: - Conversion

    private static func toEvent(_ e: EKEvent) -> Event? {
        // calendarItemExternalIdentifier is the cross-device canonical id.
        // The adapter never emits eventIdentifier for new sidecars; legacy
        // sidecars whose eventKitID cell still holds an eventIdentifier are
        // tolerated by `fetch(eventKitID:)`'s dual-namespace resolver (and
        // by migration's translation step).
        guard let ekid = e.calendarItemExternalIdentifier, !ekid.isEmpty else { return nil }
        let location = (e.location?.isEmpty ?? true) ? nil : e.location
        let notes = (e.notes?.isEmpty ?? true) ? nil : e.notes
        let attendees = (e.attendees ?? []).map(Self.toAttendee)
        // Mirror the source calendar's identity, name, and color so the list
        // can filter by calendar and disambiguate the same event duplicated
        // across calendars. One copy lists only its own calendar;
        // `mergingCalendarCopies` unions the list when copies are merged.
        let calendar = e.calendar
        let calendarID = Self.calendarID(of: calendar)
        let calendarName = (calendar?.title.isEmpty ?? true) ? nil : calendar?.title
        let calendarColorHex = calendar?.cgColor.flatMap(Self.hexString(from:))
        return Event(
            id: Event.stableID(forEventKitID: ekid),
            eventKitID: ekid,
            title: e.title ?? "",
            startDate: e.startDate,
            endDate: e.endDate,
            isAllDay: e.isAllDay,
            location: location,
            eventKitNotes: notes,
            attendees: attendees,
            calendarID: calendarID,
            calendarIDs: calendarID.map { [$0] },
            calendarAllowsContentModifications: calendar?.allowsContentModifications,
            calendarName: calendarName,
            calendarColorHex: calendarColorHex,
            // EKEvent.creationDate is nil for some synced/imported events —
            // the model tolerates it (sorts treat nil as oldest).
            createdAt: e.creationDate
        )
    }

    /// The calendar identifier an `Event` mirrors as `calendarID`: nil when
    /// the event has no resolvable calendar or the identifier is empty. The
    /// one rule both `toEvent` and `toEventCalendar` use, so an event's
    /// `calendarID` always equals the `EventCalendar.id` of its calendar.
    static func calendarID(of calendar: EKCalendar?) -> String? {
        guard let id = calendar?.calendarIdentifier, !id.isEmpty else { return nil }
        return id
    }

    // MARK: - Calendar copies

    // EventKit can hold several copies of one event under one
    // `calendarItemExternalIdentifier` (the `eventKitID`) — for example one
    // calendar file imported into two calendars. Rows are keyed by
    // `eventKitID` (`GuessWhoSync.eventsWindow` indexes the batch by it), so
    // each list projection emits ONE representative `Event`: the primary copy
    // supplies every displayed value, and `calendarIDs` lists every calendar
    // holding the event even when copies have drifted to different starts.
    // The raw batch still keeps recurring occurrences apart for attendee
    // indexing. The window and watcher-delta projections both select the
    // latest occurrence that starts inside their window; the single-event
    // lookup uses the same calendar/writability tiers without a window.

    /// Writable counterpart of `fetchEventCopiesDirectly`: resolve every
    /// EventKit copy through the canonical or legacy namespace, identify the
    /// same writable primary occurrence the merged read model displays, and
    /// return its writable calendar copies. Read-only mirrors stay untouched
    /// but still contribute calendar membership on reads. `internal` because
    /// the test-seam initializer references it.
    static func fetchEventsForUpdateDirectly(
        store: EKEventStore,
        eventKitID: String
    ) throws -> [EKEvent] {
        let directCopies = uniqueEventKitCopies(
            store.calendarItems(withExternalIdentifier: eventKitID).compactMap { $0 as? EKEvent }
        )
        if !directCopies.isEmpty { return try writablePrimaryOccurrence(in: directCopies) }

        guard let legacy = store.event(withIdentifier: eventKitID) else { return [] }
        guard let canonicalID = legacy.calendarItemExternalIdentifier, !canonicalID.isEmpty else {
            guard legacy.calendar?.allowsContentModifications == true else {
                throw EventStoreError.noWritableCalendar
            }
            return [legacy]
        }
        let canonicalCopies = store.calendarItems(withExternalIdentifier: canonicalID)
            .compactMap { $0 as? EKEvent }
        return try writablePrimaryOccurrence(in: uniqueEventKitCopies([legacy] + canonicalCopies))
    }

    private static func writablePrimaryOccurrence(in copies: [EKEvent]) throws -> [EKEvent] {
        let calendarIDs = copies.map { calendarID(of: $0.calendar) }
        // EventKit events are expected to have a start date; use distantPast
        // only as a deterministic fallback for a malformed object.
        let startDates = copies.map { $0.startDate ?? .distantPast }
        let writable = copies.map { $0.calendar?.allowsContentModifications == true }
        let indices = try writablePrimaryOccurrenceIndices(
            calendarIDs: calendarIDs,
            startDates: startDates,
            isWritable: writable
        )
        return indices.map { copies[$0] }
    }

    /// Pure selection core for the writable EventKit path. The same
    /// writability-aware representative rule used by reads chooses an editable
    /// primary whenever one exists. Update every writable copy of that same
    /// pre-edit occurrence and leave read-only mirrors alone; fail only when
    /// the event has no writable copy.
    static func writablePrimaryOccurrenceIndices(
        calendarIDs: [String?],
        startDates: [Date],
        isWritable: [Bool]
    ) throws -> [Int] {
        guard calendarIDs.count == startDates.count,
              calendarIDs.count == isWritable.count,
              let primary = Event.primaryCalendarCopyIndex(
                calendarIDs: calendarIDs,
                startDates: startDates,
                allowsContentModifications: isWritable.map(Optional.some)
              )
        else { return [] }
        guard isWritable[primary] else { throw EventStoreError.noWritableCalendar }
        let primaryStart = startDates[primary]
        let matching = calendarIDs.indices.filter {
            startDates[$0] == primaryStart && isWritable[$0]
        }
        // Save the representative first. If EventKit reports an unexpected
        // failure on a later writable mirror, the next read still displays the
        // successfully edited primary and unions the stale mirror's calendar.
        return [primary] + matching.filter { $0 != primary }
    }

    static func uniqueEventKitCopies(_ copies: [EKEvent]) -> [EKEvent] {
        var seenItemIDs: Set<String> = []
        var seenObjects: Set<ObjectIdentifier> = []
        return copies.filter { event in
            let itemID = event.calendarItemIdentifier
            if !itemID.isEmpty {
                return seenItemIDs.insert(itemID).inserted
            }
            return seenObjects.insert(ObjectIdentifier(event)).inserted
        }
    }

    /// Merge the copies of ONE occurrence: the primary copy selected by
    /// `Event.primaryCalendarCopyIndex`, with `calendarIDs` replaced by the
    /// sorted union of every copy's calendars. A lone copy is unchanged.
    static func mergingCalendarCopies(_ copies: [Event]) -> Event? {
        Event.mergedCalendarRepresentative(from: copies)
    }

    /// Collapse a raw window walk to one `Event` per occurrence, keyed by
    /// (eventKitID, startDate). Keying on the start keeps every distinct
    /// occurrence of a recurring event (they share an `eventKitID`); what
    /// collapses is the same occurrence re-seen across a chunk seam and the
    /// copies of one occurrence in several calendars. Occurrences keep the
    /// order in which each was first seen.
    static func collapsingCalendarCopies(_ batch: [Event]) -> [Event] {
        var order: [String] = []
        var copiesByOccurrence: [String: [Event]] = [:]
        for event in batch {
            let key = "\(event.eventKitID ?? "")|\(event.startDate.timeIntervalSinceReferenceDate)"
            if copiesByOccurrence[key] == nil { order.append(key) }
            copiesByOccurrence[key, default: []].append(event)
        }
        return order.compactMap { key in
            copiesByOccurrence[key].flatMap(Self.mergingCalendarCopies)
        }
    }

    /// The one `Event` `fetch(eventKitID:)` returns for every copy EventKit
    /// holds under one identifier. Displayed fields come from the same
    /// deterministic calendar/writability tiers as the window projection;
    /// unlike a window read, this lookup has no preferred date range. Calendar
    /// membership is the union across all copies, including drifted dates.
    static func singleEvent(fromCopies copies: [Event]) -> Event? {
        Event.mergedCalendarRepresentative(from: copies)
    }

    /// Convert an `EKCalendar` into the neutral `EventCalendar`. nil when the
    /// calendar has no identifier, since no event could then match it. A
    /// calendar with no source keeps empty account fields rather than being
    /// dropped, so it still shows in the list.
    static func toEventCalendar(_ calendar: EKCalendar) -> EventCalendar? {
        guard let id = Self.calendarID(of: calendar) else { return nil }
        let source: EKSource? = calendar.source
        let color: CGColor? = calendar.cgColor
        return EventCalendar(
            id: id,
            title: calendar.title,
            sourceID: source?.sourceIdentifier ?? "",
            sourceTitle: source?.title ?? "",
            colorHex: color.flatMap(Self.hexString(from:))
        )
    }

    /// Convert a `CGColor` to an `#RRGGBB` hex string. EventKit calendar
    /// colors are RGB, but we convert through the sRGB space defensively so a
    /// grayscale or otherwise-modeled color still yields sensible channels.
    /// Returns nil if the color can't be resolved into RGB components.
    static func hexString(from cgColor: CGColor) -> String? {
        guard
            let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
            let converted = cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil),
            let components = converted.components,
            components.count >= 3
        else { return nil }
        // UInt32 bridges to the CUnsignedInt that the %X specifier expects.
        let clamp = { (value: CGFloat) -> UInt32 in
            UInt32((min(max(value, 0), 1) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", clamp(components[0]), clamp(components[1]), clamp(components[2]))
    }

    /// Convert an `EKParticipant` into our `EventAttendee` model.
    /// `participant.name` is preferred; when nil we fall back to the email
    /// (parsed from the `mailto:` URL) so the row still has *something* to
    /// render. Email is extracted from `participant.url` when it carries a
    /// `mailto:` scheme — that's the only address shape EventKit exposes.
    private static func toAttendee(_ p: EKParticipant) -> EventAttendee {
        let email = Self.email(from: p.url)
        let name = p.name?.isEmpty == false ? p.name! : (email ?? "")
        return EventAttendee(name: name, email: email)
    }

    // `internal` (not `private`) so `EventAttendeeTests` can drive the
    // mailto parser with synthetic URLs — `EKParticipant` has no public
    // initializer, so testing through `toAttendee` from XCTest isn't
    // feasible. Surface area stays small: pure URL → String? function
    // with no side effects, marked `static`.
    static func email(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "mailto" else { return nil }
        // mailto: URLs are opaque — `URLComponents.path` doesn't help here.
        // Strip the scheme prefix off the original `absoluteString` (using
        // the actual scheme length to tolerate `MAILTO:`/`Mailto:` etc.),
        // drop any `?headers` and/or `#fragment` after the address (RFC 6068
        // doesn't define a mailto fragment but defensive against future
        // producers), then percent-decode so an international invitee whose
        // ICS payload encoded `@` as `%40` still matches a contact whose
        // email is stored in plain ASCII.
        let raw = url.absoluteString
        let prefixCount = scheme.count + 1 // scheme + ":"
        guard raw.count > prefixCount else { return nil }
        let specifier = raw.dropFirst(prefixCount)
        let addressEnd = specifier.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? specifier.endIndex
        let address = String(specifier[..<addressEnd])
        let decoded = address.removingPercentEncoding ?? address
        let trimmed = decoded.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Test-only observation proving a second identical caller joined the
    /// existing flight before a gated fake EventKit query is released.
    func inFlightWindowCallerCountForTesting(_ interval: DateInterval) -> Int {
        windowFetches.inFlightCallerCount(for: interval)
    }

    /// Test-only twin of `inFlightWindowCallerCountForTesting` for the
    /// attendee/location index, proving two identical concurrent
    /// `eventsWithAttendee` callers share one in-flight index build.
    func inFlightAttendeeIndexCallerCountForTesting(_ interval: DateInterval) -> Int {
        attendeeIndex.inFlightCallerCount(for: interval)
    }

    /// Test-only proxy for an app-initiated `createEvent` / `updateEvent`
    /// write. Those need a live writable `EKEventStore` a unit test can't
    /// provide, so this drives the exact same shared `invalidateCaches` hook
    /// they call — proving a write clears BOTH the window cache and the
    /// attendee index through one path. Default reason mirrors `createEvent`.
    func invalidateAfterWriteForTesting(reason: String = "event-created") {
        invalidateCaches(reason: reason)
    }

    /// Test-only: drive the shared atomic invalidation with an interpose closure
    /// invoked WHILE the single shared cache lock is held — after the generation
    /// bump and both caches are cleared, before the lock is released. This is the
    /// exact path `invalidateCaches` takes (it calls `cacheClock.invalidate`), so
    /// a lookup launched from the interpose blocks on the shared lock and cannot
    /// observe split state. It proves invalidation is atomic across BOTH caches:
    /// a two-lock design would have cleared the window cache while leaving the
    /// attendee index readable, letting that racing lookup return a
    /// pre-invalidation snapshot instead of blocking and rebuilding.
    func invalidateCachesWithInterposeForTesting(
        reason: String = "test-interpose",
        whileHoldingLock: @escaping () -> Void
    ) {
        cacheClock.invalidate(reason: reason, whileHoldingLock: whileHoldingLock)
    }

    /// Test-only: feed an explicit observed authorization status through the
    /// centralized transition detector, standing in for an
    /// `authorizationStatusWork()` read. Lets tests drive concurrent, differing,
    /// interleaved observations deterministically and prove a detected edge
    /// invalidates BOTH caches together.
    func observeAuthorizationForTesting(_ status: StoreAuthorizationStatus) {
        resolveAuthorization(to: status)
    }
}

/// Shared lock + generation clock for the adapter's window caches (FIX 2).
///
/// Both the raw `[Event]` window coordinator and the non-expiring
/// attendee/location index lock this ONE `condition` and gate on this ONE
/// `generation`. Because a single lock guards both, `invalidate` bumps the
/// generation and clears EVERY registered cache inside one critical section —
/// atomically. A concurrent lookup can therefore never observe one cache
/// invalidated while the other still serves a pre-invalidation snapshot (split
/// state): to read either cache a lookup must take this same lock, so it either
/// runs entirely before the bump (both caches old) or entirely after it (both
/// cleared) — never in between.
///
/// Members register a `clear` closure once at wiring time. `invalidate` runs
/// every closure while holding `condition`, so a closure must only mutate its
/// own member's storage and never re-lock — there is exactly one lock, and no
/// lock nests inside another.
private final class WindowCacheClock: @unchecked Sendable {
    /// The single lock both caches share. Members lock/unlock/wait/broadcast on
    /// this; a broadcast here wakes waiters in every member cache.
    let condition = NSCondition()
    /// The single generation both caches gate on. MUST be read/written with
    /// `condition` held (see `generation` / `invalidate`).
    private var _generation: UInt64 = 0
    /// One storage-clearing closure per registered member cache. Guarded by
    /// `condition`.
    private var clearHandlers: [(_ reason: String, _ generation: UInt64) -> Void] = []

    /// Current shared generation. MUST be called with `condition` held.
    var generation: UInt64 { _generation }

    /// Register a member cache's storage-clearing closure. Called once, from the
    /// member's initializer. The closure runs under `condition` during
    /// `invalidate`; it must only clear that member's own storage.
    func register(clear: @escaping (_ reason: String, _ generation: UInt64) -> Void) {
        condition.lock()
        clearHandlers.append(clear)
        condition.unlock()
    }

    /// Atomically bump the shared generation and clear every registered cache,
    /// then wake all waiters. All of it happens under `condition`, so the two
    /// caches flip together and no lookup can slip between the clears.
    ///
    /// `whileHoldingLock` is a test-only interpose invoked after the bump and
    /// every clear but BEFORE the broadcast/unlock — standing in for a
    /// concurrent observer racing the mid-invalidation state. Production passes
    /// nil. A lookup launched from it blocks on `condition` (still held here),
    /// so it cannot observe split state.
    func invalidate(reason: String, whileHoldingLock: (() -> Void)? = nil) {
        condition.lock()
        _generation &+= 1
        let generation = _generation
        for clear in clearHandlers {
            clear(reason, generation)
        }
        whileHoldingLock?()
        condition.broadcast()
        condition.unlock()
    }
}

/// Synchronous generation cache around EventKit's synchronous window query.
///
/// `EventStoreProtocol.fetchEvents(in:)` is intentionally synchronous, while
/// production callers already move it to a background queue. The shared
/// `WindowCacheClock`'s `NSCondition` supplies the same single-flight discipline
/// as `PlaceCorpusCache`: one caller performs a given generation/window query
/// and concurrent callers wait for its exact `Result`. Different windows remain
/// independent.
///
/// Invalidation is linearized under the shared clock's condition lock (see
/// `WindowCacheClock.invalidate`). It advances the shared generation and clears
/// every registered cache's entries. A caller arriving afterwards can neither
/// hit nor join old-generation work. If invalidation races an active query, that
/// query's result is discarded and all of its callers retry in the new
/// generation, which is stronger than merely preventing stale cache fill.
private final class EventWindowFetchCoordinator: @unchecked Sendable {
    private struct WindowKey: Hashable {
        let start: Date
        let end: Date

        init(_ interval: DateInterval) {
            self.start = interval.start
            self.end = interval.end
        }
    }

    private struct FlightKey: Hashable {
        let generation: UInt64
        let window: WindowKey
    }

    private enum FlightOutcome {
        case result(Result<[Event], Error>)
        case invalidated
    }

    private final class Flight {
        var callerCount = 1
        var outcome: FlightOutcome?
    }

    private struct CacheEntry {
        let events: [Event]
        let capturedAt: UInt64
        var lastUse: UInt64
    }

    /// The shared lock + generation. This coordinator locks `clock.condition`
    /// and gates on `clock.generation` so its invalidation is atomic with the
    /// attendee index's. Authorization-transition tracking is centralized at the
    /// `EKEventStoreAdapter` level (one lock, one baseline) and drives
    /// invalidation through the shared clock, so this coordinator tracks no
    /// authorization state of its own.
    private let clock: WindowCacheClock
    /// Forward to the shared lock/generation so the body below reads exactly as
    /// the single-lock coordinator did — every access already happens under
    /// `condition`, which is the shared lock.
    private var condition: NSCondition { clock.condition }
    private var generation: UInt64 { clock.generation }
    private let cacheLifetimeNanos: UInt64
    private let maximumCacheEntries: Int
    private var flights: [FlightKey: Flight] = [:]
    private var cache: [WindowKey: CacheEntry] = [:]
    private var useCounter: UInt64 = 0

    init(clock: WindowCacheClock, cacheLifetime: TimeInterval, maximumCacheEntries: Int) {
        self.clock = clock
        self.cacheLifetimeNanos = UInt64(max(0, cacheLifetime) * 1_000_000_000)
        self.maximumCacheEntries = max(1, maximumCacheEntries)
        // Clearing runs under `clock.condition` (held by `invalidate`); it only
        // drops this coordinator's own cache entries and must never re-lock.
        clock.register { [weak self] reason, generation in
            guard let self else { return }
            self.cache.removeAll(keepingCapacity: true)
            EKEventStoreAdapter.fetchLog.info(
                "EventKit window cache invalidated",
                metadata: [
                    "reason": .string(reason),
                    "generation": .stringConvertible(generation),
                ]
            )
        }
    }

    func fetch(
        interval: DateInterval,
        operation: () throws -> [Event]
    ) throws -> [Event] {
        let window = WindowKey(interval)

        while true {
            condition.lock()
            let activeGeneration = generation
            let now = DispatchTime.now().uptimeNanoseconds
            purgeExpiredEntries(now: now)

            if var entry = cache[window] {
                useCounter &+= 1
                entry.lastUse = useCounter
                cache[window] = entry
                condition.unlock()
                EKEventStoreAdapter.fetchLog.info(
                    "EventKit window fetch cache hit",
                    metadata: [
                        "generation": .stringConvertible(activeGeneration),
                        "from": .stringConvertible(interval.start.timeIntervalSince1970),
                        "to": .stringConvertible(interval.end.timeIntervalSince1970),
                    ]
                )
                return entry.events
            }

            let key = FlightKey(generation: activeGeneration, window: window)
            if let flight = flights[key] {
                flight.callerCount += 1
                let callerCount = flight.callerCount
                EKEventStoreAdapter.fetchLog.info(
                    "EventKit window fetch joined",
                    metadata: [
                        "generation": .stringConvertible(activeGeneration),
                        "callers": .stringConvertible(callerCount),
                        "from": .stringConvertible(interval.start.timeIntervalSince1970),
                        "to": .stringConvertible(interval.end.timeIntervalSince1970),
                    ]
                )
                while flight.outcome == nil && generation == activeGeneration {
                    condition.wait()
                }
                guard generation == activeGeneration,
                      let outcome = flight.outcome
                else {
                    condition.unlock()
                    continue
                }
                condition.unlock()
                switch outcome {
                case .result(let result):
                    return try result.get()
                case .invalidated:
                    continue
                }
            }

            let flight = Flight()
            flights[key] = flight
            condition.unlock()

            let result = Result { try operation() }

            condition.lock()
            if generation != activeGeneration {
                flight.outcome = .invalidated
                flights.removeValue(forKey: key)
                condition.broadcast()
                condition.unlock()
                continue
            }

            if case .success(let events) = result, cacheLifetimeNanos > 0 {
                useCounter &+= 1
                evictLeastRecentlyUsedEntryIfNeeded(for: window)
                cache[window] = CacheEntry(
                    events: events,
                    capturedAt: DispatchTime.now().uptimeNanoseconds,
                    lastUse: useCounter
                )
            }
            flight.outcome = .result(result)
            flights.removeValue(forKey: key)
            condition.broadcast()
            condition.unlock()
            return try result.get()
        }
    }

    func inFlightCallerCount(for interval: DateInterval) -> Int {
        condition.lock()
        defer { condition.unlock() }
        return flights[FlightKey(generation: generation, window: WindowKey(interval))]?.callerCount ?? 0
    }

    private func purgeExpiredEntries(now: UInt64) {
        guard cacheLifetimeNanos > 0 else {
            cache.removeAll(keepingCapacity: true)
            return
        }
        cache = cache.filter { _, entry in
            now >= entry.capturedAt && now - entry.capturedAt <= cacheLifetimeNanos
        }
    }

    private func evictLeastRecentlyUsedEntryIfNeeded(for window: WindowKey) {
        guard cache[window] == nil, cache.count >= maximumCacheEntries,
              let oldest = cache.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
        else { return }
        cache.removeValue(forKey: oldest)
    }
}

/// Prebuilt attendee/location lookup structure for one window (DL-2). Built
/// once per generation from the raw converted occurrence walk and cached, so
/// repeated `eventsWithAttendee` queries for that window do not re-walk
/// EventKit. Two dimensions:
///   • attendee-email: lowercased email → fetch-order indices of the
///     OCCURRENCES whose attendee list carries that address.
///   • location: fetch-order indices of the occurrences that carry a non-empty
///     free-text location eligible for `EventLocationMatcher` token-run
///     matching.
///
/// Every occurrence is indexed independently — a recurring event's occurrences
/// share one `eventKitID` but can differ in attendees/location, so the index
/// must NOT collapse by `eventKitID` before filtering. `events` is retained in
/// raw fetch order so the per-`eventKitID` collapse in `lookup` can tie-break
/// (equal `startDate` keeps the first-seen occurrence) exactly like the old
/// linear scan.
private struct AttendeeWindowIndex {
    let events: [Event]
    private let eventsByEmail: [String: [Int]]
    private let locatedEventIndices: [Int]

    init(events: [Event]) {
        self.events = events
        var byEmail: [String: [Int]] = [:]
        var located: [Int] = []
        for (offset, event) in events.enumerated() {
            // Distinct emails per occurrence: an attendee list that repeats an
            // address must not enter this occurrence's offset twice.
            var seenEmails = Set<String>()
            for attendee in event.attendees {
                // Normalize to lowercase at index time. The pre-index adapter
                // lowercased every parsed participant email at MATCH time, so a
                // mixed-case stored address — one decoded from JSON or set
                // directly, bypassing EventAttendee.init's lowercasing — must
                // still match the (lowercased) query set.
                guard let rawEmail = attendee.email, !rawEmail.isEmpty else { continue }
                let email = rawEmail.lowercased()
                if seenEmails.insert(email).inserted {
                    byEmail[email, default: []].append(offset)
                }
            }
            if event.location != nil {
                located.append(offset)
            }
        }
        self.eventsByEmail = byEmail
        self.locatedEventIndices = located
    }

    /// Resolve the occurrences matching any queried email OR whose location
    /// contains any queried street line, collapse per `eventKitID` to the
    /// latest MATCHING occurrence, sort newest-first, cap at `limit`. Mirrors
    /// the pre-index `eventsWithAttendee` semantics exactly: per-occurrence
    /// match, then union, then latest-occurrence collapse — never a collapse
    /// before the match.
    func lookup(
        matchingEmails emails: Set<String>,
        orLocations locations: Set<String>,
        limit: Int
    ) -> [Event] {
        guard limit > 0 else { return [] }

        // Union of the two dimensions. A `Set<Int>` collapses an occurrence
        // matched by BOTH signals to one entry, so a multi-signal event is
        // never processed (or emitted) twice, and no arbitrary union order
        // reaches the output.
        var matched = Set<Int>()
        if !emails.isEmpty {
            for email in emails {
                guard let indices = eventsByEmail[email] else { continue }
                matched.formUnion(indices)
            }
        }
        if !locations.isEmpty {
            for offset in locatedEventIndices
            where EventLocationMatcher.matches(location: events[offset].location, anyOf: locations) {
                matched.insert(offset)
            }
        }
        guard !matched.isEmpty else { return [] }

        // Collapse per `eventKitID` keeping the latest occurrence, walking the
        // matched offsets in ascending (raw fetch) order so a tie on
        // `startDate` keeps the first-seen occurrence — identical to the old
        // linear scan's `existing.startDate >= event.startDate` guard.
        var dedupe: [String: Event] = [:]
        for offset in matched.sorted() {
            let event = events[offset]
            guard let ekid = event.eventKitID else { continue }
            if let existing = dedupe[ekid], existing.startDate >= event.startDate { continue }
            dedupe[ekid] = event
        }
        return dedupe.values
            .sorted { $0.startDate > $1.startDate }
            .prefix(limit)
            .map { $0 }
    }
}

/// Generic single-flight generation cache — the reusable core of the
/// discipline `EventWindowFetchCoordinator` implements for `[Event]`, here
/// parameterized over the cached `Value`. DL-2 uses it for the
/// `AttendeeWindowIndex` so repeated `eventsWithAttendee` calls for one window
/// build the index once. It is a sibling primitive to the `[Event]` window
/// coordinator, not a refactor of it — but both now share ONE `WindowCacheClock`
/// (one lock, one generation) so their invalidation is atomic (FIX 2).
///
/// The shared clock's `NSCondition` linearizes all state. A window's build runs
/// once per (shared) generation; concurrent identical callers wait for its
/// `Result`. Invalidation advances the shared generation and clears every
/// registered cache under that one lock: a caller arriving afterward can neither
/// hit nor join old-generation work, and a build that finishes AFTER an
/// invalidation is discarded (its callers retry in the new generation) — so a
/// store change or write racing an in-flight build can never return stale data,
/// and can never leave this cache stale while the sibling window cache is
/// refreshed (or vice versa).
private final class WindowSingleFlightCache<Value: Sendable>: @unchecked Sendable {
    private struct WindowKey: Hashable {
        let start: Date
        let end: Date

        init(_ interval: DateInterval) {
            self.start = interval.start
            self.end = interval.end
        }
    }

    private struct FlightKey: Hashable {
        let generation: UInt64
        let window: WindowKey
    }

    private enum FlightOutcome {
        case result(Result<Value, Error>)
        case invalidated
    }

    private final class Flight {
        var callerCount = 1
        var outcome: FlightOutcome?
    }

    private struct CacheEntry {
        let value: Value
        let capturedAt: UInt64
        var lastUse: UInt64
    }

    private let name: String
    /// The shared lock + generation. This cache locks `clock.condition` and
    /// gates on `clock.generation`, so its invalidation is atomic with the
    /// sibling window coordinator's — both clear under one lock, one generation.
    private let clock: WindowCacheClock
    /// Forward to the shared lock/generation so the body below reads exactly as
    /// the single-lock cache did — every access already happens under
    /// `condition`, which is the shared lock.
    private var condition: NSCondition { clock.condition }
    private var generation: UInt64 { clock.generation }
    /// `nil` = non-expiring (invalidation-only): entries live until an explicit
    /// invalidation, never a wall-clock TTL. `.some(n)` expires an entry `n`
    /// nanoseconds after capture; `.some(0)` disables caching entirely.
    private let cacheLifetimeNanos: UInt64?
    private let maximumCacheEntries: Int
    private var flights: [FlightKey: Flight] = [:]
    private var cache: [WindowKey: CacheEntry] = [:]
    private var useCounter: UInt64 = 0

    /// `cacheLifetime == nil` builds a non-expiring cache (invalidation-only).
    init(name: String, clock: WindowCacheClock, cacheLifetime: TimeInterval?, maximumCacheEntries: Int) {
        self.name = name
        self.clock = clock
        self.cacheLifetimeNanos = cacheLifetime.map { UInt64(max(0, $0) * 1_000_000_000) }
        self.maximumCacheEntries = max(1, maximumCacheEntries)
        // Clearing runs under `clock.condition` (held by `invalidate`); it only
        // drops this cache's own entries and must never re-lock.
        clock.register { [weak self] reason, generation in
            guard let self else { return }
            self.cache.removeAll(keepingCapacity: true)
            EKEventStoreAdapter.fetchLog.info(
                "EventKit cache invalidated",
                metadata: [
                    "cache": .string(self.name),
                    "reason": .string(reason),
                    "generation": .stringConvertible(generation),
                ]
            )
        }
    }

    /// True when successful builds should be cached. Non-expiring caches always
    /// cache; a `.some(0)` lifetime disables caching.
    private var cachingEnabled: Bool {
        switch cacheLifetimeNanos {
        case .none: return true
        case .some(let nanos): return nanos > 0
        }
    }

    // Authorization-transition tracking is centralized at the EKEventStoreAdapter
    // level (one lock, one baseline) and drives invalidation through the shared
    // `invalidateCaches` path (which bumps the shared clock). This cache tracks
    // no authorization itself and owns no invalidation entry point of its own —
    // it registers a clear closure with the shared clock — so two caches can't
    // diverge on a transition, nor be cleared non-atomically.

    func value(
        interval: DateInterval,
        build: () throws -> Value
    ) throws -> Value {
        let window = WindowKey(interval)

        while true {
            condition.lock()
            let activeGeneration = generation
            let now = DispatchTime.now().uptimeNanoseconds
            purgeExpiredEntries(now: now)

            if var entry = cache[window] {
                useCounter &+= 1
                entry.lastUse = useCounter
                cache[window] = entry
                condition.unlock()
                return entry.value
            }

            let key = FlightKey(generation: activeGeneration, window: window)
            if let flight = flights[key] {
                flight.callerCount += 1
                while flight.outcome == nil && generation == activeGeneration {
                    condition.wait()
                }
                guard generation == activeGeneration,
                      let outcome = flight.outcome
                else {
                    condition.unlock()
                    continue
                }
                condition.unlock()
                switch outcome {
                case .result(let result):
                    return try result.get()
                case .invalidated:
                    continue
                }
            }

            let flight = Flight()
            flights[key] = flight
            condition.unlock()

            let result = Result { try build() }

            condition.lock()
            if generation != activeGeneration {
                // Invalidated mid-build: discard this result and make every
                // joined caller retry in the new generation. Nothing stale is
                // cached or returned.
                flight.outcome = .invalidated
                flights.removeValue(forKey: key)
                condition.broadcast()
                condition.unlock()
                continue
            }

            if case .success(let value) = result, cachingEnabled {
                useCounter &+= 1
                evictLeastRecentlyUsedEntryIfNeeded(for: window)
                cache[window] = CacheEntry(
                    value: value,
                    capturedAt: DispatchTime.now().uptimeNanoseconds,
                    lastUse: useCounter
                )
            }
            flight.outcome = .result(result)
            flights.removeValue(forKey: key)
            condition.broadcast()
            condition.unlock()
            return try result.get()
        }
    }

    func inFlightCallerCount(for interval: DateInterval) -> Int {
        condition.lock()
        defer { condition.unlock() }
        return flights[FlightKey(generation: generation, window: WindowKey(interval))]?.callerCount ?? 0
    }

    private func purgeExpiredEntries(now: UInt64) {
        switch cacheLifetimeNanos {
        case .none:
            // Non-expiring: entries only leave via invalidation or LRU eviction.
            return
        case .some(let lifetime) where lifetime == 0:
            cache.removeAll(keepingCapacity: true)
        case .some(let lifetime):
            cache = cache.filter { _, entry in
                now >= entry.capturedAt && now - entry.capturedAt <= lifetime
            }
        }
    }

    private func evictLeastRecentlyUsedEntryIfNeeded(for window: WindowKey) {
        guard cache[window] == nil, cache.count >= maximumCacheEntries,
              let oldest = cache.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
        else { return }
        cache.removeValue(forKey: oldest)
    }
}

#endif
