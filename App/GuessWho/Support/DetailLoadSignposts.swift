import Darwin
import Foundation
import GuessWhoLogging
import os.signpost

/// Points-of-interest signposts around the detail-page load pipeline
/// (`ContactDetailView`, `EventDetailView`). Instruments' os_signpost track
/// shows each region as a named interval, so a Time Profiler trace of a
/// navigation answers "where did the open spend its time" directly —
/// resolve, sidecar stores, link walks, EventKit attendee scan, groups,
/// guides, photo. The regions are the measurement infrastructure for
/// detail-load profiling (the signpost analog of the `sync.contact-fetch` /
/// `sync.eventkit-fetch` log breadcrumbs) and are kept in Release builds:
/// `.pointsOfInterest` signposts are near-free when no tool is recording.
enum DetailLoadSignpost {
    /// One log handle for every detail-load region. The subsystem matches the
    /// app's Release bundle id so traces filter on one constant string in
    /// both build configurations.
    static let log = OSLog(subsystem: "com.milestonemade.guesswho", category: .pointsOfInterest)

    /// Begin a named interval. Returns the id `end(_:_:)` needs — regions can
    /// nest and interleave, so each interval carries its own signpost id.
    static func begin(_ name: StaticString, _ message: String = "") -> OSSignpostID {
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id, "%{public}s", message)
        return id
    }

    static func end(_ name: StaticString, _ id: OSSignpostID, _ message: String = "") {
        os_signpost(.end, log: log, name: name, signpostID: id, "%{public}s", message)
    }

    /// A single point-in-time marker (no duration) — used by the DEBUG
    /// navigation benchmark to mark each driven navigation in the trace.
    static func event(_ name: StaticString, _ message: String = "") {
        os_signpost(.event, log: log, name: name, signpostID: .exclusive, "%{public}s", message)
    }

    /// Wrap one async load step in a begin/end pair. `@MainActor` (helper and
    /// closure both): every detail loader is main-actor-isolated, so this
    /// avoids sending a non-Sendable closure across actors, and begin/end land
    /// on the main thread where per-thread signpost aggregation pairs them.
    @MainActor
    static func measure<T>(
        _ name: StaticString,
        _ message: String = "",
        _ body: @MainActor () async -> T
    ) async -> T {
        let id = begin(name, message)
        defer { end(name, id) }
        return await body()
    }

    /// Sync-step variant of `measure` for the synchronous main-actor reads
    /// (notes/fields envelope reads, cached-event lookups).
    @MainActor
    static func measureSync<T>(
        _ name: StaticString,
        _ message: String = "",
        _ body: @MainActor () -> T
    ) -> T {
        let id = begin(name, message)
        defer { end(name, id) }
        return body()
    }
}

/// Points-of-interest signposts for the three launch-time cache fills the app
/// starts from `GuessWhoAppDelegate`: contacts, the visible events window, and
/// the attendee/location index used by contact detail. Distinct interval names
/// make an Instruments trace answer both questions independently: "when was
/// startup data ready?" and "what delayed this contact?"
enum StartupLoadSignpost {
    static let log = OSLog(subsystem: "com.milestonemade.guesswho", category: .pointsOfInterest)

    static func begin(_ name: StaticString, _ message: String = "") -> OSSignpostID {
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id, "%{public}s", message)
        return id
    }

    static func end(_ name: StaticString, _ id: OSSignpostID, _ message: String = "") {
        os_signpost(.end, log: log, name: name, signpostID: id, "%{public}s", message)
    }
}

/// Shared monotonic elapsed-time conversion for human-readable performance
/// breadcrumbs. Wall-clock changes cannot skew a duration measured from
/// `DispatchTime`, and the result matches the `durationMs` convention already
/// used by the Contacts and EventKit adapters.
enum LoadTiming {
    static func milliseconds(since startedAt: UInt64) -> Double {
        let finishedAt = DispatchTime.now().uptimeNanoseconds
        guard finishedAt >= startedAt else { return 0 }
        return Double(finishedAt - startedAt) / 1_000_000
    }
}

/// Launch milestones measured from the moment the kernel created this
/// process, so a time includes dyld and runtime set-up as well as our own
/// work. Each milestone is one `startup milestone` log line under
/// `app.startup-load` and one points-of-interest signpost event, and each
/// fires at most once per process, so the cost is a handful of log lines per
/// launch. `docs/research/startup-contacts-load.md` reads these lines to
/// build its phase table.
@MainActor
enum StartupMilestone {
    private static let log = GuessWhoLog.logger("app.startup-load")
    private static var recorded: Set<String> = []

    /// Wall-clock time the kernel started this process, or nil when the
    /// process table can't be read. Wall clock, because that is what the
    /// kernel records; a launch is far too short for a clock change to matter.
    private static let processStartDate: Date? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()

    /// Milliseconds since the process started, or -1 when unknown.
    static func millisecondsSinceProcessStart() -> Double {
        guard let processStartDate else { return -1 }
        return Date().timeIntervalSince(processStartDate) * 1000
    }

    /// Record `name` once. Later calls with the same name do nothing, so a
    /// call site on a path that runs repeatedly (a list snapshot) still marks
    /// only the first time.
    static func record(_ name: StaticString, _ context: [String: String] = [:]) {
        let key = "\(name)"
        guard recorded.insert(key).inserted else { return }
        let elapsed = millisecondsSinceProcessStart()
        os_signpost(.event, log: StartupLoadSignpost.log, name: name, "%{public}.1f", elapsed)
        var fields: [String: String] = context
        fields["milestone"] = key
        fields["sinceProcessStartMs"] = String(format: "%.1f", elapsed)
        log.info("startup milestone", fields)
    }
}
