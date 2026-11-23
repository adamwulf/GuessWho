import Foundation

/// A thread-safe counter of this device's sidecar writes; see
/// `GuessWhoSync.localWriteGeneration`. Writes happen on many threads, so the
/// value sits behind a lock.
final class LocalWriteGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func advance() {
        lock.lock()
        value &+= 1
        lock.unlock()
    }

    var current: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Tells a corpus walk running on another thread to stop: the contacts
/// reload sets it when a newer refresh supersedes the walk it started early,
/// so the walk reads no more files for a result nobody will use.
final class CorpusWalkStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var finished = false

    /// Asks the walk to stop. Returns true when the walk was still running,
    /// false when it had already finished (its result is then just unused).
    @discardableResult
    func stop() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        return !finished
    }

    /// Called by the walk when it returns or throws.
    func markFinished() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}

/// Thrown by a corpus walk that was told to stop.
struct CorpusWalkStopped: Error {}
