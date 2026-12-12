import UIKit
import SwiftUI
import GuessWhoSync
import GuessWhoLogging

/// UIKit `UIWindowSceneDelegate` that owns the per-scene `UIWindow`
/// and picks its root view controller based on the build target:
///
/// * Mac Catalyst → a 3-column `UISplitViewController` (sidebar /
///   content / detail); selecting a row REPLACES the secondary column.
/// * iPhone and iPad regular-width → a `PermissionGateViewController`
///   that swaps between a ContentUnavailable gate and a
///   `UITabBarController` of navigation stacks (Favorites / People /
///   Organizations / Events / Guides / Groups); selecting a row PUSHES a
///   `UIHostingController(rootView: ContactDetailView…)` or
///   `EventDetailView` onto the tab's nav stack.
///
/// Both shells reuse the same UIKit list controllers. iPad regular-width
/// lands in the tab shell, not a Catalyst-shaped split view.
@objc(GuessWhoSceneDelegate)
final class GuessWhoSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    /// The current UI selection this scene would restore to. Updated as the user
    /// switches sections and opens/closes detail; handed back to the system in
    /// `stateRestorationActivity(for:)` when the scene disconnects. Nil until the
    /// first section is selected. See `RestorationState`.
    private var restorationState: RestorationState?

    /// Which section's list is mounted in the supplementary column right now.
    /// Set wherever a section list is installed; `showSection` returns early
    /// when asked for the one already there.
    ///
    /// Deliberately NOT read off `restorationState`: that is seeded from the
    /// restoration activity BEFORE anything is mounted, so keying the guard on
    /// it would swallow the very first click and leave the column empty.
    private var mountedSection: SidebarTab?

    /// One-shot observer for the first `contactsRepositoryDidReload`, used to
    /// finish restoring a contact detail when the contacts cache wasn't loaded
    /// yet at scene connect. Cleared on first fire. MainActor-isolated so the
    /// stored `NSObjectProtocol` token never crosses an actor boundary.
    private var restorationReloadObserver: NSObjectProtocol?

    /// Wake sheets that asked to close while a sheet or alert covered them;
    /// each closes after what covers it has closed (`dismissHandoffSheet`).
    /// Weak, so a sheet that goes away some other way drops out.
    private let sheetsAwaitingDismissal = NSHashTable<UIViewController>.weakObjects()

    #if DEBUG && targetEnvironment(macCatalyst)
    private var navBenchmarkTask: Task<Void, Never>?
    #endif

    #if targetEnvironment(macCatalyst)
    /// Strong references to the Catalyst columns so the sidebar callback can
    /// swap supplementary/secondary view controllers on each tab switch without
    /// walking the split's child stack.
    private var split: UISplitViewController?
    private var sidebar: SidebarViewController?
    /// The Mail Add Contact editor while it is on screen, so another Add
    /// click keeps it instead of stacking a second one.
    private weak var mailNewContactEditor: UIViewController?
    /// Asks before a navigation replaces a detail column whose contact editor
    /// has unsaved changes. Every list, sidebar and wake path that replaces
    /// the column goes through it (`confirmingDiscard`), and so does the pop
    /// back from a group or folder that disappears under a pushed members
    /// list. A push inside the column keeps the editor on its stack, so it
    /// doesn't ask; the Back button isn't asked about either.
    private lazy var detailGate = DetailReplacementGate(
        editorWithUnsavedChanges: { [weak self] in self?.unsavedContactEditor()?.gwContactEditor },
        present: { [weak self] question in
            guard let self, let presenter = self.topmostPresenter() else { return false }
            self.presentAfterAnyDismissal(on: presenter) { presenter.present(question, animated: true) }
            return true
        },
        keepEditing: { [weak self] in self?.restoreEditStartSelection() }
    )
    /// The sidebar and list selection when the detail column's editor began
    /// editing: what Keep Editing puts back, since the click it cancels has
    /// already moved the highlight.
    private var editStartSelection: [RowSelectionSnapshot] = []
    #endif

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        // First scene breadcrumb. `urlContextCount` flags a cold-launch deep
        // link (a handoff wake arrives here, not in `openURLContexts`, when the
        // app wasn't already running), so the wake path is traceable from the
        // scene's very first line.
        Self.lifecycleLog.notice("scene willConnect", [
            "scene": Self.sceneTag(scene),
            "role": scene.session.role.rawValue,
            "activationState": Self.activationStateName(scene.activationState),
            "urlContextCount": connectionOptions.urlContexts.count
        ])
        StartupMilestone.record("scene_will_connect")

        guard let windowScene = scene as? UIWindowScene else { return }
        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else {
            fatalError("GuessWhoAppDelegate missing during scene connection")
        }

        // Decode any saved section + record for this scene. On Catalyst a ⌘Q
        // relaunch restores it; on iOS the system restores it after discarding a
        // backgrounded scene. Absent/corrupt → nil → the shell comes up on its
        // default section. Built BEFORE the shell so the section is selected up
        // front (no default → restored flash).
        let restored = RestorationState(userActivity: session.stateRestorationActivity)
        if let restored {
            Self.lifecycleLog.notice("scene restoring", [
                "scene": Self.sceneTag(scene),
                "section": restored.section.rawValue,
                "hasSelection": "\(restored.selection != nil)"
            ])
        }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = makeRootViewController(appDelegate: appDelegate, restoring: restored)
        self.window = window
        window.makeKeyAndVisible()

        // Reopen the saved detail now that the shell exists and its section is
        // selected. Catalyst restores here (the split is the root and ready);
        // the iPhone shell restores inside `makeIPhoneTabs`, pushing onto the
        // target tab's nav BEFORE the permission gate swaps the tabs on screen
        // (the tab bar controller isn't reachable from the root at this point).
        // Section-only restores need nothing more.
        #if targetEnvironment(macCatalyst)
        if let restored, let selection = restored.selection {
            restoreSelection(selection, on: nil, appDelegate: appDelegate)
        }
        #endif

        // Cold-launch path: a wake URL (`guesswho-linkedin[-debug]://…`) that
        // woke the app arrives here, not in `scene(_:openURLContexts:)`.
        // Drain it once the window exists so there's something to present on.
        if !connectionOptions.urlContexts.isEmpty {
            handleIncomingURLs(urlContexts: connectionOptions.urlContexts, entry: "cold-launch")
        }

        #if DEBUG && targetEnvironment(macCatalyst)
        // Profiling driver — opt-in via argument or environment, compiled out
        // of Release. See the extension at the bottom of this file.
        startNavBenchmarkIfRequested(appDelegate: appDelegate)
        #endif
    }

    /// Running-app path for app-scheme wakes: UIKit delivers
    /// `guesswho-linkedin[-debug]://…` URLs here when a scene is already
    /// connected. Only app-scheme URLs (`LinkedInHandoffScheme.scheme`) are
    /// handled, not the `guesswho://contact/<uuid>` identity scheme.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        handleIncomingURLs(urlContexts: URLContexts, entry: "warm-open")
    }

    /// Route incoming wake URLs by host: `…://import-guide?url=…` (the share
    /// extension's Apple Maps guide bounce) goes to the guide importer;
    /// `…://open-contact?id=…` (the Mail compose popover's GuessWho button)
    /// opens that contact; `…://new-contact?email=…` (the popover's Add
    /// Contact button) opens a pre-filled new-contact editor; everything else
    /// stays on the LinkedIn handoff path, which owns its own scheme filtering
    /// and logging.
    private func handleIncomingURLs(urlContexts: Set<UIOpenURLContext>, entry: String) {
        let guideContexts = urlContexts.filter { context in
            context.url.scheme == LinkedInHandoffScheme.scheme
                && context.url.host == Self.guideImportHost
        }
        for context in guideContexts {
            handleGuideImportWake(context.url, entry: entry)
        }
        let contactContexts = urlContexts.filter { context in
            context.url.scheme == LinkedInHandoffScheme.scheme
                && context.url.host == MailContactLink.host
        }
        for context in contactContexts {
            handleOpenContactWake(context.url, entry: entry)
        }
        let newContactContexts = urlContexts.filter { context in
            context.url.scheme == LinkedInHandoffScheme.scheme
                && context.url.host == MailNewContactLink.host
        }
        for context in newContactContexts {
            handleNewContactWake(context.url, entry: entry)
        }
        let remaining = urlContexts
            .subtracting(guideContexts)
            .subtracting(contactContexts)
            .subtracting(newContactContexts)
        if !remaining.isEmpty {
            handleLinkedInHandoff(urlContexts: remaining, entry: entry)
        }
    }

    // MARK: - Scene lifecycle breadcrumbs
    //
    // One log line per UIKit transition. Paired with the handoff breadcrumbs
    // this makes the wake path legible: a `guesswho-linkedin[-debug]://` deep link
    // shows `willEnterForeground` → `openURLContexts`/handoff → `didBecomeActive`
    // when already running, or `willConnect (urlContextCount=1)` on a cold
    // launch. A wake that only foregrounds WITHOUT delivering the URL shows the
    // foreground/active transitions with no handoff line — exactly the "app just
    // opened, nothing happened" symptom we're chasing.

    func sceneWillEnterForeground(_ scene: UIScene) {
        Self.lifecycleLog.notice("scene willEnterForeground", ["scene": Self.sceneTag(scene)])
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        Self.lifecycleLog.notice("scene didBecomeActive", ["scene": Self.sceneTag(scene)])
    }

    func sceneWillResignActive(_ scene: UIScene) {
        Self.lifecycleLog.notice("scene willResignActive", ["scene": Self.sceneTag(scene)])
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        Self.lifecycleLog.notice("scene didEnterBackground", ["scene": Self.sceneTag(scene)])
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        Self.lifecycleLog.notice("scene didDisconnect", ["scene": Self.sceneTag(scene)])
        #if DEBUG && targetEnvironment(macCatalyst)
        navBenchmarkTask?.cancel()
        navBenchmarkTask = nil
        #endif
        // Tear down the one-shot restoration reload observer if it never fired
        // (scene discarded before the first contacts reload) so it can't leak per
        // discarded scene in a multi-window session. UIKit guarantees
        // `sceneDidDisconnect` runs before this delegate is released, so this is
        // the complete teardown — no `deinit` fallback needed (and a nonisolated
        // `deinit` can't touch this main-actor-isolated token anyway).
        clearRestorationReloadObserver()
    }

    // MARK: - State restoration

    /// Hand the scene's current section + selected record to the system so it can
    /// be restored on the next launch. On Catalyst a ⌘Q quit + relaunch restores
    /// it; on iPhone/iPad the system restores it when it discards a backgrounded
    /// scene. Returns nil before any section has been shown, in which case the
    /// scene relaunches to its default section.
    func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
        guard let restorationState else { return nil }
        Self.lifecycleLog.notice("scene stateRestorationActivity", [
            "scene": Self.sceneTag(scene),
            "section": restorationState.section.rawValue,
            "hasSelection": "\(restorationState.selection != nil)"
        ])
        return restorationState.makeUserActivity()
    }

    /// Record the section now showing, clearing any selected record (a
    /// section switch lands on the list/placeholder, no detail). Called from
    /// every section-selection entry point on both shells.
    private func noteSectionShown(_ section: SidebarTab) {
        restorationState = RestorationState(section: section, selection: nil)
    }

    /// Record which record is now open in the detail area, keeping the current
    /// section. No-op if no section has been recorded yet (shouldn't happen — a
    /// detail is always reached through a section).
    ///
    /// `stampedOn`, when supplied, is the view controller now showing this
    /// detail. The selection is stamped onto it so that when the user later
    /// navigates AWAY (pops back to a shallower detail or the list root),
    /// `navigationController(_:didShow:)` can recompute the selection from
    /// whatever is on top — keeping "restore what I'm looking at" accurate after
    /// Back, not just after a forward push.
    private func noteSelectionShown(
        _ selection: RestorationState.Selection,
        stampedOn viewController: UIViewController? = nil
    ) {
        viewController?.gwRestorationSelection = selection
        guard var state = restorationState else { return }
        state.selection = selection
        restorationState = state
    }

    /// Done kept the record of a "+" card, which was not restorable until
    /// now: a quit before Done would have reopened a blank record as a
    /// normal card. Stamp the card so a later Back re-syncs to it, and make
    /// it the scene's selection only while it is the card on screen.
    private func noteNewContactKept(_ selection: RestorationState.Selection, on card: UIViewController) {
        card.gwRestorationSelection = selection
        guard card.viewIfLoaded?.window != nil,
              card.navigationController?.topViewController === card else { return }
        noteSelectionShown(selection, stampedOn: card)
    }

    /// Set the current section's selection to whatever detail (if any) the given
    /// top view controller represents. A list root / placeholder carries no
    /// stamped selection, so this CLEARS it — the fix for a detail the user
    /// backed out of being wrongly restored. Keeps the current section.
    private func syncSelectionToTop(_ topViewController: UIViewController?) {
        guard var state = restorationState else { return }
        state.selection = topViewController?.gwRestorationSelection
        restorationState = state
    }

    /// Map an iPhone tab-bar index to its `SidebarTab`. The tab order is built
    /// from `SidebarTab.allCases` (`makeIPhoneTabs`), so the index IS the
    /// `allCases` index. Returns nil for an out-of-range index (defensive).
    /// Not Catalyst-guarded — `makeIPhoneTabs` compiles on Catalyst too.
    static func section(forTabIndex index: Int) -> SidebarTab? {
        let all = SidebarTab.allCases
        guard all.indices.contains(index) else { return nil }
        return all[index]
    }

    private func makeRootViewController(
        appDelegate: GuessWhoAppDelegate,
        restoring: RestorationState?
    ) -> UIViewController {
        #if targetEnvironment(macCatalyst)
        return makeCatalystSplit(appDelegate: appDelegate, restoring: restoring)
        #else
        return makeIPhoneRoot(appDelegate: appDelegate, restoring: restoring)
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Catalyst shell. Sidebar selection drives content/detail column swaps
    /// (e.g. .people → ContactsListViewController + ContactDetailView). Settings
    /// has no sidebar row; Catalyst presents the tabbed Settings sheet with ⌘,.
    /// Picking a tab with no selected detail resets the secondary column to a
    /// "Nothing Selected" placeholder.
    private func makeCatalystSplit(
        appDelegate: GuessWhoAppDelegate,
        restoring: RestorationState?
    ) -> UISplitViewController {
        let split = UISplitViewController(style: .tripleColumn)
        split.preferredDisplayMode = .twoBesideSecondary
        split.preferredSplitBehavior = .tile
        split.primaryBackgroundStyle = .sidebar

        // The sidebar shows each favorited record as an indented child of its
        // section, so it needs the same five dependencies the Favorites list
        // does: the favorites store for the order, the contacts + guides
        // repositories and the service to resolve each favorite into a record,
        // and the photo loader for the people and organizations among them.
        let sidebar = SidebarViewController(
            store: appDelegate.favoritesStore,
            service: appDelegate.service,
            repository: appDelegate.contactsRepository,
            guidesRepository: appDelegate.guidesRepository,
            photoLoader: appDelegate.contactPhotoLoader
        )
        // Wire the selection callback and the restored initial tab BEFORE the
        // view can load: `setViewController(_:for: .primary)` may load the
        // sidebar's view, which runs `selectInitialTab()` synchronously, so both
        // must be in place first or the initial selection is lost / misrouted.
        sidebar.didSelect = { [weak self] selection in
            self?.handleSidebarSelection(selection, appDelegate: appDelegate)
        }
        sidebar.initialTab = restoring?.section

        let sidebarNav = UINavigationController(rootViewController: sidebar)

        self.split = split
        self.sidebar = sidebar

        split.setViewController(sidebarNav, for: .primary)

        // Seed both columns with placeholders. The sidebar's
        // selectInitialTab() immediately invokes didSelect and swaps
        // supplementary to the People list, so these show only if sidebar
        // selection fails.
        let initialContent = PlaceholderViewController(
            title: "Content",
            message: "Pick a section from the sidebar."
        )
        split.setViewController(UINavigationController(rootViewController: initialContent), for: .supplementary)
        installInitialDetailPlaceholder(in: split)

        return split
    }

    private func handleSidebarSelection(_ selection: SidebarSelection, appDelegate: GuessWhoAppDelegate) {
        // Clicking the section already showing keeps the detail column
        // (`showSection`), so only the other rows ask first.
        if case .section(let tab) = selection, tab == mountedSection {
            routeSidebarSelection(selection, appDelegate: appDelegate)
        } else {
            confirmingDiscard { $0.routeSidebarSelection(selection, appDelegate: appDelegate) }
        }
    }

    private func routeSidebarSelection(_ selection: SidebarSelection, appDelegate: GuessWhoAppDelegate) {
        guard let split else { return }
        switch selection {
        case .section(let tab):
            showSection(tab, in: split, appDelegate: appDelegate)
        case .organization(let id, let record):
            showOrganizationChild(id, record: record, in: split, appDelegate: appDelegate)
        case .favorite(let item, let tab):
            showFavoriteChild(item, in: tab, split: split, appDelegate: appDelegate)
        }
    }

    /// An inferred organization row behaves exactly like a favorited
    /// organization row even though it has no `FavoriteListItem` payload: the
    /// organization's related list in the middle pane, its card in the info
    /// pane. `record` is the organization the row shows, which at launch can
    /// come from the launch cache before `contact(id:)` resolves the id; the
    /// card opens from it, as a favorited organization's does.
    private func showOrganizationChild(
        _ id: ContactID,
        record: Contact?,
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        let organization = record ?? appDelegate.contactsRepository.contact(id: id)
        mountRelatedList(.contact(id), contact: organization, section: .organizations, in: split, appDelegate: appDelegate)
    }

    /// Mount a section's list in the supplementary column and reset the detail
    /// column to that section's placeholder — what a click on a sidebar parent
    /// row has always done when it CHANGES section.
    ///
    /// Asking for the section already mounted does NOT re-mount it: it only pops
    /// that column back to the section's root, keeping the list and the detail
    /// column as they are. Every `install…List` builds a brand-new list VC and
    /// resets the detail column, so without this guard re-clicking the current
    /// row would throw away the list's scroll position, its in-flight loads, and
    /// whatever record the user had open in the detail column. That became
    /// reachable by accident: the sidebar's expand/collapse used to be an
    /// outline chevron, which UIKit toggles WITHOUT selecting the row, but it is
    /// now a double click — and each of those clicks selects the row like any
    /// other.
    private func showSection(
        _ tab: SidebarTab,
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard mountedSection != tab else {
            // Already here, so keep the list and the detail column — but still
            // go back to the top of the section, which is what clicking a
            // sidebar row does on this platform (Music, Mail) and what the
            // rebuild used to do for free. Guides and Favorites can push
            // onto this column, so clicking their sidebar row returns to the list.
            supplementaryNavigationController(in: split)?
                .popToRootViewController(animated: true)
            return
        }
        mountedSection = tab

        // A section switch resets the detail column to a placeholder, so restore
        // to this section with no selected record.
        noteSectionShown(tab)

        mountSectionList(tab, in: split, appDelegate: appDelegate)
    }

    private func supplementaryNavigationController(
        in split: UISplitViewController
    ) -> UINavigationController? {
        split.viewController(for: .supplementary) as? UINavigationController
    }

    /// Install `tab`'s list in the supplementary column, unconditionally.
    /// `showSection` is the guarded way in; this is the raw mount, for callers
    /// that have already decided (and already claimed `mountedSection`).
    private func mountSectionList(
        _ tab: SidebarTab,
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        switch tab {
        case .people:
            installPeopleList(in: split, appDelegate: appDelegate)
        case .organizations:
            installOrganizationsList(in: split, appDelegate: appDelegate)
        case .events:
            installEventsList(in: split, appDelegate: appDelegate)
        case .guides:
            installGuidesList(in: split, appDelegate: appDelegate)
        case .places:
            installPlacesList(in: split, appDelegate: appDelegate)
        case .favorites:
            installFavoritesList(in: split, appDelegate: appDelegate)
        case .groups:
            installGroupsList(in: split, appDelegate: appDelegate)
        }
    }

    /// A person, organization, or department child opens a related list: the
    /// record at the top of the middle pane with what relates to it below,
    /// and its page in the info pane (`mountRelatedList`).
    ///
    /// Every other child does exactly what clicking that same record's row in
    /// its section list does — no more, no less: the FULL section list lands
    /// in the supplementary column with the record's row selected and
    /// scrolled into view, and the record's detail replaces the secondary
    /// column. A group child shows its members in the secondary column, just
    /// like a group row. That equivalence is also why state restoration needs
    /// no new case: this ends in the same (section, record) state as a click
    /// through the list. A related list restores the same way: to its
    /// section's list, with the record open.
    ///
    /// A child whose record hasn't resolved yet (it renders "Unavailable") has
    /// no row to select, so it stops after mounting the section — the user still
    /// lands where the row said they would.
    private func showFavoriteChild(
        _ item: FavoriteListItem,
        in tab: SidebarTab,
        split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        // This mounts `tab`'s list too, so record it — otherwise a later click
        // on that same sidebar row would see a stale value, decide it was
        // already showing, and do nothing.
        mountedSection = tab
        noteSectionShown(tab)

        switch tab {
        case .people:
            guard let contact = item.contact else {
                installPeopleList(in: split, appDelegate: appDelegate)
                return
            }
            mountRelatedList(.contact(contact.contactID), contact: contact, section: tab, in: split, appDelegate: appDelegate)

        case .organizations:
            if let department = item.department {
                let ref = DepartmentReference(
                    organizationID: department.organization.contactID,
                    department: department.department
                )
                mountRelatedList(.department(ref), contact: nil, section: tab, in: split, appDelegate: appDelegate)
                return
            }
            guard let contact = item.contact else {
                installOrganizationsList(in: split, appDelegate: appDelegate)
                return
            }
            mountRelatedList(.contact(contact.contactID), contact: contact, section: tab, in: split, appDelegate: appDelegate)

        case .events:
            let list = installEventsList(in: split, appDelegate: appDelegate)
            guard let event = item.event else { return }
            list.select(eventID: event.id)
            showEventDetail(
                eventUUID: event.id.uuidString,
                eventKitID: event.eventKitID,
                appDelegate: appDelegate
            )

        case .groups:
            let list = installGroupsList(in: split, appDelegate: appDelegate)
            guard let group = item.group else { return }
            list.select(groupLocalID: group.localID)
            showGroupMembers(scope: .group(group), appDelegate: appDelegate)

        case .guides:
            // A guide row pushes its places and leaves the detail column on its
            // placeholder, because that is what a guide row already does.
            let (list, nav) = installGuidesList(in: split, appDelegate: appDelegate)
            guard let guide = item.guide else { return }
            list.select(guideID: guide.id)
            pushGuidePlaces(guide: guide, on: nav, appDelegate: appDelegate) { [weak self] place in
                self?.confirmingDiscard { $0.showPlaceDetail(place: place, appDelegate: appDelegate) }
            }

        case .places:
            let list = installPlacesList(in: split, appDelegate: appDelegate)
            guard let place = item.place else { return }
            list.select(placeID: place.id)
            showPlaceDetail(place: place, appDelegate: appDelegate)

        case .favorites:
            // Nothing is ever favorited "into" the Favorites section, so it
            // never gets children. Defensive: land on the section list.
            // `mountSectionList` rather than `showSection`: we already claimed
            // `tab` above, and `showSection` would see its own guard satisfied
            // and mount nothing at all.
            mountSectionList(tab, in: split, appDelegate: appDelegate)
        }
    }

    // MARK: - Catalyst section installers
    //
    // Each mounts one section's list in the supplementary column and resets the
    // secondary column to that section's placeholder. They return the list (and,
    // where a row drills in, its nav) so a favorite child can select the row it
    // came from — the section switch and the child click share one code path.

    @discardableResult
    private func installPeopleList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) -> ContactsListViewController {
        let list = ContactsListViewController(
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectContact = { [weak self] contact in
            self?.selectContact(contact, appDelegate: appDelegate)
        }
        list.didSelectContacts = { [weak self] contacts in
            self?.confirmingDiscard { $0.showContactDetailStack(contacts: contacts, appDelegate: appDelegate) }
        }
        list.didRequestAddContact = { [weak self] in
            self?.confirmingDiscard { $0.addContact(seed: Contact(), appDelegate: appDelegate) }
        }
        list.didDeleteContact = { [weak self] id in
            self?.retireDetail(ifShowing: id, tab: .people, appDelegate: appDelegate)
        }
        let nav = UINavigationController(rootViewController: list)
        split.setViewController(nav, for: .supplementary)
        installDetailPlaceholder(in: split, for: .people)
        return list
    }

    @discardableResult
    private func installOrganizationsList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) -> OrganizationsListViewController {
        let list = OrganizationsListViewController(
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectContact = { [weak self] contact in
            self?.selectContact(contact, appDelegate: appDelegate)
        }
        list.didSelectContacts = { [weak self] contacts in
            self?.confirmingDiscard { $0.showContactDetailStack(contacts: contacts, appDelegate: appDelegate) }
        }
        list.didSelectPhantomOrganization = { [weak self] phantom in
            self?.confirmingDiscard { $0.showPhantomOrganizationDetail(phantom: phantom, appDelegate: appDelegate) }
        }
        list.didRequestAddOrganization = { [weak self] in
            self?.confirmingDiscard {
                $0.addContact(seed: Contact(contactType: .organization), appDelegate: appDelegate)
            }
        }
        list.didDeleteContact = { [weak self] id in
            self?.retireDetail(ifShowing: id, tab: .organizations, appDelegate: appDelegate)
        }
        split.setViewController(UINavigationController(rootViewController: list), for: .supplementary)
        installDetailPlaceholder(in: split, for: .organizations)
        return list
    }

    @discardableResult
    private func installEventsList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) -> EventsListViewController {
        let list = EventsListViewController(
            repository: appDelegate.eventsRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectEvent = { [weak self] event in
            self?.confirmingDiscard {
                $0.showEventDetail(eventUUID: event.id.uuidString, eventKitID: event.eventKitID, appDelegate: appDelegate)
            }
        }
        split.setViewController(UINavigationController(rootViewController: list), for: .supplementary)
        installDetailPlaceholder(in: split, for: .events)
        return list
    }

    @discardableResult
    private func installGuidesList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) -> (GuidesListViewController, UINavigationController) {
        let list = GuidesListViewController(
            repository: appDelegate.guidesRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        // Selecting a guide PUSHES its places list onto the supplementary
        // column's nav (back-button returns to the guides list); selecting a
        // place then REPLACES the secondary/detail column — the same
        // drill-in shape as Groups → members → contact detail.
        let nav = UINavigationController(rootViewController: list)
        list.didSelectGuide = { [weak self, weak nav] guide in
            self?.pushGuidePlaces(guide: guide, on: nav, appDelegate: appDelegate) { [weak self] place in
                self?.confirmingDiscard { $0.showPlaceDetail(place: place, appDelegate: appDelegate) }
            }
        }
        split.setViewController(nav, for: .supplementary)
        installDetailPlaceholder(in: split, for: .guides)
        return (list, nav)
    }

    @discardableResult
    private func installPlacesList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) -> PlacesListViewController {
        let list = PlacesListViewController(
            repository: appDelegate.guidesRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        // A top-level list, so selecting a place REPLACES the secondary
        // column with its detail — the People/Events pattern, not the
        // Guides tab's drill-in push.
        list.didSelectPlace = { [weak self] place in
            self?.confirmingDiscard { $0.showPlaceDetail(place: place, appDelegate: appDelegate) }
        }
        split.setViewController(UINavigationController(rootViewController: list), for: .supplementary)
        installDetailPlaceholder(in: split, for: .places)
        return list
    }

    private func installFavoritesList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        let list = FavoritesListViewController(
            store: appDelegate.favoritesStore,
            service: appDelegate.service,
            repository: appDelegate.contactsRepository,
            guidesRepository: appDelegate.guidesRepository,
            photoLoader: appDelegate.contactPhotoLoader
        )
        // Guides and departments drill into this supplementary column;
        // groups show their members in the secondary column.
        let nav = UINavigationController(rootViewController: list)
        list.didSelectContact = { [weak self] contact in
            self?.selectContact(contact, appDelegate: appDelegate)
        }
        list.didSelectEvent = { [weak self] event in
            self?.confirmingDiscard {
                $0.showEventDetail(eventUUID: event.id.uuidString, eventKitID: event.eventKitID, appDelegate: appDelegate)
            }
        }
        list.didSelectGroup = { [weak self] group in
            self?.confirmingDiscard { $0.showGroupMembers(scope: .group(group), appDelegate: appDelegate) }
        }
        // A guide drills in exactly as it does from the Guides section: its
        // places list pushes onto this supplementary column, and picking a
        // place there REPLACES the secondary column.
        list.didSelectGuide = { [weak self, weak nav] guide in
            self?.pushGuidePlaces(guide: guide, on: nav, appDelegate: appDelegate) { [weak self] place in
                self?.confirmingDiscard { $0.showPlaceDetail(place: place, appDelegate: appDelegate) }
            }
        }
        // A place is a top-level record like a person or an event, so it
        // REPLACES the secondary column — what the Places section already does.
        list.didSelectPlace = { [weak self] place in
            self?.confirmingDiscard { $0.showPlaceDetail(place: place, appDelegate: appDelegate) }
        }
        // A department drills into its members list on this supplementary
        // column: member selection then
        // REPLACES the secondary/detail column (via `showContactDetail`).
        list.didSelectDepartment = { [weak self, weak nav] department in
            self?.showDepartmentMembers(
                ref: DepartmentReference(
                    organizationID: department.organization.contactID,
                    department: department.department),
                on: nav, appDelegate: appDelegate)
        }
        split.setViewController(nav, for: .supplementary)
        installDetailPlaceholder(in: split, for: .favorites)
    }

    @discardableResult
    private func installGroupsList(
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) -> GroupsListViewController {
        let list = GroupsListViewController(
            repository: appDelegate.contactsRepository,
            favoritesStore: appDelegate.favoritesStore
        )
        // Keep the tree visible while a group or folder's members replace the
        // secondary column. Contacts drill into that same secondary nav stack.
        let nav = UINavigationController(rootViewController: list)
        list.didSelectGroup = { [weak self] group in
            self?.confirmingDiscard { $0.showGroupMembers(scope: .group(group), appDelegate: appDelegate) }
        }
        list.didSelectFolder = { [weak self] folderID in
            self?.confirmingDiscard { $0.showGroupMembers(scope: .folder(id: folderID), appDelegate: appDelegate) }
        }
        split.setViewController(nav, for: .supplementary)
        installDetailPlaceholder(in: split, for: .groups)
        return list
    }

    // MARK: - Related list (middle pane)
    //
    // A sidebar favorite person, organization, or department puts a related
    // list in the middle pane instead of its section's full list: the record
    // at the top, then what relates to it (plans/related-list-pane.md). A
    // row's click pushes that row's related list and shows its page in the
    // info pane; Back returns to the previous focus and shows it again.

    /// Mount a related list for `focus` as the middle pane's root and show
    /// the focus's page in the info pane. `contact` is the focus's record
    /// when the caller has it, which may come from the launch cache.
    ///
    /// The middle pane no longer holds `section`'s list, so `mountedSection`
    /// clears: a click on that section's sidebar row then mounts the full
    /// list rather than keeping this one. Restoration still records
    /// `section`, and the card's own record once it shows.
    private func mountRelatedList(
        _ focus: RelatedFocus,
        contact: Contact?,
        section: SidebarTab,
        in split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        mountedSection = nil
        noteSectionShown(section)
        let list = makeRelatedList(focus, contact: contact, appDelegate: appDelegate)
        let nav = UINavigationController(rootViewController: list)
        // Every pop goes through the Back button's gated action
        // (`makeRelatedList`); a gesture would pop before asking. Both the
        // edge pan and the content pan (Mac Catalyst 26) can pop.
        nav.interactivePopGestureRecognizer?.isEnabled = false
        nav.interactiveContentPopGestureRecognizer?.isEnabled = false
        split.setViewController(nav, for: .supplementary)
        showRelatedFocus(focus, contact: contact, appDelegate: appDelegate)
    }

    private func makeRelatedList(
        _ focus: RelatedFocus,
        contact: Contact?,
        appDelegate: GuessWhoAppDelegate
    ) -> RelatedListViewController {
        let list = RelatedListViewController(
            focus: focus,
            focusContact: contact,
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        // Ask about unsaved edits before the push, so Keep Editing leaves the
        // middle pane as it was.
        list.didSelectTarget = { [weak self, weak list] target, contact in
            self?.confirmingDiscard { scene in
                guard let nav = list?.navigationController else { return }
                let next = scene.makeRelatedList(target, contact: contact, appDelegate: appDelegate)
                next.navigationItem.backAction = scene.relatedListBackAction(for: next)
                nav.pushViewController(next, animated: true)
                scene.showRelatedFocus(target, contact: contact, appDelegate: appDelegate)
            }
        }
        list.didSelectFocus = { [weak self] focus, contact in
            self?.confirmingDiscard { $0.showRelatedFocus(focus, contact: contact, appDelegate: appDelegate) }
        }
        // Back has already asked (`relatedListBackAction`); after Discard
        // nothing is unsaved, so this shows the focus without asking again.
        list.didReturnToFocus = { [weak self] focus, contact in
            self?.confirmingDiscard { $0.showRelatedFocus(focus, contact: contact, appDelegate: appDelegate) }
        }
        return list
    }

    /// The Back button of a pushed related list: ask about unsaved edits in
    /// the info pane BEFORE popping, so Keep Editing leaves both panes as
    /// they were. Only pushed lists get it; on the root it would add a Back
    /// button. The list below then shows its focus in the info pane when it
    /// is on top again (`didReturnToFocus`).
    private func relatedListBackAction(for list: RelatedListViewController) -> UIAction {
        UIAction { [weak self, weak list] _ in
            self?.confirmingDiscard { _ in
                guard let list, let nav = list.navigationController, nav.topViewController === list else { return }
                nav.popViewController(animated: true)
            }
        }
    }

    /// The info pane for a related list's focus: a person's or
    /// organization's card, a department's members, or a group's members.
    /// Callers ask about unsaved edits first.
    private func showRelatedFocus(_ focus: RelatedFocus, contact: Contact?, appDelegate: GuessWhoAppDelegate) {
        guard let split else { return }
        switch focus {
        case .contact(let id):
            guard let contact = contact ?? appDelegate.contactsRepository.contact(id: id) else {
                installDetailPlaceholder(in: split, for: restorationState?.section ?? .people)
                syncSelectionToTop(nil)
                return
            }
            showContactDetail(contact: contact, appDelegate: appDelegate)

        case .department(let ref):
            let repository = appDelegate.contactsRepository
            guard repository.isShowingProvisionalContacts else {
                showDepartmentMembersDetail(ref: ref, appDelegate: appDelegate)
                return
            }
            // The members page reads the full contacts cache, so show it once
            // the fetch lands, unless the info pane has moved on by then.
            installDetailPlaceholder(in: split, for: .organizations)
            syncSelectionToTop(nil)
            let pending = split.viewController(for: .secondary)
            Task { @MainActor [weak self, weak pending] in
                await repository.waitUntilInitialLoadCompletes()
                guard let self, let split = self.split, let pending,
                      split.viewController(for: .secondary) === pending else { return }
                self.showDepartmentMembersDetail(ref: ref, appDelegate: appDelegate)
            }

        case .group(let group):
            showGroupMembers(scope: .group(group), appDelegate: appDelegate)
        }
    }

    /// Replace the secondary column with a department's members, the page a
    /// department row on an organization's card pushes. A member's click
    /// pushes their card onto the same column, so Back returns to the list.
    private func showDepartmentMembersDetail(ref: DepartmentReference, appDelegate: GuessWhoAppDelegate) {
        guard let split else { return }
        let nav = UINavigationController()
        guard let members = makeCatalystDepartmentMembers(ref: ref, on: nav, appDelegate: appDelegate) else {
            installDetailPlaceholder(in: split, for: .organizations)
            syncSelectionToTop(nil)
            return
        }
        nav.viewControllers = [members]
        nav.delegate = self
        split.setViewController(nav, for: .secondary)
        syncSelectionToTop(members)
    }

    /// Replace the secondary column with a group or folder's members. Reuse
    /// the profile-link drill-down so Back from a contact returns to this list.
    private func showGroupMembers(
        scope: GroupMemberScope,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let split else { return }
        let nav = UINavigationController()
        let members = makeCatalystGroupMembers(
            scope: scope, on: nav, appDelegate: appDelegate
        )
        members.scopeDidDisappear = { [weak self, weak nav] in
            // A contact opened from this list can be on the column, editing.
            self?.confirmingDiscard { scene in
                guard let nav, let split = scene.split,
                      split.viewController(for: .secondary) === nav else { return }
                scene.installDetailPlaceholder(in: split, for: scene.mountedSection ?? .groups)
                scene.syncSelectionToTop(nil)
            }
        }
        nav.viewControllers = [members]
        nav.delegate = self
        split.setViewController(nav, for: .secondary)
        syncSelectionToTop(members)
    }

    /// Push a `DepartmentMembersListViewController` for `ref` onto the
    /// SUPPLEMENTARY column's `nav`: member
    /// selection REPLACES the secondary/detail column via `showContactDetail`
    /// (and `showContactDetailStack` for a multi-select). This is the Favorites
    /// section's department drill-in — distinct from `pushCatalystDepartmentMembers`,
    /// which pushes onto the SECONDARY nav for an in-detail drill-down.
    private func showDepartmentMembers(
        ref: DepartmentReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav,
              let organization = appDelegate.contactsRepository.contact(id: ref.organizationID)
        else { return }
        let members = DepartmentMembersListViewController(
            organizationID: ref.organizationID,
            organization: organization,
            department: ref.department,
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        members.didSelectContact = { [weak self] contact in
            self?.selectContact(contact, appDelegate: appDelegate)
        }
        members.didSelectContacts = { [weak self] contacts in
            self?.confirmingDiscard { $0.showContactDetailStack(contacts: contacts, appDelegate: appDelegate) }
        }
        nav.pushViewController(members, animated: true)
    }

    /// A list click on `contact`: show its card in the detail column, asking
    /// first about unsaved edits there. A click on the record the column's
    /// "+" card is adding (its row is in the list as soon as it exists)
    /// keeps that card, edits and all: it already shows the record. The
    /// click's highlight then matches the card, so it becomes the selection
    /// a later Keep Editing puts back.
    private func selectContact(_ contact: Contact, appDelegate: GuessWhoAppDelegate) {
        if columnIsAddingContact(contact.contactID, repository: appDelegate.contactsRepository) {
            Self.contactsLog.notice("add-contact: row of the record being added clicked — keeping its card")
            recordEditStartSelection()
            return
        }
        confirmingDiscard { $0.showContactDetail(contact: contact, appDelegate: appDelegate) }
    }

    /// Whether the detail column holds just a "+" card, and it shows `id`.
    private func columnIsAddingContact(_ id: ContactID, repository: ContactsRepository) -> Bool {
        guard let split,
              let nav = split.viewController(for: .secondary) as? UINavigationController,
              nav.viewControllers.count == 1,
              let card = nav.viewControllers.first,
              NewContactCleanup.watching(card) != nil else { return false }
        return Self.shows(card, id, repository: repository)
    }

    /// The "+" of the People and Organizations lists: create a blank record
    /// (`createNewContact`), then open it in the detail column already
    /// editing. Callers ask first (`confirmingDiscard`), before the record
    /// exists, so Keep Editing creates nothing.
    ///
    /// When that question discarded a "+" card, the card would stay on the
    /// column, read-only, for a record that goes once the card does — until
    /// the new card replaces it, or for good if the create fails. So the
    /// column returns to the section placeholder first, and the old record
    /// goes with its card.
    private func addContact(seed: Contact, appDelegate: GuessWhoAppDelegate) {
        if let split,
           let root = (split.viewController(for: .secondary) as? UINavigationController)?.viewControllers.first,
           NewContactCleanup.watching(root)?.isDiscarded == true {
            installDetailPlaceholder(in: split, for: mountedSection ?? .people)
            syncSelectionToTop(nil)
        }
        createNewContact(appDelegate: appDelegate, seed: seed) { [weak self] created, cleanup in
            self?.showContactDetail(
                contact: created, appDelegate: appDelegate, startsInEditMode: true, newContactCleanup: cleanup
            )
        }
    }

    /// `newContactCleanup` is the "+" flow's (`createNewContact`): the card
    /// gets it, it watches the card's hosting controller, and its Cancel
    /// closes the card back to the section placeholder. The card is not a
    /// restorable selection until Done keeps its record.
    @discardableResult
    private func showContactDetail(
        contact: Contact,
        appDelegate: GuessWhoAppDelegate,
        startsInEditMode: Bool = false,
        newContactCleanup: NewContactCleanup? = nil
    ) -> UINavigationController? {
        guard let split else { return nil }
        // No `.id(...)` needed: `setViewController(_:for: .secondary)` replaces
        // the whole hosting controller per selection, so a fresh
        // ContactDetailView + @State tree is built automatically.
        let nav = UINavigationController()
        // List VCs vend a `Contact`; re-key it to the opaque `ContactID` the
        // detail roots on — the app never threads a raw `localID` through
        // navigation.
        let editor = makeContactEditorHandle()
        let detail = ContactDetailView(
            id: contact.contactID, startsInEditMode: startsInEditMode, newContactCleanup: newContactCleanup
        )
        .environment(appDelegate.service)
        .environment(appDelegate.contactsRepository)
        .environment(appDelegate.contactPhotoLoader)
        .environment(appDelegate.favoritesStore)
        .environment(\.contactEditorHandle, editor)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        hosting.gwContactEditor = editor
        if let newContactCleanup {
            let repository = appDelegate.contactsRepository
            newContactCleanup.watch(hosting)
            newContactCleanup.close = { [weak self, weak hosting] in self?.closeNewContactCard(hosting) }
            newContactCleanup.isShownElsewhere = { [id = contact.contactID] in
                Self.anyWindowShows(id, repository: repository)
            }
            newContactCleanup.didKeep = { [weak self, weak hosting, id = contact.contactID] in
                guard let self, let hosting else { return }
                self.noteNewContactKept(.contact(id.restorationToken), on: hosting)
            }
        }
        nav.viewControllers = [hosting]
        // Observe pops so backing out of an in-detail drill-down re-syncs the
        // restore selection to whatever detail is left on top.
        nav.delegate = self
        // setViewController REPLACES the secondary column wholesale on every
        // sidebar/list selection — a fresh nav stack at the entry point.
        // Drill-down from inside the hosted detail (matched attendees, linked
        // contacts, etc.) pushes onto this same `nav` via the injected env
        // closures.
        split.setViewController(nav, for: .secondary)
        if newContactCleanup == nil {
            noteSelectionShown(.contact(contact.contactID.restorationToken), stampedOn: hosting)
        } else {
            // Not restorable until Done keeps the record (`didKeep`).
            syncSelectionToTop(hosting)
        }
        hosting.gwShownContactIDs = [contact.contactID]
        return nav
    }

    private func showContactDetailStack(
        contacts: [Contact],
        appDelegate: GuessWhoAppDelegate
    ) {
        guard contacts.count > 1, let split else {
            if let contact = contacts.first {
                showContactDetail(contact: contact, appDelegate: appDelegate)
            }
            return
        }
        let nav = UINavigationController()
        let stack = ContactDetailStackView(ids: contacts.map(\.contactID))
            .environment(appDelegate.service)
            .environment(appDelegate.contactsRepository)
            .environment(appDelegate.contactPhotoLoader)
            .environment(appDelegate.favoritesStore)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(stack, on: nav, appDelegate: appDelegate)
        )
        nav.viewControllers = [hosting]
        nav.delegate = self
        split.setViewController(nav, for: .secondary)
        // Multi-selection is intentionally not persisted as one arbitrary
        // contact. Reopening the scene returns to the current list section.
        syncSelectionToTop(hosting)
        hosting.gwShownContactIDs = contacts.map(\.contactID)
    }

    private func showEventDetail(eventUUID: String, eventKitID: String?, appDelegate: GuessWhoAppDelegate) {
        guard let split else { return }
        // `eventKitID` lets EventDetailView adopt ephemeral EventKit rows whose
        // `eventUUID` is the synthetic `Event.stableID(forEventKitID:)` and have
        // no sidecar yet — otherwise the detail shows "(Unknown event)".
        let nav = UINavigationController()
        let detail = EventDetailView(eventUUID: eventUUID, eventKitID: eventKitID)
            .environment(appDelegate.service)
            .environment(appDelegate.contactsRepository)
            .environment(appDelegate.contactPhotoLoader)
            .environment(appDelegate.favoritesStore)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        nav.viewControllers = [hosting]
        nav.delegate = self
        split.setViewController(nav, for: .secondary)
        noteSelectionShown(.event(eventUUID: eventUUID, eventKitID: eventKitID), stampedOn: hosting)
    }

    /// Catalyst: REPLACE the secondary column with a phantom-organization page,
    /// entered by selecting a phantom row in the Organizations list — the same
    /// fresh-nav-at-entry-point contract as `showContactDetail`. Its own state is
    /// not restored (a phantom has no durable token), so reopening the scene
    /// returns to the list; drill-downs (associated people, the created card)
    /// push onto this same nav via the injected env closures.
    private func showPhantomOrganizationDetail(phantom: PhantomOrganization, appDelegate: GuessWhoAppDelegate) {
        guard let split else { return }
        let nav = UINavigationController()
        let hosting = makeCatalystPhantomOrganizationHosting(
            key: phantom.key, displayName: phantom.displayName, on: nav, appDelegate: appDelegate
        )
        nav.viewControllers = [hosting]
        nav.delegate = self
        split.setViewController(nav, for: .secondary)
    }

    /// Catalyst: PUSH a phantom-organization page onto the secondary-column
    /// `nav` — the in-detail drill-down from a person's "Associated Organization"
    /// row, mirroring `pushCatalystDepartmentMembers`. Back-swipe returns to the
    /// person.
    private func pushCatalystPhantomOrganization(
        ref: PhantomOrganizationReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let hosting = makeCatalystPhantomOrganizationHosting(
            key: ref.key, displayName: ref.displayName, on: nav, appDelegate: appDelegate
        )
        nav.pushViewController(hosting, animated: true)
    }

    private func makeCatalystPhantomOrganizationHosting(
        key: String,
        displayName: String,
        on nav: UINavigationController,
        appDelegate: GuessWhoAppDelegate
    ) -> UIHostingController<some View> {
        // Once an organization record with this name exists, the page shows
        // its real, editable card in place, which reports through this handle.
        let editor = makeContactEditorHandle()
        let detail = PhantomOrganizationDetailView(key: key, displayName: displayName)
            .environment(appDelegate.service)
            .environment(appDelegate.contactsRepository)
            .environment(appDelegate.contactPhotoLoader)
            .environment(appDelegate.favoritesStore)
            .environment(\.contactEditorHandle, editor)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        hosting.gwContactEditor = editor
        // The SwiftUI navigationTitle bridges to the nav item, but set the title
        // explicitly too so the column header is right before the first layout.
        hosting.title = displayName
        return hosting
    }

    /// Replace the secondary column with one place's detail — the Places tab's
    /// selection handler. Same wiring as `showEventDetail`; place selections
    /// are not persisted for restoration (like the Guides tab's place pushes),
    /// so reopening the scene returns to the list.
    private func showPlaceDetail(place: MapsPlace, appDelegate: GuessWhoAppDelegate) {
        guard let split else { return }
        let nav = UINavigationController()
        let detail = GuidePlaceDetailView(
            placeID: place.id,
            repository: appDelegate.guidesRepository
        )
        .environment(appDelegate.service)
        .environment(appDelegate.contactsRepository)
        .environment(appDelegate.favoritesStore)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        nav.viewControllers = [hosting]
        nav.delegate = self
        split.setViewController(nav, for: .secondary)
        syncSelectionToTop(hosting)
    }

    /// Catalyst-side analog of `injectIPhonePushHandlers`. Pushes a fresh hosted
    /// detail onto the SAME secondary-column nav so back-swipe / the nav-bar back
    /// button returns to the originating detail. List/sidebar entry points still
    /// REPLACE the secondary column via `setViewController(_:for: .secondary)` —
    /// only in-detail drill-downs push.
    private func pushCatalystContactDetail(
        ref: ContactReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let editor = makeContactEditorHandle()
        let detail = ContactDetailView(id: ref.id)
            .environment(appDelegate.service)
            .environment(appDelegate.contactsRepository)
            .environment(appDelegate.contactPhotoLoader)
            .environment(appDelegate.favoritesStore)
            .environment(\.contactEditorHandle, editor)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        hosting.gwContactEditor = editor
        nav.pushViewController(hosting, animated: true)
        // Restore-to the DEEPEST detail the user drilled into (B scope: reopen
        // what they were looking at, re-rooted — not the full breadcrumb). Stamp
        // the pushed VC so a later Back re-syncs to the shallower detail.
        noteSelectionShown(.contact(ref.id.restorationToken), stampedOn: hosting)
        hosting.gwShownContactIDs = [ref.id]
    }

    private func pushCatalystEventDetail(
        ref: EventReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let detail = EventDetailView(eventUUID: ref.eventUUID, eventKitID: ref.eventKitID)
            .environment(appDelegate.service)
            .environment(appDelegate.contactsRepository)
            .environment(appDelegate.contactPhotoLoader)
            .environment(appDelegate.favoritesStore)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        nav.pushViewController(hosting, animated: true)
        noteSelectionShown(.event(eventUUID: ref.eventUUID, eventKitID: ref.eventKitID), stampedOn: hosting)
    }

    /// Push a `DepartmentMembersListViewController` for `ref` onto the
    /// secondary-column `nav`. Mirrors `pushCatalystContactDetail`: an in-detail
    /// drill-down PUSHES so back-swipe returns to the organization. Member
    /// selection in turn pushes the person's detail onto the same nav.
    private func pushCatalystDepartmentMembers(
        ref: DepartmentReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav, let members = makeCatalystDepartmentMembers(ref: ref, on: nav, appDelegate: appDelegate) else {
            return
        }
        nav.pushViewController(members, animated: true)
    }

    /// A department's members list for the secondary column's `nav`: a
    /// member's click pushes their card onto `nav`. Nil when the
    /// organization no longer resolves.
    private func makeCatalystDepartmentMembers(
        ref: DepartmentReference,
        on nav: UINavigationController,
        appDelegate: GuessWhoAppDelegate
    ) -> DepartmentMembersListViewController? {
        guard let organization = appDelegate.contactsRepository.contact(id: ref.organizationID) else {
            return nil
        }
        let members = DepartmentMembersListViewController(
            organizationID: ref.organizationID,
            organization: organization,
            department: ref.department,
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        members.didSelectContact = { [weak self, weak nav] contact in
            self?.pushCatalystContactDetail(
                ref: ContactReference(id: contact.contactID), on: nav, appDelegate: appDelegate
            )
        }
        members.didSelectContacts = { [weak self, weak nav] contacts in
            self?.pushCatalystContactDetailStack(contacts: contacts, on: nav, appDelegate: appDelegate)
        }
        members.didRename = { [weak self] old, new in
            self?.relatedListsDidRenameDepartment(in: ref.organizationID, from: old, to: new)
        }
        return members
    }

    /// A department was renamed from its members page in the info pane. The
    /// middle pane's related lists know a department only by its name, so
    /// each one focused on it follows the new name; without this the list
    /// keeps the old name and finds no one in it.
    private func relatedListsDidRenameDepartment(in organizationID: ContactID, from old: String, to new: String) {
        guard let split, let nav = supplementaryNavigationController(in: split) else { return }
        for case let list as RelatedListViewController in nav.viewControllers {
            list.departmentRenamed(in: organizationID, from: old, to: new)
        }
    }

    /// Push a `GroupMembersListViewController` for `ref` onto the secondary-column
    /// `nav`. Mirrors `pushCatalystDepartmentMembers`: an in-detail drill-down
    /// PUSHES so back-swipe returns to the record, and member selection pushes the
    /// person's detail onto the same nav.
    private func pushCatalystGroupMembers(
        ref: GroupReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let members = makeCatalystGroupMembers(
            scope: .group(ref.group), on: nav, appDelegate: appDelegate
        )
        nav.pushViewController(members, animated: true)
    }

    /// Shared member-list wiring for both list selections and profile links.
    private func makeCatalystGroupMembers(
        scope: GroupMemberScope,
        on nav: UINavigationController,
        appDelegate: GuessWhoAppDelegate
    ) -> GroupMembersListViewController {
        let members = GroupMembersListViewController(
            scope: scope,
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        members.didSelectContact = { [weak self, weak nav] contact in
            self?.pushCatalystContactDetail(
                ref: ContactReference(id: contact.contactID), on: nav, appDelegate: appDelegate
            )
        }
        members.didSelectContacts = { [weak self, weak nav] contacts in
            self?.pushCatalystContactDetailStack(contacts: contacts, on: nav, appDelegate: appDelegate)
        }
        // Popping back also removes a card opened from this list, which can
        // be editing.
        members.scopeDidDisappear = { [weak self, weak nav, weak members] in
            self?.confirmingDiscard { _ in Self.popBack(from: members, on: nav) }
        }
        return members
    }

    private func pushCatalystContactDetailStack(
        contacts: [Contact],
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard contacts.count > 1, let nav else { return }
        let stack = ContactDetailStackView(ids: contacts.map(\.contactID))
            .environment(appDelegate.service)
            .environment(appDelegate.contactsRepository)
            .environment(appDelegate.contactPhotoLoader)
            .environment(appDelegate.favoritesStore)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(stack, on: nav, appDelegate: appDelegate)
        )
        nav.pushViewController(hosting, animated: true)
        syncSelectionToTop(hosting)
        hosting.gwShownContactIDs = contacts.map(\.contactID)
    }

    /// Bind the SwiftUI env push closures to the supplied secondary-column nav.
    /// Both closures capture `nav` and `self` weakly so popping the stack or
    /// tearing down the scene doesn't keep this delegate or its column alive.
    private func injectCatalystPushHandlers<V: View>(
        _ view: V,
        on nav: UINavigationController,
        appDelegate: GuessWhoAppDelegate
    ) -> some View {
        view
            .environment(\.pushContactReference) { [weak self, weak nav] ref in
                self?.pushCatalystContactDetail(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushEventReference) { [weak self, weak nav] ref in
                self?.pushCatalystEventDetail(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushDepartmentReference) { [weak self, weak nav] ref in
                self?.pushCatalystDepartmentMembers(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushPhantomOrganizationReference) { [weak self, weak nav] ref in
                self?.pushCatalystPhantomOrganization(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushGroupReference) { [weak self, weak nav] ref in
                self?.pushCatalystGroupMembers(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushGuideReference) { [weak self, weak nav] ref in
                self?.pushGuidePlaces(guide: ref.guide, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushPlaceReference) { [weak self, weak nav] ref in
                self?.pushGuidePlaceDetail(place: ref.place, on: nav, appDelegate: appDelegate)
            }
    }

    private func installDetailPlaceholder(in split: UISplitViewController, for tab: SidebarTab) {
        let detail = PlaceholderViewController(
            title: tab.detailPlaceholderTitle,
            message: tab.detailPlaceholderMessage
        )
        split.setViewController(UINavigationController(rootViewController: detail), for: .secondary)
    }

    /// A list row's swipe just deleted `id` from Contacts. A detail view
    /// re-reads on its own writes, not on a list's, so any card for that
    /// record still in the secondary column is now stale. Walk the column's
    /// nav stack — every contact hosting on it carries `gwShownContactIDs` —
    /// and leave the column alone unless one of them shows `id`: deleting row
    /// B must not disturb the card for A.
    ///
    /// When it does: a lone multi-selection stack re-forms from its surviving
    /// records (the list's remaining selection), which `showContactDetailStack`
    /// collapses to a single card or, with nothing left, declines — and then,
    /// as for a single card or any drill-down whose history includes the
    /// record, the column returns to the section placeholder and the
    /// restorable selection clears. Dropping a drill-down history is
    /// deliberate: popping back through a deleted record would land on a
    /// stale card.
    ///
    /// Unsaved edits to the deleted record itself go without a question:
    /// the user just confirmed the delete, and the edits have no record left
    /// to be saved to. Another record's editor on the column (one opened
    /// from the deleted card) asks first, like any other navigation.
    private func retireDetail(ifShowing id: ContactID, tab: SidebarTab, appDelegate: GuessWhoAppDelegate) {
        guard detailStack(showing: id) != nil else { return }
        if let editing = unsavedContactEditor(), editing.gwShownContactIDs.contains(id) {
            retireShownDetail(ifShowing: id, tab: tab, appDelegate: appDelegate)
        } else {
            confirmingDiscard { $0.retireShownDetail(ifShowing: id, tab: tab, appDelegate: appDelegate) }
        }
    }

    /// The detail column's stack, when a card on it shows `id`.
    private func detailStack(showing id: ContactID) -> UINavigationController? {
        guard let split,
              let nav = split.viewController(for: .secondary) as? UINavigationController,
              nav.viewControllers.contains(where: { $0.gwShownContactIDs.contains(id) }) else { return nil }
        return nav
    }

    /// `retireDetail`'s work, once it may go ahead. Checks the column again:
    /// it may have changed while the user was asked.
    private func retireShownDetail(ifShowing id: ContactID, tab: SidebarTab, appDelegate: GuessWhoAppDelegate) {
        guard let split, let nav = detailStack(showing: id) else { return }
        if nav.viewControllers.count == 1,
           let root = nav.viewControllers.first,
           root.gwShownContactIDs.count > 1 {
            let remaining = root.gwShownContactIDs
                .filter { $0 != id }
                .compactMap { appDelegate.contactsRepository.contact(id: $0) }
            if !remaining.isEmpty {
                showContactDetailStack(contacts: remaining, appDelegate: appDelegate)
                return
            }
        }
        installDetailPlaceholder(in: split, for: tab)
        syncSelectionToTop(nil)
    }

    /// Cancel on a "+" card never saved: its record goes with the card
    /// (`NewContactCleanup.cancel`), so the column returns to the section
    /// placeholder. The list's rows are deselected too: "+" leaves the row
    /// that was open before highlighted, and that row no longer matches the
    /// column. Nothing happens unless `card` is still the column's root, and
    /// nothing asks: its editor has just been cancelled, and the user
    /// cancelled on it, so no other card is above it.
    private func closeNewContactCard(_ card: UIViewController?) {
        guard let split, let card,
              let nav = split.viewController(for: .secondary) as? UINavigationController,
              nav.viewControllers.first === card else { return }
        installDetailPlaceholder(in: split, for: mountedSection ?? .people)
        supplementaryList()?.rowSelectionSnapshot()?.deselectAll()
        syncSelectionToTop(nil)
    }

    /// Neutral placeholder shown only at scene-connection time, before the
    /// sidebar's `selectInitialTab()` invokes `didSelect` and a tab-specific
    /// placeholder takes over.
    private func installInitialDetailPlaceholder(in split: UISplitViewController) {
        let detail = PlaceholderViewController(
            title: "Nothing Selected",
            message: "Pick a section from the sidebar."
        )
        split.setViewController(UINavigationController(rootViewController: detail), for: .secondary)
    }

    // MARK: - Unsaved edits in the detail column

    /// Run `navigation`, which replaces or clears the detail column, unless
    /// the contact editor there has unsaved changes — then only once the user
    /// chooses Discard (`DetailReplacementGate`). `navigation` gets the scene,
    /// so the call sites need no second weak capture.
    private func confirmingDiscard(_ navigation: @escaping (GuessWhoSceneDelegate) -> Void) {
        detailGate.perform { [weak self] in
            guard let self else { return }
            navigation(self)
        }
    }

    /// The card in the detail column whose editor has unsaved changes, if
    /// any. Walks the whole stack: an edited card can sit above others (a
    /// linked contact opened from a card, then edited).
    private func unsavedContactEditor() -> UIViewController? {
        guard let split, let nav = split.viewController(for: .secondary) as? UINavigationController else {
            return nil
        }
        return nav.viewControllers.first { $0.gwContactEditor?.hasUnsavedChanges == true }
    }

    /// A handle for one contact card on the detail column; the card reports
    /// its editor through it (`ContactEditorHandle`).
    private func makeContactEditorHandle() -> ContactEditorHandle {
        ContactEditorHandle { [weak self] in self?.recordEditStartSelection() }
    }

    /// Note the sidebar and list selection as editing begins, for Keep
    /// Editing to put back.
    private func recordEditStartSelection() {
        editStartSelection = [sidebar?.rowSelectionSnapshot(), supplementaryList()?.rowSelectionSnapshot()]
            .compactMap { $0 }
    }

    /// Keep Editing: put back the selection noted when editing began. A list
    /// that came on screen since (a guide's places, a department's members)
    /// had nothing selected then, so its click is undone too.
    private func restoreEditStartSelection() {
        for snapshot in editStartSelection {
            snapshot.restore()
        }
        if let list = supplementaryList(), !editStartSelection.contains(where: { $0.owner === list }) {
            list.rowSelectionSnapshot()?.deselectAll()
        }
    }

    /// The list on top of the supplementary column.
    private func supplementaryList() -> RowSelectionRecording? {
        guard let split else { return nil }
        return supplementaryNavigationController(in: split)?.topViewController as? RowSelectionRecording
    }
    #endif

    // MARK: - Shared guide drill-in (both shells)

    /// Push a `GuidePlacesListViewController` for `guide` onto `nav`. Shared
    /// by both shells: Catalyst pushes onto the supplementary column's nav,
    /// the iPhone tab shell onto the Guides tab's nav stack — the same
    /// drill-in shape as the Favorites department list.
    ///
    /// `onSelectPlace` decides what a place row does. It defaults to PUSHING the
    /// place detail onto the same `nav`, which is right for the iPhone tab stack
    /// and for a Catalyst in-detail drill-down (both already live on the stack
    /// the detail belongs on). The Catalyst sidebar passes a handler that
    /// REPLACES the secondary column instead — a supplementary-column list must
    /// not push its detail into itself.
    private func pushGuidePlaces(
        guide: MapsGuide,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate,
        onSelectPlace: ((MapsPlace) -> Void)? = nil
    ) {
        guard let nav else { return }
        let places = GuidePlacesListViewController(
            guide: guide,
            repository: appDelegate.guidesRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        places.didSelectPlace = onSelectPlace ?? { [weak self, weak nav] place in
            self?.pushGuidePlaceDetail(place: place, on: nav, appDelegate: appDelegate)
        }
        nav.pushViewController(places, animated: true)
    }

    /// Push a `GuidePlaceDetailView` for one place onto `nav`. Shared by both
    /// shells; the SwiftUI detail is given the shell-appropriate
    /// contact/event push handlers so its rows can fan out to those details
    /// on the same nav stack (same wiring as the contact/event detail pushes).
    private func pushGuidePlaceDetail(
        place: MapsPlace,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let detail = GuidePlaceDetailView(
            placeID: place.id,
            repository: appDelegate.guidesRepository
        )
        .environment(appDelegate.service)
        .environment(appDelegate.contactsRepository)
        .environment(appDelegate.favoritesStore)
        #if targetEnvironment(macCatalyst)
        let hosting = UIHostingController(
            rootView: injectCatalystPushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        #else
        let hosting = UIHostingController(
            rootView: injectIPhonePushHandlers(detail, on: nav, appDelegate: appDelegate)
        )
        #endif
        nav.pushViewController(hosting, animated: true)
    }

    // MARK: - Shared add-contact flow (both shells)

    /// The "+" add flow, shared by both shells and by the People and
    /// Organizations lists: create a BLANK record immediately (same
    /// brand-new-record semantics as Contacts.app), then hand it to `show`,
    /// which opens the standard detail view already in edit mode — the
    /// new-record form IS the edit form. `show` runs on the main actor
    /// only after the create succeeded; a failure is logged and shown in an
    /// alert, and opens nothing (the list is still consistent — nothing was
    /// created).
    ///
    /// `seed` defaults to a blank person; the Organizations "+" passes a blank
    /// `.organization` seed so the record lands in the Organizations list.
    ///
    /// `show` also gets the record's `NewContactCleanup`, which deletes it
    /// when the card goes away without Done — after Cancel or Discard, or
    /// with no question while it is still blank — unless a card in any
    /// window still shows it. `show` hands it to the card
    /// (`ContactDetailView.newContactCleanup`), has it watch the card's
    /// hosting controller, and sets how Cancel closes the card.
    ///
    /// Shell-agnostic: the caller's `show` closure decides how to present —
    /// Catalyst's lists REPLACE the secondary column via `showContactDetail`,
    /// the iPhone tab shell PUSHES via `pushContactDetail`. That's why this
    /// lives outside the Catalyst `#if`.
    private func createNewContact(
        appDelegate: GuessWhoAppDelegate,
        seed: Contact = Contact(),
        show: @escaping @MainActor (Contact, NewContactCleanup) -> Void
    ) {
        Task { @MainActor in
            do {
                let repository = appDelegate.contactsRepository
                let created = try await repository.createContact(seed)
                Self.contactsLog.notice("add-contact: created blank record", ["type": seed.contactType.rawValue])
                show(created, NewContactCleanup(id: created.contactID, repository: repository))
            } catch {
                Self.contactsLog.error("add-contact: create failed", error.logContext())
                self.presentAddContactFailureAlert(error: error, isOrganization: seed.contactType == .organization)
            }
        }
    }

    /// Whether a card in any window shows `id`: a view controller stamped
    /// with it in `gwShownContactIDs`, anywhere under the window's root —
    /// every tab's stack, the Mac's detail column, anything presented. What
    /// keeps a "+" record from its delete (`NewContactCleanup`).
    private static func anyWindowShows(_ id: ContactID, repository: ContactsRepository) -> Bool {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.delegate as? GuessWhoSceneDelegate }
            .compactMap { $0.window?.rootViewController }
            .contains { root in viewControllers(under: root).contains { shows($0, id, repository: repository) } }
    }

    /// `root` and every view controller below it: children (each column,
    /// each pushed card), every tab of a tab bar controller, and anything
    /// presented.
    private static func viewControllers(under root: UIViewController) -> [UIViewController] {
        var found: [UIViewController] = []
        var seen: Set<ObjectIdentifier> = []
        var pending = [root]
        while let next = pending.popLast() {
            guard seen.insert(ObjectIdentifier(next)).inserted else { continue }
            found.append(next)
            pending += next.children
            pending += (next as? UITabBarController)?.viewControllers ?? []
            if let presented = next.presentedViewController { pending.append(presented) }
        }
        return found
    }

    /// Whether `card` shows `id`. Compared through the repository, which
    /// follows a record whose identity was minted after a card stamped it.
    private static func shows(_ card: UIViewController, _ id: ContactID, repository: ContactsRepository) -> Bool {
        let target = repository.contact(id: id)?.contactID ?? id
        return card.gwShownContactIDs.contains { (repository.contact(id: $0)?.contactID ?? $0) == target }
    }

    /// User-facing alert for a failed "+" create (People or Organizations).
    /// Plain language only — the developer detail is already in the log;
    /// `saveErrorCategory` owns the message wording, same as the contact
    /// editor's save-failure alert, including its Contacts-settings button when
    /// access was denied.
    @MainActor
    private func presentAddContactFailureAlert(error: Error, isOrganization: Bool) {
        let category = ContactEditModel.saveErrorCategory(error)
        let alert = UIAlertController(
            title: isOrganization ? "Couldn’t Add Organization" : "Couldn’t Add Contact",
            message: category.saveFailureMessage,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        if category == .authorizationDenied {
            alert.addAction(UIAlertAction(title: ContactsSettingsLink.buttonTitle, style: .default) { _ in
                ContactsSettingsLink.open()
            })
        }
        guard let presenter = topmostPresenter() else {
            Self.contactsLog.error("add-contact failed alert: NO presenter available")
            return
        }
        presenter.present(alert, animated: true)
    }

    // MARK: - State restoration: reopen the saved detail

    /// Reopen the record that was showing when the app quit, using each shell's
    /// own detail-presentation path. The section is already selected (built into
    /// the shell), so this only layers the detail on top.
    ///
    /// A contact token resolves through the repository's reconcile-stable path
    /// (`contact(restorationToken:)`); if it can't resolve — the contact was
    /// deleted, or a device-local `localID` moved — we simply leave the section
    /// showing its list, never a wrong contact. Events reopen directly from their
    /// durable `eventUUID` (+ `eventKitID` for pre-adoption EventKit rows).
    ///
    /// `nav` is the target section's navigation controller. On Catalyst it is
    /// unused — the detail REPLACES the secondary column; on iPhone the detail is
    /// PUSHED onto `nav`. The nav may be off-screen (the iPhone permission gate
    /// installs the tab bar later) — a push onto a not-yet-visible nav is valid,
    /// so the detail is already on the stack when the gate swaps the tabs in.
    private func restoreSelection(
        _ selection: RestorationState.Selection,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        switch selection {
        case .contact(let token):
            // The contacts cache may not be loaded yet at cold-launch scene
            // connect (the repository's initial `reload()` runs in a Task kicked
            // off from `didFinishLaunching`). Resolve asynchronously: try now,
            // and if the cache is empty, wait for the first reload before
            // deciding the contact is really gone.
            resolveRestoredContact(token: token, appDelegate: appDelegate) { [weak self, weak nav] contact in
                guard let self, let contact else {
                    Self.lifecycleLog.notice("restore: contact not found — section only")
                    return
                }
                #if targetEnvironment(macCatalyst)
                // This lands late when it waited for the contacts cache. A card
                // the user is editing by then stays: a restore is no reason to
                // ask them about their changes.
                guard self.unsavedContactEditor() == nil else {
                    Self.lifecycleLog.notice("restore: detail column has unsaved edits — left as is")
                    return
                }
                self.showContactDetail(contact: contact, appDelegate: appDelegate)
                #else
                self.pushContactDetail(contact: contact, on: nav, appDelegate: appDelegate)
                #endif
            }

        case .event(let eventUUID, let eventKitID):
            // Events reopen straight from their durable UUID — `EventDetailView`
            // does its own async load, so no cache wait is needed here.
            #if targetEnvironment(macCatalyst)
            showEventDetail(eventUUID: eventUUID, eventKitID: eventKitID, appDelegate: appDelegate)
            #else
            pushEventDetail(eventUUID: eventUUID, eventKitID: eventKitID, on: nav, appDelegate: appDelegate)
            #endif
        }
    }

    /// Resolve a restored contact token to a `Contact`, waiting for the
    /// repository's initial load if the cache is still empty. Calls `completion`
    /// on the main actor with the resolved contact, or nil if it can't be found
    /// even after the first reload (genuinely deleted, or a moved device-local
    /// `localID`).
    ///
    /// A nil from `contact(restorationToken:)` at cold launch is ambiguous —
    /// "cache not loaded yet" vs. "deleted." Waiting for the first CONTACTS
    /// reload disambiguates: after it, nil means gone. If the cache is already
    /// populated (warm scene connect), it resolves synchronously without waiting.
    ///
    /// It waits specifically for a `contactDataChanged: true` post — the actual
    /// `reload()` completing. `.contactsRepositoryDidReload` is ALSO posted with
    /// `contactDataChanged: false` for presentation-only refreshes (a Groups
    /// fetch from the Groups tab's `viewDidLoad`, a sort flip, a photo write); if
    /// one of those won the race we would re-check a still-empty cache and give
    /// up, losing the restore. Filtering to `true` ignores those lighter posts.
    @MainActor
    private func resolveRestoredContact(
        token: ContactRestorationToken,
        appDelegate: GuessWhoAppDelegate,
        completion: @escaping @MainActor (Contact?) -> Void
    ) {
        resolveContactWhenLoaded(appDelegate: appDelegate, completion: completion) { repository in
            repository.contact(restorationToken: token)
        }
    }

    /// The wait-for-first-reload logic behind `resolveRestoredContact`, for any
    /// lookup against the contacts cache (a restoration token, a GuessWho ID
    /// from a wake URL).
    @MainActor
    private func resolveContactWhenLoaded(
        appDelegate: GuessWhoAppDelegate,
        completion: @escaping @MainActor (Contact?) -> Void,
        lookup: @escaping @MainActor (ContactsRepository) -> Contact?
    ) {
        let repository = appDelegate.contactsRepository
        if let contact = lookup(repository) {
            completion(contact)
            return
        }

        // Cache empty so far. Wait for the first post that could actually
        // populate the cache, then resolve once more. The observer token is held
        // on `self` (MainActor-isolated) rather than captured into the @Sendable
        // closure, so nothing non-Sendable crosses an actor boundary. Delivered
        // on `.main`; torn down here and in `sceneDidDisconnect` if it never
        // fires.
        restorationReloadObserver = NotificationCenter.default.addObserver(
            forName: .contactsRepositoryDidReload,
            object: nil,
            queue: .main
        ) { [weak self] note in
            // Skip presentation-only posts (contactDataChanged:false — a Groups
            // fetch from the Groups tab's viewDidLoad, a sort flip, a photo
            // write): those don't populate the contacts cache, so re-resolving
            // against it would still miss and wrongly give up. Any data-changing
            // post (true — the reload() fetch and other record mutations) is a
            // valid moment to retry. A missing key defaults to true (retry).
            let dataChanged = (note.userInfo?[ContactsRepositoryDidReloadKey.contactDataChanged] as? Bool) ?? true
            guard dataChanged else { return }
            MainActor.assumeIsolated {
                self?.clearRestorationReloadObserver()
                completion(lookup(repository))
            }
        }
    }

    /// Remove the one-shot restoration reload observer if it is still registered.
    /// Safe to call when it was never set. Called on first fire and on scene
    /// teardown so a scene discarded before the first reload doesn't leak it.
    @MainActor
    private func clearRestorationReloadObserver() {
        if let observer = restorationReloadObserver {
            NotificationCenter.default.removeObserver(observer)
            restorationReloadObserver = nil
        }
    }

    // MARK: - iPhone / iPad (non-Catalyst) shell

    /// iPhone shell. Same UIKit list VCs the Catalyst sidebar mounts, but the
    /// entry point is a tab bar not a split view, selection PUSHES detail onto
    /// each tab's nav stack instead of REPLACING a secondary column, and there's
    /// no Settings tab (iOS surfaces the Debug toggle via Settings.bundle).
    ///
    /// Wrapped in a `PermissionGateViewController` so the three
    /// Contacts-authorization states (notDetermined / denied / restricted)
    /// surface as `UIContentUnavailableConfiguration`s, swapping to the tabs
    /// only once access flips to `.authorized`.
    ///
    /// iPad regular-width also lands here, not in a Catalyst-shaped split shell.
    private func makeIPhoneRoot(
        appDelegate: GuessWhoAppDelegate,
        restoring: RestorationState?
    ) -> UIViewController {
        let tabs = makeIPhoneTabs(appDelegate: appDelegate, restoring: restoring)
        return PermissionGateViewController(service: appDelegate.service, tabs: tabs)
    }

    private func makeIPhoneTabs(
        appDelegate: GuessWhoAppDelegate,
        restoring: RestorationState?
    ) -> UITabBarController {
        let peopleNav = makeIPhonePeopleTab(appDelegate: appDelegate)
        let orgsNav = makeIPhoneOrganizationsTab(appDelegate: appDelegate)
        let eventsNav = makeIPhoneEventsTab(appDelegate: appDelegate)
        let favoritesNav = makeIPhoneFavoritesTab(appDelegate: appDelegate)
        let guidesNav = makeIPhoneGuidesTab(appDelegate: appDelegate)
        let placesNav = makeIPhonePlacesTab(appDelegate: appDelegate)
        let groupsNav = makeIPhoneGroupsTab(appDelegate: appDelegate)

        let tabs = UITabBarController()
        // Order matches the sidebar's `SidebarTab.allCases`: Favorites first,
        // then People, Organizations, Events, Guides, Places, and Groups last.
        let tabNavs = [favoritesNav, peopleNav, orgsNav, eventsNav, guidesNav, placesNav, groupsNav]
        tabs.viewControllers = tabNavs
        // Observe each tab nav's push/pop so backing out of a detail re-syncs the
        // restore selection to the top VC (`navigationController(_:didShow:)`).
        for nav in tabNavs { nav.delegate = self }
        // Re-tapping the active tab scrolls its list to top (iPhone/iPad
        // tab-shell behavior). Its `UITabBarControllerDelegate` conformance is
        // `#if !targetEnvironment(macCatalyst)` — Catalyst's split-view shell has
        // no tab bar — so this assignment must be guarded the same way.
        #if !targetEnvironment(macCatalyst)
        tabs.delegate = self
        #endif

        // iOS 18 sidebar-adaptable tab bar: a bottom tab bar on iPhone (compact),
        // a leading sidebar on iPad (regular). On iOS 17 the API doesn't exist
        // and the plain bottom tab bar is the right fallback.
        if #available(iOS 18.0, *) {
            tabs.mode = .tabSidebar
        }

        // Select the restored section's tab up front (no default → restored
        // flash). `didSelect` doesn't fire for a programmatic `selectedIndex`, so
        // seed the restore state explicitly below.
        if let section = restoring?.section, let index = SidebarTab.allCases.firstIndex(of: section) {
            tabs.selectedIndex = index
        }
        #if targetEnvironment(simulator)
        // Startup benchmark: open on the list being measured (People unless
        // `--bench-tab` names Favorites or Organizations).
        if StartupBenchmark.isStartupBenchRun,
           let index = SidebarTab.allCases.firstIndex(of: StartupBenchmark.launchTab) {
            tabs.selectedIndex = index
        }
        #endif

        // Seed the restore section from the current tab (`didSelect` only fires
        // on later user taps).
        if let section = Self.section(forTabIndex: tabs.selectedIndex) {
            noteSectionShown(section)
        }

        // Reopen the saved detail by pushing onto the selected tab's nav. The
        // nav exists here even though the permission gate hasn't put the tab bar
        // on screen yet — a push onto an off-screen nav is valid, so the detail
        // is already on the stack when the tabs are installed.
        if let selection = restoring?.selection,
           let selectedNav = tabs.selectedViewController as? UINavigationController {
            restoreSelection(selection, on: selectedNav, appDelegate: appDelegate)
        }

        return tabs
    }

    private func makeIPhonePeopleTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = ContactsListViewController(
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectContact = { [weak self] contact in
            self?.pushContactDetail(contact: contact, on: list.navigationController, appDelegate: appDelegate)
        }
        list.didSelectContacts = { [weak self] contacts in
            self?.pushContactDetailStack(
                contacts: contacts, on: list.navigationController, appDelegate: appDelegate
            )
        }
        list.didRequestAddContact = { [weak self, weak list] in
            self?.createNewContact(appDelegate: appDelegate) { [weak self, weak list] created, cleanup in
                self?.pushContactDetail(
                    id: created.contactID,
                    on: list?.navigationController,
                    appDelegate: appDelegate,
                    startsInEditMode: true,
                    newContactCleanup: cleanup
                )
            }
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.people.title,
            image: UIImage(systemName: SidebarTab.people.systemImage),
            tag: 1
        )
        return nav
    }

    private func makeIPhoneOrganizationsTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = OrganizationsListViewController(
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectContact = { [weak self] contact in
            self?.pushContactDetail(contact: contact, on: list.navigationController, appDelegate: appDelegate)
        }
        list.didSelectContacts = { [weak self] contacts in
            self?.pushContactDetailStack(
                contacts: contacts, on: list.navigationController, appDelegate: appDelegate
            )
        }
        list.didSelectPhantomOrganization = { [weak self, weak list] phantom in
            self?.pushPhantomOrganizationDetail(
                ref: PhantomOrganizationReference(key: phantom.key, displayName: phantom.displayName),
                on: list?.navigationController,
                appDelegate: appDelegate
            )
        }
        list.didRequestAddOrganization = { [weak self, weak list] in
            self?.createNewContact(
                appDelegate: appDelegate,
                seed: Contact(contactType: .organization)
            ) { [weak self, weak list] created, cleanup in
                self?.pushContactDetail(
                    id: created.contactID,
                    on: list?.navigationController,
                    appDelegate: appDelegate,
                    startsInEditMode: true,
                    newContactCleanup: cleanup
                )
            }
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.organizations.title,
            image: UIImage(systemName: SidebarTab.organizations.systemImage),
            tag: 2
        )
        return nav
    }

    private func makeIPhoneEventsTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = EventsListViewController(
            repository: appDelegate.eventsRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectEvent = { [weak self] event in
            self?.pushEventDetail(
                eventUUID: event.id.uuidString,
                eventKitID: event.eventKitID,
                on: list.navigationController,
                appDelegate: appDelegate
            )
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.events.title,
            image: UIImage(systemName: SidebarTab.events.systemImage),
            tag: 3
        )
        return nav
    }

    private func makeIPhoneFavoritesTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = FavoritesListViewController(
            store: appDelegate.favoritesStore,
            service: appDelegate.service,
            repository: appDelegate.contactsRepository,
            guidesRepository: appDelegate.guidesRepository,
            photoLoader: appDelegate.contactPhotoLoader
        )
        list.didSelectContact = { [weak self] contact in
            self?.pushContactDetail(contact: contact, on: list.navigationController, appDelegate: appDelegate)
        }
        list.didSelectEvent = { [weak self] event in
            self?.pushEventDetail(
                eventUUID: event.id.uuidString,
                eventKitID: event.eventKitID,
                on: list.navigationController,
                appDelegate: appDelegate
            )
        }
        list.didSelectGroup = { [weak self] group in
            self?.pushGroupMembers(group: group, on: list.navigationController, appDelegate: appDelegate)
        }
        // Guides and places push onto this tab's own stack, exactly as they do
        // from the Guides and Places tabs.
        list.didSelectGuide = { [weak self] guide in
            self?.pushGuidePlaces(guide: guide, on: list.navigationController, appDelegate: appDelegate)
        }
        list.didSelectPlace = { [weak self] place in
            self?.pushGuidePlaceDetail(
                place: place,
                on: list.navigationController,
                appDelegate: appDelegate
            )
        }
        // A department pushes its members list onto this tab's own stack, like a
        // group, and like the department row on the organization page.
        list.didSelectDepartment = { [weak self] department in
            self?.pushDepartmentMembers(
                ref: DepartmentReference(
                    organizationID: department.organization.contactID,
                    department: department.department),
                on: list.navigationController,
                appDelegate: appDelegate
            )
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.favorites.title,
            image: UIImage(systemName: SidebarTab.favorites.systemImage),
            tag: 0
        )
        return nav
    }

    /// Guides tab. A `GuidesListViewController` in its own nav stack;
    /// selecting a guide PUSHES its places list — the same drill-in flow as
    /// the Groups tab.
    private func makeIPhoneGuidesTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = GuidesListViewController(
            repository: appDelegate.guidesRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectGuide = { [weak self] guide in
            self?.pushGuidePlaces(guide: guide, on: list.navigationController, appDelegate: appDelegate)
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.guides.title,
            image: UIImage(systemName: SidebarTab.guides.systemImage),
            tag: 5
        )
        return nav
    }

    /// Places tab. A `PlacesListViewController` (every place across every
    /// guide) in its own nav stack; selecting a place PUSHES its detail — the
    /// same shape as the Guides tab's place rows, minus the guide drill-in.
    private func makeIPhonePlacesTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = PlacesListViewController(
            repository: appDelegate.guidesRepository,
            service: appDelegate.service,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectPlace = { [weak self] place in
            self?.pushGuidePlaceDetail(
                place: place,
                on: list.navigationController,
                appDelegate: appDelegate
            )
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.places.title,
            image: UIImage(systemName: SidebarTab.places.systemImage),
            tag: 6
        )
        return nav
    }

    /// Groups tab (LAST). A `GroupsListViewController` in its own nav stack;
    /// selecting a group PUSHES a `GroupMembersListViewController`, and selecting
    /// a member PUSHES the contact detail — the same push-to-drill-in flow as the
    /// People tab.
    private func makeIPhoneGroupsTab(appDelegate: GuessWhoAppDelegate) -> UINavigationController {
        let list = GroupsListViewController(
            repository: appDelegate.contactsRepository,
            favoritesStore: appDelegate.favoritesStore
        )
        list.didSelectGroup = { [weak self] group in
            self?.pushGroupMembers(group: group, on: list.navigationController, appDelegate: appDelegate)
        }
        list.didSelectFolder = { [weak self] folderID in
            self?.pushGroupMembers(
                scope: .folder(id: folderID), on: list.navigationController, appDelegate: appDelegate)
        }
        let nav = UINavigationController(rootViewController: list)
        nav.tabBarItem = UITabBarItem(
            title: SidebarTab.groups.title,
            image: UIImage(systemName: SidebarTab.groups.systemImage),
            tag: 4
        )
        return nav
    }

    /// Push a `GroupMembersListViewController` for `group` onto `nav`, wiring
    /// member selection to push the contact detail onto the same stack. Used by
    /// the iPhone Groups tab.
    private func pushGroupMembers(
        group: ContactGroup,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        pushGroupMembers(scope: .group(group), on: nav, appDelegate: appDelegate)
    }

    /// The scope-taking form: a group, or a folder (everyone in every group
    /// beneath it).
    private func pushGroupMembers(
        scope: GroupMemberScope,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let members = GroupMembersListViewController(
            scope: scope,
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        members.didSelectContact = { [weak self, weak nav] contact in
            self?.pushContactDetail(contact: contact, on: nav, appDelegate: appDelegate)
        }
        members.didSelectContacts = { [weak self, weak nav] contacts in
            self?.pushContactDetailStack(contacts: contacts, on: nav, appDelegate: appDelegate)
        }
        members.scopeDidDisappear = { [weak nav, weak members] in
            Self.popBack(from: members, on: nav)
        }
        nav.pushViewController(members, animated: true)
    }

    /// The folder a member list was showing is gone: return to the list it was
    /// opened from. A no-op when the member list is no longer on the stack.
    /// Shared by Catalyst detail drill-downs and the iPhone Groups tab.
    private static func popBack(from members: UIViewController?, on nav: UINavigationController?) {
        guard let nav, let members,
              let index = nav.viewControllers.firstIndex(of: members), index > 0 else { return }
        nav.popToViewController(nav.viewControllers[index - 1], animated: true)
    }

    /// Reference-taking overload used by the in-detail Groups section. Reuses
    /// `pushGroupMembers(group:on:appDelegate:)`, whose member selection already
    /// pushes the contact detail onto the same nav stack.
    private func pushGroupMembers(
        ref: GroupReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        pushGroupMembers(group: ref.group, on: nav, appDelegate: appDelegate)
    }

    /// Push a fresh `UIHostingController<ContactDetailView>` onto the owning
    /// tab's nav stack. Mirrors `showContactDetail` on Catalyst but PUSHES
    /// (back-swipe pops) instead of REPLACING the secondary column. The
    /// @Environment values (`SyncService`, `ContactsRepository`,
    /// `ContactPhotoLoader`, `FavoritesListStore`) must be injected on the
    /// rootView because the hosted view has no SwiftUI parent.
    ///
    /// Also injects the `pushContactReference` / `pushEventReference` env
    /// closures so SwiftUI rows inside the pushed detail (linked events on a
    /// contact, attendees on an event, etc.) can fan out onto the same UIKit nav
    /// stack. Without them the `NavigationLink(value:)` callsites silently no-op
    /// on iPhone.
    private func pushContactDetail(
        contact: Contact,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        // List selection vends a `Contact`; re-key it to its opaque `ContactID`
        // so the pushed detail roots on stable GuessWho identity, not localID.
        pushContactDetail(id: contact.contactID, on: nav, appDelegate: appDelegate)
    }

    private func pushContactDetail(
        ref: ContactReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        pushContactDetail(id: ref.id, on: nav, appDelegate: appDelegate)
    }

    /// `newContactCleanup` is the "+" flow's (`createNewContact`): the card
    /// gets it, it watches the pushed hosting controller, and its Cancel pops
    /// the card. The card is not a restorable selection until Done keeps its
    /// record.
    private func pushContactDetail(
        id: ContactID,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate,
        startsInEditMode: Bool = false,
        newContactCleanup: NewContactCleanup? = nil
    ) {
        guard let nav else { return }
        let detail = injectIPhonePushHandlers(
            ContactDetailView(id: id, startsInEditMode: startsInEditMode, newContactCleanup: newContactCleanup)
                .environment(appDelegate.service)
                .environment(appDelegate.contactsRepository)
                .environment(appDelegate.contactPhotoLoader)
                .environment(appDelegate.favoritesStore),
            on: nav,
            appDelegate: appDelegate
        )
        let hosting = UIHostingController(rootView: detail)
        // So a "+" record that this card shows, in this window or another,
        // is not deleted under it (`NewContactCleanup.isShownElsewhere`).
        hosting.gwShownContactIDs = [id]
        if let newContactCleanup {
            let repository = appDelegate.contactsRepository
            newContactCleanup.watch(hosting)
            newContactCleanup.close = { [weak nav, weak hosting] in
                guard let nav, let hosting, nav.topViewController === hosting else { return }
                nav.popViewController(animated: true)
            }
            newContactCleanup.isShownElsewhere = {
                Self.anyWindowShows(id, repository: repository)
            }
            newContactCleanup.didKeep = { [weak self, weak hosting] in
                guard let self, let hosting else { return }
                self.noteNewContactKept(.contact(id.restorationToken), on: hosting)
            }
        }
        nav.pushViewController(hosting, animated: true)
        // Restore-to this contact (deepest detail = what the user is looking at).
        // Edit mode is intentionally NOT restored — reopen shows the card, not an
        // editing session. Stamped so a later Back re-syncs the selection. A
        // "+" card waits for Done to keep its record (`didKeep`).
        if newContactCleanup == nil {
            noteSelectionShown(.contact(id.restorationToken), stampedOn: hosting)
        } else {
            syncSelectionToTop(hosting)
        }
    }

    private func pushContactDetailStack(
        contacts: [Contact],
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard contacts.count > 1, let nav else {
            if let contact = contacts.first {
                pushContactDetail(contact: contact, on: nav, appDelegate: appDelegate)
            }
            return
        }
        let stack = injectIPhonePushHandlers(
            ContactDetailStackView(ids: contacts.map(\.contactID))
                .environment(appDelegate.service)
                .environment(appDelegate.contactsRepository)
                .environment(appDelegate.contactPhotoLoader)
                .environment(appDelegate.favoritesStore),
            on: nav,
            appDelegate: appDelegate
        )
        let hosting = UIHostingController(rootView: stack)
        hosting.gwShownContactIDs = contacts.map(\.contactID)
        nav.pushViewController(hosting, animated: true)
        syncSelectionToTop(hosting)
    }

    private func pushEventDetail(
        ref: EventReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        pushEventDetail(eventUUID: ref.eventUUID, eventKitID: ref.eventKitID, on: nav, appDelegate: appDelegate)
    }

    private func pushEventDetail(
        eventUUID: String,
        eventKitID: String?,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let detail = injectIPhonePushHandlers(
            EventDetailView(eventUUID: eventUUID, eventKitID: eventKitID)
                .environment(appDelegate.service)
                .environment(appDelegate.contactsRepository)
                .environment(appDelegate.contactPhotoLoader)
                .environment(appDelegate.favoritesStore),
            on: nav,
            appDelegate: appDelegate
        )
        let hosting = UIHostingController(rootView: detail)
        nav.pushViewController(hosting, animated: true)
        noteSelectionShown(.event(eventUUID: eventUUID, eventKitID: eventKitID), stampedOn: hosting)
    }

    /// Push a `DepartmentMembersListViewController` for `ref` onto the owning
    /// tab's `nav` stack. Mirrors `pushGroupMembers`: member selection pushes the
    /// person's detail onto the same stack.
    private func pushDepartmentMembers(
        ref: DepartmentReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav,
              let organization = appDelegate.contactsRepository.contact(id: ref.organizationID)
        else { return }
        let members = DepartmentMembersListViewController(
            organizationID: ref.organizationID,
            organization: organization,
            department: ref.department,
            repository: appDelegate.contactsRepository,
            photoLoader: appDelegate.contactPhotoLoader,
            favoritesStore: appDelegate.favoritesStore
        )
        members.didSelectContact = { [weak self, weak nav] contact in
            self?.pushContactDetail(contact: contact, on: nav, appDelegate: appDelegate)
        }
        members.didSelectContacts = { [weak self, weak nav] contacts in
            self?.pushContactDetailStack(contacts: contacts, on: nav, appDelegate: appDelegate)
        }
        nav.pushViewController(members, animated: true)
    }

    /// Push a read-only `PhantomOrganizationDetailView` for `ref` onto the owning
    /// tab's `nav` stack — the iPhone entry point shared by the Organizations
    /// list's phantom row and a person's "Associated Organization" row. Its own
    /// drill-downs (associated people, the created card) push onto the same stack.
    private func pushPhantomOrganizationDetail(
        ref: PhantomOrganizationReference,
        on nav: UINavigationController?,
        appDelegate: GuessWhoAppDelegate
    ) {
        guard let nav else { return }
        let detail = injectIPhonePushHandlers(
            PhantomOrganizationDetailView(key: ref.key, displayName: ref.displayName)
                .environment(appDelegate.service)
                .environment(appDelegate.contactsRepository)
                .environment(appDelegate.contactPhotoLoader)
                .environment(appDelegate.favoritesStore),
            on: nav,
            appDelegate: appDelegate
        )
        let hosting = UIHostingController(rootView: detail)
        hosting.title = ref.displayName
        nav.pushViewController(hosting, animated: true)
    }

    /// Bind `pushContactReference` / `pushEventReference` to the SAME nav this
    /// view is pushed onto. Both closures capture `nav` weakly so popping the
    /// stack tears down cleanly, and `self` weakly so they can't keep the
    /// SceneDelegate alive past scene teardown.
    private func injectIPhonePushHandlers<V: View>(
        _ view: V,
        on nav: UINavigationController,
        appDelegate: GuessWhoAppDelegate
    ) -> some View {
        view
            .environment(\.pushContactReference) { [weak self, weak nav] ref in
                self?.pushContactDetail(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushEventReference) { [weak self, weak nav] ref in
                self?.pushEventDetail(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushDepartmentReference) { [weak self, weak nav] ref in
                self?.pushDepartmentMembers(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushPhantomOrganizationReference) { [weak self, weak nav] ref in
                self?.pushPhantomOrganizationDetail(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushGroupReference) { [weak self, weak nav] ref in
                self?.pushGroupMembers(ref: ref, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushGuideReference) { [weak self, weak nav] ref in
                self?.pushGuidePlaces(guide: ref.guide, on: nav, appDelegate: appDelegate)
            }
            .environment(\.pushPlaceReference) { [weak self, weak nav] ref in
                self?.pushGuidePlaceDetail(place: ref.place, on: nav, appDelegate: appDelegate)
            }
    }

    // MARK: - Open-contact wake

    /// Open the contact named by `…://open-contact?id=<GuessWho ID>` — the Mail
    /// extension's compose popover sends this. On Catalyst the People list is
    /// mounted with the contact's row selected and its detail in the secondary
    /// column, the same end state as clicking that row. The Mail extension is
    /// Catalyst-only, so other platforms ignore the wake.
    private func handleOpenContactWake(_ url: URL, entry: String) {
        Self.lifecycleLog.notice("open-contact wake received", ["entry": entry])
        #if targetEnvironment(macCatalyst)
        guard let guessWhoID = MailContactLink.contactID(from: url, scheme: LinkedInHandoffScheme.scheme) else {
            Self.lifecycleLog.error("open-contact wake carried no usable contact ID")
            return
        }
        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else { return }
        resolveContactWhenLoaded(appDelegate: appDelegate) { [weak self] contact in
            guard let self, let contact, let split = self.split else {
                Self.lifecycleLog.notice("open-contact: contact not found")
                return
            }
            self.showContactInPeople(contact, split: split, appDelegate: appDelegate)
        } lookup: { repository in
            repository.contact(guessWhoID: guessWhoID)
        }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Select `contact`'s row in the People list and show its detail in the
    /// secondary column — the same end state as clicking that row. Where the
    /// Mail wakes land; like a click, it asks first when the detail column
    /// has unsaved edits.
    private func showContactInPeople(
        _ contact: Contact,
        split: UISplitViewController,
        appDelegate: GuessWhoAppDelegate
    ) {
        confirmingDiscard { scene in
            // Selecting the sidebar row highlights it and mounts the People
            // list unless it is already showing.
            scene.sidebar?.select(.people)
            (scene.supplementaryNavigationController(in: split)?.viewControllers.first
                as? ContactsListViewController)?.select(contactID: contact.contactID)
            scene.showContactDetail(contact: contact, appDelegate: appDelegate)
        }
    }
    #endif

    // MARK: - Mail new-contact wake

    /// Add the Mail recipient named by
    /// `…://new-contact?email=<address>[&name=<display name>]` — the Mail
    /// extension's compose popover sends this for a recipient its contact
    /// cache doesn't know. Presents the standard new-contact editor
    /// pre-filled with the name and address (`presentMailNewContact`).
    ///
    /// While an editor from an earlier click is still open, the wake only
    /// brings the app forward (Launch Services already did) and the open
    /// editor stays as it is, whichever recipient it was for. Otherwise, when
    /// a contact already lists the address, that contact opens instead: the
    /// extension's cache can lag a contact created moments ago, and the user
    /// can click Add again after saving. Any app can open this URL, so the
    /// parser treats its values as untrusted; they only pre-fill an editor the
    /// user must save. The Mail extension is Catalyst-only, so other platforms
    /// ignore the wake.
    private func handleNewContactWake(_ url: URL, entry: String) {
        Self.lifecycleLog.notice("mail-new-contact wake received", ["entry": entry])
        #if targetEnvironment(macCatalyst)
        guard let request = MailNewContactLink.request(from: url, scheme: LinkedInHandoffScheme.scheme) else {
            Self.lifecycleLog.error("mail-new-contact wake carried no usable email address")
            return
        }
        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else { return }
        Task { @MainActor [weak self] in
            let repository = appDelegate.contactsRepository
            // The duplicate check below needs the contacts cache; at cold
            // launch it is still loading.
            await repository.waitUntilInitialLoadCompletes()
            guard let self else { return }
            // Checked after the wait, so two clicks during a cold launch
            // still get one editor: the first presents before the second
            // resumes. `presentingViewController` is set as soon as
            // `present` is called; one that is being dismissed has had its
            // Save or Cancel, so the click gets a new editor.
            if let editor = self.mailNewContactEditor,
               editor.presentingViewController != nil, !editor.isBeingDismissed {
                Self.lifecycleLog.notice("mail-new-contact: editor already open — keeping it")
                return
            }
            if let existingID = repository.contactIDs(matchingEmail: request.email).first,
               let existing = repository.contact(id: existingID) {
                guard let split = self.split else {
                    Self.lifecycleLog.error("mail-new-contact: no split view — existing contact not shown")
                    return
                }
                Self.lifecycleLog.notice("mail-new-contact: address already on a contact — opening it")
                self.showContactInPeople(existing, split: split, appDelegate: appDelegate)
                return
            }
            self.presentMailNewContact(request, appDelegate: appDelegate)
        }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// The standard new-contact editor (`ContactEditView`), pre-filled with a
    /// Mail recipient's name and address, as a sheet over whatever is on
    /// screen — the same shape as the LinkedIn import's no-match form. Save
    /// creates a brand-new contact and, once the sheet's dismissal has
    /// started, selects it in the People list with its detail showing; Cancel
    /// creates nothing.
    private func presentMailNewContact(_ request: MailNewContactLink.Request, appDelegate: GuessWhoAppDelegate) {
        let repo = appDelegate.contactsRepository
        let seed = Contact.newPersonSeed(name: request.name, email: request.email)
        // Carries the new identity from the save to `onDone`, which run at
        // different moments (the save itself, then the dismissal).
        let created = CreatedContactIDBox()

        let editor = ContactEditView(
            newContactSeed: seed,
            save: { edited in
                // Throwing leaves the sheet open behind the editor's own
                // "Couldn't save" alert, with the user's work intact — the
                // right reading, since nothing was created.
                let contact = try await repo.createContact(edited)
                Self.lifecycleLog.notice("mail-new-contact: created")
                created.id = contact.contactID
            },
            onDone: { [weak self] in
                // The editor dismisses itself on the statement right after
                // `onDone`, so hop off this turn: the detail column changes
                // once the dismissal has started.
                Task { @MainActor in
                    guard let self, let split = self.split,
                          let contactID = created.id, let contact = repo.contact(id: contactID)
                    else {
                        Self.lifecycleLog.error("mail-new-contact: created contact not shown")
                        return
                    }
                    self.showContactInPeople(contact, split: split, appDelegate: appDelegate)
                }
            }
        )
        .environment(appDelegate.service)
        // The editor's Company / Department / Related rows read their
        // autocomplete candidates from the repository.
        .environment(appDelegate.contactsRepository)

        mailNewContactEditor = presentHandoffSheet(
            editor,
            // The editor's Catalyst ideal frame.
            size: CGSize(width: 560, height: 720),
            phase: "mail-new-contact",
            what: "pre-filled editor",
            // The editor owns its exits (Cancel confirms a discard, Save
            // writes the contact), so a swipe-down / Escape must not bypass
            // them.
            isModal: true
        )
    }
    #endif

    // MARK: - Apple Maps guide import wake

    /// Host segment of the share extension's guide bounce URL:
    /// `guesswho-linkedin[-debug]://import-guide?url=<share link>`. The share
    /// extension builds this wake so a guide shared from Apple Maps lands in
    /// the app; the same import path also backs the Guides list's "+" flow.
    static let guideImportHost = "import-guide"

    /// Guide-wake breadcrumbs. Developer-facing label; see GuessWhoLogging
    /// notes.
    private static let guidesLog = GuessWhoLog.logger("app.guides.wake")

    /// Import the Apple Maps guide share link carried by a wake URL
    /// (`…://import-guide?url=<percent-encoded share link>`). On success the
    /// UI lands on the Guides section with the fresh guide's places open;
    /// failures surface a plain-language alert.
    private func handleGuideImportWake(_ url: URL, entry: String) {
        Self.guidesLog.notice("guide wake received", ["entry": entry])
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = components.queryItems?.first(where: { $0.name == "url" })?.value,
              let shareURL = URL(string: raw),
              MapsGuideURL.isGuideShareURL(shareURL)
        else {
            Self.guidesLog.error("guide wake carried no usable share link")
            return
        }
        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else { return }
        Task { @MainActor in
            // Land the Guides section first so the collision alert (if any) has a
            // stable presenter and the user sees where the import is going.
            guard let presenter = self.topmostPresenter() else {
                Self.guidesLog.error("guide wake: NO presenter available")
                return
            }
            await GuideImporter.importGuideResolvingNameCollision(
                from: shareURL,
                service: appDelegate.service,
                repository: appDelegate.guidesRepository,
                presenter: presenter,
                onImported: { [weak self] guideID in
                    self?.showGuidesSection(revealing: guideID, appDelegate: appDelegate)
                },
                onFailure: { [weak self] error in
                    Self.guidesLog.error("guide import failed", error.logContext())
                    self?.presentGuideImportFailureAlert()
                }
            )
        }
    }

    /// Land the UI on the Guides section after a wake-driven import. On
    /// Catalyst the sidebar selection mounts the guides list (which shows the
    /// new guide first); the iPhone shell additionally drills into the fresh
    /// guide's places.
    @MainActor
    private func showGuidesSection(revealing guideID: UUID, appDelegate: GuessWhoAppDelegate) {
        #if targetEnvironment(macCatalyst)
        sidebar?.select(.guides)
        #else
        guard let root = window?.rootViewController,
              let tabs = Self.firstTabBarController(in: root),
              let index = SidebarTab.allCases.firstIndex(of: .guides)
        else { return }
        tabs.selectedIndex = index
        noteSectionShown(.guides)
        guard let nav = tabs.selectedViewController as? UINavigationController,
              let guide = appDelegate.guidesRepository.guides.first(where: { $0.id == guideID })
        else { return }
        nav.popToRootViewController(animated: false)
        pushGuidePlaces(guide: guide, on: nav, appDelegate: appDelegate)
        #endif
    }

    @MainActor
    private func presentGuideImportFailureAlert() {
        let alert = UIAlertController(
            title: "Couldn't Add Guide",
            message: "The guide couldn't be loaded. Check the link and your internet connection, then try again.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        guard let presenter = topmostPresenter() else {
            Self.guidesLog.error("import-failed alert: NO presenter available")
            return
        }
        presentAfterAnyDismissal(on: presenter) { presenter.present(alert, animated: true) }
    }

    // MARK: - LinkedIn handoff spike (step-0)

    /// App Group shared with the `GuessWhoLinkedIn` Safari Web Extension.
    /// Centralized in `AppGroup.id` (resolved from the `GuessWhoAppGroup`
    /// Info.plist key, fed by `GUESSWHO_APP_GROUP` in the xcconfig) so the
    /// derivation lives in one place. Holds ONLY the ephemeral handoff file the
    /// extension parks; synced GuessWho data lives in the iCloud ubiquity
    /// container, never here.
    private static let handoffAppGroupID: String = AppGroup.id

    /// Filename the extension's native handler writes into the App Group.
    private static let handoffFilename = "pending-handoff.json"

    /// Upper bound on the handoff payload we read into memory. The payload
    /// carries the full-res profile photo as a base64 data URL in the JSON: an
    /// 800x800 JPEG is ~tens–hundreds of KB, base64 inflates ~33%, and the JSON
    /// wraps it — 8 MB is generous headroom while still rejecting a huge or
    /// hostile payload. Never read unbounded. Internal (not private) because
    /// the Chrome-handoff listener (`LinkedInLocalhostReceiver`, constructed in
    /// `GuessWhoAppDelegate`) caps its POST bodies with the SAME bound.
    static let handoffMaxBytes = 8 * 1024 * 1024

    /// LinkedIn-handoff breadcrumbs route through swift-log to
    /// `<AppGroup>/Logs/app.log` (echoed to Console via the stderr handler).
    /// Developer-facing label; see GuessWhoLogging notes.
    private static let handoffLog = GuessWhoLog.logger("app.linkedin-handoff")

    /// Per-scene lifecycle breadcrumbs. Every scene transition (connect →
    /// foreground → active → resign → background → disconnect) is logged to
    /// `<AppGroup>/Logs/app.log` alongside the handoff breadcrumbs. The
    /// `session.persistentIdentifier` tags each line so multi-window scenes
    /// (Catalyst/iPad) stay distinguishable. Developer-facing label; see
    /// GuessWhoLogging notes.
    private static let lifecycleLog = GuessWhoLog.logger("app.lifecycle.scene")

    /// Contact-creation breadcrumbs for the "+" add-contact flow (the LinkedIn
    /// import logs on `handoffLog` instead, keeping its whole timeline in one
    /// label).
    private static let contactsLog = GuessWhoLog.logger("app.contacts")

    /// Stable short tag for the scene driving a log line, so multi-window scenes
    /// stay distinguishable without dumping the full session identifier.
    private static func sceneTag(_ scene: UIScene) -> String {
        scene.session.persistentIdentifier
    }

    /// Human-readable name for a `UIScene.ActivationState`, so the logged
    /// timeline reads "foregroundActive" rather than a bare enum rawValue.
    private static func activationStateName(_ state: UIScene.ActivationState) -> String {
        switch state {
        case .unattached: return "unattached"
        case .foregroundActive: return "foregroundActive"
        case .foregroundInactive: return "foregroundInactive"
        case .background: return "background"
        @unknown default: return "unknown(\(state.rawValue))"
        }
    }

    /// Drains a LinkedIn handoff wake. Acts only on URLs with the
    /// per-configuration handoff scheme (`LinkedInHandoffScheme.scheme`,
    /// `guesswho-linkedin[-debug]`); anything else (including the `guesswho://`
    /// identity scheme, which never reaches this scene type) is ignored. Reads
    /// and clears the App Group payload, logs it, and shows a spike alert.
    ///
    /// - Parameter entry: which UIKit delivery path called us — `"cold-launch"`
    ///   (`scene(_:willConnectTo:)`) or `"warm-open"`
    ///   (`scene(_:openURLContexts:)`). A web-side wake that reaches the app logs
    ///   exactly one of these; if neither appears, the URL never crossed the
    ///   boundary (the "app just opened, nothing happened" symptom).
    private func handleLinkedInHandoff(urlContexts: Set<UIOpenURLContext>, entry: String) {
        // Log EVERY scheme that arrived, not just the handoff one — otherwise a
        // wake that drops the URL or delivers an unexpected scheme is invisible.
        // This line is the app-side proof the deep link did (or did not) cross
        // from the web context.
        let schemes = urlContexts.compactMap { $0.url.scheme }.sorted()
        Self.handoffLog.notice("wake URL(s) received", [
            "entry": entry,
            "count": urlContexts.count,
            "schemes": schemes.joined(separator: ",")
        ])

        let isHandoff = urlContexts.contains { context in
            context.url.scheme == LinkedInHandoffScheme.scheme
        }
        guard isHandoff else {
            // Not our scheme (e.g. the `guesswho://` identity URL). Log the
            // ignore so it isn't a silent return.
            Self.handoffLog.notice("not a LinkedIn handoff — ignoring", ["schemes": schemes.joined(separator: ",")])
            return
        }

        Self.handoffLog.notice("APP resolved App Group", ["id": Self.handoffAppGroupID])
        Self.handoffLog.notice("LinkedIn handoff wake received", ["entry": entry])

        guard let data = readAndClearHandoffPayload() else { return }
        processLinkedInHandoff(data: data, entry: entry)
    }

    /// Runs the match → diff → confirm → save pipeline on a raw handoff
    /// payload (the `{ stampedBy, payload }` envelope JSON). This is the
    /// transport-independent half of the handoff: the Safari path reaches it by
    /// draining the App-Group parked file on a wake URL
    /// (`handleLinkedInHandoff` above); the Chrome/Brave path reaches it from
    /// `GuessWhoAppDelegate` when `LinkedInLocalhostReceiver` accepts a POST
    /// from the extension. Internal (not private) for that app-delegate caller.
    /// Main-thread only — it presents UIKit.
    ///
    /// - Parameter entry: which transport delivered the payload
    ///   (`"cold-launch"` / `"warm-open"` for Safari wakes,
    ///   `"chrome-localhost"` for the listener), for the log timeline.
    func processLinkedInHandoff(data: Data, entry: String) {
        Self.handoffLog.notice("processing handoff payload", [
            "entry": entry,
            "bytes": data.count
        ])

        // Decode the envelope ({ stampedBy, payload: {...} }) into the
        // package-vended LinkedInProfile, then ask the package to match it.
        let envelope: HandoffEnvelope
        do {
            envelope = try JSONDecoder().decode(HandoffEnvelope.self, from: data)
        } catch {
            Self.handoffLog.error("decode", error.logContext())
            presentBrowserImportFailureAlert(
                message: "The browser import could not be read. Reload the page and try again."
            )
            return
        }
        let profiles = envelope.profiles
        guard !profiles.isEmpty else {
            Self.handoffLog.error("decode: payload contained no profiles")
            presentBrowserImportFailureAlert(
                message: envelope.importError
                    ?? "No people were found on the TLS page. Reload the page and try again."
            )
            return
        }

        if profiles.count > 1 || profiles.first?.isTLSProfile == true {
            Self.handoffLog.notice("decoded TLS batch", ["profiles": profiles.count])
            presentTLSBatchImport(profiles: profiles)
            return
        }
        let profile = profiles[0]

        // Log which fields arrived, never their values, so "did field X arrive?"
        // is answerable from app.log alone, without opening the LinkedIn tab's
        // Web Inspector or writing a person's details to the log.
        Self.handoffLog.notice("decoded payload", Self.payloadContext(profile))

        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else { return }
        let repo = appDelegate.contactsRepository
        let matches = repo.matchLinkedIn(profile: profile)
        Self.handoffLog.notice("match: finished", [
            "matches": matches.count,
            "contactIDs": matches.map(\.logValue).joined(separator: ","),
        ])

        // No match: present the new-contact form pre-filled from the profile,
        // as a sheet over whatever is on screen — same dialog shape as the
        // matched-contact confirm sheet below. Nothing is created until Save.
        guard let matchID = matches.first, let contact = repo.contact(id: matchID) else {
            Self.handoffLog.notice("match: none — presenting pre-filled new-contact form")
            presentLinkedInNewContact(profile: profile, appDelegate: appDelegate)
            return
        }

        // Headline / About / Location live as named sidecar fields, not on the
        // CNContact — read them so the diff shows current values on the
        // existing side (and marks unchanged rows). `fields(for:)` returns []
        // for an unreconciled contact, so this is empty in that case.
        let existingSidecar = Self.existingSidecarFields(repo.fields(for: matchID))
        let rows = LinkedInDiff.rows(existing: contact, incoming: profile, existingSidecar: existingSidecar)
        Task {
            await presentLinkedInConfirmSheet(
                profile: profile, matchID: matchID, contact: contact, rows: rows
            )
        }
    }

    /// Decode the incoming photo OFF the main thread (full-res LinkedIn
    /// photos run to megabytes of base64), then build and present the
    /// confirm sheet. Split from `processLinkedInHandoff` solely so the
    /// decode can be awaited; presentation stays on the main actor.
    private func presentLinkedInConfirmSheet(
        profile: LinkedInProfile,
        matchID: ContactID,
        contact: Contact,
        rows: [LinkedInDiffRow]
    ) async {
        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else { return }
        let repo = appDelegate.contactsRepository
        let photoPayload = profile.photo
        let incomingPhoto = await Task.detached(priority: .userInitiated) {
            photoPayload?.decodedData().flatMap { UIImage(data: $0) }
        }.value

        let sheet = HandoffSheetBox()
        let confirm = LinkedInConfirmView(
            contactID: matchID,
            contactDisplayName: contact.displayName,
            sourceDisplayName: profile.sourceDisplayName,
            rows: rows,
            incomingPhoto: incomingPhoto,
            loadExistingPhoto: { [weak repo] in
                guard let repo else { return nil }
                let photo = try? await repo.contactPhotoData(for: matchID, kind: .thumbnail)
                return photo?.displayImage(maxDimension: 256)
            },
            onConfirm: { [weak self, weak repo] selected in
                self?.dismissHandoffSheet(sheet.sheet)
                guard let repo else { return }
                let fields = Self.packageFields(from: selected)
                Self.handoffLog.notice("confirm: applying", [
                    "contactID": matchID.logValue,
                    "fields": fields.map(\.rawValue).sorted().joined(separator: ","),
                ])
                Task {
                    do {
                        _ = try await repo.applyLinkedIn(profile: profile, to: matchID, fields: fields)
                        Self.handoffLog.notice("confirm: saved", ["contactID": matchID.logValue])
                        await Self.stampImportEngagement(matchID, repo: repo)
                    } catch {
                        // Tell the user, not just the log — a silent failure
                        // here reads as "saved" (the sheet is already gone).
                        Self.handoffLog.error("confirm: apply failed", error.logContext())
                        await MainActor.run {
                            self?.presentLinkedInApplyFailureAlert(error: error)
                        }
                    }
                    // Nudge an open ContactDetailView to reload: applyLinkedIn
                    // freshens the package cache, but the SwiftUI view won't
                    // re-read until told. Posted on failure too — applyLinkedIn
                    // can partially apply (the card save lands before a later
                    // sidecar/photo step throws), so the open card should
                    // re-read either way.
                    await MainActor.run {
                        NotificationCenter.default.post(name: .linkedInImportDidSave, object: nil)
                    }
                }
            },
            onCancel: { [weak self] in self?.dismissHandoffSheet(sheet.sheet) }
        )

        sheet.sheet = presentHandoffSheet(
            confirm,
            // Wider sheet so the two columns (esp. About / multi-line values) have room.
            size: CGSize(width: 840, height: 660),
            phase: "diff",
            what: "confirm sheet",
            metadata: ["contactID": matchID.logValue, "rows": rows.count]
        )
    }

    /// Hosts a wake's SwiftUI dialog as a form sheet over whatever is on
    /// screen, and logs whether it actually got shown. The callers: the
    /// LinkedIn handoff's matched-contact confirm sheet (`"diff"`), its
    /// no-match new-contact form (`"new-contact"`), and its TLS roster review
    /// (`"tls-batch"`); and the Mail Add Contact wake's pre-filled editor
    /// (`"mail-new-contact"`).
    ///
    /// Presents from the topmost VC. With no presenter (window not yet key, or a
    /// teardown race) the sheet would silently never appear — log that instead.
    /// The presenter resolves BEFORE the "presenting" line so a failure reads as
    /// a clean "NO presenter available", not "presenting" followed by a
    /// contradiction. Both lines go to the handoff logger
    /// (`app.linkedin-handoff`) for every caller, so for the Mail flow they
    /// sit apart from its other lines, which go to the lifecycle logger
    /// (`app.lifecycle.scene`).
    ///
    /// - Parameters:
    ///   - phase: the tag on this function's "presenting" / "NO presenter
    ///     available" lines. `"new-contact"` and `"mail-new-contact"` match
    ///     their flows' other log lines; the `"diff"` and `"tls-batch"` flows
    ///     log their other lines under `confirm:` and `TLS batch:`.
    ///   - isModal: pass `true` for a dialog that owns its own exits (the
    ///     editor's Cancel runs a discard confirmation), so a swipe-down /
    ///     Escape can't bypass them. The confirm sheet holds nothing but
    ///     checkbox state, so it stays interactively dismissible.
    /// - Returns: the presented sheet, or nil when there was no presenter. A
    ///   caller whose sheet closes itself from code passes it to
    ///   `dismissHandoffSheet`, never dismisses whatever is on top.
    @discardableResult
    private func presentHandoffSheet(
        _ view: some View,
        size: CGSize,
        phase: String,
        what: String,
        isModal: Bool = false,
        metadata: [String: CustomStringConvertible] = [:]
    ) -> UIViewController? {
        let hosting = HandoffSheetHostingController(rootView: view)
        hosting.modalPresentationStyle = .formSheet
        hosting.preferredContentSize = size
        hosting.isModalInPresentation = isModal
        // A sheet this one covered, or this one itself, may be waiting to
        // close.
        hosting.onDismissal = { [weak self] in self?.scheduleUncoveredHandoffSheetSweep() }
        guard let presenter = topmostPresenter() else {
            Self.handoffLog.error("NO presenter available — sheet not shown", ["phase": phase, "what": what])
            return nil
        }
        var context = metadata
        context["phase"] = phase
        context["what"] = what
        Self.handoffLog.notice("presenting sheet", context)
        presenter.present(hosting, animated: true)
        return hosting
    }

    /// No-match half of the LinkedIn import: present the app's standard
    /// new-contact form (`ContactEditView`) pre-filled from the parsed profile
    /// (the `LinkedInContactSeed` card fields), as a sheet over whatever the
    /// user is currently looking at — the same dialog shape as the
    /// matched-contact confirm sheet, so an import never yanks the detail
    /// column away from the record on screen. Save creates the card and
    /// attaches the extras a CN card can't hold (headline/about/location/
    /// department sidecar fields, photo); Cancel creates nothing.
    ///
    /// The in-app "+" add-contact flow is deliberately NOT this shape: it
    /// still creates the record first and opens the detail view already
    /// editing (`createNewContact`).
    private func presentLinkedInNewContact(profile: LinkedInProfile, appDelegate: GuessWhoAppDelegate) {
        let repo = appDelegate.contactsRepository
        let seed = LinkedInContactSeed.contact(from: profile)
        // Save runs in two acts, split at the dismissal: the card is created
        // INSIDE the editor's save (so a failure there is still the editor's
        // own error to report), while the extras — and any alert they raise —
        // wait until the sheet is gone. That's the order the matched-contact
        // confirm sheet already uses; presenting an alert into a sheet that is
        // on its way out is silently dropped. The box carries the new identity
        // across the two acts.
        let created = CreatedContactIDBox()

        let editor = ContactEditView(
            newContactSeed: seed,
            save: { edited in
                // Throwing leaves the sheet open behind the editor's own
                // "Couldn't save" alert, with the user's work intact — the
                // right reading, since nothing was created.
                let contact = try await repo.createContact(edited)
                Self.handoffLog.notice("new-contact: created", ["contactID": contact.contactID.logValue])
                created.id = contact.contactID
            },
            onDone: { [weak self] in
                // The editor dismisses itself on the statement right after
                // `onDone`, so hop off this turn before touching the presenter.
                // Every applyLinkedIn failure that reaches the contacts store or
                // a sidecar write is then behind a real suspension — reads
                // included, since the store is an actor and its fetches go
                // through a work queue. What that buys is ORDERING, not time:
                // the main actor is released after `dismiss()` was already
                // called, so the dismissal has STARTED before any alert can
                // exist. It is NOT longer than the animation (a store round trip
                // can finish in tens of ms, well inside it), which is exactly why
                // `topmostPresenter`'s `isBeingDismissed` skip and
                // `presentAfterAnyDismissal` are load-bearing here — don't
                // mistake either for belt-and-braces and delete it.
                //
                // The one exception, and the reason this is a strong preference
                // rather than a guarantee: applyLinkedIn's `editableContact`
                // miss throws `contactNotFound` from a synchronous cache lookup,
                // no suspension at all, so that alert still rides on `dismiss()`
                // having started the UIKit dismissal — and may be dropped if it
                // hasn't. It needs the new record to be absent from the cache:
                // either it vanished after the create, or it never landed
                // (`createContact`'s refresh swallows a throwing/nil re-read).
                // The failure is on `handoffLog` either way.
                Task { @MainActor in
                    guard let contactID = created.id else {
                        // Unreachable — `onDone` only fires after `save` set
                        // this. Logged rather than silently returned, like
                        // every other dead end on the handoff timeline.
                        Self.handoffLog.error("new-contact: saved with no identity — extras not attached")
                        return
                    }
                    // The card was created, so the import counts as engagement
                    // regardless of the extras outcome below — stamp before
                    // attaching extras, matching the TLS batch's created path.
                    await Self.stampImportEngagement(contactID, repo: repo)
                    let failure = await Self.attachLinkedInExtras(
                        profile: profile, to: contactID, repo: repo
                    )
                    // Posted once, after every write lands — including a
                    // partial apply that then threw, which an open card should
                    // re-read either way.
                    NotificationCenter.default.post(name: .linkedInImportDidSave, object: nil)
                    if let failure {
                        self?.presentLinkedInApplyFailureAlert(error: failure)
                    }
                }
            }
        )
        .environment(appDelegate.service)
        // The editor's Company / Department / Related rows read their
        // autocomplete candidates from the repository; without it they are
        // plain fields.
        .environment(appDelegate.contactsRepository)

        presentHandoffSheet(
            editor,
            // Match the editor's Catalyst ideal frame (560×720) so the sheet
            // opens at a usable size instead of the formSheet default.
            size: CGSize(width: 560, height: 720),
            phase: "new-contact",
            what: "pre-filled editor",
            // The editor owns its own exits (Cancel runs the discard
            // confirmation, Save writes the card), so a swipe-down / Escape
            // must not bypass them — it would drop typed edits with no
            // confirmation, or tear the sheet away mid-save while
            // `createContact` still completes underneath.
            isModal: true
        )
    }

    private func presentTLSBatchImport(profiles: [LinkedInProfile]) {
        guard let appDelegate = UIApplication.shared.delegate as? GuessWhoAppDelegate else { return }
        let repo = appDelegate.contactsRepository
        let skippedPersonCount = profiles.filter {
            $0.fullName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        }.count
        let omittedPhotoCount = profiles.filter {
            $0.photoError?.caseInsensitiveCompare("payload-cap") == .orderedSame
        }.count
        let candidates = profiles.enumerated().compactMap { offset, profile -> TLSBatchImportCandidate? in
            guard profile.fullName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                Self.handoffLog.error("TLS batch: skipping profile with no name", ["index": offset])
                return nil
            }

            let matches = repo.matchLinkedIn(profile: profile)
            // TLS carries no durable person identifier, so its last-resort
            // match is usually the display name. Never update an arbitrary
            // card when several contacts share that name; create a new card
            // and explain the ambiguity in the review sheet instead.
            let matchID = matches.count == 1 ? matches[0] : nil
            if matches.count > 1 {
                Self.handoffLog.notice("TLS batch: ambiguous contact match — will create new", [
                    "index": offset,
                    "contactIDs": matches.map(\.logValue).joined(separator: ","),
                ])
            }
            let contact = matchID.flatMap { repo.contact(id: $0) }
            let sidecar = matchID.map { Self.existingSidecarFields(repo.fields(for: $0)) } ?? [:]
            let rows = LinkedInDiff.rows(
                existing: contact ?? Contact(),
                incoming: profile,
                existingSidecar: sidecar
            )
            return TLSBatchImportCandidate(
                id: offset,
                profile: profile,
                matchedContactID: matchID,
                matchedContactName: contact?.displayName,
                ambiguousMatchCount: matches.count,
                rows: rows,
                loadExistingPhoto: { [weak repo] in
                    guard let repo, let matchID else { return nil }
                    let data = try? await repo.contactPhotoData(for: matchID, kind: .thumbnail)
                    return data?.displayImage(maxDimension: 256)
                }
            )
        }

        guard !candidates.isEmpty else {
            Self.handoffLog.error("TLS batch: no named profiles to present")
            presentBrowserImportFailureAlert(
                message: skippedPersonCount == 1
                    ? "The roster entry had no name, so it could not be imported."
                    : "All \(skippedPersonCount) roster entries were missing names, so none could be imported."
            )
            return
        }

        let sheet = HandoffSheetBox()
        let view = TLSBatchImportView(
            candidates: candidates,
            skippedPersonCount: skippedPersonCount,
            omittedPhotoCount: omittedPhotoCount,
            onImport: { [weak self, weak repo] selections in
                guard let self, let repo else { return ["The contacts service is unavailable."] }
                return await self.importTLSSelections(selections, repo: repo)
            },
            onCancel: { [weak self] in self?.dismissHandoffSheet(sheet.sheet) },
            // Also runs on its own when an import finishes cleanly, maybe
            // while a later wake's sheet covers this one.
            onComplete: { [weak self] in self?.dismissHandoffSheet(sheet.sheet) }
        )

        sheet.sheet = presentHandoffSheet(
            view,
            size: CGSize(width: 840, height: 700),
            phase: "tls-batch",
            what: "roster review sheet",
            isModal: true,
            metadata: ["people": candidates.count]
        )
    }

    private func importTLSSelections(
        _ selections: [TLSBatchImportSelection],
        repo: ContactsRepository
    ) async -> [String] {
        var issues: [String] = []
        var failedCount = 0
        var partialCount = 0
        for selection in selections {
            // Reporting must use the roster identity, not the filtered payload:
            // a user may intentionally deselect Name while updating a contact.
            let trimmedName = selection.profile.fullName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName.flatMap { $0.isEmpty ? nil : $0 } ?? "Unnamed person"
            let profile = Self.filteredProfile(selection.profile, to: selection.fields)
            let fields = Self.packageFields(from: selection.fields)
            do {
                let importedID: ContactID
                if let matched = selection.matchedContactID {
                    importedID = matched
                    do {
                        _ = try await repo.applyLinkedIn(profile: profile, to: matched, fields: fields)
                    } catch {
                        partialCount += 1
                        Self.handoffLog.error(
                            "TLS batch: update may be partial",
                            error.logContext(["contactID": matched.logValue])
                        )
                        issues.append(
                            "\(name): The existing contact may be partially updated: \(error.localizedDescription)"
                        )
                        continue
                    }
                    await Self.stampImportEngagement(matched, repo: repo)
                } else {
                    let contact = try await repo.createContact(LinkedInContactSeed.contact(from: profile))
                    importedID = contact.contactID
                    await Self.stampImportEngagement(contact.contactID, repo: repo)
                    let extras = fields.intersection(Set<LinkedInField>([
                        .headline, .location, .about, .department, .office, .role, .ama, .photo,
                    ]))
                    if !extras.isEmpty {
                        do {
                            _ = try await repo.applyLinkedIn(
                                profile: profile,
                                to: contact.contactID,
                                fields: extras
                            )
                        } catch {
                            partialCount += 1
                            Self.handoffLog.error(
                                "TLS batch: contact created but extras failed",
                                error.logContext(["contactID": contact.contactID.logValue])
                            )
                            issues.append(
                                "\(name): Contact created, but some custom fields or the photo could not be saved: \(error.localizedDescription)"
                            )
                            continue
                        }
                    }
                }
                Self.handoffLog.notice("TLS batch: imported", ["contactID": importedID.logValue])
            } catch {
                failedCount += 1
                // No contact exists yet, so identify the row by its roster position.
                Self.handoffLog.error(
                    "TLS batch: import failed",
                    error.logContext(["index": String(selection.rosterIndex)])
                )
                issues.append("\(name): Contact was not imported: \(error.localizedDescription)")
            }
        }
        NotificationCenter.default.post(name: .linkedInImportDidSave, object: nil)
        Self.handoffLog.notice("TLS batch: finished", [
            "requested": selections.count,
            "failed": failedCount,
            "partial": partialCount,
        ])
        return issues
    }

    /// The batch review uses the normal import field toggles, but new contacts
    /// are initially built from a seed. Clear deselected values before seeding
    /// so the review choices mean the same thing for creates and updates.
    private static func filteredProfile(
        _ profile: LinkedInProfile,
        to fields: Set<LinkedInDiffRow.Field>
    ) -> LinkedInProfile {
        var result = profile
        if !fields.contains(.name) { result.fullName = nil }
        if !fields.contains(.nickname) { result.nickname = nil }
        if !fields.contains(.jobTitle) { result.title = nil }
        if !fields.contains(.organization) { result.org = nil }
        if !fields.contains(.headline) { result.headline = nil }
        if !fields.contains(.location) { result.location = nil }
        if !fields.contains(.about) { result.about = nil }
        if !fields.contains(.department) { result.department = nil }
        if !fields.contains(.office) { result.office = nil }
        if !fields.contains(.role) { result.role = nil }
        if !fields.contains(.ama) { result.ama = nil }
        if !fields.contains(.photo) { result.photo = nil }
        if var contactInfo = result.contactInfo {
            if !fields.contains(.emails) { contactInfo.emails = [] }
            if !fields.contains(.phones) { contactInfo.phones = [] }
            if !fields.contains(.websites) { contactInfo.websites = [] }
            if !fields.contains(.linkedInURL) { contactInfo.profileUrl = nil }
            result.contactInfo = contactInfo
        }
        return result
    }

    /// Attaches the LinkedIn-only extras the new-contact form has no rows for
    /// — the headline/about/location/department sidecar fields and the profile
    /// photo — to the card the user just saved.
    ///
    /// One `applyLinkedIn` call carries everything: it skips empty per-field
    /// values and an unchanged/undecodable photo itself, so the any-content
    /// check below only avoids a pointless CNContact re-save when the profile
    /// carries no extras at all. Best-effort — the card itself is already
    /// saved, so a failure is RETURNED (not thrown) for the caller to surface
    /// as its own alert rather than as "couldn't save the contact".
    @MainActor
    private static func attachLinkedInExtras(
        profile: LinkedInProfile,
        to contactID: ContactID,
        repo: ContactsRepository
    ) async -> Error? {
        var extras: Set<LinkedInField> = []
        let hasSidecarContent = [profile.headline, profile.about, profile.location]
            .contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        if hasSidecarContent { extras.formUnion([.headline, .about, .location]) }
        // Rice department is a real Contacts Department field, seeded into the
        // new-contact editor and saved with the card (like the organization),
        // so it is not a post-save extra. TLS keeps its unit in a custom field
        // with no editor row, so it still attaches here.
        if profile.isTLSProfile,
           profile.department?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            extras.insert(.department)
        }
        // Rice office/building is a single-line sidecar field with no editor
        // row, so like role/ama it attaches after the card is saved.
        if profile.office?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            extras.insert(.office)
        }
        if profile.role?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            extras.insert(.role)
        }
        if profile.ama?.contains(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) == true {
            extras.insert(.ama)
        }
        // Presence check only — applyLinkedIn itself skips an
        // undecodable/unchanged photo, so don't base64-decode the full payload
        // here just to test emptiness.
        if profile.photo != nil { extras.insert(.photo) }
        guard !extras.isEmpty else { return nil }

        do {
            _ = try await repo.applyLinkedIn(profile: profile, to: contactID, fields: extras)
            Self.handoffLog.notice("new-contact: attached", [
                "fields": extras.map(\.rawValue).sorted().joined(separator: ","),
            ])
            return nil
        } catch {
            Self.handoffLog.error("new-contact: attaching LinkedIn extras failed", error.logContext())
            return error
        }
    }

    /// A browser-plugin import is both a view of and an interaction with the
    /// person: the user just looked at their live profile page and pulled it
    /// in. Stamp both `lastViewed` and `lastInteracted` so the record surfaces
    /// in the Recently Viewed / Recently Interacted orders, exactly as opening
    /// the detail would. Best-effort — the Contacts/sidecar writes of the
    /// import itself have already landed, so a timestamp failure must not turn
    /// a saved import into a reported failure (mirrors the package's
    /// `stampModifiedBestEffort`).
    @MainActor
    private static func stampImportEngagement(
        _ id: ContactID,
        repo: ContactsRepository
    ) async {
        do {
            try await repo.stampViewedAndInteracted(id)
        } catch {
            Self.handoffLog.error("import engagement stamp failed", error.logContext())
        }
    }

    /// The LinkedIn-sourced sidecar fields (Headline / About / Location) as a
    /// `[name: value]` map for the diff's existing side. Includes only
    /// string-valued fields whose name the import writes; everything else is
    /// ignored.
    private static func existingSidecarFields(_ fields: [SidecarField]) -> [String: String] {
        let names: Set<String> = [
            LinkedInDiff.headlineFieldName,
            LinkedInDiff.aboutFieldName,
            LinkedInDiff.locationFieldName,
            LinkedInDiff.riceBioFieldName,
            LinkedInDiff.officeFieldName,
            LinkedInProfile.dschoolAMAFieldName,
            LinkedInProfile.dschoolRoleFieldName,
            LinkedInProfile.dschoolDepartmentFieldName,
            LinkedInProfile.dschoolLocationFieldName,
        ]
        var out: [String: String] = [:]
        for field in fields where names.contains(field.field) {
            if case .string(let value) = field.value { out[field.field] = value }
        }
        return out
    }

    /// Map the dialog's chosen diff-row fields to the package's `LinkedInField`
    /// set that `applyLinkedIn` understands.
    private static func packageFields(from rows: Set<LinkedInDiffRow.Field>) -> Set<LinkedInField> {
        var out: Set<LinkedInField> = []
        for row in rows {
            switch row {
            case .name: out.insert(.name)
            case .nickname: out.insert(.nickname)
            case .jobTitle: out.insert(.jobTitle)
            case .organization: out.insert(.organization)
            case .headline: out.insert(.headline)
            case .location: out.insert(.location)
            case .about: out.insert(.about)
            case .emails: out.insert(.emails)
            case .phones: out.insert(.phones)
            case .websites: out.insert(.websites)
            case .linkedInURL: out.insert(.linkedInURL)
            case .department: out.insert(.department)
            case .office: out.insert(.office)
            case .role: out.insert(.role)
            case .ama: out.insert(.ama)
            case .photo: out.insert(.photo)
            }
        }
        return out
    }

    /// The decoded handoff payload for the log: the names of the fields that
    /// hold something, never their values, plus the photo's type and size. A
    /// nested object's fields read as `contactInfo.emails`. An empty field is left
    /// out: the model encodes `emails: []` when the page showed no email.
    private static func payloadContext(_ profile: LinkedInProfile) -> [String: CustomStringConvertible] {
        var elided = profile
        elided.photo = nil
        let object = (try? JSONEncoder().encode(elided))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        func holdsValue(_ value: Any) -> Bool {
            switch value {
            case is NSNull: return false
            case let string as String: return !string.isEmpty
            case let array as [Any]: return !array.isEmpty
            default: return true
            }
        }
        let fields = object?.flatMap { key, value -> [String] in
            guard let nested = value as? [String: Any] else {
                return holdsValue(value) ? [key] : []
            }
            return nested.filter { holdsValue($0.value) }.keys.map { "\(key).\($0)" }
        }
        return [
            "fields": fields?.sorted().joined(separator: ",") ?? "<encode failed>",
            "photoType": profile.photo?.contentType ?? "none",
            "photoBytes": profile.photo?.byteLength ?? 0,
        ]
    }

    /// The topmost presented view controller to present from (works for the
    /// Catalyst split shell and the iPhone tab/gate shell).
    private func topmostPresenter() -> UIViewController? {
        guard var presenter = window?.rootViewController else { return nil }
        // Descend to the frontmost presented controller — but stop at one that
        // is mid-dismissal. A being-dismissed VC is still wired as the
        // `presentedViewController` for the length of its dismiss animation, yet
        // presenting *on* it is silently dropped by UIKit. Returning the
        // controller it's dismissing back to (its `presentingViewController`)
        // lets a caller present against a base that can actually accept it once
        // the transition settles (see `presentAfterAnyDismissal(on:_:)`).
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        return presenter
    }

    /// Close `sheet`, a wake's sheet from `presentHandoffSheet`, and nothing
    /// else. A wake can present another sheet over it — a Mail Add Contact
    /// click while a roster import runs — and closing whatever is on top
    /// would close that sheet and lose its typed edits. UIKit can't dismiss a
    /// covered sheet without also dismissing everything above it, so a
    /// covered sheet waits in `sheetsAwaitingDismissal` until what covers it
    /// — another sheet or an alert — has closed (see
    /// `HandoffSheetHostingController`).
    private func dismissHandoffSheet(_ sheet: UIViewController?) {
        guard let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed else { return }
        if sheet.presentedViewController == nil {
            sheet.dismiss(animated: true)
        } else {
            Self.handoffLog.notice("sheet covered — closing it once what covers it has closed")
            sheetsAwaitingDismissal.add(sheet)
        }
    }

    /// Close each waiting sheet that nothing covers any more, on the next
    /// main-queue turn: this runs as a dismissal finishes, and the next
    /// dismissal shouldn't start inside that one's transition.
    private func scheduleUncoveredHandoffSheetSweep() {
        guard sheetsAwaitingDismissal.count > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for sheet in self.sheetsAwaitingDismissal.allObjects where sheet.presentedViewController == nil {
                self.sheetsAwaitingDismissal.remove(sheet)
                self.dismissHandoffSheet(sheet)
            }
        }
    }

    @MainActor
    private func presentBrowserImportFailureAlert(message: String) {
        let alert = UIAlertController(
            title: "Couldn’t Complete Import",
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        guard let presenter = topmostPresenter() else {
            Self.handoffLog.error("browser import-failed alert: NO presenter available")
            return
        }
        presenter.present(alert, animated: true)
    }

    /// User-facing alert for a failed LinkedIn apply (matched-contact confirm
    /// or new-contact extras). Plain language only — the developer detail is
    /// already in the log; `saveErrorCategory` owns the message wording, same
    /// as the contact editor's save-failure alert.
    @MainActor
    private func presentLinkedInApplyFailureAlert(error: Error) {
        let category = ContactEditModel.saveErrorCategory(error)
        // `.recordDoesNotExist`'s stock wording ("Tap Cancel to refresh")
        // assumes the contact editor's two-button alert; this one only has OK.
        let message = category == .recordDoesNotExist
            ? "This contact has been deleted on another device."
            : category.saveFailureMessage
        let alert = UIAlertController(
            title: "Couldn’t Save LinkedIn Info",
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        guard let presenter = topmostPresenter() else {
            Self.handoffLog.error("apply-failed alert: NO presenter available")
            return
        }
        presentAfterAnyDismissal(on: presenter) { presenter.present(alert, animated: true) }
    }

    /// Present `body` on `presenter`, but only once any dismissal transition
    /// already running on it has finished. The matched-contact confirm flow
    /// calls `dismissHandoffSheet` and *then*, ~half a second later, tries to
    /// surface an apply-failure alert. During that window the confirm sheet is
    /// still animating out, so a bare `present(_:animated:)` races the dismissal
    /// and UIKit silently drops it — the user saw neither the saved data nor an
    /// error. If a transition is in flight, chain off its completion; otherwise
    /// present immediately.
    @MainActor
    private func presentAfterAnyDismissal(on presenter: UIViewController, _ body: @escaping () -> Void) {
        if let coordinator = presenter.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in body() }
        } else {
            body()
        }
    }

    /// The handoff JSON envelope the extension writes: a `payload` object plus a
    /// `stampedBy` marker. LinkedIn/Rice payloads hold one profile directly;
    /// TLS payloads hold `{ source, sourceUrl, profiles: [...] }`.
    private struct HandoffEnvelope: Decodable {
        private let payload: BrowserImportPayload
        var profiles: [LinkedInProfile] { payload.profiles }
        var importError: String? { payload.importError }
    }

    /// Reads `pending-handoff.json` from the App Group container, deletes it (so
    /// the payload is never replayed), and returns the RAW bytes for decoding.
    /// Returns nil on any failure (a receiver, not production error handling —
    /// failures are logged).
    private func readAndClearHandoffPayload() -> Data? {
        Self.handoffLog.notice("read: resolving App Group", ["id": Self.handoffAppGroupID])
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Self.handoffAppGroupID) else {
            Self.handoffLog.error("read: App Group container unavailable", ["id": Self.handoffAppGroupID])
            return nil
        }

        let fileURL = container.appendingPathComponent(Self.handoffFilename)
        Self.handoffLog.notice("read: looking for parked handoff", ["path": fileURL.path])

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            // Not an error: a Chrome/Brave-initiated wake parks nothing (its
            // payload arrives over the localhost listener, before or after the
            // wake), and a duplicate Safari wake finds the file already
            // drained. A SAFARI handoff that logs this line IS a problem —
            // check the extension's "park: wrote" line and the App Group ids.
            Self.handoffLog.notice("read: nothing parked (Chrome-flow wake or already drained)", ["path": fileURL.path])
            return nil
        }

        do {
            // Cap the read: reject and clear an oversized file rather than
            // load it unbounded.
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if size > Self.handoffMaxBytes {
                try? FileManager.default.removeItem(at: fileURL)
                Self.handoffLog.error("read: handoff file too large; discarded", [
                    "bytes": size,
                    "maxBytes": Self.handoffMaxBytes,
                ])
                return nil
            }

            let data = try Data(contentsOf: fileURL)
            // Clear immediately so a re-open can't replay a stale handoff.
            try FileManager.default.removeItem(at: fileURL)
            return data
        } catch {
            Self.handoffLog.error("read: failed to read/clear handoff", error.logContext())
            return nil
        }
    }

}

#if DEBUG && targetEnvironment(macCatalyst)
// MARK: - Headless navigation benchmark (DEBUG only)

/// Deterministic navigation driver for detail-load profiling. Launch the app
/// with the `--nav-benchmark` argument or `GUESSWHO_NAV_BENCHMARK=1`
/// environment variable. Prefer the argument when recording with xctrace;
/// environment forwarding depends on the launcher. After startup it drives: contact A →
/// contact B → organization → event → phantom organization, replacing the
/// secondary column exactly as a list-row click does. A `nav_open` signpost
/// marker precedes each navigation so a Time Profiler + os_signpost trace can
/// slice per-navigation windows without any UI scripting. Compiled out of
/// Release builds entirely; without either explicit trigger it never runs.
extension GuessWhoSceneDelegate {
    private static let navBenchmarkLog = GuessWhoLog.logger("app.nav-benchmark")

    func startNavBenchmarkIfRequested(appDelegate: GuessWhoAppDelegate) {
        let process = ProcessInfo.processInfo
        let requested = process.arguments.contains("--nav-benchmark")
            || process.environment["GUESSWHO_NAV_BENCHMARK"] == "1"
        guard requested else { return }
        guard navBenchmarkTask == nil else { return }
        Self.navBenchmarkLog.notice("nav benchmark armed; waiting for startup caches")
        navBenchmarkTask = Task { @MainActor [weak self] in
            do {
                try await self?.runNavBenchmark(appDelegate: appDelegate)
            } catch {
                Self.navBenchmarkLog.notice("nav benchmark cancelled")
                DetailLoadSignpost.event("nav_benchmark_aborted", "cancelled")
            }
        }
    }

    @MainActor
    private func runNavBenchmark(appDelegate: GuessWhoAppDelegate) async throws {
        let repository = appDelegate.contactsRepository
        let clock = ContinuousClock()
        // Overall budget includes the settling interval; a cache that becomes
        // ready at the deadline is intentionally an incomplete measurement.
        // The background attendee-index warm-up has exceeded 90 seconds in
        // measured Debug runs with a large calendar. Allow that work to finish
        // before measuring navigation while retaining a finite overall bound.
        let deadline = clock.now.advanced(by: .seconds(180))
        let waitID = DetailLoadSignpost.begin("nav_wait_for_startup")
        var waitEnded = false
        defer {
            if !waitEnded {
                DetailLoadSignpost.end("nav_wait_for_startup", waitID, "cancelled")
            }
        }
        // Wait for all three independent launch tasks, then require two seconds
        // of observed settled repositories. This is a cache-readiness boundary, not
        // a claim that every background subsystem in the process is idle.
        var readySince: ContinuousClock.Instant?
        while true {
            try Task.checkCancellation()
            let contacts = appDelegate.benchmarkContactsLoadStatus
            let events = appDelegate.benchmarkEventsLoadStatus
            let attendees = appDelegate.benchmarkAttendeeLoadStatus
            if let contacts, let events, let attendees {
                // Launch reads can legitimately be superseded by a watcher.
                // Judge the winning repository publication, not the original
                // caller's outcome. An empty successful cache is still ready.
                let contactsSucceeded: Bool?
                switch repository.lastReloadOutcome {
                case .published: contactsSucceeded = true
                case .failed: contactsSucceeded = false
                case .superseded, nil: contactsSucceeded = nil
                }
                let eventsSucceeded = appDelegate.eventsRepository.benchmarkLoadSucceeded
                let settled = !repository.isLoading && !appDelegate.eventsRepository.isLoading
                let attendeeLoadFinished = attendees == "ready" || attendees == "skipped"
                if !attendeeLoadFinished || (settled && (contactsSucceeded == false || eventsSucceeded == false)) {
                    let reason = "contacts=\(String(describing: contactsSucceeded)) events=\(String(describing: eventsSucceeded)) attendees=\(attendees)"
                    DetailLoadSignpost.end("nav_wait_for_startup", waitID, reason)
                    waitEnded = true
                    Self.navBenchmarkLog.error("nav benchmark aborted: startup cache unavailable", [
                        "launchContacts": contacts, "launchEvents": events, "attendees": attendees,
                        "winningContactsSucceeded": "\(String(describing: contactsSucceeded))",
                        "winningEventsSucceeded": "\(String(describing: eventsSucceeded))"
                    ])
                    DetailLoadSignpost.event("nav_benchmark_aborted", reason)
                    return
                }
                if settled && contactsSucceeded == true && eventsSucceeded == true {
                    if readySince == nil { readySince = clock.now }
                    if let readySince, readySince.duration(to: clock.now) >= .seconds(2) { break }
                } else {
                    readySince = nil
                }
            }
            guard clock.now < deadline else {
                DetailLoadSignpost.end("nav_wait_for_startup", waitID, "timeout")
                waitEnded = true
                Self.navBenchmarkLog.error("nav benchmark aborted: startup cache wait timed out")
                DetailLoadSignpost.event("nav_benchmark_aborted", "startup-timeout")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        // A skipped attendee warm-up permits contact-only profiling, but must
        // remain visible in the trace so it is not compared to a full-data run.
        let readiness = "contacts=\(repository.contacts.count) events=\(appDelegate.eventsRepository.events.count) attendees=\(appDelegate.benchmarkAttendeeLoadStatus ?? "unknown")"
        DetailLoadSignpost.end("nav_wait_for_startup", waitID, readiness)
        waitEnded = true
        Self.navBenchmarkLog.notice("nav benchmark: startup caches ready", [
            "contacts": "\(repository.contacts.count)",
            "events": "\(appDelegate.eventsRepository.events.count)",
            "attendees": appDelegate.benchmarkAttendeeLoadStatus ?? "unknown"
        ])
        // Deterministic picks: alphabetical people WITH an email address, so
        // the recent-events attendee scan — the suspected hot path — actually
        // runs (it early-returns for a contact with no email and no street).
        let people = repository.contacts
            .filter { $0.contactType == .person && !$0.emailAddresses.isEmpty }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        guard people.count >= 2 else {
            Self.navBenchmarkLog.error("nav benchmark: need ≥2 people with emails; aborting")
            DetailLoadSignpost.event("nav_benchmark_aborted", "insufficient-contacts")
            return
        }

        Self.navBenchmarkLog.notice("nav benchmark: opening contact A")
        DetailLoadSignpost.event("nav_open", "contact-A")
        showContactDetail(contact: people[0], appDelegate: appDelegate)
        try await Task.sleep(for: .seconds(8))

        Self.navBenchmarkLog.notice("nav benchmark: opening contact B")
        DetailLoadSignpost.event("nav_open", "contact-B")
        showContactDetail(contact: people[1], appDelegate: appDelegate)
        try await Task.sleep(for: .seconds(8))

        // Organization card — same ContactDetailView, org-specific sections
        // (associated contacts + departments scans).
        let organizations = repository.contacts
            .filter { $0.contactType == .organization }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        if let organization = organizations.first {
            Self.navBenchmarkLog.notice("nav benchmark: opening organization")
            DetailLoadSignpost.event("nav_open", "organization")
            showContactDetail(contact: organization, appDelegate: appDelegate)
            try await Task.sleep(for: .seconds(6))
        }

        // Event detail — prefer an event with attendees so invitee matching
        // renders. (Opening an EventKit-only row adopts a sidecar, exactly as
        // a user open does.)
        let eventsRepository = appDelegate.eventsRepository
        let events = eventsRepository.events
        if let event = events.last(where: { !$0.attendees.isEmpty }) ?? events.last {
            Self.navBenchmarkLog.notice("nav benchmark: opening event")
            DetailLoadSignpost.event("nav_open", "event")
            showEventDetail(
                eventUUID: event.id.uuidString,
                eventKitID: event.eventKitID,
                appDelegate: appDelegate
            )
            try await Task.sleep(for: .seconds(6))
        }

        // Phantom organization — no async loads of its own; the control case.
        if let phantom = repository.phantomOrganizations.first {
            Self.navBenchmarkLog.notice("nav benchmark: opening phantom organization")
            DetailLoadSignpost.event("nav_open", "phantom-org")
            showPhantomOrganizationDetail(phantom: phantom, appDelegate: appDelegate)
            try await Task.sleep(for: .seconds(5))
        }

        Self.navBenchmarkLog.notice("nav benchmark: complete")
        DetailLoadSignpost.event("nav_benchmark_complete")
    }
}
#endif

#if !targetEnvironment(macCatalyst)
extension GuessWhoSceneDelegate: UITabBarControllerDelegate {
    /// Depth-first search for the first `UITabBarController` reachable from
    /// `viewController`, following both presented and child view controllers.
    private static func firstTabBarController(in viewController: UIViewController) -> UITabBarController? {
        if let tabs = viewController as? UITabBarController { return tabs }
        if let presented = viewController.presentedViewController,
           let tabs = firstTabBarController(in: presented) {
            return tabs
        }
        for child in viewController.children {
            if let tabs = firstTabBarController(in: child) { return tabs }
        }
        return nil
    }

    func tabBarController(
        _ tabBarController: UITabBarController,
        shouldSelect viewController: UIViewController
    ) -> Bool {
        guard tabBarController.selectedViewController === viewController else {
            return true
        }

        scrollReselectedTabToTop(viewController)
        return false
    }

    /// Record the newly-selected tab as the restore section. Switching tabs
    /// shows that tab's own nav stack (its list at the root after a fresh
    /// switch), so the selected record is cleared — restore lands on the list.
    func tabBarController(
        _ tabBarController: UITabBarController,
        didSelect viewController: UIViewController
    ) {
        guard let section = Self.section(forTabIndex: tabBarController.selectedIndex) else { return }
        noteSectionShown(section)
    }

    private func scrollReselectedTabToTop(_ viewController: UIViewController) {
        guard let navigationController = viewController as? UINavigationController else {
            (viewController as? ScrollsToTop)?.scrollToTop(animated: true)
            return
        }

        guard let root = navigationController.viewControllers.first else { return }
        guard let scrollsToTop = root as? ScrollsToTop else { return }

        if navigationController.topViewController === root {
            scrollsToTop.scrollToTop(animated: true)
            return
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            scrollsToTop.scrollToTop(animated: true)
        }
        navigationController.popToRootViewController(animated: true)
        CATransaction.commit()
    }
}
#endif

// MARK: - Nav-stack selection tracking (both shells)

extension GuessWhoSceneDelegate: UINavigationControllerDelegate {
    /// After every push/pop on a detail nav, set the restore selection to
    /// whatever is now on top: a hosted detail carries its stamped
    /// `RestorationState.Selection`; a list root / placeholder carries none, so
    /// the selection is CLEARED. This keeps "restore what I'm looking at"
    /// accurate when the user backs out of a detail — without it, a contact the
    /// user popped away from would still be restored next launch.
    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        syncSelectionToTop(viewController)
    }
}

/// One-slot box carrying the identity of the contact a pre-filled new-contact
/// editor (LinkedIn import, Mail recipient) just created, from its save
/// closure to its `onDone` — the two run at different moments (the save
/// itself, then the dismissal), so the value can't simply be returned.
@MainActor
private final class CreatedContactIDBox {
    var id: ContactID?
}

/// One-slot box carrying a wake's sheet to its own close buttons. The sheet
/// view is built before `presentHandoffSheet` creates the controller that
/// hosts it, so the controller is filled in after the call returns.
@MainActor
private final class HandoffSheetBox {
    weak var sheet: UIViewController?
}

/// Hosts a wake's sheet (`presentHandoffSheet`) and reports each finished
/// dismissal that could uncover a sheet waiting to close
/// (`dismissHandoffSheet`): its own, and that of anything presented over it.
private final class HandoffSheetHostingController<Content: View>: UIHostingController<Content> {
    var onDismissal: (() -> Void)?

    /// This sheet has left the screen, so a sheet it covered may be uncovered.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDismissal?()
    }

    /// UIKit asks the presenting controller to dismiss what it presented, so
    /// this also runs when an alert or another sheet over this one closes,
    /// including one that closes itself. That covers the presentations that
    /// aren't wake sheets, such as the wake failure alerts.
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        let onDismissal = self.onDismissal
        super.dismiss(animated: flag) {
            completion?()
            onDismissal?()
        }
    }
}

/// Reference box so a value-type `RestorationState.Selection` can ride along as
/// an Objective-C associated object (which requires a class instance).
private final class RestorationSelectionBox {
    let selection: RestorationState.Selection
    init(_ selection: RestorationState.Selection) { self.selection = selection }
}

private final class ShownContactIDsBox {
    let ids: [ContactID]
    init(_ ids: [ContactID]) { self.ids = ids }
}

private extension UIViewController {
    private static var gwRestorationSelectionKey: UInt8 = 0
    private static var gwShownContactIDsKey: UInt8 = 0
    private static var gwContactEditorKey: UInt8 = 0

    /// The handle a hosted `ContactDetailView` on the Catalyst secondary
    /// column reports its editor through, so the scene can ask before
    /// replacing the column (`unsavedContactEditor()`). A phantom-organization
    /// page has one too: it becomes the organization's card in place. Nil for
    /// anything else.
    var gwContactEditor: ContactEditorHandle? {
        get { objc_getAssociatedObject(self, &Self.gwContactEditorKey) as? ContactEditorHandle }
        set {
            objc_setAssociatedObject(self, &Self.gwContactEditorKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    /// The contact records this view controller shows: one for a hosted
    /// `ContactDetailView`, several for a `ContactDetailStackView`, none for
    /// anything else. Stamped on the Catalyst secondary column's hostings so a
    /// list-row delete can tell whether the column still shows the record
    /// (`retireDetail(ifShowing:tab:appDelegate:)`), and on the iPhone and
    /// iPad pushes too, so a "+" record is never deleted while a card in any
    /// window shows it (`anyWindowShows`). Distinct from
    /// `gwRestorationSelection`, which names at most ONE restorable record and
    /// is deliberately nil for a stack.
    var gwShownContactIDs: [ContactID] {
        get {
            (objc_getAssociatedObject(self, &Self.gwShownContactIDsKey)
                as? ShownContactIDsBox)?.ids ?? []
        }
        set {
            objc_setAssociatedObject(
                self,
                &Self.gwShownContactIDsKey,
                newValue.isEmpty ? nil : ShownContactIDsBox(newValue),
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

    /// The restoration selection this view controller represents, if it hosts a
    /// contact/event detail. Stamped when the detail is pushed/replaced so the
    /// nav delegate can recompute the scene's selection from the top VC after a
    /// pop. Nil on list roots and placeholders (→ clears the selection).
    var gwRestorationSelection: RestorationState.Selection? {
        get {
            (objc_getAssociatedObject(self, &Self.gwRestorationSelectionKey)
                as? RestorationSelectionBox)?.selection
        }
        set {
            objc_setAssociatedObject(
                self,
                &Self.gwRestorationSelectionKey,
                newValue.map(RestorationSelectionBox.init),
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }
}
