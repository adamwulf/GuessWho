import Foundation

/// A copy of the contacts cache that a batch of changes is applied to before
/// one commit. Replacing or removing a record by `localID` is a dictionary
/// lookup instead of a scan of the whole array, so applying a delta of `m`
/// changes to `n` contacts costs O(n + m), not O(n × m).
///
/// It makes exactly the edits the array code it replaces made: `upsert`
/// replaces the FIRST record cached under the id the change named (keeping
/// its position) or appends when there is none, and `remove` drops EVERY
/// record cached under that id. (Contacts never hands out one id twice, but
/// the cache must not behave differently if it ever holds a duplicate.)
struct ContactWorkingSet {
    private var slots: [Contact?]
    /// Live slots per `localID`, in array order.
    private var slotsByLocalID: [String: [Int]]

    init(_ contacts: [Contact]) {
        slots = contacts
        var index: [String: [Int]] = [:]
        index.reserveCapacity(contacts.count)
        for (offset, contact) in contacts.enumerated() {
            index[contact.localID, default: []].append(offset)
        }
        slotsByLocalID = index
    }

    mutating func upsert(_ contact: Contact, at localID: String) {
        guard let first = slotsByLocalID[localID]?.first else {
            slotsByLocalID[contact.localID, default: []].append(slots.count)
            slots.append(contact)
            return
        }
        slots[first] = contact
        // Index the slot under the id the record now carries, as a scan by
        // `localID` would find it.
        guard contact.localID != localID else { return }
        slotsByLocalID[localID]?.removeFirst()
        if slotsByLocalID[localID]?.isEmpty == true { slotsByLocalID[localID] = nil }
        var moved = slotsByLocalID[contact.localID] ?? []
        moved.insert(first, at: moved.firstIndex { $0 > first } ?? moved.count)
        slotsByLocalID[contact.localID] = moved
    }

    mutating func remove(localID: String) {
        for slot in slotsByLocalID.removeValue(forKey: localID) ?? [] {
            slots[slot] = nil
        }
    }

    var contacts: [Contact] { slots.compactMap { $0 } }
}
