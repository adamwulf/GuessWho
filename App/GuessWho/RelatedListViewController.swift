import UIKit
import GuessWhoSync
import GuessWhoLogging

/// The middle pane's related list on Catalyst: one person, organization,
/// department, or group in a highlighted row at the top, then one titled
/// section per kind of relationship (`RelatedList`). See
/// `plans/related-list-pane.md`.
///
/// The list only reports clicks. The scene delegate decides what they do:
/// a row's click pushes a new related list focused on that row and shows the
/// row's page in the info pane; the focus row's click shows the focus's page
/// again. The list also reports when it is back on top after the list pushed
/// above it was popped, so the info pane can follow the focus back.
final class RelatedListViewController: UIViewController {
    // Each callback passes the row's record too, when it is a contact: the
    // record may come from the launch cache, before `contact(id:)` can
    // resolve its id.

    /// A row other than the focus row was clicked.
    var didSelectTarget: (RelatedFocus, Contact?) -> Void = { _, _ in }
    /// The focus row was clicked.
    var didSelectFocus: (RelatedFocus, Contact?) -> Void = { _, _ in }
    /// The list is on top again after Back popped the list above it.
    var didReturnToFocus: (RelatedFocus, Contact?) -> Void = { _, _ in }

    /// What this list is about. The loader can re-key a contact focus onto
    /// the record's current id; the focus row's target then replaces it.
    private(set) var focus: RelatedFocus
    /// The focus's record, for a contact focus, as of the latest load.
    private var focusContact: Contact?

    private let repository: ContactsRepository
    private let photoLoader: ContactPhotoLoader
    private let favoritesStore: FavoritesListStore
    private let loader: RelatedListLoader

    private var tableView: UITableView!
    private var dataSource: SectionedDataSource!

    /// The rows of the current snapshot, keyed by identity: the cell provider
    /// reads each row's display data here.
    private var rowsByID: [RelatedRow.ID: RelatedRow] = [:]

    private var hasLoaded = false
    private var needsReload = false
    /// Contact records changed since the last load: the next one redraws
    /// every row still shown. A new photo changes no field of the `Contact`,
    /// so its row compares equal and would keep the old avatar; the photo
    /// loader's cache is already cleared by then (as for the People list).
    private var recordsChangedSinceLoad = false
    /// The latest load whose slow reads finished, so the next load can show
    /// them until its own land (`RelatedListInput.keepingSlowReads`).
    private var lastCompleteInput: RelatedListInput?

    /// The slow half of the latest load, cancelled when a newer load starts
    /// or the list goes away, so a superseded load neither applies its rows
    /// nor starts its group walk. Written on main; read in `deinit` only to
    /// cancel, after main is done with the list.
    private nonisolated(unsafe) var loadTask: Task<Void, Never>?
    /// A reload waiting out a burst of change notifications.
    private nonisolated(unsafe) var pendingReload: Task<Void, Never>?

    /// Set when the list disappears while it is still on its nav stack: a
    /// list was pushed above it. Its next appearance is then a return.
    private var isCoveredByPush = false

    /// Observer tokens, written once on main and read only from `deinit` (see
    /// `ContactsListViewController.reloadObserver`).
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    private static let log = GuessWhoLog.logger("app.related-list")

    init(
        focus: RelatedFocus,
        focusContact: Contact?,
        repository: ContactsRepository,
        photoLoader: ContactPhotoLoader,
        favoritesStore: FavoritesListStore
    ) {
        self.focus = focus
        self.focusContact = focusContact
        self.repository = repository
        self.photoLoader = photoLoader
        self.favoritesStore = favoritesStore
        self.loader = RelatedListLoader(repository: repository)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unsupported — RelatedListViewController is code-only")
    }

    deinit {
        loadTask?.cancel()
        pendingReload?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureTableView()
        configureDataSource()
        observeChanges()
        reload(animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // A push has already made the new list the top one by now. Hiding the
        // column, or replacing the whole column, leaves this list on top, and
        // its next appearance must not count as a return.
        if let nav = navigationController, nav.viewControllers.contains(self), nav.topViewController !== self {
            isCoveredByPush = true
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The row clicked to leave is still selected; the focus row is what
        // this list stands for again.
        if isCoveredByPush, let selected = tableView.indexPathsForSelectedRows {
            for indexPath in selected {
                tableView.deselectRow(at: indexPath, animated: animated)
            }
        }
        if needsReload {
            reload(animated: false)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard isCoveredByPush else { return }
        isCoveredByPush = false
        didReturnToFocus(focus, focusContact)
    }

    /// `organizationID`'s department `old` is now called `new`
    /// (`.contactsRepositoryDepartmentDidRename`, from any window or the MCP
    /// tool). A list focused on it follows the new name, even while it sits
    /// under a pushed list; any other list ignores this (its department rows
    /// come back renamed with the reload the rename posts). Organizations
    /// are compared by the record their tokens resolve to.
    private func departmentRenamed(in organizationID: ContactID, from old: String, to new: String) {
        let repository = repository
        let renamed = focus.renamingDepartment(in: organizationID, from: old, to: new) { held, sent in
            if held == sent { return true }
            guard let heldRecord = repository.contact(id: held),
                  let sentRecord = repository.contact(id: sent) else { return false }
            return heldRecord.contactID == sentRecord.contactID
        }
        guard let renamed else { return }
        focus = renamed
        scheduleReload()
    }

    // MARK: - Loading

    /// Reload after a change notification. Changes come in bursts (one edit
    /// can post several), and a load reads every link on disk and walks the
    /// Contacts groups, so a burst becomes one load a moment later. A list
    /// off screen (under a pushed list) loads once when it appears again.
    /// `recordsChanged` says contact records may have changed, so that load
    /// redraws every row (`recordsChangedSinceLoad`).
    private func scheduleReload(recordsChanged: Bool = false) {
        if recordsChanged { recordsChangedSinceLoad = true }
        guard viewIfLoaded?.window != nil else {
            needsReload = true
            return
        }
        pendingReload?.cancel()
        pendingReload = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return // A newer change replaced this wait; it reloads instead.
            }
            self?.reload(animated: true)
        }
    }

    /// Show what the contact cache answers at once, keeping the last load's
    /// links and groups on screen, then replace those when the slow reads
    /// land. A newer load cancels this one's slow half.
    private func reload(animated: Bool) {
        needsReload = false
        pendingReload?.cancel()
        pendingReload = nil
        loadTask?.cancel()

        let input = loader.immediateInput(for: focus, opening: focusContact)
            .keepingSlowReads(of: lastCompleteInput)
        let redrawAll = recordsChangedSinceLoad
        recordsChangedSinceLoad = false
        apply(
            RelatedList.sections(for: input), animated: animated && hasLoaded, redrawAll: redrawAll, phase: "immediate"
        )
        hasLoaded = true

        loadTask = Task { @MainActor [weak self, loader] in
            let complete = await loader.completedInput(input)
            guard !Task.isCancelled, let self else { return }
            self.lastCompleteInput = complete
            self.apply(RelatedList.sections(for: complete), animated: true, phase: "complete")
        }
    }

    /// `redrawAll` redraws every row that stays, not only the ones whose
    /// data changed. `phase` is for the log only: "immediate" (contact
    /// cache) or "complete" (with links and groups).
    private func apply(_ sections: [RelatedSection], animated: Bool, redrawAll: Bool = false, phase: String) {
        if let focusRow = sections.first(where: { $0.kind == .focus })?.rows.first {
            focus = focusRow.target
            focusContact = focusRow.contact
            title = focusRow.title
        }
        var byID: [RelatedRow.ID: RelatedRow] = [:]
        var snapshot = NSDiffableDataSourceSnapshot<RelatedSectionKind, RelatedRow.ID>()
        for section in sections {
            snapshot.appendSections([section.kind])
            snapshot.appendItems(section.rows.map(\.id), toSection: section.kind)
            for row in section.rows {
                byID[row.id] = row
            }
        }
        // A row whose identity stayed but whose text or record changed (a
        // rename, a new link note) must redraw too; after a records change,
        // every row that stays does (a new photo leaves the row equal).
        let changed = snapshot.itemIdentifiers.filter { id in
            guard let old = rowsByID[id] else { return false }
            return redrawAll || old != byID[id]
        }
        snapshot.reconfigureItems(changed)
        rowsByID = byID
        dataSource.apply(snapshot, animatingDifferences: animated)
        Self.log.debug("related list loaded", [
            "phase": phase,
            "sections": sections.count,
            "rows": byID.count,
        ])
    }

    private func observeChanges() {
        let center = NotificationCenter.default
        // Link writes from a card post no repository reload, so they have a
        // notification of their own.
        let names: [Notification.Name] = [
            .contactsRepositoryDidReload, .contactsRepositoryGroupMembershipDidChange, .contactLinksDidChange,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Read the flags here: Notification isn't Sendable.
                let isReload = note.name == .contactsRepositoryDidReload
                guard !isReload || RelatedList.reloadMatters(note.userInfo) else { return }
                let recordsChanged = isReload
                    && ((note.userInfo?[ContactsRepositoryDidReloadKey.contactDataChanged] as? Bool) ?? true)
                MainActor.assumeIsolated {
                    self?.scheduleReload(recordsChanged: recordsChanged)
                }
            })
        }
        // Favorite state isn't part of a row, so a star toggled elsewhere
        // only redraws the rows on screen.
        observers.append(center.addObserver(forName: .favoritesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconfigureAllRows()
            }
        })
        observers.append(center.addObserver(
            forName: .contactsRepositoryDepartmentDidRename, object: nil, queue: .main
        ) { [weak self] note in
            // Read the payload here: Notification isn't Sendable.
            let info = note.userInfo
            guard let organizationID = info?[ContactsRepositoryDepartmentDidRenameKey.organizationID] as? ContactID,
                  let old = info?[ContactsRepositoryDepartmentDidRenameKey.oldName] as? String,
                  let new = info?[ContactsRepositoryDepartmentDidRenameKey.newName] as? String else { return }
            MainActor.assumeIsolated {
                self?.departmentRenamed(in: organizationID, from: old, to: new)
            }
        })
    }

    private func reconfigureAllRows() {
        var snapshot = dataSource.snapshot()
        guard snapshot.numberOfItems > 0 else { return }
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: - Table

    private func configureTableView() {
        tableView = NonFloatingHeaderTableView(frame: .zero, style: .plain)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.delegate = self
        // Selecting a row pushes a whole new list, so the arrow keys move
        // only the keyboard focus; Return opens the focused row.
        tableView.selectionFollowsFocus = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.register(RelatedCell.self, forCellReuseIdentifier: RelatedCell.reuseID)
        applyListRowMargins(to: tableView)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    private func configureDataSource() {
        dataSource = SectionedDataSource(tableView: tableView) { [weak self] tableView, indexPath, id in
            let cell = tableView.dequeueReusableCell(withIdentifier: RelatedCell.reuseID, for: indexPath)
            guard let self, let row = self.rowsByID[id], let cell = cell as? RelatedCell else { return cell }
            cell.configure(with: row, photoLoader: self.photoLoader, isFavorite: self.isFavorite(row.target))
            return cell
        }
        dataSource.defaultRowAnimation = .fade
    }

    private func isFavorite(_ target: RelatedFocus) -> Bool {
        switch target {
        case .contact(let id):
            return favoritesStore.isFavorite(id)
        case .department(let ref):
            guard let organization = repository.contact(id: ref.organizationID) else { return false }
            return repository.isDepartmentFavorite(ref.department, in: organization)
        case .group(let group):
            return repository.isGroupFavorite(group)
        }
    }
}

// MARK: - UITableViewDelegate

extension RelatedListViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let row = rowsByID[id] else { return }
        if row.section == .focus {
            // The focus row keeps its own highlight; the click only reopens
            // its page.
            tableView.deselectRow(at: indexPath, animated: true)
            didSelectFocus(focus, focusContact)
        } else {
            didSelectTarget(row.target, row.contact)
        }
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? RelatedCell)?.cancelPhotoLoad()
    }
}

extension RelatedListViewController: ScrollsToTop {
    func scrollToTop(animated: Bool) {
        tableView.scrollToTopRespectingAdjustedInset(animated: animated)
    }
}

extension RelatedListViewController: RowSelectionRecording {
    func rowSelectionSnapshot() -> RowSelectionSnapshot? {
        guard isViewLoaded else { return nil }
        return RowSelectionSnapshot(of: tableView, dataSource: dataSource, owner: self)
    }
}

/// Section headers come from each section's kind; the focus row's section
/// has none.
private final class SectionedDataSource: UITableViewDiffableDataSource<RelatedSectionKind, RelatedRow.ID> {
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let kinds = snapshot().sectionIdentifiers
        return kinds.indices.contains(section) ? kinds[section].title : nil
    }
}

// MARK: - Row cell

/// A related-list row: an avatar (a contact) or a symbol (a department or a
/// group), the name, a caption, and a trailing star for a favorite. The same
/// look as the other lists' contact rows. The focus row is larger and keeps
/// a tinted background, so the record the list is about stands out.
private final class RelatedCell: UITableViewCell {
    static let reuseID = "related"

    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let captionLabel = UILabel()
    private let starView = UIImageView()
    private var iconWidth: NSLayoutConstraint!
    private var iconHeight: NSLayoutConstraint!
    private var representedID: ContactID?
    private var photoTask: Task<Void, Never>?
    private var isFocus = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: .default, reuseIdentifier: reuseIdentifier)
        configureSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unsupported — RelatedCell is code-only")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelPhotoLoad()
        representedID = nil
        iconView.image = nil
    }

    /// The focus row's resting tint is read from `tintColor` (the accent
    /// color), so redraw it when that changes.
    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsUpdateConfiguration()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.listCell().updated(for: state)
        let isActive = state.isSelected || state.isHighlighted
        if isActive || isFocus {
            background.backgroundColor = isActive ? .tintColor : tintColor.withAlphaComponent(0.15)
            background.cornerRadius = 8
            background.backgroundInsets = NSDirectionalEdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10)
        }
        backgroundConfiguration = background

        nameLabel.textColor = isActive ? .white : .label
        captionLabel.highlightedTextColor = .white
        captionLabel.isHighlighted = isActive
        iconView.tintColor = isActive ? .white : .secondaryLabel
    }

    private func configureSubviews() {
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .secondaryLabel
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.numberOfLines = 1
        captionLabel.font = .preferredFont(forTextStyle: .caption1)
        captionLabel.textColor = .secondaryLabel
        captionLabel.adjustsFontForContentSizeCategory = true
        captionLabel.numberOfLines = 1

        starView.image = UIImage(systemName: "star.fill")
        starView.contentMode = .scaleAspectFit
        starView.tintColor = .systemYellow
        starView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        starView.isHidden = true
        starView.setContentHuggingPriority(.required, for: .horizontal)
        starView.setContentCompressionResistancePriority(.required, for: .horizontal)
        starView.translatesAutoresizingMaskIntoConstraints = false

        let textStack = UIStackView(arrangedSubviews: [nameLabel, captionLabel])
        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(iconView)
        contentView.addSubview(textStack)
        contentView.addSubview(starView)

        iconWidth = iconView.widthAnchor.constraint(equalToConstant: 28)
        iconHeight = iconView.heightAnchor.constraint(equalToConstant: 28)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconWidth,
            iconHeight,
            iconView.topAnchor.constraint(greaterThanOrEqualTo: contentView.layoutMarginsGuide.topAnchor),
            starView.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            starView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: starView.leadingAnchor, constant: -8),
            textStack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            textStack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
        ])
    }

    func configure(with row: RelatedRow, photoLoader: ContactPhotoLoader, isFavorite: Bool) {
        cancelPhotoLoad()
        isFocus = row.section == .focus
        let diameter: CGFloat = isFocus ? 40 : 28
        iconWidth.constant = diameter
        iconHeight.constant = diameter

        if isFocus {
            nameLabel.font = .preferredFont(forTextStyle: .headline)
            nameLabel.text = row.title
        } else if let contact = row.contact {
            nameLabel.font = .preferredFont(forTextStyle: .body)
            nameLabel.attributedText = contact.nameAttributedString
        } else {
            nameLabel.font = .preferredFont(forTextStyle: .body)
            nameLabel.text = row.title
        }
        // A non-breaking space keeps the two-line height of a row with no
        // caption, as in the People list.
        captionLabel.text = row.caption.isEmpty ? "\u{00A0}" : row.caption
        starView.isHidden = !isFavorite

        if let contact = row.contact {
            showAvatar(of: contact, diameter: diameter, photoLoader: photoLoader)
        } else {
            showSymbol(for: row.target, diameter: diameter)
        }
        setNeedsUpdateConfiguration()
    }

    private func showAvatar(of contact: Contact, diameter: CGFloat, photoLoader: ContactPhotoLoader) {
        let id = contact.contactID
        representedID = id
        iconView.layer.cornerRadius = diameter / 2
        iconView.contentMode = .scaleAspectFill
        iconView.preferredSymbolConfiguration = nil
        iconView.image = ContactAvatarImage.placeholder(for: contact, diameter: diameter)
        if let cached = photoLoader.cachedImage(for: id, kind: .thumbnail) {
            iconView.image = cached
            return
        }
        photoTask = Task { [weak self, photoLoader] in
            guard let image = await photoLoader.image(for: id, kind: .thumbnail) else { return }
            await MainActor.run {
                guard self?.representedID == id else { return }
                self?.iconView.image = image
            }
        }
    }

    /// The same symbols as the card's department and group rows.
    private func showSymbol(for target: RelatedFocus, diameter: CGFloat) {
        representedID = nil
        let name: String
        switch target {
        case .department: name = "person.2"
        case .group: name = "person.3"
        case .contact: name = "person.crop.circle"
        }
        // Not clipped to a circle: the group symbol is wider than it is tall.
        iconView.layer.cornerRadius = 0
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: diameter * 0.6)
        iconView.image = UIImage(systemName: name)
    }

    func cancelPhotoLoad() {
        photoTask?.cancel()
        photoTask = nil
    }
}
