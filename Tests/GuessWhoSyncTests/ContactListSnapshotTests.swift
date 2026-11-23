import Testing
import Foundation
@testable import GuessWhoSync

/// The contact list snapshot's pure pieces: the row projection, the binary
/// codec and its integrity checks, the on-disk store, and the delta replay.
/// See docs/research/contacts-startup-cache.md.
@Suite("Contact list snapshot")
struct ContactListSnapshotTests {

    // MARK: - Fixtures

    static let identityURL = "guesswho://contact/0F8E2D4C-1A3B-4C5D-8E9F-0123456789AB"

    /// A full record carrying every field the list does NOT show, so the
    /// projection tests can prove none of it survives.
    static func fullContact(
        localID: String = "LOCAL-1",
        given: String = "Kejing",
        family: String = "Zhang"
    ) -> Contact {
        Contact(
            localID: localID,
            contactType: .person,
            namePrefix: "Dr.",
            givenName: given,
            middleName: "Middle",
            familyName: family,
            previousFamilyName: "Formerly",
            nameSuffix: "Jr.",
            nickname: "Kathy",
            phoneticGivenName: "PhoneticGiven",
            phoneticMiddleName: "PhoneticMiddle",
            phoneticFamilyName: "PhoneticFamily",
            jobTitle: "Engineer",
            departmentName: "SalesDepartment",
            organizationName: "Acme",
            phoneticOrganizationName: "PhoneticAcme",
            note: "private-note-text",
            phoneNumbers: [LabeledValue(label: "mobile", value: "+1 555 0100")],
            emailAddresses: [LabeledValue(label: "work", value: "kathy@example.com")],
            postalAddresses: [LabeledPostalAddress(label: "home", value: PostalAddress(
                street: "1 Private Street", subLocality: "", city: "Austin", subAdministrativeArea: "",
                state: "TX", postalCode: "78701", country: "US", isoCountryCode: "us"))],
            urlAddresses: [
                LabeledValue(label: "homepage", value: "https://private.example.com/kathy"),
                LabeledValue(label: "", value: identityURL),
            ],
            birthday: DateComponents(year: 1980, month: 1, day: 2),
            socialProfiles: [LabeledSocialProfile(label: "", value: SocialProfile(
                urlString: "https://social.example.com/kathy", username: "kathy-social",
                userIdentifier: "", service: "Twitter"))],
            contactRelations: [LabeledContactRelation(label: "spouse", value: ContactRelation(name: "RelationName"))],
            imageDataAvailable: true
        )
    }

    static func row(_ localID: String, given: String, family: String = "", type: ContactType = .person,
                    organization: String = "", identity: [String] = []) -> ContactListSnapshot.Row {
        ContactListSnapshot.Row(contact: Contact(
            localID: localID,
            contactType: type,
            givenName: given,
            familyName: family,
            organizationName: organization,
            urlAddresses: identity.map { LabeledValue(label: "", value: $0) }
        ))
    }

    static func snapshot(rows: [ContactListSnapshot.Row]) -> ContactListSnapshot {
        ContactListSnapshot(
            createdAt: Date(timeIntervalSince1970: 1_795_000_000.25),
            historyToken: Data([0x01, 0x02, 0x03, 0xFF]),
            accountsFingerprint: Data(repeating: 0xAA, count: 32),
            iCloudFingerprint: Data(repeating: 0x00, count: 32),
            rows: rows
        )
    }

    // MARK: - Projection

    @Test("A row keeps only the fields the list shows")
    func projectionDropsEverythingElse() {
        let row = ContactListSnapshot.Row(contact: Self.fullContact())
        #expect(row.localID == "LOCAL-1")
        #expect(row.contactType == .person)
        #expect(row.imageDataAvailable)
        #expect(row.givenName == "Kejing")
        #expect(row.familyName == "Zhang")
        #expect(row.nickname == "Kathy")
        #expect(row.organizationName == "Acme")
        #expect(row.jobTitle == "Engineer")
        #expect(row.departmentName == "SalesDepartment")
        #expect(row.identityURLs == [Self.identityURL])

        let shown = row.contact
        #expect(shown.note.isEmpty)
        #expect(shown.phoneNumbers.isEmpty)
        #expect(shown.emailAddresses.isEmpty)
        #expect(shown.postalAddresses.isEmpty)
        #expect(shown.socialProfiles.isEmpty)
        #expect(shown.contactRelations.isEmpty)
        #expect(shown.birthday == nil)
        #expect(shown.middleName.isEmpty)
        #expect(shown.departmentName == "SalesDepartment")
        #expect(shown.phoneticGivenName.isEmpty)
        #expect(shown.urlAddresses.map(\.value) == [Self.identityURL])
    }

    @Test("Nothing outside the row's fields reaches the encoded bytes")
    func encodedBytesHoldNoOtherFields() throws {
        let data = ContactListSnapshotCodec.encode(Self.snapshot(rows: [ContactListSnapshot.Row(contact: Self.fullContact())]))
        let forbidden = [
            "private-note-text", "+1 555 0100", "kathy@example.com", "1 Private Street",
            "https://private.example.com/kathy", "kathy-social", "RelationName",
            "PhoneticAcme", "PhoneticGiven", "Formerly", "Middle",
        ]
        for value in forbidden {
            #expect(data.range(of: Data(value.utf8)) == nil, "encoded snapshot contains \(value)")
        }
        #expect(data.range(of: Data("Kejing".utf8)) != nil)
    }

    @Test("A row's contact sorts, sections, searches and identifies like the full record")
    func projectionMatchesTheFullRecordForTheList() {
        let full = Self.fullContact()
        let shown = ContactListSnapshot.Row(contact: full).contact
        #expect(shown.contactID == full.contactID)
        #expect(ContactID(contact: shown).guessWhoID == ContactID(contact: full).guessWhoID)
        #expect(shown.localID == full.localID)
        #expect(shown.displayName == full.displayName)
        #expect(shown.lastNameSortKey == full.lastNameSortKey)
        #expect(shown.firstNameSortKey == full.firstNameSortKey)
        #expect(shown.sectionLetter == full.sectionLetter)
        #expect(shown.firstNameSectionLetter == full.firstNameSectionLetter)
        #expect(shown.contactType == full.contactType)
        #expect(shown.imageDataAvailable == full.imageDataAvailable)
        #expect(shown.matches(searchQuery: "kathy zhang"))
        #expect(shown.matches(searchQuery: "acme engineer"))

        let organization = Contact(localID: "ORG", contactType: .organization, givenName: "Person",
                                   familyName: "OnCard", organizationName: "Globex")
        let shownOrganization = ContactListSnapshot.Row(contact: organization).contact
        #expect(shownOrganization.displayName == "Globex")
        #expect(shownOrganization.lastNameSortKey == organization.lastNameSortKey)
        #expect(shownOrganization.contactType == .organization)
    }

    @Test("Several identity URLs keep their order, so the same one wins")
    func identityURLsKeepOrder() {
        let second = "guesswho://contact/11111111-2222-3333-4444-555555555555"
        let contact = Contact(localID: "L", givenName: "A", urlAddresses: [
            LabeledValue(label: "", value: Self.identityURL),
            LabeledValue(label: "x", value: "https://example.com"),
            LabeledValue(label: "", value: second),
        ])
        let row = ContactListSnapshot.Row(contact: contact)
        #expect(row.identityURLs == [Self.identityURL, second])
        #expect(row.contact.contactID == contact.contactID)
    }

    // MARK: - Codec

    @Test("Encode then decode returns the same snapshot")
    func roundTrip() throws {
        let rows = [
            ContactListSnapshot.Row(contact: Self.fullContact()),
            Self.row("L2", given: "Ünïcödé", family: "名前 😀"),
            Self.row("L3", given: "", type: .organization, organization: "Org Only"),
            Self.row("L4", given: "Two", identity: [Self.identityURL, "guesswho://contact/abc"]),
            Self.row("", given: ""),
        ]
        let original = Self.snapshot(rows: rows)
        let decoded = try ContactListSnapshotCodec.decode(ContactListSnapshotCodec.encode(original))
        #expect(decoded == original)
    }

    @Test("An empty list and an empty token round-trip")
    func emptyRoundTrip() throws {
        var original = Self.snapshot(rows: [])
        original.historyToken = Data()
        original.accountsFingerprint = Data()
        #expect(try ContactListSnapshotCodec.decode(ContactListSnapshotCodec.encode(original)) == original)
    }

    @Test("A foreign file is rejected")
    func badMagic() {
        var data = ContactListSnapshotCodec.encode(Self.snapshot(rows: [Self.row("L", given: "A")]))
        data[0] ^= 0xFF
        #expect(throws: ContactListSnapshotError.badMagic) { try ContactListSnapshotCodec.decode(data) }
        #expect(throws: ContactListSnapshotError.badMagic) { try ContactListSnapshotCodec.decode(Data()) }
    }

    @Test("Another schema version is rejected")
    func otherVersion() {
        var data = ContactListSnapshotCodec.encode(Self.snapshot(rows: [Self.row("L", given: "A")]))
        data[8] = 0x7F // version is the 4 bytes after the 8-byte magic
        #expect(throws: ContactListSnapshotError.unsupportedVersion(0x7F)) {
            try ContactListSnapshotCodec.decode(data)
        }
    }

    @Test("A truncated or padded file is rejected")
    func lengthMismatch() {
        let data = ContactListSnapshotCodec.encode(Self.snapshot(rows: [Self.row("L", given: "A")]))
        #expect(throws: ContactListSnapshotError.lengthMismatch) {
            try ContactListSnapshotCodec.decode(data.dropLast())
        }
        #expect(throws: ContactListSnapshotError.lengthMismatch) {
            try ContactListSnapshotCodec.decode(data + Data([0]))
        }
        #expect(throws: ContactListSnapshotError.lengthMismatch) {
            try ContactListSnapshotCodec.decode(data.prefix(20))
        }
    }

    @Test("A flipped bit anywhere in the payload is rejected")
    func hashMismatch() {
        let data = ContactListSnapshotCodec.encode(Self.snapshot(rows: [Self.row("L", given: "Alice", family: "B")]))
        let payloadStart = ContactListSnapshotCodec.headerSize
        for offset in [payloadStart, payloadStart + 9, data.count - 1] {
            var corrupt = data
            corrupt[offset] ^= 0x01
            #expect(throws: ContactListSnapshotError.hashMismatch) { try ContactListSnapshotCodec.decode(corrupt) }
        }
    }

    @Test("A payload that hashes correctly but doesn't parse is rejected")
    func malformedPayload() {
        // A string length running past the end of the payload.
        var payload = Data()
        payload.append(contentsOf: withUnsafeBytes(of: Double(0).bitPattern.littleEndian, Array.init))
        payload.append(0x7F) // token length 127, but nothing follows
        #expect(throws: ContactListSnapshotError.malformed) {
            try ContactListSnapshotCodec.decode(ContactListSnapshotCodec.frame(payload: payload))
        }
        // An unknown contact type.
        var rowPayload = Data()
        rowPayload.append(contentsOf: withUnsafeBytes(of: Double(0).bitPattern.littleEndian, Array.init))
        rowPayload.append(contentsOf: [0, 0, 0, 1]) // token, two fingerprints, one row
        rowPayload.append(contentsOf: [1, 0x4C]) // localID "L"
        rowPayload.append(9) // contact type 9
        rowPayload.append(contentsOf: [UInt8](repeating: 0, count: 8)) // enough bytes for the row count check
        #expect(throws: ContactListSnapshotError.malformed) {
            try ContactListSnapshotCodec.decode(ContactListSnapshotCodec.frame(payload: rowPayload))
        }
        // Trailing bytes after the last row.
        var trailing = ContactListSnapshotCodec.payload(of: Self.snapshot(rows: []))
        trailing.append(0)
        #expect(throws: ContactListSnapshotError.malformed) {
            try ContactListSnapshotCodec.decode(ContactListSnapshotCodec.frame(payload: trailing))
        }
        // A row count far larger than the bytes could hold.
        var count = Data()
        count.append(contentsOf: withUnsafeBytes(of: Double(0).bitPattern.littleEndian, Array.init))
        count.append(contentsOf: [0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F])
        #expect(throws: ContactListSnapshotError.malformed) {
            try ContactListSnapshotCodec.decode(ContactListSnapshotCodec.frame(payload: count))
        }
    }

    // MARK: - Delta replay

    static func contact(_ localID: String, _ given: String, family: String = "") -> Contact {
        Contact(localID: localID, givenName: given, familyName: family)
    }

    @Test("A delta adds, edits and deletes rows in history order")
    func replayAddEditDelete() {
        let rows = [Self.row("A", given: "Ann"), Self.row("B", given: "Bob"), Self.row("C", given: "Cy")]
        let replayed = ContactListSnapshot.replay(
            [.updated(localID: "B"), .deleted(localID: "C"), .updated(localID: "D")],
            fetched: ["B": Self.contact("B", "Robert"), "D": Self.contact("D", "Dee")],
            onto: rows
        )
        #expect(replayed.map(\.localID) == ["A", "B", "D"])
        #expect(replayed.map(\.givenName) == ["Ann", "Robert", "Dee"])
    }

    @Test("An update whose record is gone removes the row")
    func replayUpdateOfMissingRecord() {
        let replayed = ContactListSnapshot.replay(
            [.updated(localID: "A")], fetched: [:], onto: [Self.row("A", given: "Ann"), Self.row("B", given: "Bob")])
        #expect(replayed.map(\.localID) == ["B"])
    }

    @Test("A merge (two deletes, one unified update) leaves one row")
    func replayMerge() {
        let rows = [Self.row("A", given: "Ann"), Self.row("B", given: "Ann"), Self.row("Z", given: "Zed")]
        let replayed = ContactListSnapshot.replay(
            [.deleted(localID: "A"), .deleted(localID: "B"), .updated(localID: "U")],
            fetched: ["U": Self.contact("U", "Ann", family: "Merged")],
            onto: rows
        )
        #expect(replayed.map(\.localID) == ["Z", "U"])
        #expect(replayed.last?.familyName == "Merged")
    }

    @Test("A unified identifier change re-keys the row in place")
    func replayIdentifierChange() {
        // Asked for A, Contacts answered with the record now called A2.
        let replayed = ContactListSnapshot.replay(
            [.updated(localID: "A")],
            fetched: ["A": Self.contact("A2", "Ann")],
            onto: [Self.row("A", given: "Ann"), Self.row("B", given: "Bob")]
        )
        #expect(replayed.map(\.localID) == ["A2", "B"])
    }

    @Test("Delete then re-add of the same identifier settles as present")
    func replayDeleteThenReadd() {
        let replayed = ContactListSnapshot.replay(
            [.deleted(localID: "A"), .updated(localID: "A")],
            fetched: ["A": Self.contact("A", "Ann", family: "Back")],
            onto: [Self.row("A", given: "Ann")]
        )
        #expect(replayed.map(\.familyName) == ["Back"])
    }

    @Test("Replaying the same delta twice gives the same rows")
    func replayIsIdempotent() {
        let changes: [ContactChange] = [.updated(localID: "B"), .deleted(localID: "C"), .updated(localID: "D")]
        let fetched = ["B": Self.contact("B", "Robert"), "D": Self.contact("D", "Dee")]
        let rows = [Self.row("A", given: "Ann"), Self.row("B", given: "Bob"), Self.row("C", given: "Cy")]
        let once = ContactListSnapshot.replay(changes, fetched: fetched, onto: rows)
        #expect(ContactListSnapshot.replay(changes, fetched: fetched, onto: once) == once)
    }

    @Test("Replayed rows keep only the list's fields")
    func replayProjectsFetchedRecords() {
        let replayed = ContactListSnapshot.replay(
            [.updated(localID: "LOCAL-1")], fetched: ["LOCAL-1": Self.fullContact()], onto: [])
        #expect(replayed == [ContactListSnapshot.Row(contact: Self.fullContact())])
        #expect(replayed.first?.contact.note.isEmpty == true)
    }
}
