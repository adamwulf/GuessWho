import Foundation

extension ContactsRepository {
    /// All contacts sharing at least one postal address, independent of the
    /// current list filters. Match the address shown on the card, but resolve
    /// its identity again in case a first write has since assigned an ID.
    public func contactsLivingWith(_ subject: Contact) -> [Contact] {
        let addresses = subject.postalAddresses.compactMap { PhysicalAddress($0.value) }
        guard !addresses.isEmpty else { return [] }

        let id = subject.contactID
        var seen: Set<ContactID> = [id, contact(id: id)?.contactID ?? id]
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
    private let street: [String]
    private let address: PostalAddress

    private static let suffixes = [
        "street": "st", "road": "rd", "avenue": "ave", "boulevard": "blvd",
        "lane": "ln", "drive": "dr", "court": "ct", "place": "pl",
        "circle": "cir", "parkway": "pkwy", "highway": "hwy", "terrace": "ter",
    ]
    private static let directions: Set<String> = [
        "n", "s", "e", "w", "ne", "nw", "se", "sw",
        "north", "south", "east", "west", "northeast", "northwest", "southeast", "southwest",
    ]

    init?(_ address: PostalAddress) {
        let streetLine = address.street.replacingOccurrences(of: "#", with: " unit ")
        var words = EventLocationMatcher.tokens(streetLine)
        guard !words.isEmpty else { return nil }
        // Keep the unit and direction, but look past them for the street suffix.
        let unit = words.firstIndex { ["apt", "apartment", "unit", "suite", "ste"].contains($0) }
        if let unit {
            // "Apt #4" and "#4" both carry a single unit designator.
            if unit + 1 < words.count, words[unit + 1] == "unit" { words.remove(at: unit + 1) }
            words[unit] = ["suite", "ste"].contains(words[unit]) ? "suite" : "unit"
        }
        var end = unit ?? words.endIndex
        if end > 0, Self.directions.contains(words[end - 1]) { end -= 1 }
        if end > 1, let short = Self.suffixes[words[end - 1]] {
            words[end - 1] = short
        }
        street = words
        self.address = address
    }

    /// Compare the whole street (including any unit), never just a prefix.
    /// Require a shared city or postal code and reject contradictory details.
    /// When both are missing, only match equally detailed addresses.
    func matches(_ other: PhysicalAddress) -> Bool {
        guard street == other.street else { return false }
        let lhs = address
        let rhs = other.address
        let city = Self.normalized(lhs.city)
        let otherCity = Self.normalized(rhs.city)
        let country = Self.country(lhs)
        let otherCountry = Self.country(rhs)
        let region = country.isEmpty ? otherCountry : country
        let zip = Self.postalCode(lhs.postalCode, region: region)
        let otherZip = Self.postalCode(rhs.postalCode, region: region)
        let sameCity = !city.isEmpty && city == otherCity
        let samePostalCode = !zip.isEmpty && zip == otherZip
        func compatible(_ a: String, _ b: String) -> Bool {
            a == b || ((sameCity || samePostalCode) && (a.isEmpty || b.isEmpty))
        }
        guard compatible(city, otherCity), compatible(zip, otherZip),
              compatible(country, otherCountry) else { return false }

        func state(_ name: String) -> String {
            let key = Self.normalized(name)
            guard region.isEmpty || region == "us" else { return key }
            return Self.usStates[key] ?? key
        }
        return compatible(state(lhs.state), state(rhs.state))
            && compatible(Self.normalized(lhs.subLocality), Self.normalized(rhs.subLocality))
            && compatible(Self.normalized(lhs.subAdministrativeArea), Self.normalized(rhs.subAdministrativeArea))
    }

    private static func normalized(_ string: String) -> String {
        EventLocationMatcher.tokens(string).joined(separator: " ")
    }

    private static func postalCode(_ string: String, region: String) -> String {
        let code = EventLocationMatcher.tokens(string).joined()
        if region.isEmpty || region == "us", code.count == 9, code.allSatisfy(\.isNumber) {
            return String(code.prefix(5)) // ZIP+4
        }
        return code
    }

    private static func country(_ address: PostalAddress) -> String {
        // The visible country can be edited without changing the stored ISO code.
        let name = normalized(address.country)
        if name.isEmpty { return normalized(address.isoCountryCode) }
        if ["united states", "united states of america", "usa", "u s a", "u s"].contains(name) { return "us" }
        return countryCodes[name] ?? name
    }

    private static let countryCodes: [String: String] = {
        var codes: [String: String] = [:]
        for locale in [Locale(identifier: "en_US"), Locale.current] {
            for region in Locale.Region.isoRegions {
                if let name = locale.localizedString(forRegionCode: region.identifier) {
                    codes[normalized(name)] = region.identifier.lowercased()
                }
            }
        }
        return codes
    }()

    private static let usStates = [
        "alabama": "al", "alaska": "ak", "arizona": "az", "arkansas": "ar", "california": "ca",
        "colorado": "co", "connecticut": "ct", "delaware": "de", "district of columbia": "dc",
        "florida": "fl", "georgia": "ga", "hawaii": "hi", "idaho": "id", "illinois": "il",
        "indiana": "in", "iowa": "ia", "kansas": "ks", "kentucky": "ky", "louisiana": "la",
        "maine": "me", "maryland": "md", "massachusetts": "ma", "michigan": "mi", "minnesota": "mn",
        "mississippi": "ms", "missouri": "mo", "montana": "mt", "nebraska": "ne", "nevada": "nv",
        "new hampshire": "nh", "new jersey": "nj", "new mexico": "nm", "new york": "ny",
        "north carolina": "nc", "north dakota": "nd", "ohio": "oh", "oklahoma": "ok", "oregon": "or",
        "pennsylvania": "pa", "rhode island": "ri", "south carolina": "sc", "south dakota": "sd",
        "tennessee": "tn", "texas": "tx", "utah": "ut", "vermont": "vt", "virginia": "va",
        "washington": "wa", "west virginia": "wv", "wisconsin": "wi", "wyoming": "wy",
    ]
}
