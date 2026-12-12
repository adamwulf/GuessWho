import Contacts
import Foundation
import GuessWhoSync

/// Reads one focus's relationships from the repository for `RelatedList`,
/// which arranges them into the related list's sections. The sources are the
/// ones the record's card already shows (see `plans/related-list-pane.md`);
/// nothing here writes or mints identity.
///
/// A load is two steps, so the list can show at once what it can: the
/// contact-cache reads (`immediateInput`), then the slow ones, which read
/// the links on disk and walk the Contacts groups (`completedInput`).
@MainActor
struct RelatedListLoader {
    let repository: ContactsRepository

    /// Everything the in-memory contact cache answers: the focus row and,
    /// for a contact or a department, every section but links and groups.
    ///
    /// `opening` is the record the list was opened with, for a contact focus.
    /// It stands in for the record only while the contacts are still the
    /// launch cache's rows, which `contact(id:)` doesn't read; the list
    /// reloads when the full fetch lands. After that, a record that is gone
    /// reads "Unavailable".
    func immediateInput(for focus: RelatedFocus, opening: Contact?) -> RelatedListInput {
        switch focus {
        case .contact(let id):
            let provisional = repository.isShowingProvisionalContacts ? opening : nil
            guard let contact = repository.contact(id: id) ?? provisional else {
                return RelatedListInput(focus: focus, focusContact: nil)
            }
            return immediateInput(for: contact)

        case .department(let ref):
            var input = RelatedListInput(focus: focus, focusContact: nil)
            if let organization = repository.contact(id: ref.organizationID) {
                input.organization = organization
                input.people = repository.contactsAssociated(with: organization, inDepartment: ref.department)
            }
            return input

        case .group(let held):
            // A group value is a snapshot: check it against the group cache,
            // which knows a rename or a delete. Until that cache is complete
            // (at launch, or after a failed fetch) trust the held value
            // rather than call the group gone.
            var input = RelatedListInput(focus: focus, focusContact: nil)
            if repository.hasAuthoritativeGroupCache {
                let live = repository.group(localID: held.localID)
                input.focusGroup = live
                if let live { input.focus = .group(live) }
            }
            return input
        }
    }

    /// `input` with the slow reads done: a contact's links, then its groups,
    /// or a group's members. Each replaces whatever `input` carried over
    /// from an earlier load (`keepingSlowReads`).
    ///
    /// A read in flight can't be stopped, so each one starts only if the
    /// calling task hasn't been cancelled by then (a newer load, or the list
    /// going away). One at a time, so a cancel between them skips the group
    /// walk. A cancelled load returns early with whatever it has; the caller
    /// discards it.
    func completedInput(_ input: RelatedListInput) async -> RelatedListInput {
        var input = input
        switch input.focus {
        case .contact(let id):
            guard let contact = input.focusContact else {
                // The record is gone: nothing is related to it any more.
                input.linked = []
                input.groups = []
                return input
            }
            guard !Task.isCancelled else { return input }
            // Oldest link first, as on the card.
            let links = await repository.links(for: id).sorted {
                ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
            }
            input.linked = links.flatMap { link in
                repository.linkedContacts(of: link, for: id).compactMap { participant in
                    participant.map { RelatedListInput.LinkedParticipant(contact: $0, note: link.note) }
                }
            }
            guard !Task.isCancelled else { return input }
            input.groups = await repository.groups(containing: contact)

        case .department:
            break

        case .group:
            guard let group = input.focusGroup else {
                // The group is gone: it has no members to show.
                input.members = []
                return input
            }
            guard !Task.isCancelled else { return input }
            input.members = await repository.members(ofGroup: group.localID)
        }
        return input
    }

    private func immediateInput(for contact: Contact) -> RelatedListInput {
        // Key the focus on the record's current id, not the one the caller
        // held: a token taken before the record was reconciled carries no
        // GuessWho ID, so it would not equal the record's own rows elsewhere
        // and the focus would slip into its own list.
        var input = RelatedListInput(focus: .contact(contact.contactID), focusContact: contact)

        switch contact.contactType {
        case .person:
            input.organization = repository.organizationContact(named: contact.organizationName)
            input.personDepartment = contact.departmentName
        case .organization:
            input.departments = repository.departments(in: contact)
            input.people = repository.contactsAssociated(with: contact)
        }

        input.relations = outboundRelations(of: contact)
        input.referencedBy = repository.contactsReferencing(contact: contact).map {
            RelatedListInput.Relation(contact: $0.contact, label: Self.localizedLabel($0.label))
        }
        return input
    }

    /// The people this contact names in its related-name fields, matched by
    /// name the way the card's relation rows match them. A name that matches
    /// no contact has nothing to open, so it is left out.
    ///
    /// Two contacts with the same name: a related name is only a name, so it
    /// can't say which one it means. This keeps the card's rules on purpose,
    /// so both panes agree: a name this contact gives resolves to ONE of them
    /// (`lookupByDisplayName`, the last in the cache), while a contact that
    /// gives this contact's name is listed under each homonym
    /// (`contactsReferencing`).
    private func outboundRelations(of contact: Contact) -> [RelatedListInput.Relation] {
        guard !contact.contactRelations.isEmpty else { return [] }
        let lookup = repository.lookupByDisplayName()
        return contact.contactRelations.compactMap { relation in
            let key = relation.value.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, let match = lookup[key] else { return nil }
            return RelatedListInput.Relation(contact: match, label: Self.localizedLabel(relation.label))
        }
    }

    /// A related-name label in the user's language, as the card shows it.
    private static func localizedLabel(_ raw: String) -> String {
        raw.isEmpty ? "other" : CNLabeledValue<NSString>.localizedString(forLabel: raw)
    }
}
