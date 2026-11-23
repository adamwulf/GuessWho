import CryptoKit
import Foundation

/// A device-local copy of the People list's rows, so a relaunch can paint the
/// list before the full Contacts fetch finishes. See
/// docs/research/contacts-startup-cache.md.
///
/// It holds only what a list row shows (`Row`) plus what it takes to prove the
/// rows are current before they are shown: the change-history token read just
/// before the fetch that produced them, and fingerprints of the Contacts
/// accounts and the iCloud account at that time.
struct ContactListSnapshot: Equatable, Sendable {
    /// Bumped whenever the binary layout or the meaning of a field changes. A
    /// file with any other version is wiped, never migrated: the cache is
    /// rebuilt by the launch's own full fetch.
    static let currentSchemaVersion: UInt32 = 1

    var createdAt: Date
    /// The Contacts change-history token read immediately before the fetch
    /// that produced `rows`. Every change before it is reflected in `rows`.
    var historyToken: Data
    /// SHA-256 of the sorted Contacts container identifiers.
    var accountsFingerprint: Data
    /// SHA-256 of the archived iCloud identity token (zeros when signed out).
    var iCloudFingerprint: Data
    var rows: [Row]

    /// One contact's list row: the values a People, Organizations or
    /// Favorites row, its sort key, its section letter, its initials avatar
    /// and its subtitle read, and its identity. The department is there for a
    /// favorited department's row (its name, and whether the organization
    /// still has it). Nothing else — no notes, phones, emails, addresses,
    /// dates, social profiles, relations or other URLs.
    struct Row: Equatable, Sendable {
        var localID: String
        var contactType: ContactType
        var imageDataAvailable: Bool
        var givenName: String
        var familyName: String
        var nickname: String
        var organizationName: String
        var jobTitle: String
        var departmentName: String
        /// The contact's `guesswho://contact/<uuid>` URLs, in card order, so
        /// the same one wins in `ContactID(contact:)`. Never any other URL.
        var identityURLs: [String]

        init(
            localID: String,
            contactType: ContactType,
            imageDataAvailable: Bool,
            givenName: String,
            familyName: String,
            nickname: String,
            organizationName: String,
            jobTitle: String,
            departmentName: String,
            identityURLs: [String]
        ) {
            self.localID = localID
            self.contactType = contactType
            self.imageDataAvailable = imageDataAvailable
            self.givenName = givenName
            self.familyName = familyName
            self.nickname = nickname
            self.organizationName = organizationName
            self.jobTitle = jobTitle
            self.departmentName = departmentName
            self.identityURLs = identityURLs
        }

        /// The row a full record shows as.
        init(contact: Contact) {
            self.init(
                localID: contact.localID,
                contactType: contact.contactType,
                imageDataAvailable: contact.imageDataAvailable,
                givenName: contact.givenName,
                familyName: contact.familyName,
                nickname: contact.nickname,
                organizationName: contact.organizationName,
                jobTitle: contact.jobTitle,
                departmentName: contact.departmentName,
                identityURLs: contact.urlAddresses.map(\.value).filter {
                    SidecarKey.parseGuessWhoContactURL($0) != nil
                }
            )
        }

        /// A `Contact` carrying only this row's values, for display and
        /// sorting. Every other field is empty, so it must never reach code
        /// that edits, matches or exports a contact.
        var contact: Contact {
            Contact(
                localID: localID,
                contactType: contactType,
                givenName: givenName,
                familyName: familyName,
                nickname: nickname,
                jobTitle: jobTitle,
                departmentName: departmentName,
                organizationName: organizationName,
                urlAddresses: identityURLs.map { LabeledValue(label: "", value: $0) },
                imageDataAvailable: imageDataAvailable
            )
        }
    }
}

extension ContactListSnapshot {
    /// Apply a change-history delta to list contacts, in history order, the
    /// way `ContactsRepository.apply(_:)` applies one to the full cache: an
    /// update takes the re-read record (projected to its row) or removes the
    /// contact when the re-read found none; a delete removes it. `fetched` is
    /// keyed by the identifier each update named. Replaying a delta the
    /// contacts already reflect changes nothing.
    static func replay(_ changes: [ContactChange], fetched: [String: Contact], ontoContacts contacts: [Contact]) -> [Contact] {
        var working = ContactWorkingSet(contacts)
        for change in changes {
            switch change {
            case .updated(let localID):
                if let fresh = fetched[localID] {
                    working.upsert(Row(contact: fresh).contact, at: localID)
                } else {
                    working.remove(localID: localID)
                }
            case .deleted(let localID):
                working.remove(localID: localID)
            }
        }
        return working.contacts
    }

    /// `replay(_:fetched:ontoContacts:)` over rows.
    static func replay(_ changes: [ContactChange], fetched: [String: Contact], onto rows: [Row]) -> [Row] {
        replay(changes, fetched: fetched, ontoContacts: rows.map(\.contact)).map(Row.init(contact:))
    }
}

/// Why a snapshot file was rejected. Every case wipes the file.
enum ContactListSnapshotError: Error, Equatable, Sendable {
    case badMagic
    case unsupportedVersion(UInt32)
    case lengthMismatch
    case hashMismatch
    case malformed
}

/// The snapshot's on-disk layout:
///
///     magic "GWCLSNAP"   8 bytes
///     schema version     UInt32 LE
///     payload length     UInt64 LE
///     payload SHA-256    32 bytes
///     payload
///
/// The payload is little-endian; byte strings and strings are a LEB128 length
/// and then the bytes (UTF-8 for strings):
///
///     created-at seconds since 1970 (Float64 bit pattern, UInt64 LE)
///     history token, accounts fingerprint, iCloud fingerprint (byte strings)
///     row count (LEB128), then per row:
///       localID, contact type (UInt8: 0 person, 1 organization),
///       flags (UInt8: bit 0 = photo available), given, family, nickname,
///       organization, job title, department, identity URL count (LEB128)
///       + URLs
///
/// Every read is bounds-checked and the payload must be consumed exactly.
enum ContactListSnapshotCodec {
    static let magic = Array("GWCLSNAP".utf8)
    static let headerSize = 8 + 4 + 8 + 32

    static func encode(_ snapshot: ContactListSnapshot) -> Data {
        frame(payload: payload(of: snapshot))
    }

    static func decode(_ data: Data) throws -> ContactListSnapshot {
        let bytes = [UInt8](data)
        guard bytes.count >= magic.count, Array(bytes[0..<magic.count]) == magic else {
            throw ContactListSnapshotError.badMagic
        }
        guard bytes.count >= 12 else { throw ContactListSnapshotError.lengthMismatch }
        let version = UInt32(littleEndianBytes: bytes[8..<12])
        guard version == ContactListSnapshot.currentSchemaVersion else {
            throw ContactListSnapshotError.unsupportedVersion(version)
        }
        guard bytes.count >= headerSize else { throw ContactListSnapshotError.lengthMismatch }
        let length = UInt64(littleEndianBytes: bytes[12..<20])
        guard length == UInt64(bytes.count - headerSize) else { throw ContactListSnapshotError.lengthMismatch }
        let payload = bytes[headerSize...]
        guard Array(SHA256.hash(data: payload)) == Array(bytes[20..<headerSize]) else {
            throw ContactListSnapshotError.hashMismatch
        }
        var reader = SnapshotByteReader(payload)
        let snapshot = try reader.readSnapshot()
        guard reader.isAtEnd else { throw ContactListSnapshotError.malformed }
        return snapshot
    }

    /// The header plus `payload`. Internal so tests can frame a hand-built
    /// payload with a valid hash.
    static func frame(payload: Data) -> Data {
        var data = Data(capacity: headerSize + payload.count)
        data.append(contentsOf: magic)
        data.append(littleEndian: ContactListSnapshot.currentSchemaVersion)
        data.append(littleEndian: UInt64(payload.count))
        data.append(contentsOf: Array(SHA256.hash(data: payload)))
        data.append(payload)
        return data
    }

    static func payload(of snapshot: ContactListSnapshot) -> Data {
        var data = Data()
        data.append(littleEndian: snapshot.createdAt.timeIntervalSince1970.bitPattern)
        data.appendByteString(snapshot.historyToken)
        data.appendByteString(snapshot.accountsFingerprint)
        data.appendByteString(snapshot.iCloudFingerprint)
        data.appendVarint(UInt64(snapshot.rows.count))
        for row in snapshot.rows {
            data.appendString(row.localID)
            data.append(row.contactType == .organization ? 1 : 0)
            data.append(row.imageDataAvailable ? 1 : 0)
            data.appendString(row.givenName)
            data.appendString(row.familyName)
            data.appendString(row.nickname)
            data.appendString(row.organizationName)
            data.appendString(row.jobTitle)
            data.appendString(row.departmentName)
            data.appendVarint(UInt64(row.identityURLs.count))
            for url in row.identityURLs { data.appendString(url) }
        }
        return data
    }
}

/// Bounds-checked reader over the payload. Any short read, oversized length,
/// or unknown value throws `.malformed`.
private struct SnapshotByteReader {
    private let bytes: ArraySlice<UInt8>
    private var offset: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        self.offset = bytes.startIndex
    }

    var isAtEnd: Bool { offset == bytes.endIndex }
    private var remaining: Int { bytes.endIndex - offset }

    mutating func readSnapshot() throws -> ContactListSnapshot {
        let createdAt = Date(timeIntervalSince1970: Double(bitPattern: try readUInt64()))
        let token = try readByteString()
        let accounts = try readByteString()
        let iCloud = try readByteString()
        // Each row takes at least ten bytes (the identifier and six names as
        // empty strings, the type, the flags, and no URLs), so a count the
        // remaining bytes can't hold is corrupt — checked before reserving
        // anything.
        let count = try readLength(minimumBytesEach: 10)
        var rows: [ContactListSnapshot.Row] = []
        rows.reserveCapacity(count)
        for _ in 0..<count {
            let localID = try readString()
            let type: ContactType
            switch try readUInt8() {
            case 0: type = .person
            case 1: type = .organization
            default: throw ContactListSnapshotError.malformed
            }
            let flags = try readUInt8()
            guard flags & ~1 == 0 else { throw ContactListSnapshotError.malformed }
            let given = try readString()
            let family = try readString()
            let nickname = try readString()
            let organization = try readString()
            let jobTitle = try readString()
            let department = try readString()
            let urlCount = try readLength(minimumBytesEach: 1)
            var urls: [String] = []
            urls.reserveCapacity(urlCount)
            for _ in 0..<urlCount { urls.append(try readString()) }
            rows.append(ContactListSnapshot.Row(
                localID: localID,
                contactType: type,
                imageDataAvailable: flags & 1 == 1,
                givenName: given,
                familyName: family,
                nickname: nickname,
                organizationName: organization,
                jobTitle: jobTitle,
                departmentName: department,
                identityURLs: urls
            ))
        }
        return ContactListSnapshot(
            createdAt: createdAt,
            historyToken: token,
            accountsFingerprint: accounts,
            iCloudFingerprint: iCloud,
            rows: rows
        )
    }

    private mutating func readUInt8() throws -> UInt8 {
        guard remaining >= 1 else { throw ContactListSnapshotError.malformed }
        defer { offset += 1 }
        return bytes[offset]
    }

    private mutating func readUInt64() throws -> UInt64 {
        guard remaining >= 8 else { throw ContactListSnapshotError.malformed }
        defer { offset += 8 }
        return UInt64(littleEndianBytes: bytes[offset..<offset + 8])
    }

    private mutating func readVarint() throws -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let byte = try readUInt8()
            guard shift < 64 else { throw ContactListSnapshotError.malformed }
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
    }

    /// A count of items each at least `minimumBytesEach` long, rejected when
    /// the remaining bytes could not hold that many.
    private mutating func readLength(minimumBytesEach: Int) throws -> Int {
        let value = try readVarint()
        guard value <= UInt64(remaining / max(minimumBytesEach, 1)) else {
            throw ContactListSnapshotError.malformed
        }
        return Int(value)
    }

    private mutating func readBytes() throws -> ArraySlice<UInt8> {
        let length = try readLength(minimumBytesEach: 1)
        defer { offset += length }
        return bytes[offset..<offset + length]
    }

    private mutating func readByteString() throws -> Data {
        Data(try readBytes())
    }

    private mutating func readString() throws -> String {
        String(decoding: try readBytes(), as: UTF8.self)
    }
}

private extension UInt32 {
    init(littleEndianBytes bytes: ArraySlice<UInt8>) {
        self = bytes.reversed().reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

private extension UInt64 {
    init(littleEndianBytes bytes: ArraySlice<UInt8>) {
        self = bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendVarint(_ value: UInt64) {
        var value = value
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            append(byte)
        } while value != 0
    }

    mutating func appendByteString(_ bytes: Data) {
        appendVarint(UInt64(bytes.count))
        append(bytes)
    }

    mutating func appendString(_ string: String) {
        appendByteString(Data(string.utf8))
    }
}
