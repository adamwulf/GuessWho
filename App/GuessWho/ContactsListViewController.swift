import UIKit
import GuessWhoLogging
import GuessWhoSync

/// UIKit People list. Used by both the Catalyst 3-column shell (as the
/// supplementary column for `.people`) and the iPhone tab shell (rooted in the
/// People nav stack). Backed by a `UITableViewDiffableDataSource` keyed on
/// (section-letter, ContactID) so a repository reload only re-applies a snapshot
/// rather than invalidating the whole view. A–Z sectioning, search bound to
/// `ContactsRepository.peopleSearch`, per-row layout of a leading avatar plus a
/// name and caption subtitle.
final class ContactsListViewController: UIViewController {
    /// Closure-based selection callback so the SceneDelegate can mount a fresh
    /// `UIHostingController<ContactDetailView>` in the secondary column without
    /// this VC holding a strong reference to the split.
    var didSelectContact: (Contact) -> Void = { _ in }

    /// Multi-selection callback. The scene renders these contacts with the
    /// same detail views arranged as a Mail-style stack.
    var didSelectContacts: ([Contact]) -> Void = { _ in }

    /// Nav-bar "+" callback. The SceneDelegate owns what "add" means (create a
    /// blank record, then open its detail already editing) — this VC only
    /// vends the tap, same pattern as `didSelectContact`.
    var didRequestAddContact: () -> Void = {}

    /// A row's trailing swipe just deleted this contact from Contacts. The
    /// Catalyst shell uses it to retire a detail column still showing the
    /// record; the iPhone shell has no such column and leaves the default.
    var didDeleteContact: (ContactID) -> Void = { _ in }

    private let repository: ContactsRepository
    private let photoLoader: ContactPhotoLoader
    private let favoritesStore: FavoritesListStore

    private enum CellID: String {
        case contact
    }

    private var tableView: UITableView!
    private var searchController: UISearchController!
    private var dataSource: SectionedDataSource!

    private var sectionLetters: [String] = []

    /// The `Contact` each `ContactID` row last rendered. `ContactID` is
    /// identity-only (`==`/`hash` key on effective identity alone), so the
    /// diffable apply keeps a same-identity row in place but does NOT repaint its
    /// contents on an in-place edit — Apple's `apply(_:)` reconfigures by
    /// `Hashable` identity only, never by re-checking `==`. `applySnapshot`
    /// compares this map's `Contact` against the freshly fetched one and calls
    /// `snapshot.reconfigureItems(_:)` for the differences. Keyed by `ContactID`
    /// so it survives reloads; rebuilt to the current rows each apply.
    private var renderedContacts: [ContactID: Contact] = [:]

    private let emptyLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)

    /// Opaque token from the closure-based `addObserver` so `deinit` can remove
    /// this specific observer (not "all observers for self", which the
    /// selector-based form requires). `nonisolated(unsafe)` because it's written
    /// once (setup on main) and read only from `deinit` (nonisolated under Swift
    /// 6) — no concurrent access to guard against.
    private nonisolated(unsafe) var reloadObserver: NSObjectProtocol?

    /// Observes `.favoritesDidChange` so a star toggled in a detail view
    /// repaints the matching row here. Same `nonisolated(unsafe)` rationale as
    /// `reloadObserver`.
    private nonisolated(unsafe) var favoritesObserver: NSObjectProtocol?

    /// Observes `.contactsRepositoryProvisionalListDidChange`: the launch's
    /// cached rows, painted before the full fetch lands. Same
    /// `nonisolated(unsafe)` rationale as `reloadObserver`.
    private nonisolated(unsafe) var provisionalObserver: NSObjectProtocol?

    /// Whether this list has recorded the first frame of rows from the full
    /// fetch (`contacts_list_first_loaded_frame`), which differs from the
    /// first populated frame when the cached rows painted first.
    private var hasRecordedFirstLoadedFrame = false

    private var prefetchTasks: [ContactID: Task<Void, Never>] = [:]

    /// Selection ORDER only — the table view stays the source of truth for which
    /// rows are selected. Fed from the selection delegate methods so a
    /// multi-selection fronts the contact the user picked last.
    private let selectionRecency = ContactMultiSelectionSupport.RecencyTracker()

    /// The sidebar's outstanding "select this row" request, if any. See
    /// `PendingRowSelection`.
    private let pendingSelection = PendingRowSelection<ContactID>()

    /// Whether this list has already recorded its first-rows launch milestone.
    private var hasRecordedFirstPopulatedFrame = false

    /// Whether this list was built before the launch's contacts load
    /// finished: true when People is the launch screen (or was opened during
    /// the load), false when the user came to it afterwards. Only in the first
    /// case do the first-rows milestones measure launch.
    private var openedBeforeContactsLoaded = false

    #if targetEnvironment(simulator)
    private static let benchLog = GuessWhoLog.logger("app.startup-bench")
    #endif

    init(
        repository: ContactsRepository,
        photoLoader: ContactPhotoLoader,
        favoritesStore: FavoritesListStore
    ) {
        self.repository = repository
        self.photoLoader = photoLoader
        self.favoritesStore = favoritesStore
        super.init(nibName: nil, bundle: nil)
        title = "People"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unsupported — ContactsListViewController is code-only")
    }

    deinit {
        if let reloadObserver {
            NotificationCenter.default.removeObserver(reloadObserver)
        }
        if let favoritesObserver {
            NotificationCenter.default.removeObserver(favoritesObserver)
        }
        if let provisionalObserver {
            NotificationCenter.default.removeObserver(provisionalObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        openedBeforeContactsLoaded = !repository.hasCompletedInitialLoad

        configureTableView()
        configureSearch()
        configureNavigationItems()
        configureEmptyState()
        configureDataSource()
        observeRepositoryReloads()

        // First paint from whatever the AppDelegate's initial reload produced —
        // it kicks `repository.reload()` from didFinishLaunching, so by the time
        // the user picks People the array is usually populated. Re-applying here
        // also covers "navigated away and back" where the cached snapshot still
        // matches.
        applySnapshot(animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyPendingSelection()
        recordFirstRowsIfVisible()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        deselectSelectedTableRowOnNavigationReturn(in: tableView, animated: animated)
    }

    // MARK: - Programmatic selection

    /// Highlight `id`'s row and scroll it into view WITHOUT republishing the
    /// detail — the caller already knows which record it opened. The Catalyst
    /// sidebar's favorite children use this: clicking a child installs this list
    /// and shows the contact itself, and the row must end up looking exactly as
    /// if the user had clicked it here.
    ///
    /// Safe to call before the first snapshot lands (the sidebar selects in the
    /// same turn it builds the list, long before the repository's reload): the
    /// request is retried after snapshot completion and layout, so the row is
    /// centered once both its data and the viewport are ready.
    func select(contactID id: ContactID) {
        pendingSelection.request(id)
        applyPendingSelection()
    }

    /// Try to consume the request after snapshot completion or layout, so a row
    /// that appears with a later reload still gets selected and centered.
    private func applyPendingSelection() {
        guard isViewLoaded else { return }
        let selected = pendingSelection.applyIfPossible(in: tableView) { [self] id in
            dataSource.indexPath(for: id)
        }
        // A programmatic selection sends no delegate callback, so stamp the
        // recency tracker here the way a tap would — a follow-up shift-click
        // range then extends from this row. Ignored when nothing was selected.
        selectionRecency.recordSelection(of: selected)
    }

    // MARK: - Table view

    private func configureTableView() {
        tableView = NonFloatingHeaderTableView(frame: .zero, style: .plain)
        ContactMultiSelectionSupport.configure(tableView)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.delegate = self
        tableView.prefetchDataSource = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.sectionIndexBackgroundColor = .clear
        tableView.register(ContactCell.self, forCellReuseIdentifier: CellID.contact.rawValue)
        applyListRowMargins(to: tableView)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            // Keyboard guide, not safe area: rows stay above the search
            // keyboard instead of hiding under it. With no keyboard the guide
            // rests at the safe-area bottom, so this is the same constraint
            // the rest of the time.
            tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    /// Installs the search bar AND republishes its text to the repository, which
    /// is the load-bearing half.
    ///
    /// `peopleSearch` lives on the shared, long-lived repository; this view
    /// controller does not. Catalyst builds a BRAND NEW list for every sidebar
    /// section switch, so a fresh, empty search bar can meet a repository that
    /// still holds the previous list's query. The one clue the user gets is the
    /// empty-state label, which names the query (`updateEmptyState`) — but only
    /// when NOTHING matches. A stale query that still matches some rows filters
    /// the list silently. A fresh `UISearchController` never publishes its own
    /// empty text (measured in `StaleSearchTeardownTests`), so nothing corrects
    /// this on its own.
    ///
    /// The fix is mount-time, not teardown-time, and deliberately so. A `deinit`
    /// hook would not even fire on iPhone, where the lists are tab roots built
    /// once and never deallocated (`makeIPhonePeopleTab`), and where it did fire
    /// its timing is UIKit's to choose. `viewDidDisappear` is worse: it fires on
    /// iPhone whenever a detail is pushed, which would drop the filter while the
    /// bar still showed the query — the same disagreement, inverted. Publishing
    /// the bar's own text here, before `viewDidLoad`'s first `applySnapshot`,
    /// makes the two agree by construction and keeps the first paint unfiltered.
    ///
    /// Note this is NOT the rule for every piece of shared list state.
    /// `sortOrder`, `peopleFilter`, `organizationsFilter` and the Events tab's
    /// `filter` all survive a teardown, and correctly so — but the reason is
    /// structural, not cosmetic. Each posts its own repository's reload
    /// notification from its `didSet` — `.contactsRepositoryDidReload` for the
    /// three contact fields, `.eventsRepositoryDidReload` for the Events filter
    /// — and every list rebuilds its pull-down menus both at mount and in that
    /// observer (`refreshSortMenu` / `refreshFilterMenu` on the contact lists,
    /// inline on the Events list), so the checkmark always tracks the value.
    /// The three search fields are bare `var`s with no `didSet`
    /// (`ContactsRepository.peopleSearch` / `organizationsSearch`,
    /// `EventsRepository.searchText`) — nothing republishes when they change,
    /// which is exactly why a bar and a query can drift apart. Put the
    /// user-facing difference plainly: an empty search bar affirmatively
    /// MISREPRESENTS the filter in force, while an icon-only filter glyph makes
    /// no claim about its value at all. (Neither glyph shows its value without
    /// opening the menu; that is a real but separate complaint.) The sort order
    /// is additionally persisted and restored at launch (`SortOrderSetting`).
    ///
    /// KNOWN LIMIT — multi-scene. The repository is app-wide while these fields
    /// are per-view state, so two windows (Catalyst New Window, iPad Split View)
    /// share one query. This makes that case differently wrong rather than
    /// right: mounting a list in the second window now clears a query the first
    /// window is still showing in its bar. Before this change the second window
    /// inherited the first window's query instead. Fixing it properly means
    /// taking the query off app-wide state and giving each list its own, which
    /// is a larger change than this one.
    private func configureSearch() {
        searchController = UISearchController(searchResultsController: nil)
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = "Search people"
        searchController.installKeyboardDismissal(for: tableView)
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        // Mirror the bar, rather than assigning "", so the invariant reads as
        // "the filter is whatever the user can see in the bar" — still correct
        // if state restoration ever seeds the bar with text.
        repository.peopleSearch = searchController.searchBar.text ?? ""
    }

    /// Install the nav bar's right items: "+" (add contact, rightmost) and the
    /// global sort pull-down. The sort menu is rebuilt from
    /// `repository.sortOrder` on every call (see `makeSortBarButtonItem` in
    /// `SortOrderSetting`), so this covers the initial checkmark;
    /// `refreshSortMenu()` refreshes it from the reload observer so a change
    /// made in another list moves the checkmark here too. The sort item is
    /// held in `sortBarButtonItem` because `navigationItem.rightBarButtonItem`
    /// now resolves to the "+".
    private func configureNavigationItems() {
        let addItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            primaryAction: UIAction { [weak self] _ in self?.didRequestAddContact() }
        )
        addItem.accessibilityLabel = "Add Contact"
        let sortItem = makeSortBarButtonItem(repository: repository)
        sortBarButtonItem = sortItem
        let filterItem = makeLinkFilterBarButtonItem(
            current: repository.peopleFilter,
            allTitle: "All People"
        ) { [weak repository] filter in
            repository?.peopleFilter = filter
        }
        filterBarButtonItem = filterItem
        // Right bar items render right-to-left (index 0 is rightmost): "+" stays
        // rightmost, then the sort glyph beside it, then the filter glyph on the
        // left. Left-to-right the user reads: filter, sort, +.
        navigationItem.rightBarButtonItems = [addItem, sortItem, filterItem]
    }

    private var sortBarButtonItem: UIBarButtonItem?
    private var filterBarButtonItem: UIBarButtonItem?

    /// - Parameter includingCachedRows: true only to navigate; see
    ///   `ContactMultiSelectionSupport.selectedContacts`.
    private func selectedContacts(includingCachedRows: Bool = false) -> [Contact] {
        ContactMultiSelectionSupport.selectedContacts(
            in: tableView,
            repository: repository,
            recency: selectionRecency,
            includingCachedRows: includingCachedRows,
            itemIdentifier: { [weak self] in self?.dataSource.itemIdentifier(for: $0) }
        )
    }

    /// The row context menu ("Add to Group"). Lazy so the closures capture a
    /// fully-initialized `self`; see `AddToGroupMenu` for the target rule.
    private lazy var addToGroupMenu = AddToGroupMenu(
        repository: repository,
        host: self,
        contactAt: { [weak self] indexPath in
            guard let self, let id = self.dataSource.itemIdentifier(for: indexPath) else { return nil }
            return self.repository.contact(id: id)
        },
        selection: { [weak self] in self?.selectedContacts() ?? [] }
    )

    /// The row's trailing swipe ("Delete"). Lazy for the same reason as
    /// `addToGroupMenu`. The reload the delete triggers is what removes the
    /// row; `didDeleteContact` then lets the shell retire a stale detail.
    private lazy var rowDeletion = ContactRowDeletion(
        repository: repository,
        host: self,
        didDelete: { [weak self] id in self?.didDeleteContact(id) }
    )

    private func notifySelectionChanged(_ contacts: [Contact]? = nil) {
        let contacts = contacts ?? selectedContacts(includingCachedRows: true)
        if contacts.count == 1, let contact = contacts.first {
            didSelectContact(contact)
        } else if contacts.count > 1 {
            didSelectContacts(contacts)
        }
    }

    /// Rebuild the sort button's menu so its checkmark tracks the live global
    /// order. Called from the reload observer because a sort change posts
    /// `.contactsRepositoryDidReload`, and the menu is otherwise cached at the
    /// order it was built with.
    private func refreshSortMenu() {
        sortBarButtonItem?.menu = makeSortMenu(repository: repository)
    }

    private func refreshFilterMenu() {
        filterBarButtonItem?.menu = makeLinkFilterMenu(
            current: repository.peopleFilter,
            allTitle: "All People"
        ) { [weak repository] filter in
            repository?.peopleFilter = filter
        }
    }

    private func configureEmptyState() {
        emptyLabel.text = "No People"
        emptyLabel.font = .preferredFont(forTextStyle: .body)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        activityIndicator.hidesWhenStopped = true
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(activityIndicator)

        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.layoutMarginsGuide.leadingAnchor),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.layoutMarginsGuide.trailingAnchor),
            activityIndicator.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])
    }

    private func configureDataSource() {
        // Capture self weakly in the cell provider so a deinit mid-reload can't
        // leak a strong reference cycle.
        dataSource = SectionedDataSource(
            tableView: tableView
        ) { [weak self] tableView, indexPath, id in
            let cell = tableView.dequeueReusableCell(withIdentifier: CellID.contact.rawValue, for: indexPath)
            // `listContact`: before the full fetch lands, a row painted from
            // the launch cache renders from its cached values.
            guard let self, let contact = self.repository.listContact(id: id) else { return cell }
            (cell as? ContactCell)?.configure(
                with: contact,
                photoLoader: self.photoLoader,
                isFavorite: self.favoritesStore.isFavorite(contact.contactID),
                linkCount: self.repository.linkCount(for: contact)
            )
            return cell
        }
        dataSource.defaultRowAnimation = .fade
    }

    // MARK: - Snapshot wiring

    @MainActor
    private func observeRepositoryReloads() {
        // Repository fires `.contactsRepositoryDidReload` after its async fetch
        // lands. A notification is simpler than `withObservationTracking` for
        // this one-shot refresh — UIKit only needs to know "the array changed",
        // not which property.
        //
        // Pinned to OperationQueue.main so a future off-main post (Task.detached,
        // a background queue, …) still applies the diffable snapshot from the
        // main thread — `UITableViewDiffableDataSource.apply` is main-thread-only
        // and would crash otherwise. Today the repository is @MainActor so posts
        // come from main; the pin is defensive.
        reloadObserver = NotificationCenter.default.addObserver(
            forName: .contactsRepositoryDidReload,
            object: nil,
            queue: .main
        ) { [weak self] note in
            // Read the flag here, outside the main-actor closure: Notification
            // isn't Sendable, so the closure captures only the Bool.
            let contactDataChanged = (note.userInfo?[ContactsRepositoryDidReloadKey.contactDataChanged] as? Bool) ?? true
            // OperationQueue.main delivers on the main thread, but Swift can't
            // statically prove the closure is @MainActor — assert it so the
            // diffable apply runs in the right isolation context.
            MainActor.assumeIsolated {
                // Move the sort button's checkmark first: a global sort change
                // posts this same notification, so the menu must re-read the
                // live order too, not just the snapshot.
                self?.refreshSortMenu()
                self?.refreshFilterMenu()
                self?.applySnapshot(animated: true)
                if contactDataChanged {
                    Task { @MainActor [weak self] in self?.reconfigureAllRows() }
                }
            }
        }

        // Favorite status isn't part of `Contact`, so applySnapshot's
        // rendered-contact diff can't detect a star toggle — reconfigure the
        // current rows explicitly when the favorites list changes (posted by
        // `FavoritesListStore.reload()` after every toggle).
        favoritesObserver = NotificationCenter.default.addObserver(
            forName: .favoritesDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconfigureAllRows()
            }
        }

        // The launch's cached rows (docs/research/contacts-startup-cache.md):
        // paint them at once, without animation, as a first paint. The full
        // fetch's `.contactsRepositoryDidReload` replaces them through the
        // observer above; when nothing changed no row moves.
        provisionalObserver = NotificationCenter.default.addObserver(
            forName: .contactsRepositoryProvisionalListDidChange,
            object: repository,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applySnapshot(animated: false)
            }
        }
    }

    /// Re-run the cell provider for every row in the current snapshot so the
    /// favorite stars repaint. Reconfigure only touches on-screen cells, so
    /// this is cheap even for a large list.
    private func reconfigureAllRows() {
        var snapshot = dataSource.snapshot()
        guard snapshot.numberOfItems > 0 else { return }
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func applySnapshot(animated: Bool) {
        let signpostID = StartupLoadSignpost.begin("contacts_list_snapshot")
        let buildStartedAt = DispatchTime.now().uptimeNanoseconds
        let sections = repository.peopleSectionIDs
        sectionLetters = sections.map { $0.0 }
        // Time orders section into relative-time buckets ("Today", "This Week",
        // …) where an A–Z scrubber is meaningless, so hide it; name orders keep
        // the index. The data source reads this flag from
        // `sectionIndexTitles(for:)`; set it before apply so the index appears/
        // disappears in the same pass as the new sections.
        dataSource.showsSectionIndex = !repository.sortOrder.isTimeOrder

        var snapshot = NSDiffableDataSourceSnapshot<String, ContactID>()
        snapshot.appendSections(sectionLetters)
        // De-dupe by effective identity across the WHOLE snapshot: two ContactIDs
        // sharing an effectiveID are EQUAL (identity-only) and `appendItems` traps
        // on a duplicate. Duplicates arise only in the transient pre-reconcile
        // window where two contacts momentarily carry the same guessWhoID (until
        // reconciliation collapses them). First occurrence wins which token is
        // KEPT, but the cell renders whatever `repository.contact(id:)` resolves
        // (the index's last-writer for that effectiveID) — the VC doesn't pick.
        var seen = Set<ContactID>()
        for (letter, contactIDs) in sections {
            let unique = contactIDs.filter { seen.insert($0).inserted }
            snapshot.appendItems(unique, toSection: letter)
        }

        // ContactID is identity-only, so the diffable apply keeps a same-identity
        // row in place but will NOT repaint its contents on an in-place edit
        // (Apple's apply(_:) reconfigures by Hashable identity only, never by
        // re-checking ==). Detect content changes explicitly: for each row in
        // BOTH the last render and the new snapshot, compare the last-rendered
        // Contact against the fresh one (Contact is Equatable) and reconfigure
        // the ones that differ. Only reconfigure IDs present in the new snapshot
        // — brand-new/removed rows are apply's inserts/deletes, and including
        // them here traps.
        let currentIDs = Set(snapshot.itemIdentifiers)
        let changed = currentIDs.filter { id in
            guard let previous = renderedContacts[id] else { return false }
            return previous != repository.listContact(id: id)
        }
        if !changed.isEmpty {
            snapshot.reconfigureItems(Array(changed))
        }

        // Rebuild the render map to exactly this snapshot's rows so a removed
        // row's stale Contact can't linger and a re-added row compares fresh next
        // time.
        var rendered: [ContactID: Contact] = [:]
        for id in currentIDs {
            rendered[id] = repository.listContact(id: id)
        }
        renderedContacts = rendered

        let buildMs = LoadTiming.milliseconds(since: buildStartedAt)
        let applyStartedAt = DispatchTime.now().uptimeNanoseconds
        dataSource.apply(snapshot, animatingDifferences: animated) { [weak self] in
            self?.applyPendingSelection()
        }
        let applyMs = LoadTiming.milliseconds(since: applyStartedAt)
        StartupLoadSignpost.end("contacts_list_snapshot", signpostID, "\(snapshot.numberOfItems)")
        recordStartupSnapshot(rows: snapshot.numberOfItems, buildMs: buildMs, applyMs: applyMs, animated: animated)

        updateEmptyState()
    }

    /// Milestones for the first snapshot that shows rows in a window: when it
    /// was applied, and the next main-queue turn after it (the frame that
    /// commits it), the first frame with contacts on screen. They fire once
    /// per process, so they measure launch only when People is the launch
    /// screen; `openedBeforeContactsLoaded` in their context says which.
    /// `cached` says whether those rows came from the launch cache; then
    /// `contacts_list_first_loaded_frame` marks the first frame of rows from
    /// the full fetch.
    private func recordStartupSnapshot(rows: Int, buildMs: Double, applyMs: Double, animated: Bool) {
        let cached = repository.isShowingProvisionalContacts
        #if targetEnvironment(simulator)
        if StartupBenchmark.isMeasuring(.people) {
            Self.benchLog.info("bench list snapshot", [
                "list": "people",
                "rows": rows,
                "cached": cached,
                "buildMs": String(format: "%.1f", buildMs),
                "applyMs": String(format: "%.1f", applyMs),
                "animated": animated,
                "sinceProcessStartMs": String(format: "%.1f", StartupMilestone.millisecondsSinceProcessStart()),
            ])
        }
        #endif
        lastStartupSnapshot = (rows, buildMs, applyMs, cached)
        recordFirstRowsIfVisible()
    }

    /// The last applied snapshot's figures, for `recordFirstRowsIfVisible()`.
    private var lastStartupSnapshot: (rows: Int, buildMs: Double, applyMs: Double, cached: Bool)?

    /// Records the first-rows milestones once rows are applied AND the list is
    /// in a window, whichever comes last: the launch cache's rows can be
    /// applied while the list is still being built, before it has a window, so
    /// this also runs from `viewDidLayoutSubviews`.
    private func recordFirstRowsIfVisible() {
        guard let snapshot = lastStartupSnapshot, snapshot.rows > 0, viewIfLoaded?.window != nil else { return }
        let (rows, buildMs, applyMs, cached) = snapshot
        let openedBeforeContactsLoaded = "\(openedBeforeContactsLoaded)"
        if !cached, !hasRecordedFirstLoadedFrame {
            hasRecordedFirstLoadedFrame = true
            DispatchQueue.main.async {
                StartupMilestone.record("contacts_list_first_loaded_frame", [
                    "openedBeforeContactsLoaded": openedBeforeContactsLoaded,
                ])
            }
        }
        guard !hasRecordedFirstPopulatedFrame else { return }
        hasRecordedFirstPopulatedFrame = true
        StartupMilestone.record("contacts_list_first_snapshot", [
            "rows": "\(rows)",
            "cached": "\(cached)",
            "buildMs": String(format: "%.1f", buildMs),
            "applyMs": String(format: "%.1f", applyMs),
            "openedBeforeContactsLoaded": openedBeforeContactsLoaded,
        ])
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let visibleIDs = (self.tableView.indexPathsForVisibleRows ?? [])
                .compactMap { self.dataSource.itemIdentifier(for: $0) }
            StartupMilestone.record("contacts_list_first_populated_frame", [
                "visibleRows": "\(visibleIDs.count)",
                "cached": "\(cached)",
                "openedBeforeContactsLoaded": openedBeforeContactsLoaded,
            ])
            #if targetEnvironment(simulator)
            if StartupBenchmark.isMeasuring(.people) {
                StartupBenchmark.measurePhotos(
                    visibleIDs: visibleIDs, photoLoader: self.photoLoader, repository: self.repository)
            }
            #endif
        }
    }

    private func updateEmptyState() {
        let isEmpty = sectionLetters.isEmpty
        emptyLabel.isHidden = !isEmpty || repository.isLoading
        if isEmpty && repository.isLoading {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
        }
        if isEmpty && !repository.peopleSearch.isEmpty {
            emptyLabel.text = "No people match \"\(repository.peopleSearch)\"."
        } else if repository.peopleFilter == .linked {
            emptyLabel.text = "No Linked People"
        } else {
            emptyLabel.text = "No People"
        }
    }
}

// MARK: - UITableViewDelegate

extension ContactsListViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // Stamp the row BEFORE the iPhone editing-mode early return: a
        // two-finger editing selection reports every row through here even
        // though it doesn't republish the detail, and shift-click ranges on
        // Catalyst arrive as one callback per row, so this is the one place
        // that sees selection order on both platforms.
        selectionRecency.recordSelection(of: dataSource.itemIdentifier(for: indexPath))
        // The user picked a row, so drop any still-unfulfilled sidebar request:
        // honoring it on a later reload would add a second highlighted row to
        // this multi-selection table.
        pendingSelection.cancel()
        #if !targetEnvironment(macCatalyst)
        guard !tableView.isEditing else { return }
        #endif
        notifySelectionChanged()
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        // Recorded on every platform (unlike the republish below) so a
        // deselect-then-reselect returns the row to the front of the stack.
        selectionRecency.recordDeselection(of: dataSource.itemIdentifier(for: indexPath))
        #if targetEnvironment(macCatalyst)
        notifySelectionChanged()
        #endif
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? ContactCell)?.cancelPhotoLoad()
    }

    /// The user is scrolling this list themselves, so retire an unfulfilled
    /// sidebar request — a reload landing minutes later must not scroll a row
    /// they have moved on from back into view.
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingSelection.cancel()
    }

    /// Right-click (Catalyst) / long-press (iPhone, iPad). Deliberately does NOT
    /// touch the table's selection — on Catalyst that would replace the detail
    /// pane the user is reading.
    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        addToGroupMenu.configuration(forRowAt: indexPath)
    }

    /// Trailing swipe: Delete. Confirms, then removes the record from
    /// Contacts — the same write as "Delete Contact" in the detail view's edit
    /// mode (see `ContactRowDeletion`). On Catalyst the gesture is a two-finger
    /// trackpad swipe across the row. A row that no longer resolves gets an
    /// actionless configuration rather than nil: nil would hand it to UIKit's
    /// default delete, which the diffable base never carries out.
    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath),
              let contact = repository.contact(id: id) else {
            return ContactRowDeletion.noActions
        }
        return rowDeletion.swipeConfiguration(for: contact)
    }
}

// MARK: - UITableViewDataSourcePrefetching

extension ContactsListViewController: UITableViewDataSourcePrefetching {
    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard let id = dataSource.itemIdentifier(for: indexPath),
                  prefetchTasks[id] == nil,
                  photoLoader.cachedImage(for: id, kind: .thumbnail) == nil else { continue }
            prefetchTasks[id] = Task { [weak self, photoLoader] in
                _ = await photoLoader.image(for: id, kind: .thumbnail, savesLaunchSeed: true)
                await MainActor.run {
                    self?.prefetchTasks[id] = nil
                }
            }
        }
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard let id = dataSource.itemIdentifier(for: indexPath) else { continue }
            prefetchTasks[id]?.cancel()
            prefetchTasks[id] = nil
        }
    }
}

extension ContactsListViewController: ScrollsToTop {
    func scrollToTop(animated: Bool) {
        tableView.scrollToTopRespectingAdjustedInset(animated: animated)
    }
}

extension ContactsListViewController: RowSelectionRecording {
    func rowSelectionSnapshot() -> RowSelectionSnapshot? {
        guard isViewLoaded else { return nil }
        return RowSelectionSnapshot(of: tableView, dataSource: dataSource, owner: self)
    }
}

/// Subclasses the diffable data source to expose the section-title hook.
/// `titleForHeaderInSection` lives on `UITableViewDataSource`, but the diffable
/// data source's default implementation doesn't forward it — overriding here is
/// the documented way to add A–Z section headers + the right-side index
/// scrubber.
private final class SectionedDataSource: UITableViewDiffableDataSource<String, ContactID> {
    /// Whether the right-side A–Z scrubber is shown. The VC sets this to
    /// `!repository.sortOrder.isTimeOrder` before each apply: NAME orders have
    /// A–Z letter sections and a useful index; TIME orders have bucket-name
    /// sections ("Today", "This Week", …) where an alphabetical index is
    /// meaningless, so it's hidden.
    var showsSectionIndex = true

    /// Editable in both modes. In Select mode this is what draws the
    /// multi-select circles; while browsing it is what lets UIKit begin the
    /// trailing swipe (a row that cannot be edited never swipes). Unlocking
    /// the swipe is safe only because the delegate supplies its own trailing
    /// configuration for every row: with none, UIKit falls back to the
    /// diffable base's built-in Delete, whose commit never touches the
    /// snapshot.
    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        true
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        // The snapshot's section identifier IS the letter — use it directly.
        snapshot().sectionIdentifiers[safe: section]
    }

    override func sectionIndexTitles(for tableView: UITableView) -> [String]? {
        // Suppress the scrubber for time orders — bucket-name sections don't
        // form an alphabetical index.
        guard showsSectionIndex else { return nil }
        let titles = snapshot().sectionIdentifiers
        return titles.isEmpty ? nil : titles
    }

    override func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
        // sectionIndexTitles matches sectionIdentifiers 1:1, so the index IS the
        // section number.
        index
    }
}

private extension Array {
    /// Safe-indexed lookup so `tableView.numberOfSections` briefly disagreeing
    /// with the snapshot during an animated apply can't crash the section-title
    /// call.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - UISearchResultsUpdating

extension ContactsListViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard repository.peopleSearch != text else { return }
        repository.peopleSearch = text
        // peopleSearch only re-filters the computed property; nothing republishes
        // on its own, so apply a fresh snapshot here.
        applySnapshot(animated: false)
    }
}

// MARK: - Row cell

/// Two-line contact row: leading avatar thumbnail (initials-circle fallback from
/// `ContactAvatarImage`), name with bold family name, caption-sized subtitle
/// showing "jobTitle, organizationName" (a non-breaking space when empty keeps
/// every row the same height), and a trailing star on favorited contacts.
private final class ContactCell: UITableViewCell {
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let linkCountLabel = UILabel()
    private let starView = UIImageView()
    // Spacing between the text stack and the link-count label. A hidden
    // (empty, zero-width) label still holds its -8 spacer, which would stack
    // with the label's own -8 trailing spacer and steal ~8pt from the text on
    // every linkless row; collapsing this to 0 when hidden makes such rows
    // reclaim the full width up to the star exactly as before this feature.
    private var textToLinkCountSpacing: NSLayoutConstraint?
    private var representedID: ContactID?
    private var photoTask: Task<Void, Never>?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .default, reuseIdentifier: reuseIdentifier)
        configureSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unsupported — ContactCell is code-only")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelPhotoLoad()
        representedID = nil
        iconView.image = nil
        linkCountLabel.text = nil
        linkCountLabel.isHidden = true
        textToLinkCountSpacing?.constant = 0
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.listPlainCell().updated(for: state)
        if state.isSelected || state.isHighlighted {
            background.backgroundColor = .tintColor
            background.cornerRadius = 8
            background.backgroundInsets = NSDirectionalEdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10)
        }
        backgroundConfiguration = background

        // Set attributed names directly; highlightedTextColor is for plain labels.
        nameLabel.textColor = state.isSelected || state.isHighlighted ? .white : .label
        for label in [subtitleLabel, linkCountLabel] {
            label.highlightedTextColor = .white
            label.isHighlighted = state.isSelected || state.isHighlighted
        }
    }

    private func configureSubviews() {
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .secondaryLabel
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title2)
        iconView.clipsToBounds = true
        iconView.layer.cornerRadius = 14
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .preferredFont(forTextStyle: .body)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.numberOfLines = 1

        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.numberOfLines = 1

        // Trailing "N links" caption, shown only when the contact has at least
        // one link (hidden otherwise, so a linkless row looks unchanged).
        linkCountLabel.font = .preferredFont(forTextStyle: .caption1)
        linkCountLabel.textColor = .secondaryLabel
        linkCountLabel.adjustsFontForContentSizeCategory = true
        linkCountLabel.numberOfLines = 1
        linkCountLabel.isHidden = true
        linkCountLabel.setContentHuggingPriority(.required, for: .horizontal)
        linkCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        linkCountLabel.translatesAutoresizingMaskIntoConstraints = false

        // Trailing favorite star. The image stays installed and only
        // `isHidden` toggles, so the star's intrinsic size keeps the layout
        // deterministic (an image-less UIImageView has no intrinsic size) and
        // every row reserves the same text width whether or not it's starred.
        starView.image = UIImage(systemName: "star.fill")
        starView.contentMode = .scaleAspectFit
        starView.tintColor = .systemYellow
        starView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        starView.isHidden = true
        starView.setContentHuggingPriority(.required, for: .horizontal)
        starView.setContentCompressionResistancePriority(.required, for: .horizontal)
        starView.translatesAutoresizingMaskIntoConstraints = false

        let textStack = UIStackView(arrangedSubviews: [nameLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(iconView)
        contentView.addSubview(textStack)
        contentView.addSubview(linkCountLabel)
        contentView.addSubview(starView)

        let textToLinkCount = textStack.trailingAnchor.constraint(equalTo: linkCountLabel.leadingAnchor, constant: 0)
        textToLinkCountSpacing = textToLinkCount

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            starView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            starView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            linkCountLabel.trailingAnchor.constraint(equalTo: starView.leadingAnchor, constant: -8),
            linkCountLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textToLinkCount,
            textStack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            textStack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
        ])
    }

    func configure(with contact: Contact, photoLoader: ContactPhotoLoader, isFavorite: Bool, linkCount: Int) {
        cancelPhotoLoad()
        let id = contact.contactID
        representedID = id
        iconView.contentMode = .scaleAspectFill
        let placeholder = ContactAvatarImage.placeholder(for: contact, diameter: 28)
        if let cached = photoLoader.cachedImage(for: id, kind: .thumbnail) {
            iconView.image = cached
        } else {
            // The launch cache's seed photo, if this row has one, stands in
            // until the live photo answers (docs/research/contacts-startup-cache.md).
            iconView.image = photoLoader.seedThumbnail(for: id) ?? placeholder
            photoTask = Task { [weak self, photoLoader] in
                let image = await photoLoader.image(for: id, kind: .thumbnail, savesLaunchSeed: true)
                await MainActor.run {
                    guard self?.representedID == id else { return }
                    // A "no photo" answer has dropped the seed, so the initials
                    // show; a failed load keeps the seed until a real answer.
                    self?.iconView.image = image ?? photoLoader.seedThumbnail(for: id) ?? placeholder
                }
            }
        }
        nameLabel.attributedText = contact.nameAttributedString
        setNeedsUpdateConfiguration()
        // Non-breaking space when there's no jobTitle/organizationName — an empty
        // string would collapse the second line and shrink the row.
        subtitleLabel.text = Self.subtitle(for: contact).isEmpty ? "\u{00A0}" : Self.subtitle(for: contact)
        // Reset every configure so a recycled cell never shows a stale count.
        // The spacing constraint flips with visibility so a hidden label
        // collapses flush and the text reclaims the full width (see property).
        if linkCount > 0 {
            linkCountLabel.text = linkCount == 1 ? "1 link" : "\(linkCount) links"
            linkCountLabel.isHidden = false
            textToLinkCountSpacing?.constant = -8
        } else {
            linkCountLabel.text = nil
            linkCountLabel.isHidden = true
            textToLinkCountSpacing?.constant = 0
        }
        starView.isHidden = !isFavorite
    }

    func cancelPhotoLoad() {
        photoTask?.cancel()
        photoTask = nil
    }

    private static func subtitle(for contact: Contact) -> String {
        guard contact.contactType == .person else { return "" }
        let title = contact.jobTitle
        let org = contact.organizationName
        if !title.isEmpty, !org.isEmpty { return "\(title), \(org)" }
        if !title.isEmpty { return title }
        return org
    }
}
