import Foundation
import GuessWhoSync
import GuessWhoLogging

extension Notification.Name {
    /// Posted on the main thread after a link write from a card succeeds
    /// (`ContactLinksStore`). The repository posts no reload for its own link
    /// writes, and with local storage no file watcher sees them either, so
    /// this is how other views showing links (the Mac's related list) learn
    /// a link was added, edited, or removed.
    static let contactLinksDidChange = Notification.Name("ContactLinksDidChange")
}

/// App-side alias for the package's `Link` type, so SwiftUI files that
/// also import `SwiftUI.Link` can spell the contact-to-contact link as
/// `ContactLink` without a fully-qualified prefix (the package shares its
/// name with the module, so `GuessWhoSync.Link` doesn't resolve).
typealias ContactLink = Link

/// Sort-key tuple chosen so a freshly-added link lands at the bottom of
/// the list deterministically across devices.
private func linkSortKey(_ link: ContactLink) -> (Date, String) {
    (link.createdAt, link.id.uuidString)
}

/// App-side view model exposing a contact's contact↔contact links as a
/// SwiftUI-observable property, routing mutations through the package's
/// `ContactsRepository` keyed on the opaque `ContactID`.
///
/// Writes are `async`: the repository resolves-or-mints BOTH endpoints'
/// GuessWho UUIDs first (linking a never-touched contact reconciles + mints,
/// transparent to us), then writes the durable `Link`. Reads are `async` too —
/// `repository.links(for:)` walks every link sidecar on disk, so it hops off
/// the main actor. An unreconciled contact has no links yet, so reads return
/// empty until a write mints the UUID.
@MainActor
@Observable
final class ContactLinksStore {
    private let repository: ContactsRepository
    /// The opaque identity the links are keyed on. Carries the contact's current
    /// `guessWhoID`, which the repository reads links off. The first `addLink`
    /// on an unreconciled contact MINTS the UUID internally; our captured `id`
    /// still has a nil `guessWhoID`, so we `reresolve()` it post-write to pick up
    /// the minted UUID — otherwise the reload would read off the stale nil-UUID
    /// id and miss the just-written link.
    private(set) var id: ContactID

    private(set) var links: [Link] = []

    private static let log = GuessWhoLog.logger("app.contact-links")

    /// Starts EMPTY — the link read walks every link sidecar on disk, so it
    /// is `async` and cannot run in `init`. The builder
    /// (`ContactDetailView.buildSidecarStores`) populates it right after
    /// construction — normally via `seed(_:)` from the fused
    /// `contactDetailLinks(for:)` read (no second corpus walk); `reload()`
    /// (which does walk) runs after a write mutates a link.
    init(repository: ContactsRepository, id: ContactID) {
        self.repository = repository
        self.id = id
    }

    /// Seed `links` from an already-fetched snapshot — e.g. the fused
    /// `ContactsRepository.contactDetailLinks(for:)` read, which walks the
    /// link corpus once and hands back the contact-link slice — WITHOUT a
    /// second repository walk. Applies the SAME deterministic sort as
    /// `reload()`, so a seeded store and a reloaded store order links
    /// identically.
    func seed(_ raw: [Link]) {
        links = raw.sorted { linkSortKey($0) < linkSortKey($1) }
    }

    func reload() async {
        seed(await repository.links(for: id))
    }

    /// Re-derive `id` after a write that may have minted the GuessWho UUID.
    /// `contact(id:)` is reconcile-stable (resolves via the captured id's
    /// always-present `localID` even when its `guessWhoID` is still nil), so this
    /// picks up the just-minted UUID. Harmless when nothing minted — it re-derives
    /// the same id. Keeps the old id when the contact is gone (deleted).
    private func reresolve() {
        guard let contact = repository.contact(id: id) else { return }
        id = contact.contactID
    }

    /// Write ONE link joining this contact to every `others` participant with a
    /// single shared note. The repository dedups, excludes the source, and
    /// resolves-or-mints every endpoint, so a grouped selection still produces a
    /// single `Link`. Returns the created link, or `nil` on failure.
    @discardableResult
    func addLink(to others: [ContactID], note: String) async -> Link? {
        let result: Link?
        do {
            result = try await repository.addLink(from: id, to: others, note: note)
            Self.postLinksDidChange()
        } catch {
            Self.log.error("link add failed", error.logContext(["participants": String(others.count)]))
            result = nil
        }
        reresolve()
        await reload()
        return result
    }

    // setNote/remove write SYNCHRONOUSLY (single-envelope repository writes)
    // and defer only the re-read scan to a Task. Keeping the writes inline
    // preserves UI-event ordering structurally — a committed note edit can
    // never land after a subsequently-tapped delete — instead of leaning on
    // Task enqueue order.

    func setNote(id linkID: UUID, note: String) {
        do {
            try repository.setLinkNote(id: linkID, note: note)
            Self.postLinksDidChange()
        } catch {
            // The reload below shows what was actually stored.
            Self.log.error("link note edit failed", error.logContext(["linkID": linkID.uuidString]))
        }
        Task { await reload() }
    }

    func remove(id linkID: UUID) {
        do {
            try repository.removeLink(id: linkID)
            Self.postLinksDidChange()
        } catch {
            // The reload below shows what was actually stored.
            Self.log.error("link remove failed", error.logContext(["linkID": linkID.uuidString]))
        }
        Task { await reload() }
    }

    private static func postLinksDidChange() {
        NotificationCenter.default.post(name: .contactLinksDidChange, object: nil)
    }
}
