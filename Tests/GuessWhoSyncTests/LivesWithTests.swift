import Foundation
import Testing
@testable import GuessWhoSync
import GuessWhoSyncTesting

@MainActor
@Suite("Lives with")
struct LivesWithTests {
    private func person(_ name: String, _ addresses: PostalAddress...) -> Contact {
        Contact(localID: name, givenName: name, postalAddresses: addresses.map {
            LabeledPostalAddress(label: "home", value: $0)
        })
    }

    private func loaded(_ contacts: [Contact]) async -> ContactsRepository {
        let repository = ContactsRepository(
            contacts: InMemoryContactStore(contacts: contacts), notificationCenter: NotificationCenter()
        )
        await repository.reload()
        return repository
    }

    @Test
    func anyAddressMatchesOncePerContactInNameOrder() async {
        let home = PostalAddress(street: "12 Main St.\nApt 4", city: "Austin", state: "TX", postalCode: "78701")
        let other = PostalAddress(street: "80 Lake Rd", city: "Dallas")
        let current = person("Chris", home, other)
        let zoe = person("Zoe", other, home, home)
        var ada = person("Ada", PostalAddress(street: " 12 MAIN st,  apt 4 ", city: " austin "))
        ada.postalAddresses[0].label = "other"
        let repository = await loaded([zoe, current, ada, person("Pat", PostalAddress(street: "9 High St"))])
        repository.peopleSearch = "Chris"

        #expect(repository.contactsLivingWith(current.contactID).map(\.contactID) == [ada.contactID, zoe.contactID])
        #expect(repository.contactsLivingWith(ada.contactID).map(\.contactID) == [current.contactID, zoe.contactID])
    }

    @Test
    func noStreetOrNoOtherResidentMeansNoRows() async {
        let none = person("Ada")
        let blank = person("Ben", PostalAddress(), PostalAddress(street: " \n ", city: "Austin"))
        let city = person("Cal", PostalAddress(city: "Austin"))
        let only = person("Dan", PostalAddress(street: "22 First St", city: "Austin"))
        let contacts = [none, blank, city, only]
        let repository = await loaded(contacts)
        for contact in contacts {
            #expect(repository.contactsLivingWith(contact.contactID).isEmpty)
        }
    }

    @Test
    func requiresFullStreetAndRejectsConflictingLocalities() async {
        let home = PostalAddress(street: "12 Main St", city: "Austin", state: "TX",
                                 postalCode: "78701", country: "United States", isoCountryCode: "US")
        let current = person("Chris", home)
        let repository = await loaded([
            current,
            person("A", PostalAddress(street: "12 Main St Apt 2")),
            person("B", PostalAddress(street: "112 Main St")),
            person("C", PostalAddress(street: home.street, city: "Dallas")),
            person("D", PostalAddress(street: home.street, state: "CA")),
            person("E", PostalAddress(street: home.street, postalCode: "78702")),
            person("F", PostalAddress(street: home.street, country: "Canada")),
            person("G", PostalAddress(street: home.street, isoCountryCode: "CA")),
        ])
        #expect(repository.contactsLivingWith(current.contactID).isEmpty)
    }

    @Test
    func usesCurrentIdentityAndDeduplicatesUnifiedContacts() async {
        let address = PostalAddress(street: "2 West Rd")
        let original = person("Chris", address)
        var current = original
        current.urlAddresses = [LabeledValue(label: "GuessWho", value: "guesswho://contact/\(UUID())")]
        var other = person("Sam", address)
        other.urlAddresses = [LabeledValue(label: "GuessWho", value: "guesswho://contact/\(UUID())")]
        var duplicate = other
        duplicate.localID = "second-card"
        let repository = await loaded([current, other, duplicate])

        #expect(repository.contactsLivingWith(original.contactID).map(\.contactID) == [other.contactID])
    }
}
