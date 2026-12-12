# Plan: a related list in the middle pane (Catalyst)

## Status (2026-12-11)

BUILT on `agent/related-list-pane`, not merged; awaiting review and a hand
check on Catalyst. Catalyst only: the iPhone and iPad tab shell has no
middle pane.

### Verification so far

- `RelatedListTests` (18 tests, the section builder): passed under
  `swift test` in a throwaway SwiftPM package that compiles
  `RelatedList.swift` and `NavigationReferences.swift` as a `GuessWho` module.
  The hosted `GuessWhoTests` bundle could not run in the agent's sandbox: no
  signing account or profile there, and the bundle builds only for Catalyst.
- The app target compiles and links for Mac Catalyst
  (`CODE_SIGNING_ALLOWED=NO` plus sandbox-off flags). The build then stops at
  the nested "Build and Embed guesswho-cli" script, which hits the same
  sandbox limit.
- **Not yet seen running.** Hand check owed: a favorite person, organization,
  and department in the sidebar; drill into each kind of row; Back; the
  focus row's click; the People or Organizations sidebar row afterwards
  (it should mount the full list); an unsaved card edit when clicking a
  related row (it should ask first); Back with an unsaved card edit, both
  Keep Editing and Discard, from two stack levels (nothing should pop on
  Keep Editing), and no horizontal pan that pops; renaming a department
  from its members page while the middle pane is focused on it, also with
  the same department open in a second window; removing a link on a card
  while its owner is the middle pane's focus, in local storage mode;
  renaming and deleting a focused group from another window; deleting a
  focused contact; replacing the photo of a contact listed in the middle
  pane; and Back in the info pane from a department's members to its
  organization.

### Decisions locked (2026-12-11, Adam)

1. A click on a related row pushes onto the middle pane's stack; Back
   returns to the previous focus.
2. A department or group can be the focus. The info pane shows its members
   page.
3. "Related" is the table below. Linked events and places are left out.
4. A department favorite in the sidebar opens the related list too.
5. Each section has a header, and empty sections are hidden.

### Review round 1 (2026-12-11, reviewer `review-related-pane`)

All six findings fixed, one commit each:

1. **Back popped before asking about unsaved edits.** A pushed list's Back
   is now a gated `backAction`, and the middle column's interactive pop is
   off. Not covered: if the Mac shows the Back button's stack menu, picking
   an earlier list there pops before the question. The info pane still
   follows (it asks then), but Keep Editing can't undo the pop.
2. **A department renamed from its members page left the middle list on the
   old name.** Fixed; round 2 replaced this fix (see below).
3. **Link writes from a card didn't refresh the list in local storage
   mode.** `ContactLinksStore` posts `.contactLinksDidChange`. Link writes
   from the MCP tools go through `SyncService` and don't post it.
4. **An inferred organization row opened no card at a cached launch.** The
   sidebar selection carries the record it shows.
5. **Shared names.** The rule is documented under "What counts as related"
   (same as the card).
6. **Slow first paint and superseded loads.** Two-step loads, kept slow
   sections, debounce, and cancellation.

### Review round 2 (2026-12-11, reviewer `review-related-pane-2`)

All seven findings fixed, one commit each:

1. **The content-pan pop (Mac Catalyst 26) bypassed the Back gate.** It is
   off too.
2. **A deleted focus kept its last links and groups.** Carry-over needs a
   focus that still resolves, and a gone focus gets no sections.
3. **A rename reached only its own window, and organization tokens were
   compared exactly.** `ContactsRepository.renameDepartment` posts
   `.contactsRepositoryDepartmentDidRename` before its reload, so every
   window follows, and so does the MCP rename tool (this closes round 1's
   gap). Lists compare organizations by the record both tokens resolve to.
   The round-1 members-page callback and scene relay are gone.
4. **A group focus kept its old name and outlived a delete.** It is
   checked against the complete group cache: renamed groups show their live
   name; deleted ones read Unavailable, and their click shows the
   placeholder.
5. **A department focus lost the info pane's Back to the organization.**
   The info pane is the organization's card with the members pushed on it
   again, as a department favorite always opened.
6. **Every card open cost a link scan and a group walk, and cancelled loads
   still started their reads.** Presentation-only reloads are skipped
   (`RelatedList.reloadMatters`), and each slow read starts only if the load
   is still current.
7. **A replaced photo stayed stale in the list.** A records reload redraws
   every row that stays.

## What the user sees

Today, clicking a favorite person or organization in the sidebar puts the
whole People or Organizations list in the middle pane, with that record's row
selected, and puts the record's card in the info pane[^1].

After this change, the same click puts a **related list** in the middle pane:

- The person or organization is at the top, in its own highlighted row.
- Below it is one section per kind of relationship. Each section has a header
  (for example "People", "Departments", "Linked Contacts", "Groups"). A
  section with no rows is not shown.
- The info pane shows the same card as it does today.
- Clicking a row in the list moves the focus to that row's record. A new
  related list, with that record at the top, is pushed onto the middle pane's
  stack, and the info pane shows that record. The middle pane's Back button
  goes back to the previous focus and shows that focus in the info pane again.
- Clicking the focus row at the top shows its page in the info pane again. This
  is useful after a click inside the card has opened another page there.

The same applies to the sidebar's inferred organization rows (an organization
that is in the sidebar only because one of its departments is a favorite) and
to department favorites.

## What counts as related

Everything below is already on the record's card. The related list shows it
in one place, as navigation. No new data and no new storage.

| Focus | Section (in this order) | Source |
|---|---|---|
| Person | **Organization**: the organization named in the person's company field, then the person's department in it | `organizationContact(named:)`[^2] |
| Organization | **Departments** | `departments(in:)`[^3] |
| Organization | **People**: people whose company field names it | `contactsAssociated(with:)`[^3] |
| Person or organization | **Related People**: people it names in a related-name field, and people who name it there | the card's relation rows[^4], `contactsReferencing(contact:)`[^5] |
| Person or organization | **Linked Contacts**, **Linked Organizations**: every other participant of each link | `links(for:)` + `linkedContacts(of:for:)`[^6] |
| Person or organization | **Groups** it belongs to | `groups(containing:)`[^7] |
| Department | **Organization**, then **People** in the department | `contactsAssociated(with:inDepartment:)`[^3] |
| Group | **Members** | `members(ofGroup:)`[^7] |

Rules:

- The focus record never appears as a row in its own list.
- A record appears at most once per section. It can appear in two sections
  (for example in People and in Linked Contacts), because each section is a
  different relationship.
- In Related People, a person who is named in both directions gets one row. Its
  caption joins both labels, for example "sister, their sister".
- Linked events and places are not in the list. They are not people,
  organizations, departments, or groups, and they have no related list of
  their own.
- An organization named only in a company field, with no card of its own,
  is left out. It has no record to focus on.
- Names match the way the card matches them, so the two panes agree. A
  related name is only a name, so when two contacts share it: a name this
  record gives resolves to one of them (the card's `lookupByDisplayName`),
  and a contact who gives this record's name appears on each homonym's list
  (`contactsReferencing`). A company name shared by two organization cards
  resolves to the first, as on the card.

## Info pane per focus

| Focus | Info pane |
|---|---|
| Person or organization | the card (`ContactDetailView`), as today |
| Department | the department's members page[^8], pushed on its organization's card as a department favorite always opened it, so the info pane's Back returns to the organization |
| Group | the group's members page, the page the Groups section opens today[^9] |

## Design

- **`RelatedList`** (app target, pure). Takes the gathered relationships and
  returns the ordered, de-duplicated, non-empty sections. This is the part
  under test (`App/GuessWhoTests/RelatedListTests.swift`).
- **`RelatedListLoader`** (app target). Reads the relationships for one focus
  from `ContactsRepository` and hands them to `RelatedList`. The contact-cache
  reads are synchronous. The links and groups reads are async.
- **`RelatedListViewController`** (app target, UIKit). A plain table with
  section headers, the same row look as the other lists (avatar, name,
  caption, favorite star), and the highlighted focus row in a first section
  with no header. It reloads on `.contactsRepositoryDidReload` and
  `.contactsRepositoryGroupMembershipDidChange`. It only reports clicks; the
  scene delegate decides what each click does.
- **Scene delegate.** `showFavoriteChild` and `showOrganizationChild` mount a
  related list for people, organizations, and departments in place of the
  section list. A row click pushes a new related list onto the middle pane's
  nav and shows the row's page in the info pane, through the
  unsaved-edits check (`confirmingDiscard`). A related list is not a section
  list, so the middle pane no longer counts as showing the section: clicking
  the People or Organizations row in the sidebar then mounts the full list.

## Accepted limits

- **Restoration** comes back to the section list with the record selected,
  not to the related list. The related list is not stored.
- **Drill-ins inside the card** (for example a linked contact row on the card)
  still push onto the info pane's stack and leave the middle pane as it is.

[^1]: [A favorite child mounts the section list and the card](../App/GuessWho/GuessWhoSceneDelegate.swift:GuessWhoSceneDelegate.showFavoriteChild(_:in:split:appDelegate:))
[^2]: [Person's organization from the company field](../Sources/GuessWhoSync/ContactsRepository.swift:ContactsRepository.organizationContact(named:))
[^3]: [Departments and associated people](../Sources/GuessWhoSync/ContactsRepository.swift:ContactsRepository.departments(in:))
[^4]: [Relation rows on the card](../App/GuessWho/ContactDetailView.swift:ContactDetailView.infoRows(for:))
[^5]: [People who name this contact](../Sources/GuessWhoSync/ContactsRepository.swift:ContactsRepository.contactsReferencing(contact:))
[^6]: [Contact links and their participants](../Sources/GuessWhoSync/ContactsRepository.swift:ContactsRepository.linkedContacts(of:for:))
[^7]: [Group memberships and members](../Sources/GuessWhoSync/ContactsRepository.swift:ContactsRepository.groups(containing:))
[^8]: [Department members page](../App/GuessWho/DepartmentMembersListViewController.swift:DepartmentMembersListViewController)
[^9]: [Group members page in the info pane](../App/GuessWho/GuessWhoSceneDelegate.swift:GuessWhoSceneDelegate.showGroupMembers(scope:appDelegate:))
