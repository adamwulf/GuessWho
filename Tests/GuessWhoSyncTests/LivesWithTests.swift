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

        #expect(repository.contactsLivingWith(current).map(\.contactID) == [ada.contactID, zoe.contactID])
        #expect(repository.contactsLivingWith(ada).map(\.contactID) == [current.contactID, zoe.contactID])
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
            #expect(repository.contactsLivingWith(contact).isEmpty)
        }
    }

    @Test
    func requiresFullStreetAndRejectsConflictingLocalities() async {
        let home = PostalAddress(street: "12 Main St", city: "Austin", state: "TX",
                                 postalCode: "78701", country: "United States", isoCountryCode: "US")
        let current = person("Chris", home)
        let repository = await loaded([
            current,
            person("A", PostalAddress(street: "12 Main St Apt 2", city: "Austin")),
            person("B", PostalAddress(street: "112 Main St", city: "Austin")),
            person("C", PostalAddress(street: home.street, city: "Dallas")),
            person("D", PostalAddress(street: home.street, city: home.city, state: "CA")),
            person("E", PostalAddress(street: home.street, city: home.city, postalCode: "78702")),
            person("F", PostalAddress(street: home.street, city: home.city, country: "Canada")),
            person("G", PostalAddress(street: home.street, city: home.city, isoCountryCode: "CA")),
            person("H", PostalAddress(street: home.street)),
        ])
        #expect(repository.contactsLivingWith(current).isEmpty)
    }

    @Test
    func commonAbbreviationsAndZipExtensionsPreserveApartmentNumbers() async {
        let home = person("Chris", PostalAddress(street: "12 Main Street\nApartment 4", state: "Texas",
                                                postalCode: "78701-1234", country: "United States"))
        let same = person("Sam", PostalAddress(street: "12 Main St. Apt 4", state: "TX", postalCode: "78701", isoCountryCode: "US"))
        let neighbor = person("Pat", PostalAddress(street: "12 Main St Apt 5", postalCode: "78701"))
        let repository = await loaded([home, same, neighbor])
        #expect(repository.contactsLivingWith(home).map(\.contactID) == [same.contactID])
    }

    @Test
    func suffixBeforeDirectionAndUnitMatchesWithoutDroppingEither() async {
        let home = person("Chris", PostalAddress(street: "12 Main Street NW #4"))
        let same = person("Sam", PostalAddress(street: "12 Main St NW Apt #4"))
        let neighbor = person("Pat", PostalAddress(street: "12 Main St NW #5"))
        let elsewhere = person("Alex", PostalAddress(street: "12 Main St SW #4"))
        let withState = person("Ben", PostalAddress(street: "12 Main St NW #4", state: "WA"))
        let repository = await loaded([home, same, neighbor, elsewhere, withState])
        #expect(repository.contactsLivingWith(home).map(\.contactID) == [same.contactID])
        #expect(repository.contactsLivingWith(withState).isEmpty)
    }

    @Test
    func usesDisplayedAddressEvenWhenTheCacheHasChanged() async {
        let home = PostalAddress(street: "8 Main Rd", city: "Toronto", country: "Canada", isoCountryCode: "US")
        let displayed = person("Chris", home)
        let moved = person("Chris", PostalAddress(street: "17 North St"))
        let sam = person("Sam", PostalAddress(street: home.street, city: home.city, country: "Canada", isoCountryCode: "CA"))
        let repository = await loaded([moved, sam])
        #expect(repository.contactsLivingWith(displayed).map(\.contactID) == [sam.contactID])
        #expect(repository.contactsLivingWith(moved).isEmpty)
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

        #expect(repository.contactsLivingWith(original).map(\.contactID) == [other.contactID])
    }
}
