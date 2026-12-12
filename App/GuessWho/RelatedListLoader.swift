import Contacts
import Foundation
import GuessWhoSync

/// Reads one focus's relationships from the repository and hands them to
/// `RelatedList`, which arranges them into the related list's sections. The
/// sources are the ones the record's card already shows (see
/// `plans/related-list-pane.md`); nothing here writes or mints identity.
@MainActor
struct RelatedListLoader {
    let repository: ContactsRepository

    /// The sections for `focus`. The contact-cache reads are synchronous;
    /// the link and group reads are async.
    ///
    /// `opening` is the record the list was opened with, for a contact focus.
    /// It stands in for the record only while the contacts are still the
    /// launch cache's rows, which `contact(id:)` doesn't read; the list
    /// reloads when the full fetch lands. After that, a record that is gone
    /// reads "Unavailable".
    func sections(for focus: RelatedFocus, opening: Contact? = nil) async -> [RelatedSection] {
        RelatedList.sections(for: await input(for: focus, opening: opening))
    }

    private func input(for focus: RelatedFocus, opening: Contact?) async -> RelatedListInput {
        switch focus {
        case .contact(let id):
            let provisional = repository.isShowingProvisionalContacts ? opening : nil
            guard let contact = repository.contact(id: id) ?? provisional else {
                return RelatedListInput(focus: focus, focusContact: nil)
            }
            return await input(for: contact)

        case .department(let ref):
            var input = RelatedListInput(focus: focus, focusContact: nil)
            if let organization = repository.contact(id: ref.organizationID) {
                input.organization = organization
                input.people = repository.contactsAssociated(with: organization, inDepartment: ref.department)
            }
            return input

        case .group(let group):
            var input = RelatedListInput(focus: focus, focusContact: nil)
            input.members = await repository.members(ofGroup: group.localID)
            return input
        }
    }

    private func input(for contact: Contact) async -> RelatedListInput {
        // Key the focus on the record's current id, not the one the caller
        // held: a token taken before the record was reconciled carries no
        // GuessWho ID, so it would not equal the record's own rows elsewhere
        // and the focus would slip into its own list.
        let id = contact.contactID
        var input = RelatedListInput(focus: .contact(id), focusContact: contact)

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

        // Oldest link first, as on the card.
        let links = await repository.links(for: id).sorted {
            ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
        }
        input.linked = links.flatMap { link in
            repository.linkedContacts(of: link, for: id).compactMap { participant in
                participant.map { RelatedListInput.LinkedParticipant(contact: $0, note: link.note) }
            }
        }

        input.groups = await repository.groups(containing: contact)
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
