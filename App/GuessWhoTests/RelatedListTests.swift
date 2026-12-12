import Foundation
import Testing
import GuessWhoSync
@testable import GuessWho

/// The pure part of the middle pane's related list: which sections a focus
/// gets, in what order, and which rows each holds. Decided without UIKit or a
/// repository — the loader gathers the relationships, `RelatedList` arranges
/// them.
@Suite("Related list")
struct RelatedListTests {
    // MARK: - Fixtures

    /// A person with its own GuessWho identity, so every fixture has a
    /// distinct `ContactID` (the public `Contact` init leaves `localID` blank).
    private func person(
        _ given: String,
        _ family: String = "",
        jobTitle: String = "",
        company: String = "",
        department: String = ""
    ) -> Contact {
        Contact(
            givenName: given,
            familyName: family,
            jobTitle: jobTitle,
            departmentName: department,
            organizationName: company,
            urlAddresses: [Self.identity()]
        )
    }

    private func organization(_ name: String) -> Contact {
        Contact(
            contactType: .organization,
            organizationName: name,
            urlAddresses: [Self.identity()]
        )
    }

    private static func identity() -> LabeledValue {
        LabeledValue(label: "GuessWho", value: "guesswho://contact/\(UUID().uuidString.lowercased())")
    }

    private func kinds(_ sections: [RelatedSection]) -> [RelatedSectionKind] {
        sections.map(\.kind)
    }

    private func titles(_ section: RelatedSection?) -> [String] {
        section?.rows.map(\.title) ?? []
    }

    private func section(_ kind: RelatedSectionKind, in sections: [RelatedSection]) -> RelatedSection? {
        sections.first { $0.kind == kind }
    }

    // MARK: - Focus row

    @Test
    func theFocusRowLeadsInASectionWithNoTitle() {
        let ada = person("Ada", "Lovelace", jobTitle: "Mathematician", company: "Analytical Engine")
        let sections = RelatedList.sections(for: RelatedListInput(
            focus: .contact(ada.contactID), focusContact: ada
        ))

        #expect(kinds(sections) == [.focus])
        let focus = sections[0]
        #expect(focus.kind.title == nil)
        #expect(focus.rows.count == 1)
        #expect(focus.rows[0].target == .contact(ada.contactID))
        #expect(focus.rows[0].title == "Ada Lovelace")
        #expect(focus.rows[0].caption == "Mathematician, Analytical Engine")
        #expect(focus.rows[0].contact == ada)
    }

    @Test
    func anOrganizationFocusIsCaptionedOrganization() {
        let rice = organization("Rice University")
        let sections = RelatedList.sections(for: RelatedListInput(
            focus: .contact(rice.contactID), focusContact: rice
        ))
        #expect(sections[0].rows[0].title == "Rice University")
        #expect(sections[0].rows[0].caption == "Organization")
    }

    @Test
    func aFocusWhoseRecordIsGoneReadsUnavailable() {
        let gone = person("Gone")
        let sections = RelatedList.sections(for: RelatedListInput(
            focus: .contact(gone.contactID), focusContact: nil
        ))
        #expect(kinds(sections) == [.focus])
        #expect(sections[0].rows[0].title == "Unavailable")
        #expect(sections[0].rows[0].contact == nil)
    }

    // MARK: - Sections and their order

    @Test
    func sectionTitlesNameEachSubList() {
        #expect(RelatedSectionKind.organization.title == "Organization")
        #expect(RelatedSectionKind.departments.title == "Departments")
        #expect(RelatedSectionKind.people.title == "People")
        #expect(RelatedSectionKind.members.title == "Members")
        #expect(RelatedSectionKind.relatedPeople.title == "Related People")
        #expect(RelatedSectionKind.linkedContacts.title == "Linked Contacts")
        #expect(RelatedSectionKind.linkedOrganizations.title == "Linked Organizations")
        #expect(RelatedSectionKind.groups.title == "Groups")
    }

    @Test
    func anOrganizationListsDepartmentsPeopleRelationsLinksThenGroups() {
        let rice = organization("Rice University")
        let ada = person("Ada", company: "Rice University", department: "Lilie")
        let partner = organization("Partner Co")
        let alan = person("Alan")
        let ben = person("Ben")
        let alumni = ContactGroup(localID: "g-alumni", name: "Alumni")

        var input = RelatedListInput(focus: .contact(rice.contactID), focusContact: rice)
        input.departments = ["Lilie", "MBA"]
        input.people = [ada]
        input.relations = [.init(contact: ben, label: "parent org")]
        input.linked = [.init(contact: alan, note: ""), .init(contact: partner, note: "")]
        input.groups = [alumni]

        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [
            .focus, .departments, .people, .relatedPeople, .linkedContacts, .linkedOrganizations, .groups,
        ])
        #expect(titles(section(.departments, in: sections)) == ["Lilie", "MBA"])
        #expect(section(.departments, in: sections)?.rows.map(\.target) == [
            .department(DepartmentReference(organizationID: rice.contactID, department: "Lilie")),
            .department(DepartmentReference(organizationID: rice.contactID, department: "MBA")),
        ])
        #expect(section(.groups, in: sections)?.rows.map(\.target) == [.group(alumni)])
        #expect(titles(section(.groups, in: sections)) == ["Alumni"])
    }

    @Test
    func emptySectionsAreHidden() {
        let rice = organization("Rice University")
        var input = RelatedListInput(focus: .contact(rice.contactID), focusContact: rice)
        input.departments = []
        input.people = [person("Ada", company: "Rice University")]
        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [.focus, .people])
    }

    @Test
    func aPersonShowsTheirOrganizationThenTheirDepartmentInIt() {
        let rice = organization("Rice University")
        let ada = person("Ada", company: "Rice University", department: " Lilie ")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.organization = rice
        input.personDepartment = ada.departmentName

        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [.focus, .organization])
        let rows = section(.organization, in: sections)?.rows ?? []
        #expect(rows.map(\.target) == [
            .contact(rice.contactID),
            .department(DepartmentReference(organizationID: rice.contactID, department: "Lilie")),
        ])
        #expect(rows.map(\.title) == ["Rice University", "Lilie"])
        #expect(rows[0].contact == rice)
        #expect(rows[1].contact == nil)
    }

    @Test
    func aDepartmentWithoutAnOrganizationRecordIsNotShown() {
        let ada = person("Ada", company: "Nowhere Inc", department: "Lilie")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.organization = nil
        input.personDepartment = ada.departmentName
        #expect(kinds(RelatedList.sections(for: input)) == [.focus])
    }

    // MARK: - Department and group focus

    @Test
    func aDepartmentShowsItsOrganizationThenItsPeople() {
        let rice = organization("Rice University")
        let zoe = person("Zoe", jobTitle: "Dean", company: "Rice University", department: "Lilie")
        let ada = person("Ada", company: "Rice University", department: "Lilie")
        let ref = DepartmentReference(organizationID: rice.contactID, department: "Lilie")
        var input = RelatedListInput(focus: .department(ref), focusContact: nil)
        input.organization = rice
        input.people = [zoe, ada]

        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [.focus, .organization, .people])
        #expect(sections[0].rows[0].target == .department(ref))
        #expect(sections[0].rows[0].title == "Lilie")
        #expect(sections[0].rows[0].caption == "Rice University")
        #expect(section(.organization, in: sections)?.rows.map(\.target) == [.contact(rice.contactID)])
        // Sorted by name, captioned like a People row.
        #expect(titles(section(.people, in: sections)) == ["Ada", "Zoe"])
        #expect(section(.people, in: sections)?.rows.last?.caption == "Dean, Rice University")
    }

    @Test
    func aGroupShowsItsMembersSortedByName() {
        let group = ContactGroup(localID: "g-1", name: "Book Club")
        var input = RelatedListInput(focus: .group(group), focusContact: nil)
        input.members = [person("Zoe"), organization("Acme"), person("Ada")]

        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [.focus, .members])
        #expect(sections[0].rows[0].title == "Book Club")
        #expect(sections[0].rows[0].caption == "Group")
        #expect(titles(section(.members, in: sections)) == ["Acme", "Ada", "Zoe"])
    }

    @Test
    func aRenamedGroupShowsItsLiveName() {
        let held = ContactGroup(localID: "g-1", name: "Book Club")
        let live = ContactGroup(localID: "g-1", name: "Reading Circle")
        var input = RelatedListInput(focus: .group(held), focusContact: nil)
        input.focusGroup = live

        let focusRow = RelatedList.sections(for: input)[0].rows[0]
        #expect(focusRow.title == "Reading Circle")
        #expect(focusRow.target == .group(live))
    }

    @Test
    func aDeletedGroupReadsUnavailableWithNoMembers() {
        let held = ContactGroup(localID: "g-1", name: "Book Club")
        var input = RelatedListInput(focus: .group(held), focusContact: nil)
        input.focusGroup = nil
        input.members = [person("Ada")]

        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [.focus])
        #expect(sections[0].rows[0].title == "Unavailable")
        #expect(sections[0].rows[0].caption == "Group")

        var previous = RelatedListInput(focus: .group(held), focusContact: nil)
        previous.members = [person("Zoe")]
        #expect(input.keepingSlowReads(of: previous).members.map(\.displayName) == ["Ada"])
        var gone = RelatedListInput(focus: .group(held), focusContact: nil)
        gone.focusGroup = nil
        #expect(gone.keepingSlowReads(of: previous).members.isEmpty)
    }

    @Test
    func anUnnamedGroupReadsGroup() {
        let group = ContactGroup(localID: "g-1", name: "")
        let sections = RelatedList.sections(for: RelatedListInput(focus: .group(group), focusContact: nil))
        #expect(sections[0].rows[0].title == "Group")
    }

    // MARK: - Duplicates and the focus record

    @Test
    func theFocusRecordNeverAppearsAsARow() {
        let ada = person("Ada")
        let alan = person("Alan")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.relations = [.init(contact: ada, label: "self")]
        input.referencedBy = [.init(contact: ada, label: "friend")]
        input.linked = [.init(contact: ada, note: ""), .init(contact: alan, note: "")]
        input.people = [ada]
        input.organization = ada

        let sections = RelatedList.sections(for: input)
        #expect(kinds(sections) == [.focus, .linkedContacts])
        #expect(titles(section(.linkedContacts, in: sections)) == ["Alan"])
    }

    @Test
    func aRecordAppearsOncePerSectionButCanRepeatAcrossSections() {
        let rice = organization("Rice University")
        let ada = person("Ada", company: "Rice University")
        var input = RelatedListInput(focus: .contact(rice.contactID), focusContact: rice)
        input.people = [ada, ada]
        input.linked = [.init(contact: ada, note: "first"), .init(contact: ada, note: "second")]

        let sections = RelatedList.sections(for: input)
        #expect(titles(section(.people, in: sections)) == ["Ada"])
        #expect(titles(section(.linkedContacts, in: sections)) == ["Ada"])

        // Every row identity is unique across the whole list: the table's
        // diffable snapshot traps on a repeated item.
        let ids = sections.flatMap(\.rows).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test
    func groupsAppearOnceEach() {
        let ada = person("Ada")
        let group = ContactGroup(localID: "g-1", name: "Book Club")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.groups = [group, group]
        #expect(titles(section(.groups, in: RelatedList.sections(for: input))) == ["Book Club"])
    }

    // MARK: - Captions

    @Test
    func relatedNamesAreCaptionedByTheirLabelAndInboundOnesReadInverse() {
        let ada = person("Ada")
        let mom = person("Mary")
        let kid = person("Kim")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.relations = [.init(contact: mom, label: "mother")]
        input.referencedBy = [.init(contact: kid, label: "mother")]

        let rows = section(.relatedPeople, in: RelatedList.sections(for: input))?.rows ?? []
        #expect(rows.map(\.title) == ["Mary", "Kim"])
        #expect(rows.map(\.caption) == ["mother", "their mother"])
    }

    @Test
    func aPersonNamedBothWaysIsOneRowWithBothLabels() {
        let ada = person("Ada")
        let sis = person("Sue")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.relations = [.init(contact: sis, label: "sister")]
        input.referencedBy = [.init(contact: sis, label: "sister"), .init(contact: sis, label: "sister")]

        let rows = section(.relatedPeople, in: RelatedList.sections(for: input))?.rows ?? []
        #expect(rows.count == 1)
        #expect(rows.first?.caption == "sister, their sister")
    }

    @Test
    func aLinkNoteCaptionsTheRowAndTheFirstNonEmptyNoteWins() {
        let ada = person("Ada")
        let alan = person("Alan", jobTitle: "Cryptographer")
        let ben = person("Ben", jobTitle: "Engineer")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.linked = [
            .init(contact: alan, note: "  "),
            .init(contact: alan, note: "Met at the\nconference"),
            .init(contact: alan, note: "later note"),
            .init(contact: ben, note: ""),
        ]

        let rows = section(.linkedContacts, in: RelatedList.sections(for: input))?.rows ?? []
        #expect(rows.map(\.title) == ["Alan", "Ben"])
        // Only the note's first line fits a caption.
        #expect(rows.first?.caption == "Met at the")
        // No note: the usual People-row caption.
        #expect(rows.last?.caption == "Engineer")
    }

    // MARK: - Slow reads kept across a reload

    @Test
    func aReloadKeepsTheLastLinksGroupsAndMembersOfTheSameFocus() {
        let ada = person("Ada")
        let alan = person("Alan")
        let group = ContactGroup(localID: "g-1", name: "Book Club")
        var previous = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        previous.linked = [.init(contact: alan, note: "met")]
        previous.groups = [group]
        previous.members = [alan]
        previous.people = [alan]

        var fresh = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        fresh.people = []
        let kept = fresh.keepingSlowReads(of: previous)

        #expect(kept.linked.map(\.contact) == [alan])
        #expect(kept.groups == [group])
        #expect(kept.members == [alan])
        // What the contact cache answers at once is the fresh read's.
        #expect(kept.people.isEmpty)
    }

    @Test
    func aDeletedFocusKeepsNoLinksOrGroupsFromBeforeItWent() {
        let ada = person("Ada")
        let alan = person("Alan")
        var previous = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        previous.linked = [.init(contact: alan, note: "")]
        previous.groups = [ContactGroup(localID: "g-1", name: "Book Club")]

        // Same focus id, but the record no longer resolves.
        let gone = RelatedListInput(focus: .contact(ada.contactID), focusContact: nil)
        let kept = gone.keepingSlowReads(of: previous)
        #expect(kept.linked.isEmpty)
        #expect(kept.groups.isEmpty)
        let sections = RelatedList.sections(for: kept)
        #expect(kinds(sections) == [.focus])
        #expect(sections[0].rows[0].title == "Unavailable")
    }

    @Test
    func aReloadForAnotherFocusKeepsNothing() {
        let ada = person("Ada")
        let alan = person("Alan")
        var previous = RelatedListInput(focus: .contact(alan.contactID), focusContact: alan)
        previous.groups = [ContactGroup(localID: "g-1", name: "Book Club")]

        let fresh = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        #expect(fresh.keepingSlowReads(of: previous).groups.isEmpty)
        #expect(fresh.keepingSlowReads(of: nil).groups.isEmpty)
    }

    // MARK: - Which reloads matter

    @Test
    func aPresentationOnlyReloadIsSkipped() {
        // A sort or filter change, or the "viewed" stamp every card open writes.
        let presentationOnly: [AnyHashable: Any] = [
            ContactsRepositoryDidReloadKey.contactDataChanged: false,
            ContactsRepositoryDidReloadKey.mailContactProjectionChanged: false,
        ]
        #expect(RelatedList.reloadMatters(presentationOnly) == false)
    }

    @Test
    func aReloadThatMayChangeRecordsOrGroupsMatters() {
        // Contact records changed.
        #expect(RelatedList.reloadMatters([
            ContactsRepositoryDidReloadKey.contactDataChanged: true,
            ContactsRepositoryDidReloadKey.mailContactProjectionChanged: false,
        ]))
        // A group was created, renamed, or deleted, or groups finished loading.
        #expect(RelatedList.reloadMatters([
            ContactsRepositoryDidReloadKey.contactDataChanged: false,
            ContactsRepositoryDidReloadKey.mailContactProjectionChanged: true,
        ]))
        // A post that says nothing must be taken to change everything.
        #expect(RelatedList.reloadMatters(nil))
        #expect(RelatedList.reloadMatters([:]))
    }

    // MARK: - Department rename

    @Test
    func aRenamedDepartmentFocusFollowsTheNewName() {
        let rice = organization("Rice University")
        let focus = RelatedFocus.department(DepartmentReference(organizationID: rice.contactID, department: "Lilie"))
        #expect(focus.renamingDepartment(in: rice.contactID, from: " lilie ", to: " Lilie Lab ")
            == .department(DepartmentReference(organizationID: rice.contactID, department: "Lilie Lab")))
    }

    @Test
    func aRenameElsewhereLeavesTheFocusAlone() {
        let rice = organization("Rice University")
        let other = organization("Other University")
        let department = RelatedFocus.department(DepartmentReference(organizationID: rice.contactID, department: "Lilie"))
        // Another department of the same organization.
        #expect(department.renamingDepartment(in: rice.contactID, from: "MBA", to: "Business") == nil)
        // The same name at another organization.
        #expect(department.renamingDepartment(in: other.contactID, from: "Lilie", to: "Lab") == nil)
        // A blank new name is never a rename.
        #expect(department.renamingDepartment(in: rice.contactID, from: "Lilie", to: "  ") == nil)
        // Only a department focus is renamed.
        #expect(RelatedFocus.contact(rice.contactID).renamingDepartment(in: rice.contactID, from: "Lilie", to: "Lab") == nil)
    }

    @Test
    func aRenameSentWithAnotherTokenForTheSameOrganizationStillApplies() {
        // The list may hold a token from before the organization got its
        // GuessWho ID while the rename names it by its current one; the
        // caller decides, through the repository, that both are one record.
        let held = organization("Rice University")
        let current = organization("Rice University")
        let focus = RelatedFocus.department(DepartmentReference(organizationID: held.contactID, department: "Lilie"))

        #expect(focus.renamingDepartment(in: current.contactID, from: "Lilie", to: "Lab") == nil)
        let renamed = focus.renamingDepartment(
            in: current.contactID, from: "Lilie", to: "Lab", isSameOrganization: { _, _ in true }
        )
        // The focus keeps the token it held.
        #expect(renamed == .department(DepartmentReference(organizationID: held.contactID, department: "Lab")))
    }

    @Test
    func linkedParticipantsSplitIntoContactsAndOrganizations() {
        let ada = person("Ada")
        let alan = person("Alan")
        let acme = organization("Acme")
        var input = RelatedListInput(focus: .contact(ada.contactID), focusContact: ada)
        input.linked = [.init(contact: acme, note: ""), .init(contact: alan, note: "")]

        let sections = RelatedList.sections(for: input)
        #expect(titles(section(.linkedContacts, in: sections)) == ["Alan"])
        #expect(titles(section(.linkedOrganizations, in: sections)) == ["Acme"])
        #expect(section(.linkedOrganizations, in: sections)?.rows.first?.caption == "")
    }
}
