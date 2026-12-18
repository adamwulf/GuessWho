import Foundation

extension ContactsRepository {
    /// All contacts sharing at least one postal address, independent of the
    /// current list filters. Resolve the card again in case its ID has changed
    /// since navigation (for example, after saving its first note).
    public func contactsLivingWith(_ id: ContactID) -> [Contact] {
        guard let current = contact(id: id) else { return [] }
        let addresses = current.postalAddresses.compactMap { PhysicalAddress($0.value) }
        guard !addresses.isEmpty else { return [] }

        var seen: Set<ContactID> = [current.contactID]
        return contacts.filter { other in
            let matches = other.postalAddresses.contains { entry in
                guard let candidate = PhysicalAddress(entry.value) else { return false }
                return addresses.contains { $0.matches(candidate) }
            }
            return matches && seen.insert(other.contactID).inserted
        }.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }
}

private struct PhysicalAddress {
    let street: [String]
    let address: PostalAddress

    init?(_ address: PostalAddress) {
        street = EventLocationMatcher.tokens(address.street)
        guard !street.isEmpty else { return nil }
        self.address = address
    }

    /// Compare the whole street (including any unit), never just a prefix.
    /// Optional details can be omitted on one card but must not contradict
    /// each other. Prefer the country code when both cards have one.
    func matches(_ other: PhysicalAddress) -> Bool {
        guard street == other.street else { return false }
        let lhs = address
        let rhs = other.address
        func compatible(_ a: String, _ b: String) -> Bool {
            let left = EventLocationMatcher.tokens(a)
            let right = EventLocationMatcher.tokens(b)
            return left.isEmpty || right.isEmpty || left == right
        }

        guard compatible(lhs.city, rhs.city),
              compatible(lhs.state, rhs.state),
              compatible(lhs.postalCode, rhs.postalCode),
              compatible(lhs.subLocality, rhs.subLocality),
              compatible(lhs.subAdministrativeArea, rhs.subAdministrativeArea) else { return false }
        if !lhs.isoCountryCode.isEmpty && !rhs.isoCountryCode.isEmpty {
            return compatible(lhs.isoCountryCode, rhs.isoCountryCode)
        }
        return compatible(lhs.country, rhs.country)
    }
}
