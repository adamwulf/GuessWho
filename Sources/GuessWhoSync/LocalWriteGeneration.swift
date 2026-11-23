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
