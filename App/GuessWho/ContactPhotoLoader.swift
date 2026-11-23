import Foundation
import UIKit
import GuessWhoSync

@MainActor
@Observable
final class ContactPhotoLoader {
    private struct CacheKey: Hashable {
        let id: ContactID
        let kind: ContactPhotoKind
    }

    private final class CacheKeyBox: NSObject {
        let key: CacheKey

        init(_ key: CacheKey) {
            self.key = key
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(key)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKeyBox else { return false }
            return key == other.key
        }
    }

    private let repository: ContactsRepository
    private let notificationCenter: NotificationCenter
    /// Holds `UIImage` for a loaded photo or `NSNull` for a confirmed
    /// no-photo result. Negative entries matter since the repository stopped
    /// pre-filtering on the unreliable `imageDataAvailable` flag: every
    /// nil now costs a store round-trip, so without caching it, each list
    /// scroll would re-query the store for every photo-less contact.
    private let cache = NSCache<CacheKeyBox, AnyObject>()
    private var inFlight: [CacheKey: Task<LoadOutcome, Never>] = [:]
    private nonisolated(unsafe) var reloadObserver: NSObjectProtocol?

    /// Bumped each time the cache is dropped because contact data changed
    /// (`removeAll` / `invalidate`). A caller that keeps its own copy of a
    /// loaded photo compares this to know when that copy went stale — see
    /// `SidebarViewController.thumbnails`. An `NSCache` eviction does NOT bump
    /// it: an evicted photo is still correct, just no longer held here.
    private(set) var cacheGeneration = 0

    /// Test seam: drop each photo from the cache the moment it is stored, which
    /// `NSCache` is free to do at any time. Lets a test prove a caller never
    /// assumes `image(for:)` returning a photo means `cachedImage(for:)` will.
    var dropsStoredImagesForTesting = false

    /// Seed thumbnails from the launch cache (docs/research/contacts-startup-cache.md):
    /// what a row painted from the cached list shows until its live photo
    /// loads. Read only while the repository shows that list. Each is dropped
    /// when its contact's live thumbnail answers. `removeAll()` keeps them
    /// through the one reload that replaces the cached list, so a row's photo
    /// doesn't flash back to initials while its live load runs, and drops them
    /// on any later data change.
    private var seedImages: [ContactID: UIImage] = [:]
    /// Rows already found to have no seed during the cached paint, so a
    /// repaint doesn't read the disk again.
    private var seedMisses: Set<ContactID> = []
    private var keepsSeedsThroughNextRemoveAll = true

    init(repository: ContactsRepository, notificationCenter: NotificationCenter = .default) {
        self.repository = repository
        self.notificationCenter = notificationCenter
        reloadObserver = notificationCenter.addObserver(
            forName: .contactsRepositoryDidReload,
            object: repository,
            queue: .main
        ) { [weak self] note in
            // Presentation-only posts (sort flips, timestamp stamps) leave
            // every contact record — and therefore every decoded photo —
            // valid. Dropping the whole cache there forced every visible row
            // to refetch + re-decode its thumbnail on each contact open.
            // Absent key defaults to `true` (invalidate) for safety.
            let dataChanged = (note.userInfo?[
                ContactsRepositoryDidReloadKey.contactDataChanged
            ] as? Bool) ?? true
            let mailActivityIdentityMinted = (note.userInfo?[
                ContactsRepositoryDidReloadKey.mailActivityIdentityMinted
            ] as? Bool) ?? false
            guard dataChanged, !mailActivityIdentityMinted else { return }
            MainActor.assumeIsolated {
                self?.removeAll()
            }
        }
    }

    deinit {
        if let reloadObserver {
            notificationCenter.removeObserver(reloadObserver)
        }
    }

    func cachedImage(for id: ContactID, kind: ContactPhotoKind) -> UIImage? {
        cache.object(forKey: CacheKeyBox(CacheKey(id: id, kind: kind))) as? UIImage
    }

    /// `id`'s seed thumbnail: something to show in place of the initials
    /// while the live thumbnail loads, never a reason to skip that load. Kept
    /// in memory once read. While the cached rows show, a seed not yet in
    /// memory is read from the launch cache right here, on the main thread:
    /// a ~5 KB file and a 128 px decode for a row being configured (well under
    /// a millisecond on the benchmark simulator), so the photo paints in the
    /// same frame as its row instead of after the main thread has worked
    /// through the launch's full reload.
    func seedThumbnail(for id: ContactID) -> UIImage? {
        if let seed = seedImages[id] { return seed }
        guard repository.isShowingProvisionalContacts, !seedMisses.contains(id) else { return nil }
        guard let data = repository.listThumbnailSeedNow(for: id),
              let image = ContactThumbnailSeed.decode(data) else {
            seedMisses.insert(id)
            return nil
        }
        seedImages[id] = image
        return image
    }

    /// The three ways a load can come back, kept distinct so only DEFINITIVE
    /// results are cached: a thrown store error must stay retryable — a
    /// transient Contacts hiccup negative-cached as "no photo" would blank the
    /// photo until the next data-changed reload, even after the store recovers.
    private enum LoadOutcome {
        case loaded(UIImage)
        /// The store answered and there are no displayable bytes (or the bytes
        /// don't decode, which is deterministic until the record changes).
        case noPhoto
        /// The load threw or was cancelled — report nil, cache nothing.
        case failed
    }

    /// - Parameter savesLaunchSeed: the lists the launch cache paints
    ///   (Favorites, People, Organizations, the Mac sidebar) pass true: the
    ///   live thumbnail is then kept as the row's seed for the next launch's
    ///   cached paint, and a confirmed "no photo" removes it. Honored whoever
    ///   started the load (`seedSaveRequests`), and once per contact per cache
    ///   generation when the photo is already in memory.
    func image(for id: ContactID, kind: ContactPhotoKind, savesLaunchSeed: Bool = false) async -> UIImage? {
        let key = CacheKey(id: id, kind: kind)
        let boxed = CacheKeyBox(key)
        let wantsSeed = savesLaunchSeed && kind == .thumbnail
        if let cached = cache.object(forKey: boxed) {
            // Loaded earlier by a caller that didn't ask for a seed.
            if wantsSeed { settleLaunchSeed(cached as? UIImage, for: id) }
            // NSNull is a cached "no photo" — don't hit the store again.
            return cached as? UIImage
        }
        // A row painted from the cached list can't load its live photo yet:
        // the repository resolves photos through contacts it doesn't have
        // until the full fetch lands. Show the seed the last launch saved.
        if kind == .thumbnail, repository.isShowingProvisionalContacts {
            return seedThumbnail(for: id)
        }
        if let task = inFlight[key] {
            // The load's starter settles the seed when it finishes.
            if wantsSeed { seedSaveRequests.insert(id) }
            if case .loaded(let image) = await task.value { return image }
            return nil
        }

        let generation = cacheGeneration
        let task = Task<LoadOutcome, Never> {
            let photo: ContactPhoto?
            do {
                photo = try await repository.contactPhotoData(for: id, kind: kind)
            } catch {
                return .failed
            }
            guard let photo else { return .noPhoto }
            guard !Task.isCancelled else { return .failed }
            guard let image = await Self.decodeImage(photo, kind: kind) else {
                return .noPhoto
            }
            guard !Task.isCancelled else { return .failed }
            return .loaded(image)
        }
        inFlight[key] = task
        let outcome = await task.value
        inFlight[key] = nil
        // A cancelled task reports .failed, and cancellation only happens via
        // removeAll(), which bumps the generation — so this guard is a second
        // line of defense against caching a torn-down load.
        guard cacheGeneration == generation else { return nil }
        let seedRequested = kind == .thumbnail && (seedSaveRequests.remove(id) != nil || savesLaunchSeed)
        switch outcome {
        case .loaded(let image):
            cache.setObject(image, forKey: boxed)
            if dropsStoredImagesForTesting { cache.removeObject(forKey: boxed) }
            if kind == .thumbnail {
                seedImages[id] = nil
                if seedRequested { settleLaunchSeed(image, for: id) }
            }
            return image
        case .noPhoto:
            cache.setObject(NSNull(), forKey: boxed)
            if kind == .thumbnail {
                seedImages[id] = nil
                if seedRequested { settleLaunchSeed(nil, for: id) }
            }
            return nil
        case .failed:
            // Not an answer: a seed on screen stays until one arrives.
            return nil
        }
    }

    /// Asked to save a seed by a caller that joined a load another caller
    /// started; the starter settles it when the load finishes.
    private var seedSaveRequests: Set<ContactID> = []
    /// Contacts whose seed this cache generation already saved or removed.
    private var settledSeeds: Set<ContactID> = []

    /// Save `image` as `id`'s seed (re-rendered off the main thread; the
    /// repository writes it only when the bytes changed), or remove the seed
    /// when there is no photo. Once per contact per cache generation.
    private func settleLaunchSeed(_ image: UIImage?, for id: ContactID) {
        if image != nil {
            // Not yet writable (full access not confirmed this launch): leave
            // it unsettled, so a later request for this row saves it then.
            guard repository.acceptsListThumbnailSeeds else { return }
        }
        guard settledSeeds.insert(id).inserted else { return }
        guard let image else {
            repository.removeListThumbnailSeed(for: id)
            return
        }
        let repository = self.repository
        Task {
            let encoded = await Task.detached(priority: .utility) {
                ContactThumbnailSeed.encode(image)
            }.value
            guard let encoded else { return }
            repository.storeListThumbnailSeed(encoded, for: id)
        }
    }

    func invalidate(_ id: ContactID?) {
        // v1 invalidation is coarse. The optional id keeps call sites future-proof
        // for package-vended per-contact invalidation without exposing localID.
        removeAll()
    }

    func removeAll() {
        cacheGeneration += 1
        cache.removeAllObjects()
        for task in inFlight.values {
            task.cancel()
        }
        inFlight.removeAll()
        // A photo may have changed: settle seeds again from the next answers.
        seedSaveRequests.removeAll()
        settledSeeds.removeAll()
        // The first data change after the full fetch is the reload that
        // replaced the cached list: seeds stay up while each row's live photo
        // loads. Any later change may have changed a photo, so seeds go.
        if repository.hasCompletedInitialLoad {
            seedMisses.removeAll()
            if keepsSeedsThroughNextRemoveAll {
                keepsSeedsThroughNextRemoveAll = false
            } else {
                seedImages.removeAll()
            }
        }
    }

    private static func decodeImage(_ photo: ContactPhoto, kind: ContactPhotoKind) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            photo.displayImage(maxDimension: kind == .thumbnail ? 256 : nil)
        }.value
    }
}
