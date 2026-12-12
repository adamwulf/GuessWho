import Foundation
import GuessWhoSync

/// What a related list is about, and what each of its rows opens: clicking a
/// row makes that row's target the new focus. See `plans/related-list-pane.md`.
enum RelatedFocus: Hashable, Sendable {
    case contact(ContactID)
    case department(DepartmentReference)
    case group(ContactGroup)

    /// This focus after `organizationID`'s department `old` was renamed to
    /// `new`, or nil when the rename is about some other department. Names
    /// match trimmed and case-insensitively, as department membership does.
    /// A department is known only by its name, so without this a list
    /// focused on it would go on looking for the old name and find no one.
    ///
    /// `isSameOrganization` compares the focus's organization token with
    /// the rename's. Two tokens for one record can differ (one taken before
    /// the record got its GuessWho ID), so a caller with a repository should
    /// compare the records they resolve to. The renamed focus keeps its own
    /// token.
    func renamingDepartment(
        in organizationID: ContactID,
        from old: String,
        to new: String,
        isSameOrganization: (ContactID, ContactID) -> Bool = { $0 == $1 }
    ) -> RelatedFocus? {
        guard case .department(let ref) = self, isSameOrganization(ref.organizationID, organizationID) else {
            return nil
        }
        let normalized = { (name: String) in name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let newName = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, normalized(ref.department) == normalized(old) else { return nil }
        return .department(DepartmentReference(organizationID: ref.organizationID, department: newName))
    }
}

/// One sub-list of a related list, in display order (`rawValue`). Every kind
/// but `focus` has a section header.
enum RelatedSectionKind: Int, Hashable, Sendable {
    case focus
    case organization
    case departments
    case people
    case members
    case relatedPeople
    case linkedContacts
    case linkedOrganizations
    case groups

    /// The section header, or nil for the focus row's section, which has none.
    var title: String? {
        switch self {
        case .focus: nil
        case .organization: "Organization"
        case .departments: "Departments"
        case .people: "People"
        case .members: "Members"
        case .relatedPeople: "Related People"
        case .linkedContacts: "Linked Contacts"
        case .linkedOrganizations: "Linked Organizations"
        case .groups: "Groups"
        }
    }
}

/// One row of a related list.
struct RelatedRow: Hashable, Sendable {
    /// Row identity: a record appears at most once per section but can appear
    /// in several sections, so the section is part of it. Unique across one
    /// list, as the table's diffable snapshot requires.
    struct ID: Hashable, Sendable {
        let section: RelatedSectionKind
        let target: RelatedFocus
    }

    let section: RelatedSectionKind
    let target: RelatedFocus
    var title: String
    var caption: String
    /// The record a contact row draws its avatar and name from. Nil for
    /// department and group rows, and for a focus whose record is gone.
    var contact: Contact?

    var id: ID { ID(section: section, target: target) }
}

struct RelatedSection: Hashable, Sendable {
    let kind: RelatedSectionKind
    var rows: [RelatedRow]
}

/// The relationships of one focus, as `RelatedListLoader` gathers them from the
/// repository. Only the fields that apply to the focus's kind are filled in.
struct RelatedListInput {
    /// A related-name field: `label` is already in the user's language.
    struct Relation {
        let contact: Contact
        let label: String
    }

    /// One other participant of a contact link, with that link's note.
    struct LinkedParticipant {
        let contact: Contact
        let note: String
    }

    var focus: RelatedFocus
    /// The focus's own record for a `.contact` focus; nil when it is gone.
    var focusContact: Contact?
    /// The live group for a `.group` focus: the focus's own value until the
    /// loader checks it against the group cache, which can find it renamed,
    /// or gone (nil).
    var focusGroup: ContactGroup?
    /// A person's organization (from their company field), or a department's
    /// organization.
    var organization: Contact?
    /// A person's own department in `organization`, as typed.
    var personDepartment: String = ""
    /// An organization's departments.
    var departments: [String] = []
    /// An organization's people, or a department's.
    var people: [Contact] = []
    /// A group's members.
    var members: [Contact] = []
    /// People the focus names in its related-name fields.
    var relations: [Relation] = []
    /// People who name the focus in their related-name fields.
    var referencedBy: [Relation] = []
    var linked: [LinkedParticipant] = []
    var groups: [ContactGroup] = []

    init(focus: RelatedFocus, focusContact: Contact?) {
        self.focus = focus
        self.focusContact = focusContact
        if case .group(let group) = focus {
            focusGroup = group
        }
    }

    /// Whether the focus still names something: a contact or group focus
    /// that is gone shows "Unavailable" and has nothing related.
    var focusResolves: Bool {
        switch focus {
        case .contact: focusContact != nil
        case .group: focusGroup != nil
        case .department: true
        }
    }

    /// This input with `previous`'s slow reads (links, groups, a group's
    /// members) when `previous` was for the same focus and the focus still
    /// resolves. A reload shows what the contact cache answers at once
    /// without first dropping the sections that are still being read; the
    /// new reads replace these when they land. A focus that is gone keeps
    /// none: its old links and groups would otherwise stay on screen, since
    /// there is nothing left to read them again for.
    func keepingSlowReads(of previous: RelatedListInput?) -> RelatedListInput {
        guard let previous, previous.focus == focus, focusResolves else { return self }
        var input = self
        input.linked = previous.linked
        input.groups = previous.groups
        input.members = previous.members
        return input
    }
}

/// Arranges a focus's relationships into the related list's sections: the
/// focus row first, then one section per relationship kind in a fixed order,
/// with empty sections left out. The focus record is never a row of its own
/// list, and a record appears at most once per section.
enum RelatedList {
    static func sections(for input: RelatedListInput) -> [RelatedSection] {
        var builder = Builder(focus: input.focus)
        builder.add(focusRow(for: input))
        // Nothing is related to a record that is gone.
        guard input.focusResolves else { return builder.sections }

        switch input.focus {
        case .contact(let focusID):
            addOrganization(of: input, to: &builder)
            for department in input.departments {
                builder.addDepartment(department, of: focusID, in: .departments)
            }
            for person in sortedByName(input.people) {
                builder.addContact(person, in: .people)
            }
            addRelations(of: input, to: &builder)
            for participant in input.linked {
                let section: RelatedSectionKind = participant.contact.contactType == .organization
                    ? .linkedOrganizations : .linkedContacts
                builder.addContact(participant.contact, in: section, caption: firstLine(of: participant.note))
            }
            for group in input.groups {
                builder.add(RelatedRow(
                    section: .groups, target: .group(group), title: groupTitle(group), caption: ""
                ))
            }

        case .department:
            if let organization = input.organization {
                builder.addContact(organization, in: .organization)
            }
            for person in sortedByName(input.people) {
                builder.addContact(person, in: .people)
            }

        case .group:
            for member in sortedByName(input.members) {
                builder.addContact(member, in: .members)
            }
        }
        return builder.sections
    }

    /// Whether a `.contactsRepositoryDidReload` with this `userInfo` can
    /// change a related list. The repository marks a presentation-only post
    /// with both `contactDataChanged` and `mailContactProjectionChanged`
    /// false: a sort or filter change, a timestamp stamp (every card open
    /// writes one), a folder change. None of those touches a record, a link,
    /// or a group, and a load reads every link on disk and walks the
    /// Contacts groups, so such a post is skipped. A group create, rename,
    /// or delete posts `contactDataChanged: false` but leaves
    /// `mailContactProjectionChanged` true, so it still reloads. A missing
    /// flag counts as a change.
    static func reloadMatters(_ userInfo: [AnyHashable: Any]?) -> Bool {
        func flag(_ key: String) -> Bool {
            guard let value = userInfo?[key] else { return true }
            return (value as? Bool) ?? true
        }
        return flag(ContactsRepositoryDidReloadKey.contactDataChanged)
            || flag(ContactsRepositoryDidReloadKey.mailContactProjectionChanged)
    }

    /// The caption a contact row gets when its section has nothing more
    /// specific to say: a person's job title and company, as in the People
    /// list; nothing for an organization.
    static func defaultCaption(for contact: Contact) -> String {
        guard contact.contactType == .person else { return "" }
        let title = contact.jobTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let company = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        return [title, company].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: - Sections

    private static func focusRow(for input: RelatedListInput) -> RelatedRow {
        switch input.focus {
        case .contact:
            guard let contact = input.focusContact else {
                return RelatedRow(section: .focus, target: input.focus, title: "Unavailable", caption: "")
            }
            let caption = contact.contactType == .organization ? "Organization" : defaultCaption(for: contact)
            return RelatedRow(
                section: .focus, target: input.focus, title: contact.displayName, caption: caption, contact: contact
            )
        case .department(let ref):
            return RelatedRow(
                section: .focus,
                target: input.focus,
                title: departmentTitle(ref.department),
                caption: input.organization?.displayName ?? ""
            )
        case .group:
            // The live group: a rename shows its new name, and the row opens
            // the group as it is now.
            guard let group = input.focusGroup else {
                return RelatedRow(section: .focus, target: input.focus, title: "Unavailable", caption: "Group")
            }
            return RelatedRow(section: .focus, target: .group(group), title: groupTitle(group), caption: "Group")
        }
    }

    /// A person's organization, then their own department in it. The
    /// department is only reachable through an organization record, so a
    /// person whose company has no record shows neither.
    private static func addOrganization(of input: RelatedListInput, to builder: inout Builder) {
        guard let organization = input.organization else { return }
        builder.addContact(organization, in: .organization)
        builder.addDepartment(input.personDepartment, of: organization.contactID, in: .organization)
    }

    /// Outbound related names first, then inbound ones. A person named in
    /// both directions (or twice) is one row whose caption joins the labels.
    private static func addRelations(of input: RelatedListInput, to builder: inout Builder) {
        let outbound = input.relations.map { ($0.contact, $0.label) }
        let inbound = input.referencedBy.map { ($0.contact, "their \($0.label)") }
        for (contact, caption) in outbound + inbound {
            builder.addContact(contact, in: .relatedPeople, caption: caption, mergingCaptions: true)
        }
    }

    // MARK: - Text

    private static func departmentTitle(_ department: String) -> String {
        let name = department.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Department" : name
    }

    private static func groupTitle(_ group: ContactGroup) -> String {
        let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Group" : name
    }

    /// The first non-blank line of a link note, trimmed; "" for a blank note.
    private static func firstLine(of note: String) -> String {
        note.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    private static func sortedByName(_ contacts: [Contact]) -> [Contact] {
        contacts.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    // MARK: - Builder

    /// Collects rows per section, keeping the first row for each target and
    /// dropping the focus record. Sections come out in `RelatedSectionKind`
    /// order, empty ones left out.
    private struct Builder {
        let focus: RelatedFocus
        private var rowsBySection: [RelatedSectionKind: [RelatedRow]] = [:]
        private var indexByID: [RelatedRow.ID: Int] = [:]
        /// The captions given for each contact row so far, in order. A row
        /// with none shows its default caption.
        private var givenCaptions: [RelatedRow.ID: [String]] = [:]

        init(focus: RelatedFocus) {
            self.focus = focus
        }

        var sections: [RelatedSection] {
            rowsBySection
                .filter { !$0.value.isEmpty }
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { RelatedSection(kind: $0.key, rows: $0.value) }
        }

        mutating func add(_ row: RelatedRow) {
            guard row.section == .focus || row.target != focus else { return }
            guard indexByID[row.id] == nil else { return }
            indexByID[row.id] = rowsBySection[row.section, default: []].count
            rowsBySection[row.section, default: []].append(row)
        }

        /// A contact row. A blank `caption` leaves the default one. A repeat
        /// of a record already in `section` adds no row: with
        /// `mergingCaptions` its caption joins the row's captions; otherwise it
        /// sets the caption only when the row has none of its own yet.
        mutating func addContact(
            _ contact: Contact,
            in section: RelatedSectionKind,
            caption: String = "",
            mergingCaptions: Bool = false
        ) {
            let target = RelatedFocus.contact(contact.contactID)
            guard target != focus else { return }
            let id = RelatedRow.ID(section: section, target: target)
            if indexByID[id] == nil {
                add(RelatedRow(
                    section: section,
                    target: target,
                    title: contact.displayName,
                    caption: RelatedList.defaultCaption(for: contact),
                    contact: contact
                ))
            }
            guard !caption.isEmpty, let index = indexByID[id] else { return }
            var captions = givenCaptions[id, default: []]
            if mergingCaptions {
                guard !captions.contains(caption) else { return }
                captions.append(caption)
            } else {
                guard captions.isEmpty else { return }
                captions = [caption]
            }
            givenCaptions[id] = captions
            rowsBySection[section]![index].caption = captions.joined(separator: ", ")
        }

        /// A department row under `organizationID`; a blank name adds nothing.
        mutating func addDepartment(_ department: String, of organizationID: ContactID, in section: RelatedSectionKind) {
            let name = department.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            let ref = DepartmentReference(organizationID: organizationID, department: name)
            add(RelatedRow(section: section, target: .department(ref), title: name, caption: ""))
        }
    }
}
