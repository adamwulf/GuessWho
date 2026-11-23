import Foundation

/// Turns thumbnail requests that arrive close together into one batched store
/// read.
///
/// Every list row asks for its own thumbnail, and a screenful of rows asks at
/// once. Read one at a time, each request pays the full per-query cost of a
/// unified Contacts read (about 180 ms at 3,000 contacts on the iOS
/// Simulator), and the reads run one after another on the adapter's queue, so
/// nine visible rows took about 1.8 s to fill in. A batch of up to 250 costs
/// about the same as one read.
///
/// The first request waits `window` for the rest of its burst; requests that
/// arrive while a batch is being read wait for the next batch, which starts as
/// soon as that read returns. Each caller gets the same answer the single read
/// gives: the bytes, `nil` for a contact without a photo, or
/// `ContactStoreError.contactNotFound` for one that doesn't resolve. A failed
/// batch fails every request in it, and nothing is cached here, so the next
/// request reads again.
@MainActor
final class ContactThumbnailBatcher {
    typealias Load = ([String]) async throws -> [String: Data?]

    private let load: Load
    private let window: Duration
    private var waiters: [String: [CheckedContinuation<Data?, Error>]] = [:]
    /// Requested ids in arrival order, so a batch reads rows top to bottom.
    private var order: [String] = []
    private var drain: Task<Void, Never>?

    /// Batches started, for tests.
    private(set) var batchCount = 0

    init(window: Duration = .milliseconds(10), load: @escaping Load) {
        self.window = window
        self.load = load
    }

    func thumbnail(localID: String) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            if waiters[localID] == nil { order.append(localID) }
            waiters[localID, default: []].append(continuation)
            if drain == nil {
                // Holds the batcher until every queued request is answered, so
                // no continuation is left waiting.
                drain = Task { await self.drainQueued() }
            }
        }
    }

    private func drainQueued() async {
        try? await Task.sleep(for: window)
        while !order.isEmpty {
            let ids = order
            let batch = waiters
            order = []
            waiters = [:]
            batchCount += 1
            do {
                let found = try await load(ids)
                for id in ids {
                    for waiter in batch[id] ?? [] {
                        if let entry = found[id] {
                            waiter.resume(returning: entry)
                        } else {
                            waiter.resume(throwing: ContactStoreError.contactNotFound(localID: id))
                        }
                    }
                }
            } catch {
                for waiter in batch.values.joined() {
                    waiter.resume(throwing: error)
                }
            }
        }
        drain = nil
    }
}
