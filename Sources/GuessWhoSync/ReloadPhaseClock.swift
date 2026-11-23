import Foundation
#if canImport(os)
import os
#endif

/// Points-of-interest signposts for the package's launch-critical work, so an
/// Instruments trace shows the contacts reload phases as named intervals. The
/// subsystem matches the app's (`DetailLoadSignpost`), so one filter shows
/// both. Signposts cost almost nothing while no tool is recording.
enum SyncSignpost {
    #if canImport(os)
    static let signposter = OSSignposter(
        subsystem: "com.milestonemade.guesswho",
        category: .pointsOfInterest
    )
    #endif
}

/// Splits one operation into consecutive timed phases for a single log line,
/// such as the `contacts reload phases` breadcrumb. Each `lap` closes the phase
/// that started at the previous lap (or at creation) and records its length in
/// milliseconds under the given key. Monotonic (`DispatchTime`), so a wall-clock
/// change cannot skew it.
struct ReloadPhaseClock {
    private let startedAt: UInt64
    private var lastLapAt: UInt64
    private(set) var phases: [(key: String, milliseconds: Double)] = []

    init() {
        let now = DispatchTime.now().uptimeNanoseconds
        startedAt = now
        lastLapAt = now
    }

    mutating func lap(_ key: String) {
        let now = DispatchTime.now().uptimeNanoseconds
        phases.append((key, Self.milliseconds(from: lastLapAt, to: now)))
        lastLapAt = now
    }

    /// Milliseconds from creation to now.
    var totalMilliseconds: Double {
        Self.milliseconds(from: startedAt, to: DispatchTime.now().uptimeNanoseconds)
    }

    static func milliseconds(from start: UInt64, to end: UInt64) -> Double {
        guard end >= start else { return 0 }
        return Double(end - start) / 1_000_000
    }
}
